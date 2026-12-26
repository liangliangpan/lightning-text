// Build nodes without HTML injection. Inline graphics use inert image blobs.
function localPath(raw, base = '') {
  let path = raw.trim().replace(/^<|>$/g, '')
  if (!path || path.startsWith('#')) return
  if (/^file:/i.test(path)) {
    try {
      const url = new URL(path)
      if (url.hostname) return
      path = url.pathname
    } catch { return }
  }
  try { path = decodeURIComponent(path.split(/[?#]/)[0]) } catch { /* literal percent */ }
  path = path.replace(/(\.\w{1,16}):\d+(?::\d+)?$/, '$1')
  if (!path || /^(?:[a-z][\w+.-]*:|\/\/)|[\x00-\x1f\\]/i.test(path)) return
  if (!path.startsWith('/') && !path.startsWith('~/')) path = base + path
  return path
}

// Web destinations are never decoded as file paths. Keep the query and
// fragment intact and let WebKit canonicalize international URLs.
function webAddress(raw) {
  const value = raw.trim().replace(/^<(.+)>$/, '$1')
  if (!/^https?:\/\/[^/?#]/i.test(value) || /[\s\\\x00-\x1f\x7f]/.test(value)) return
  try {
    const url = new URL(value)
    if (url.hostname && !url.username && !url.password && url.href.length <= 8192) return url.href
  } catch { /* leave malformed links as text */ }
}

function webAnchor(link, url, openWeb) {
  link.href = link.title = url
  link.rel = 'noopener noreferrer'
  link.onclick = event => {
    event.preventDefault()
    openWeb(url)
  }
  return link
}

// Only reconsider the pending text when a new chunk can close a link.
// Leave code and unusually large streams to the complete Markdown parser.
function appendStream(answer, text, offset, openWeb) {
  const tail = answer.lastChild || answer.appendChild(document.createTextNode(''))
  const delta = text.slice(offset)
  tail.appendData(delta)
  if (!delta.includes(')') || text.length > 65536 || text.includes('`') || text.includes('~~~')) return
  const pending = text.slice(text.length-tail.length)
  if (!pending.includes('](')) return
  const links = /!?\[([^\]\n]{1,256})\]\((<?https?:\/\/[^\s()]{1,2048})\)/gi
  let at = 0
  for (const m of pending.matchAll(links)) {
    if (m[0][0] === '!' || m.index+m[0].length <= pending.length-delta.length) continue
    const url = webAddress(m[2])
    if (!url) continue
    if (at === 0) tail.remove()
    answer.append(pending.slice(at,m.index),webAnchor(el('a','link',m[1]),url,openWeb))
    at = m.index+m[0].length
  }
  if (at) answer.append(document.createTextNode(pending.slice(at)))
}

function markdown(text, {open, openWeb, actions, base, memoryAction}) {
  const fragment = document.createDocumentFragment()
  const lines = text.split('\n')
  // Bound DOM growth on very large files and untrusted, dense Markdown.
  let budget = 6000
  function node(tag, body, style) {
    if (--budget < 0) throw RangeError()
    const el = document.createElement(tag)
    if (body) el.textContent = body
    if (style) el.className = style
    return el
  }
  function codeBox(value,language,closed) {
    const box = node('div', '', 'code')
    const bar = node('div', '', 'tools')
    if (memoryAction && /^aihub-(memory|note|forget)$/.test(language) && closed && value.trim())
      bar.append(memoryAction(value.trim(),language.slice(6)))
    else bar.append(node('span', language.slice(0, 32)))
    const kind=language.toLowerCase()
    bar.append(...actions(value,closed && kind==='mermaid' ? 'mermaid' : 'code'))
    const pre=node('pre',value)
    box.append(bar,pre)
    if (closed) globalThis.LTGraphics?.attach(pre,kind,value)
    return box
  }
  function inline(parent, line) {
    const parts = /(<svg(?=[\s>])|!?\[([^\]\n]{0,256})\]\(([^)\n]{1,2048})\)|`([^`\n]+)`|\*\*([^*\n]+)\*\*|~~([^~\n]+)~~|\*([^*\n]+)\*|(?:^|[\s：]|:(?!\/\/))(?:\/|\.{1,2}\/|~\/|file:\/\/\/)[^\s<>()\[\]`，。]*[\w\u0080-\uffff-]\.[a-z0-9]{1,12}(?::\d+){0,2})/gi
    let at = 0
    let m
    while ((m = parts.exec(line))) {
      if (m[0][0]==='<' && globalThis.LTGraphics) {
        const end=LTGraphics.svgEnd(line,m.index)
        if (end>0) {
          if (at<m.index) parent.append(line.slice(at,m.index))
          const raw=line.slice(m.index,end), code=node('code',raw)
          parent.append(code)
          LTGraphics.attach(code,'svg',raw,true)
          at=parts.lastIndex=end
          continue
        }
      }
      // Preserve balanced parentheses in URLs such as wiki/API_(software).
      if (m[3]?.includes('(')) {
        const start = parts.lastIndex - m[3].length - 1
        let depth = 1, end = start
        for (; end < line.length && end-start <= 2048; end++) {
          if (line[end] === '(') depth++
          if (line[end] === ')' && --depth === 0) break
        }
        if (depth) continue
        m[3] = line.slice(start,end)
        parts.lastIndex = end+1
        m[0] = line.slice(m.index,parts.lastIndex)
      }
      if (at < m.index) parent.append(line.slice(at, m.index))
      at = m.index + m[0].length
      if (m[5] || m[6] || m[7]) {
        const value = m[5] || m[6] || m[7]
        const formatted = node(m[5] ? 'strong' : m[6] ? 'del' : 'em')
        if (value.includes('](')) inline(formatted,value)
        else formatted.textContent = value
        parent.append(formatted)
      } else {
        if (/^[\s：:]/.test(m[0])) {
          parent.append(m[0][0])
          m[0] = m[0].slice(1)
        }
        if (m[3]) m[3] = m[3].replace(/\s+"[^"]*"\s*$/, '')
        const body = m[4] || m[2] || m[3]?.split('/').pop() || m[0].trim()
        const url = openWeb && m[3] && !m[0].startsWith('!') && webAddress(m[3])
        if (url) {
          parent.append(webAnchor(node('a',body,'link'),url,openWeb))
          continue
        }
        const path = m[4] && !/^(?:\/|\.{1,2}\/|~\/|file:)|^[^\s]+?\.\w{1,12}(?::\d+){0,2}$/i.test(body)
          ? undefined : localPath(m[3] || body, base)
        const el = node(m[4] ? 'code' : 'span', !path && m[3] ? m[0] : body)
        if (path) {
          el.className = 'link'
          el.tabIndex = 0
          el.title = path
          el.setAttribute('role', 'link')
          el.onclick = e => open(path,e.altKey)
          el.onkeydown = e => { if (e.key === 'Enter') { e.preventDefault(); open(path,e.altKey) } }
        }
        parent.append(el)
      }
    }
    parent.append(line.slice(at))
    return parent
  }
  function cells(line) { return line.trim().replace(/^\||\|$/g, '').split('|') }
  try {
    let list, paragraph, offsets
    for (let i = 0; i < lines.length; i++) {
      const line = lines[i]
      const bullet = line.match(/^\s*([-*+]|\d+\.)\s+(.+)/)
      if (bullet) {
        paragraph = null
        const type = bullet[1].endsWith('.') ? 'ol' : 'ul'
        if (list?.localName !== type) {
          list = node(type)
          fragment.append(list)
        }
        list.append(inline(node('li'), bullet[2].replace(/^\[ \]/,'☐').replace(/^\[[xX]\]/,'☑')))
        continue
      }
      list = null
      const fence = line.match(/^\s*(`{3,}|~{3,})\s*(\S*)/)
      const head = line.match(/^(#{1,6})\s+(.+)/)
      if (fence) {
        const start = ++i
        while (i < lines.length && !lines[i].trimStart().startsWith(fence[1])) i++
        const value = lines.slice(start, i).join('\n')
        fragment.append(codeBox(value,fence[2],i<lines.length))
      } else if (globalThis.LTGraphics && /^\s*<svg[\s>]/i.test(line)) {
        if (!offsets) {
          offsets=[0]
          for (const part of lines) offsets.push(offsets[offsets.length-1]+part.length+1)
        }
        const start=offsets[i]+line.indexOf('<')
        const end=LTGraphics.svgEnd(text,start)
        if (end>0) {
          fragment.append(codeBox(text.slice(start,end),'svg',true))
          while (offsets[i+1]<=end) i++
          const rest=lines[i].slice(end-offsets[i])
          if (rest.trim()) fragment.append(inline(node('p'),rest))
        } else fragment.append(node('pre',line))
      } else if (head) fragment.append(inline(node('h' + head[1].length), head[2]))
      else if (line.startsWith('>')) fragment.append(inline(node('blockquote'), line.slice(1).trim()))
      else if (/^(-{3,}|\*{3,}|_{3,})\s*$/.test(line)) fragment.append(node('hr'))
      else if (line.includes('|') && lines[i+1]?.includes('|') &&
               cells(lines[i+1]).every(s => /^:?-{2,}:?$/.test(s.trim()))) {
        const wrapper = node('div', '', 'table')
        const table = node('table')
        const addRow = (line, type) => {
          const row = node('tr')
          for (const value of cells(line)) row.append(inline(node(type), value.trim()))
          table.append(row)
        }
        addRow(line, 'th')
        i++
        while (lines[i+1]?.includes('|')) addRow(lines[++i], 'td')
        wrapper.append(table)
        fragment.append(wrapper)
      } else if (line.trim()) {
        if (!paragraph) {
          paragraph = node('p')
          fragment.append(paragraph)
        } else paragraph.append(node('br'))
        inline(paragraph, line)
        continue
      }
      paragraph = null
    }
  } catch (error) {
    if (budget >= 0) throw error
    const fallback = document.createElement('div')
    fallback.className = 'plain'
    fallback.textContent = text
    fragment.replaceChildren(fallback)
  }
  return fragment
}
