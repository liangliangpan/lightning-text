'use strict'
// Paths belong to the active Host. Remote paths can be copied but must
// never be passed to Finder or opened directly in the web view.
const explorer = (() => {
  let timer, listing = 0, watch, treeRoot
  const cwd = () => workingDir(current) || selected.cwd
  const note = message => el('div','note',message)
  const imageType = /^image\/(?:png|jpe?g|gif|webp|bmp|svg\+xml|avif|x-icon)$/i
  const imagePath = path => /\.(?:png|jpe?g|gif|bmp|webp|avif|ico|svg)$/i.test(path)
  function projectImage(path) {
    if (!imagePath(path)) return false
    try { relative(path); return true } catch { return false }
  }
  function relative(path) {
    const root = cwd()
    if (!root || typeof path !== 'string' || !path || /[\x00-\x1f]/.test(path)) throw Error('AI_FILE_ACCESS')
    const prefix = root==='/' ? '/' : root+'/'
    if (path.startsWith(prefix)) path = path.slice(prefix.length)
    if (path.startsWith('/') || path.startsWith('~/')) throw Error('AI_FILE_ACCESS')
    const parts = []
    for (const segment of path.split('/')) {
      if (segment === '..') {
        if (!parts.pop()) throw Error('AI_FILE_ACCESS')
      } else if (segment && segment !== '.') parts.push(segment)
    }
    return parts.join('/') || '.'
  }
  function language() {
    const field = $('fileQuery')
    field.placeholder = word('searchFiles')
    field.setAttribute('aria-label',field.placeholder)
  }
  async function list(parent, path, query, version) {
    const active = () => version===listing && parent.isConnected && treeRoot===cwd()
    parent.replaceChildren(note(t('Loading…','加载中…')))
    try {
      const result = await api(query?'fileSearch':'fileList',{cwd:treeRoot,path,query})
      if (!active()) return
      const rows = query ? result.entries : result.directory?.entries
      if (!Array.isArray(rows)) throw Error('AI_HOST_UNSUPPORTED')
      const fragment = document.createDocumentFragment()
      for (const entry of rows.slice(0,5000)) {
        let key
        try { key = relative(entry.path) } catch { continue }
        if (key==='.' || (!query && key===path)) continue
        const directory = entry.kind==='directory'
        const item = button(directory?'folder':'file',query?key:nameOf(key),async () => {
          if (!directory) return open(key)
          if (item.getAttribute('aria-expanded')==='true') {
            item.nextElementSibling.remove()
            item.setAttribute('aria-expanded','false')
          } else {
            const nested = el('nav')
            item.after(nested)
            item.setAttribute('aria-expanded','true')
            await list(nested,key,'',version)
          }
        },true)
        item.dataset.path = key
        item.title = key
        if (directory) {
          item.prepend(icon('next'))
          item.setAttribute('aria-expanded','false')
        } else if (file?.path===key) item.setAttribute('aria-current','true')
        fragment.append(item)
      }
      parent.replaceChildren(fragment.childElementCount ? fragment :
        note(query ? t('No files found','未找到文件') : t('Empty folder','空文件夹')))
    } catch (error) {
      if (active()) parent.replaceChildren(note(word(error.message)))
    }
  }
  function refresh() {
    clearTimeout(timer)
    treeRoot = cwd()
    $('fileRoot').textContent = nameOf(treeRoot) || word('workspaceFiles')
    $('fileRoot').title = treeRoot || ''
    $('rootActions').hidden = !treeRoot
    if (!treeRoot) return $('fileRows').replaceChildren(note(t('Select a project first.','请先选择项目。')))
    return list($('fileRows'),'.',$('fileQuery').value.trim(),++listing)
  }
  function show() {
    ++memoryRequest
    panelMode(false)
    $('preview').hidden = $('fileTree').hidden = false
    $('previewBody').hidden = $('fileTools').hidden = true
    $('togglePreview').setAttribute('aria-pressed','true')
    $('treeTab').setAttribute('aria-pressed','true')
    $('filesTab').setAttribute('aria-pressed','false')
    if (narrow()) toggleSidebar(false)
    layoutPanes()
    if (treeRoot!==cwd() || !$('fileRows').children.length) return refresh()
    for (const row of $('fileRows').querySelectorAll('[data-path]'))
      row.setAttribute('aria-current',String(row.dataset.path===file?.path))
  }
  function stop() {
    const old = watch
    watch = null
    if (old && old.host===pageHost) api('fileUnwatch',{subscriptionId:old.id}).catch(()=>{})
  }
  function leave() {
    ++previewCounter
    clearTimeout(timer)
    stop()
    $('treeTab').setAttribute('aria-pressed','false')
    $('fileTree').hidden = $('fileActions').hidden = $('fileContext').hidden = $('fileSave').hidden = true
  }
  function reset() {
    ++listing
    treeRoot = null
    $('fileQuery').value = ''
    $('fileRows').replaceChildren()
    if (file?.workspace || !$('fileTree').hidden) {
      file = null
      files = []
      togglePreview(false,false)
      $('previewBody').replaceChildren()
    }
    leave()
  }
  function tools() {
    $('fileActions').hidden = !file?.path || memoryMode
    $('fileSave').hidden = !file?.workspace || !!file.problem || !file.available
    $('fileContext').hidden = !file?.workspace || !!file.problem
    if (file?.workspace && !watch && visible && !$('preview').hidden) {
      const target = watch = {host:pageHost,id:crypto.randomUUID(),path:file.path}
      api('fileWatch',{cwd:cwd(),path:target.path,subscriptionId:target.id}).then(result=>{
        target.id = result.subscriptionId || target.id
        if (watch!==target) {
          // The panel may close while the initial version is still loading.
          if (target.host===pageHost) api('fileUnwatch',{subscriptionId:target.id}).catch(()=>{})
          return
        }
        const initial = result.initial
        if (initial?.status==='missing' || (initial?.revision && file.revision && initial.revision!==file.revision))
          update({subscriptionId:target.id,version:initial})
      }).catch(()=>{}) // Unversioned hosts can still serve individual files.
    }
  }
  function renderSpecial(body) {
    if (file.problem) body.replaceChildren(note(file.problem))
    else if (file.image) {
      const img = el('img')
      img.alt = nameOf(file.path)
      img.decoding = 'async'
      img.onerror = () => { if (img.parentNode===body) body.replaceChildren(note(word('READ_FAILED'))) }
      img.src = file.image
      body.replaceChildren(img)
    } else if (file.text===undefined) body.replaceChildren(note(t('No preview for this file type.','此类型的文件暂不支持预览。')))
    else if (file.text.length>524288) body.replaceChildren(el('pre','',file.text.slice(0,524288)),
        note(t('Preview truncated. Save a copy to see the full file.','预览已截断，另存到本机可查看完整内容。')))
    else return false
    $('source').hidden = true
    body.scrollTop = 0
    return true
  }
  async function open(input,back=false,live=false) {
    const root = cwd(), path = relative(input), token = ++previewCounter
    if (!live) stop()
    const active = () => token===previewCounter && root===cwd()
    try {
      const {file:doc} = await api('fileRead',{cwd:root,path})
      if (!active()) return
      if (!doc || !Number.isFinite(doc.size) || doc.size>4*1024*1024) throw Error('AI_FILE_LIMIT')
      const next = {path,workspace:true,revision:doc.revision,available:typeof doc.content==='string'}
      if (doc.encoding==='utf-8' && next.available) next.text = doc.content
      if (doc.encoding==='base64' && next.available && imageType.test(doc.mimeType))
        next.image = 'data:'+doc.mimeType+';base64,'+doc.content
      if (!live) {
        rememberFile(next,back)
        raw = false
      }
      file = next
    } catch (error) {
      if (!active()) return
      if (!live) {
        if (error.message==='AI_FILE_LIMIT' && !isRemoteHost() && imagePath(path) && !/\.svg$/i.test(path))
          return openDocument(path,back,true)
        if (file?.workspace && !$('previewBody').hidden && !memoryMode) tools()
        throw error
      }
      file = {path,workspace:true,problem:word(error.message)}
    }
    if (live) {
      const top = $('previewBody').scrollTop
      renderFile()
      $('previewBody').scrollTop = top
    } else {
      scratchpad.leave(false)
      togglePreview(true,false)
    }
  }
  function update(event) {
    if (!watch || event.subscriptionId!==watch.id || watch.path!==file?.path || !visible) return
    if (event.version?.revision && event.version.revision===file.revision) return
    return open(watch.path,false,true)
  }
  function visibility() {
    if (!visible || !$('padView').hidden) { stop(); return }
    if (!$('preview').hidden && !memoryMode && $('tasksView').hidden) {
      if (!$('fileTree').hidden) refresh()
      else if (file?.workspace) attempt(open)(file.path,false,true)
    }
  }
  function pathMenu(anchor, path, keyboard=false) {
    const root=cwd(), epoch=hostEpoch
    if (!path || !root) return
    const full = path.startsWith('/') ? path : root.replace(/\/$/,'')+'/'+path
    const valid = () => epoch===hostEpoch && root===cwd()
    const rows=[]
    if (!isRemoteHost()) rows.push(['reveal',word('reveal'),()=>{
      if (valid() && !isRemoteHost()) return api('revealFile',{path:full})
    }])
    rows.push(['copy',word('copyPath'),async()=>{
      if (!valid()) return
      await api('copy',{text:full})
      notify(t('Path copied','路径已复制'))
    }])
    menu(anchor,rows,keyboard)
  }
  function fileMenu(event) {
    const node=event.target
    let path
    if (node.closest('#fileTree') && !$('fileTree').hidden && treeRoot===cwd()) {
      if (node.closest('input,#reloadFiles')) return
      path=node.closest('[data-path]')?.dataset.path || treeRoot
    } else if (!memoryMode && file && !$('fileTools').hidden && node.closest('#fileTools,#previewBody')) {
      const selection=getSelection()
      if (node.closest('#previewBody') && !selection.isCollapsed && $('previewBody').contains(selection.anchorNode)) return
      path=file.path
    }
    if (!path) return
    event.preventDefault()
    const keyboard=event.type==='keydown' || !(event.clientX || event.clientY)
    pathMenu(keyboard ? node : {left:event.clientX,top:event.clientY,bottom:event.clientY},path,keyboard)
  }
  function bind() {
    $('preview').addEventListener('contextmenu',fileMenu)
    $('preview').addEventListener('keydown',e=>{
      if (e.key==='ContextMenu' || e.shiftKey && e.key==='F10') fileMenu(e)
    })
    $('rootActions').onclick = e=>pathMenu(e.currentTarget,treeRoot,!e.detail)
    $('fileActions').onclick = e=>pathMenu(e.currentTarget,file?.path,!e.detail)
    $('treeTab').onclick = show
    $('reloadFiles').onclick = refresh
    $('fileQuery').oninput = () => {
      ++listing
      clearTimeout(timer)
      timer = setTimeout(refresh,180)
    }
    $('fileSave').onclick = attempt(async () => {
      const result = await api('fileSave',{cwd:cwd(),path:file.path,revision:file.revision})
      if (result.path) notify(t('Copy saved','已另存到本机'))
    })
    $('fileContext').onclick = attempt(() => {
      if (loading || submitting || !file?.workspace || file.problem) return
      if (attachments.length>=8) throw Error('ATTACHMENT_LIMIT')
      const entry = {name:nameOf(file.path),text:cwd()+'/'+file.path}
      if (file.text!==undefined) entry.text += '\n\n'+file.text
      else entry.kind = 'path'
      if (tooLarge(promptText()+'\n\n'+entry.text)) throw Error('DRAFT_TOO_LARGE')
      attachments.push(entry)
      renderContexts()
      editedDraft()
      if (narrow()) togglePreview(false)
      $('prompt').focus()
    })
  }
  return {bind,show,open,projectImage,update,tools,leave,stop,reset,renderSpecial,language,visibility}
})()
