// Shared by WebKit and the native Paseo screen. No interval or network work on construction.
function createScratchpad({request, persist, render}) {
  const id = () => Date.now().toString(36)+'-'+Math.random().toString(36).slice(2)+'-'+Math.random().toString(36).slice(2)
  const device = id()
  let base = null, content = '', pending = null, draft = '', conflict = null
  let localTimer, quietTimer, limitTimer, running, saving = false, queued = false, refresh = false
  let error = '', cacheError = false, lastWrite = Promise.resolve(), notification = 0
  const size = text => {
    let n = 0
    for (const char of text) {
      const c = char.codePointAt(0)
      n += c<128 ? 1 : c<2048 ? 2 : c<65536 ? 3 : 4
    }
    return n
  }
  const tooBig = s => s.length>65536 && size(s)>262144
  const state = () => ({base,content,dirty:!!draft,conflict,saving,error,cacheError})
  const update = () => render(state())
  function cancelUpload() {
    clearTimeout(quietTimer)
    clearTimeout(limitTimer)
    limitTimer = null
  }
  // Serialize local writes too. An acknowledgement must never erase a newer draft.
  function cache(done = '') {
    clearTimeout(localTimer)
    if (!persist || !base) return Promise.resolve()
    const item = {draft,done,data:{base,content,pending,conflict}}
    lastWrite = lastWrite.then(() => persist(item)).then(() => {
      if (cacheError) { cacheError = false; update() }
    }, e => { cacheError = String(e); update() })
    return lastWrite
  }
  function start(data = {}) {
    if (data.base) {
      base = data.base
      content = data.content
      draft = data.draft || ''
      pending = data.pending || null
      conflict = data.conflict || null
      update()
    }
    return invalidate()
  }
  function edit(value) {
    if (!base || value===content) return
    content = value
    if (!draft) draft = id()
    clearTimeout(localTimer)
    if (persist) localTimer = setTimeout(cache,300)
    if (!conflict) {
      clearTimeout(quietTimer)
      quietTimer = setTimeout(flush,800)
      if (limitTimer==null) limitTimer = setTimeout(flush,5000)
    }
    update()
  }
  function operation(op,fields) {
    return {op,operationId:id(),device,book:base.book,baseRevision:base.revision,...fields}
  }
  function appended(text,before=base.content) {
    const gap = !before || before.endsWith('\n\n') ? '' : before.endsWith('\n') ? '\n' : '\n\n'
    return before+gap+text
  }
  function append(text) {
    if (!base || !text) return false
    const value = appended(text,content)
    if (tooBig(value)) return false
    if (!draft) pending = operation('append',{content:text})
    edit(value)
    flush()
    return true
  }
  function restore(record) {
    if (!base || draft || record.content===content) return
    pending = operation('restore',{revision:record.revision,content:record.content})
    edit(record.content)
    return flush()
  }
  function resolve(choice) {
    if (!conflict) return
    const previous = draft
    base = conflict
    conflict = null
    error = ''
    if (choice==='remote') {
      content = base.content
      draft = ''
      cache(previous)
      update()
      return invalidate()
    }
    if (choice==='both') {
      content = base.content+'\n\n---\n\n'+content
      cache()
      update()
      return
    }
    return flush()
  }
  function invalidate(event) {
    if (event?.revision && event.book===base?.book) {
      if (event.revision<=base.revision) return
      notification = Math.max(notification,event.revision)
    } else refresh = true
    return pump()
  }
  function flush() {
    cancelUpload()
    if (draft) {
      queued = true
      if (running || conflict) cache()
    } else if (error || !base) refresh = true
    if (cacheError) cache()
    return pump()
  }
  function pump() {
    // One drain for all timers, UI events and pushed revisions. Never race a
    // remote read against a write or send an intermediate keystroke snapshot.
    if (!running) running = Promise.resolve().then(drain).finally(() => {
      running = null
      if (queued || refresh || notification) pump()
    })
    return running
  }
  async function drain() {
    try {
      while (queued || refresh || notification) {
        const check = refresh || notification>(base?.revision || 0)
        refresh = queued = false
        notification = 0
        if (conflict) continue
        if (!draft) {
          if (!check) continue
          const reply = await request(base ? {op:'get',book:base.book,revision:base.revision} : {op:'get'})
          error = ''
          if (reply.status==='same') continue
          if (draft) { queued = true; continue }
          base = reply.record
          content = base.content
          cache()
          continue
        }
        cancelUpload()
        if (!pending && tooBig(content)) { error = 'AI_PAD_LIMIT'; break }
        if (!pending) pending = operation('save',{base:base.content,content})
        const sent = pending
        const original = sent.op==='append' ? appended(sent.content) : sent.content
        saving = true
        update()
        await cache()
        // The authority reads a restored snapshot by revision. Its local
        // text is kept only to identify later keystrokes and replay retries.
        const wire = {...sent}
        if (sent.op==='restore') delete wire.content
        const reply = await request(wire)
        pending = null
        error = ''
        if (reply.status==='conflict') {
          conflict = reply.record
        } else if (content===original) {
          const done = draft
          draft = ''
          base = reply.record
          content = base.content
          cache(done)
          continue
        } else {
          // Typing continued during this round trip. If the server also
          // merged edits, use the submitted text as the next merge ancestor.
          base = reply.record.content===original ? reply.record :
            {...base,content:original,revision:sent.baseRevision}
          queued = true
        }
        cache()
      }
    } catch (e) {
      error = String(e?.message || e)
      // Definitive rejections can be corrected. On an uncertain outcome
      // preserve the exact operation ID for retry, even across Mac restarts.
      if (/AI_PAD_LIMIT|AI_INVALID|AI_NOT_FOUND/.test(error)) pending = null
      // A target switch or reconnect may have arrived while this call
      // was in flight. Consume that refresh once, without a retry timer.
      queued = false
      notification = 0
      cache()
    } finally {
      saving = false
      update()
    }
  }
  return {start,edit,flush,append,restore,resolve,invalidate,state,size}
}

// Portable links are the only attachment data in the note. Treat displayed
// names as untrusted labels; file identity always comes from the digest.
function padParts(content) {
  const out = [], pattern = /!?\[([^\[\]\r\n]{1,256})\]\(attachment:\/\/([0-9a-f]{64})\)/g
  let start = 0, match
  while ((match=pattern.exec(content))) {
    if (start<match.index) out.push({text:content.slice(start,match.index)})
    const name = padFilename(match[1])
    out.push({start:match.index,raw:match[0],name,digest:match[2],
      textFile:/\.(?:md|markdown|txt|json|csv|tsv|log|yaml|yml|toml|xml|html|css|js|ts|rs|swift|py|sql|ini|sh|svg)$/i.test(name)})
    start=pattern.lastIndex
  }
  if (start<content.length) out.push({text:content.slice(start)})
  return out
}
function padFilename(name) {
  const clean = name.replace(/[\x00-\x1f\x7f-\x9f\u202a-\u202e\u2066-\u2069\[\]\/\\:]/g,'_').trim().replace(/^\.+/,'')
  const chars = Array.from(clean)
  return chars.length>60 ? chars.slice(0,40).join('')+'…'+chars.slice(-19).join('') : clean || 'File'
}
function padLink(name,digest) {
  const image = /\.(?:gif|jpe?g|png|webp|heic|heif|avif|svg)$/i.test(name)
  return (image?'!':'')+'['+padFilename(name)+'](attachment://'+digest+')'
}
function padBytes(n) {
  return n<1024 ? n+' B' : n<1048576 ? (n/1024).toFixed(1)+' KiB' : (n/1048576).toFixed(1)+' MiB'
}
function padRemove(pad,part) {
  const {content,conflict} = pad.state()
  if (conflict || !content.startsWith(part.raw,part.start)) return false
  pad.edit(content.slice(0,part.start)+content.slice(part.start+part.raw.length))
  pad.flush()
  return true
}
