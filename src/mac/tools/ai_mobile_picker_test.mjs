// Optional mobile UI integration check. Run from ai_paseo_test.mjs with
// LT_TEST_PAD_PICKER=1. The device views and selected File objects are fixtures.
// The client bundle, chunk protocol, two helpers and relay are the actual build.
import assert from 'node:assert/strict'
import {createHash} from 'node:crypto'
import {runInNewContext} from 'node:vm'
import {setTimeout as delay} from 'node:timers/promises'
import React,{act} from 'react'
import renderer from 'react-test-renderer'
import {z} from 'zod'

function frame(html,postMessage,clock=performance) {
  const elements={}, labels=[{},{},{}], inputs=[{},{},{}]
  const parent={postMessage}
  const element=id=>elements[id]??={removeAttribute(){}}
  const document={getElementById:element,querySelector:element,
    querySelectorAll:key=>key==='input'?inputs:labels,
    createElement:()=>({getContext:()=>({drawImage(){},fillRect(){}}),toDataURL:()=> 'data:image/jpeg;base64,/9j/2Q=='})}
  class Image { set src(value) { this.naturalWidth=this.naturalHeight=32;this.onload() } }
  class FileReader {
    async readAsArrayBuffer(blob) { this.result=await blob.arrayBuffer();this.onload() }
    async readAsDataURL(blob) { this.result='data:;base64,'+Buffer.from(await blob.arrayBuffer()).toString('base64');this.onload() }
  }
  let receive
  const window={parent,addEventListener(name,fn){ if (name==='message') receive=fn }}
  assert.match(html,/accept="image\/\*" multiple/)
  assert.match(html,/capture="environment"/)
  assert(!html.includes('<form'))
  runInNewContext(html.split('<script>')[1].split('</script>')[0],{
    window,document,URL,FileReader,Image,performance:clock,clearTimeout,setTimeout:(...args)=>setTimeout(...args).unref()
  })
  assert.deepEqual(labels.map(x=>x.textContent),['相册','拍照','文件'])
  return {html,elements,choose(files,i=0){inputs[i].files=files;inputs[i].onchange()},
    postMessage:data=>receive({source:parent,data})}
}

// Advance a virtual clock only on delivery. A single serialized uplink
// charges each byte once, even when multiple blocks are in flight.
async function transfer(html,bytes,link) {
  let now=0,available=0,next=0,done=false
  const pending=[],trace=[]
  const ui=frame(html,message=>{
    const {seq,kind,offset,end}=message
    if (kind==='ready') return
    if (kind==='done') {done=true;return}
    if (kind!=='block') {ui.postMessage({seq,offset:0,ready:false});return}
    assert.equal(offset,next)
    assert.equal(Buffer.from(message.data,'base64').length,end-offset)
    next=end
    const [rtt,kib]=link(offset)
    assert(end-offset<=128*1024)
    available=Math.max(now,available)+(end-offset)*1000/(1024*kib)
    pending.push({seq,at:available+rtt,end})
    trace.push({offset,depth:pending.length})
    assert(pending.length<=10)
  },{now:()=>now})
  const data=new Uint8Array(bytes)
  ui.choose([{name:'test.bin',size:bytes,slice:(a,b)=>({arrayBuffer:()=>data.subarray(a,b)})}],2)
  while (!done) {
    await new Promise(resolve=>setImmediate(resolve))
    if (done) break
    assert(pending.length,'sender stalled')
    const {seq,end,at}=pending.shift()
    now=at
    ui.postMessage({seq,offset:end,ready:end===bytes})
  }
  assert.equal(next,bytes)
  assert.equal(pending.length,0)
  return {trace,ms:Math.round(now)}
}

async function checkFlow(html) {
  const mib=1024*1024
  const {trace}=await transfer(html,10*mib,offset=>[650,offset>=3*mib && offset<5*mib?80:4096])
  const peak=(a,b)=>Math.max(...trace.filter(x=>x.offset>=a*mib && x.offset<b*mib).map(x=>x.depth))
  assert.deepEqual(trace.slice(0,4).map(x=>x.depth),[1,2,3,3])
  assert.equal(peak(0,3),10)
  assert(peak(4.5,5)<=4)
  assert.equal(peak(8,10),10)
  const slow=await transfer(html,2849787,()=>[600,22])
  assert(Math.max(...slow.trace.map(x=>x.depth))<=3)
  const distant=await transfer(html,2849787,()=>[4500,4096])
  assert.equal(Math.max(...distant.trace.map(x=>x.depth)),10)
  assert(distant.ms<45000,'long RTT should allow overlapping requests')
  console.log('Mobile flow: 3 → 10, backoff, recovery, high latency and slow uplink passed')
}

export async function testPicker({bundle,via,padId,localPad,selectPad,until}) {
  globalThis.IS_REACT_ACT_ENVIRONMENT=true
  let page,ui,picker,interrupted=false,switchOnPut=false,settled=false
  const offsets=[]
  let inFlight=0,peak=0,binary=0,concurrentRead
  const HtmlFrame=React.forwardRef((props,ref)=>{
    const bridge=React.useMemo(()=>frame(props.html,m=>{
      if (m.kind==='done') settled=true
      return props.onMessage(m)
    }),[props.html])
    React.useImperativeHandle(ref,()=>bridge)
    picker=bridge
    return null
  })
  const stubs={react:React,zod:{z},'@getpaseo/plugin/client/ui':{SidebarRow:'SidebarRow',HtmlFrame},
    'react-native':{Text:'Text',View:'View',Pressable:'Pressable',TextInput:'TextInput',Image:'Image',
      FlatList:({data,renderItem})=>React.createElement('View',{},...data.map(item=>renderItem({item}))),
      AppState:{addEventListener:()=>({remove(){}})}}}
  const contribute=Function('return ('+bundle+')')()(k=>stubs[k]).default
  const dispose=contribute({
    i18n:{locale:'zh-Hans'},addScreen:screen=>{page=screen;return ()=>{}},addSidebarHeaderItem:()=>()=>{},
    rpc:async(spec,input)=>{
      const raw=input instanceof Uint8Array
      const block=raw || input.op==='filePut'
      if (block) {
        if (raw) binary++
        offsets.push(raw?Number(Buffer.from(input.subarray(0,115)).toString().split('\n')[2]):input.offset)
        peak=Math.max(peak,++inFlight)
        if (switchOnPut) {switchOnPut=false;await selectPad('local')}
      }
      try {
        const request=via.invokePluginRpc(padId,spec.name,spec.input.parse(input))
        if (block && inFlight>=6 && !concurrentRead)
          concurrentRead=via.invokePluginRpc(padId,'scratchpad',{op:'get'}).catch(()=>null)
        const result=await request
        if (block) {
          // Lose the first ACK after the entire first window has been sent.
          await delay(!interrupted ? 60 : result.ready ? 5 : 90)
          if (!interrupted) {
            interrupted=true
            throw Error('lost ACK')
          }
        }
        return spec.output.parse(result)
      } finally { if (block) inFlight-- }
    },
    subscribe:(spec,input,next,opts)=>{
      const sub=via.observePluginRpc(padId,spec.name,spec.input.parse(input))
      sub.subscribe({snapshot(){},update:m=>next(spec.event.parse(m.payload.event)),error:opts.onClosed})
      return Object.assign(()=>sub.release(),{ready:sub.ready})
    }
  })
  const press=label=>act(async()=>ui.root.findAllByType('Text').find(x=>x.props.children===label).parent.props.onPress())
  const get=async()=>(await localPad({op:'get'})).record
  try {
    await act(async()=>{ui=renderer.create(React.createElement(page.Component,{theme:{colors:{}},host:{label:'B'}}))})
    await until(async()=>{
      await act(()=>delay(50))
      return ui.root.findAllByType('Text').some(x=>x.props.children==='＋')
    })
    assert(!picker)
    await press('＋')
    assert(picker)
    await checkFlow(picker.html)
    const chunk=60*1024
    const bytes=Buffer.alloc(3*chunk+123,42)
    const photo=new File([bytes],'手机.jpg',{type:'image/jpeg'})
    const digest=createHash('sha256').update(bytes).digest('hex')
    const original=await get()
    await act(async()=>{
      picker.choose([photo,new File([bytes],'copy.jpg',{type:'image/jpeg'}),new File(['笔记'],'note.md')])
      await until(()=>interrupted && picker.elements.actions.hidden===false)
    })
    assert.equal((await get()).content,original.content)
    await act(async()=>{
      await picker.elements.retry.onclick()
      await until(async()=>(await get()).content.includes('[note.md]'))
    })
    assert(settled)
    assert.equal(peak,3)
    assert.equal(binary,3)
    assert.deepEqual(offsets,[0,chunk,2*chunk,3*chunk,0])
    const note=await get()
    assert(note.content.startsWith(original.content))
    assert(note.content.includes('![手机.jpg](attachment://'+digest+')'))
    assert.equal(note.content.split(digest).length,3)
    assert(note.content.indexOf('[手机.jpg]') < note.content.indexOf('[copy.jpg]'))
    const {thumb}=await localPad({op:'fileInfo',book:original.book,digest})
    assert.equal(thumb,'/9j/2Q==')
    await act(()=>delay(150))
    assert.equal(ui.root.findAllByType('Image').length,2)
    await press('＋')
    await act(async()=>{
      picker.choose([{name:'oversize',size:51<<20} ],2)
      await until(()=>picker.elements.actions.hidden===false)
    })
    assert.match(picker.elements.status.textContent,/超过/)
    await act(async()=>{await picker.elements.skip.onclick()})
    await press('＋')
    // Camera and Files retain all bytes just like Photos. Delay a response
    // so that the final commit arrives before a previous acknowledgement.
    for (const i of [1,2]) {
      const intact=Buffer.alloc(i===1?2229716:5*1024*1024,i)
      const actual=createHash('sha256').update(intact).digest('hex')
      const name='photo'+i+'.jpg'
      await act(async()=>{
        picker.choose([new File([intact],name,{type:'image/jpeg'})],i)
        await until(async()=>(await get()).content.includes('['+name+'](attachment://'+actual+')'))
        await delay(150)
      })
      assert.equal((await localPad({op:'fileInfo',book:original.book,digest:actual})).bytes,intact.length)
      assert.equal((await get()).content.split(actual).length,2)
      assert(picker.elements.status.textContent.includes('/s'))
      await press('＋')
    }
    assert(binary>10)
    assert(peak>=6 && peak<=10,'forwarded upload concurrency: '+peak)
    assert.equal((await concurrentRead)?.record?.book,original.book)
    const afterPhotos=await get()
    switchOnPut=true
    await act(async()=>{
      picker.choose([new File(['stale'],'must-not-follow.txt')],2)
      await until(()=>!switchOnPut)
      await delay(200)
    })
    assert.equal((await get()).content,afterPhotos.content)
    assert.equal((await via.invokePluginRpc(padId,'scratchpad',{op:'get'})).record.content,'laptop only')
    console.log('Mobile picker: exact photos, camera and files, peak '+peak+', fallback, lazy frame, multi-file selection, lost ACK, resume, thumbnails, quota and Host switch passed')
  } finally {
    await act(async()=>ui?.unmount())
    dispose()
    delete globalThis.IS_REACT_ACT_ENVIRONMENT
  }
}
