// Injected into the top-level page only. The native host owns the file URL.
(() => {
  'use strict'
  const post = message => window.webkit.messageHandlers.diagram.postMessage(message)
  let islands = false, api, revision = 0, checkpoint, active = false, tool = false, embedded = false, postman = false
  let mindMap = false
  let queue = Promise.resolve()
  const enqueue = work => { queue = queue.then(work).catch(() => post({event: 'error'})) }
  async function snapshot(reason) {
    const result = await api.snapshot({reason})
    if (typeof result !== 'string' || (!embedded && result.length > 16 * 1024 * 1024)) throw Error('INVALID_CONTENT')
    return result
  }
  let pending = false
  const current = () => environment?.activeTab.id === tabId
  function cancelCheckpoint() {
    clearTimeout(checkpoint)
    checkpoint = null
  }
  async function takeCheckpoint() {
    if (!active || !pending) return
    const before = revision
    try {
      const text = await snapshot('checkpoint')
      if (before === revision) {
        post({event: 'checkpoint', revision, text})
        pending = false
      }
    } catch { /* Input composition may still be active. A final flush must succeed. */ }
  }
  function scheduleCheckpoint() {
    if (!pending || checkpoint || !current()) return
    const timer = setTimeout(() => {
      enqueue(async () => {
        if (checkpoint !== timer) return
        checkpoint = null
        if (current()) await takeCheckpoint()
      })
    }, 1000)
    checkpoint = timer
  }
  function changed() {
    if (!active || tool) return
    post({event: 'changed', revision: ++revision})
    pending = true
    scheduleCheckpoint()
  }
  let serial = 0, settings = Object.freeze({}), environment, tabId
  let locale, theme, ai, fonts
  function setInterface(next) {
    const oldLocale = locale, oldTheme = theme
    locale = next.locale
    if (next.theme) {
      Object.freeze(next.theme.colors)
      theme = Object.freeze(next.theme)
    }
    if (ai && next.fonts) {
      fonts = Object.freeze(next.fonts)
      if (oldTheme) emit('aiEvent', {type:'fonts',fonts})
    }
    if (!oldTheme) return
    if (locale !== oldLocale) emit('languageChanged', locale, oldLocale)
    if (theme !== oldTheme) emit('themeChanged', theme, oldTheme)
  }
  const listeners = new Map()
  function on(event, callback) {
    if (!(ai && event === 'aiEvent') && !['languageChanged', 'themeChanged', 'settingsChanged', 'tabsChanged', 'activeTabChanged', 'activeTabTitleChanged', 'projectChanged'].includes(event) ||
        typeof callback !== 'function') throw Error('INVALID_EVENT')
    if (!listeners.has(event)) listeners.set(event, new Set())
    const list = listeners.get(event)
    list.add(callback)
    return () => list.delete(callback)
  }
  function emit(event, current, previous) {
    for (const listener of [...(listeners.get(event) || [])]) {
      try { Promise.resolve(listener(current, previous)).catch(() => {}) } catch {}
    }
  }
  function setEnvironment(next) {
    const before = environment
    next.tabs.forEach(Object.freeze)
    Object.freeze(next.tabs)
    Object.freeze(next.activeTab)
    if (next.project) Object.freeze(next.project)
    environment = Object.freeze(next)
    if (!before) return
    if (next.project?.path !== before.project?.path) {
      fileWatchers.clear()
      emit('projectChanged', next.project, before.project)
    }
    if (before.tabs.length !== next.tabs.length || next.tabs.some((t, i) =>
      t.id !== before.tabs[i].id || t.title !== before.tabs[i].title)) emit('tabsChanged', next.tabs, before.tabs)
    const now = next.activeTab, old = before.activeTab
    if (now.id !== old.id) emit('activeTabChanged', now, old)
    if (now.title !== old.title) emit('activeTabTitleChanged', now, old)
  }

  // A dedicated WebKit reply channel works even while open() is awaiting
  // a request. Replies never sit behind the document persistence queue.
  async function request(message, signal) {
    if (signal?.aborted) throw Error('CANCELLED')
    const bridge = window.webkit.messageHandlers.pluginAPI
    const id = String(++serial)
    const cancel = () => bridge.postMessage({id, op: 'cancel'}).catch(() => {})
    signal?.addEventListener('abort', cancel, {once: true})
    try {
      const response = await bridge.postMessage({...message, id})
      if (message.op === 'fs') return response
      const result = JSON.parse(response)
      if (result.error) throw Object.assign(Error(result.error), {code: result.code})
      return result
    } finally {
      signal?.removeEventListener('abort', cancel)
    }
  }

  async function httpRequest({url, method = 'GET', params = {}, headers = {}, body, data, signal}) {
    const target = new URL(url)
    for (const [key, value] of Object.entries(params)) target.searchParams.append(key, String(value))
    const fields = {...headers}
    if (data !== undefined) {
      body = JSON.stringify(data)
      if (!Object.keys(fields).some(k => k.toLowerCase() === 'content-type')) fields['Content-Type'] = 'application/json'
    }
    const result = await request({op: 'http', request: {
      url: target.href, method: method.toUpperCase(), headers: fields, body: body ?? ''
    }}, signal)
    result.ok = result.status >= 200 && result.status < 300
    try { result.data = JSON.parse(result.body) } catch { result.data = result.body }
    return result
  }
  const fileWatchers = new Map()
  async function fileRequest(method, path, options = {}, watchID) {
    const { signal, root, recursive, includeHidden, extensions, limit, cursor, offset, length } = options
    const message = {op:'fs', method, path}
    if (root !== undefined) {
      const key = typeof root === 'string' ? root : root?.id
      if (typeof key !== 'string' || !key) throw Error('INVALID_PARAMETER')
      message.root = key
    }
    for (const [key, value] of Object.entries({recursive, includeHidden, extensions, limit, cursor,
      offset, length, watchID})) {
      if (value !== undefined && !(key === 'cursor' && value === null)) message[key] = value
    }
    return request(message, signal)
  }
  const fs = Object.freeze({
    async pickDirectory(options) {
      return Object.freeze(await fileRequest('pickDirectory', '.', options))
    },
    async list(path = '.', options) {
      const {items, nextCursor} = await fileRequest('list', path, options)
      Object.defineProperty(items, 'nextCursor', {value: nextCursor ?? null})
      return items
    },
    stat: (path = '.', options) => fileRequest('stat', path, options),
    readText: (path, options) => fileRequest('readText', path, options),
    async readJSON(path, options) {
      const text = await fileRequest('readText', path, options)
      try { return JSON.parse(text.replace(/^\uFEFF/, '')) }
      catch { throw Error('INVALID_JSON') }
    },
    async readBytes(path, options) {
      const data = await fileRequest('readBytes', path, options)
      if (Uint8Array.fromBase64) return Uint8Array.fromBase64(data)
      const raw = atob(data), bytes = new Uint8Array(raw.length)
      for (let i = 0; i < raw.length; i++) bytes[i] = raw.charCodeAt(i)
      return bytes
    },
    async watch(path, callback, options) {
      if (typeof callback !== 'function') throw Error('INVALID_PARAMETER')
      const key = 'w' + (++serial)
      fileWatchers.set(key, callback)
      try { return await fileRequest('watch', path, options, key) }
      catch (error) { fileWatchers.delete(key); throw error }
    },
    async unwatch(id) {
      if (!fileWatchers.has(id)) return false
      const removed = await fileRequest('unwatch', '.', {}, id)
      fileWatchers.delete(id)
      return removed
    }
  })

  // Logging must not abort an edit, even when the host cannot write.
  const logger = level => async (message, context) => {
    try {
      if (typeof message !== 'string' || !message || message.length > 16384) return false
      const text = context === undefined ? '' : JSON.stringify(context)
      if (typeof text !== 'string' || message.length + text.length > 16384) return false
      return await request({op: 'log', level, message, context: text}) === true
    } catch { return false }
  }

  window.LT = Object.freeze({
    fs,
    log: Object.freeze({
      debug: logger('debug'), info: logger('info'), warn: logger('warn'), error: logger('error')
    }),
    get ai() { return ai },
    openWebLink: url => request({op: 'openWebLink', url}),
    aiHub: Object.freeze({
      compose: options => request({op: 'aiHubCompose', options})
    }),
    get locale() { return locale },
    get theme() { return theme },
    get settings() { return settings },
    get environment() { return environment },
    get tabId() { return tabId },
    on,
    http: Object.freeze({
      request: httpRequest,
      get: (url, options) => httpRequest({...options, url, method: 'GET'}),
      post: (url, data, options) => httpRequest({...options, url, method: 'POST', data})
    }),
    commands: Object.freeze({
      run: (command, parameters = {}, {stdin = '', signal} = {}) =>
        request({op: 'command', command, parameters, stdin}, signal)
    }),
    register(plugin) {
      if (api || typeof plugin?.open !== 'function') throw Error('INVALID_PLUGIN')
      api = plugin
      post({event: 'init'})
    },
    requestSave() {
      if (!(embedded || mindMap) || !active || !current()) throw Error('PERMISSION_DENIED')
      post({event: 'save'})
    },
    changed
  })
  // API v1/v2 ZIPs installed before the rename share the same frozen bridge.
  window.SL = window.LT
  window.dispatchDiagram = command => enqueue(async () => {
    switch (command.action) {
      case 'aiEvent':
        if (ai) emit('aiEvent', command.event)
        break
      case 'load': {
        if (command.ai) ai = Object.freeze({
          get fonts() { return fonts },
          request: (action, options = {}) => request({op: 'ai', action, options}),
          on: listener => on('aiEvent', listener)
        })
        setInterface(command)
        tabId = command.tabId
        settings = Object.freeze(command.settings)
        setEnvironment(command.environment)
        tool = command.tool
        embedded = command.embeddedEditor === true
        postman = command.postman === true
        if (postman) {
          command.workspace = (action, options = {}) => request({...options, op: 'postman', action})
        }
        islands = !!command.progress
        if (islands) {
          command.saveProgress = progress => post({event: 'islandProgress', progress})
        }
        if (command.converter) {
          command.copyResult = text => request({op: 'copyResult', text})
          command.rememberMode = mode => post({event: 'converterMode', mode})
        }
        mindMap = command.mindMap === true
        if (mindMap) {
          command.exportMap = (format, content) => request({op: 'mapExport', format, content})
        }
        await api.open(command)
        const text = tool ? '' : await snapshot('open')
        active = true
        post({event: 'ready', text, revision})
        break
      }
      case 'interface':
        setInterface(command)
        break
      case 'environment': {
        const wasCurrent = current()
        setEnvironment(command.environment)
        if (wasCurrent && !current()) {
          // Switching split-pane focus can leave both pages attached. Capture
          // outstanding edits once, then wait until this tab becomes active.
          cancelCheckpoint()
          await takeCheckpoint()
        } else if (!wasCurrent && current()) scheduleCheckpoint()
        break
      }
      case 'fsReset':
        fileWatchers.clear()
        break
      case 'fsEvents': {
        const callback = fileWatchers.get(command.watchID)
        if (current() && callback) {
          for (const event of command.events) {
            try { Promise.resolve(callback(event)).catch(() => {}) } catch {}
          }
        }
        break
      }
      case 'settings': {
        const before = settings
        settings = Object.freeze(command.settings)
        emit('settingsChanged', settings, before)
        break
      }
      case 'togglePresentation':
        if (embedded && active && current()) {
          await api.togglePresentation(visible => {
            if (active) post({event: 'presentation', visible})
          })
        }
        break
      case 'invokeAction': {
        const name = command.actionName
        if (embedded) {
          await api.invokeAction(name)
        } else if (['copy','cut','paste','selectAll','undo','redo'].includes(name) && document.activeElement?.isContentEditable) {
          document.execCommand(name)
        } else if (['addChild','addSibling','undo','redo','copy','cut','paste','selectAll','findReplace'].includes(name)) {
          await api[name]?.()
        }
        break
      }
      case 'flush':
        try {
          if (command.reason === 'hide' && tool && islands) api.suspend?.()
          // An async snapshot may finish after another input. A label commit
          // can also emit changed(), so allow one retry for a stable revision.
          for (let attempt = 0; attempt < 2; attempt++) {
            const before = revision
            const text = postman && command.reason === 'hide' ? api.session() : tool ? '' : await snapshot(command.reason)
            if (before !== revision) continue
            cancelCheckpoint()
            pending = false
            // A committed canvas can acknowledge the host's exact cached
            // revision without making another WebKit copy of a large XML file.
            if (embedded && command.cachedRevision === revision) {
              post({event: 'flushed', id: command.id, revision, unchanged: true})
            } else {
              post({event: 'flushed', id: command.id, text, revision})
            }
            return
          }
          post({event:'rejected', id:command.id})
        } catch { post({event:'rejected', id:command.id}) }
        break
      case 'saved':
        if (revision === command.revision) await api.saved?.({revision})
        break
      case 'dispose':
        active = false
        cancelCheckpoint()
        listeners.clear()
        fileWatchers.clear()
        await api.dispose?.()
        break
    }
  })
})()
