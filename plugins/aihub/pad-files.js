'use strict'

// One note owns its transfers. Never retarget a queued file or insert a
// completed link into a different book after reconnecting.
function padAttachments(current,target,sync) {
  const local = (op,args={})=>LT.ai.request('padLocal',{...args,op})
  const queue = [], jobs = new Set()
  const cancelled = Error('cancelled')
  let running=0, preview=false, manual=false, observer, book, last, dialog
  function language() {
    tip($('padAttach'),t('Attach files · paste or drop','添加附件 · 支持粘贴或拖放'))
    tip($('padRender'),preview?t('Edit Markdown','编辑 Markdown'):t('Preview with attachments','预览便笺和附件'))
  }
  function reset() {
    observer?.disconnect()
    dialog?.close()
    for (const job of jobs) job.cancel()
    manual=false
    book=last=null
    mode(false)
  }
  function mode(value) {
    preview=value
    $('padText').hidden=value
    $('padRich').hidden=!value
    const toggle=$('padRender')
    toggle.setAttribute('aria-pressed',String(value))
    toggle.replaceChildren(icon(value?'edit':'padEye'))
    language()
    last=null
    if (!value) {
      observer?.disconnect()
      $('padRich').replaceChildren()
    } else draw(current().state())
  }
  function draw(s) {
    $('padRender').disabled=!s.base
    $('padAttach').disabled=!s.base || !!s.conflict
    if (!s.base) return
    const changed=book!==s.base.book
    if (changed) {
      if (book) reset()
      book=s.base.book
    }
    if (s.conflict && preview) return mode(false)
    if (!preview) {
      if (!manual && !s.conflict && !s.dirty && (changed || !last?.includes('attachment://')) && document.activeElement!==$('padText') &&
          s.content.includes('attachment://')) return mode(true)
      last=s.content
    } else if (last!==s.content) {
      last=s.content
      render(s.content)
    }
  }
  function message(e) {
    const error=String(e?.message||e)
    if (/PAD_LIMIT/.test(error)) return t('Note exceeds 256 KiB','便笺不能超过 256 KiB')
    if (/QUOTA/.test(error)) return t('Host storage full','主机附件空间已满')
    if (/FILE_SIZE/.test(error)) return t('File too large','文件超过大小限制')
    if (/DIGEST/.test(error)) return t('File changed. Retry.','文件已变化，请重试')
    if (/INVALID|UNSUPPORTED/.test(error)) return t('Update the sync host','请更新同步主机')
    if (/NOT_FOUND/.test(error)) return t('Attachment unavailable','附件不可用')
    return word(error)
  }
  function schedule(fn) {
    return new Promise((resolve,reject)=>{
      queue.push(()=>Promise.resolve().then(fn).then(resolve,reject))
      drain()
    })
  }
  function drain() {
    if (running>=2 || !queue.length) return
    running++
    queue.shift()().finally(()=>{ running--; drain() })
  }
  function transfer(name,work,release=()=>{}) {
    const pad=current(), id=target(), key=book
    if (!pad || !key) { release(); return Promise.resolve() }
    const row=el('div','padJob'), progress=el('progress'), status=el('small')
    const retry=button('refresh',t('Retry','重试'),run)
    const box=$('padJobs')
    progress.max=1
    const job={cancel:()=>{
      if (!jobs.delete(job)) return
      row.remove()
      box.hidden=!jobs.size
      release()
    }}
    function check() {
      if (!jobs.has(job) || pad!==current() || key!==book || id!==target()) throw cancelled
    }
    async function request(op,options) {
      check()
      const result=await sync(id,{...options,op,book:key})
      check()
      return result
    }
    function run() {
      retry.hidden=true
      status.textContent=''
      progress.hidden=false
      progress.removeAttribute('value')
      return schedule(async()=>{
        check()
        await work(request,n=>{check();progress.value=n},check)
      }).then(job.cancel,e=>{
        if (e===cancelled) return job.cancel()
        retry.hidden=false
        progress.hidden=true
        status.textContent=message(e)
        status.title=String(e)
      })
    }
    jobs.add(job)
    row.append(el('span','',name),progress,status,retry,button('close',t('Cancel','取消'),job.cancel))
    box.hidden=false
    box.append(row)
    return run()
  }
  async function stage(file,item,check) {
    if (file.size>200*1048576) throw Error('AI_FILE_SIZE')
    if (!item.token) {
      item.token=(await local('start')).token
      try { check() } catch (e) { await local('release',{token:item.token}); throw e }
    }
    const chunk=262144
    do {
      check()
      const offset=item.written||0
      const blob=file.slice(offset,offset+chunk)
      const data=await new Promise((resolve,reject)=>{
        const reader=new FileReader()
        reader.onerror=()=>reject(reader.error)
        reader.onload=()=>resolve(reader.result.split(',')[1])
        reader.readAsDataURL(blob)
      })
      check()
      await local('stage',{token:item.token,data,offset})
      item.written=offset+blob.size
    } while(item.written<file.size)
    item.file=null
  }
  function upload(files) {
    if (!files?.length) return
    if (!book || current()?.state().conflict) {
      for (const file of files) if (file.token) local('release',{token:file.token}).catch(()=>{})
      return
    }
    const field=$('padText'), pad=current(), original=pad.state().content
    const initial=preview ? original.length : field.selectionStart
    const batch=Array.from(files,source=>({name:padFilename(source.name||'Paste.png'),
      token:source.token,file:source.token?null:source}))
    // Commit in picker order even when a tiny second file finishes first.
    let cursor=initial, expected=original
    let prior=Promise.resolve()
    for (const item of batch) {
      const previous=prior
      prior=transfer(item.name,async(request,progress,check)=>{
        if (item.file) await stage(item.file,item,check)
        const {digest,bytes,thumb}=await local('prepare',{name:item.name,token:item.token})
        let result=await request('fileBegin',{digest,bytes,thumb:thumb||''})
        while (!result.ready) {
          const offset=result.offset
          progress(offset/bytes)
          const {data}=await local('read',{token:item.token,offset})
          result=await request('filePut',{digest,offset,data})
          if (result.offset<=offset) throw Error('READ_FAILED')
        }
        progress(1)
        await previous
        check()
        const {content,conflict}=pad.state()
        if (conflict) throw Error(t('Resolve edits first','请先解决冲突'))
        const untouched=content===expected
        if (!untouched) cursor=preview ? content.length : field.selectionStart
        const link=padLink(item.name,digest)
        const insert=(cursor && content[cursor-1]!=='\n'?'\n':'')+link+'\n'
        const next=content.slice(0,cursor)+insert+content.slice(cursor)
        if (pad.size(next)>262144) throw Error('AI_PAD_LIMIT')
        expected=next
        cursor+=insert.length
        pad.edit(next)
        field.setSelectionRange(cursor,cursor)
        if (!preview && (untouched || document.activeElement!==field)) mode(true)
        await pad.flush()
      },()=>{if(item.token) local('release',{token:item.token}).catch(()=>{})})
    }
  }
  function openText(part,text) {
    dialog?.close()
    const popup=dialog=el('dialog','padDocument'), article=el('article')
    const header=el('header')
    header.append(el('strong','',part.name),button('close',word('close'),()=>popup.close()))
    if (/\.svg$/i.test(part.name)) {
      const source=el('pre','',text)
      article.append(source)
      globalThis.LTGraphics?.attach(source,'svg',text,true)
    } else if (/\.md$|\.markdown$/i.test(part.name)) article.append(rich(text))
    else article.append(el('pre','',text))
    popup.append(header,article)
    popup.onclose=()=>{ popup.remove(); if (popup===dialog) dialog=null }
    document.body.append(popup)
    popup.showModal()
  }
  function download(part,op) {
    const {name,digest}=part, token=generation
    return transfer(name,async(request,progress,check)=>{
      const bytes=part.bytes ?? (await request('fileInfo',{digest})).bytes
      if (op==='preview' && part.textFile && bytes<=262144) {
        const {text}=await request('fileText',{digest})
        return openText(part,text)
      }
      const spec={name,digest,bytes}
      let result=await local('download',spec)
      while (!result.ready) {
        const offset=result.offset
        progress(offset/bytes)
        const {data}=await request('fileRead',{digest,offset})
        result=await local('download',{...spec,offset,data})
        if (result.offset<=offset) throw Error('READ_FAILED')
      }
      check()
      const reply=await local(op,spec)
      check()
      if (op==='context' && !isRemoteHost() && generation===token && reply.files?.length) {
        scratchpad.leave()
        addPickedFiles(reply.files,token)
      }
      if (op==='copy') notify(t('File copied','文件已复制'))
    })
  }
  function card(part,body) {
    const row=el('section','padCard'), info=el('div'), size=el('small','','…')
    const canView=part.textFile || /\.(png|jpe?g|webp|gif|heic|heif|avif|pdf|docx?|xlsx?|pptx?|pages|numbers|key|mov|mp4|mp3|wav|m4a|rtf)$/i.test(part.name)
    const open=()=>download(part,canView?'preview':'save')
    const title=button('file',part.name,open,true)
    const more=button('menu',t('Attachment actions','附件操作'),()=>{
      const rows=[['download',t('Save as…','另存为…'),()=>download(part,'save')],
        ['copy',t('Copy file','复制文件'),()=>download(part,'copy')]]
      if (!isRemoteHost()) rows.push(['at',word('addToDraft'),()=>download(part,'context')])
      rows.push(['del',t('Remove attachment','移除附件'),()=>ask(part.name,'',()=>{
        if (row.isConnected) padRemove(current(),part)
      },t('Remove this reference on all devices? History will keep a copy.','从所有设备移除此处的附件？历史版本仍保留副本。'))])
      menu(more,rows)
    })
    info.append(title,size,more)
    row.append(info)
    body.append(row)
    const key=book,id=target()
    row.load=()=>schedule(async()=>{
      if (!row.isConnected || key!==book) return
      const {bytes,thumb}=await sync(id,{op:'fileInfo',book:key,digest:part.digest})
      if (!row.isConnected) return
      part.bytes=bytes
      size.textContent=padBytes(bytes)
      if (thumb && part.raw.startsWith('!')) {
        const image=el('img')
        image.src='data:image/jpeg;base64,'+thumb
        image.alt=part.name
        const zoom=button('',part.name,open)
        zoom.append(image)
        row.prepend(zoom)
      }
    }).catch(e=>{size.textContent=message(e)})
    observer.observe(row)
  }
  function render(text) {
    const body=$('padRich')
    body.replaceChildren()
    observer?.disconnect()
    observer=new IntersectionObserver(entries=>{
      for (const e of entries) if (e.isIntersecting && e.target.isConnected) {
        observer.unobserve(e.target)
        e.target.load()
      }
    },{root:body,rootMargin:'150px'})
    for (const part of padParts(text)) {
      if (part.digest) card(part,body)
      else if (part.text.trim()) body.append(rich(part.text))
    }
  }
  function bind() {
    $('padRender').onclick=()=>{
      manual=true
      mode(!preview)
      if (!preview) $('padText').focus()
    }
    $('padAttach').onclick=attempt(async()=>{
      const key=book
      const {files}=await LT.ai.request('padPick',{})
      if (key===book) upload(files)
      else for (const f of files||[]) local('release',f)
    })
    const view=$('padView')
    view.addEventListener('paste',e=>{
      const files=e.clipboardData?.files
      if (files?.length) {e.preventDefault();upload(files)}
    })
    view.addEventListener('dragover',e=>{
      if (e.dataTransfer.types.includes('Files')) {
        e.preventDefault()
        view.classList.add('dropping')
      }
    })
    view.addEventListener('dragleave',e=>{if(!view.contains(e.relatedTarget)) view.classList.remove('dropping')})
    view.addEventListener('drop',e=>{
      view.classList.remove('dropping')
      if (e.dataTransfer.files.length) {e.preventDefault(); upload(e.dataTransfer.files)}
    })
    $('padRich').tabIndex=0
    window.addEventListener('pagehide',reset)
  }
  async function settings(body) {
    const box=el('section','padStorage')
    body.append(box)
    async function paint(options={}) {
      const cfg=await LT.ai.request('scratchpad',{op:'fileSettings',...options})
      const cache=await local('cache',{clear:!!options.clear})
      const summary=el('strong','',t('Local attachments','本机附件')+' · '+padBytes(cfg.stats.used)+' / '+cfg.totalMiB+' MiB')
      const fields=el('div'), entries={}
      for (const [key,title,max] of [['singleMiB',t('File · MiB','单文件 · MiB'),200],
          ['totalMiB',t('Store · MiB','总容量 · MiB'),102400],['days',t('Keep unused · days','未引用保留天数'),365]]) {
        const label=el('label','',title)
        const input=entries[key]=el('input')
        Object.assign(input,{type:'number',min:1,max,value:cfg[key]})
        label.append(input)
        fields.append(label)
      }
      const apply=button('check',t('Apply','应用'),async()=>{
        const limits={}
        for (const [key,input] of Object.entries(entries)) {
          if (!input.reportValidity() || !input.value) return
          limits[key]=Number(input.value)
        }
        if (limits.singleMiB>limits.totalMiB) return notify(t('Increase storage first','总容量不能小于单文件限制'))
        await paint({limits})
      },true)
      fields.append(apply)
      box.replaceChildren(summary,fields,el('small','',t('Set limits on the primary Mac. History is protected.','请在主设备设置。清理不会删除历史版本引用的文件。')),
        button('del',t('Clean unused (>1h)','清理闲置超过 1 小时的未引用文件')+' · '+padBytes(cfg.stats.unlinked),()=>paint({clean:true}),true),
        button('del',t('Clear cache','清空缓存')+' · '+padBytes(cache.bytes)+' / 200 MiB',()=>paint({clear:true}),true))
    }
    await paint()
  }
  return {draw,language,reset,settings,bind}
}
