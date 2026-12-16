import MindElixir from './vendor/MindElixir.js'

const {SIDE, RIGHT, LEFT, DOWN} = MindElixir
const layouts = [
  {id:'balanced', direction:SIDE, en:'Balanced', zh:'双向展开'},
  {id:'right', direction:RIGHT, en:'Left to right', zh:'从左到右'},
  {id:'left', direction:LEFT, en:'Right to left', zh:'从右到左'},
  {id:'down', direction:DOWN, en:'Top to bottom', zh:'自上而下'},
  {id:'compact', direction:SIDE, compact:true, en:'Compact', zh:'紧凑双向'}
]

// Tiny topology previews share a single set of branches. All coordinates and
// colors come from the presets, never from the document.
function preview({direction, compact}) {
  const branch = compact ? 'M20 13H14V5H6M14 13H6M14 13V21H6' : 'M20 13C12 13 16 6 6 6M20 13C12 13 16 20 6 20'
  const tips = compact ? 'M4 5h4M4 13h4M4 21h4' : 'M4 6h4M4 20h4'
  const side = flip => `<g transform="${flip ? 'translate(40 0) scale(-1 1)' : ''}">
    <path d="${branch}" stroke="currentColor"/><path d="${tips}" stroke-width="4" stroke="${flip ? '#159e90' : '#e48947'}"/></g>`
  let x = 20, y = 13, branches
  if (direction === DOWN) {
    y = 5
    branches = '<path d="M20 5V13H6V21M20 13H34V21M20 13V21" stroke="currentColor"/><path d="M4 21h4M18 21h4M32 21h4" stroke="#159e90" stroke-width="4"/>'
  } else if (direction === SIDE) {
    branches = side(false) + side(true)
  } else {
    x = direction === LEFT ? 34 : 6
    branches = `<g transform="${direction === LEFT ? 'translate(40 0) scale(-1 1)' : ''}">
      <path d="M6 13C17 13 13 6 22 6H36M6 13C17 13 13 20 22 20H36" stroke="currentColor"/>
      <path d="M20 6h5M20 20h5" stroke="#159e90" stroke-width="5"/>
      <path d="M33 6h3M33 20h3" stroke="#e48947" stroke-width="3"/></g>`
  }
  return `<svg aria-hidden="true" viewBox="0 0 40 26" fill="none" stroke-linecap="round" stroke-linejoin="round" stroke-width="1.6">
    ${branches}<rect x="${x-5}" y="${y-4}" width="10" height="8" rx="3" fill="var(--brand)"/></svg>`
}

export function setLayoutStyle(map, {direction = SIDE, compact = false}) {
  const layout = layouts.find(l => l.direction === direction && !!l.compact === compact)
    ?? layouts.find(l => l.direction === direction) ?? layouts[0]
  map.nodes.dataset.layout = layout.id
  map.alignment = direction === SIDE ? 'root' : 'nodes'
  return layout
}

export function installLayouts(map, cn, isComposing) {
  const group = document.getElementById('layouts')
  function translate(cn) {
    group.setAttribute('aria-label', cn ? '布局风格' : 'Layout')
    layouts.forEach((layout, index) => {
      const item = group.children[index]
      item.title = cn ? layout.zh : layout.en
      item.setAttribute('aria-label', item.title)
    })
  }
  group.replaceChildren()
  for (const layout of layouts) {
    const item = document.createElement('button')
    item.dataset.layout = layout.id
    item.setAttribute('role', 'radio')
    item.innerHTML = preview(layout)
    item.onclick = () => choose(layout)
    group.append(item)
  }
  translate(cn)
  const stop = LT.on('languageChanged', locale => translate(locale === 'zh-Hans'))
  function sync() {
    const layout = setLayoutStyle(map, map)
    for (const item of group.children) {
      const active = item.dataset.layout === layout.id
      item.setAttribute('aria-checked', String(active))
      item.tabIndex = active ? 0 : -1
    }
  }
  group.onkeydown = event => {
    if (isComposing() || event.isComposing || event.altKey || event.metaKey || event.ctrlKey) return
    if (event.key === 'Escape') { map.container.focus(); return }
    const n = layouts.length, i = [...group.children].indexOf(event.target)
    const next = {ArrowLeft:i+n-1, ArrowUp:i+n-1, ArrowRight:i+1, ArrowDown:i+1, Home:0, End:n-1}[event.key]
    if (next === undefined || i < 0) return
    event.preventDefault()
    choose(layouts[next % n], true)
    group.children[next % n].focus()
  }

  // The engine's node diff omits map-wide layout changes. Record those as
  // small, independent steps in the same undo stack, without cloning the tree.
  function apply({direction, compact, unassigned}) {
    const selected = map.currentNodes.map(node => node.nodeObj.id)
    map.direction = direction
    map.compact = compact
    // SIDE assigns missing branch directions on first layout. Undo must
    // restore the exact saved state, including branches created in other modes.
    for (const i of unassigned ?? []) delete map.nodeData.children[i].direction
    map.changeTheme(map.theme, false)
    sync()
    map.refresh()
    map.toCenter()
    if (selected.length) {
      map.selectNodes(selected.map(id => map.findEle(id)))
      map.scrollIntoView(map.currentNode)
    }
  }
  function choose({direction, compact = false}, keyboard = false) {
    if (isComposing() || map.isFocusMode) return
    document.getElementById('input-box')?.blur()
    if (!keyboard) map.container.focus()
    if (direction === map.direction && compact === !!map.compact) return
    const before = {direction:map.direction, compact:map.compact}
    if (direction === SIDE && map.direction !== SIDE) {
      before.unassigned = []
      map.nodeData.children?.forEach((node, i) => {
        if (node.direction === undefined) before.unassigned.push(i)
      })
    }
    const after = {direction, compact}
    apply(after)
    map.historyStack.push('layout', before, after)
  }
  map.historyStack.register('layout', (entry, action) => apply(action === 'undo' ? entry.before : entry.after))
  // Route the engine's existing direction shortcuts through the same history.
  map.container.addEventListener('keydown', event => {
    if (event.target !== map.container || !(event.ctrlKey || event.metaKey) || event.altKey || event.isComposing) return
    const index = {ArrowUp:0, ArrowRight:1, ArrowLeft:2}[event.key]
    if (index === undefined) return
    event.preventDefault()
    event.stopImmediatePropagation()
    choose(layouts[index])
  }, true)
  function availability() {
    const disabled = !!map.isFocusMode
    if (group.firstElementChild.disabled !== disabled)
      for (const item of group.children) item.disabled = disabled
  }
  map.bus.addListener('linkDiv', availability)
  availability()
  sync()
  return () => {
    map.bus.removeListener('linkDiv', availability)
    stop()
    group.onkeydown = null
    group.replaceChildren()
  }
}
