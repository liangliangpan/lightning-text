// Only the wrapper receives the SDK. The offline editor uses draw.io's embed protocol.
const frame = document.querySelector('iframe')
const send = command => frame.contentWindow.postMessage(JSON.stringify(command), '*')
const invoke = actionName => send({action: 'invokeAction', actionName})
let opening, commit, lastXML, justCommitted = false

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
  open({mode, text, settings, locale, dark}) {
    const zh = locale === 'zh-Hans'
    const xml = mode === 'new' ? blank(settings.pageName.trim() || (zh ? '第 1 页' : 'Page-1')) : text
    return new Promise((resolve, reject) => {
      opening = {xml, resolve, reject}
      frame.src = 'index.html?lang=' + (zh ? 'zh' : 'en') + '&dark=' + Number(dark) +
        '&embed=1&proto=json&offline=1&local=1&stealth=1&plugins=0&noExitBtn=1&saveAndExit=0&modified=0'
    })
  },
  snapshot({reason}) {
    // draw.io already serializes edits. Never export again for a checkpoint.
    if (reason === 'open' || reason === 'checkpoint' || justCommitted) return lastXML
    // Saving and hiding must finish any in-place label edit before eviction.
    return new Promise(resolve => {
      commit = resolve
      invoke('save')
    })
  },
  invokeAction: invoke
})
