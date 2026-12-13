// Data-only HTTP model. Nothing from a response, collection or cURL string is executed.
'use strict'
const methods = ['GET', 'POST', 'PUT', 'PATCH', 'DELETE', 'HEAD', 'OPTIONS']
const row = (key = '', value = '', enabled = true) => ({key, value, enabled})
const newRequest = () => ({
  id: '', group: '', name: '', method: 'GET', url: '', params: [], headers: [],
  auth: {type: 'none', user: '', value: '', key: 'X-API-Key', location: 'header'},
  mode: 'none', body: '', form: [], checks: []
})
const active = rows => rows.filter(r => r.enabled && r.key.trim())
const uid = () => crypto.randomUUID()
const sizeOf = value => new TextEncoder().encode(value).length
const variable = /\{\{\s*([^{}]+?)\s*\}\}/g
const sensitive = key => /authorization|cookie|token|secret|password|passwd|api[-_]?key|signature|credential/i.test(key)
const reference = value => /^\{\{\s*[^{}]+\s*\}\}$/.test(value)
const keepReference = value => reference(value) ? value : ''

function splitURL(r, value) {
  const at = value.indexOf('?')
  r.url = at < 0 ? value : value.slice(0, at)
  const decode = s => {
    try { return decodeURIComponent(s.replace(/\+/g, ' ')) } catch { return s }
  }
  const params = at < 0 ? [] : value.slice(at + 1).split('&').filter(Boolean).map(item => {
    const idx = item.indexOf('=')
    return idx < 0 ? row(decode(item), '') : row(decode(item.slice(0, idx)), decode(item.slice(idx + 1)))
  })
  r.params = params.concat(r.params.filter(p => !p.enabled))
}

function displayURL(r) {
  const enc = s => encodeURIComponent(s).replace(/%7B/g, '{').replace(/%7D/g, '}')
  const pairs = active(r.params).map(p => enc(p.key) + '=' + enc(p.value))
  return r.url + (pairs.length ? '?' + pairs.join('&') : '')
}

function scrub(r) {
  const safe = structuredClone(r)
  // Credentials in the authority are never valid for the host transport.
  if (/^https?:\/\/[^/?#]*@/i.test(safe.url.trim())) {
    throw Error(t('Move URL credentials to Auth before saving.', '请将地址中的账号和密码移到认证页后再保存。'))
  }
  const auth = safe.auth
  auth.value = keepReference(auth.value)
  for (const item of [...safe.params, ...safe.headers, ...safe.form]) {
    if (sensitive(item.key) || (auth.type === 'key' && item.key === auth.key)) item.value = keepReference(item.value)
  }
  return safe
}

function buildRequest(r, variables = []) {
  const values = new Map(active(variables).map(v => [v.key.trim(), v.value]))
  function expand(text, json = false) {
    return text.replace(variable, (_, key) => {
      if (!values.has(key) || values.get(key) === '') throw Error(t('Missing variable', '缺少变量') + ' · ' + key)
      const value = values.get(key)
      return json ? JSON.stringify(value).slice(1, -1) : value
    })
  }
  let url
  const resolved = expand(r.url.trim())
  try { url = new URL(resolved) } catch {}
  if (!url || !/^https?:$/.test(url.protocol) || !url.hostname || url.username || url.password || url.hash) {
    throw Error(t('Use an HTTP(S) URL without credentials or a fragment.', '请输入 HTTP(S) 地址，不要包含账号、密码或 # 片段。'))
  }
  for (const item of active(r.params)) url.searchParams.append(expand(item.key), expand(item.value))
  const fields = new Map()
  function header(key, value) {
    key = key.trim()
    if (!/^[!#$%&'*+.^_\x60|~\w-]+$/.test(key) || /[\x00-\x1f\x7f]/.test(value)) throw Error(t('Invalid header', '请求头无效') + ' · ' + key)
    const lower = key.toLowerCase()
    if (fields.has(lower)) throw Error(t('Duplicate header', '请求头重复') + ' · ' + key)
    fields.set(lower, value)
  }
  for (const item of active(r.headers)) header(expand(item.key), expand(item.value))
  const a = r.auth
  if (a.type !== 'none') {
    const secret = expand(a.value)
    if (!secret) throw Error(t('Complete the authorization fields.', '请补全认证信息。'))
    if (a.type === 'bearer') header('Authorization', 'Bearer ' + secret)
    if (a.type === 'basic') {
      const user = expand(a.user)
      if (!user || user.includes(':')) throw Error(t('Enter a valid username.', '请输入有效的用户名。'))
      const bytes = new TextEncoder().encode(user + ':' + secret)
      header('Authorization', 'Basic ' + btoa(Array.from(bytes, b => String.fromCharCode(b)).join('')))
    }
    if (a.type === 'key') {
      const key = expand(a.key.trim())
      if (!key) throw Error(t('Enter the API key name.', '请输入 API Key 名称。'))
      if (a.location === 'query') url.searchParams.append(key, secret)
      else header(key, secret)
    }
  }
  if (!methods.includes(r.method)) throw Error(t('Unsupported method.', '不支持此请求方法。'))
  let body = ''
  if (r.mode !== 'none' && !['GET', 'HEAD'].includes(r.method)) {
    if (r.mode === 'form') {
      body = new URLSearchParams(active(r.form).map(i => [expand(i.key), expand(i.value)])).toString()
    } else {
      body = expand(r.body, r.mode === 'json')
      if (r.mode === 'json') {
        try { JSON.parse(body) } catch (e) { throw Error(t('Invalid JSON', 'JSON 格式错误') + ' · ' + e.message) }
      }
    }
    const types = {form: 'application/x-www-form-urlencoded', json: 'application/json', raw: 'text/plain; charset=utf-8'}
    if (!fields.has('content-type')) header('Content-Type', types[r.mode])
  }
  return {method: r.method, url: url.href, headers: Object.fromEntries(fields), body}
}

// Keep the original number and string tokens, including 64-bit IDs.
function formatJSON(text, compact = false) {
  JSON.parse(text)
  const parts = []
  let indent = 0, prev = ''
  const line = () => compact ? '' : '\n' + '  '.repeat(Math.min(indent, 64))
  for (const match of text.matchAll(/"(?:\\.|[^"\\])*"|[^\s",:{}[\]]+|[,:{}[\]]/g)) {
    const token = match[0]
    const closing = token === '}' || token === ']'
    const opening = prev === '{' || prev === '['
    if (closing) indent--
    if ((opening && !closing) || prev === ',' || (closing && !opening)) parts.push(line())
    parts.push(token === ':' && !compact ? ': ' : token)
    if (token === '{' || token === '[') indent++
    prev = token
  }
  return parts.join('')
}

function lookup(value, path) {
  const raw = path.trim().replace(/^\$\.?/, '').replace(/\[(\d+)\]/g, '.$1').replace(/^\./, '')
  for (const key of raw ? raw.split('.') : []) {
    if (!value || typeof value !== 'object' || !Object.hasOwn(value, key)) return undefined
    value = value[key]
  }
  return value
}

function runChecks(checks, result) {
  return checks.filter(c => c.enabled).map(c => {
    let actual, pass = false
    if (c.type === 'status') {
      actual = result.status
      pass = Number(c.value) === actual
    } else if (c.type === 'time') {
      actual = result.ms
      pass = actual < Number(c.value)
    } else if (c.type === 'contains') {
      pass = !!c.value && result.body.includes(c.value)
    } else {
      actual = lookup(result.data, c.key)
      pass = actual !== undefined && (c.type === 'exists' || (typeof actual === 'string' ? actual : JSON.stringify(actual)) === c.value)
    }
    return {...c, actual, pass}
  })
}

function shellQuote(s) { return "'" + s.replaceAll("'", "'\\''") + "'" }
function toCurl(spec) {
  const words = ['curl -X ' + spec.method, shellQuote(spec.url)]
  for (const [key, value] of Object.entries(spec.headers)) words.push('-H ' + shellQuote(key + ': ' + value))
  if (spec.body) words.push('--data-raw ' + shellQuote(spec.body))
  return words.join(' \\\n  ')
}

// Parse a small, explicit cURL subset. Never execute it or read @files.
function fromCurl(text) {
  const tokens = []
  let quote = '', current = '', started = false
  for (let i = 0; i < text.length; i++) {
    const c = text[i]
    if (c === '\\' && quote !== "'") {
      const next = text[++i]
      if (next === '\n') continue
      if (next === undefined) throw Error('Invalid cURL')
      current += quote === '"' && !'"\\$\x60'.includes(next) ? '\\' + next : next
    } else if (quote) {
      if (quote === c) quote = ''
      else current += c
    } else if (c === "'" || c === '"') quote = c
    else if (/\s/.test(c)) {
      if (started) tokens.push(current)
      current = ''
      started = false
      continue
    } else current += c
    started = true
  }
  if (started) tokens.push(current)
  if (tokens.shift() !== 'curl' || quote) throw Error('Invalid cURL')
  const r = newRequest()
  let method, url
  const take = () => { if (!tokens.length) throw Error('Incomplete cURL'); return tokens.shift() }
  while (tokens.length) {
    const flag = take()
    if (['-X','--request'].includes(flag)) method = take().toUpperCase()
    else if (/^-X[A-Za-z]+$/.test(flag)) method = flag.slice(2).toUpperCase()
    else if (['-H','--header'].includes(flag)) {
      const field = take(), at = field.indexOf(':')
      if (at <= 0) throw Error('Invalid header')
      const name = field.slice(0, at).trim(), value = field.slice(at + 1).trim()
      if (name.toLowerCase() === 'authorization' && /^Bearer\s+\S/i.test(value) && r.auth.type === 'none') {
        Object.assign(r.auth, {type:'bearer', value:value.replace(/^Bearer\s+/i,'')})
      } else r.headers.push(row(name, value))
    } else if (['-d','--data','--data-raw','--data-binary','--json'].includes(flag)) {
      const data = take()
      if (r.mode !== 'none' || (data.startsWith('@') && flag !== '--data-raw')) throw Error('Unsupported cURL data')
      r.body = data
      r.mode = 'raw'
      try { JSON.parse(data); r.mode = 'json' } catch {}
    } else if (['-u', '--user'].includes(flag)) {
      const parts = take().split(':')
      Object.assign(r.auth, {type:'basic', user:parts.shift(), value:parts.join(':')})
    } else if (['-s', '--silent', '--compressed', '-i', '--include'].includes(flag)) continue
    else if (flag === '--url' && !url) url = take()
    else if (!flag.startsWith('-') && !url) url = flag
    else throw Error(t('Unsupported cURL option', '不支持的 cURL 参数') + ' · ' + flag.slice(0, 50))
  }
  if (!url || (method && !methods.includes(method))) throw Error('Invalid cURL')
  r.method = method || (r.mode === 'none' ? 'GET' : 'POST')
  splitURL(r, url)
  return r
}
