'use strict'
const $ = id => document.getElementById(id)
const all = selector => [...document.querySelectorAll(selector)]
let zh, workspace, library, envID = '', historyItems = [], r = newRequest(), dirty = false
let tab = 'params', view = 'saved', result, busy, saving = false, toastTimer
const t = (en, chinese) => zh ? chinese : en
const narrow = matchMedia('(max-width:840px)')
const clone = obj => structuredClone(obj)
const groupName = () => t('My requests', '我的请求')
const checkNames = () => ({
  status:t('Status equals', '状态码等于'), time:t('Faster than (ms)', '耗时小于 (ms)'),
  exists:t('JSON path exists', 'JSON 路径存在'), equals:t('JSON value equals', 'JSON 值等于'),
  contains:t('Body contains', '响应体包含')
})

function el(tag, text, style) {
  const node = document.createElement(tag)
  if (text !== undefined) node.textContent = text
  if (style) node.className = style
  return node
}
function icon(name) {
  const svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg')
  const use = document.createElementNS(svg.namespaceURI, 'use')
  use.setAttribute('href', '#' + name + '-icon')
  svg.append(use)
  return svg
}
function button(title, click, style) {
  const b = el('button', title, style)
  b.onclick = click
  return b
}
function input(value, placeholder, change, type = 'text') {
  const i = el('input')
  i.type = type
  i.autocomplete = 'off'
  i.spellcheck = false
  i.value = value
  i.placeholder = placeholder
  i.setAttribute('aria-label', placeholder)
  i.oninput = () => change(i.value)
  return i
}
function toggle(value, hint, change) {
  const i = el('input')
  i.type = 'checkbox'
  i.checked = value
  i.title = hint
  i.setAttribute('aria-label', hint)
  i.onchange = () => change(i.checked)
  return i
}
function checkbox(value, label, change) {
  const box = el('label', undefined, 'check')
  box.append(toggle(value, label, change), label)
  return box
}
function select(values, value, change) {
  const node = el('select')
  for (const [key, name] of Object.entries(values)) node.add(new Option(name, key))
  node.value = value
  node.onchange = () => change(node.value)
  return node
}
function empty(symbol, title, note) {
  const box = el('div', undefined, 'empty')
  box.append(icon(symbol), el('strong', title), el('div', note))
  return box
}
function toast(text) {
  clearTimeout(toastTimer)
  $('toast').hidden = false
  $('toast').textContent = text
  toastTimer = setTimeout(() => { $('toast').hidden = true }, 3300)
}
function explain(e) {
  return ({
    PERMISSION_DENIED:t('Allow HTTP in Settings → Plug-ins → Postman → Configure.', '请在「设置 → 插件 → Postman → 配置」中允许 HTTP。'),
    INVALID_REQUEST:t('Check the URL, method and body.', '请检查地址、请求方法与请求体。'),
    INVALID_HEADER:t('Invalid or restricted HTTP header.', '请求头无效或由系统控制。'),
    INVALID_RESPONSE:t('This response is not UTF-8 text.', '响应不是 UTF-8 文本。'),
    RESPONSE_TOO_LARGE:t('Response exceeds 10 MiB.', '响应超过 10 MiB。'),
    REQUEST_TOO_LARGE:t('Too much data. Requests allow 10 MiB, the saved library 4 MiB.', '数据过大。请求体最大 10 MiB，配置文件最大 4 MiB。'),
    CANCELLED:t('Request cancelled.', '请求已取消。'),
    TIMEOUT:t('Request timed out after 30 seconds.', '请求超时（30 秒）。'),
    NETWORK_ERROR:t('Check the server address, network and TLS certificate.', '请检查服务地址、网络和 TLS 证书。'),
    CONFLICT:t('Library changed. Reopen Postman before saving.', '配置已在别处修改，请重新打开 Postman 后再保存。'),
    STORAGE_ERROR:t('Could not access the local library.', '无法读写本机配置文件。')
  })[e.message] || e.message
}
async function copyText(text) {
  try {
    if (!await workspace('copy', {text})) throw Error(t('Copy failed.', '复制失败。'))
    toast(t('Copied', '已复制'))
  } catch (e) { toast(explain(e)) }
}
function modal(title, nodes, action, accept, extra) {
  const panel = $('dialog'), footer = panel.querySelector('footer')
  panel.querySelector('strong').textContent = title
  const error = el('div', '', 'danger')
  $('fields').replaceChildren(...nodes, error)
  const cancel = button(t('Cancel', '取消'), closeDialog)
  const ok = button(action, async () => {
    if (saving) return
    ok.disabled = true
    try { await accept() }
    catch (e) { error.textContent = explain(e); error.scrollIntoView({block:'nearest'}) }
    finally { ok.disabled = false }
  }, 'primary')
  footer.replaceChildren(cancel, ok)
  if (extra) { extra.style.marginRight = 'auto'; footer.prepend(extra) }
  if (!panel.open) panel.showModal()
}
function closeDialog() {
  if (!saving) { $('dialog').close(); $('fields').replaceChildren() }
}
function confirmAction(title, message, action, accept) {
  modal(title, [el('div',message)], action, async () => { await accept(); closeDialog() })
}

async function persist(changes) {
  if (saving || !library) throw Error(t('Library not available.', '配置暂时不可用。'))
  const next = {...library, ...changes, revision:uid()}
  const environments = next.environments.map(env => ({
    ...env, vars:env.vars.map(v => v.secret && !v.remember ? {...v, value:''} : v)
  }))
  saving = true
  try {
    await workspace('save', {text:JSON.stringify({...next,environments}), revision:library.revision})
    library = next
    renderList()
    renderEnvironments()
  } finally { saving = false }
}
function changed() {
  dirty = true
  $('dirty').hidden = false
  tabState()
}
function switchTo(next, focus = 'params', modified = false) {
  if (busy) return toast(t('Cancel the current request first.', '请先取消正在发送的请求。'))
  function apply() {
    r = clone(next)
    // Respect a manually selected environment when switching requests.
    if (!envID && r.environmentID) {
      envID = r.environmentID
      renderEnvironments()
    }
    tab = focus
    dirty = modified
    result = null
    if (narrow.matches) document.body.classList.add('collapsed')
    $('workspace').classList.remove('full')
    renderRequest()
    renderList()
    renderResponse()
  }
  if (dirty) confirmAction(t('Discard unsaved edits?', '放弃未保存的修改？'), t('Save first to keep this request.', '如需保留当前请求，请先保存。'), t('Discard', '放弃修改'), apply)
  else apply()
}
function renderList() {
  const list = $('list')
  list.replaceChildren()
  for (const b of all('#sources button')) b.classList.toggle('selected', b.dataset.view === view)
  const saved = view === 'saved', search = $('filter').value.toLowerCase().trim()
  $('export').textContent = saved ? t('Export','导出集合') : t('Clear history','清除历史')
  const groups = new Map()
  for (const req of saved ? library?.requests || [] : historyItems) {
    if (search && ![req.name, req.group, req.method, req.url].join(' ').toLowerCase().includes(search)) continue
    const key = saved ? req.group : ''
    if (!groups.has(key)) groups.set(key, [])
    groups.get(key).push(req)
  }
  if (!groups.size) {
    const box = search ? empty('search', t('No matches','没有匹配的请求'),'') :
      saved ? empty('folder',t('No saved requests','还没有保存的请求'),t('Save a request to reuse it here.','保存请求后，可在这里选择并复测。')) :
      empty('clock',t('No history yet','暂无历史'),t('The last 30 sends stay in this tab.','当前标签保留最近 30 次发送记录。'))
    if (saved && !search) box.append(button(t('Import cURL or collection','导入 cURL 或集合'),showImport))
    list.append(box)
  }
  for (const [name, group] of groups) {
    const items = el('div')
    if (saved) {
      const head = button('', () => { items.hidden = !items.hidden }, 'group')
      head.append(icon('folder'), el('span',name), el('small',group.length))
      list.append(head)
    }
    for (const item of group) {
      const b = button('', () => {
        if (saved && item.id === r.id && !dirty) { if (narrow.matches) document.body.classList.add('collapsed'); return }
        const request = saved ? item : item.request
        switchTo(request, request.mode === 'none' ? 'params' : 'body')
      }, 'item' + (saved && item.id === r.id ? ' selected' : ''))
      const method = el('b',item.method,'method')
      method.dataset.method = item.method
      b.title = item.name + '\n' + item.url
      b.append(method, el('span',item.name || item.url))
      if (!saved) b.append(el('small',item.status + ' · ' + item.time))
      items.append(b)
    }
    list.append(items)
  }
}
function saveRequest() {
  const name = input(r.name || r.url.split('/').filter(Boolean).pop() || '', t('Request name','请求名称'),()=>{})
  const group = input(r.group || groupName(),t('Collection','集合'),()=>{})
  const names = el('datalist')
  names.id = 'folders'
  for (const item of new Set(library.requests.map(i => i.group))) names.append(new Option(item,item))
  group.setAttribute('list','folders')
  const info = t('Stored in a local plaintext file. Authorization values require “Remember”. Use variables for sensitive headers, URLs and bodies.',
    '配置以明文保存在本机。认证密钥仅在勾选「记住」后保存。请求头、地址和正文中的敏感内容请用变量代替。')
  modal(t('Save request','保存请求'),[el('label',name.placeholder), name, el('label',group.placeholder),group,names,el('p',info,'hint')], t('Save','保存'),async () => {
    if (!name.value.trim() || !group.value.trim()) throw Error(t('Enter a name and collection.', '请输入名称和集合。'))
    const next = {...r,name:name.value.trim(),group:group.value.trim(),id:r.id || uid(),environmentID:envID}
    const saved = scrub(next)
    if (next.auth.remember) saved.auth.value = next.auth.value
    const requests = library.requests.filter(req => req.id !== next.id)
    await persist({requests:[...requests,saved]})
    r = next
    dirty = false
    view = 'saved'
    $('filter').value = ''
    renderRequest()
    renderList()
    closeDialog()
    toast(t('Request saved','请求已保存'))
  })
  name.focus()
  name.select()
}

function renderEnvironments() {
  const menu = $('env')
  menu.replaceChildren(new Option(t('No environment','不使用环境'),''))
  for (const env of library.environments) menu.add(new Option(env.name,env.id))
  menu.value = envID
  if (!menu.value) { envID = ''; menu.value = '' }
  menu.parentElement.classList.toggle('active', !!envID)
}
const environment = () => library.environments.find(env => env.id === envID)
function editEnvironment(current) {
  const env = current ? clone(current) : {name:'',vars:[row('baseUrl')]}
  const name = input(env.name,t('Environment name, e.g. Development','环境名称，例如开发环境'),()=>{})
  const nodes = [el('label',t('Environment name','环境名称')), name]
  if (current) {
    const actions = el('div',undefined,'hrow')
    actions.append(el('strong',t('Variables','变量')),button(t('+ New environment','＋ 新建环境'),()=>editEnvironment()))
    nodes.push(actions)
  }
  nodes.push(table(env.vars,'env'),el('p',t(
    'Use {{baseUrl}} in requests. Secret values stay in this tab unless you check Remember. Remembered values are stored in plaintext on this Mac.',
    '请求中用 {{baseUrl}} 引用变量。私密值仅在当前标签有效，勾选「记住」后将以明文保存在本机。'),'hint'))
  const remove = current ? button(t('Delete','删除'), () => {
    confirmAction(t('Delete environment?','删除环境？'), current.name, t('Delete','删除'), async () => {
      await persist({environments:library.environments.filter(v => v.id !== current.id)})
      envID = ''
      renderEnvironments()
    })
  },'danger') : null
  modal(t('Environments','环境配置'),nodes,t('Save and use','保存并使用'),async () => {
    env.name = name.value.trim()
    env.id ||= uid()
    const others = library.environments.filter(v => v.id !== env.id)
    if (!env.name || others.some(v => v.name === env.name)) throw Error(t('Enter a unique name.', '请输入不重复的环境名称。'))
    const vars = env.vars.filter(v => v.key.trim() || v.value).map(v => ({...v,key:v.key.trim(),enabled:true}))
    if (vars.some(v => !v.key || /[{}]/.test(v.key)) || new Set(vars.map(v => v.key)).size !== vars.length) {
      throw Error(t('Variable names must be unique and nonempty.', '变量名不能为空或重复。'))
    }
    await persist({environments:[...others,{...env,vars}]})
    envID = env.id
    renderEnvironments()
    closeDialog()
    toast(t('Environment selected','已切换环境') + ' · ' + env.name)
  },remove)
  name.focus()
}

function table(rows, kind) {
  const grid = el('div',undefined,'grid')
  const env = kind === 'env', test = kind === 'checks'
  const style = 'line' + (env ? ' envRow' : test ? ' testRow' : '')
  const key = t('Key','名称'), value = t('Value','值'), secret = t('Secret','私密'), remember = t('Keep','记住')
  const columns = env ? [key,value,secret,remember,''] : test ? ['',t('Check','检查项'),t('JSON path','JSON 路径'),t('Expected','预期值'),''] : ['',key,value,'']
  const head = el('div',undefined,style + ' head')
  for (const col of columns) head.append(el('span',col))
  grid.append(head)
  function update() {
    if (env) return
    changed()
    if (kind === 'params') $('url').value = displayURL(r)
  }
  function append(data) {
    const line = el('div',undefined,style)
    function modify() {
      if (!rows.includes(data)) {
        rows.push(data)
        addBlank()
      }
      line.classList.toggle('off', !data.enabled)
      update()
    }
    let protect, visibility
    const name = input(data.key, test ? '$.data.id' : key, v => {
      data.key = v
      if (env && sensitive(v)) {
        data.secret = true
        protect.checked = true
        visibility()
      }
      modify()
    })
    const field = input(data.value,value, v => { data.value = v; modify() })
    if (env) {
      protect = toggle(data.secret,secret,v => { data.secret = v; visibility(); modify() })
      const save = toggle(data.remember,remember,v => { data.remember = v; modify() })
      visibility = () => {
        field.type = data.secret ? 'password' : 'text'
        save.disabled = !data.secret
        if (!data.secret) data.remember = save.checked = false
      }
      visibility()
      line.append(name,field,protect,save)
    } else {
      const enable = toggle(data.enabled,t('Include','启用'),v => { data.enabled = v; modify() })
      line.classList.toggle('off', !data.enabled)
      line.append(enable)
      if (test) {
        const render = () => {
          name.disabled = !['exists','equals'].includes(data.type)
          name.placeholder = name.disabled ? '—' : '$.data.id'
          field.disabled = data.type === 'exists'
          field.placeholder = field.disabled ? '—' : data.type === 'status' ? '200' : value
        }
        line.append(select(checkNames(),data.type,type => {data.type = type; render(); modify()}))
        render()
      }
      line.append(name,field)
    }
    const del = button('×',()=>{
      const index = rows.indexOf(data)
      if (index !== -1) rows.splice(index,1)
      line.remove()
      if (index === -1) addBlank()
      update()
    })
    del.title = t('Remove row','移除此行')
    line.append(del)
    grid.append(line)
  }
  function addBlank() { append(test ? {...row(),type:'status'} : row()) }
  rows.forEach(append)
  addBlank()
  return grid
}

function tabState() {
  for (const b of all('#editTabs [data-tab]')) {
    const key = b.dataset.tab
    b.classList.toggle('selected', key === tab)
    const count = key === 'auth' ? +(r.auth.type !== 'none') : key === 'body' ? +(r.mode !== 'none' && !['GET','HEAD'].includes(r.method)) :
      key === 'checks' ? r.checks.filter(c => c.enabled).length : active(r[key]).length
    if (count) b.dataset.count = count
    else delete b.dataset.count
  }
}
function renderRequest() {
  $('method').value = $('method').dataset.method = r.method
  $('url').value = displayURL(r)
  $('name').value = r.name
  $('dirty').hidden = !dirty
  $('remove').hidden = !r.id
  renderEditor()
}
function renderEditor() {
  tabState()
  const editor = $('editor')
  editor.replaceChildren()
  const bar = el('div',undefined,'bar')
  if (tab === 'auth') {
    const a = r.auth
    const form = el('div',undefined,'form')
    function add(title,node) {form.append(el('label',title),node)}
    add(t('Type','认证方式'),select({none:t('No auth','无认证'),bearer:'Bearer Token',basic:'Basic Auth',key:'API Key'},a.type,v=>{
      a.type = v; a.value = ''; a.remember = false; changed(); renderEditor()
    }))
    if (a.type === 'basic') add(t('Username','用户名'),input(a.user,'Username',v=>{a.user = v; changed()}))
    if (a.type === 'key') {
      add(t('Name','名称'),input(a.key,'X-API-Key',v=>{a.key = v; changed()}))
      add(t('Add to','添加到'),select({header:t('Headers','请求头'),query:t('Query params','查询参数')},a.location,v=>{a.location = v; changed()}))
    }
    if (a.type !== 'none') {
      const field = input(a.value,'{{token}}',v=>{a.value = v; changed()},'password')
      const wrap = el('div',undefined,'hrow')
      const reveal = button(t('Show','显示'), () => {
        const show = field.type === 'password'
        field.type = show ? 'text' : 'password'
        reveal.textContent = show ? t('Hide','隐藏') : t('Show','显示')
      },'outline')
      wrap.append(field,reveal)
      add(a.type === 'basic' ? t('Password','密码') : a.type === 'key' ? 'API Key' : 'Token',wrap)
      add('',checkbox(!!a.remember,t('Remember in this request (local plaintext)','记住密钥（保存在本机明文配置中）'),v=>{a.remember = v; changed()}))
    }
    editor.append(form,el('div',t('Use {{token}} to switch credentials with environments.','也可用 {{token}} 引用环境变量，切换环境时一并更换认证信息。'),'hint'))
    return
  }
  if (tab === 'body') {
    if (['GET','HEAD'].includes(r.method)) {
      editor.append(empty('send',r.method + t(' sends no body',' 不发送请求体'),t('Add query parameters or change the method.', '请使用查询参数，或切换请求方法。')))
      return
    }
    bar.append(select({none:t('None','无'),json:'JSON',raw:t('Text','纯文本'),form:'x-www-form-urlencoded'},r.mode,v=>{r.mode = v;changed();renderEditor()}))
    editor.append(bar)
    if (r.mode === 'form') editor.append(table(r.form,'form'))
    if (!['json','raw'].includes(r.mode)) return
    const body = el('textarea')
    body.id = 'body'
    body.spellcheck = false
    body.placeholder = r.mode === 'json' ? '{\n  "name": "{{name}}"\n}' : t('Request text','请求内容')
    body.value = r.body
    body.oninput = () => {r.body = body.value;changed()}
    function format(compact) {
      try { body.value = formatJSON(body.value, compact); body.oninput() }
      catch (e) { toast(e.message) }
    }
    if (r.mode === 'json') bar.append(button(t('Format','格式化'),()=>format(false),'push'),button(t('Minify','压缩'),()=>format(true)))
    editor.append(body)
    return
  }
  const titles = {params:t('Query parameters','查询参数'),headers:t('Request headers','请求头'),checks:t('Run on every response','每次收到响应后自动检查')}
  bar.append(el('strong',titles[tab]))
  if (tab !== 'checks') {
    bar.append(button(t('Bulk edit','批量编辑'),()=>{
      const key = tab
      const area = el('textarea')
      area.spellcheck = false
      area.value = r[key].map(i=>(i.enabled ? '' : '// ') + i.key + ': ' + i.value).join('\n')
      modal(t('One key: value per line','每行一项，格式为 名称: 值'),[area],t('Apply','应用'),()=>{
        const next = area.value.split('\n').filter(v=>v.trim()).map(line=>{
          const at = line.indexOf(':')
          if (at < 1) throw Error(t('Missing colon','缺少冒号'))
          return row(line.slice(0,at).replace(/^\/\/ /,'').trim(),line.slice(at+1).trim(),!line.startsWith('// '))
        })
        r[key] = next
        changed(); renderRequest(); closeDialog()
      })
    },'push'))
  }
  editor.append(bar,table(r[tab],tab))
}

let resultTab = 'pretty', copied = '', found = [], matchIndex = 0
function renderResponse() {
  const box = $('output'), metrics = $('metrics')
  metrics.replaceChildren()
  box.replaceChildren()
  $('resultTabs').hidden = !result || !!result.error
  $('findBar').hidden = true
  $('find').value = ''
  copied = ''
  if (busy) {
    box.append(empty('send',t('Sending request…','正在发送请求…'),t('Press Esc to cancel','按 Esc 取消')))
  } else if (!result) {
    const state = empty('send',t('Ready to send','等待发送'),t('Enter a URL and press ⌘ ↵ to send.', '输入请求地址，按 ⌘ ↵ 发送。'))
    state.append(button(t('Import cURL','导入 cURL'),showImport),button(t('Set up environment','配置环境'),()=>editEnvironment(environment())))
    box.append(state)
  } else if (result.error) {
    const state = empty('clock',t('Request not completed','请求未完成'),result.error)
    state.append(button(t('Try again','重试'),sendRequest))
    box.append(state)
  } else {
    const names = {200:'OK',201:'Created',202:'Accepted',204:'No Content',301:'Moved',302:'Found',304:'Not Modified',
      400:'Bad Request',401:'Unauthorized',403:'Forbidden',404:'Not Found',409:'Conflict',422:'Unprocessable',429:'Too Many Requests',
      500:'Server Error',502:'Bad Gateway',503:'Unavailable'}
    const status = result.status + ' ' + (names[result.status] || '')
    metrics.append(el('b',status,result.ok ? 'ok' : 'bad'),el('span',result.ms + ' ms'),
      el('span',result.bytes < 1024 ? result.bytes + ' B' : (result.bytes/1024).toFixed(1) + ' KiB'))
    const checks = result.tests
    const count = checks.filter(c=>c.pass).length
    if (checks.length) metrics.append(el('span',count + '/' + checks.length + t(' passed',' 通过'),count === checks.length ? 'ok' : 'bad'))
    const key = document.querySelector('[data-result="checks"]')
    if (checks.length) key.dataset.count = checks.length
    else delete key.dataset.count
    renderResultTab()
  }
}
function renderResultTab() {
  const box = $('output')
  box.replaceChildren()
  $('findBar').hidden = true
  $('find').value = ''
  $('search').hidden = !['pretty','raw'].includes(resultTab)
  for (const b of all('[data-result]')) b.classList.toggle('selected',b.dataset.result === resultTab)
  function pair(key, value, style = 'key') {
    const line = el('div',undefined,'pair')
    line.append(el('b',key,style),el('span',value))
    box.append(line)
  }
  if (resultTab === 'headers') {
    const pairs = Object.entries(result.headers)
    for (const [key,value] of pairs) pair(key,value)
    copied = pairs.map(([k,v])=>k + ': ' + v).join('\n')
  } else if (resultTab === 'checks') {
    const lines = []
    if (!result.tests.length) box.append(empty('sliders',t('No tests','未配置测试'),t('Add checks in Tests, then send again.','在「测试」中添加检查条件并重新发送。')))
    for (const c of result.tests) {
      const status = c.pass ? t('Passed','通过') : t('Failed','失败')
      let label = [checkNames()[c.type],['exists','equals'].includes(c.type) ? c.key : '',c.type === 'exists' ? '' : c.value].filter(Boolean).join(' ')
      if (!c.pass && c.type !== 'contains') label += t(' · Received ',' · 实际值 ') + (JSON.stringify(c.actual)?.slice(0,200) ?? t('missing','缺失'))
      pair(status,label,c.pass ? 'ok' : 'bad')
      lines.push(status + ' ' + label)
    }
    copied = lines.join('\n')
  } else {
    const json = resultTab === 'pretty' && result.bytes < 512 * 1024
    copied = result.body
    if (json) {
      try { copied = formatJSON(result.body) } catch {}
    }
    if (!copied) box.append(empty('send', t('Empty response','响应体为空'), ''))
    else {
      if (!json && resultTab === 'pretty') box.append(el('div',t('Large response shown as raw text.','响应较大，已按原文显示。'),'hint'))
      renderText()
    }
  }
  box.scrollTop = 0
}
function renderText() {
  const box = $('output')
  box.querySelector('pre')?.remove()
  const pre = el('pre')
  box.append(pre)
  const term = $('find').value
  found = []
  matchIndex = 0
  if (term) {
    const target = copied.toLowerCase(), key = term.toLowerCase()
    let at = 0, next
    while (found.length < 1000 && (next = target.indexOf(key,at)) >= 0) {
      const mark = el('mark', copied.slice(next,next+key.length))
      found.push(mark)
      pre.append(copied.slice(at,next),mark)
      at = next + key.length
    }
    pre.append(copied.slice(at))
    navigate(0)
  } else if (resultTab === 'pretty' && copied.length < 100000 && /^[\[{]/.test(copied)) {
    let at = 0
    for (const match of copied.matchAll(/"(?:\\.|[^"\\])*"|-?\d+(?:\.\d+)?(?:[eE][+-]?\d+)?|\b(?:true|false|null)\b/g)) {
      const end = match.index + match[0].length
      const style = match[0][0] === '"' ? (copied[end] === ':' ? 'key' : 'string') : /[a-z]/.test(match[0][0]) ? 'literal' : 'number'
      pre.append(copied.slice(at,match.index),el('span',match[0],style))
      at = end
    }
    pre.append(copied.slice(at))
  } else pre.textContent = copied
  if (!term) $('matches').textContent = ''
}
function navigate(delta) {
  found[matchIndex]?.classList.remove('current')
  matchIndex = found.length ? (matchIndex + delta + found.length) % found.length : 0
  $('matches').textContent = found.length ? (matchIndex + 1) + ' / ' + found.length + (found.length === 1000 ? '+' : '') : '0'
  found[matchIndex]?.classList.add('current')
  found[matchIndex]?.scrollIntoView({block:'center'})
}
function sending(active) {
  $('env').disabled = $('manage').disabled = $('remove').disabled = active
  $('send').classList.toggle('running',active)
  $('send').querySelector('span').textContent = active ? t('Cancel','取消') : t('Send','发送')
  $('send').querySelector('kbd').textContent = active ? 'Esc' : '⌘ ↵'
  $('send').querySelector('use').setAttribute('href',active ? '#close-icon' : '#send-icon')
}
async function sendRequest() {
  if (busy) { busy.abort(); return }
  const request = clone(r)
  const controller = new AbortController()
  busy = controller
  result = null
  sending(true)
  renderResponse()
  try {
    const spec = buildRequest(request, environment()?.vars)
    if (!await workspace('authorize')) throw Error('PERMISSION_DENIED')
    const start = performance.now()
    const response = await LT.http.request({...spec, signal:controller.signal})
    result = {...response, ms:Math.round(performance.now() - start), bytes:sizeOf(response.body)}
    result.tests = runChecks(request.checks, result)
    resultTab = 'pretty'
    const safe = scrub(request)
    safe.id = ''
    if (sizeOf(JSON.stringify(safe)) < 65536) {
      historyItems.unshift({name:safe.name,method:safe.method,url:safe.url,request:safe,status:response.status,
        time:new Date().toTimeString().slice(0,5)})
      historyItems.length = Math.min(historyItems.length,30)
      renderList()
    }
  } catch (e) {
    result = {error:explain(e)}
  } finally {
    busy = null
    sending(false)
    renderResponse()
  }
}

function showImport() {
  const area = el('textarea')
  area.spellcheck = false
  area.placeholder = "curl 'http://localhost:3000/users' -H 'Accept: application/json'"
  modal(t('Import cURL or Postman v2 JSON','导入 cURL 或 Postman v2 集合'),[
    area,el('div',t('Paste text only. cURL opens for review. Collections are saved locally without auth secrets or scripts.',
      '粘贴文本。cURL 仅载入编辑器供检查；集合会保存至本机，不导入认证密钥和脚本。'),'hint')
  ],t('Import','导入'),async ()=>{
    const text = area.value.trim().replace(/\\\r\n/g,'\\\n')
    if (text.startsWith('curl')) {
      const request = fromCurl(text)
      closeDialog()
      switchTo(request,request.mode === 'none' ? 'params' : 'body',true)
    } else {
      const items = importCollection(text)
      await persist({requests:[...library.requests,...items]})
      view = 'saved'
      $('filter').value = ''
      renderList()
      closeDialog()
      toast(t('Imported requests','已导入请求') + ' · ' + items.length)
    }
  })
  area.focus()
}
function showCode(collection) {
  const area = el('textarea')
  area.readOnly = true
  area.spellcheck = false
  try {
    if (collection) area.value = exportCollection(library.requests)
    else {
      const safe = scrub(r)
      const mark = item => {if (!item.value && sensitive(item.key)) item.value = 'REDACTED'}
      for (const item of [...safe.headers,...safe.params,...safe.form]) mark(item)
      if (safe.auth.type !== 'none') safe.auth.value = 'REDACTED'
      const vars = environment()?.vars.map(v => v.secret ? {...v,value:'REDACTED'} : v)
      const spec = buildRequest(safe, vars)
      if (safe.auth.type === 'basic') spec.headers.authorization = 'Basic REDACTED'
      area.value = toCurl(spec)
    }
    modal(collection ? t('Postman v2.1 collection','Postman v2.1 集合') : 'cURL',
      [area,el('p',t('Auth secrets are omitted. Check the URL and body before sharing.', '已移除认证密钥。分享前请检查地址和请求体。'),'hint')],
      t('Copy','复制'),()=>{closeDialog(); copyText(area.value)})
  } catch (e) { toast(explain(e)) }
}

function bind() {
  $('close').onclick = closeDialog
  $('dialog').oncancel = e => {e.preventDefault();closeDialog()}
  $('new').onclick = $('newMore').onclick = () => switchTo(newRequest())
  $('import').onclick = $('importMore').onclick = showImport
  $('export').onclick = () => {
    if (view === 'saved') showCode(true)
    else {historyItems = []; renderList()}
  }
  $('filter').oninput = renderList
  for (const b of all('#sources button')) b.onclick = () => {view = b.dataset.view;renderList()}
  $('manage').onclick = () => editEnvironment(environment())
  $('env').onchange = () => {
    envID = $('env').value
    renderEnvironments()
    result = null
    if (!busy) renderResponse()
  }
  $('name').oninput = () => {r.name = $('name').value;changed()}
  $('save').onclick = saveRequest
  $('more').onclick = () => { $('actions').hidden = !$('actions').hidden }
  document.addEventListener('click',e=>{
    if (!e.target.closest('#more')) $('actions').hidden = true
  })
  document.addEventListener('pointerdown',e=>{
    if (narrow.matches && !document.body.classList.contains('collapsed') && e.target.closest('main')) {
      e.preventDefault()
      document.body.classList.add('collapsed')
    }
  })
  $('duplicate').onclick = () => switchTo({...r,id:'',name:(r.name || r.url) + t(' copy',' 副本')}, tab,true)
  $('curl').onclick = $('code').onclick = () => showCode(false)
  $('remove').onclick = () => confirmAction(t('Delete this request?', '删除此请求？'),r.name,t('Delete','删除'),async()=>{
    await persist({requests:library.requests.filter(i => i.id !== r.id)})
    dirty = false
    switchTo(newRequest())
  })
  $('toggleSide').onclick = () => document.body.classList.toggle('collapsed')
  narrow.onchange = () => document.body.classList.toggle('collapsed',narrow.matches)
  narrow.onchange()
  for (const method of methods) $('method').add(new Option(method,method))
  $('method').onchange = () => {
    r.method = $('method').value
    if (['POST','PUT','PATCH'].includes(r.method) && r.mode === 'none' && !r.body) {
      r.mode = 'json';r.body = '{}';tab = 'body'
    } else if (['GET','HEAD'].includes(r.method) && tab === 'body') tab = 'params'
    changed();renderRequest()
  }
  $('url').oninput = () => {
    splitURL(r, $('url').value)
    changed()
    if (tab === 'params') renderEditor()
  }
  $('url').addEventListener('paste', e => {
    const text = e.clipboardData?.getData('text/plain')?.trim()
    if (!text || !/^curl\s/.test(text)) return
    e.preventDefault()
    try {
      const request = fromCurl(text)
      switchTo(request,request.mode === 'none' ? 'params' : 'body',true)
    } catch (error) { toast(explain(error)) }
  })
  $('send').onclick = sendRequest
  for (const b of all('#editTabs [data-tab]')) b.onclick = () => {
    tab = b.dataset.tab
    $('workspace').classList.remove('full')
    renderEditor()
  }
  for (const b of all('[data-result]')) b.onclick = () => {resultTab=b.dataset.result;renderResultTab()}
  $('copy').onclick = () => copyText(copied)
  $('search').onclick = () => {$('findBar').hidden = false;$('find').focus();$('find').select()}
  $('find').oninput = renderText
  $('find').onkeydown = e=>{if (e.key === 'Enter') navigate(e.shiftKey ? -1 : 1)}
  $('next').onclick = ()=>navigate(1)
  $('prev').onclick = ()=>navigate(-1)
  $('endFind').onclick = () => {$('findBar').hidden=true;$('find').value='';renderText()}
  const divider = $('divider'), pane = $('workspace')
  $('maximize').onclick = () => pane.classList.toggle('full')
  const resize = y => {
    const rect = pane.getBoundingClientRect()
    const height = Math.max(80, Math.min(rect.height - 114, y - rect.top))
    pane.style.setProperty('--pane',100*height/rect.height+'%')
  }
  divider.onpointerdown = e => divider.setPointerCapture(e.pointerId)
  divider.onpointermove = e => { if (divider.hasPointerCapture(e.pointerId)) resize(e.clientY) }
  divider.ondblclick = () => pane.style.removeProperty('--pane')
  divider.onkeydown = e => {
    if (['ArrowUp','ArrowDown'].includes(e.key)) resize(divider.getBoundingClientRect().top+(e.key==='ArrowDown'?12:-12))
  }
  document.addEventListener('keydown', e=>{
    if ($('dialog').open || e.isComposing) return
    const key = e.key.toLowerCase()
    if (key === 'escape') {
      if (!$('actions').hidden) $('actions').hidden = true
      else if (!$('findBar').hidden) $('endFind').click()
      else if (busy) busy.abort()
      else pane.classList.remove('full')
    } else if ((e.metaKey || e.ctrlKey) && key === 's') {e.preventDefault();saveRequest()}
    else if ((e.metaKey || e.ctrlKey) && key === 'f' && !$('resultTabs').hidden && !$('search').hidden) {
      e.preventDefault();$('search').click()
    } else if (key === 'enter' && (e.metaKey || e.ctrlKey || e.target === $('url'))) {
      e.preventDefault()
      if (!busy) sendRequest()
    }
  })
}

LT.register({
  async open(options) {
    zh = options.locale === 'zh-Hans'
    workspace = options.workspace
    document.documentElement.lang = options.locale
    document.documentElement.classList.toggle('dark', options.dark)
    if (zh) {
      for (const e of all('[data-zh]')) e.textContent = e.dataset.zh
      for (const e of all('[data-ph]')) e.placeholder = e.dataset.ph
      for (const e of all('[data-tip]')) e.title = e.dataset.tip
    }
    document.body.hidden = false
    try {
      library = await workspace('load')
      if (library.version !== 1 || !Array.isArray(library.requests) || !Array.isArray(library.environments)) throw Error('STORAGE_ERROR')
      if (options.text) {
        const previous = JSON.parse(options.text)
        r = previous.r
        tab = previous.tab
        dirty = previous.dirty
        historyItems = previous.historyItems
        envID = previous.envID
        for (const env of library.environments) {
          for (const v of env.vars) {
            if (v.secret && !v.remember) v.value = previous.temporary.find(i=>i.id===env.id && i.key===v.key)?.value || ''
          }
        }
      }
      bind()
      renderEnvironments()
      renderList()
      renderRequest()
      renderResponse()
    } catch (e) {
      document.body.replaceChildren(empty('folder',t('Could not open the request library','无法打开请求集合'),explain(e)))
    }
  },
  session() {
    const temporary = (library?.environments || []).flatMap(env =>
      env.vars.filter(v=>v.secret && !v.remember).map(v=>({id:env.id,key:v.key,value:v.value})))
    return JSON.stringify({r,tab,dirty,envID,temporary,historyItems})
  },
  copy:()=>document.execCommand('copy'),
  paste:()=>document.execCommand('paste'),
  cut:()=>document.execCommand('cut'),
  undo:()=>document.execCommand('undo'),
  redo:()=>document.execCommand('redo'),
  selectAll:()=>document.execCommand('selectAll'),
  dispose:()=>busy?.abort()
})
