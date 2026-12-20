// This is the body of a Paseo client bundle, following scratch-core.js.
// Keep the document in the plugin instance across navigation, never in a chat.
const React = require('react')
const {View,Text,TextInput,Pressable,AppState} = require('react-native')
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
  function Page({theme,host}) {
    const [s,set] = React.useState(pad.state)
    const [attempt,retry] = React.useState(0)
    const [lost,offline] = React.useState(false)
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
        !s.conflict && button(lost || s.error ? t('Retry','重试') : t('Save','保存'),
          ()=>lost ? retry(n=>n+1) : pad.flush())),
      s.error?.includes('PAD_CHANGED') && s.dirty && h(Text,{style:{color:c.foregroundMuted}},
        t('Switch back to the previous host to sync this draft.','请切回之前的同步主机再保存这份草稿。')),
      s.conflict && h(View,{style:{gap:8}},
        h(Text,{numberOfLines:4,selectable:true,style:{color:c.foregroundMuted}},s.conflict.content),
        h(View,{style:row},button(t('Use server','采用远端'),()=>pad.resolve('remote')),
          button(t('Keep mine','保留本地'),()=>pad.resolve('mine')),
          button(t('Combine','合并编辑'),()=>pad.resolve('both')))),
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
