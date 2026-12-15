const $ = id => document.getElementById(id)

// Markdown follows the document tree, including folded branches.
function outline(root) {
  const lines = []
  function append(node, depth) {
    const title = node.topic.replace(/[\\`*_[\]<>~#!|]/g, '\\$&').replace(/\r\n?|\n/g, '<br>')
    lines.push(depth ? '  '.repeat(depth - 1) + '- ' + title : '# ' + title + '\n')
    for (const child of node.children ?? []) append(child, depth + 1)
  }
  append(root, 0)
  return lines.join('\n') + '\n'
}

export function installExport(map, cn, commitLabel, send) {
  const trigger = $('export'), menu = $('formats'), notice = $('notice')
  trigger.hidden = !send
  if (!send) return
  const label = cn ? '导出' : 'Export'
  trigger.querySelector('span').textContent = label
  menu.setAttribute('aria-label', label)
  let timer
  function message(text) {
    clearTimeout(timer)
    notice.textContent = text
    timer = setTimeout(() => { notice.textContent = '' }, 3500)
  }
  trigger.onclick = () => {
    try { commitLabel() } catch { return }
    notice.textContent = ''
    menu.showModal()
  }
  menu.onclick = event => {
    const bounds = menu.getBoundingClientRect()
    if (event.target === menu && (event.clientX < bounds.left || event.clientX > bounds.right ||
        event.clientY < bounds.top || event.clientY > bounds.bottom)) menu.close()
  }
  menu.replaceChildren()
  for (const [format, en, zh] of [
    ['png', 'PNG image…', 'PNG 图片…'], ['svg', 'SVG vector…', 'SVG 矢量图…'],
    ['pdf', 'PDF document…', 'PDF 文档…'], ['md', 'Markdown…', 'Markdown 大纲…'],
    ['copy', 'Copy as image', '复制为图片']
  ]) {
    const item = document.createElement('button')
    item.dataset.format = format
    const copy = format === 'copy'
    if (copy) menu.append(document.createElement('hr'))
    const badge = document.createElement('b')
    badge.textContent = copy ? '⧉' : format.toUpperCase()
    badge.setAttribute('aria-hidden','true')
    item.append(badge, cn ? zh : en)
    item.onclick = async () => {
      menu.close()
      trigger.disabled = true
      try {
        const content = format === 'md' ? outline(map.isFocusMode ? map.nodeDataBackup : map.nodeData)
          : await (await import('./image.js')).render(map, format, cn)
        if (content && await send(format, content))
          message(copy ? (cn ? '图片已复制' : 'Image copied') : (cn ? '已导出' : 'Exported'))
      } catch (error) {
        if (String(error).includes('REQUEST_TOO_LARGE'))
          message(cn ? '图片太大，请调低分辨率或导出 SVG。' : 'Image too large. Reduce the scale or export SVG.')
        else if (String(error).includes('DOCUMENT_CONFLICT'))
          message(cn ? '无法覆盖已打开的文件，请换个名称。' : 'Cannot overwrite an open document. Choose another name.')
        else message(cn ? '导出失败，请检查文件位置或减小图片尺寸。' : 'Export failed. Check the destination or reduce the image size.')
      } finally {
        trigger.disabled = false
        map.container?.focus()
      }
    }
    menu.append(item)
  }
}
