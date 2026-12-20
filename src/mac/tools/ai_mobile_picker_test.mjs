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

function frame(html,postMessage) {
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
    window,document,URL,FileReader,Image,clearTimeout,setTimeout:(...args)=>setTimeout(...args).unref()
  })
  assert.deepEqual(labels.map(x=>x.textContent),['相册','拍照','文件'])
  return {elements,choose(files,i=0){inputs[i].files=files;inputs[i].onchange()},
    postMessage:data=>receive({source:parent,data})}
}

export async function testPicker({bundle,via,padId,localPad,selectPad,until}) {
  globalThis.IS_REACT_ACT_ENVIRONMENT=true
  let page,ui,picker,interrupted=false,switchOnPut=false,settled=false
  const offsets=[]
  let inFlight=0,peak=0,binary=0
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
        const result=await via.invokePluginRpc(padId,spec.name,spec.input.parse(input))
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
    await act(()=>delay(150))
    assert(!picker)
    await press('＋')
    assert(picker)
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
      const intact=Buffer.alloc(2229716,i)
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
    const afterPhotos=await get()
    switchOnPut=true
    await act(async()=>{
      picker.choose([new File(['stale'],'must-not-follow.txt')],2)
      await until(()=>!switchOnPut)
      await delay(200)
    })
    assert.equal((await get()).content,afterPhotos.content)
    assert.equal((await via.invokePluginRpc(padId,'scratchpad',{op:'get'})).record.content,'laptop only')
    console.log('Mobile picker: exact photos, camera and files, binary window, fallback, lazy frame, multi-file selection, lost ACK, resume, thumbnails, quota and Host switch passed')
  } finally {
    await act(async()=>ui?.unmount())
    dispose()
    delete globalThis.IS_REACT_ACT_ENVIRONMENT
  }
}
