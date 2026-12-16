import MindElixir from './vendor/MindElixir.js'
import {setLayoutStyle} from './layout.js'

// Export geometry in unscaled map coordinates. Only emit drawing primitives,
// never HTML, editing controls, URLs or arbitrary attributes from the file.
const number = n => Math.round(n * 100) / 100
function svgElement(name, attributes) {
  const el = document.createElementNS('http://www.w3.org/2000/svg', name)
  for (const [key, value] of Object.entries(attributes))
    if (value != null) el.setAttribute(key, typeof value === 'number' ? number(value) : value)
  return el
}
function color(value) {
  return /^rgba?\([\d., %]+\)$/.test(value) && !value.endsWith(', 0)') ? value : 'none'
}

// Match WebKit's own line breaks, including wrapped CJK and mixed font sizes.
// The usual one-line label only needs a single range measurement.
function textLines(el, draw) {
  const walker = document.createTreeWalker(el, NodeFilter.SHOW_TEXT)
  const range = document.createRange()
  for (let node = walker.nextNode(); node; node = walker.nextNode()) {
    for (const match of node.data.matchAll(/[^\r\n]+/g)) {
      let start = match.index
      const end = start + match[0].length
      while (start < end) {
        range.setStart(node, start)
        range.setEnd(node, end)
        const rects = range.getClientRects()
        if (!rects.length) break
        let last = end
        if (rects[rects.length-1].top > rects[0].top + rects[0].height / 2) {
          let low = start + 1, high = end
          while (high - low > 1) {
            const mid = (low + high) >>> 1
            range.setEnd(node, mid)
            if (range.getBoundingClientRect().bottom > rects[0].bottom + rects[0].height / 2) high = mid
            else low = mid
          }
          last = low
          range.setEnd(node, last)
        }
        draw(node.data.slice(start, last), range.getBoundingClientRect(), getComputedStyle(node.parentElement))
        start = last
      }
    }
  }
}

function drawing(map) {
  const origin = map.nodes.getBoundingClientRect()
  const scale = new DOMMatrixReadOnly(getComputedStyle(map.map).transform).a
  const x = left => (left - origin.left) / scale
  const y = top => (top - origin.top) / scale
  let minX = Infinity, minY = Infinity, maxX = -Infinity, maxY = -Infinity
  const box = (el, extra = 0) => {
    const rect = el.getBoundingClientRect()
    const left = x(rect.left), top = y(rect.top), width = rect.width / scale, height = rect.height / scale
    minX = Math.min(minX, left - extra)
    minY = Math.min(minY, top - extra)
    maxX = Math.max(maxX, left + width + extra)
    maxY = Math.max(maxY, top + height + extra)
    return {x:left, y:top, width, height}
  }
  const group = svgElement('g', {})
  const leafLabels = []
  function paths(selector) {
    for (const path of map.nodes.querySelectorAll(selector)) {
      const style = getComputedStyle(path), stroke = color(style.stroke)
      if (stroke === 'none' || path.closest('.arrow-highlight') || !path.getAttribute('d')) continue
      const width = parseFloat(style.strokeWidth)
      box(path, width / 2)
      const svg = path.ownerSVGElement.getBoundingClientRect()
      group.append(svgElement('path', {d:path.getAttribute('d'), fill:'none', stroke,
        'stroke-width':width, 'stroke-linecap':style.strokeLinecap, 'stroke-linejoin':'round',
        'stroke-dasharray':style.strokeDasharray, opacity:style.opacity,
        transform:'translate(' + number(x(svg.left)) + ' ' + number(y(svg.top)) + ')'}))
    }
  }
  function topic(el) {
    const style = getComputedStyle(el)
    const rect = box(el)
    const width = parseFloat(style.borderTopWidth) || 0
    const fill = color(style.backgroundColor)
    if (fill !== 'none' || width) group.append(svgElement('rect', {
      x:rect.x + width/2, y:rect.y + width/2, width:Math.max(0, rect.width-width), height:Math.max(0, rect.height-width),
      rx:parseFloat(style.borderTopLeftRadius) || 0, fill, stroke:width ? color(style.borderTopColor) : 'none', 'stroke-width':width
    }))
    const draw = (text, run, font) => {
      if (!run.width) return
      const size = parseFloat(font.fontSize)
      const label = svgElement('text', {x:x(run.left), y:y(run.top + run.height/2) + size * .35,
        'font-size':size, 'font-weight':font.fontWeight, 'font-style':font.fontStyle,
        'font-family':'system-ui, -apple-system, sans-serif', 'xml:space':'preserve',
        textLength:run.width / scale, lengthAdjust:'spacingAndGlyphs', fill:color(font.color)})
      label.textContent = text
      if (fill === 'none') leafLabels.push([label, label.getAttribute('fill')])
      group.append(label)
    }
    if (el.classList.contains('me-tpc')) {
      for (const span of el.querySelectorAll('.text, .icons span')) textLines(span, draw)
      for (const tag of el.querySelectorAll('.tags span')) topic(tag)
    } else textLines(el, draw)
  }
  paths('.lines path, .subLines path')
  map.nodes.querySelectorAll('.me-tpc').forEach(topic)
  paths('.summary path, .topiclinks path')
  map.nodes.querySelectorAll('.svg-label').forEach(topic)
  const left = Math.floor(number(minX)), top = Math.floor(number(minY))
  const width = Math.ceil(number(maxX)) - left, height = Math.ceil(number(maxY)) - top
  const background = color(getComputedStyle(map.container).backgroundColor)
  if (!(width > 0 && height > 0)) throw Error('INVALID_CONTENT')
  return {width, height, background, svg(pad = 24, fill = background) {
    const w = width + 2*pad, h = height + 2*pad
    const svg = svgElement('svg', {width:w, height:h, viewBox:[left-pad, top-pad, w, h].join(' ')})
    if (fill !== 'none') svg.append(svgElement('rect', {x:left-pad, y:top-pad, width:w, height:h, fill}))
    for (const [label, ink] of leafLabels) {
      const [r,g,b] = ink.match(/[\d.]+/g) ?? []
      const light = .21*r + .72*g + .07*b > 140
      label.setAttribute('fill', fill === 'white' && light ? '#293342' : ink)
    }
    svg.append(group)
    return svg
  }}
}

async function fullDrawing(map) {
  await document.fonts.ready
  if (!map.isFocusMode && !map.nodes.querySelector('.me-epd:not(.minus)')) return drawing(map)
  // Render folded or focused maps in a temporary canvas. Do not expand the
  // live editor or create undo entries just to take a picture.
  const data = map.getData()
  if (map.isFocusMode) data.direction = map.tempDirection
  const expand = node => { node.expanded = true; node.children?.forEach(expand) }
  expand(data.nodeData)
  const el = document.createElement('div')
  el.style.cssText = 'visibility:hidden;position:absolute;inset:0;pointer-events:none'
  map.el.append(el)
  const copy = new MindElixir({el, editable:false, toolBar:false, contextMenu:false, keypress:false, allowUndo:false})
  try {
    setLayoutStyle(copy, data)
    const error = await copy.init(data)
    if (error) throw error
    return drawing(copy)
  } finally { copy.destroy(); el.remove() }
}

const $ = id => document.getElementById(id)
const serialize = svg => new XMLSerializer().serializeToString(svg)

// Bound the uncompressed backing store before allocating a canvas.
function dimensions(graphic, scale, pad) {
  const width = (graphic.width + pad*2) * scale
  const height = (graphic.height + pad*2) * scale
  return {width, height, fits:width <= 16384 && height <= 16384 && width*height <= 32*1024*1024}
}

function options(graphic, cn) {
  const dialog = $('png'), preview = $('png-preview'), bg = $('background'), margin = $('margin')
  function translate() {
    $('png-title').textContent = cn ? '导出 PNG 图片' : 'Export PNG'
    $('scale-label').textContent = cn ? '分辨率' : 'Scale'
    bg.labels[0].textContent = cn ? '背景' : 'Background'
    margin.nextElementSibling.textContent = cn ? '保留边距' : 'Include margins'
    $('png-cancel').textContent = cn ? '取消' : 'Cancel'
    $('png-confirm').textContent = cn ? '导出…' : 'Export…'
    const choice = bg.value
    bg.replaceChildren(new Option(cn ? '当前主题' : 'Current theme', 'theme'),
      new Option(cn ? '白色' : 'White', 'white'), new Option(cn ? '透明' : 'Transparent', 'none'))
    if (choice) bg.value = choice
  }
  translate()
  const stop = LT.on('languageChanged', locale => {
    cn = locale === 'zh-Hans'
    translate()
    update()
  })
  $('png-cancel').onclick = () => dialog.close('cancel')
  $('scales').replaceChildren()
  for (const n of [1,2,3,4]) {
    const label = document.createElement('label')
    label.innerHTML = '<input type="radio" name="scale" value="' + n + '"><span>' + n + '×</span>'
    label.firstChild.checked = n === 2
    $('scales').append(label)
  }
  margin.checked = true
  let settings
  function update() {
    const pad = margin.checked ? 24 : 0
    const scale = Number(dialog.querySelector('input:checked').value)
    const fill = bg.value === 'theme' ? graphic.background : bg.value
    const {width,height,fits} = dimensions(graphic, scale, pad)
    if (settings?.pad !== pad || settings.fill !== fill) {
      preview.replaceChildren(graphic.svg(pad, fill))
      preview.style.backgroundColor = fill === 'none' ? '' : fill
      preview.style.backgroundImage = fill === 'none' ? '' : 'none'
    }
    settings = {width,height,pad,fill}
    $('png-confirm').disabled = !fits
    $('size').textContent = width + ' × ' + height + ' px' + (fits ? '' : cn ? ' · 过大' : ' · too large')
    $('size').classList.toggle('invalid', !fits)
  }
  dialog.onchange = update
  update()
  dialog.returnValue = ''
  return new Promise(resolve => {
    dialog.onclose = () => {
      stop()
      dialog.onchange = dialog.onclose = null
      preview.replaceChildren()
      resolve(dialog.returnValue === 'export' ? settings : null)
    }
    dialog.showModal()
  })
}

async function png(graphic, {width, height, pad, fill}) {
  const canvas = document.createElement('canvas')
  const url = URL.createObjectURL(new Blob([serialize(graphic.svg(pad, fill))], {type:'image/svg+xml'}))
  try {
    const image = new Image()
    image.src = url
    await image.decode()
    canvas.width = width
    canvas.height = height
    canvas.getContext('2d').drawImage(image, 0, 0, width, height)
    const blob = await new Promise(resolve => canvas.toBlob(resolve, 'image/png'))
    if (!blob || blob.size > 24 * 1024 * 1024) throw Error('REQUEST_TOO_LARGE')
    const reader = new FileReader()
    return await new Promise((resolve, reject) => {
      reader.onload = () => resolve(reader.result.split(',')[1])
      reader.onerror = () => reject(reader.error)
      reader.readAsDataURL(blob)
    })
  } finally {
    URL.revokeObjectURL(url)
    canvas.width = canvas.height = 0
  }
}

export async function render(map, format, cn) {
  const graphic = await fullDrawing(map)
  if (format === 'pdf' && Math.max(graphic.width, graphic.height) + 48 > 14400)
    throw Error('REQUEST_TOO_LARGE')
  if (format === 'svg' || format === 'pdf') return serialize(graphic.svg())
  if (format === 'copy') {
    for (const scale of [2,1]) {
      const size = dimensions(graphic, scale, 24)
      if (size.fits) return png(graphic, {...size, pad:24, fill:graphic.background})
    }
    throw Error('REQUEST_TOO_LARGE')
  }
  const settings = await options(graphic, cn)
  return settings && png(graphic, settings)
}
