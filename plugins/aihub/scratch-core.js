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
