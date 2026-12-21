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
    $('hubSettings').setAttribute('aria-label',t('Settings','设置'))
    $('hubSettings').title = t('Settings','设置')+' · '+agents.length+' '+t('agents','个智能体')
  }
  function hostChanged() {
    ++version
    ++remoteVersion
    ++archiveRequest
    agents = []
    limits = {}
    remote = {status:'off'}
    changing = refreshPending = remoteKnown = false
    hideCode()
    page = 'list'
  }
  async function load() {
    if (!isRemoteHost() && !remoteKnown && visible) attempt(syncRemote)()
    const request = ++version
    const data = await api('agentList')
    if (request !== version) return
    const old = agents.find(a=>a.id===selected.leadAgent)
    ;({agents,limits} = data)
    $('manageAgents').hidden = !profileSupport
    if (!current && selected.leadAgent) {
      const next = available().find(a=>a.id===selected.leadAgent)
      if (!next || next.provider !== selected.provider) {
        notify(t('The selected agent is no longer available.','所选智能体已不可用。'))
      } else if (selected.profileRevision && selected.profileRevision !== next.profileRevision) {
        notify(word('AI_HOST_PROFILE_CHANGED'))
      } else if (old) {
        for (const [field,key] of [['model','model'],['effort','effort'],['mode','profileMode']]) {
          if (old[key]!==next[key] && selected[field]===old[key]) selected[field] = next[key]
        }
        controls()
      }
    }
    title()
    if ($('agentSettings').open && page === 'list') showList()
    renderTeam()
    canSend()
  }
  function view(key,name) {
    if (page !== 'remote' || key !== 'remote') $('agentError').hidden = true
    page = key
    if (key !== 'remote') codePart = ''
    $('manageAgents').setAttribute('aria-pressed',String(key === 'list' || key === 'edit'))
    $('manageLimits').setAttribute('aria-pressed',String(key === 'limits'))
    $('managePad').setAttribute('aria-pressed',String(key==='pad'))
    $('manageService').setAttribute('aria-pressed',String(key === 'service'))
    $('manageRemote').setAttribute('aria-pressed',String(key === 'remote'))
    $('manageArchives').setAttribute('aria-pressed',String(key === 'archives'))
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
    if (!agents.length) body.append(el('p','note',isRemoteHost() ? t('Create a chat agent on this Host.','在此 Host 上创建对话智能体。') : t('Create a role for code review, research or other tasks. Use / in a chat to run it.','为代码审查、调研等任务创建角色。在会话中输入 / 即可调用。')))
    for (const a of agents) {
      const p = providers.find(p => p.id === a.provider)
      const row = el('section','agentRecord')
      const info = button('',a.name,() => edit(a))
      info.className = 'agentInfo'
      info.append(el('strong','',a.name),el('span','',a.description),el('small','',[
        p?.name || a.provider,p?.modelLabels?.[a.model] || a.model,a.effort,
        isRemoteHost() ? a.profileMode : accessName(a.access),
        !a.available && t('Unavailable','未安装'),!a.enabled && t('Disabled','已停用')
      ].filter(Boolean).join(' · ')))
      const toggle = el('input')
      toggle.type = 'checkbox'
      toggle.hidden = isRemoteHost()
      toggle.checked = a.enabled
      tip(toggle,t('Enabled','启用'))
      toggle.onchange = guarded(async () => { await api('agentSave',{...a,enabled:toggle.checked}); await load() })
      const chat = button('add',t('New chat with ','与此智能体新建对话 · ')+a.name,() => {
        if (submitting || loading) return
        $('agentSettings').close()
        newSession(selected.cwd)
        chooseLead(a)
      })
      chat.disabled = !a.enabled || !a.available || !p || !harnessPrefs.displayed(p) || submitting || loading
      chat.className = 'startAgent'
      row.append(info,chat,toggle,button('copy',word('copy'),() => edit({...a,id:'',name:a.name+'_2'})),
        button('del',word('del'),() => ask(word('del'),'',async () => {
          await api('agentDelete',{id:a.id,profileRevision:a.profileRevision})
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
    const name = field(body,t('Name · letters, numbers, spaces, . _ -','名称 · 中英文、数字、空格、. _ -'),'agentName',a.name)
    name.maxLength = 48
    const desc = field(body,t('Description for the lead agent','简介 · 主智能体据此分配任务'),'agentDesc',a.description)
    const row = el('section','agentFields')
    body.append(row)
    const harness = field(row,'Harness','agentProvider','','select')
    const model = field(row,word('model'),'agentModel','','select')
    const effort = field(row,word('effort'),'agentEffort','','select')
    const mode = field(body,t('Chat mode','对话模式'),'agentMode','','select')
    const choices = providers.map(p => [p.id,p.name])
    if (a.provider && !choices.some(([id]) => id === a.provider)) choices.push([a.provider,a.provider+t(' (missing)','（未安装）')])
    options(harness,choices,a.provider || selected.provider)
    const picker = (node,list,labels,val) => options(node,[['',t('Default','默认')],...[...new Set([...(list||[]),val].filter(Boolean))].map(v=>[v,labels?.[v] || v])],val)
    const update = (keep,levelsOnly=false,selectedModel=a.model,selectedEffort=a.effort) => {
      const p = providers.find(p => p.id === harness.value)
      if (!levelsOnly) {
        picker(model,p?.models,p?.modelLabels,keep && selectedModel)
        const saved = keep ? mode.value || a.profileMode : ''
        const modes = [...new Set([...(p?.chatModes||[]),saved].filter(Boolean))]
        options(mode,[['',t('Default chat mode','默认对话模式')],...modes.map(m=>[m,m==='full-access'?t('Full Access','完全访问 (Full Access)'):m])],saved)
      }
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
    const access = field(body,t('Permissions when delegated a task','作为子智能体时的工作区权限'),'agentAccess','','select')
    options(access,[['full-access',t('Full Access','完全访问 (Full Access)')],['read-only',t('Read only','只读')],['workspace-write',t('Allow edits · harness permissions apply','允许修改 · 遵循 Harness 权限')]],a.access)
    access.parentElement.hidden = isRemoteHost()
    const enabled = el('input')
    enabled.type = 'checkbox'
    enabled.checked = a.enabled !== false
    const check = el('label','',t('Enabled ','启用 '))
    check.prepend(enabled)
    const saveAgent = async test => {
      if (!harness.value) throw Error('AI_PROVIDER_UNAVAILABLE')
      if (!name.value.trim()) throw Error(t('Enter an agent name.','请填写名称。'))
      if (test && (!enabled.checked || !selected.cwd)) throw Error(t('Enable this agent and choose a folder first.','请先启用并选择工作目录。'))
      const {id} = await api('agentSave',{id:a.id,profileRevision:a.id?a.profileRevision:undefined,name:name.value.trim(),description:desc.value.trim(),
        prompt:prompt.value,provider:harness.value,model:model.value,effort:effort.value,profileMode:mode.value,access:access.value,enabled:enabled.checked})
      await load()
      showList()
      if (test) {
        $('agentSettings').close()
        propose([id],t('Reply only with OK. Do not use tools.','请仅回复 OK，不要使用任何工具。'))
      }
    }
    const actions = el('section','agentButtons')
    if (!isRemoteHost()) actions.append(check,act(t('Save & test…','保存并测试…'),() => saveAgent(true)))
    actions.append(act(word('cancel'),showList),act(word('ok'),() => saveAgent(false),true))
    body.append(actions)
    name.focus()
  }
  function showLimits() {
    const {body} = view('limits',t('Collaboration','协作设置'))
    const inputs = {}
    for (const [key,label,max] of [
      ['parallel',t('Parallel tasks per chat','每个会话并行子任务数'),8],['global',t('Parallel tasks across chats','全局并行子任务数'),12],
      ['perTurn',t('Tasks per turn','每轮最多子任务数'),32],['timeout',t('Timeout in seconds','超时秒数'),7200]
    ]) {
      const node = field(body,label+' (1–'+max+')','limit'+key,limits[key])
      node.type='number';node.min=1;node.max=max
      inputs[key] = node
    }
    body.append(el('p','note',t('Full Access agents in one chat can work in the same folder at once. Assign different files to each agent.',
      '同一会话的完全访问子任务可以在同一目录并行执行。请让不同智能体分别修改不同文件。')))
    body.append(el('p','note',t('Only the lead agent may delegate. Child agents receive the query, shared memory and working folder, not the full chat. Tasks can use separate provider quotas.','仅主智能体可委派。子智能体接收任务、全局记忆和工作目录，不自动复制完整会话。任务可能消耗不同服务商的额度。')))
    body.append(act(word('ok'),async () => {
      await api('agentLimits',Object.fromEntries(Object.entries(inputs).map(([k,n])=>[k,n.valueAsNumber])))
      await load()
      showList()
    },true))
  }
  // Cache only the non-secret status. Fetch codes on demand and discard them
  // whenever the user leaves this page, switches tabs or pairs a device.
  let remote = {status:'off'}, remoteKnown = false, remoteVersion = 0
  let changing = false, refreshPending = false, codePart = ''
  const serviceTitle = () => t('Background service','后台服务')
  const archiveTitle = () => t('Archived workspaces','已归档工作区')
  let archiveRequest = 0
  function showArchives() {
    const {body} = view('archives',archiveTitle())
    if (!isRemoteHost()) body.append(el('p','note',t('Restoring brings back the chats archived with a workspace. Deleting a workspace keeps its chats in Archived and leaves files on this Mac untouched.',
      '恢复工作区会同时恢复随它归档的会话。删除工作区后，会话仍保留在「归档」中，本机文件不受影响。')))
    const list = el('section')
    list.id = 'archiveList'
    body.append(list)
    const update = async (action = 'workspaceArchives', data = {}) => {
      const current = ++archiveRequest
      const {workspaces} = await api(action,data)
      if (current !== archiveRequest || !list.isConnected) return
      const rows = document.createDocumentFragment()
      if (!workspaces.length) rows.append(el('p','note',t('No archived workspaces.','暂无已归档工作区。')))
      for (const {workspaceId,archivedAt,projectName,name} of workspaces) {
        const args = {workspaceId,archivedAt}
        const row = el('section','agentRecord')
        const info = el('section','agentInfo')
        const date = new Date(archivedAt).toLocaleString(LT.locale,{dateStyle:'medium',timeStyle:'short'})
        info.append(el('strong','',name),el('small','',projectName+' · '+date))
        const restore = act(t('Restore','恢复'),() => update('restoreWorkspace',args))
        const remove = button('del',t('Delete workspace','删除工作区'),() => ask(
          t('Delete workspace','删除工作区'),'',guarded(() => update('deleteWorkspace',args)),
          t('Delete “'+name+'”? This cannot be undone. Archived chats and local files will be kept.',
            '确定删除工作区「'+name+'」吗？此操作无法撤销。已归档的会话和本机文件会保留。')))
        remove.className = 'error'
        row.append(info,restore)
        if (!isRemoteHost()) row.append(remove)
        rows.append(row)
      }
      list.replaceChildren(rows)
      list.dataset.loaded = 'true'
    }
    body.redraw = guarded(async () => {
      if (visible && $('agentSettings').open && list.isConnected) await update()
    })
    body.redraw()
  }
  function remoteBadge() {
    const status = {off:t('Off','已关闭'),connecting:t('Connecting…','正在连接…'),retrying:t('Reconnecting…','正在重连…'),
      ready:t('Waiting for phone','等待手机连接'),connected:t('Connected','已连接')+' · '+remote.connections}
    const failed = remote.status === 'off' && remote.restoreError && !remote.restoring
    const badge = el('span','pairState '+(failed ? 'failed' : remote.status),failed ? t('Restore failed','恢复失败') : remote.restoring
      ? t('Restoring pairing…','正在恢复配对…') : status[remote.status])
    badge.setAttribute('role','status')
    return badge
  }
  function renderServer() {
    const panel = $('paseoServer')
    if (!panel || page !== 'service') return
    const on = remote.status !== 'off' || remote.restoring || remote.autoResume
    const saved = typeof remote.savedFullAccess === 'boolean'
    const label = el('div','serverTitle')
    label.append(el('strong','','Paseo Server'),remoteBadge())
    const action = act(on ? t('Stop server','停止服务') : t('Start server','启动服务'),() => {
      if (on) return syncRemote('remoteStop')
      if (!saved) return openRemote()
      return syncRemote('remoteStart',{scope:'allProjects',resumeSaved:true,fullAccess:remote.savedFullAccess,publicOnly:true})
    },!on)
    action.id = on ? 'stopPaseo' : 'startPaseo'
    action.disabled = changing || !remoteKnown
    const detail = remote.restoreError && !remote.restoring ? word(remote.restoreError)
      : on ? remote.remembered === false
        ? t('Temporary pairing. Stop to disconnect all phones.','本次为临时配对。停止服务会断开所有手机。')
        : t('Stays on after quitting and restarts with LightningText. Stop to disconnect all phones.','退出应用后继续运行，重启后自动恢复。停止服务会断开所有手机。')
      : saved ? (remote.savedFullAccess
        ? t('Restart with the saved Full Access pairing.','启动后沿用已保存的完全访问配对。')
        : t('Restart with the saved pairing. Full Access stays off.','启动后沿用已保存的配对，完全访问保持关闭。'))
      : t('Choose permissions in Phone pairing to start.','首次启动请在「手机配对」中确认访问权限。')
    const info = el('div')
    info.append(label,el('p','note',detail))
    panel.replaceChildren(info,action)
  }
  function showService() {
    const {body} = view('service',serviceTitle())
    const label = el('label','pairFull')
    const box = el('input')
    box.id = 'keepAlive'
    box.type = 'checkbox'
    box.disabled = true
    label.append(box,t('Keep AI Hub running in the background','让 AI Hub 后台服务一直运行'))
    body.append(label,el('p','note',t(
      'Start AI Hub with LightningText and keep it running even after tasks and phone sharing stop.',
      '随 LightningText 启动。即使没有任务且已停止手机共享，AI Hub 也会在后台运行。')))
    const server = el('section')
    const notices=el('input'), alerts=el('label','pairFull')
    notices.id='taskNotifications'
    notices.type='checkbox'
    notices.disabled=true
    alerts.append(notices,t('macOS task notifications','macOS 任务通知'))
    body.append(alerts,el('p','note',t('Notify me about questions, approvals, failures and results while LightningText is open. Hide chat content.',
      'LightningText 打开时提醒待回答、待授权、失败和已完成的任务。通知中隐藏对话内容。')))
    void api('recall').then(r=>{notices.checked=!!r.taskNotifications;notices.disabled=false}).catch(report)
    notices.onchange=guarded(async()=>{
      notices.disabled=true
      try {await api('taskNotifications',{enabled:notices.checked})}
      catch(e) {notices.checked=!notices.checked;throw e}
      finally {notices.disabled=false}
    })
    server.id = 'paseoServer'
    body.append(server)
    renderServer()
    guarded(syncRemote)()
    const panel = el('fieldset','sleepPolicy')
    const status = el('span','pairState')
    status.id = 'sleepStatus'
    status.setAttribute('role','status')
    const legend = el('legend','',t('Prevent automatic sleep','防止 Mac 自动睡眠'))
    legend.append(status)
    panel.append(legend)
    const modes = [
      ['off',t('Off','关闭')],
      ['tasks',t('While running tasks','仅在执行任务时')],
      ['sharing',t('While running tasks or sharing with a phone','执行任务或开启手机共享时')],
      ['always',t('Whenever AI Hub is running','AI Hub 后台服务运行期间始终开启')]
    ].map(([value,title]) => {
      const row = el('label')
      const input = el('input')
      input.type = 'radio'
      input.name = 'sleepMode'
      input.value = value
      row.append(input,title)
      panel.append(row)
      return input
    })
    const ac = el('input')
    ac.id = 'acOnly'
    ac.type = 'checkbox'
    const power = el('label','powerSource')
    power.append(ac,t('Only when connected to power','仅接通电源时生效'))
    panel.append(power)
    body.append(panel,el('p','note',t(
      'Your screen can still lock and turn off. Sharing includes waiting for phones to reconnect. Keeping your Mac awake uses more energy.',
      '仍可锁屏和关闭显示器。手机共享包括等待重连的时间。防止自动睡眠会增加耗电量。')))
    const captions = {
      active:t('Active','生效中'), battery:t('Waiting for power','等待接通电源'),
      idle:t('Standby','待命'), error:t('Could not prevent sleep','未能阻止睡眠')
    }
    let current, saving = false
    const render = state => {
      current = state
      box.checked = !!state?.keepAlive
      box.disabled = !state || saving
      panel.disabled = !state?.sleepMode || saving
      for (const input of modes) input.checked = input.value === state?.sleepMode
      ac.checked = state?.acOnly ?? true
      ac.disabled = !state || state.sleepMode === 'off'
      status.dataset.state = state?.sleepStatus || ''
      status.textContent = state?.sleepMode === 'off' ? '' : captions[state?.sleepStatus] || ''
    }
    const update = patch => guarded(async () => {
      saving = true
      box.disabled = panel.disabled = true
      try {
        current = await api('serviceSettings',patch)
      } finally {
        saving = false
        render(current)
      }
    })()
    box.onchange = () => update({keepAlive:box.checked})
    ac.onchange = () => update({acOnly:ac.checked})
    for (const input of modes) input.onchange = () => update({sleepMode:input.value})
    body.redraw = state => state ? render(state) : !saving && update({})
    render()
    body.redraw()
  }
  function remoteTitle() {
    return t('Phone pairing','手机配对')
  }
  function indicator() {
    const active = remote.status !== 'off' || !!remote.restoring
    $('remoteIndicator').hidden = !active
    $('manageRemote').classList.toggle('sharing',active)
    tip($('remoteIndicator'),t('Phone sharing is on · Manage or stop','手机共享已开启 · 管理或停止'))
  }
  async function syncRemote(action = 'remoteStatus', options = {}) {
    if (changing) {
      refreshPending = true
      return
    }
    const request = ++remoteVersion
    changing = action !== 'remoteStatus'
    // Other editor windows and the toolbar need only the public status.
    if (!changing && !codePart) options.publicOnly = true
    if (changing) {
      codePart = action === 'remoteStart' && !options.publicOnly ? 'qr' : ''
      const control = $('startPaseo') || $('stopPaseo')
      if (control) control.disabled = true
      if ($('remoteAction')) $('remoteAction').disabled = true
      $('pairCode')?.remove()
    }
    try {
      const data = await api(action,options)
      if (request !== remoteVersion) return
      const {status,fullAccess,connections,devices,remembered,reused,restoring,restoreError,autoResume,savedFullAccess} = data
      if (action === 'remoteStart' && reused) codePart = ''
      if (status === 'off' && remote.status !== 'off') data.stopped = remote
      if (status === 'off' || (status === 'connected' && remote.connections !== connections)) codePart = ''
      remote = {status,fullAccess,connections,devices,remembered,reused,restoring,restoreError,autoResume,savedFullAccess}
      remoteKnown = visible
      indicator()
      if (visible && $('agentSettings').open && page === 'remote') showRemote(data)
    } catch (error) {
      if (request !== remoteVersion) return
      codePart = ''
      remoteKnown = false
      if ($('remoteAction')) $('remoteAction').disabled = false
      if (changing) refreshPending = true
      throw error
    } finally {
      if (request === remoteVersion) {
        changing = false
        renderServer()
        if (refreshPending && visible) {
          refreshPending = false
          attempt(syncRemote)()
        }
      }
    }
  }
  function pairCode(body,{qr,password,offer}) {
    const panel = el('section','pairPanel')
    panel.id = 'pairCode'
    if (codePart === 'qr') {
      const canvas = el('canvas')
      // Four white modules on each side keep the quiet zone intact in dark mode.
      canvas.width = canvas.height = (qr.length + 8) * 8
      const ctx = canvas.getContext('2d',{alpha:false})
      ctx.fillStyle = '#fff'
      ctx.fillRect(0,0,canvas.width,canvas.height)
      ctx.fillStyle = '#000'
      qr.forEach((row,y) => {
        for (let x = 0; x < row.length; x++) if (row[x] === '1') ctx.fillRect((x+4)*8,(y+4)*8,8,8)
      })
      canvas.setAttribute('aria-label',t('Paseo pairing QR code','Paseo 配对二维码'))
      panel.append(canvas)
    } else {
      panel.append(el('code','',password))
    }
    const guide = el('section')
    const scan = codePart === 'qr'
    guide.append(el('strong','',scan ? t('1. Scan with Paseo','1. 用 Paseo 扫码') : t('2. Enter the password','2. 输入配对密码')),
      el('p','',scan ? t('Scan on your phone or copy the link to Hosts on another Mac.','用手机扫码，或将链接复制到另一台 Mac 的 Host 配置中。')
        : t('Enter this password on the other device. Keep it private, including on the clipboard.','在另一台设备上输入密码。复制后请注意剪贴板安全。')))
    const next = act(scan ? t('Show password','显示密码') : t('Show QR code','显示二维码'),() => {
      codePart = scan ? 'password' : 'qr'
      return syncRemote()
    },true)
    next.id = 'pairNext'
    guide.append(next)
    const value = scan ? offer : password
    if (value) {
      const copy = act(scan ? t('Copy pairing link','复制配对链接') : t('Copy password','复制密码'),async () => {
        if (!panel.isConnected) return
        await api('copy',{text:value})
        copy.textContent = t('Copied','已复制')
      })
      copy.id = 'pairCopy'
      guide.append(copy)
    }
    guide.append(act(t('Hide','隐藏'),hideCode))
    panel.append(guide)
    body.append(panel)
  }
  function hideCode() {
    codePart = ''
    if ($('agentSettings').open && page === 'remote') showRemote()
    else $('pairCode')?.remove()
  }
  function connectedDevices(body) {
    if (remote.status!=='connected' || !remote.devices?.length) return
    const panel=el('section','pairDevices')
    const table=el('table')
    table.id='connectedDevices'
    const header=table.createTHead().insertRow()
    for (const title of [t('Device','设备'),t('App','应用'),t('Auth','认证'),t('Access','权限'),t('Since','连接于')]) {
      const th=el('th','',title)
      th.scope='col'
      header.append(th)
    }
    const rows=table.createTBody()
    const unknown=t('Not provided','未提供')
    const types={mobile:t('Mobile client','移动客户端'),browser:t('Browser','浏览器'),cli:'CLI',mcp:'MCP',hub:'Hub'}
    const platforms={macos:'macOS',ios:'iOS',android:'Android',windows:'Windows',linux:'Linux',web:'Web'}
    for (const d of remote.devices) {
      const row=rows.insertRow()
      function cell(value,detail) {
        const td=row.insertCell()
        td.append(el('bdi','',value || unknown))
        if (detail) td.append(el('small','',detail))
        return td
      }
      const name=d.name || d.deviceModel
      const os=d.osName || (Object.hasOwn(platforms,d.platform) ? platforms[d.platform] : '')
      const system=[os,d.osVersion].filter(Boolean).join(' ')
      cell(name,[name!==d.deviceModel && d.deviceModel,system].filter(Boolean).join(' · '))
      const type=Object.hasOwn(types,d.clientType) ? types[d.clientType] : ''
      const app=d.appKind==='mobile' && d.clientType==='mobile' ? 'Paseo Mobile' : d.appKind || d.browserName
      const appCell=cell(app || type,[d.appVersion,app && type && type!==app && type].filter(Boolean).join(' · '))
      const pad=d.scratchpad==='opened' ? t('Scratchpad opened','便笺已打开') :
        d.scratchpad==='catalog' ? t('Plugin list sent','已发送插件列表') :
        d.scratchpad==='waiting' ? t('Awaiting plugin request','等待请求插件') : ''
      if (pad) appCell.append(el('small','',pad))
      cell(d.authMethod==='password' ? t('Password','密码') : unknown)
      const full=d.access==='full-access'
      const access=cell(full ? t('Full Access','完全访问') : d.access==='restricted' ? t('Restricted','受限访问') : unknown)
      access.className=full?'full':''
      if (d.connectedAt) {
        const date=new Date(d.connectedAt*1000)
        const stamp=cell(date.toLocaleTimeString([], {hour:'2-digit',minute:'2-digit',hourCycle:'h23'}))
        stamp.title=t('Connected since ','连接时间 ')+date.toLocaleString()
      } else cell()
    }
    table.createCaption().textContent=t('Connected devices','已连接设备')
    panel.append(table)
    body.append(panel,el('p','note',t('Device and app names are reported by each client.','设备和应用名称由客户端提供。')))
  }
  function showRemote(data) {
    const full = $('remoteFull')?.checked ?? data?.stopped?.fullAccess ?? remote.savedFullAccess
    const remember = $('remoteRemember')?.checked ?? data?.stopped?.remembered
    const {body,bar} = view('remote',remoteTitle())
    const active = remote.status !== 'off' || remote.restoring
    bar.append(remoteBadge())
    if (active) {
      bar.classList.add('pairActions')
      const stop = act(t('Stop sharing','停止共享'),() => syncRemote('remoteStop'))
      stop.id = 'remoteAction'
      bar.append(stop)
      if (remote.restoring) return
      connectedDevices(body)
      body.append(el('strong','pairPath',t('All AI Hub projects','全部 AI Hub 项目')),
        el('p','note',remote.fullAccess ? t('Full Access enabled','已启用完全访问') : t('Full Access and team chats excluded','已排除完全访问和多智能体协作会话')))
      if (remote.remembered) body.append(el('p','note',remote.reused
        ? t('Using the saved pairing. Reconnect to this host in Paseo.','已复用本机保存的配对。在手机 Paseo 中连接原主机即可。')
        : t('Pairing saved in the local AI Hub folder.','配对已保存在本机 AI Hub 配置目录。')))
      if (codePart && data?.qr && data.password) pairCode(body,data)
      else {
        const reveal = act(t('Show pairing code','显示配对码'),() => {
          codePart = 'qr'
          return syncRemote()
        },true)
        reveal.id = 'pairReveal'
        body.append(reveal)
      }
    } else {
      body.append(el('p','',t('Paseo and AI Hub use the same project list on this Mac. Projects added on either device appear on both.',
        '手机 Paseo 与本机 AI Hub 同步全部项目。任意一端添加项目，两端都会显示。')))
      const box = el('label','pairFull')
      const check = el('input')
      check.type = 'checkbox'
      check.id = 'remoteFull'
      check.checked = full ?? true
      box.append(check,t('Allow Full Access','允许完全访问（Full Access）'))
      body.append(box,el('p','note',t('Full Access allows browsing project files and editing the selected scratchpad, including on a remote sync host. It is the default for new chats. Turning it off also hides elevated and team chats.',
        '完全访问允许浏览项目文件、读写所选便笺（包括远程便笺），手机新会话默认使用此权限。关闭后同时隐藏完全访问和多智能体协作会话。')))
      const save = el('input')
      save.id = 'remoteRemember'
      save.type = 'checkbox'
      save.checked = remember ?? true
      const label = el('label','pairFull')
      label.append(save,t('Remember pairing on this Mac','在本机记住配对'))
      body.append(label,el('p','note',t('Restart automatically with this permission. Credentials are stored unencrypted in ~/.lightning-text/aihub/ for your account only. Uncheck for a temporary pairing.',
        '重启后按此权限自动恢复。凭据保存在 ~/.lightning-text/aihub/ 下，文件未加密，仅当前用户可读写。取消勾选仅作临时配对。')))
      const warning = el('section','pairWarning')
      warning.append(icon('shield'),el('span','',t('Anyone with the code and password can run agents. They can see project history and may change files on this Mac.',
        '获得配对码和密码的人可以运行智能体。他们可以查看项目历史，智能体工具可能修改本机文件。')))
      body.append(warning)
      const scope = () => ({scope:'allProjects',fullAccess:check.checked})
      const start = act(t('Start sharing','开启共享'),() => syncRemote('remoteStart',{...scope(),remember:save.checked}),true)
      start.id = 'remoteAction'
      const forgetText = t('Forget pairing','忘记配对')
      const confirmText = t('Confirm forgetting with this permission','确认忘记此权限的配对')
      const forget = act(forgetText,() => {
        if (forget.textContent !== confirmText) {
          forget.textContent = confirmText
          return
        }
        return syncRemote('remoteForget',scope())
      })
      forget.id = 'remoteForget'
      const result = el('p','note')
      result.setAttribute('role','status')
      check.onchange = save.onchange = () => {
        forget.textContent = forgetText
        result.textContent = ''
      }
      if (data?.forgotten !== undefined) result.textContent = data.forgotten
        ? t('Saved pairing removed.','已删除本机保存的配对。')
        : t('No pairing saved with this permission.','当前权限没有已保存的配对。')
      const actions = el('section','pairControls')
      start.disabled = forget.disabled = Boolean(remote.restoring)
      if (remote.restoreError) {
        result.setAttribute('role','alert')
        result.textContent = word(remote.restoreError)
      }
      actions.append(start,forget)
      body.append(actions,result)
    }
    const notes = el('section','pairNotes')
    notes.append(el('p','',t('Scan the code and enter the separate password. Stop sharing to disconnect all phones and disable automatic reconnect. Forget pairing to delete the saved credentials.',
      '首次配对请扫码并输入独立密码。「停止共享」会断开所有手机并关闭自动重连。「忘记配对」会删除已保存的凭据。')))
    const terms = act(t('Paseo terms','Paseo 服务条款'),() => openWeb('https://paseo.sh/terms'))
    terms.className = 'link'
    notes.append(t('Uses the official encrypted Paseo relay. ','使用 Paseo 官方加密中继。'),terms)
    body.append(notes)
  }
  function openRemote() {
    codePart = ''
    showRemote()
    guarded(syncRemote)()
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
    $('manageService').replaceChildren(icon('settings'),serviceTitle())
    $('manageRemote').replaceChildren(icon('phone'),remoteTitle())
    $('manageArchives').replaceChildren(icon('archive'),archiveTitle())
    indicator()
    if ($('agentSettings').open && page !== 'edit') {
      if (page === 'service') showService()
      if (page === 'pad') $('managePad').click()
      else if (page === 'remote') openRemote()
      else if (page === 'archives') showArchives()
      else page === 'limits' ? showLimits() : showList()
    }
  }
  function settings() {
    $('agentSettings').showModal()
    if (profileSupport) showList()
    else showArchives()
    attempt(load)()
  }
  function bind() {
    bindTeam()
    $('hubSettings').onclick = settings
    $('leadAgent').onclick = pickLead
    $('exitSettings').onclick = () => $('agentSettings').close()
    $('manageAgents').onclick = showList
    $('manageLimits').onclick = showLimits
    $('manageService').onclick = showService
    $('managePad').onclick = attempt(() => scratchpad.settings(view('pad',word('sharedPad')).body))
    $('manageRemote').onclick = openRemote
    $('manageArchives').onclick = showArchives
    $('remoteIndicator').onclick = () => {
      $('agentSettings').showModal()
      openRemote()
    }
    $('agentSettings').addEventListener('close',() => {
      if (!$('agentSettings').open) $('settingsContent').redraw = null
      hideCode()
    })
    document.addEventListener('visibilitychange',() => {
      if (document.hidden && codePart) hideCode()
    })
  }
  const emptyTeam = () => ({agents:[],temporary:[],access:'full-access'})
  let draftTeam = emptyTeam(), tasks = [], selectedId = '', pending, request = 0, detail = 0, clock
  const active = job => ['running','queued','waiting'].includes(job.status)
  const decode = s => ({
    agents:(s.team || '').split(',').filter(id=>id && !/^t\d+$/.test(id)),
    temporary:s.temporary || [], access:s.temporary?.[0]?.access || 'full-access'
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
  function chooseLead(agent) {
    if (current || loading || submitting) return
    overrideDraftTarget('model')
    if (agent) {
      Object.assign(selected,{leadAgent:agent.id,profileRevision:agent.profileRevision,provider:agent.provider,model:agent.model,
        effort:agent.effort,mode:agent.profileMode || undefined})
    } else {
      delete selected.leadAgent
      harnessPrefs.fresh()
      selected.mode=undefined
    }
    controls()
    remember()
    $('prompt').focus()
  }
  function pickLead() {
    if (current || submitting || loading) return
    const rows = [[selected.leadAgent?'':'check',t('Default chat','普通对话'),()=>chooseLead(null)]]
    for (const a of available()) {
      const p = providers.find(p=>p.id===a.provider)
      if (!p || !harnessPrefs.displayed(p)) continue
      rows.push([selected.leadAgent===a.id?'check':'star',[a.name,p?.name||a.provider,a.model].filter(Boolean).join(' · '),
        ()=>chooseLead(a)])
    }
    rows.push(['settings',t('Manage agents…','管理智能体…'),settings])
    menu($('leadAgent'),rows)
  }
  function staleLead() {
    if (!selected.leadAgent) return false
    const a = available().find(a=>a.id===selected.leadAgent)
    return !a || a.provider!==selected.provider || !!selected.profileRevision && selected.profileRevision!==a.profileRevision
  }
  function renderTeam() {
    const lead = $('leadAgent')
    const name = current ? current.profileName : available().find(a=>a.id===selected.leadAgent)?.name
    lead.hidden = !profileSupport && !selected.leadAgent || !!current && !name
    lead.disabled = !!current || submitting || loading
    lead.classList.toggle('chosen',!!name)
    lead.querySelector('span').textContent = !current && staleLead() ? t('Reselect agent','重选智能体') : name || t('Agent','主智能体')
    tip(lead,current && name ? t('Chat agent · ','主智能体 · ')+name : t('Choose a chat agent','选择主智能体'))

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
      const warn = full || checked().some(id=>agents.some(a=>a.id===id && a.access==='full-access'))
      $('teamScope').hidden = !selected.length
      scope.querySelector('[value="full-access"]').disabled = !!unsupported.length && !full
      $('teamOK').textContent = t('Done','完成')+' ('+n+')'
      $('teamOK').disabled = !!missing.length || !!(full && unsupported.length) || selected.length>64
      $('teamWarning').textContent = t('Selected harnesses can receive tasks, shared memory and the workspace path. Usage may incur charges.',
        '所选服务可收到任务、全局记忆和工作目录路径，可能消耗额度。') +
        (warn ? t(' Full Access can edit outside the workspace and run commands without asking.',
                  '完全访问可在工作区外修改文件，无需逐次确认即可执行命令。') :
          selected.length && scope.value==='workspace-write' ? t(' Editing follows each harness’s own permissions.','写入范围受各 Harness 自身权限控制。') : '')
      $('teamWarning').classList.toggle('danger',!!warn)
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
    const mode = session?.id && session.id!==current?.id ? session.mode : selected.mode
    const access = mode===undefined || mode==='full-access' ? 'full-access' : 'read-only'
    // Reuse the roster, but show the new chat's permissions before confirmation.
    const roster = total(live) ? live : recent?.agents ? recent : emptyTeam()
    const initial = live.temporary.length ? live : {...roster,access}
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
    if (!text.startsWith('/')) return false
    const lower = text.slice(1).toLowerCase()
    const known = agents.concat(current?.temporary || []).sort((a,b)=>b.name.length-a.name.length).find(a=>
      lower.startsWith(a.name.toLowerCase()) && /^($|\s)/.test(lower.slice(a.name.length)))
    if (!known && !/^all($|\s)/.test(lower)) return false
    const query = text.slice(1+(known?.name.length ?? 3)).trim()
    const ids = manualMembers().filter(a=>!known || known.id===a.id).map(a=>a.id)
    if (!ids.length) throw Error('AI_PROVIDER_UNAVAILABLE')
    if (!query) throw Error(t('Enter a task after the agent name.','请在智能体名称后输入任务。'))
    propose(ids,query,true)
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
          const title = draftTitle || Array.from(query.split('\n')[0]).slice(0,60).join('')
          current = await api('create',{...edited(),title,...selection()})
          draftTitle = ''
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
  const queueHint = job => job.status==='queued' && ({
    parallel:t('Chat limit reached','已达会话并发上限'),
    global:t('Global limit reached','已达全局并发上限'),
    workspace:t('Waiting for a workspace writer','等待同目录写入任务结束'),
    stopping:t('Waiting for cancellation','等待任务停止')
  })[job.queueReason]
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
    tip(row,[job.name,taskLabel(job),accessName(job.access),queueHint(job)].filter(Boolean).join(' · '))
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
    if (!visible || !current || !hostOnline) return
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
    if (!isRemoteHost() && current && visible) pending = setTimeout(attempt(loadTasks),60)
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
    const metrics = [queueHint(job),job.provider,job.model,job.effort,accessName(job.access),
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
    if (page==='archives' && $('agentSettings').open && (e.type==='state' || e.type==='visibility' && e.visible)) {
      $('settingsContent').redraw?.()
    }
    if (e.type==='serviceSettings') {
      if (page==='service' && $('agentSettings').open) $('settingsContent').redraw?.(e)
      return
    }
    if (e.type==='remote') {
      if (e.status==='off' || e.status==='connected') hideCode()
      attempt(syncRemote)()
      return
    }
    if (e.type==='visibility') {
      remoteKnown = false
      if (e.visible && page==='service' && $('agentSettings').open) $('settingsContent').redraw?.()
      if (!e.visible) {
        clearInterval(clock)
        hideCode()
      }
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
  return {bind,language,load,showTask,hostChanged,staleLead,chooseTeam,selection,renderTeam,reset,command,suggest,leavePanel,event,schedule}
})()
