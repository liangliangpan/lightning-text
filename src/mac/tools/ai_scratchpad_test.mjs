// Deterministic fake clock and a re-orderable transport. No network or packages required.
import assert from 'node:assert/strict'
import {readFileSync} from 'node:fs'
import {runInNewContext} from 'node:vm'

let now = 0, token = 0
const timers = new Map()
const create = runInNewContext(readFileSync(new URL('../../../plugins/aihub/scratch-core.js',import.meta.url),'utf8')+'\ncreateScratchpad',{
  setTimeout(fn,ms) { timers.set(++token,{at:now+ms,fn}); return token },
  clearTimeout(t) { timers.delete(t) }
})
async function tick(ms=0) {
  const end=now+ms
  do {
    await new Promise(resolve=>setImmediate(resolve))
    const next=[...timers].sort((a,b)=>a[1].at-b[1].at)[0]
    if (!next || next[1].at>end) break
    timers.delete(next[0])
    now=next[1].at
    next[1].fn()
  } while (true)
  now=end
}
const record=(revision,content)=>({book:'book',revision,content})
let cache, concurrent=0, max=0
const requests=[]
function client() {
  return create({
    persist:async o=>{ cache=structuredClone(o) },
    request:o=>new Promise((resolve,reject)=>{
      max=Math.max(max,++concurrent)
      requests.push({o,accept:(revision,text,status='ok')=>resolve({status,record:record(revision,text)}),reject})
    }).finally(()=>{ concurrent-- }),
    render:()=>{}
  })
}
let pad=client()
pad.start()
await tick()
requests.shift().accept(0,'')
await tick(86400000)
assert.equal(requests.length,0)
pad.edit('A')
await tick(299)
assert.equal(cache.data.content,'')
await tick(1)
assert.equal(cache.data.content,'A')
await tick(500)
const a=requests.shift()
assert.equal(a.o.content,'A')
pad.edit('AB')
await tick(900)
pad.edit('ABC')
await tick(5500)
assert.equal(requests.length,0)
assert.equal(cache.data.content,'ABC')
assert.equal(cache.data.pending.operationId,a.o.operationId)
pad.invalidate({book:'book',revision:1})
a.accept(1,'A')
await tick()
assert.equal(pad.state().content,'ABC')
assert.equal(requests.length,1)
const abc=requests.shift()
assert.equal(abc.o.baseRevision,1)
assert.equal(abc.o.content,'ABC')
abc.accept(2,'ABC')
await tick()
assert(!cache.draft)
pad.append('D')
await tick()
const append=requests.shift()
append.reject(Error('AI_HOST_TIMEOUT'))
await tick(300000)
assert(pad.state().dirty && cache.draft)
assert.equal(requests.length,0)
pad=client()
pad.start({...cache.data,draft:cache.draft})
await tick()
const retry=requests.shift()
assert.equal(JSON.stringify(retry.o),JSON.stringify(append.o))
retry.accept(3,'ABC\n\nD')
await tick()
assert.equal(pad.state().content,'ABC\n\nD')
assert.equal(cache.draft,'')
for (let i=0;i<10;i++) {
  pad.edit('continuous '+i)
  await tick(500)
}
assert.equal(requests.length,1)
requests.shift().accept(4,'other','conflict')
await tick(90000)
assert(pad.state().conflict)
assert.equal(requests.length,0)
pad.resolve('both')
assert.equal(pad.state().content,'other\n\n---\n\ncontinuous 9')
pad.flush()
await tick()
assert.equal(requests[0].o.baseRevision,4)
requests.shift().accept(5,pad.state().content)
await tick()
pad.invalidate({book:'book',revision:6})
await tick()
pad.edit('typed during fetch')
requests.shift().accept(6,'other device')
await tick()
assert.equal(requests[0].o.content,'typed during fetch')
assert.equal(requests[0].o.baseRevision,5)
requests.shift().accept(6,'other device','conflict')
await tick()
pad.resolve('remote')
await tick()
requests.shift().accept(6,'other device','same')
await tick(86400000)
assert.equal(pad.state().content,'other device')
assert.equal(requests.length,0)
assert.equal(timers.size,0)
pad.restore(record(1,'A'))
await tick()
assert.equal(requests[0].o.op,'restore')
assert(!('content' in requests[0].o))
requests.shift().accept(7,'A')
await tick()
assert.equal(requests.length,0)
assert.equal(pad.state().base.content,'A')
assert(!pad.state().dirty && !pad.state().cacheError)
// A failed in-flight read must not swallow a host switch notification.
pad.invalidate()
await tick()
pad.invalidate({refresh:true})
requests.shift().reject(new Error('AI_HOST_CHANGED'))
await tick()
assert.equal(requests.length,1)
requests.shift().accept(8,'new destination')
await tick(86400000)
assert.equal(pad.state().content,'new destination')
assert.equal(requests.length,0)
// A stale write stays bound to its original book and is safe to retry.
pad.edit('unsaved')
await tick(800)
const stale=requests.shift()
pad.invalidate({refresh:true})
stale.reject(new Error('AI_PAD_CHANGED'))
await tick()
assert.deepEqual(requests[0].o,stale.o)
requests.shift().reject(new Error('AI_PAD_CHANGED'))
await tick(86400000)
assert(pad.state().dirty && pad.state().error.includes('PAD_CHANGED'))
assert.equal(requests.length,0)
assert.equal(max,1)
console.log('Scratchpad passed: 24h idle, 300/800/5000ms, single flight, lost ACK, restart, conflicts, concurrent read')

const {padParts,padLink,padRemove} = runInNewContext(readFileSync(new URL('../../../plugins/aihub/scratch-core.js',import.meta.url),'utf8')+'\n({padParts,padLink,padRemove})')
const key = 'f'.repeat(64)
const imageLink = padLink('照片.png',key)
const docLink = padLink('../a]\n(b).docx',key)
const mixed = 'before'+imageLink+'middle'+docLink+imageLink+'after'
const parts = padParts(mixed)
assert.equal(parts.map(p=>p.raw||p.text).join(''),mixed)
assert.equal(parts[3].name,'_a__(b).docx')
assert.equal(parts[1].digest,key)
assert.equal(padParts('[x](attachment://../bad)')[0].digest,undefined)
let updated = mixed
const editor = {state:()=>({content:updated}),edit:s=>updated=s,flush:()=>{}}
assert(padRemove(editor,parts[4]))
assert(!padRemove(editor,parts[4]))
assert.equal(updated,'before'+imageLink+'middle'+docLink+'after')
