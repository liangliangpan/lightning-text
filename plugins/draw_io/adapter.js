// Only the wrapper receives the SDK. The offline editor uses draw.io's embed protocol.
const frame = document.querySelector('iframe')
const send = command => frame.contentWindow.postMessage(JSON.stringify(command), '*')
const invoke = actionName => send({action: 'invokeAction', actionName})
let opening, commit, lastXML, justCommitted = false
let presentation

function applyTheme({dark, colors}) {
  const win = frame.contentWindow
  const ui = win.diagramUI
  win.urlParams.dark = String(Number(dark))
  const style = win.document.body.style
  style.setProperty('--workspace-color', colors.background || '')
  style.setProperty('--ge-panel-color', colors.panelBackground || '')
  style.setProperty('--accent-color', colors.accent || '')
  if (win.Editor.isDarkMode() !== dark) {
    ui.setDarkMode(dark)
    ui.presentation?.ui.setDarkMode(dark)
  }
}

// Presentation controls are created once, outside draw.io's panel rebuild.
function presentationLabels(resources) {
  return ['pages', 'explore', 'close', 'zoomIn', 'zoomOut', 'fit'].map(key =>
    resources.get(key) + (key === 'close' ? ' (Escape)' : ''))
}

function applyLanguage(locale) {
  const win = frame.contentWindow
  const lang = locale === 'zh-Hans' ? 'zh' : 'en'
  if (win.urlParams.lang === lang) return
  // Only read the packaged dictionary. Unlike setAndPersistLanguage this
  // path does not touch localStorage, close dialogs or reset the editor.
  win.mxUtils.get(lang === 'zh' ? 'resources/dia_zh.txt' : 'resources/dia.txt', response => {
    if (LT.locale !== locale || win.urlParams.lang === lang) return
    const before = presentation && presentationLabels(win.mxResources)
    win.mxResources.parse(response.getText())
    win.urlParams.lang = win.mxLanguage = win.mxClient.language = lang
    win.document.documentElement.lang = locale
    win.EditorUi.uiLogKeys = null
    win.diagramUI.fireEvent(new win.mxEventObject('languageChanged'))
    if (presentation && before) {
      const after = presentationLabels(win.mxResources)
      presentation.setAttribute('aria-label', win.mxResources.get('presentationMode'))
      for (const button of presentation.querySelectorAll('button[title]')) {
        const i = before.indexOf(button.title)
        if (i < 0) continue
        button.title = after[i]
        button.setAttribute('aria-label', after[i])
      }
    }
  })
}

// draw.io 32.8.3 opens an in-frame dialog but sends no embed event on
// dismissal. Observe only direct body children, never the diagram's SVG.
async function togglePresentation(report) {
  const win = frame.contentWindow
  const doc = win.document
  if (!win.mxResources || !doc.body) return
  if (presentation) {
    win.diagramUI.presentation.close()
    return
  }
  // Finish a label through the normal snapshot path before the viewer
  // takes its copy. The SDK serializes this with saving and tab changes.
  if (doc.activeElement?.isContentEditable) await this.snapshot({reason: 'save'})
  const label = win.mxResources.get('presentationMode')
  return new Promise(resolve => {
    function finish() {
      observer.disconnect()
      clearTimeout(timeout)
      presentation = null
      report(false)
      resolve()
    }
    const observer = new MutationObserver(() => {
      if (presentation) {
        if (!presentation.isConnected) finish()
        return
      }
      presentation = [...doc.body.children].find(node =>
        node.getAttribute('role') === 'dialog' && node.getAttribute('aria-label') === label)
      if (!presentation) return
      clearTimeout(timeout)
      report(true)
      resolve()
    })
    const timeout = setTimeout(finish, 2000)
    observer.observe(doc.body, {childList: true})
    invoke('presentationMode')
  })
}

function blank(page) {
  const escaped = page.replaceAll('&', '&amp;').replaceAll('"', '&quot;').replaceAll('<', '&lt;')
  return '<mxfile><diagram name="' + escaped + '" id="' + crypto.randomUUID() +
    '"><mxGraphModel><root><mxCell id="0"/><mxCell id="1" parent="0"/></root></mxGraphModel></diagram></mxfile>'
}

// Resizing a window changes the serialized viewport without changing the graph.
function content(xml) {
  return xml.replace(/<mxGraphModel dx="[^"]*" dy="[^"]*"/g, '<mxGraphModel')
}

window.addEventListener('message', event => {
  if (event.source !== frame.contentWindow || typeof event.data !== 'string') return
  let data
  try { data = JSON.parse(event.data) } catch { return }
  switch (data?.event) {
    case 'init':
      if (opening) send({action: 'load', xml: opening.xml, autosave: 1})
      break
    case 'load':
      if (data.error) opening?.reject(Error('INVALID_CONTENT'))
      else if (opening) send({action: 'export', format: 'xml'})
      break
    case 'export':
      if (opening && data.format === 'xml' && data.xml) {
        lastXML = data.xml
        opening.resolve()
        opening = null
      }
      break
    case 'autosave':
    case 'save':
      if (!lastXML || !data.xml) return
      if (data.xml !== lastXML && (data.event === 'autosave' || content(data.xml) !== content(lastXML))) {
        justCommitted = false
        lastXML = data.xml
        LT.changed()
      }
      if (data.event !== 'save') return
      if (commit) {
        // A committed label may advance the revision during snapshot(). The
        // SDK retries within this turn and can reuse the committed XML.
        justCommitted = true
        setTimeout(() => { justCommitted = false }, 0)
        commit(lastXML)
        commit = null
      } else {
        LT.requestSave()
      }
      break
  }
})

LT.register({
  async open({mode, text, settings, locale, dark}) {
    const zh = locale === 'zh-Hans'
    const xml = mode === 'new' ? blank(settings.pageName.trim() || (zh ? '第 1 页' : 'Page-1')) : text
    await new Promise((resolve, reject) => {
      opening = {xml, resolve, reject}
      frame.src = 'index.html?lang=' + (zh ? 'zh' : 'en') + '&dark=' + Number(dark) +
        '&embed=1&proto=json&offline=1&local=1&stealth=1&plugins=0&noExitBtn=1&saveAndExit=0&modified=0'
    })
    frame.contentWindow.document.documentElement.lang = locale
    applyTheme(LT.theme)
    LT.on('themeChanged', applyTheme)
    LT.on('languageChanged', applyLanguage)
  },
  snapshot({reason}) {
    // Presentation Mode creates another draw.io UI in the same frame. A
    // broadcast save there can generate two replies. The underlying model
    // is read-only and any active label was committed before presentation.
    if (presentation) return lastXML
    // draw.io already serializes edits. Never export again for a checkpoint.
    if (reason === 'open' || reason === 'checkpoint' || justCommitted) return lastXML
    // Saving and hiding must finish any in-place label edit before eviction.
    return new Promise(resolve => {
      commit = resolve
      invoke('save')
    })
  },
  togglePresentation,
  invokeAction(name) {
    if (!presentation) invoke(name)
  }
})
