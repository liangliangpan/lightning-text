'use strict'

// Build the transfer entirely on this Mac. Opening a preview never calls a model.
function transferTargets() {
  return providers.filter(p=>p.available && p.id!==current.provider && harnessPrefs.displayed(p))
}
function branchOptions(anchor,seq) {
  if (!isRemoteHost() && !continuity) throw Error('AI_RESTART_REQUIRED')
  const targets=transferTargets()
  if (!targets.length) return isRemoteHost() ? undefined : forkChat(seq)
  const id=current.id, epoch=hostEpoch
  const here=()=>id===current?.id && epoch===hostEpoch
  menu(anchor,[
    ...(isRemoteHost()?[]:[['fork',t('Branch with ','使用原 Harness 分支 · ')+(selectedProvider()?.name||current.provider),()=>here() && forkChat(seq)]]),
    ...targets.map(p=>[null,t('Continue with ','继续对话 · ')+p.name,()=>here() && handoff(p,seq)])
  ])
  targets.forEach((p,i)=>$('menu').children[i+(isRemoteHost()?0:1)].prepend(harnessIcon(p.id)))
}

// Extract important messages without a second model call. Keep the first
// goal, recent user changes, plans, tool outcomes, and the final answer.
function digest(rows) {
  const head=(s,n)=>s.length<=n ? s : s.slice(0,n)+' … '+s.slice(-Math.min(n/2,800))
  const section=(label,list,n)=>list.length ? label+'\n'+list.map(m=>head(m.text,n)).join('\n') : ''
  const users=rows.filter(m=>m.role==='user')
  const last=(roles,k)=>rows.filter(m=>roles.includes(m.role)).slice(-k)
  return [
    section(t('Goal and recent requests','目标与最近要求'),[...new Set([...users.slice(0,1),...users.slice(-3)])],1200),
    section(t('Prior context and plan','此前交接与计划'),last(['handoff','plan','summary'],3),1000),
    section(t('Recent changes, checks and errors','最近改动、检查与错误'),last(['tool','error'],6),600),
    section(t('Latest replies','最近回复'),last(['assistant'],2),2400)
  ].filter(Boolean).join('\n\n')
}

function reviewDialog(title,detail) {
  const sheet=el('dialog','reviewSheet'), heading=el('strong','',title)
  const note=el('p','',detail), text=el('textarea'), bar=el('footer')
  sheet.setAttribute('aria-label',title)
  text.spellcheck=false
  text.setAttribute('aria-label',title)
  const cancel=button(null,word('cancel'),()=>sheet.close(),true)
  const ok=el('button','primary')
  bar.append(cancel,ok)
  sheet.append(heading,note,text,bar)
  document.body.append(sheet)
  sheet.onclose=()=>sheet.remove()
  return {sheet,text,bar,note,ok}
}
async function handoff(p,seq) {
  const id=current.id, epoch=hostEpoch, remote=isRemoteHost()
  if (fullAccess(selectedProvider(),current.mode ?? selected.mode) && !p.fullAccessMode) throw Error('AI_FULL_ACCESS_UNAVAILABLE')
  const {sheet,text,bar,note,ok}=reviewDialog(t('Continue with ','继续对话 · ')+p.name,
    t('Loading local history…','正在读取本地历史…'))
  const valid=()=>sheet.open && epoch===hostEpoch && current?.id===id
  text.disabled=ok.disabled=true
  ok.textContent=t('Create branch','创建分支')
  sheet.showModal()
  try {
    const limit=512*1024-(remote?1024:0), encoder=new TextEncoder()
    let before=seq+1, bytes=0, rows=[], full='', more=true, firstPage=remote
    while (more && valid()) {
      // A remote timeline uses projected sequence ranges. Start with the
      // already rendered messages, then page with the server-issued cursor.
      const page=firstPage ? {messages:[...messages.values()].filter(m=>m.seq<=seq),more:!$('more').hidden} :
        await api('history',{id,before,limit:100})
      firstPage=false
      if (!valid()) return
      const first=page.messages[0]?.seq
      if (!Number.isSafeInteger(first) || first<0 || first>=before) throw Error('AI_BRANCH_TOO_LARGE')
      before=first
      more=page.more
      const part=page.messages.map(m=>'['+m.role+']\n'+m.text+'\n\n').join('')
      bytes+=encoder.encode(part).length
      if (bytes<=limit) full=part+full
      rows=page.messages.concat(rows)
      if (bytes>limit) {
        if (!remote) rows=(await api('history',{id,before:seq+1,brief:true})).messages
        break
      }
    }
    if (!valid()) return
    const choices=el('section','transferChoices')
    const drafts=[digest(rows),bytes<=limit ? full.trimEnd() : '']
    let index=bytes>12000 ? 0 : 1
    const check=()=>{ok.disabled=!text.value.trim() || encoder.encode(text.value).length>limit}
    function show(i) {
      drafts[index]=text.value
      index=i
      text.value=drafts[i]
      for (const b of choices.children) b.setAttribute('aria-pressed',String(b===choices.children[i]))
      check()
    }
    text.value=drafts[index]
    text.disabled=false
    text.oninput=check
    choices.append(button(null,t('Smart summary','智能摘要'),()=>show(0),true),
      button(null,t('Full history','完整历史'),()=>show(1),true))
    choices.lastChild.disabled=bytes>limit
    sheet.insertBefore(choices,text)
    note.textContent=(fullAccess(selectedProvider(),current.mode ?? selected.mode) ? 'Full Access · ' : '')+
      (bytes>limit?t('History exceeds 512 KiB. ','完整历史超过 512 KiB。'):'')+
      (remote ? t('Review the available context. It will appear in a draft on this Mac. Add instructions before sending.',
        '请核对可用的历史内容。交接内容将写入本机上的远端会话草稿，请补充指令后再发送。') :
        t('Review the local extract and remove sensitive details. Only the text below goes with your next message. Global memory still applies.',
        '本地提取，请删去敏感内容。下次发送消息时仅附带以下交接内容，仍会加载全局记忆。'))
    show(index)
    ok.onclick=attempt(async()=>{
      if (!valid() || ok.disabled) return
      sheet.close()
      const target=transferTargets().find(item=>item.id===p.id)
      if (!target) throw Error('AI_PROVIDER_UNAVAILABLE')
      await forkChat(seq,{provider:p.id,handoff:text.value,...harnessPrefs.defaults(target)})
    })
  } catch(e) { sheet.close();throw e }
}

// Only subscribe to agent summaries. Remote events invalidate one host at a
// time. Superseded connections cannot repopulate the menu after disconnect.
function taskSources(render) {
  let onlyCurrent=false, signature='', jump
  const cache=new Map()
  function invalidate(id) {
    const slot=cache.get(id)
    if (!slot || slot.timer) return
    if (slot.busy) { slot.dirty=true; return }
    slot.timer=setTimeout(async()=>{
      slot.timer=null
      if (!visible || cache.get(id)!==slot) return
      slot.busy=true
      try {
        const data=await api('hostTasks',{id})
        slot.rows=(data.sessions||[]).map(row=>({...row,host:id}))
        slot.failed=false
      } catch {
        slot.rows=[]
        slot.failed=true
      } finally {
        slot.busy=false
        if (slot.dirty) {slot.dirty=false;invalidate(id)}
        if (visible && cache.get(id)===slot) render()
      }
    },100)
  }
  function sync(force=false) {
    const online=hosts.online()
    const key=JSON.stringify([pageHost,onlyCurrent,online.map(h=>[h.id,h.name])])
    if (key===signature && !force) return
    signature=key
    const others=online.filter(h=>h.id!==pageHost && !onlyCurrent)
    for (const [id,slot] of cache) if (!others.some(h=>h.id===id)) {
      clearTimeout(slot.timer)
      cache.delete(id)
    }
    for (const h of others) {
      if (!cache.has(h.id)) cache.set(h.id,{rows:[]})
      invalidate(h.id)
    }
    render()
  }
  const failed=()=>Array.from(cache.values()).some(s=>s.failed)
  function scopeControl(body) {
    if (hosts.online().length>1 || cache.size) {
      const scope=button('',onlyCurrent?t('This host','当前主机'):t('All hosts','全部在线主机'),()=>{
        onlyCurrent=!onlyCurrent
        sync()
        return api('taskScope',{onlyCurrentHost:onlyCurrent})
      },true)
      scope.className='taskScope'
      scope.setAttribute('role','menuitemcheckbox')
      scope.setAttribute('aria-checked',String(!onlyCurrent))
      scope.append(icon('next'))
      body.append(scope)
    }
    if (failed()) body.append(button('',t('Some hosts unavailable · Retry','部分主机不可用 · 重试'),()=>sync(true),true))
  }
  async function activate(host,id) {
    jump={host,id}
    try { await hosts.jump(host) } finally { jump=null }
  }
  return {sync,invalidate,scopeControl,activate,scope:value=>{onlyCurrent=!!value},
    key:()=>[signature,failed()],multiple:()=>!!cache.size,
    destination:host=>jump?.host===host ? jump.id : null,
    rows:rows=>cache.size ? rows.concat(...Array.from(cache.values(),slot=>slot.rows)) : rows}
}
const queuedTask=s=>s.status==='queued' || s.queuedOnly
function taskLabel(s) {
  if (s.asking) return t('Question','待回答')
  if (s.status==='waiting' || s.childRequest) return t('Approval','待授权')
  if (queuedTask(s)) return t('Queued','排队中')
  if (s.status==='error') return t('Failed','失败')
  if (s.status==='interrupted') return t('Interrupted','已中断')
  return ''
}

function renderRecovery() {
  const panel=$('recovery')
  const stopped=['interrupted','error'].includes(current?.status)
  panel.hidden=!stopped || !hostOnline || !continuity || isRemoteHost() || !!permission
  if (panel.hidden) return
  const review=button('history',t('Review & continue','查看进度并继续'),recoverTask,true)
  review.disabled=loading || submitting || !!current.jobs
  panel.replaceChildren(el('span','',taskLabel(current)),review)
}
async function recoverTask() {
  const epoch=hostEpoch, id=current.id
  const snapshot=await api('history',{id,brief:true})
  if (epoch!==hostEpoch || id!==current?.id) return
  const through=snapshot.messages.at(-1)?.seq
  if (!through || !['interrupted','error'].includes(snapshot.status)) throw Error('AI_RECOVERY_STALE')
  const {sheet,text,bar,ok,note}=reviewDialog(taskLabel(current)+' · '+current.title,'')
  const plan=digest(snapshot.messages)
  const native=el('input'), label=el('label','nativeResume',t('Resume original session','续接原生会话'))
  native.type='checkbox'
  native.checked=snapshot.native
  native.disabled=!snapshot.native
  label.prepend(native)
  text.value=plan
  sheet.insertBefore(label,text)
  const instruction=el('textarea','recoveryInstruction')
  instruction.setAttribute('aria-label',t('Continuation request','继续任务指令'))
  instruction.value=t('Continue the interrupted task. First check actual files, tests and external results. Only finish missing work. Do not repeat completed actions or assume pending approvals. Verify before committing, pushing or publishing.',
    '请继续上次任务。先核实文件、测试和外部执行结果，只完成剩余工作。不要重复已完成的操作或假定待授权请求已获批准。提交、推送或发布前先核实当前状态。')
  sheet.insertBefore(instruction,bar)
  function update() {
    text.readOnly=native.checked
    note.textContent=native.checked ? t('Review the last recorded progress. Only the continuation request below will be sent to the original session.',
      '请核对最后记录的进度。只向原生会话发送下方的继续指令。') :
      t('Start a new harness session with this editable local summary. Check for omitted steps. The original transcript stays here.',
      '使用可编辑的本地摘要新建底层会话，请核对是否有遗漏。保留当前对话和原始记录。')
    ok.disabled=!instruction.value.trim() || (!native.checked && (!text.value.trim() || tooLarge(text.value))) ||
      tooLarge(instruction.value) || !selectedProvider()?.available
    ok.textContent=t('Continue task','继续任务')
  }
  native.onchange=text.oninput=instruction.oninput=update
  update()
  ok.onclick=attempt(async()=>{
    if (!sheet.open || ok.disabled || epoch!==hostEpoch || current?.id!==id) return
    sheet.close()
    if (busy(current)) throw Error('AI_RECOVERY_STALE')
    await send(instruction.value,{through,context:native.checked?undefined:text.value})
  })
  sheet.showModal()
}
