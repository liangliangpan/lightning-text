'use strict'

const scratchpad = (() => {
  const call = options => LT.ai.request('scratchpad',options)
  const active = () => !$('padView').hidden && visible
  const label = h => h ? hosts.name(h) : t('Unavailable','不可用')
  const time = r => [r.updatedBy,r.updatedAt && new Date(r.updatedAt*1000).toLocaleString()].filter(Boolean).join(' · ')
  let pad, host, target, opening, generation = 0, history = 0, lastConflict
  const sync = (id,input) => call({op:'sync',target:id,input})
  const files = padAttachments(()=>pad,()=>target,sync)
  function language() {
    files.language()
    tip($('padSave'),t('Sync now (⌘S)','立即同步 (⌘S)'))
    tip($('padHistory'),t('Version history','版本历史'))
    tip($('padText'),word('sharedPad'))
    $('padText').placeholder = t('Write a note in Markdown…','用 Markdown 记录想法…')
    lastConflict = null
    if (pad) draw(pad.state())
  }
  function draw(s) {
    const field = $('padText'), status = $('padStatus')
    if (field.value!==s.content) field.value = s.content
    field.disabled = !s.base
    files.draw(s)
    $('padHistory').disabled = !s.base
    $('padOpen').disabled = $('padContext').disabled = !s.content
    $('padSave').disabled = !!s.conflict
    const hostLabel = word('sharedPad')+' · '+label(host)
    if ($('padHost').title!==hostLabel) {
      $('padHost').replaceChildren(el('span','',label(host)),icon('down'))
      tip($('padHost'),hostLabel)
    }
    const warning = s.error || s.conflict || s.cacheError
    const message = s.conflict ? t('Resolve conflicting edits','请处理冲突') :
      s.error.includes('PAD_LIMIT') ? t('Limit 256 KiB','超出 256 KiB 上限') :
      s.cacheError ? t('Local backup failed','本地备份失败') :
      s.saving ? t('Syncing…','同步中…') :
      s.error.includes('UNSUPPORTED') ? t('Host needs an update','请更新此主机') :
      s.error.includes('PAD_NOT_PRIMARY') ? t('Select the primary host','请选择主便笺所在的主机') :
      s.error.includes('PAD_CHANGED') ? t('Host changed · draft held','主机已变更 · 草稿已保留') :
      s.error ? (s.dirty ? t('Local draft · retry','本地草稿 · 重试') : t('Offline · retry','离线 · 重试')) :
      s.dirty ? t('Pending','待同步') : !s.base ? t('Connecting…','连接中…') : t('Synced','已同步')
    status.className = warning ? 'warning' : (s.dirty || !s.base ? 'pending' : '')
    status.textContent = message+(s.base?'  ·  v'+s.base.revision:'')
    status.title = [label(host),s.base && time(s.base),s.error,s.cacheError].filter(Boolean).join('\n')
    $('padSize').textContent = s.dirty ? '' : (pad.size(s.content)/1024).toFixed(1)+' KiB'
    const box = $('padConflict')
    box.hidden = !s.conflict
    if (s.conflict && lastConflict!==s.conflict) {
      versions(false)
      box.replaceChildren(el('strong','',t('Server copy','服务器版本')+' · v'+s.conflict.revision),
        el('pre','',s.conflict.content),button('',t('Use server','采用远端'),()=>pad.resolve('remote'),true),
        button('',t('Keep mine','保留本地'),()=>pad.resolve('mine'),true),
        button('',t('Combine and edit','合并编辑'),()=>pad.resolve('both'),true))
    }
    lastConflict = s.conflict
  }
  function reset() {
    if (pad?.state().dirty) pad.flush()
    files.reset()
    ++generation
    opening = pad = target = host = null
    versions(false)
    $('padText').value = ''
    $('padText').disabled = true
    $('padHost').replaceChildren()
    $('padHost').removeAttribute('title')
    $('padSize').textContent = ''
    $('padConflict').hidden = true
    $('padConflict').replaceChildren()
  }
  async function load(epoch) {
    const config = await call({op:'config'})
    const id = config.target
    const cached = await call({op:'load',target:id})
    if (generation!==epoch) return
    target = id
    host = config.hosts.find(h=>h.id===id)
    pad = createScratchpad({
      request:input=>sync(id,input),
      persist:item=>call({op:'cache',target:id,...item}),
      render:s=>{ if (generation===epoch) draw(s) }
    })
    draw(pad.state())
    await pad.start(cached)
  }
  async function open() {
    if (opening) return opening
    if (pad) return pad.invalidate()
    const epoch = generation
    $('padStatus').textContent = t('Connecting…','连接中…')
    $('padText').disabled = true
    opening = load(epoch).catch(e=>{
      if (generation===epoch) $('padStatus').textContent = t('Sync failed · retry','同步失败 · 重试')
      throw e
    }).finally(()=>{ if (generation===epoch) opening = null })
    return opening
  }
  function show() {
    schedules.close()
    tokenStats.close()
    picker.close()
    explorer.stop()
    if (narrow()) toggleSidebar(false)
    $('padView').hidden = false
    document.body.classList.add('showPad')
    $('hubPad').setAttribute('aria-pressed','true')
    $('padClose').focus({preventScroll:true})
    return open()
  }
  function leave(resume=true) {
    if ($('padView').hidden) return
    $('hubPad').setAttribute('aria-pressed','false')
    document.body.classList.remove('showPad')
    $('padView').hidden = true
    versions(false)
    if (pad?.state().dirty) pad.flush()
    if (resume && !$('preview').hidden) explorer.visibility()
  }
  function back() {
    leave()
    $('prompt').focus({preventScroll:true})
    viewed()
  }
  async function append(text) {
    const epoch = generation
    if ($('padView').hidden) await show()
    else if (!pad) await open()
    if (epoch!==generation) throw Error(t('Host changed. Append again.','同步主机已切换，请重新追加。'))
    if (!pad?.state().base) throw Error('AI_HOST_OFFLINE')
    if (!pad.append(text)) throw Error(t('Note exceeds 256 KiB','便笺不能超过 256 KiB'))
    $('padText').scrollTop = $('padText').scrollHeight
  }
  function context() {
    const field = $('padText')
    const text = field.value.slice(field.selectionStart,field.selectionEnd) || field.value
    if (tooLarge(promptText()+'\n\n'+text)) throw Error('DRAFT_TOO_LARGE')
    attachments.push({name:word('sharedPad')+'.md',text})
    renderContexts()
    editedDraft()
    back()
  }
  async function versions(show) {
    const epoch = ++history
    const box = $('padVersions')
    $('padHistory').setAttribute('aria-pressed',String(show))
    box.hidden = !show
    box.replaceChildren()
    if (!show || !pad?.state().base) return
    const {book} = pad.state().base
    const {items} = await sync(target,{op:'history',book})
    if (epoch!==history) return
    if (!items.length) box.append(el('p','note',t('No previous versions','还没有历史版本')))
    for (const item of items) {
      const row = button('history','v'+item.revision+' · '+time(item),async()=>{
        const {record} = await sync(target,{op:'snapshot',book,revision:item.revision})
        if (epoch!==history) return
        const current = pad.state().base.revision
        box.replaceChildren(button('back',t('History','历史版本'),()=>versions(true),true),
          button('refresh',t('Restore','恢复此版本'),async()=>{
            if (epoch!==history) return
            if (pad.state().dirty || pad.state().base.revision!==current)
              return notify(t('Sync first, then reopen history.','请先同步，再重新打开历史版本。'))
            versions(false)
            await pad.restore(record)
          },true),el('pre','',record.content))
      },true)
      row.append(el('small','',item.preview))
      box.append(row)
    }
  }
  async function select(id) {
    if (id===target) return
    await call({op:'select',target:id})
    if (target && target!==id) event({type:'scratchpadTarget',target:id})
  }
  async function settings(body) {
    const list = el('section','padTargets')
    body.append(el('p','',t('Choose where this Mac and its paired Paseo clients sync notes. On the primary Mac, choose Local. On other Macs, choose that primary Mac.',
      '本机和通过本机连接的 Paseo 客户端共用此同步目标。主设备选择「本机」，其他 Mac 选择该主设备。')),list,
      el('p','note',t('Full Access devices paired here can read and edit the selected note and its history. Switching leaves previous notes in place. Notes stay separate from chats and AI memory.',
      '与本机配对且有完全访问权限的设备可以读写所选便笺、查看历史。切换不会迁移旧内容。便笺独立于会话和 AI 记忆。')))
    const config = await call({op:'config'})
    function paint(items,current) {
      if (!list.isConnected) return
      list.replaceChildren(...items.map(h=>{
        const row = button(h.id===current?'check':'pad',label(h),async()=>{
          await select(h.id)
          paint(items,h.id)
        },true)
        row.setAttribute('aria-pressed',String(h.id===current))
        row.append(el('small',h.connected?'online':'',h.connected?t('Connected','已连接'):t('Offline','离线')))
        return row
      }))
    }
    paint(config.hosts,config.target)
    await files.settings(body)
  }
  function event(e) {
    if (e.type==='scratchpadTarget') {
      if (e.target!==target) {
        reset()
        if (active()) return open()
      }
    } else if (e.type==='visibility') {
      if (e.visible && !$('padView').hidden) return open().catch(report)
      if (pad?.state().dirty) return pad.flush()
    } else if (e.type==='hosts' && target) {
      const previous = host
      host = e.hosts?.find(h=>h.id===target)
      if (previous?.connected!==host?.connected || previous?.name!==host?.name) {
        draw(pad.state())
        if (host?.connected && !previous?.connected && (active() || pad.state().dirty)) return pad.invalidate()
      }
    } else if (e.type==='scratchpad' && active() && pad && (e._host || 'local')===target) {
      return pad.invalidate(e)
    }
  }
  function bind() {
    files.bind()
    $('hubPad').onclick = ()=>$('padView').hidden ? show().catch(report) : back()
    $('padClose').onclick = back
    $('padText').oninput = e=>pad?.edit(e.target.value)
    $('padText').onblur = ()=>{ if (pad?.state().dirty) pad.flush() }
    $('padContext').onclick = attempt(context)
    $('padOpen').onclick = attempt(()=>api('insert',{text:$('padText').value,preview:true}))
    $('padHistory').onclick = attempt(()=>versions($('padVersions').hidden))
    $('padSave').onclick = attempt(()=>pad ? pad.flush() : open())
    $('padHost').onclick = attempt(async()=>{
      const c = await call({op:'config'})
      menu($('padHost'),c.hosts.map(h=>[h.id===c.target?'check':'pad',label(h),()=>select(h.id)]))
    })
    window.addEventListener('focus',attempt(()=>{ if (active()) return open() }))
    window.addEventListener('pagehide',()=>{ if (pad?.state().dirty) pad.flush() })
  }
  return {language,bind,leave,append,event,settings}
})()
