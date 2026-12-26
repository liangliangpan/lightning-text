// Installed in AI Hub and private Markdown and Mermaid previews only. No work
// for ordinary text until the first graphic, no diagram markup in the page.
(() => {
  const blocks = new WeakMap()
  const cache = new Map()
  let cacheSize = 0, loaded = false, serial = Promise.resolve(), media, observer, dark
  const isHub = location.protocol === 'slplugin:'
  const isDark = () => isHub ? document.documentElement.classList.contains('dark') : media.matches
  const chinese = () => (document.documentElement.lang || navigator.language).startsWith('zh')

  function svgEnd(text, start=0) {
    const tags = /<!--[\s\S]*?-->|<!\[CDATA\[[\s\S]*?\]\]>|<\/?svg(?=[\s/>])(?:[^>"']|"[^"]*"|'[^']*')*>/gi
    tags.lastIndex = start
    let depth=0, tag
    while ((tag=tags.exec(text))) {
      if (tag[0][1]==='!') continue
      if (tag[0][1]==='/') depth--
      else if (!tag[0].endsWith('/>')) depth++
      if (depth===0) return tags.lastIndex
    }
    return -1
  }

  // Keep raw SVG out of the Markdown HTML parser. A fenced example or a
  // backtick span takes precedence over these extensions in its own token.
  function install(marked) {
    const escape = s => s.replaceAll('&','&amp;').replaceAll('<','&lt;').replaceAll('>','&gt;')
    marked.use({extensions:['block','inline'].map(level=>({
      name:'ltSvg'+level, level,
      start(src) { return src.search(level==='block' ? /\n {0,3}<svg(?=[\s>])/i : /<svg(?=[\s>])/i) },
      tokenizer(src) {
        if (!/^ {0,3}<svg(?=[\s>])/i.test(src)) return
        const end=svgEnd(src)
        if (end>0) return {type:'ltSvg'+level,raw:src.slice(0,end)}
      },
      renderer(token) {
        const code='<code class="lt-raw-svg">'+escape(token.raw)+'</code>'
        return level==='block' ? '<pre>'+code+'</pre>\n' : code
      }
    }))})
  }

  function updateTheme() {
    if (dark===isDark()) return
    dark=isDark()
    for (const frame of document.querySelectorAll('.lt-graphic')) {
      const item=blocks.get(frame)
      if (item?.kind==='mermaid') observer.observe(frame)
    }
  }
  function setup() {
    media=matchMedia('(prefers-color-scheme: dark)')
    dark=isDark()
    media.addEventListener('change', updateTheme)
    if (isHub) new MutationObserver(updateTheme).observe(document.documentElement,{attributes:true,attributeFilter:['class']})
    observer=new IntersectionObserver(entries=>{
      for (const entry of entries) if (entry.isIntersecting) {
        observer.unobserve(entry.target)
        draw(entry.target)
      }
    }, {rootMargin:'400px'})
    const style=document.createElement('style')
    style.textContent=`
      .lt-graphic {display:block;position:relative;max-width:100%;margin:12px 0;
        border-radius:10px;box-shadow:inset 0 0 0 1px var(--line,var(--borderColor-default,#8884));overflow:auto}
      .code>.lt-graphic {margin:0;box-shadow:none;border-radius:0}
      .lt-graphic>img {display:block;box-sizing:border-box;max-width:100%;height:auto;margin:auto;padding:16px;
        background:transparent;cursor:zoom-in}
      .lt-graphic>img.lt-natural {max-width:none;cursor:zoom-out}
      body.lt-diagram-preview {margin:0;display:flex;flex-direction:column;min-height:100vh}
      .lt-diagram-preview>.lt-graphic {margin:auto 0;max-height:100vh;border-radius:0;box-shadow:none}
      .lt-diagram-preview>.lt-graphic>img:not(.lt-natural) {max-height:100vh;object-fit:contain}
      .lt-graphic.lt-svg {background:#fff}
      .lt-graphic.lt-source {background:transparent}
      .lt-graphic>pre {margin:0!important;padding:14px 46px 14px 14px;white-space:pre;overflow:auto}
      .lt-graphic>button {position:absolute;top:6px;right:6px;display:grid;place-items:center;
        cursor:pointer;width:30px;height:25px;border-radius:6px;color:var(--sub,var(--fgColor-muted,#555));
        background:var(--field,var(--bgColor-muted,#f4f6f8));border:1px solid var(--line,var(--borderColor-default,#ddd));
        font:600 11px ui-monospace,monospace;padding:0;opacity:0;transition:opacity .12s}
      .lt-graphic:is(:hover,:focus-within,.lt-source)>button {opacity:1}
      .lt-graphic>[hidden] {display:none!important}
      .lt-inline-svg {max-width:100%;max-height:2em;vertical-align:middle}
    `
    document.head.append(style)
    globalThis.ltGraphicStyle=style
  }
  async function mermaid(source,night) {
    const key=(night?'d':'l')+source
    if (cache.has(key)) return cache.get(key)
    const svg=await window.webkit.messageHandlers.ltMermaid.postMessage({source,dark:night,load:!loaded})
    loaded=true
    if (!svg) throw Error()
    // Live preview replaces the body after edits. Reuse unchanged layouts.
    if (svg.length+source.length < 524288) {
      cache.set(key,svg)
      cacheSize+=key.length+svg.length
      while (cacheSize>1048576 || cache.size>24) {
        const first=cache.keys().next().value
        cacheSize-=first.length+cache.get(first).length
        cache.delete(first)
      }
    }
    return svg
  }
  async function image(source, label) {
    const svg=source.trim().replace(/^<\?xml[^>]*>\s*/i,'')
    const root=svg.match(/^<svg(?=[\s/>])[^>]*>/i)?.[0]
    if (!root) throw Error()
    const data=/\sxmlns\s*=/.test(root) ? svg : svg.replace(/^<svg/i,'<svg xmlns="http://www.w3.org/2000/svg"')
    const img=new Image()
    img.alt=label
    const url=URL.createObjectURL(new Blob([data],{type:'image/svg+xml;charset=utf-8'}))
    try {
      img.src=url
      await img.decode()
      if (!img.naturalWidth || !img.naturalHeight) throw Error()
    } finally { URL.revokeObjectURL(url) }
    // Percentage-sized diagrams need an intrinsic width for click-to-zoom.
    const width=root.match(/\bviewBox\s*=\s*["']\s*[-.\d]+[\s,]+[-.\d]+[\s,]+([.\d]+)/i)?.[1]
    if (+width>0 && !/\swidth\s*=\s*["'][.\d]+(?:px)?["']/.test(root)) img.width=Math.min(16384,Math.ceil(+width))
    return img
  }
  function draw(frame) {
    const item=blocks.get(frame)
    if (!item || !frame.isConnected) return
    const {kind,source,pre}=item
    const night=dark
    const render=async()=>{
      if (!frame.isConnected || (kind==='mermaid' && night!==dark)) return
      try {
        const svg=kind==='mermaid' ? await mermaid(source,night) : source
        const img=await image(svg,kind==='mermaid'?'Mermaid':'SVG')
        if (!frame.isConnected || (kind==='mermaid' && night!==dark)) return
        const follow=isHub && frame.closest('#feed') && bottom()
        if (item.inline) {
          img.className='lt-inline-svg'
          frame.replaceWith(img)
        } else {
          const button=document.createElement('button')
          button.type='button'
          img.onclick=()=>img.classList.toggle('lt-natural')
          function toggle(raw) {
            pre.hidden=!raw
            img.hidden=raw
            frame.classList.toggle('lt-source',raw)
            button.textContent=raw?'◇':'</>'
            button.title=raw ? (chinese()?'显示图形':'Show diagram') : (chinese()?'查看源码':'Show source')
            button.setAttribute('aria-label',button.title)
          }
          button.onclick=()=>toggle(pre.hidden)
          toggle(!!item.ready && !pre.hidden)
          item.ready=true
          frame.replaceChildren(img,pre,button)
        }
        if (follow) scrollLatest()
      } catch {
        // A malformed diagram must not hide the code or disrupt its Markdown.
        pre.hidden=false
        frame.classList.add('lt-source')
        frame.replaceChildren(pre)
      }
    }
    if (kind==='mermaid') serial=serial.then(render,render)
    else render()
  }
  function attach(pre,kind,source,inline=false) {
    if (source.length>(kind==='mermaid'?50000:1048576)) return
    if (kind!=='mermaid' && kind!=='svg') {
      if (kind && kind!=='xml' && kind!=='html') return
      if (!/^\s*(?:<\?xml[^>]*>\s*)?<svg[\s>]/i.test(source)) return
      kind='svg'
    }
    if (!source.trim()) return
    if (!observer) setup()
    const frame=document.createElement(inline?'span':'div')
    frame.className=inline?'lt-inline-svg':'lt-graphic lt-'+kind
    pre.replaceWith(frame)
    frame.append(pre)
    blocks.set(frame,{source,pre,kind,inline})
    observer.observe(frame)
  }
  function enhance(body) {
    for (const code of body.querySelectorAll('pre>code,code.lt-raw-svg')) {
      const raw=code.classList.contains('lt-raw-svg')
      const kind=raw?'svg':code.className.match(/(?:^|\s)language-(\S+)/i)?.[1].toLowerCase()
      if (kind && !['svg','mermaid','xml','html'].includes(kind)) continue
      const pre=code.parentElement.localName==='pre'
      attach(pre?code.parentElement:code,kind,code.textContent,!pre)
    }
  }
  globalThis.LTGraphics={install,enhance,attach,svgEnd}
})()
