// DSH commits session events locally; its ACP adapter omits compaction and
// cumulative token usage. Forward only identifiers and numeric totals. Never
// forward message text, prompts, summaries, raw outputs or paths.
const NUMERIC_FIELDS = ['inputTokens', 'outputTokens', 'cacheReadTokens', 'cacheWriteTokens']
const MAX_TOKENS = 1e12
const count = value => {
  if (typeof value !== 'number' || !Number.isFinite(value) || value < 0) return 0
  return Math.min(Math.floor(value), MAX_TOKENS)
}
const label = (value, limit) => typeof value === 'string' ? value.slice(0, limit) : ''

module.exports = function (ctx) {
  const lastSeq = new Map()
  const lastTurn = new Map()

  function sendTokens(sessionId, seq, data, turn, step) {
    const usage = data?.usage
    if (!usage || typeof usage !== 'object') return
    const totals = {}
    let nonzero = false
    for (const key of NUMERIC_FIELDS) {
      if (typeof usage[key] !== 'number' || !Number.isFinite(usage[key]) || usage[key] < 0) continue
      const value = count(usage[key])
      totals[key] = value
      if (value > 0) nonzero = true
    }
    if (!nonzero) return
    const params = {
      sessionId,
      seq,
      turn: Number.isFinite(turn) && turn >= 0 ? Math.floor(turn) : 0,
      step: Number.isFinite(step) && step >= 0 ? Math.floor(step) : 0,
      usage: totals
    }
    const source = data.message?.source
    const provider = label(data.provider || source?.provider, 128)
    const model = label(data.model || source?.model, 256)
    if (provider) params.provider = provider
    if (model) params.model = model
    process.stdout.write(JSON.stringify({
      jsonrpc: '2.0', method: 'lightningtext/tokenUsage', params
    }) + '\n')
  }

  ctx.on('session/event', (session, event) => {
    const id = session?.header?.id
    if (typeof id !== 'string' || !id || !event || typeof event !== 'object') return
    const seq = Number.isSafeInteger(event.seq) && event.seq >= 0 ? event.seq : 0
    if (seq && seq <= (lastSeq.get(id) || 0)) return
    if (seq) lastSeq.set(id, seq)

    if (event.type === 'turn/start') {
      const turn = event.data?.turn
      if (Number.isSafeInteger(turn) && turn >= 0) lastTurn.set(id, turn)
      return
    }
    if (event.type === 'assistant/message') {
      const data = event.data || {}
      if (Number.isSafeInteger(data.turn) && data.turn >= 0) lastTurn.set(id, data.turn)
      sendTokens(id, seq, data, Number.isSafeInteger(data.turn) ? data.turn : (lastTurn.get(id) ?? 0), data.step)
      return
    }
    if (event.type === 'compaction/summary') {
      const data = event.data || {}
      sendTokens(id, seq, data, lastTurn.get(id) ?? 0, 0)
      return
    }
    if (event.type !== 'compaction/start' && event.type !== 'compaction/end') return
    const compactionId = event.data?.compactionId
    if (typeof compactionId !== 'string' || !compactionId) return
    const status = event.type === 'compaction/start' ? 'in_progress' : 'completed'
    const update = { sessionUpdate: 'compaction_update', compactionId, status }
    const params = { sessionId: id, update }
    process.stdout.write(JSON.stringify({ jsonrpc: '2.0', method: 'session/update', params }) + '\n')
  })
}
