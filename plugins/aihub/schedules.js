'use strict'

// The selected host owns recurrence and execution. Read only while this view
// is visible, and keep an inspected revision until the editor closes.
const schedules = (() => {
  const labels = {
    title:['Schedules','定时任务'],add:['New schedule','新建任务'],edit:['Edit schedule','编辑任务'],details:['Schedule details','任务详情'],
    account:['Codex account','Codex 账号'],manage:['Manage in ChatGPT','在 ChatGPT 中管理'],
    how:['Copy the request, run it in ChatGPT and paste its JSON reply here. Import replaces this Mac’s read-only snapshot. Paste [] to clear it.','复制下方指令，发给 ChatGPT，将返回的 JSON 粘贴到这里。导入会替换本机的只读快照。粘贴 [] 可清空。'],
    copyInstructions:['Copy request','复制指令'],import:['Replace snapshot','更新快照'],
    unknown:['Unknown','未知'],AI_SCHEDULE_SOURCE:['Check that Paseo is running and retry.','请检查 Paseo 是否正在运行，再重试。'],
    statuses:['All statuses','全部状态'],active:['Active','已启用'],paused:['Paused','已暂停'],completed:['Completed','已完成'],
    running:['Running','执行中'],succeeded:['Succeeded','成功'],failed:['Failed','失败'],
    name:['Name (optional)','任务名称（可选）'],prompt:['Prompt','任务指令'],target:['Run in','执行方式'],
    newChat:['New chat each run','每次新建对话'],chat:['Existing chat','已有对话'],archive:['Archive the chat when finished','执行完成后归档对话'],
    repeat:['Schedule','重复方式'],every:['Fixed interval','固定间隔'],minutes:['Interval in minutes','间隔分钟数'],
    cron:['Cron expression','Cron 表达式'],timezone:['Time zone','时区'],
    cronHelp:['Minute, hour, day, month, weekday (0–6, Sunday first). An empty time zone uses UTC.',
      '依次为分、时、日、月、星期（0–6，周日为 0）。时区留空使用 UTC。'],
    maxRuns:['Maximum runs','最多执行次数'],expires:['Ends at (local time)','截止时间（本机时间）'],
    hint:['To run AI Hub schedules after quitting, enable Keep running in Settings → Background service.',
      '如需退出应用后继续运行 AI Hub 任务，请在设置 → 后台服务中启用常驻。'],
    emptyPrompt:['Enter a prompt for this task.','请填写任务指令。'],
    maxInvalid:['Use a positive whole number or leave the limit blank.','次数须为正整数，留空表示不限。'],
    modeRequired:['Select a mode supported by this host.','请选择此 Host 支持的运行模式。'],
    AI_HOST_UNSUPPORTED:['This host does not support schedules. Try another host or update the server.',
      '此 Host 不支持定时任务，请切换 Host 或升级服务器。'],
    AI_SCHEDULE_CADENCE:['Enter an interval of at least one minute or a valid five-field cron expression.','间隔至少为 1 分钟，Cron 表达式需要 5 个有效字段。'],
    AI_SCHEDULE_TIMEZONE:['Enter a time zone such as Asia/Shanghai.','请填写有效时区，如 Asia/Shanghai。'],
    AI_SCHEDULE_EXPIRED:['Choose an end time in the future.','请选择未来的截止时间。'],
    AI_SCHEDULE_CONFLICT:['This schedule changed. Close and reopen it before editing.','此任务已变更，请关闭后重新打开再编辑。'],
    AI_SCHEDULE_NOT_FOUND:['This schedule no longer exists.','此任务已被删除。'],
    AI_SCHEDULE_TARGET:['Check the chat, harness, mode and working directory.','请检查会话、Harness、运行模式和工作目录。']
  }
  const label = key => Object.hasOwn(labels,key) ? t(...labels[key]) : word(key)
  const problem = err => Object.hasOwn(labels,err.message) || Object.hasOwn(words,err.message) ?
    label(err.message) : t('Could not load or save this schedule. Please try again.','无法加载或保存定时任务，请重试。')
  const isOpen = () => !$('scheduleView').hidden
  const dialog = () => $('scheduleDialog')
  const field = id => $('schedule'+id)
  const value = id => field(id).value
  const provider = id => providers.find(p=>p.id===id)
  const session = id => chats.get(id)
  const elevated = mode => /full.?access|yolo|bypass|danger|unrestricted|autopilot/i.test(mode)
  let dates
  function time(iso) {
    if (!iso || !Number.isFinite(Date.parse(iso))) return '—'
    dates ||= new Intl.DateTimeFormat(LT.locale,{year:'numeric',month:'short',day:'numeric',hour:'2-digit',minute:'2-digit'})
    return dates.format(new Date(iso))
  }
  function localDate(iso) {
    if (!iso || !Number.isFinite(Date.parse(iso))) return ''
    const d = new Date(iso)
    return new Date(+d-d.getTimezoneOffset()*60000).toISOString().slice(0,16)
  }
  let epoch = -1, listing = 0, editing = 0, rows = [], harness = '', item, saving = false, listError
  let chats = new Map(), origin = '', external = {}
  const live = () => isOpen() && epoch===hostEpoch
  const title = s => s.name || (s.prompt || '').trim().split('\n',1)[0].slice(0,100)
  function cadence(c) {
    if (c.type==='cron') return c.expression+' · '+(c.timezone || 'UTC')
    const every = c.everyMs
    const [amount,unit] = every%3600000===0 ? [every/3600000,t('h','小时')] :
      every%60000===0 ? [every/60000,t('min','分钟')] : [every/1000,t('s','秒')]
    return t('Every ','每 ')+amount+' '+unit
  }
  const fromCodex = s => s?.source==='codex' || s?.source==='account'
  const sourceName = key => ({hub:'AI Hub',codex:t('Codex local','本地 Codex'),account:t('Codex snapshot','Codex 快照'),paseo:'Paseo'})[key]
  const snapshotAt = () => external.savedAt ? t('Read-only snapshot saved ','只读快照更新于 ')+time(external.savedAt) :
    t('Account schedules are not synced automatically.','账号任务不会自动同步。')
  const matches = (s,key) => !key || (key==='codex' ? fromCodex(s) : s.source===key)
  function sources() {
    const remote=isRemoteHost(), nav=field('Origins'), issues=field('Issues')
    field('Sources').hidden=remote
    issues.hidden=remote || !external.issues?.length
    nav.replaceChildren()
    if (remote) return
    if (!issues.hidden) issues.textContent=t('Could not load all schedules from ','部分任务读取失败 · ')+external.issues.map(sourceName).join(', ')
    for (const [key,name] of [['',t('All sources','全部来源')],['hub','AI Hub'],['codex','Codex'],['paseo','Paseo']]) {
      const b=el('button','',name)
      b.dataset.origin=key
      b.append(el('small','',String(rows.filter(s=>matches(s,key)).length)))
      b.setAttribute('aria-pressed',String(origin===key))
      b.onclick=()=>{origin=key; render()}
      nav.append(b)
    }
    tip(field('Account'),snapshotAt())
  }
  function render() {
    sources()
    const list = field('List'), nav = field('Harnesses'), info = field('Info')
    const query = value('Filter').trim().toLowerCase(), status = value('Status')
    const focus = document.activeElement?.dataset
    const active = focus?.id, filter = focus?.filter
    const names = new Map(providers.map(p=>[p.id,p.name]))
    const unknown = t('Unknown harness','未知 Harness')
    const data = rows.map(s=>{
      const dest = s.target.type==='agent' ? (s.source==='hub' && chats.get(s.target.agentId)) : s.target.config
      const id = dest?.provider || '?'
      if (!names.has(id)) names.set(id,id==='?' ? unknown : id)
      const path = s.target.type==='agent' ? dest?.title || label('chat') : dest?.cwd
      return {s,id,path}
    })
    if (harness && !names.has(harness)) harness=''
    nav.replaceChildren()
    for (const [id,text] of [['',t('All','全部')],...names]) {
      const b = el('button')
      if (id) b.append(harnessIcon(id))
      b.append(el('span','',text))
      b.dataset.filter=id
      b.setAttribute('aria-pressed',String(harness===id))
      b.onclick=()=>{ harness=id; render() }
      nav.append(b)
      if (id===filter) b.focus({preventScroll:true})
    }
    list.replaceChildren()
    for (const {s,id,path} of data) {
      const name = names.get(id)
      if (!matches(s,origin) || (harness && harness!==id) || (status && status!==s.status)) continue
      if (query && ![s.name,s.prompt,name,path].some(v=>String(v || "").toLowerCase().includes(query))) continue
      const row = el('button','scheduleRow')
      row.dataset.id=s.id
      row.dataset.status=s.status
      row.setAttribute('aria-haspopup','dialog')
      row.dataset.source=s.source
      row.onclick=()=>inspect(s)
      const detail = el('span','scheduleSummary'), who = el('small')
      const where = s.target.type==='agent' ? path : path ? folderLabel(path) : s.model
      if (!isRemoteHost()) who.append(el('span','origin',sourceName(s.source)))
      who.append(harnessIcon(id),el('span','',[name,where].filter(Boolean).join(' · ')))
      who.title = [name,path].filter(Boolean).join(' · ')
      detail.append(el('strong','',title(s)),who)
      const statusLine = el('span','scheduleTiming')
      statusLine.append(el('b','',label(s.status)),el('small','',fromCodex(s) ? s.rule || '—' : cadence(s.cadence)))
      const dates = el('span','scheduleDates')
      dates.append(el('span','',t('Next ','下次 ')+time(s.nextRunAt)),el('small','',t('Last ','上次 ')+time(s.lastRunAt)))
      row.append(detail,statusLine,dates,icon('next'))
      list.append(row)
      if (s.id===active && s.source===focus?.source) row.focus({preventScroll:true})
    }
    info.hidden = !!list.children.length && !listError
    info.textContent = listError ? problem(listError) : rows.length ? t('No matching schedules','没有符合条件的任务') :
      t('No schedules yet. Create one to send a recurring prompt.','暂无定时任务。新建任务后，Host 会按计划发送指令。')
    field('Filters').hidden = !!listError
    field('Add').disabled = !!listError
    field('Hint').hidden = isRemoteHost() || !!listError || (!!origin && origin!=='hub')
  }
  async function refresh() {
    if (!live()) return
    const token = ++listing
    field('Refresh').disabled=true
    try {
      const [result,catalog] = await Promise.all([
        api('schedule',{op:'list'}),
        isRemoteHost() ? {} : api('externalSchedules',{op:'list'}).catch(()=>({issues:['codex','account','paseo']}))
      ])
      if (token!==listing || !live()) return
      // A sidebar search can hide the chat referenced by an existing task.
      const all = $('search').value.trim() ? (await api('state')).sessions : sessions
      if (token!==listing || !live()) return
      chats = new Map(all.map(s=>[s.id,s]))
      external=catalog
      rows=result.schedules.map(s=>({...s,source:'hub'})).concat(catalog.schedules || [])
      listError=null
    } catch (e) {
      if (token!==listing || !live()) return
      rows=[]
      external={}
      listError=e
    }
    field('Refresh').disabled=false
    render()
  }
  function close() {
    if (!isOpen()) return
    ++listing
    ++editing
    dismiss()
    field('View').hidden=true
    document.body.classList.remove('showSchedules')
    $('hubSchedules').setAttribute('aria-pressed','false')
    field('List').replaceChildren()
    field('Harnesses').replaceChildren()
    rows=[]
    field('Import').close()
    field('Sources').hidden=field('Issues').hidden=true
    field('Origins').replaceChildren()
    external={}
    origin=''
    chats.clear()
    field('Filter').value=field('Status').value=harness=''
    listError=null
    epoch=-1
  }
  function open() {
    scratchpad.leave()
    if (typeof tokenStats !== 'undefined' && tokenStats.isOpen()) tokenStats.close()
    if (isOpen() && !live()) close()
    if (!isOpen()) {
      epoch=hostEpoch
      if (narrow()) toggleSidebar(false)
      field('View').hidden=false
      field('Add').disabled=true
      field('Filters').hidden=field('Hint').hidden=true
      field('Info').hidden=false
      field('Info').textContent=t('Loading schedules…','正在加载定时任务…')
      document.body.classList.add('showSchedules')
      $('hubSchedules').setAttribute('aria-pressed','true')
      field('Close').focus({preventScroll:true})
    }
    return refresh()
  }

  function options(key,choices,choice) {
    const node=field(key)
    node.replaceChildren(...choices.map(([v,text])=>new Option(text,v)))
    if (choice && !choices.some(([v])=>v===choice)) node.add(new Option(choice,choice))
    if (choice!=null) node.value=choice
  }
  function effort(chosen) {
    const p=provider(value('Provider'))
    const list=p?.modelEfforts?.[value('Model') || p.preferredModel] || p?.efforts || []
    options('Effort',[['',t('Default','默认')],...list.map(x=>[x,x])],chosen)
  }
  function models(cfg={}) {
    const p=provider(value('Provider'))
    const modes=p?.chatModes || p?.modes || []
    const safe=['read-only','plan','ask'].find(mode=>modes.includes(mode))
    const defaultMode = isRemoteHost() && !cfg.provider ? t('Choose a mode','请选择模式') : t('Harness default','Harness 默认')
    options('Model',[['',t('Default','默认')],...(p?.models || []).map(m=>[m,p.modelLabels?.[m] || m])],cfg.model)
    options('Mode',[['',defaultMode],...modes.map(m=>[m,m==='full-access'?t('Full Access','完全访问'):m])],
      cfg.provider ? cfg.modeId || '' : safe || '')
    if (isRemoteHost() && (!cfg.provider || cfg.modeId)) field('Mode').options[0].disabled=true
    effort(cfg.thinkingOptionId)
    updateTarget()
  }
  function updateTarget() {
    const existing=value('Target')==='agent', s=session(value('Session'))
    field('Config').hidden=field('Provider').parentElement.hidden=existing
    field('Session').parentElement.hidden=!existing
    const note=field('Access'), mode=existing ? s?.mode : value('Mode')
    const full=elevated(mode) || (mode && mode===provider(existing?s?.provider:value('Provider'))?.fullAccessMode)
    const messages=[]
    if (existing && item?.source==='paseo') messages.push(t('Existing chat in Paseo','Paseo 中的已有对话'))
    else if (existing) messages.push(s ? [s.cwd,t('Uses this chat’s permissions','沿用此对话的权限'),s.mode].filter(Boolean).join(' · ') :
      t('Select an available chat.','请选择可用的对话。'))
    else if (!value('Cwd')) messages.push(t('Add a project on this host first.','请先在此 Host 添加项目。'))
    if (full) messages.push(t('This mode may run commands and edit files without approval.','此模式可能无需批准即可执行命令并修改文件。'))
    note.textContent=messages.join(' ')
    note.hidden=!messages.length
    note.classList.toggle('elevated',!!full)
  }
  function updateCadence() {
    const cron=value('Cadence')==='cron'
    field('Every').parentElement.hidden=cron
    field('Cron').parentElement.hidden=field('Timezone').parentElement.hidden=field('CronHelp').hidden=!cron
  }
  function runs(records) {
    const box=field('Runs')
    box.replaceChildren()
    box.hidden=!item
    if (!item) return
    box.append(el('strong','',t('Recent runs','最近执行')))
    if (!records.length) box.append(el('p','',t('No runs yet','尚未执行')))
    const latest=records.slice().sort((a,b)=>Date.parse(b.startedAt)-Date.parse(a.startedAt)).slice(0,5)
    for (const run of latest) {
      const row=el('section','scheduleRun')
      row.dataset.status=run.status
      row.append(el('b','',label(run.status)),el('time','',time(run.startedAt)))
      if (run.error) row.append(el('pre','',run.error))
      if (run.output) {
        const more=el('details')
        more.append(el('summary','',t('View output','查看输出')),el('pre','',run.output))
        row.append(more)
      }
      box.append(row)
    }
  }
  function actions(confirming=false) {
    const readOnly=fromCodex(item) || item?.readOnly
    const done=readOnly || item?.status==='completed'
    field('Official').hidden=item?.source!=='account'
    field('Heading').textContent=confirming ? t('Delete schedule?','删除定时任务？') : label(done?'details':item?'edit':'add')
    field('Badge').hidden=!item || confirming
    field('Badge').textContent=item ? label(item.status) : ''
    field('Badge').dataset.status=item?.status || ''
    field('Details').hidden=confirming
    field('Toggle').hidden=!item || done || confirming
    field('Toggle').textContent=item?.status==='active' ? t('Pause','暂停') : t('Resume','恢复')
    field('Delete').hidden=!item || readOnly || confirming
    field('Save').hidden=done || confirming
    field('Cancel').textContent=word(done && !confirming ? 'close':'cancel')
    field('Confirm').hidden=field('Remove').hidden=!confirming
    if (confirming) {
      field('Remove').textContent=t('Delete “'+title(item)+'”? Existing chats will be kept.','确定删除「'+title(item)+'」？已有对话将保留。')
      field('Cancel').focus()
    }
    field('Error').hidden=true
  }
  const archive = cfg => cfg?.archiveOnFinish ?? !!cfg
  function describe(s) {
    const info=field('Origin')
    info.replaceChildren()
    info.hidden=!s || s.source==='hub'
    field('Fields').hidden=fromCodex(s)
    if (fromCodex(s)) {
      info.append(el('strong','',title(s)),[sourceName(s.source),s.model,s.rule,
        t('Next ','下次 ')+time(s.nextRunAt),t('Last ','上次 ')+time(s.lastRunAt),
        s.source==='account' ? snapshotAt() : t('Read-only. Edit in Codex.','只读。请在 Codex 中修改。')].filter(Boolean).join('\n'))
      field('Runs').hidden=true
    } else if (s?.source==='paseo') {
      info.textContent=s.readOnly ? t('Paseo · Read-only. Check the local CLI.','Paseo · 只读，请检查本机 CLI。') :
        t('Paseo · Changes apply to the local Paseo service.','Paseo · 修改将直接应用到本机 Paseo 服务。')
    }
  }
  function show(s) {
    if (!live() || dialog().open) return
    ++editing
    item=s
    describe(s)
    if (fromCodex(s)) {
      actions()
      dialog().showModal()
      return
    }
    const paseo=s?.source==='paseo'
    for (const key of ['Model','Mode','Effort','Archive','Expires']) field(key).disabled=paseo
    const cfg=s?.target.config
    const existing=s ? (paseo ? [] : [session(s.target.agentId)].filter(Boolean)) : [...chats.values()].filter(v=>!v.archived && !v.parentId)
    const choices=providers.filter(p=>p.available!==false)
    const dirs=[...new Set([defaultDirectory,...directories].filter(Boolean))]
    field('Name').value=s?.name || ''
    field('Prompt').value=s?.prompt || ''
    field('Target').value=s?.target.type || (!choices.length && existing.length ? 'agent':'new-agent')
    field('Target').disabled=!!s
    field('Session').disabled=!!s
    const currentId=existing.find(v=>v.id===current?.id)?.id
    options('Session',[['',t('Choose a chat','请选择对话')],...existing.map(v=>[v.id,(provider(v.provider)?.name || v.provider)+' · '+v.title])],s?.target.agentId || currentId)
    options('Provider',choices.map(p=>[p.id,p.name]),cfg?.provider || choices.find(p=>p.id===selected.provider)?.id)
    options('Cwd',dirs.map(d=>[d,folderLabel(d)+' · '+d]),cfg?.cwd || dirs.find(d=>d===selected.cwd))
    field('Archive').checked=archive(cfg)
    const worktree=cfg?.isolation==='worktree'
    const advanced=cfg?.providerOptions || cfg?.featureValues || cfg?.systemPrompt || cfg?.mcpServers || worktree || cfg?.title
    field('Advanced').hidden=!advanced
    field('Advanced').textContent=(worktree?'Git worktree · ':'')+t(
      'Advanced settings are preserved. Edit them in Paseo.','已保留高级配置，可在 Paseo 中修改。')
    field('Provider').disabled=paseo || !!advanced
    field('Cwd').disabled=paseo || worktree
    models(cfg)
    field('Cadence').value=s?.cadence.type || 'every'
    field('Every').value=s?.cadence.type==='every' ? s.cadence.everyMs/60000 : 60
    field('Cron').value=s?.cadence.expression || '0 9 * * 1-5'
    field('Timezone').value=s?.cadence.type==='cron' ? s.cadence.timezone || 'UTC' : Intl.DateTimeFormat().resolvedOptions().timeZone || 'UTC'
    updateCadence()
    field('MaxRuns').value=s?.maxRuns || ''
    field('Expires').value=localDate(s?.expiresAt)
    field('Fields').disabled=s?.readOnly || s?.status==='completed'
    runs(s?.runs || [])
    actions()
    dialog().showModal()
    field('Details').scrollTop=0
    if (!s) field('Name').focus()
  }
  async function inspect(row) {
    if (fromCodex(row)) return show(row)
    const {source,id}=row
    const token=++editing
    try {
      const result=await api(source==='paseo'?'externalSchedules':'schedule',
        {op:'inspect',scheduleId:id,source:source==='paseo'?source:undefined})
      if (!live() || token!==editing) return
      if (!result.schedule) throw Error('AI_SCHEDULE_NOT_FOUND')
      show({...result.schedule,source,readOnly:source==='paseo' && result.schedule.readOnly})
    } catch (e) {
      if (!live() || token!==editing) return
      notify(problem(e))
      refresh()
    }
  }
  function dismiss() {
    ++editing
    if (dialog().open) dialog().close()
    saving=false
    item=null
    dialog().removeAttribute('aria-busy')
    field('Form').reset()
    field('Origin').replaceChildren()
    field('Runs').replaceChildren()
    for (const id of ['Session','Provider','Cwd','Mode','Model','Effort']) field(id).replaceChildren()
    for (const id of ['Error','Access','Remove']) field(id).textContent=''
  }
  function invalid(id,text) {
    field(id).focus()
    throw Error(text)
  }
  // Only send edited fields. In particular, never reconstruct an existing
  // target: a Paseo server may retain provider options, worktrees or MCP data.
  function changes() {
    const data={}, name=value('Name').trim(), prompt=value('Prompt')
    if (!prompt.trim()) invalid('Prompt','emptyPrompt')
    if (prompt!==(item?.prompt || '').replace(/\r\n?/g,'\n')) data.prompt=prompt
    if (name!==(item?.name || '')) data.name=name || null
    const before=item?.cadence
    if (value('Cadence')==='every') {
      const everyMs=Math.round(Number(value('Every'))*60000)
      if (!before || before.everyMs!==everyMs) {
        if (!Number.isSafeInteger(everyMs) || everyMs<60000) invalid('Every','AI_SCHEDULE_CADENCE')
        data.cadence={type:'every',everyMs}
      }
    } else {
      const expression=value('Cron').trim(), timezone=value('Timezone').trim() || 'UTC'
      if (before?.expression!==expression || (before?.timezone || 'UTC')!==timezone) {
        if (expression.split(/\s+/).length!==5) invalid('Cron','AI_SCHEDULE_CADENCE')
        try { Intl.DateTimeFormat('en',{timeZone:timezone}) }
        catch { invalid('Timezone','AI_SCHEDULE_TIMEZONE') }
        data.cadence={type:'cron',expression,timezone}
      }
    }
    const maxRuns=value('MaxRuns') ? Number(value('MaxRuns')) : null
    if (field('MaxRuns').validity.badInput || maxRuns!==null && (!Number.isSafeInteger(maxRuns) || maxRuns<1))
      invalid('MaxRuns','maxInvalid')
    if ((item?.maxRuns ?? null)!==maxRuns) data.maxRuns=maxRuns
    if (item?.source==='paseo') return data
    const expires=value('Expires')
    if (field('Expires').validity.badInput) invalid('Expires','AI_SCHEDULE_EXPIRED')
    if (expires!==localDate(item?.expiresAt)) {
      if (expires && !(Date.parse(expires)>Date.now())) invalid('Expires','AI_SCHEDULE_EXPIRED')
      data.expiresAt=expires ? new Date(expires).toISOString() : null
    }
    if (!item) data.runOnCreate=false
    if (value('Target')==='agent') {
      if (!item) {
        if (!session(value('Session'))) invalid('Session','AI_SCHEDULE_TARGET')
        data.target={type:'agent',agentId:value('Session')}
      }
      return data
    }
    const old=item?.target.config
    const provider=value('Provider'), cwd=value('Cwd'), modeId=value('Mode')
    if (!provider) invalid('Provider','AI_SCHEDULE_TARGET')
    if (!cwd) invalid('Cwd','AI_SCHEDULE_TARGET')
    if (isRemoteHost() && !modeId && (!old || provider!==old.provider || old.modeId)) invalid('Mode','modeRequired')
    const config={}
    for (const [key,v] of Object.entries({provider,cwd,modeId,model:value('Model'),thinkingOptionId:value('Effort')})) {
      if (v!==(old?.[key] || '')) config[key]=v || null
    }
    if (!item || field('Archive').checked!==archive(old)) config.archiveOnFinish=field('Archive').checked
    if (!item) data.target={type:'new-agent',config}
    else if (Object.keys(config).length) data.newAgentConfig=config
    return data
  }
  async function save(op) {
    if (saving || !live() || !dialog().open || fromCodex(item) || item?.readOnly) return
    const token=editing
    field('Error').hidden=true
    try {
      const args=op==='update' || op==='create' ? changes() : {}
      if (op==='update' && !Object.keys(args).length) return dismiss()
      if (item) Object.assign(args,{scheduleId:item.id,expectedUpdatedAt:item.updatedAt})
      saving=true
      dialog().setAttribute('aria-busy','true')
      if (item?.source==='paseo') await api('externalSchedules',{op,source:'paseo',...args})
      else await api('schedule',{op,...args})
      if (!live() || token!==editing) return
      dismiss()
      if (op==='create') origin=field('Filter').value=field('Status').value=harness=''
      await refresh()
    } catch (e) {
      if (!live() || token!==editing) return
      field('Error').textContent=problem(e)
      field('Error').hidden=false
    } finally {
      if (token===editing) {
        saving=false
        dialog().removeAttribute('aria-busy')
      }
    }
  }
  function language() {
    dates=null
    tip($('hubSchedules'),label('title'))
    for (const node of document.querySelectorAll('[data-schedule]')) node.textContent=label(node.dataset.schedule)
    tip(field('Close'),t('Back to chat','返回对话'))
    tip(field('Refresh'),t('Refresh schedules','刷新定时任务'))
    tip(field('Status'),label('statuses'))
    field('Filter').placeholder=t('Search schedules','搜索定时任务')
    tip(field('Filter'),field('Filter').placeholder)
    field('MaxRuns').placeholder=t('Unlimited','不限')
    field('Name').placeholder=t('Use the first line of the prompt','默认使用任务指令首行')
    field('Prompt').placeholder=t('What should the agent do?','希望智能体定期做什么？')
    if (live()) render()
    if (field('Import').open) field('SnapshotAt').textContent=snapshotAt()
    if (dialog().open) {
      actions(!field('Confirm').hidden)
      describe(item)
      if (fromCodex(item)) return
      updateTarget()
      runs(item?.runs || [])
    }
  }
  const accountRequest = () => t(
    'List my actual scheduled tasks from this account. If unavailable, say so. Do not infer or invent. Return just a JSON array. Include only name (title), status (active/paused/completed), rule (single-line schedule and timezone), lastRunAt and nextRunAt (ISO 8601 including timezone, or null). Exclude prompts, account information and IDs.',
    '请查询此账号实际的定时任务，无法读取就直接说明，不要推测。只返回 JSON 数组，每项仅含 name（标题）、status（active/paused/completed）、rule（单行执行周期和时区）、lastRunAt 和 nextRunAt（带时区的 ISO 8601 或 null）。不要提供提示词、账号信息或 ID。')
  async function importSnapshot() {
    const box=field('Import'), error=field('ImportError'), button=field('ImportSave')
    if (!live() || isRemoteHost() || !box.open || button.disabled) return
    const token=epoch
    button.disabled=true
    error.hidden=true
    try {
      const text=value('JSON').trim().replace(/^\x60{3}(?:json)?\s*([\s\S]*?)\s*\x60{3}$/i,'$1')
      await api('externalSchedules',{op:'snapshot',text})
      if (!live() || token!==epoch) return
      box.close()
      origin='codex'
      field('Filter').value=field('Status').value=harness=''
      await refresh()
    } catch (e) {
      if (!live() || token!==epoch) return
      error.textContent=t('Could not import. Check the JSON and fields in the copied request.','导入失败。请核对 JSON 格式和复制指令要求的字段。')
      error.hidden=false
    } finally {
      button.disabled=false
    }
  }
  function bind() {
    field('Official').onclick=field('Manage').onclick=()=>openWeb('https://chatgpt.com/schedules')
    field('Account').onclick=()=>{
      if (!live() || isRemoteHost()) return
      field('SnapshotAt').textContent=snapshotAt()
      field('ImportError').hidden=true
      field('JSON').placeholder='[{"name":"…","status":"active","rule":"…"}]'
      field('Import').showModal()
    }
    field('Copy').onclick=attempt(async()=>{
      await api('copy',{text:accountRequest()})
      notify(t('Request copied','指令已复制'))
    })
    field('ImportCancel').onclick=()=>field('Import').close()
    field('Import').onclose=()=>{field('JSON').value=''}
    field('ImportSave').onclick=importSnapshot
    $('hubSchedules').onclick=()=>isOpen() ? close() : open()
    field('Close').onclick=()=>{close();$('prompt').focus()}
    field('Refresh').onclick=refresh
    field('Filter').oninput=field('Status').onchange=render
    field('Add').onclick=()=>show()
    field('Target').onchange=field('Session').onchange=field('Mode').onchange=updateTarget
    field('Provider').onchange=()=>models()
    field('Model').onchange=()=>effort()
    field('Cadence').onchange=updateCadence
    field('Toggle').onclick=()=>save(item.status==='active'?'pause':'resume')
    field('Delete').onclick=()=>actions(true)
    field('Confirm').onclick=()=>save('delete')
    field('Form').onsubmit=e=>{
      e.preventDefault()
      if (field('Confirm').hidden && !field('Save').hidden) save(item?'update':'create')
    }
    const cancel=()=>{
      if (saving) return
      if (field('Confirm').hidden) dismiss()
      else {actions();field('Delete').focus()}
    }
    field('Cancel').onclick=cancel
    field('Dismiss').onclick=dismiss
    dialog().oncancel=e=>{e.preventDefault();cancel()}
    dialog().addEventListener('click',e=>{
      if (saving) {e.preventDefault();e.stopPropagation()}
    },true)
    field('View').onkeydown=e=>{
      if (e.isComposing) return
      if (e.key==='Escape' && e.target!==field('Filter')) {
        e.preventDefault()
        e.stopPropagation()
        field('Close').click()
      }
    }
  }
  function event(e) {
    if (e.type==='schedules' && live() && visible) return refresh()
  }
  return {bind,language,event,open,close,isOpen}
})()
