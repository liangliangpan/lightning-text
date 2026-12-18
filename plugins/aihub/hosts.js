'use strict'

// The native service owns connections and credentials. Only public host
// summaries are kept here. Never render a server's raw error or pairing URL.
const hosts = (() => {
  const local = {id:'local',connected:true,latencyMs:0}
  let state = {active:local.id,hosts:[local]}, revision = 0, pending = false
  let page = 'list', target = null
  const current = () => state.hosts.find(h => h.id===state.active)
  const name = h => h.id==='local' ? t('Local','本机') : h.name
  const title = () => t('Hosts','Host 配置')
  const addTitle = () => t('Add a host','添加 Host')
  const editTitle = () => t('Update connection','重新配对')
  const removeTitle = () => t('Remove host','移除 Host')
  const errors = {
    AI_HOST_NAME:['Choose a unique name of 1–64 characters.','请填写不重复的名称，长度为 1 至 64 个字符。'],
    AI_HOST_ADDRESS:['Check the pairing link or WebSocket address. Only local connections can use ws://.','请检查配对链接或 WebSocket 地址。仅本机可使用 ws://。'],
    AI_HOST_AUTH:['Check the password and update the connection.','密码有误或缺失，请重新配对。'],
    AI_HOST_SECURITY:['Could not verify this host. Check the pairing link.','无法验证主机身份，请核对配对链接。'],
    AI_HOST_OFFLINE:['Could not connect. Check the network and server.','无法连接，请检查网络和服务器。'],
    AI_HOST_TIMEOUT:['Connection timed out. Check the network and server.','连接超时，请检查网络和服务器。'],
    AI_HOST_CHANGED:['The default host has changed. Try again.','默认主机已更改，请重试。'],
    AI_HOST_PROTOCOL:['Check the server address and Paseo version.','请检查服务器地址和 Paseo 版本。'],
    AI_HOST_DUPLICATE:['This name or address is already in use.','此名称或地址已存在。'],
    AI_STORAGE_ERROR:['Could not access this Mac’s host settings. Check file permissions.','无法访问本机的 Host 配置，请检查文件权限。'],
    AI_HOST_ACTIVE:['Select a different default host first.','请先将其他 Host 设为默认。']
  }
  function explain(code) {
    if (Object.hasOwn(errors,code)) return t(...errors[code])
    if (Object.hasOwn(words,code)) return word(code)
    return t('Could not update hosts. Please try again.','无法更新 Host 配置，请重试。')
  }
  function status(h) {
    if (h.connected) return t('Connected','已连接')
    if (h.status==='connecting') return t('Connecting…','连接中…')
    if (h.status==='auth') return t('Password required','请检查密码')
    return t('Disconnected','未连接')
  }
  function latency(h) {
    if (!h.connected || !Number.isFinite(h.latencyMs)) return '—'
    return Math.max(0,Math.round(h.latencyMs))+' ms'
  }
  function toolbar() {
    const active = $('activeHost'), h = current()
    const label = h ? name(h) : t('Unknown host','未知主机')
    active.querySelector('span').textContent = label
    active.classList.toggle('connected',!!h?.connected)
    tip(active,[title(),label,h && status(h),h?.connected && latency(h)].filter(Boolean).join(' · '))
  }
  function rowFor(h) {
    const row = el('section','hostRow')
    row.dataset.id = h.id
    row.setAttribute('role','listitem')
    const check = icon('check'), detail = el('section','hostInfo')
    check.classList.add('hostCheck')
    const line = el('small')
    line.append(el('i','dot'),el('span','hostStatus'),el('span','hostLatency'))
    detail.append(el('strong'),line,el('p','hostIssue'))
    const actions = el('section','hostTools')
    const action = (key,glyph,label,fn,show=false) => {
      const b = button(glyph,label,fn,show)
      b.className = key
      actions.append(b)
    }
    action('hostDefault','check',t('Set as default','设置为默认'),() => run('hostSwitch',{id:h.id}),true)
    if (h.id!=='local') {
      action('hostReconnect','refresh',t('Reconnect','重新连接'),() => run('hostReconnect',{id:h.id}))
      action('hostRename','edit',word('rename'),() => show('rename',h.id))
      action('hostEdit','shield',editTitle(),() => show('edit',h.id))
      action('hostDelete','del',removeTitle(),() => show('remove',h.id))
    }
    row.append(check,detail,actions)
    return row
  }
  // Keep focus, scroll position and pointer targets stable on latency updates.
  function list() {
    const root = $('hostList')
    const prior = new Map(Array.from(root.children,row=>[row.dataset.id,row]))
    state.hosts.forEach((h,i) => {
      const row = prior.get(h.id) || rowFor(h)
      prior.delete(h.id)
      const active = h.id===state.active
      row.classList.toggle('connected',h.connected)
      row.setAttribute('aria-current',String(active))
      const label = row.querySelector('strong')
      label.textContent = label.title = name(h)
      row.querySelector('.hostStatus').textContent = status(h)
      row.querySelector('.hostLatency').textContent = latency(h)
      const issue = row.querySelector('.hostIssue')
      issue.hidden = !!h.connected || h.status==='connecting' || !h.error
      issue.textContent = issue.hidden ? '' : explain(h.error)
      const use = row.querySelector('.hostDefault')
      use.hidden = active || !h.connected
      if (h.id!=='local') {
        row.querySelector('.hostDelete').hidden = active
        row.querySelector('.hostReconnect').hidden = h.connected || h.status==='connecting'
      }
      if (root.children[i]!==row) root.insertBefore(row,root.children[i] || null)
    })
    for (const row of prior.values()) row.remove()
  }
  function event(e) {
    if (!Array.isArray(e?.hosts) || !e.active) return
    ++revision
    state = {active:e.active,hosts:e.hosts}
    toolbar()
    if ($('hostDialog').open && page==='list') list()
    hostsChanged(state.hosts)
  }
  async function refresh() {
    const request = ++revision
    const data = await api('hostList')
    if (revision===request) event(data)
    return state
  }
  function error(code) {
    const box = $('hostError')
    box.hidden = !code
    box.textContent = code ? explain(code) : ''
  }
  function translate() {
    $('hostTitle').textContent = ({list:title(),add:addTitle(),edit:editTitle(),rename:word('rename'),remove:removeTitle()})[page]
    const pairing = page==='add' || page==='edit'
    $('hostOverview').hidden = $('hostAdd').hidden = page!=='list'
    $('hostForm').hidden = $('hostBack').hidden = page==='list'
    $('hostName').parentElement.hidden = page==='remove'
    $('hostPairing').hidden = !pairing
    $('hostRemove').hidden = page!=='remove'
    if (page==='remove') $('hostRemove').textContent = t(
      'Remove “'+name(target)+'” and its saved connection from this Mac? Projects and chats on the server will be kept.',
      '移除「'+name(target)+'」并清除本机保存的连接信息？服务器上的项目和对话会保留。')
    $('hostSave').textContent = pairing ? t('Save & connect','保存并连接') : page==='remove' ? t('Remove','移除') : word('ok')
    $('hostSave').classList.toggle('remove',page==='remove')
    if (page==='list') list()
  }
  function clearFields() {
    for (const id of ['hostAddress','hostPassword','hostName']) $(id).value = ''
  }
  function show(next,id) {
    const h = id && state.hosts.find(host=>host.id===id)
    if (id && !h) return
    page = next
    target = h
    error()
    clearFields()
    if (h) $('hostName').value = name(h)
    translate()
    if (page==='list') $('hostAdd').focus({preventScroll:true})
    else if (page==='remove') $('hostCancel').focus()
    else if (page==='edit') $('hostAddress').focus()
    else $('hostName').select()
  }
  async function run(action,args) {
    if (pending) return
    pending = true
    const dialog = $('hostDialog')
    dialog.setAttribute('aria-busy','true')
    error()
    try {
      if (action==='hostSwitch' && await prepareHostSwitch()===false) return
      const next = await api(action,args)
      event(next)
      if (action==='hostSwitch') dialog.close()
      else if (page!=='list' && dialog.open) show('list')
    } catch (err) {
      error(err.message || String(err))
    } finally {
      pending = false
      dialog.removeAttribute('aria-busy')
    }
  }
  function save(e) {
    e.preventDefault()
    if (pending) return
    if (page==='remove') return run('hostDelete',{id:target.id})
    const label = $('hostName').value.trim()
    if (!label || Array.from(label).length>64) {
      error('AI_HOST_NAME')
      return $('hostName').focus()
    }
    if (page==='rename') return run('hostRename',{id:target.id,name:label})
    const address = $('hostAddress').value.trim()
    if (!address) {
      error('AI_HOST_ADDRESS')
      return $('hostAddress').focus()
    }
    const args = {name:label,address,password:$('hostPassword').value}
    if (page==='edit') args.id = target.id
    return run(page==='edit' ? 'hostEdit' : 'hostAdd',args)
  }
  function language() {
    tip($('hubHosts'),title())
    tip($('hostAdd'),addTitle())
    tip($('hostBack'),t('Back to hosts','返回 Host 列表'))
    $('hostHint').textContent = t(
      'The default host supplies projects, agents and chats. Switching hosts leaves running tasks on their original host.',
      '项目、智能体和对话来自默认主机。切换后，运行中的任务仍在原主机执行。')
    $('hostName').previousElementSibling.textContent = t('Host name','Host 名称')
    $('hostName').placeholder = t('Office Mac','办公室的 Mac')
    $('hostAddress').previousElementSibling.textContent = t('Paseo pairing link or server address','Paseo 配对链接或服务器地址')
    $('hostAddressHint').textContent = t(
      'Paste the link or QR content from Paseo. You can also use a wss:// address or ws://localhost:6767.',
      '粘贴 Paseo 的配对链接或二维码内容，也可使用 wss:// 地址或 ws://localhost:6767。')
    $('hostPassword').previousElementSibling.textContent = t('Server password','服务器密码')
    $('hostPassword').placeholder = t('Leave blank if not required','未设置密码时留空')
    $('hostPrivacy').textContent = t(
      'AI Hub saves the connection and password unencrypted in a private file accessible only to your Mac account.',
      'AI Hub 将连接信息和密码以明文保存在本机私有文件中，仅当前系统用户可读写。')
    toolbar()
    $('hostList').replaceChildren()
    if ($('hostDialog').open) translate()
  }
  function open() {
    const dialog = $('hostDialog')
    if (dialog.open || pending) return
    show('list')
    dialog.showModal()
    refresh().catch(err=>error(err.message || String(err)))
  }
  function bind() {
    const dialog = $('hostDialog')
    dialog.addEventListener('click',e=>{
      if (pending) { e.preventDefault(); e.stopPropagation() }
    },true)
    $('hubHosts').onclick = $('activeHost').onclick = open
    $('hostAdd').onclick = () => show('add')
    $('hostClose').onclick = () => dialog.close()
    $('hostBack').onclick = $('hostCancel').onclick = () => show('list')
    $('hostForm').onsubmit = save
    dialog.oncancel = e => {
      if (pending || page!=='list') e.preventDefault()
      if (!pending && page!=='list') show('list')
    }
    dialog.onclose = () => {
      if (dialog.open) return
      clearFields()
      page = 'list'
      target = null
    }
    document.addEventListener('visibilitychange',() => {
      if (document.hidden && dialog.open && page!=='list') dialog.close()
    })
  }
  return {bind,language,refresh,event,open,current,active:()=>state.active,remote:()=>state.active!=='local'}
})()
