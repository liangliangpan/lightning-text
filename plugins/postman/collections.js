'use strict'
// Import only declarative HTTP data. Ignore scripts, examples and external file references.
function importCollection(source) {
  const collection = JSON.parse(source)
  if (!collection.info?.name || !Array.isArray(collection.item)) throw Error(t('Expected a Postman v2 collection.', '需要 Postman v2 集合。'))
  const requests = []
  const rows = items => (items || []).map(i => row(String(i.key || ''), String(i.value ?? ''), !i.disabled))
  function visit(items, group, inherited, depth) {
    if (depth > 12) throw Error(t('Too many nested folders.', '文件夹层级太深。'))
    for (const item of items) {
      if (Array.isArray(item.item)) {
        visit(item.item, group + ' / ' + item.name, item.auth || inherited, depth + 1)
        continue
      }
      const config = typeof item.request === 'string' ? {url:item.request} : item.request
      const r = newRequest()
      r.id = uid()
      r.name = String(item.name || 'Request')
      r.group = group
      r.method = String(config.method || 'GET').toUpperCase()
      const url = config.url
      if (!url || !methods.includes(r.method)) throw Error(t('Unsupported request', '不支持的请求') + ' · ' + r.name)
      splitURL(r, typeof url === 'string' ? url : url.raw ||
        (url.protocol ? url.protocol + '://' : '') + [url.host].flat().join('.') + (url.port ? ':' + url.port : '') + '/' + [url.path || ''].flat().join('/'))
      if (url.query?.length) r.params = rows(url.query)
      r.headers = rows(config.header)
      const body = config.body
      if (body?.mode === 'raw') {
        r.body = String(body.raw || '')
        r.mode = body.options?.raw?.language === 'json' || /^\s*[\[{]/.test(r.body) ? 'json' : 'raw'
      } else if (body?.mode === 'urlencoded') {
        r.mode = 'form'
        r.form = rows(body.urlencoded)
      } else if (body?.mode) throw Error(t('Unsupported body', '不支持的请求体') + ' · ' + r.name)
      const auth = config.auth || inherited
      if (auth && auth.type !== 'noauth') {
        const props = Object.fromEntries(rows(auth[auth.type]).map(i => [i.key, i.value]))
        if (auth.type === 'bearer') Object.assign(r.auth, {type:'bearer', value:props.token || ''})
        else if (auth.type === 'basic') Object.assign(r.auth, {type:'basic', user:props.username || '', value:props.password || ''})
        else if (auth.type === 'apikey') Object.assign(r.auth, {type:'key', key:props.key || 'X-API-Key', location:props.in === 'query' ? 'query' : 'header', value:props.value || ''})
        else throw Error(t('Unsupported auth', '不支持的认证方式') + ' · ' + r.name)
      }
      requests.push(scrub(r))
      if (requests.length > 1000) throw Error(t('Limit of 1,000 requests per import.', '一次最多导入 1000 个请求。'))
    }
  }
  visit(collection.item, String(collection.info.name), collection.auth, 0)
  if (!requests.length) throw Error(t('Empty collection.', '集合为空。'))
  return requests
}

function exportCollection(requests) {
  const folders = new Map()
  const rows = items => items.map(i => ({key:i.key, value:i.value, disabled:!i.enabled}))
  for (const source of requests) {
    const r = scrub(source), a = r.auth
    const params = rows(r.params)
    const config = {method:r.method, url:{raw:displayURL(r), query:params}, header:rows(r.headers)}
    if (r.mode === 'form') config.body = {mode:'urlencoded', urlencoded:rows(r.form)}
    if (['json','raw'].includes(r.mode)) config.body = {mode:'raw', raw:r.body, options:{raw:{language:r.mode === 'json' ? 'json' : 'text'}}}
    if (a.type !== 'none') {
      const type = a.type === 'key' ? 'apikey' : a.type
      const fields = type === 'apikey' ? {key:a.key, value:a.value, in:a.location} :
        type === 'basic' ? {username:a.user, password:a.value} : {token:a.value}
      config.auth = {type, [type]:Object.entries(fields).map(([key,value]) => ({key,value,type:'string'}))}
    }
    if (!folders.has(r.group)) folders.set(r.group, [])
    folders.get(r.group).push({name:r.name, request:config})
  }
  return JSON.stringify({
    info:{name:'LightningText', schema:'https://schema.getpostman.com/json/collection/v2.1.0/collection.json'},
    item:[...folders].map(([name,item]) => ({name,item}))
  }, null, 2)
}
