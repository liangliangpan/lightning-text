'use strict'
const $ = id => document.getElementById(id)
const tabs = [...document.querySelectorAll('[data-mode]')]
const outputs = [...document.querySelectorAll('output')]
const formats = {
  base64: [['standard', 'Base64'], ['safe', 'Base64URL']],
  url: [['component', 'URL component', 'URL 组件'], ['form', 'Form (+)', '表单（空格转 +）']],
  hex: [['spaced', 'Spaced bytes', '空格分隔'], ['compact', 'Continuous', '连续字符']]
}
let mode, zh, copyResult, noticeTimer, formatter
const t = (en, cn) => zh ? cn : en
const state = {}
const stateFor = () => state[mode] ??= {plain:'', encoded:'', source:'plain', variant:formats[mode][0][0]}

function addCopyButton(field, bar) {
  const button = document.createElement('button')
  button.className = 'copy'
  button.title = t('Copy', '复制')
  button.innerHTML = '<svg><use href="#duplicate"/></svg>'
  button.onclick = async () => {
    const value = field.value
    if (!value) return
    let message
    try {
      if (!await copyResult(value)) throw Error()
      message = t('Copied', '已复制')
      button.classList.add('copied')
      button.querySelector('use').setAttribute('href','#tick')
      setTimeout(() => {
        button.classList.remove('copied')
        button.querySelector('use').setAttribute('href','#duplicate')
      }, 1100)
    } catch {
      message = t('Unable to copy. Select the text to copy manually.', '复制失败，请选中文本手动复制。')
    }
    clearTimeout(noticeTimer)
    $('notice').textContent = message
    $('notice').hidden = false
    noticeTimer = setTimeout(() => { $('notice').hidden = true }, 1400)
  }
  bar.append(button)
}
function refreshButtons() {
  for (const el of [...outputs, $('plain'), $('encoded')]) {
    const button = el.parentElement.querySelector('.copy')
    button.disabled = !el.value
    button.setAttribute('aria-label', button.title + ' ' + el.parentElement.querySelector('label,span').textContent)
  }
}
function hint(target, text, error = false) {
  $(target).classList.toggle('error', error)
  $(target).textContent = text
}
function setupTimeZones() {
  const picker = $('timezone')
  const common = new Map([
    ['Asia/Shanghai', '上海'], ['UTC', 'UTC'], ['Asia/Hong_Kong', '香港'],
    ['Asia/Taipei', '台北'], ['Asia/Tokyo', '东京'], ['Asia/Seoul', '首尔'],
    ['Asia/Singapore', '新加坡'], ['Asia/Kolkata', '加尔各答'], ['Asia/Dubai', '迪拜'],
    ['Europe/London', '伦敦'], ['Europe/Paris', '巴黎'], ['Europe/Berlin', '柏林'],
    ['America/New_York', '纽约'], ['America/Chicago', '芝加哥'],
    ['America/Los_Angeles', '洛杉矶'], ['Australia/Sydney', '悉尼']
  ])
  const system = Intl.DateTimeFormat().resolvedOptions().timeZone
  if (system && !common.has(system)) common.set(system, '系统时区')
  const group = document.createElement('optgroup')
  group.label = t('Common time zones', '常用时区')
  for (const [id, city] of common) {
    group.append(new Option(zh && id !== 'UTC' ? city + ' · ' + id : id, id))
  }
  picker.replaceChildren(group)
  const others = (Intl.supportedValuesOf?.('timeZone') || []).filter(id => !common.has(id))
  if (others.length) {
    const all = document.createElement('optgroup')
    all.label = t('Other time zones', '其他时区')
    all.append(...others.map(id => new Option(id, id)))
    picker.append(all)
  }
  picker.value = 'Asia/Shanghai'
  function selectZone() {
    picker.title = picker.selectedOptions[0].text
    formatter = zoneFormatter(picker.value)
  }
  selectZone()
  picker.onchange = () => { selectZone(); updateTime() }
}
function updateTime() {
  const input = $('stamp').value.trim()
  let values
  try {
    if (!input) throw Error()
    const result = parseInstant(input, $('unit').value, formatter)
    values = instantValues(result.date, formatter)
    const names = {s:t('Seconds', '秒'), ms:t('Milliseconds','毫秒'), utc:t('UTC date','UTC 日期'),
      local:t('Zoned date','所选时区日期'), iso:'ISO 8601'}
    hint('timeHint', names[result.unit] + '  ·  ' + values.offset + '  ·  ' +
      t('Auto treats 11+ digit integers as milliseconds.', '自动模式下，11 位及以上的整数按毫秒处理。'))
  } catch (error) {
    hint('timeHint', error.message === 'gap'
      ? t('This time does not exist in the selected time zone.', '所选时区不存在这个时间，请检查夏令时切换。')
      : t('Enter Unix seconds, milliseconds or a date like 2026-01-01 14:30:00.',
        '请输入 Unix 秒、毫秒或日期时间，例如 2026-01-01 14:30:00。'), !!input)
  }
  for (const el of outputs) el.value = values?.[el.id] ?? ''
  refreshButtons()
}
function now() {
  $('unit').value = 'auto'
  $('stamp').value = String(Date.now())
  updateTime()
  if (mode === 'time') $('stamp').select()
}
function convert(source) {
  const state = stateFor(), plain = source === 'plain'
  state.source = source
  state.variant = $('variant').value
  const other = plain ? 'encoded' : 'plain'
  const text = $(source).value
  let result = ''
  try {
    if (text.length > 4*1024*1024) throw Error('length')
    if (!plain) result = decode(text, mode, state.variant)
    const bytes = utf8.encode(plain ? text : result)
    if (bytes.length > 1024*1024) throw Error('length')
    if (plain) result = encode(text, mode, state.variant, bytes)
    hint('codecHint', text ?
      t('UTF-8 bytes', 'UTF-8 字节数') + '  ' + bytes.length.toLocaleString() +
        '   ·   ' + t('Encoded characters', '编码字符数') + '  ' + (plain ? result : text).length.toLocaleString() :
      t('Edit either side to convert automatically.', '在任一侧输入，即可自动进行编码或解码。'))
  } catch (e) {
    result = ''
    const errors = {
      utf8:t('The decoded bytes are not valid UTF-8.', '解码后的字节不是有效的 UTF-8 文本。'),
      length:t('Use up to 1 MiB of UTF-8 text or 4 MiB of encoded text.', '原文最多 1 MiB，编码内容最多 4 MiB。'),
      base64:t('Check the Base64 alphabet and padding.', '请检查 Base64 字符、补位符及编码类型。'),
      url:t('Invalid URL encoding. Check % escapes and UTF-8.', 'URL 编码无效，请检查 % 转义和 UTF-8 字节。'),
      hex:t('Each byte requires two hex digits.', '请为每个字节输入两位十六进制数。')
    }
    hint('codecHint', errors[e.message] || errors[mode], true)
  }
  $(other).value = result
  state.plain = $('plain').value
  state.encoded = $('encoded').value
  refreshButtons()
}
function selectMode(next) {
  if (mode === next) return
  $('notice').hidden = true
  mode = next
  for (const tab of tabs) tab.setAttribute('aria-pressed', String(tab.dataset.mode === mode))
  $('time').hidden = mode !== 'time'
  $('codec').hidden = mode === 'time'
  if (mode === 'time') return
  const state = stateFor()
  $('variant').replaceChildren(...formats[mode].map(([key, en, cn]) => new Option(t(en, cn || en), key)))
  $('variant').value = state.variant
  $('kind').textContent = {base64:'Base64', url:t('URL encoded','URL 编码'), hex:t('Hex','十六进制')}[mode]
  $('plain').value = state.plain
  $('encoded').value = state.encoded
  convert(state.source)
}
LT.register({
  open(options) {
    zh = options.locale === 'zh-Hans'
    copyResult = options.copyResult
    document.documentElement.lang = options.locale
    document.documentElement.classList.toggle('dark', options.dark)
    if (zh) {
      for (const el of document.querySelectorAll('[data-zh]')) el.textContent = el.dataset.zh
      for (const el of document.querySelectorAll('[data-ph]')) el.placeholder = el.dataset.ph
      $('unit').setAttribute('aria-label', '输入格式')
      $('variant').setAttribute('aria-label', '编码选项')
      document.querySelector('nav').setAttribute('aria-label', '转换工具')
    }
    for (const tab of tabs) tab.onclick = () => {
      selectMode(tab.dataset.mode)
      options.rememberMode?.(mode)
    }
    for (const el of outputs) addCopyButton(el, el.parentElement)
    for (const el of [$('plain'), $('encoded')]) {
      addCopyButton(el, el.previousElementSibling)
      el.oninput = e => { if (!e.isComposing) convert(el.id) }
      el.oncompositionend = () => convert(el.id)
    }
    $('variant').onchange = () => convert(stateFor().source)
    $('example').onclick = () => { $('plain').value = 'Hello, 世界! 🌍'; convert('plain') }
    $('clearText').onclick = () => { $('plain').value = ''; convert('plain'); $('plain').focus() }
    setupTimeZones()
    $('stamp').oninput = $('unit').onchange = updateTime
    $('now').onclick = now
    $('clearTime').onclick = () => { $('stamp').value = ''; updateTime(); $('stamp').focus() }
    document.body.hidden = false
    selectMode(options.selectedMode ?? 'time')
    now()
  },
  copy: () => document.execCommand('copy'),
  paste: () => document.execCommand('paste'),
  cut: () => document.execCommand('cut'),
  undo: () => document.execCommand('undo'),
  redo: () => document.execCommand('redo'),
  selectAll: () => document.execCommand('selectAll')
})
