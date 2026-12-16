import MindElixir from './vendor/MindElixir.js'
import {zh_CN, en} from './vendor/i18n.js'
import {installLayouts, setLayoutStyle} from './layout.js'
import {initWithFolding} from './fold.js'
import {installExport} from './export.js'

let view, unsubscribe, removeChildButton, removeLayouts, composing = false, editingID
let documentTheme
const button = id => document.getElementById(id)
document.addEventListener('input', event => {
  if (event.target.id === 'input-box') LT.changed()
}, true)
document.addEventListener('focusout', event => {
  if (event.target.id === 'input-box') queueMicrotask(() => LT.changed())
}, true)
document.addEventListener('compositionstart', () => { composing = true }, true)
document.addEventListener('compositionend', () => { composing = false }, true)

// Capture before the canvas consumes shortcuts or the label stops propagation.
document.addEventListener('keydown', event => {
  if (!event.metaKey || event.shiftKey || event.altKey || event.ctrlKey || event.key.toLowerCase() !== 's') return
  event.preventDefault()
  event.stopPropagation()
  if (!event.repeat && !event.isComposing && !composing) LT.requestSave()
}, true)

function commitLabel() {
  if (composing) throw Error('IME_BUSY')
  document.querySelector('#map #input-box')?.blur()
}

function decode(text) {
  const doc = JSON.parse(text)
  if (!['lightning-text.mindmap', 'sublime-lite.mindmap'].includes(doc.format) || doc.version !== 1 || !doc.data?.nodeData)
    throw Error('UNSUPPORTED_FORMAT')
  const ids = new Set()
  function check(node, depth) {
    if (depth > 128 || ids.size >= 10000 || typeof node?.topic !== 'string' ||
        typeof node.id !== 'string' || ids.has(node.id) || !/^[a-zA-Z0-9_-]{1,128}$/.test(node.id))
      throw Error('INVALID_NODE')
    ids.add(node.id)
    if (node.html || node.dangerouslySetInnerHTML || node.image || node.hyperLink)
      throw Error('UNSUPPORTED_NODE')
    for (const child of node.children ?? []) check(child,depth+1)
  }
  check(doc.data.nodeData, 0)
  return doc.data
}

function setupToolbar(cn) {
  document.documentElement.lang = cn ? 'zh-Hans' : 'en'
  const bind = (id, label, hint, action) => {
    const control = button(id)
    if (label) control.textContent = label
    control.title = hint
    control.setAttribute('aria-label', hint)
    control.onclick = () => { if (!composing) action() }
  }
  bind('child', cn ? '＋ 子主题' : '＋ Child', 'Tab', editor.addChild)
  bind('sibling', cn ? '同级主题' : 'Sibling', 'Enter', editor.addSibling)
  bind('undo', cn ? '撤销' : 'Undo', '⌘Z', editor.undo)
  bind('redo', cn ? '重做' : 'Redo', '⇧⌘Z', editor.redo)
  bind('smaller', null, cn ? '缩小' : 'Zoom out', () => view.scale(view.scaleVal / 1.15))
  bind('larger', null, cn ? '放大' : 'Zoom in', () => view.scale(view.scaleVal * 1.15))
  bind('center', cn ? '居中' : 'Center', cn ? '恢复缩放并居中' : 'Reset zoom and center',
       () => { view.scale(1); view.toCenter() })
}

// Keep the button out of the topic DOM. It follows the canvas when panning
// and stays the same size at every zoom without modifying the saved map.
function installChildButton(map) {
  const add = document.createElement('button')
  add.id = 'add-child'
  add.hidden = true
  map.map.appendChild(add)
  let pending = false
  function place() {
    pending = false
    if (!add.isConnected) return
    const topic = map.currentNode
    add.hidden = map.currentNodes?.length !== 1 || !topic?.isConnected || !!button('input-box')
    if (add.hidden) return
    const rect = topic.getBoundingClientRect(), canvas = map.map.getBoundingClientRect()
    const left = !!topic.closest('.lhs')
    const scale = map.scaleVal
    const x = left ? rect.left - 6 : rect.right + 6
    add.style.left = ((x - canvas.left) / scale) + 'px'
    // Keep the fixed-size add button clear of the branch toggle at small zooms.
    const y = topic.nextElementSibling?.classList.contains('me-epd')
      ? Math.min(rect.top - 3, rect.top + rect.height / 2 - 14 - 9 * scale) : rect.top - 3
    add.style.top = ((y - canvas.top) / scale) + 'px'
    add.style.transform = 'translate(-50%, -50%) scale(' + (1 / scale) + ')'
  }
  function update() {
    // Selection is set while the WebKit view is still hidden. A frame
    // callback can be suspended until a later interaction with the window.
    if (pending) return
    pending = true
    queueMicrotask(place)
  }
  const events = ['selectNodes', 'unselectNodes', 'scale', 'operation', 'refresh', 'linkDiv']
  for (const name of events) map.bus.addListener(name, update)
  for (const name of ['pointerdown', 'mousedown', 'dblclick']) {
    add.addEventListener(name, event => { event.stopPropagation(); event.preventDefault() })
  }
  add.onclick = event => {
    event.stopPropagation()
    if (composing || add.hidden || map.currentNodes?.length !== 1) return
    add.hidden = true
    editor.addChild()
  }
  // MindElixir removes the editor inside its blur handler. WebKit then
  // skips focusout, and an unchanged label emits no finishEdit operation.
  // Watch only the immediate editor host, never the topic subtree.
  const editors = new MutationObserver(update)
  editors.observe(map.nodes, {childList:true})
  map.container.addEventListener('blur', update, true)
  map.map.addEventListener('transitionend', update)
  document.addEventListener('visibilitychange', update)
  update()
  return () => {
    for (const name of events) map.bus.removeListener(name, update)
    editors.disconnect()
    map.container.removeEventListener('blur', update, true)
    map.map.removeEventListener('transitionend', update)
    document.removeEventListener('visibilitychange', update)
    add.remove()
  }
}

// 6.0.3 stores a full map per operation. Bound retained history by both count
// and estimated serialized size without changing the library or file format.
function historyChanged() {
  const stack = view.historyStack
  if (stack.index === stack.entries.length) {
    let remaining = 8 * 1024 * 1024
    for (let i = stack.index - 1; i >= 0; i--) {
      const entry = stack.entries[i]
      entry.chars ??= JSON.stringify(entry.doc === 'layout' ? entry.before : entry.after).length
      remaining -= entry.chars
      if (stack.index - i > 64 || (remaining < 0 && i < stack.index - 1)) {
        stack.entries.splice(0, i + 1)
        stack.index -= i + 1
        break
      }
    }
  }
  button('undo').disabled = !stack.canUndo
  button('redo').disabled = !stack.canRedo
  LT.changed()
}

// MindElixir captures the locale object and renders its menu only once.
function updateLanguage(locale, exportMap) {
  const cn = locale === 'zh-Hans'
  setupToolbar(cn)
  installExport(view, cn, commitLabel, exportMap)
  view.newTopicName = cn ? '新主题' : 'New topic'
  const labels = Object.assign(view.contextMenu.locale, cn ? zh_CN : en)
  const keys = {add_child:'addChild', add_parent:'addParent', add_sibling:'addSibling',
    remove_child:'removeNode', fucus:'focus', unfucus:'cancelFocus', up:'moveUp', down:'moveDown',
    link:'link', 'link-bidirectional':'linkBidirectional', summary:'summary'}
  for (const [id, key] of Object.entries(keys)) {
    const item = button('cm-' + id)
    if (item) item.firstElementChild.textContent = labels[key]
  }
  const tip = view.container.querySelector('.tips')
  if (tip) tip.textContent = labels.clickTips
  const add = button('add-child')
  add.title = cn ? '添加子主题 (Tab)' : 'Add child (Tab)'
  add.setAttribute('aria-label', add.title)
}

function displayTheme({dark, colors}) {
  const root = document.documentElement
  root.classList.toggle('dark', dark)
  root.style.setProperty('--brand', colors.accent || '')
  root.style.setProperty('--surface', colors.panelBackground || '')
  const base = dark ? MindElixir.DARK_THEME : MindElixir.THEME
  const cssVar = {...base.cssVar}
  if (colors.background) cssVar['--bgcolor'] = colors.background
  if (colors.foreground) cssVar['--color'] = colors.foreground
  return {...base, cssVar}
}

const editor = {
  async open({mode,text,locale,dark,settings = {},exportMap}) {
    const cn = locale?.startsWith('zh')
    const data = mode === 'new' ? MindElixir.new(settings.centralTopic?.trim() || (cn ? '中心主题' : 'Central topic')) : decode(text)
    if (mode === 'new') data.direction = MindElixir.RIGHT
    // Keep the serialized palette stable across appearance changes and undo.
    documentTheme = data.theme || (dark ? MindElixir.DARK_THEME : MindElixir.THEME)
    delete data.theme
    unsubscribe?.()
    removeChildButton?.()
    removeLayouts?.()
    view?.destroy()
    view = new MindElixir({
      el: '#map', direction: MindElixir.SIDE, editable: true, allowUndo: true, toolBar: false,
      theme: displayTheme(LT.theme),
      contextMenu: {locale: {...(cn ? zh_CN : en)}}
    })
    setLayoutStyle(view, data)
    await initWithFolding(view, data, cn, () => composing)
    if (settings.zoom && settings.zoom !== 100) view.scale(settings.zoom / 100)
    view.bus.addListener('operation', op => {
      if (op.name === 'beginEdit') editingID = op.target.id
    })
    unsubscribe = view.historyStack.subscribe(historyChanged)
    removeLayouts = installLayouts(view, cn, () => composing)
    removeChildButton = installChildButton(view)
    updateLanguage(locale, exportMap)
    LT.on('languageChanged', next => updateLanguage(next, exportMap))
    LT.on('themeChanged', theme => {
      // Redraw the connectors without recreating topics or blurring the IME.
      view.changeTheme(displayTheme(theme), false)
      view.linkDiv()
    })
    view.selectNode(view.findEle(view.nodeData.id))
    view.container.focus()
  },
  snapshot({reason}) {
    if (reason !== 'checkpoint') commitLabel()
    if (composing) throw Error('IME_BUSY')
    const data = view.getData()
    data.theme = documentTheme
    const input = document.getElementById('input-box')
    if (input) {
      // Preserve the active label for crash recovery without blurring the IME.
      const queue = [data.nodeData]
      while (queue.length) {
        const node = queue.pop()
        if (node.id === editingID) {
          node.topic = input.innerText.trim() || node.topic
          break
        }
        if (node.children) queue.push(...node.children)
      }
    }
    const result = JSON.stringify({format:'lightning-text.mindmap', version:1, data})
    decode(result) // Never save a document this editor cannot reopen.
    return result
  },
  async addChild() {
    commitLabel()
    await view.addChild(view.currentNode ?? view.findEle(view.nodeData.id))
  },
  async addSibling() {
    commitLabel()
    if (view.currentNode?.nodeObj?.id === view.nodeData.id || !view.currentNode) return editor.addChild()
    await view.insertSibling('after', view.currentNode)
  },
  undo() { commitLabel(); view.undo() },
  redo() { commitLabel(); view.redo() },
  dispose() { unsubscribe?.(); removeChildButton?.(); removeLayouts?.(); view?.destroy(); view = null }
}
LT.register(editor)
