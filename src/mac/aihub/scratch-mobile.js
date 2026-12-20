// This is the body of a Paseo client bundle, following scratch-core.js.
// Keep the document in the plugin instance across navigation, never in a chat.
const React = require('react')
const {View,Text,TextInput,Pressable,AppState,FlatList,Image} = require('react-native')
const {SidebarRow} = require('@getpaseo/plugin/client/ui')
const {z} = require('zod')
const h = React.createElement
return {default(client) {
  const t = (en,cn) => /^zh/.test(client.i18n?.locale) ? cn : en
  const title = t('Shared scratchpad','共享便笺')
  const rpc = {name:'scratchpad',input:z.unknown(),output:z.unknown()}
  const changes = {name:'changes',input:z.unknown(),event:z.unknown()}
  const listeners = new Set()
  let source
  const request = async input => {
    const reply = await client.rpc(rpc,input)
    source = reply.syncHost || null
    return reply
  }
  const pad = createScratchpad({request,render:value=>{
    for (const listener of listeners) listener(value)
  }})
  function Item({currentScreen,openScreen}) {
    return h(SidebarRow,{icon:'NotebookPen',label:title,active:currentScreen?.screenId==='main',
      onPress:()=>openScreen({screenId:'main'})})
  }
  // FlatList only mounts nearby cards. Share a bounded request queue across
  // cards and ignore replies for rows recycled after navigation or a save.
  let busy=0
  const pending=[]
  function drain() {
    if (busy>=2 || !pending.length) return
    ++busy
    pending.shift()().finally(()=>{ --busy; drain() })
  }
  function FileCard({part,book,c}) {
    const [info,setInfo]=React.useState(null)
    const [large,zoom]=React.useState(false)
    const [text,show]=React.useState(null)
    const [confirm,ask]=React.useState(false)
    const [retry,refresh]=React.useState(0)
    const {name,digest}=part
    React.useEffect(()=>{
      let live=true
      pending.push(async()=>{
        if (!live) return
        try {
          const reply=await client.rpc(rpc,{op:'fileInfo',digest,book})
          if (live) setInfo(reply)
        } catch { if (live) setInfo({error:true}) }
      })
      drain()
      return ()=>{ live=false }
    },[book,digest,retry])
    async function expand() {
      if (!info) return
      if (info.error) { setInfo(null); refresh(x=>x+1); return }
      if (!large && part.textFile && info.bytes<=262144 && text==null) {
        show('…')
        try { show((await client.rpc(rpc,{op:'fileText',digest,book})).text) }
        catch { show(null); setInfo({error:true}) }
      }
      zoom(!large)
    }
    const style={color:c.foregroundMuted,fontSize:13}
    const action=(label,onPress)=>h(Pressable,{onPress,accessibilityRole:'button',style:{padding:10}},
      h(Text,{style:{color:c.foreground,fontWeight:'600'}},label))
    const picture=info?.thumb && part.raw.startsWith('!')
    return h(View,{style:{backgroundColor:c.surface2,padding:12,gap:8,borderRadius:14,marginVertical:5}},
      h(Pressable,{onPress:expand,onLongPress:()=>ask(true),accessibilityRole:'button',style:{gap:5}},
        picture ? h(Image,{source:{uri:'data:image/jpeg;base64,'+info.thumb},resizeMode:'contain',
          accessibilityLabel:name,style:{width:'100%',height:large?430:168,borderRadius:8}}):null,
        h(Text,{style:{color:c.foreground,fontWeight:'600'}},name),
        h(Text,{style},!info?'…':info.error?t('Unavailable · tap to retry','不可用 · 轻触重试'):padBytes(info.bytes))),
      large && text!=null && h(Text,{selectable:true,style:{color:c.foreground,lineHeight:22}},text),
      large && !picture && text==null && h(Text,{style},t('Open the original on Mac.','请在 Mac 上打开原文件。')),
      confirm ? h(View,{style:{gap:4}},
        h(Text,{style},t('Remove this reference on all devices?','从所有设备移除此处的附件？')),
        h(View,{style:{flexDirection:'row'}},action(t('Cancel','取消'),()=>ask(false)),
          action(t('Remove','移除'),()=>{
            if (book===pad.state().base?.book) padRemove(pad,part)
            ask(false)
          }))) : large && action(t('Remove attachment','移除附件'),()=>ask(true)))
  }
  function Page({theme,host}) {
    const [s,set] = React.useState(pad.state)
    const [attempt,retry] = React.useState(0)
    const [lost,offline] = React.useState(false)
    const [editing,editBook] = React.useState('')
    const book=s.base?.book
    const parts=React.useMemo(()=>s.content.includes('attachment://') ? padParts(s.content):[],[s.content])
    const attached=parts.some(p=>p.digest)
    const preview=attached && editing!==book && !s.conflict
    React.useEffect(()=>{
      let live = true
      listeners.add(set)
      offline(false)
      const closed = () => { if (live) offline(true) }
      const sub = client.subscribe(changes,{},pad.invalidate,{onClosed:closed})
      sub.ready.catch(closed)
      pad.invalidate()
      const app = AppState.addEventListener('change',value=>{
        if (value==='active') pad.invalidate()
        else if (pad.state().dirty) pad.flush()
      })
      return ()=>{
        live = false
        listeners.delete(set)
        app.remove()
        sub()
        if (pad.state().dirty) pad.flush()
      }
    },[attempt])
    const c = theme.colors
    const row = {flexDirection:'row',alignItems:'center',gap:8,flexWrap:'wrap'}
    const button = (text,onPress) => h(Pressable,{accessibilityRole:'button',onPress,
      style:{paddingHorizontal:14,paddingVertical:11,borderRadius:12,backgroundColor:c.surface2}},
      h(Text,{style:{fontWeight:'600',color:c.foreground}},text))
    const status = s.error?.includes('PAD_CHANGED') ? t('Host changed · draft kept','主机已变更 · 草稿已保留') :
      s.error?.includes('PAD_NOT_PRIMARY') ? t('Select the primary host','请选择主便笺所在的主机') :
      s.error?.includes('UNSUPPORTED') ? t('Update the sync host','请更新同步主机') :
      s.conflict ? t('Resolve conflicting edits','有冲突，请选择') :
      s.saving ? t('Saving…','保存中…') : s.error?.includes('PAD_LIMIT') ? t('Limit 256 KiB','已超出 256 KiB') :
      s.error || lost ? t('Sync paused','同步暂停') : !s.base ? t('Connecting…','连接中…') :
      s.dirty ? t('Unsaved','待同步') : t('Synced','已同步')
    return h(View,{style:{flex:1,padding:16,gap:10,backgroundColor:c.surface0}},
      s.base && (source || host?.label) && h(Text,{numberOfLines:1,style:{color:c.foregroundMuted,fontSize:13}},
        t('Sync host · ','同步主机 · ')+(source || host.label)),
      h(View,{style:row},
        h(Text,{style:{flex:1,color:c.foregroundMuted}},status+(s.base?'  ·  v'+s.base.revision:'')),
        attached && !s.conflict && button(preview?t('Edit','编辑'):t('Preview','预览'),()=>editBook(preview?book:'')),
        !s.conflict && button(lost || s.error ? t('Retry','重试') : t('Save','保存'),
          ()=>lost ? retry(n=>n+1) : pad.flush())),
      s.error?.includes('PAD_CHANGED') && s.dirty && h(Text,{style:{color:c.foregroundMuted}},
        t('Switch back to the previous host to sync this draft.','请切回之前的同步主机再保存这份草稿。')),
      s.conflict && h(View,{style:{gap:8}},
        h(Text,{numberOfLines:4,selectable:true,style:{color:c.foregroundMuted}},s.conflict.content),
        h(View,{style:row},button(t('Use server','采用远端'),()=>pad.resolve('remote')),
          button(t('Keep mine','保留本地'),()=>pad.resolve('mine')),
          button(t('Combine','合并编辑'),()=>pad.resolve('both')))),
      preview ? h(FlatList,{data:parts,style:{flex:1},initialNumToRender:5,windowSize:3,
        keyExtractor:(part,index)=>book+':'+index+':'+(part.digest||'text'),
        renderItem:({item})=>item.digest?h(FileCard,{part:item,book,c}):item.text.trim()?
          h(Text,{selectable:true,style:{fontSize:16,lineHeight:24,color:c.foreground}},item.text):null,
        ListFooterComponent:h(Text,{style:{paddingVertical:12,color:c.foregroundMuted,fontSize:12}},
          t('Tap to expand · hold to remove · add or save files on Mac','轻触展开 · 长按移除 · 在 Mac 添加或保存文件'))}) :
      h(TextInput,{multiline:true,editable:!!s.base,value:s.content,onChangeText:pad.edit,
        accessibilityLabel:title,placeholder:t('Write a note…','记录一些想法…'),
        placeholderTextColor:c.foregroundMuted,textAlignVertical:'top',autoCorrect:false,
        style:{flex:1,padding:12,borderRadius:14,fontSize:16,lineHeight:24,backgroundColor:c.surface1,color:c.foreground}}),
      s.dirty && h(Text,{style:{color:c.foregroundMuted,fontSize:12}},
        t('Keep Paseo open until synced.','同步完成前请保持 Paseo 开启。')))
  }
  const screen = client.addScreen({id:'main',title,Component:Page})
  const header = client.addSidebarHeaderItem({id:'main',title,Component:Item})
  return ()=>{ header(); screen() }
}}
