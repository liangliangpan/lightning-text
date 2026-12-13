'use strict'

// Parse dates explicitly. The browser's Date.parse accepts ambiguous formats
// and silently rolls invalid dates into the following month.
function parseInstant(input, unit) {
  const text = input.trim()
  const number = /^([+-]?)(\d+)(?:\.(\d{1,3}))?$/.exec(text)
  if (unit === 'auto') {
    unit = !number ? 'local' : !number[3] && number[2].length > 10 ? 'ms' : 's'
  }
  let date
  if (unit === 's' || unit === 'ms') {
    if (!number || (unit === 'ms' && number[3])) throw Error('time')
    const ms = unit === 'ms' ? Number(text) :
      Number(number[1] + number[2] + (number[3] || '').padEnd(3, '0'))
    date = new Date(ms)
  } else {
    const match = /^(\d{4})-(\d\d)-(\d\d)(?:[ T](\d\d):(\d\d)(?::(\d\d)(?:\.(\d{1,3}))?)?(Z|[+-]\d\d:?\d\d)?)?$/i.exec(text)
    if (!match) throw Error('time')
    const [, year, month, day, hour = '00', minute = '00', second = '00', fraction = '', zone] = match
    const clock = year + '-' + month + '-' + day + 'T' + hour + ':' + minute + ':' + second + '.' + fraction.padEnd(3, '0')
    const wall = new Date(clock + 'Z')
    if (!Number.isFinite(+wall) || wall.toISOString().slice(0, -1) !== clock) throw Error('time')
    date = new Date(clock + (zone?.toUpperCase() || (unit === 'utc' ? 'Z' : '')))
    if (zone) unit = 'iso'
    // Reject nonexistent local times during a daylight saving transition.
    if (unit === 'local' && localClock(date) !== clock) throw Error('time')
  }
  if (!Number.isFinite(+date)) throw Error('time')
  return {date, unit}
}
function localClock(date) {
  return new Date(+date - date.getTimezoneOffset() * 60000).toISOString().slice(0, -1)
}
function instantValues(date) {
  const iso = date.toISOString()
  return {
    seconds: String(+date / 1000), millis: String(+date),
    local: localClock(date).replace('T', ' '), utc: iso.slice(0, -1).replace('T', ' '), iso
  }
}

const utf8 = new TextEncoder()
const decoder = new TextDecoder('utf-8', {fatal: true, ignoreBOM: true})
const hexPairs = Array.from({length:256}, (_, i) => i.toString(16).padStart(2, '0'))
function asText(bytes) {
  try { return decoder.decode(bytes) } catch { throw Error('utf8') }
}
function encode(text, mode, variant, bytes = utf8.encode(text)) {
  if (mode === 'url') {
    const encoded = encodeURIComponent(text)
    if (variant !== 'form') return encoded
    return encoded.replace(/%20/g, '+').replace(/[!'()~]/g, c => '%' + c.charCodeAt(0).toString(16).toUpperCase())
  }
  if (mode === 'hex') {
    const parts = new Array(bytes.length)
    for (let i = 0; i < bytes.length; i++) parts[i] = hexPairs[bytes[i]]
    return parts.join(variant === 'spaced' ? ' ' : '')
  }
  let binary = ''
  for (let i = 0; i < bytes.length; i += 8192) binary += String.fromCharCode(...bytes.subarray(i, i + 8192))
  const encoded = btoa(binary)
  return variant === 'safe' ? encoded.replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '') : encoded
}
function decode(text, mode, variant) {
  if (mode === 'url') return decodeURIComponent(variant === 'form' ? text.replace(/\+/g, ' ') : text)
  const clean = text.replace(/\s/g, '')
  if (mode === 'hex') {
    if (clean.length % 2 || /[^a-f0-9]/i.test(clean)) throw Error('hex')
    const bytes = new Uint8Array(clean.length / 2)
    for (let i = 0; i < clean.length; i += 2) bytes[i/2] = parseInt(clean.slice(i, i+2), 16)
    return asText(bytes)
  }
  const encoded = variant === 'safe' ? clean.replace(/-/g, '+').replace(/_/g, '/') : clean
  const binary = atob(encoded)
  const bytes = new Uint8Array(binary.length)
  for (let i = 0; i < bytes.length; i++) bytes[i] = binary.charCodeAt(i)
  return asText(bytes)
}
