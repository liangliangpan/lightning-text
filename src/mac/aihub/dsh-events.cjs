// DSH Desktop 0.15 commits these events but its ACP adapter omits them.
// Forward only lifecycle identifiers. Never forward the checkpoint or summary.
module.exports = function (ctx) {
  ctx.on('session/event', (session, event) => {
    if (event.type !== 'compaction/start' && event.type !== 'compaction/end') return
    const compactionId = event.data?.compactionId
    if (typeof compactionId !== 'string' || !compactionId || !session.header?.id) return
    const status = event.type === 'compaction/start' ? 'in_progress' : 'completed'
    const update = { sessionUpdate: 'compaction_update', compactionId, status }
    const params = { sessionId: session.header.id, update }
    process.stdout.write(JSON.stringify({ jsonrpc: '2.0', method: 'session/update', params }) + '\n')
  })
}
