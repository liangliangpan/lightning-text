'use strict'

// Loaded only by the bundled AI Hub page. Keep settings and task views out of the editor.
const crew = (() => {
  let agents = [], limits = {}, version = 0, page = 'list'
  const available = () => agents.filter(a => a.enabled && a.available)
  const guarded = fn => attempt(async () => {
    $('agentError').hidden = true
    try { await fn() }
    catch (error) {
      if (!$('agentSettings').open) throw error
      $('agentError').textContent = word(error.message || String(error))
      $('agentError').hidden = false
    }
  })
  const act = (title,fn,primary = false) => {
    const b = button('',title,null,true)
    b.onclick = guarded(fn)
    if (primary) b.className = 'primary'
    return b
  }
  function title() {
    $('hubSettings').querySelector('span').textContent = t('Settings','设置')
    $('hubSettings').querySelector('small').textContent = agents.length+' '+t('agents','个智能体')
  }
  async function load() {
    const request = ++version
    const data = await api('agentList')
    if (request !== version) return
    ;({agents,limits} = data)
    title()
    if ($('agentSettings').open && page === 'list') showList()
    renderTeam()
  }
  function view(key,name) {
    page = key
    $('agentError').hidden = true
    $('manageAgents').setAttribute('aria-pressed',String(key !== 'limits'))
    $('manageLimits').setAttribute('aria-pressed',String(key === 'limits'))
    const body = $('settingsContent')
    const bar = el('section','agentBar')
    bar.append(el('strong','',name))
    body.redraw = null
    body.replaceChildren(bar)
    body.scrollTop = 0
    return {body,bar}
  }
  function showList() {
    const {body,bar} = view('list',t('Agents','智能体管理'))
    bar.append(act(t('+ New agent','＋ 新增智能体'),() => edit({}),true))
    if (!agents.length) body.append(el('p','note',t('Create a role for code review, research or other tasks. Use / in a chat to run it.','为代码审查、调研等任务创建角色。在会话中输入 / 即可调用。')))
    for (const a of agents) {
      const p = providers.find(p => p.id === a.provider)
      const row = el('section','agentRecord')
      const info = button('',a.name,() => edit(a))
      info.className = 'agentInfo'
      info.append(el('strong','',a.name),el('span','',a.description),el('small','',[
        p?.name || a.provider,p?.modelLabels?.[a.model] || a.model,a.effort,
        a.access === 'read-only' ? t('Read only','只读') : t('Write','可写'),
        !a.available && t('Unavailable','未安装'),!a.enabled && t('Disabled','已停用')
      ].filter(Boolean).join(' · ')))
      const toggle = el('input')
      toggle.type = 'checkbox'
      toggle.checked = a.enabled
      tip(toggle,t('Enabled','启用'))
      toggle.onchange = guarded(async () => { await api('agentSave',{...a,enabled:toggle.checked}); await load() })
      row.append(info,toggle,button('copy',word('copy'),() => edit({...a,id:'',name:a.name+'_2'})),
        button('del',word('del'),() => ask(word('del'),'',async () => {
          await api('agentDelete',{id:a.id})
          await load()
        },t('Remove agent ','删除智能体 ')+a.name+'?')))
      body.append(row)
    }
  }
  function field(parent,label,id,value,tag='input') {
    const box = el('label','agentField',label)
    const input = el(tag)
    input.id = id
    input.value = value ?? ''
    box.append(input)
    parent.append(box)
    return input
  }
  function options(node,rows,value) {
    node.replaceChildren(...rows.map(([id,label]) => new Option(label,id)))
    if (rows.some(([id]) => id === value)) node.value = value
  }
  function edit(a) {
    const {body,bar} = view('edit',a.id ? t('Edit agent','编辑智能体') : t('New agent','新增智能体'))
    const name = field(body,t('Name · letters, numbers, _ or -','名称 · 中英文、数字、_ 或 -'),'agentName',a.name)
    name.maxLength = 48
    const desc = field(body,t('Description for the lead agent','简介 · 主智能体据此分配任务'),'agentDesc',a.description)
    const row = el('section','agentFields')
    body.append(row)
    const harness = field(row,'Harness','agentProvider','','select')
    const model = field(row,word('model'),'agentModel','','select')
    const effort = field(row,word('effort'),'agentEffort','','select')
    const choices = providers.map(p => [p.id,p.name])
    if (a.provider && !choices.some(([id]) => id === a.provider)) choices.push([a.provider,a.provider+t(' (missing)','（未安装）')])
    options(harness,choices,a.provider || selected.provider)
    const picker = (node,list,labels,val) => options(node,[['',t('Default','默认')],...[...new Set([...(list||[]),val].filter(Boolean))].map(v=>[v,labels?.[v] || v])],val)
    const update = (keep,levelsOnly=false,selectedModel=a.model,selectedEffort=a.effort) => {
      const p = providers.find(p => p.id === harness.value)
      if (!levelsOnly) picker(model,p?.models,p?.modelLabels,keep && selectedModel)
      loadEfforts(p,model.value)
      picker(effort,p?.modelEfforts?.[model.value || p?.preferredModel] || p?.efforts,null,keep && selectedEffort)
    }
    update(true)
    body.redraw = () => update(true,false,model.value,effort.value)
    harness.onchange = () => update(false)
    model.onchange = () => update(false,true)
    bar.append(act(t('Refresh models','刷新模型'),async () => {
      await refreshStats(true)
    }))
    const prompt = field(body,t('Prompt · optional','Prompt · 可选'),'agentPrompt',a.prompt,'textarea')
    const access = field(body,t('Workspace permissions','工作区权限'),'agentAccess','','select')
    options(access,[['read-only',t('Read only','只读')],['workspace-write',t('Allow edits · harness permissions apply','允许修改 · 遵循 Harness 权限')]],a.access)
    const enabled = el('input')
    enabled.type = 'checkbox'
    enabled.checked = a.enabled !== false
    const check = el('label','',t('Enabled ','启用 '))
    check.prepend(enabled)
    const saveAgent = async test => {
      if (!harness.value) throw Error('AI_PROVIDER_UNAVAILABLE')
      if (!name.value.trim() || !desc.value.trim()) throw Error(t('Enter a name and description.','请填写名称和简介。'))
      if (test && (!enabled.checked || !selected.cwd)) throw Error(t('Enable this agent and choose a folder first.','请先启用并选择工作目录。'))
      const {id} = await api('agentSave',{id:a.id,name:name.value.trim(),description:desc.value.trim(),
        prompt:prompt.value,provider:harness.value,model:model.value,effort:effort.value,access:access.value,enabled:enabled.checked})
      await load()
      showList()
      if (test) {
        $('agentSettings').close()
        propose([id],t('Reply only with OK. Do not use tools.','请仅回复 OK，不要使用任何工具。'))
      }
    }
    const actions = el('section','agentButtons')
    actions.append(check,act(t('Save & test…','保存并测试…'),() => saveAgent(true)),act(word('cancel'),showList),act(word('ok'),() => saveAgent(false),true))
    body.append(actions)
    name.focus()
  }
  function showLimits() {
    const {body} = view('limits',t('Collaboration','协作设置'))
    const inputs = {}
    for (const [key,label,max] of [
      ['parallel',t('Parallel tasks per chat','每个会话并行子任务数'),6],['global',t('Parallel tasks across chats','全局并行子任务数'),6],
      ['perTurn',t('Tasks per turn','每轮最多子任务数'),32],['timeout',t('Timeout in seconds','超时秒数'),7200]
    ]) {
      const node = field(body,label+' (1–'+max+')','limit'+key,limits[key])
      node.type='number';node.min=1;node.max=max
      inputs[key] = node
    }
    body.append(el('p','note',t('Only the lead agent may delegate. Child agents receive the query, shared memory and working folder, not the full chat. Tasks can use separate provider quotas.','仅主智能体可委派。子智能体接收任务、全局记忆和工作目录，不自动复制完整会话。任务可能消耗不同服务商的额度。')))
    body.append(act(word('ok'),async () => {
      await api('agentLimits',Object.fromEntries(Object.entries(inputs).map(([k,n])=>[k,n.valueAsNumber])))
      await load()
      showList()
    },true))
  }
  function language() {
    $('useTeam').nextElementSibling.textContent = t('Multi-agent','多 Agent 协作')
    $('teamManage').textContent = t('Manage agents','管理智能体')
    renderTeam()
    schedule()
    title()
    $('settingsTitle').textContent = t('AI Hub settings','AI Hub 设置')
    $('manageAgents').replaceChildren(icon('team'),t('Agents','智能体管理'))
    $('manageLimits').replaceChildren(icon('sliders'),t('Collaboration','协作设置'))
    if ($('agentSettings').open && page !== 'edit') page === 'limits' ? showLimits() : showList()
  }
  function settings() {
    $('agentSettings').showModal()
    showList()
    attempt(load)()
  }
  function bind() {
    bindTeam()
    $('hubSettings').onclick = settings
    $('exitSettings').onclick = () => $('agentSettings').close()
    $('manageAgents').onclick = showList
    $('manageLimits').onclick = showLimits
  }
  const emptyTeam = () => ({agents:[],temporary:[],access:'read-only'})
  let draftTeam = emptyTeam(), tasks = [], selectedId = '', pending, request = 0, detail = 0, clock
  const active = job => ['running','queued','waiting'].includes(job.status)
  const decode = s => ({
    agents:(s.team || '').split(',').filter(id=>id && !/^t\d+$/.test(id)),
    temporary:s.temporary || [], access:s.temporary?.[0]?.access || 'read-only'
  })
  const selection = () => current ? decode(current) : draftTeam
  const total = s => s.agents.length + s.temporary.length
  const accessName = v => v==='full-access' ? t('Full Access','完全访问') :
    v==='workspace-write' ? t('Workspace write','工作区可写') : t('Read only','只读')
  const modelName = (p,m) => m ? p?.modelLabels?.[m] || m : t('Default model','默认模型')
  function taskLabel(a) {
    const p = providers.find(p=>p.id===a.provider)
    return [p?.name || a.provider,modelName(p,a.model),a.effort].filter(Boolean).join(' · ')
  }
  function manualMembers() {
    return available().concat((current?.temporary || []).filter(a=>a.available).map(a=>({...a,description:taskLabel(a)})))
  }
  function renderTeam() {
    const count = total(selection())
    $('useTeam').checked = !!count
    $('useTeam').disabled = submitting || loading
    $('teamPick').textContent = count ? count+' '+t('agents','个智能体')+' ▾' : '▾'
    $('teamPick').disabled = submitting || loading
    tip($('teamPick'),t('Select agents','选择智能体'))
    const waiting = tasks.filter(a=>a.status==='waiting' || a.asking).length
    const live = tasks.filter(active).length
    const status = $('jobStatus')
    status.hidden = !tasks.length
    status.classList.toggle('attention',!!waiting)
    status.textContent = waiting ? waiting+t(' need input',' 项待处理') : live ?
      live+t(' active',' 项进行中') : tasks.length+t(' tasks',' 项任务')
    $('tasksTab').textContent = t('Agents','子任务')+(live ? ' · '+live : '')
  }
  function reset() {
    draftTeam = emptyTeam()
    tasks = []
    selectedId = ''
    ++request
    ++detail
    clearTimeout(pending)
    clearInterval(clock)
    $('taskRows').replaceChildren()
    $('taskBody').replaceChildren()
    $('taskHead').replaceChildren()
    $('taskApproval').hidden = true
    renderTeam()
  }
  async function applyTeam(id,choice) {
    const saved = await api('team',{id:id||'', ...choice})
    if (id && current?.id === id) Object.assign(current,saved)
    else if (!id && !current) draftTeam = choice
    renderTeam()
    refreshSoon()
  }

  // All changes stay local until Done, including shortcuts and access changes.
  function picker(dialog,initial,lead,confirm) {
    const search = $('teamSearch'), tree = $('temporaryRows'), named = $('teamRows'), scope = $('tempAccess')
    const selected = initial.temporary.map(({provider,model,effort})=>({provider,model,effort}))
    const open = new Set(selected.map(a=>a.provider))
    const checked = () => Array.from(named.querySelectorAll('input:checked'),c=>c.value)
    const folded = new Set()
    const levels = (p,model) => p?.modelEfforts?.[model || p.preferredModel] ?? p?.efforts ?? []
    const match = (a,p,m) => a.provider===p.id && a.model===m
    const showError = text => {
      $('teamAlert').textContent = text
      $('teamAlert').hidden = !text
    }
    search.placeholder = t('Search agents, harnesses or models','搜索智能体、Harness 或模型')
    search.setAttribute('aria-label',search.placeholder)
    search.value = ''
    $('teamDefaults').textContent = t('Other harness defaults','全选其他 Harness 默认模型')
    tip($('teamDefaults'),t('Add all defaults except the lead harness','添加除主会话之外的所有默认模型'))
    $('teamClear').textContent = t('Clear','清空')
    $('teamRefresh').textContent = t('Refresh','刷新模型')
    $('teamScope').querySelector('span').textContent = t('Temporary access','临时智能体权限')
    $('namedLabel').textContent = t('Saved agents','预定义智能体')
    options(scope,['read-only','workspace-write','full-access'].map(v=>[v,accessName(v)]),initial.access)
    function update() {
      const n = selected.length + checked().length
      const missing = selected.filter(a=>{
        const p = providers.find(p=>p.id===a.provider)
        return !p || a.model && !p.models?.includes(a.model) || a.effort && !levels(p,a.model).includes(a.effort)
      })
      const unsupported = selected.filter(a=>!providers.find(p=>p.id===a.provider)?.fullAccessMode)
      const full = selected.length && scope.value==='full-access'
      $('teamScope').hidden = !selected.length
      scope.querySelector('[value="full-access"]').disabled = !!unsupported.length && !full
      $('teamOK').textContent = t('Done','完成')+' ('+n+')'
      $('teamOK').disabled = !!missing.length || !!(full && unsupported.length) || selected.length>64
      $('teamWarning').textContent = t('Selected harnesses can receive tasks, shared memory and the workspace path. Usage may incur charges.',
        '所选服务可收到任务、全局记忆和工作目录路径，可能消耗额度。') +
        (full ? t(' Full Access can edit outside the workspace and run commands without asking.',
                  '完全访问可在工作区外修改文件，无需逐次确认即可执行命令。') :
          selected.length && scope.value==='workspace-write' ? t(' Editing follows each harness’s own permissions.','写入范围受各 Harness 自身权限控制。') : '')
      $('teamWarning').classList.toggle('danger',!!full)
      showError(missing.length ? t('Unavailable. Deselect or refresh. ','组合不可用，请取消勾选或刷新。')+missing.map(taskLabel).join(', ') :
        full && unsupported.length ? t('Full Access unsupported by ','以下服务不支持完全访问 ')+[...new Set(unsupported.map(a=>a.provider))].join(', ') :
        selected.length>64 ? t('Choose up to 64 temporary agents.','最多选择 64 个临时智能体。') : '')
    }
    function render() {
      const term = search.value.trim().toLowerCase()
      const matches = text => text.toLowerCase().includes(term)
      const list = providers.slice()
      for (const a of selected) {
        if (!list.some(p=>p.id===a.provider)) list.push({id:a.provider,name:a.provider,gone:true})
      }
      tree.replaceChildren()
      for (const p of list) {
        const choices = selected.filter(a=>a.provider===p.id)
        const all = [...new Set(['',...(p.models||[]),...choices.map(a=>a.model)])]
        const models = all.filter(m=>matches([p.id,p.name,m,modelName(p,m)].join(' ')))
        if (!models.length) continue
        const box = el('details','providerGroup')
        box.dataset.provider = p.id
        box.open = !!term || !folded.has(p.id) && (open.has(p.id) || !!choices.length || list.length===1)
        const heading = el('summary')
        heading.append(el('b','',p.name),el('small','',p.id===lead?t('Lead','主会话'):''),
          el('span','',choices.length ? String(choices.length) : ''))
        box.append(heading)
        box.ontoggle=()=>{
          if (term || !box.isConnected) return
          if (box.open) { open.add(p.id); folded.delete(p.id) }
          else { open.delete(p.id); folded.add(p.id) }
        }
        for (const model of models) {
          const item = selected.find(a=>match(a,p,model))
          const row = el('section','tempRow')
          const label = el('label'), input = el('input')
          const missing = p.gone || !!model && !p.models?.includes(model)
          input.type = 'checkbox'
          input.value = model
          input.checked = !!item
          input.disabled = !!missing && !item
          input.onchange=()=>{
            if (item) selected.splice(selected.indexOf(item),1)
            else selected.push({provider:p.id,model,effort:''})
            open.add(p.id)
            render()
            Array.from(tree.querySelectorAll('input')).find(i=>i.value===model && i.closest('details').dataset.provider===p.id)?.focus({preventScroll:true})
          }
          const name = el('span','',modelName(p,model))
          tip(name,model || name.textContent)
          label.append(input,name)
          row.append(label)
          if (item) loadEfforts(p,model)
          const values = levels(p,model)
          if (missing) row.append(el('small','danger',t('Unavailable','不可用')))
          else if (item && (values.length || item.effort)) {
            const select = el('select')
            select.setAttribute('aria-label',name.textContent+' · '+word('effort'))
            const opts = [['',t('Auto effort','默认思考强度')],...values.map(v=>[v,v])]
            if (item.effort && !values.includes(item.effort)) opts.push([item.effort,item.effort+' ×'])
            options(select,opts,item.effort)
            select.onchange=()=>{ item.effort=select.value; update() }
            row.append(select)
          }
          box.append(row)
        }
        if (!p.models?.length && !p.gone) box.append(el('small','note',p.discovering ? t('Loading models…','正在加载模型…') : t('No models reported. Check sign-in and refresh.','未返回模型。请检查登录状态并刷新。')))
        tree.append(box)
      }
      if (tree.children.length) tree.prepend(el('strong','',t('Temporary agents','临时智能体')))
      for (const row of named.children) row.hidden = !matches(row.innerText || row.textContent)
      $('namedLabel').hidden = !named.querySelector('label:not([hidden])')
      $('teamEmpty').textContent = t('No matches','没有匹配项')
      $('teamEmpty').hidden = !!tree.children.length || !$('namedLabel').hidden
      update()
    }
    $('teamDefaults').onclick=()=>{
      for (const p of providers) {
        if (p.id!==lead && !selected.some(a=>match(a,p,''))) selected.push({provider:p.id,model:'',effort:''})
      }
      search.value=''
      render()
    }
    $('teamClear').onclick=()=>{
      selected.length=0
      for (const c of named.querySelectorAll('input')) c.checked=false
      search.value=''
      render()
    }
    $('teamRefresh').onclick=attempt(async()=>{ await refreshStats(true); if (dialog.open) render() })
    scope.onchange = named.onchange = update
    search.oninput = render
    $('teamOK').onclick=attempt(async()=>{
      $('teamOK').disabled=true
      try {
        await confirm({agents:checked(),temporary:selected,access:scope.value})
        dialog.close()
      } catch(e) { update(); showError(word(e.message || String(e))) }
    })
    const catalog = () => JSON.stringify(providers.map(p=>[p.id,p.models,p.efforts,p.modelEfforts,p.fullAccessMode,p.discovering]))
    let signature = catalog()
    dialog.redraw = () => {
      const next = catalog()
      if (signature !== next) { signature = next; render() }
    }
    render()
    $('teamScroll').scrollTop=0
  }
  function confirmAgents(ids,query,run,initial,lead) {
    const dialog = $('teamDialog')
    const list = $('teamRows')
    const checks = []
    const items = query ? manualMembers() : available()
    dialog.classList.toggle('picking',!query)
    for (const key of ['teamTools','temporaryRows','namedLabel','teamScope','teamEmpty','teamAlert']) $(key).hidden = !!query
    $('teamWarning').classList.remove('danger')
    list.onchange = null
    $('teamTitle').textContent = query ? t('Run agent tasks','运行子任务') : t('Multi-agent collaboration','多 Agent 协作')
    $('teamWarning').textContent = query ?
      t('Send this task, shared memory and the working folder to the selected harnesses? This may use quota.',
        '将此任务、全局记忆和工作目录交给所选智能体，可能消耗各服务商的额度。') :
      t('The lead agent can share queries, shared memory and the working folder with these harnesses. This may consume quota.',
        '主智能体可将任务、全局记忆和工作目录交给所选智能体，可能消耗各服务商的额度。')
    $('teamQuery').hidden = !query
    $('teamQuery').textContent = query || ''
    list.replaceChildren()
    for (const a of items) {
      if (query && !ids.includes(a.id)) continue
      const row = el('label','member')
      const input = el('input')
      input.type = 'checkbox'
      input.value = a.id
      input.checked = ids.includes(a.id)
      checks.push(input)
      const info = el('span','')
      const provider = providers.find(p=>p.id===a.provider)
      info.append(el('b','',a.name),el('small','',a.description))
      const access = accessName(a.access)
      row.append(input,info,el('small','',(provider?.name || a.provider)+' · '+access))
      list.append(row)
    }
    if (query) {
      $('teamOK').textContent = t('Run','运行')
      $('teamOK').disabled = !checks.length
      $('teamOK').onclick = attempt(async () => {
        const selected = checks.filter(c=>c.checked).map(c=>c.value)
        if (!selected.length) return
        dialog.close()
        await run(selected)
      })
    } else picker(dialog,initial,lead,run)
    dialog.onclose = () => {
      dialog.redraw = null
      $('teamQuery').textContent = ''
      renderTeam()
    }
    dialog.showModal()
    if (!query) {
      const anchor = $('teamPick').getBoundingClientRect()
      dialog.style.setProperty('--team-x',Math.max(8,Math.min(anchor.left-55,innerWidth-dialog.offsetWidth-10))+'px')
      dialog.style.setProperty('--team-bottom',Math.max(8,Math.min(65,innerHeight-anchor.top+6))+'px')
      $('teamSearch').focus()
    } else $('teamCancel').focus()
  }
  async function chooseTeam(session = current) {
    const id = session?.id
    const live = id && id !== current?.id ? decode(await api('taskList',{id})) : selection()
    const recent = (await api('agentList')).recent
    const initial = total(live) ? live : recent?.agents ? recent : emptyTeam()
    confirmAgents(initial.agents,null,chosen=>applyTeam(id,chosen),initial,session?.provider || selected.provider)
  }
  function suggest() {
    const box = $('prompt')
    if (!/^\/[\p{L}\p{N}_-]*$/u.test(box.value) || box.selectionStart !== box.value.length) return false
    const names = manualMembers().map(a => [a.name,a.description])
    if (names.length > 1) names.push(['all',t('Choose several agents','选择多个智能体')])
    const rows = names.filter(([name]) => name.toLowerCase().startsWith(box.value.slice(1).toLowerCase())).map(([name,desc]) =>
      ['team','/'+name+' · '+desc,() => {
        box.value = '/'+name+' '
        editedDraft()
        box.focus()
      }])
    if (!rows.length) return false
    menu(box,rows)
    return true
  }
  function command(text) {
    const match = /^\/([\p{L}\p{N}_-]+)(?:\s+([\s\S]*))?$/u.exec(text)
    if (!match) return false
    const name = match[1].toLowerCase()
    const known = agents.concat(current?.temporary || []).find(a=>a.name.toLowerCase()===name)
    if (!known && name !== 'all') return false
    const ids = manualMembers().filter(a=>!known || known.id===a.id).map(a=>a.id)
    if (!ids.length) throw Error('AI_PROVIDER_UNAVAILABLE')
    if (!match[2]?.trim()) throw Error(t('Enter a task after the agent name.','请在智能体名称后输入任务。'))
    propose(ids,match[2].trim(),true)
    return true
  }
  function propose(ids,query,clear=false) {
    const target = current?.id, folder = selected.cwd
    if (!folder || busy(current) || submitting || loading) throw Error(!folder?'AI_DIRECTORY_REQUIRED':'AI_BUSY')
    if (tooLarge(query)) throw Error('DRAFT_TOO_LARGE')
    confirmAgents(ids,query,async chosen => {
      if (target!==current?.id || folder!==selected.cwd || busy(current) || submitting || loading) throw Error('AI_BUSY')
      submitting = true
      controls()
      try {
        if (!current) {
          const title = Array.from(query.split('\n')[0]).slice(0,60).join('')
          current = await api('create',{...edited(),title,...selection()})
          $('welcome').hidden = true
          $('search').value = ''
          collapsed.delete(current.groupId ? 'g'+current.groupId : current.cwd)
        }
        const result = await api('agentRun',{id:current.id,agents:chosen,query})
        if (clear) {
          $('prompt').value = ''
          attachments = []
          renderContexts()
          resizePrompt()
        }
        save()
        await reconcile()
        await loadTasks()
        scrollLatest()
        showTask(result.ids[0])
      } finally { submitting = false; controls(); refreshSoon() }
    })
  }
  function bindTeam() {
    $('useTeam').onchange = attempt(() => {
      if (!$('useTeam').checked) return applyTeam(current?.id,emptyTeam())
      renderTeam()
      return chooseTeam()
    })
    $('teamPick').onclick = attempt(()=>chooseTeam())
    $('teamManage').onclick = () => { $('teamDialog').close(); settings() }
    $('teamCancel').onclick = () => $('teamDialog').close()
    $('jobStatus').onclick = $('tasksTab').onclick = () => showTask(tasks.find(a=>a.status==='waiting' || a.asking)?.id || selectedId)
  }
  const statusName = state => t(...({
    queued:['Queued','排队中'],running:['Working','执行中'],waiting:['Needs approval','等待授权'],idle:['Done','已完成'],
    cancelled:['Cancelled','已取消'],timeout:['Timed out','已超时'],interrupted:['Interrupted','已中断'],error:['Failed','失败']
  }[state] || [state,state]))
  function elapsed() {
    for (const node of document.querySelectorAll('[data-elapsed]')) {
      const secs = Math.max(0,Math.floor((Number(node.dataset.end) || Date.now()/1000)-Number(node.dataset.elapsed)))
      node.textContent = secs<60 ? secs+'s' : Math.floor(secs/60)+'m '+secs%60+'s'
    }
  }
  function taskRow(job) {
    const row = button('',job.name,()=>showTask(job.id))
    row.className = 'jobRow '+job.status
    row.dataset.task = job.id
    const symbol = {idle:'check',error:'close',timeout:'close',waiting:'pin',cancelled:'stop',interrupted:'stop'}
    const mark = job.asking ? icon('question') : symbol[job.status] ? icon(symbol[job.status]) : el('i',job.status==='queued'?'dot':'spinner')
    const timer = el('time')
    timer.dataset.elapsed = job.started || job.created
    timer.dataset.end = job.ended || ''
    const name = el('b','',job.name)
    if (job.temporary) name.append(el('small','',taskLabel(job)))
    row.append(mark,name,el('span','',statusName(job.status)),timer)
    tip(row,job.name+' · '+taskLabel(job)+' · '+accessName(job.access))
    return row
  }
  function draw() {
    renderTeam()
    const follow = bottom()
    const groups = new Map()
    for (const job of tasks) {
      if (!groups.has(job.turnSeq)) groups.set(job.turnSeq,[])
      groups.get(job.turnSeq).unshift(job)
    }
    for (const card of $('messages').querySelectorAll('.jobCard')) if (!groups.has(+card.dataset.turn)) card.remove()
    for (const [seq,list] of groups) {
      const anchor = messages.get(seq)?.node
      if (!anchor) continue
      let card = anchor.nextElementSibling
      if (!card?.classList.contains('jobCard')) {
        card = el('details','jobCard')
        card.dataset.turn = seq
        anchor.after(card)
      }
      const live = list.filter(active).length
      const flagged = list.some(x=>x.status==='waiting'||x.status==='error'||x.status==='timeout')
      if (card.dataset.live !== String(!!live) || flagged) card.open = !!live || flagged
      card.dataset.live = !!live
      const heading = el('summary')
      heading.append(icon('team'),el('b','',t('Agent tasks','协作任务')),
        el('span','', (list.length-live)+' / '+list.length+t(' finished',' 已结束')))
      const progress = el('progress')
      progress.max = list.length
      progress.value = list.length-live
      card.replaceChildren(heading,progress,...list.map(taskRow))
    }
    if (follow) scrollLatest()
    clearInterval(clock)
    if (!$('tasksView').hidden) {
      const rows = $('taskRows')
      rows.replaceChildren(...tasks.map(taskRow))
      if (!tasks.length) rows.append(el('p','note',t('No tasks in this chat. Type / to run an agent.','当前会话暂无任务，输入 / 调用智能体。')))
      if (!tasks.some(j=>j.id===selectedId)) selectedId = tasks[0]?.id
      for (const row of rows.querySelectorAll('button')) row.setAttribute('aria-pressed',String(row.dataset.task===selectedId))
      attempt(showDetails)()
    }
    elapsed()
    if (visible && tasks.some(active)) clock = setInterval(elapsed,1000)
  }
  async function loadTasks() {
    if (!visible || !current) return
    const token = ++request, id = current.id
    const data = await api('taskList',{id})
    if (token!==request || current?.id!==id || !visible) return
    current.team = data.team
    current.temporary = data.temporary
    tasks = data.tasks
    draw()
    viewed()
  }
  function schedule() {
    clearTimeout(pending)
    if (current && visible) pending = setTimeout(attempt(loadTasks),60)
  }
  function leavePanel() {
    ++detail
    $('tasksTab').setAttribute('aria-pressed','false')
    $('tasksView').hidden = true
    $('previewBody').hidden = false
  }
  function showTask(id) {
    selectedId = id
    ++memoryRequest
    panelMode(false)
    if (narrow()) toggleSidebar(false)
    $('preview').hidden = false
    layoutPanes()
    $('togglePreview').setAttribute('aria-pressed','true')
    $('filesTab').setAttribute('aria-pressed','false')
    $('tasksTab').setAttribute('aria-pressed','true')
    $('previewBody').hidden = $('fileTools').hidden = true
    $('tasksView').hidden = false
    draw()
  }
  function taskMessage(m) {
    if (m.role!=='assistant') return messageNode(m,false)
    const item = el('article','assistant')
    item.dataset.seq = m.seq
    item.append(rich(m.text))
    if (Number.isFinite(m.sentAt)) item.append(replyMeta(m.sentAt,m.elapsed))
    return item
  }
  async function showDetails() {
    const token = ++detail, id = selectedId
    const job = tasks.find(a=>a.id===id)
    const head = $('taskHead'), body = $('taskBody'), approval = $('taskApproval')
    const same = body.dataset.task===id
    if (!job || !same) {
      head.replaceChildren()
      body.replaceChildren()
      approval.hidden = true
    }
    if (!job) return
    const data = await api('history',{id})
    if (token!==detail || $('tasksView').hidden || !visible) return
    head.replaceChildren(el('b','',job.name))
    if (active(job)) head.append(button('stop',word('stop'),()=>api('cancel',{id})))
    else if (!job.continued) head.append(button('insert',t('Move to separate conversation','移为独立会话'),() => {
      ask(t('Move task','移动任务'),'',async () => {
        await api('promoteTask',{id})
        await refresh()
        await openSession(id)
      },t('Move this task out of this chat?','将本任务移出当前会话，转为独立会话？'))
      $('accept').textContent = t('Move','移动')
    }))
    const metrics = [job.provider,job.model,job.effort,accessName(job.access),
      job.used!=null && (job.used+' / '+job.size+' tokens')].filter(Boolean)
    head.append(el('small','',metrics.join(' · ')))
    if (job.sessionId) {
      const line = el('small','childId','sessionId · '+job.sessionId)
      tip(line,job.continued ? t('Continued in another task','已在后续任务中继续') :
        job.resumable ? t('Available for follow-up','可继续派发任务') : t('Resume not available','暂不支持续聊'))
      head.append(line)
      const chain = tasks.filter(task=>task.sessionId===job.sessionId).reverse()
      if (chain.length > 1) {
        const index = chain.indexOf(job), nav = el('section','childTurns')
        const prev = button('back',t('Previous task','上一轮任务'),()=>showTask(chain[index-1].id))
        const next = button('next',t('Next task','下一轮任务'),()=>showTask(chain[index+1].id))
        prev.disabled = !index
        next.disabled = index===chain.length-1
        nav.append(prev,el('span','',t('Turn ','轮次 ')+(index+1)+' / '+chain.length),next)
        head.append(nav)
      }
    }
    const follow = !same || body.scrollHeight - body.scrollTop - body.clientHeight < 60
    body.dataset.task = id
    // Preserve earlier pages, expansion and scroll position when a live task emits a state event.
    if (!same || !body.querySelector('article')) body.replaceChildren()
    const add = (page,older) => {
      const fragment = document.createDocumentFragment()
      for (const m of page.messages) {
        const prior = body.querySelector('[data-seq="'+m.seq+'"]')
        if (prior) {
          if (!active(job) || prior.classList.contains('plain')) prior.replaceWith(taskMessage(m))
        } else fragment.append(taskMessage(m))
      }
      if (older) body.prepend(fragment)
      else body.append(fragment)
      if ((older || !same) && page.more) {
        const more = button('',word('older'),async () => {
          const next = await api('history',{id,before:page.messages[0].seq})
          if (selectedId!==id || !more.isConnected) return
          more.remove()
          add(next,true)
        },true)
        body.prepend(more)
      }
    }
    add(data,false)
    if (follow) body.scrollTop = body.scrollHeight
    const perm = data.permission
    if (questionCard(approval,id,perm,schedule)) return
    approval.hidden = !perm
    if (perm) {
      approval.append(el('b','',job.name+' · '+t('Approval required','请求授权')),el('p','plain',perm.text))
      for (const option of perm.options) approval.append(button('',option.label, async () => {
        await api('approve',{id,requestId:perm.id,optionId:option.id})
        if (selectedId===id) approval.hidden=true
      },true))
    }
  }
  function event(e) {
    if (e.type==='visibility') {
      if (!e.visible) clearInterval(clock)
      return
    }
    if (e.parent && e.parent===current?.id || ['permission','resolved'].includes(e.type) && tasks.some(j=>j.id===e.id)) schedule()
    if (e.type==='taskFinished' && e.parent===current?.id && !busy(current) && visible) {
      const task = tasks.find(j=>j.id===e.id)
      if (task) notify(task.name+t(' · task finished',' · 任务已结束'))
    }
    if (!selectedId || e.id!==selectedId || $('tasksView').hidden || e.type!=='message') return
    const body = $('taskBody')
    const m = e.message
    const prior = body.querySelector('[data-seq="'+m.seq+'"]')
    const follow = body.scrollHeight - body.scrollTop - body.clientHeight < 60
    const node = messageNode(m,true,prior)
    if (answerRole(m.role)) node.classList.add('plain')
    if (prior) prior.replaceWith(node)
    else body.append(node)
    if (follow) body.scrollTop = body.scrollHeight
  }
  return {bind,language,load,chooseTeam,selection,renderTeam,reset,command,suggest,leavePanel,event,schedule}
})()
