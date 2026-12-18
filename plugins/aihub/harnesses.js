'use strict'

// The desktop stores preferences per host and harness. The composer keeps
// separate intent for model and effort while a delayed catalog is arriving.
const harnessPrefs = (() => {
  let saved, draft, revision, shape, saving = false
  const dialog = () => $('harnessDialog')
  const own = (map,id) => map && Object.hasOwn(map,id) ? map[id] : undefined
  const modelName = (p,m) => own(p.modelLabels,m) || m
  const factory = () => ({hidden:false,model:'',byModel:{}})
  const standard = () => t('Harness default','跟随 Harness')
  const modelKey = (p,id) => id || p.preferredModel || ''
  const levels = (p,m) => own(p.modelEfforts,modelKey(p,m)) || p.efforts || []
  function reset() {
    saved={revision:0,items:{}}
    draft = null
    saving = false
    shape = ''
    probes.clear()
  }
  function receive(value) {
    if (value && value.revision >= saved.revision) saved=value
  }
  const prefs = p => own(saved.items,p.id)
  const displayed = p => !prefs(p)?.hidden
  function preferred(p) {
    const id=prefs(p)?.model
    return id && p.models?.includes(id) ? id : ''
  }
  function apply(p) {
    if (!p || current || selected.leadAgent || submitting) return
    if (selected.autoModel!==false) selected.model=preferred(p)
    if (selected.autoEffort!==false) {
      const m=selected.model || ''
      const wanted=own(prefs(p)?.byModel,m)?.effort
      selected.effort=wanted && levels(p,m).includes(wanted) ? wanted : ''
    }
  }
  function pick(p,id) {
    if (!current) {
      selected.autoModel = !id
      selected.autoEffort = true
    }
    selected.model=id
    selected.effort=''
    apply(p)
  }
  function fresh() {
    Object.assign(selected,{model:'',effort:'',autoModel:true,autoEffort:true})
  }

  // Only inspect other models on demand for an agent known to expose controls.
  const probes=new Set()
  function probe(p,model) {
    if (!model || isRemoteHost() || !visible || p.discovering || p.signingIn || !p.models?.includes(model)) return
    if (p.id==='qoder') return loadEfforts(p,model)
    if (!p.modelControls || own(p.modelControls,model) || !['dsh','dsh-desktop','antigravity'].includes(p.id)) return
    const key=JSON.stringify([pageHost,p.id,model])
    if (probes.has(key)) return
    probes.add(key)
    api('stats',{controlProvider:p.id,controlModel:model}).then(r=>{
      if (r.deferred) probes.delete(key)
    }).catch(()=>probes.delete(key))
  }
  function field(root,key,label) {
    const wrap=el('label','harnessField')
    wrap.append(el('span','',label))
    root.append(wrap)
    const select=el('select')
    select.dataset.key=key
    wrap.append(select)
    return select
  }
  function options(node,values,current,change,empty) {
    node.replaceChildren(new Option(empty||standard(),''))
    for (const [key,name] of values) node.add(new Option(name,key))
    const missing = current && !values.some(([key])=>key===current)
    if (missing) {
      const stale=new Option(current+t(' · Unavailable',' · 不可用'),current)
      stale.disabled=true
      node.add(stale)
    }
    node.value=current||''
    node.title=node.selectedOptions[0]?.text||''
    node.disabled=!values.length && !missing
    node.onchange=()=>{
      node.title=node.selectedOptions[0]?.text||''
      change(node.value)
    }
  }
  function number(root,key,label,cfg,min=1,max=2147483647) {
    const input=el('input')
    input.type='number'
    input.dataset.key=key
    input.min=min
    input.max=max
    input.step=1
    input.placeholder=standard()
    input.value=cfg[key]??''
    input.oninput=()=>{
      if (input.value==='') delete cfg[key]
      else cfg[key]=input.valueAsNumber
    }
    field(root,key,label).replaceWith(input)
    return input
  }
  function validThreshold(value) {
    if (/^\d+%$/.test(value)) return parseInt(value)>0 && parseInt(value)<=100
    if (!/^(?:\d+|\d+(?:\.\d{1,3})?K|\d+(?:\.\d{1,6})?M)$/.test(value)) return false
    const n=parseFloat(value)*(value.endsWith('M')?1e6:value.endsWith('K')?1e3:1)
    return n>=1 && n<=2147483647
  }
  function startupFields(fields,p,m,cfg,controls) {
    const context=t('Context window','上下文窗口')
    const note=(en,cn)=>fields.append(el('small','',t(en,cn)))
    const dsh=p.id==='dsh' || p.id==='dsh-desktop'
    if (!controls?.context && cfg.context==null) {
      if (dsh && (p.windowModels?.includes(m) || cfg.windowTokens!=null)) {
        number(fields,'windowTokens',context+t(' · tokens',' · Token 数'),cfg,1024)
      } else if (p.id==='qoder') {
        options(field(fields,'windowTokens',context),[['200000','200K'],['400000','400K'],['1000000','1M']],
          String(cfg.windowTokens??''),v=>{
            if (v) cfg.windowTokens=Number(v)
            else delete cfg.windowTokens
          })
        note('Available sizes depend on your model and plan. Leave blank if unsure.',
          '可用窗口取决于模型和套餐。若不确定，请跟随 Harness。')
      }
    }
    if (dsh) {
      if (!controls?.compact && cfg.compact==null) {
        options(field(fields,'autoCompact',t('Auto-compaction','自动压缩')),
          [['true',t('On','开启')],['false',t('Off','关闭')]],String(cfg.autoCompact??''),v=>{
            if (v) cfg.autoCompact=v==='true'
            else delete cfg.autoCompact
          })
      }
      const ratio=number(fields,'compactPercent',t('Compact at · %','压缩阈值 · %'),cfg,17,99)
      ratio.placeholder=t('Default · 17–99','跟随默认 · 17–99')
      const sync=()=>{
        ratio.disabled=cfg.autoCompact===false || cfg.compact===false
        if (ratio.disabled) {
          delete cfg.compactPercent
          ratio.value=''
        }
      }
      fields.addEventListener('change',sync)
      sync()
      note('DSH may compact early to reserve output space. A smaller window or higher threshold can limit output and summary length.',
        'DSH 可能为预留输出空间提前压缩。调小窗口或提高阈值可能缩短输出和摘要长度。')
    } else if (p.id==='antigravity') {
      const input=el('input')
      input.dataset.key='compactAt'
      input.maxLength=16
      input.placeholder='80% · 400000 · 800K · 0.5M'
      input.value=cfg.compactAt||''
      input.oninput=()=>{
        const value=input.value.trim().toUpperCase()
        if (value) cfg.compactAt=value
        else delete cfg.compactAt
      }
      field(fields,'compactAt',t('Auto-compaction threshold','自动压缩阈值')).replaceWith(input)
      note('Requires agy 1.5.32 or later. Use a percentage or token count within the model window.',
        '需要 agy 1.5.32 或更高版本。可填百分比或 Token 数，请勿超过模型窗口。')
    }
  }
  function extra(root,p,m,cfg) {
    if (!m || isRemoteHost() || !p.models?.includes(m)) return
    const codex=p.id==='codex'
    const controls=own(p.modelControls,m)
    if (!codex && !controls?.context && !controls?.compact && !['dsh','dsh-desktop','qoder','antigravity'].includes(p.id)) return
    const more=el('details','modelLimits')
    const summary=el('summary','',t('Context & compaction','上下文与压缩'))
    const fields=el('section','harnessFields')
    const context=t('Context window','上下文窗口')
    if (codex) {
      number(fields,'context',context+t(' · tokens',' · Token 数'),cfg)
      number(fields,'compact',t('Auto-compact at · tokens','自动压缩阈值 · Token 数'),cfg)
      fields.append(el('small','',t('Stay within the model’s supported window. A blank threshold uses Codex defaults.',
        '请勿超过模型支持的窗口。阈值留空时，沿用 Codex 的自动压缩策略。')))
    } else {
      for (const key of ['context','compact']) {
        const option=controls?.[key]
        if (!option) continue
        // A later ACP probe may advertise a native option after a startup
        // override was saved. Keep it visible until the user clears it.
        if (key==='context' && cfg.windowTokens!=null || key==='compact' && cfg.autoCompact!=null) continue
        const values=option.boolean ? [['true',t('On','开启')],['false',t('Off','关闭')]] :
          option.options.map(o=>[o.value,o.name||o.value])
        options(field(fields,key,key==='context'?context:t('Auto-compaction','自动压缩')),values,
          cfg[key]==null?'':String(cfg[key]),v=>{
            if (!v) delete cfg[key]
            else cfg[key]=option.boolean ? v==='true' : v
          })
      }
      startupFields(fields,p,m,cfg,{
        context:cfg.windowTokens==null && controls?.context,
        compact:cfg.autoCompact==null && controls?.compact
      })
    }
    more.append(summary,fields)
    more.open=Object.keys(cfg).some(k=>k!=='effort')
    root.append(more)
  }
  function card(p) {
    const pref=own(draft,p.id) || factory()
    if (!own(draft,p.id)) Object.defineProperty(draft,p.id,{value:pref,enumerable:true,configurable:true})
    const row=el('section','harnessCard')
    row.dataset.provider=p.id
    const header=el('section','harnessTitle')
    const toggle=el('input','harnessSwitch')
    toggle.type='checkbox'
    toggle.setAttribute('role','switch')
    toggle.checked=!pref.hidden
    const toggleLabel=t('Show in sidebar and picker','在侧栏和选择器中显示')
    tip(toggle,p.name+' · '+toggleLabel)
    toggle.onchange=()=>{pref.hidden=!toggle.checked}
    const show=el('label','',toggleLabel)
    show.append(toggle)
    header.append(harnessIcon(p.id),el('strong','',p.name),show)
    const fields=el('section','harnessFields')
    const model=field(fields,'model',t('Default model','默认模型'))
    const effort=field(fields,'effort',t('Reasoning effort','思考强度'))
    const details=el('section')
    row.append(header,fields,details)
    function renderModel() {
      const m=pref.model
      const cfg=own(pref.byModel,m)||{}
      if (!own(pref.byModel,m)) Object.defineProperty(pref.byModel,m,{value:cfg,enumerable:true,configurable:true})
      const loading=t('Loading…','加载中…')
      probe(p,m)
      const opts=levels(p,m)
      const notOffered=p.discovering ? loading : t('Not offered','未提供')
      options(effort,opts.map(v=>[v,v]),cfg.effort,v=>{
        if (v) cfg.effort=v
        else delete cfg.effort
      },opts.length ? '' : notOffered)
      details.replaceChildren()
      extra(details,p,m,cfg)
    }
    options(model,(p.models||[]).filter(Boolean).map(m=>[m,modelName(p,m)]),pref.model,v=>{
      pref.model=v
      renderModel()
    },p.models?.length ? standard()+(p.preferredModel?' · '+modelName(p,p.preferredModel):'') :
      p.discovering ? t('Loading…','加载中…') : t('No models reported','未返回模型'))
    renderModel()
    return row
  }
  function render(force=false) {
    if (!draft || !dialog().open || saving) return
    const signature=JSON.stringify([LT.locale,providers.map(p=>[p.id,p.name,p.models,p.modelLabels,p.modelEfforts,p.efforts,p.modelControls,p.windowModels,p.preferredModel,p.discovering])])
    if (!force && shape===signature) return
    shape=signature
    const list=$('harnessList'), focused=document.activeElement
    const open=new Set([...list.querySelectorAll('details[open]')].map(d=>d.closest('.harnessCard').dataset.provider))
    const provider=focused.closest('.harnessCard')?.dataset.provider
    const scroll=list.scrollTop
    const rows=providers.map(card)
    list.replaceChildren(...rows)
    if (!rows.length) list.append(el('p','note',t('No harnesses detected on this host.','此 Host 未检测到 Harness。')))
    for (const row of rows) {
      const more=row.querySelector('details')
      if (more && open.has(row.dataset.provider)) more.open=true
      if (provider===row.dataset.provider) {
        const key=focused.dataset.key
        const target=key ? [...row.querySelectorAll('[data-key]')].find(n=>n.dataset.key===key) : row.querySelector('.harnessSwitch')
        target?.focus({preventScroll:true})
      }
    }
    list.scrollTop=scroll
  }
  function language() {
    const title=t('Harness preferences','Harness 设置')
    tip($('harnessConfig'),title)
    tip($('harnessRefresh'),isRemoteHost() ? t('Refresh host harnesses','刷新当前主机的 Harness') :
      t('Rescan installed harnesses','重新检测本机已安装的 Harness'))
    $('harnessTitle').textContent=title
    $('harnessHelp').textContent=t('Choose a model to set its defaults. Changes apply to new chats on this host.',
      '选择模型后可分别设置默认值，保存后用于当前 Host 的新对话。')
    $('harnessRestore').textContent=t('Restore defaults','恢复默认')
    $('harnessCancel').textContent=word('cancel')
    $('harnessSave').textContent=t('Save','保存')
    render()
  }
  function edit(restore=false) {
    draft=restore?{}:JSON.parse(JSON.stringify(saved.items))
    revision=saved.revision
    $('harnessError').hidden=true
    $('harnessStatus').hidden=true
    $('harnessHost').textContent=$('activeHost').innerText.trim()
    if (!dialog().open) dialog().showModal()
    render(true)
    $('harnessList').scrollTop=0
  }
  async function rescan() {
    const button=$('harnessRefresh'), status=$('harnessStatus'), error=$('harnessError')
    if (saving || button.disabled || !draft) return
    const editing=draft, before=new Set(providers.map(p=>p.id))
    probes.clear()
    button.setAttribute('aria-busy','true')
    error.hidden=true
    status.hidden=false
    status.textContent=t('Checking installed harnesses…','正在检测已安装的 Harness…')
    try {
      const result=await refreshStats(true)
      if (draft!==editing) return
      if (!result) throw Error('AI_HOST_OFFLINE')
      if (!isRemoteHost() && !result.rescanned) {
        status.textContent=t('An older AI Hub service is running. Restart it to enable a full rescan.',
          '正在运行旧版 AI Hub 后台，重启后台后可完整检测。')
        return
      }
      const added=providers.filter(p=>!before.has(p.id)).map(p=>p.name)
      const count=providers.length
      status.textContent=added.length ? t('Newly detected · ','新检测到 · ')+added.join(t(', ','、')) :
        t('Detected '+count+(count===1?' harness':' harnesses'),'已检测到 '+count+' 个 Harness')
    } catch (e) {
      if (draft!==editing) return
      status.hidden=true
      error.textContent=word(e.message)
      error.hidden=false
    } finally {
      button.removeAttribute('aria-busy')
    }
  }
  async function savePrefs() {
    if (saving || !draft) return
    const error=$('harnessError')
    error.hidden=true
    const items=JSON.parse(JSON.stringify(draft))
    for (const [id,item] of Object.entries(items)) {
      for (const [m,cfg] of Object.entries(item.byModel)) {
        if (!Object.keys(cfg).length) delete item.byModel[m]
        if (cfg.compactAt && !validThreshold(cfg.compactAt)) {
          error.textContent=m+' · '+t('Enter 1–100% or a token count such as 400000, 800K or 0.5M.',
            '请输入 1–100% 或 Token 数，例如 400000、800K、0.5M。')
          error.hidden=false
          return
        }
        if (id==='codex' && cfg.context && cfg.compact>cfg.context) {
          error.textContent=m+' · '+t('The compaction threshold exceeds the context window.','压缩阈值不能超过上下文窗口。')
          error.hidden=false
          return
        }
      }
      if (!item.hidden && !item.model && !Object.keys(item.byModel).length) delete items[id]
    }
    for (const input of dialog().querySelectorAll('input:invalid')) {
      input.closest('details').open=true
      input.reportValidity()
      return
    }
    const epoch=hostEpoch
    saving=dialog().inert=true
    try {
      const value=await api('harnessSettings',{revision,items})
      receive(value)
      dialog().close()
      renderStats()
      controls()
      if (!current) remember()
    } catch(e) {
      if (epoch!==hostEpoch) return
      error.textContent=e.message==='AI_DEFAULTS_CHANGED' ? t('Settings changed in another window. Reopen to review.',
        '其他窗口已更新设置，请重新打开后查看。') : word(e.message)
      error.hidden=false
    } finally {
      saving=dialog().inert=false
    }
  }
  function bind() {
    reset()
    $('harnessConfig').onclick=()=>edit()
    $('harnessRefresh').onclick=rescan
    $('harnessRestore').onclick=()=>edit(true)
    $('harnessClose').onclick=$('harnessCancel').onclick=()=>dialog().close()
    $('harnessSave').onclick=attempt(savePrefs)
    dialog().oncancel=e=>{if (saving) e.preventDefault()}
    dialog().onclose=()=>{
      if (dialog().open) return
      draft=null
      probes.clear()
      $('harnessList').replaceChildren()
    }
  }
  return {bind,language,render,receive,displayed,reset,preferred,apply,pick,fresh}
})()
