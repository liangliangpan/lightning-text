// Node-only Markdown subset. No HTML parsing, navigation, images or scriptable URLs.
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

function markdown(text, {open, actions, base, memoryAction}) {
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
  function inline(parent, line) {
    const parts = /(!?\[([^\]\n]{1,256})\]\(([^)\n]{1,2048})\)|`([^`\n]+)`|\*\*([^*\n]+)\*\*|~~([^~\n]+)~~|\*([^*\n]+)\*|(?:^|\s)(?:\/|\.{1,2}\/|~\/)[^\s<>()\[\]`，。]*[\w-]\.[a-z0-9]{1,12}(?::\d+){0,2})/gi
    let at = 0
    for (const m of line.matchAll(parts)) {
      if (at < m.index) parent.append(line.slice(at, m.index))
      at = m.index + m[0].length
      if (m[5]) parent.append(node('strong', m[5]))
      else if (m[6]) parent.append(node('del', m[6]))
      else if (m[7]) parent.append(node('em', m[7]))
      else {
        if (/^\s/.test(m[0])) parent.append(m[0][0])
        const body = m[4] || m[2] || m[0].trim()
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
    let list, paragraph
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
        const box = node('div', '', 'code')
        const bar = node('div', '', 'tools')
        if (memoryAction && /^aihub-(memory|note|forget)$/.test(fence[2]) && i < lines.length && value.trim())
          bar.append(memoryAction(value.trim(),fence[2].slice(6)))
        else bar.append(node('span', fence[2].slice(0, 32)))
        bar.append(...actions(value))
        box.append(bar, node('pre', value))
        fragment.append(box)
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
