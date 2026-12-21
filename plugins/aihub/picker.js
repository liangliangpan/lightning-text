'use strict'

// The hidden form values keep one validation path for clicks, restoration
// and external updates. Only the custom triggers are reachable from the UI.
const picker = (() => {
  let key = '', scope = '', signature = '', active = -1, rows = [], sources = [], host, list, nav, search
  const shortName = p => p.id === 'dsh' ? 'DSH' : p.name
  const name = (p,id) => p.modelLabels?.[id] || id
  function close(focus=false) {
    if (!key) return
    const trigger = $(key).parentElement
    trigger.setAttribute('aria-expanded','false')
    host.hidden = true
    key = ''
    if (focus) trigger.focus()
  }
  function sync(provider,locked,choices) {
    sources = choices
    const trigger = $('modelChoice')
    const disabled = locked || !provider || !sources.length || (!!current && $('model').disabled)
    trigger.classList.toggle('locked',disabled)
    trigger.setAttribute('aria-disabled',String(disabled))
    trigger.tabIndex = disabled ? -1 : 0
    const label = trigger.querySelector('span')
    const id = provider?.id || selected.provider || ''
    const model = selected.model || provider?.preferredModel || ''
    const title = provider ? name(provider,model) || t('Default','默认') : word('model')
    const text = id ? '('+(provider ? shortName(provider) : id)+') '+title : word('model')
    if (label.textContent !== text) label.textContent = text
    const prior = trigger.querySelector('svg')
    if (prior?.dataset.harness !== id) {
      prior?.remove()
      trigger.prepend(harnessIcon(id))
    }
    if (provider && !sources.length) trigger.title = text+t(' · Hidden in Harness preferences',' · 已在「Harness 设置」中隐藏')
    else if (!disabled) trigger.title = text
    trigger.setAttribute('aria-label',text)
    if (!key) return
    if ($(key).parentElement.classList.contains('locked')) close()
    else if (key==='model' && !sources.some(p=>p.id===scope)) scope = id
    if (key && signature!==optionsKey()) draw()
  }
  function move(index) {
    list.children[active]?.classList.remove('highlight')
    active = index
    const row = list.children[active]
    if (!row || !rows.length) { search.removeAttribute('aria-activedescendant'); return }
    row.classList.add('highlight')
    row.scrollIntoView({block:'nearest'})
    search.setAttribute('aria-activedescendant',row.id)
  }
  // A background stats refresh replaces provider objects. Leave keyboard
  // selection and scroll position intact when the catalog hasn't changed.
  function optionsKey() {
    if (key!=='model') return $(key).dataset.options+'|'+$(key).value
    return JSON.stringify([!!current,selected.provider,selected.model,scope,LT.locale,
      sources.map(p=>[p.id,p.name,p.preferredModel,p.models,p.modelLabels,harnessPrefs.preferred(p)])])
  }
  function chooseModel(providerID,id) {
    const p = sources.find(p=>p.id===providerID)
    if (!p) return
    if (loading || submitting || busy(current) || (current && current.provider!==p.id)) return
    if (id && !p.models?.includes(id)) return
    overrideDraftTarget('model')
    const changed = p.id !== selected.provider
    if (changed) Object.assign(selected,{provider:p.id,mode:undefined,leadAgent:undefined})
    if (changed || selected.model!==id || !id) harnessPrefs.pick(p,id)
    controls()
    saveOptions()
    $('prompt').focus()
  }
  function draw() {
    signature = optionsKey()
    const query = search.value.trim().toLowerCase()
    const models = key==='model'
    nav.hidden = !models || sources.length<2
    nav.replaceChildren()
    list.replaceChildren()
    rows = []
    active = -1
    let selectedRow = -1
    function add(glyph,label,chosen,run,detail='') {
      if (query && !(label+' '+detail).toLowerCase().includes(query)) return
      const row = el('button')
      row.id = 'pick-'+rows.length
      row.setAttribute('role','option')
      row.setAttribute('aria-selected',String(chosen))
      row.tabIndex = -1
      row.title = detail || label
      row.append(glyph,el('span','',label))
      if (chosen) { selectedRow=rows.length; row.append(icon('check')) }
      row.onpointermove = () => { if (active!==-1) move(-1) }
      row.onclick = () => { close(); run() }
      rows.push(row)
      list.append(row)
    }
    if (models) {
      for (const p of sources) {
        if (!nav.hidden) {
          const tab = el('button')
          tip(tab,p.name)
          tab.dataset.provider=p.id
          tab.append(harnessIcon(p.id),el('span','',shortName(p)))
          tab.setAttribute('aria-pressed',String(!query && p.id===scope))
          tab.onclick = () => { scope=p.id; search.value=''; draw(); search.focus() }
          nav.append(tab)
        }
        if (!query && scope!==p.id) continue
        const prefix = '('+shortName(p)+') '
        for (const id of ['',...new Set((p.models||[]).filter(Boolean))]) {
          const defaultID = (!current && !selected.leadAgent && harnessPrefs.preferred(p)) || p.preferredModel
          const title = id ? name(p,id) : t('Default','默认')+(defaultID ? ' · '+name(p,defaultID) : '')
          const picked = selected.provider===p.id && (selected.model||'')===id
          add(harnessIcon(p.id),prefix+title,picked,()=>chooseModel(p.id,id),p.name+' · '+title+(id && id!==title?' · '+id:''))
        }
      }
    } else {
      const select = $(key)
      for (const opt of select.options) {
        if (opt.disabled) continue
        const id = opt.value
        const glyph = key==='cwd' ? (id==='+'?'folderPlus':'folder') : key==='effort' ? 'bars':'shield'
        add(icon(glyph),opt.text,id===select.value,()=>{
          if (select.disabled || !opt.isConnected) return
          select.value=id
          select.dispatchEvent(new Event('change'))
        },key==='cwd' && id!=='+' ? id : '')
      }
    }
    if (!rows.length) list.append(el('p','emptyChoices',t('No matches','没有匹配项')))
    move(rows.length ? Math.max(0,selectedRow) : -1)
  }
  function open(id) {
    const anchor = $(id).parentElement
    const same = key===id
    close()
    closeMenu()
    if (same) return
    if (anchor.classList.contains('locked')) { if (anchor.title) notify(anchor.title); return }
    key = id
    scope = selected.provider
    anchor.setAttribute('aria-expanded','true')
    host.classList.toggle('models',key==='model')
    search.value=''
    search.placeholder = key==='model' ? t('Search all models and harnesses','搜索模型或智能体') : t('Search','搜索')+' · '+word(key)
    list.setAttribute('aria-label',word(key))
    $('pickerSearch').hidden = key!=='model' && $(id).options.length<7
    host.hidden = false
    const r = anchor.getBoundingClientRect()
    const above = r.top>=innerHeight-r.bottom
    host.style.maxHeight = Math.max(90,(above?r.top:innerHeight-r.bottom)-16)+'px'
    host.style.bottom = above ? innerHeight-r.top+6+'px' : 'auto'
    host.style.top = above ? 'auto' : r.bottom+6+'px'
    draw()
    host.style.left = Math.max(6,Math.min(r.left,innerWidth-host.offsetWidth-6))+'px'
    if ($('pickerSearch').hidden) list.focus()
    else search.focus()
  }
  function keydown(e) {
    if (!key) return false
    if (e.key==='Tab') { close(true); return true }
    if (e.key==='Escape') {
      if (search.value) { search.value=''; draw() } else close(true)
    } else if (e.key==='Enter') {
      if (!e.repeat) (rows[active] || rows[0])?.click()
    } else if (e.key==='ArrowDown' || e.key==='ArrowUp') {
      if (rows.length) move(active<0 ? (e.key==='ArrowDown'?0:rows.length-1) : (active+(e.key==='ArrowDown'?1:rows.length-1)+rows.length)%rows.length)
    } else if (!nav.hidden && !search.value && ['ArrowRight','ArrowLeft'].includes(e.key)) {
      const tabs = [...nav.children]
      const index=tabs.findIndex(tab=>tab.dataset.provider===scope)
      tabs[(index+(e.key==='ArrowRight'?1:tabs.length-1))%tabs.length]?.click()
    } else return true
    e.preventDefault()
    return true
  }
  function bind() {
    host=$('picker'); list=$('choiceList'); nav=$('harnesses'); search=$('filterChoices')
    list.tabIndex=-1
    search.oninput=draw
    search.setAttribute('aria-controls','choiceList')
    search.setAttribute('role','combobox')
    search.setAttribute('aria-expanded','true')
    $('pickerSearch').prepend(icon('search'))
    for (const id of ['model','cwd','effort','mode']) {
      const trigger=$(id).parentElement
      trigger.setAttribute('aria-haspopup','listbox')
      trigger.setAttribute('aria-expanded','false')
      trigger.setAttribute('aria-controls','choiceList')
      trigger.onclick=()=>open(id)
      trigger.onkeydown = e => {
        if (['Enter',' ','ArrowDown','ArrowUp'].includes(e.key)) {
          e.preventDefault()
          e.stopPropagation()
          open(id)
        }
      }
    }
    window.addEventListener('blur',()=>close())
  }
  return {bind,sync,close,keydown}
})()
