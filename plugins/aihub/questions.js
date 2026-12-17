'use strict'

// Main chats and delegated agents use the same controls. Fields and labels
// are untrusted agent text. Never evaluate markup or use agent keys as DOM ids.
function questionCard(panel,id,request,onSent) {
  const prompt = request?.kind==='question' ? request : null
  const prior = panel.querySelector('.questionForm')
  panel.classList.toggle('asking',!!prompt)
  if (prompt && prior?.dataset.request===prompt.id && prior.lang===LT.locale) {
    panel.hidden = false
    return true
  }
  const saved = prompt && prior?.dataset.request===prompt.id ? prior.values() : []
  panel.replaceChildren()
  if (!prompt) return false
  panel.hidden = false
  const form = el('form','questionForm')
  form.lang = LT.locale
  form.dataset.request = prompt.id
  form.autocomplete = 'off'
  const header = el('div','questionHeader')
  const source = el('strong','',prompt.source)
  source.title = prompt.source
  header.append(icon('question'),source,el('span','',prompt.blocking ?
    t('Waiting for your reply','等待你回答') : t('Question','有新问题')))
  const body = el('div','questionBody')
  if (prompt.text) body.append(el('p','questionMessage',prompt.text))
  const readers = []
  const actions = el('div','questionActions')
  const count = el('span')
  let sending = false
  for (const [i,field] of prompt.fields.entries()) {
    const previous = saved[i] || []
    const box = el('fieldset')
    const multiple = field.type==='array', codex = field.type==='codex'
    const choices = field.type==='boolean' ? [
      {value:'true',label:t('Yes','是')},{value:'false',label:t('No','否')}
    ] : field.options
    const legend = el('legend','',field.title || field.text)
    if (multiple) legend.append(el('small','',t('Select all that apply','可多选')))
    if (!field.required) legend.append(el('small','',t('Optional','选填')))
    box.append(legend)
    let description = field.text
    // Qoder repeats option labels and descriptions in the question.
    const lines = description.split('\n')
    const details = lines.slice(-choices.length)
    const inline = choices.length && lines.length>choices.length &&
      choices.every((c,n)=>details[n].startsWith(c.label+': '))
    if (inline) description = lines.slice(0,-choices.length).join('\n')
    if (description && field.title && field.title!==description) box.append(el('p','',description))
    const options = []
    const name = 'q-'+i
    for (const [n,choice] of choices.entries()) {
      const row = el('label','answerChoice')
      const input = el('input')
      input.type = multiple ? 'checkbox' : 'radio'
      input.name = name
      input.value = choice.value
      input.checked = codex ? previous[0]===choice.value : previous.includes(choice.value)
      options.push(input)
      const label = el('span','',choice.label)
      const detail = inline ? details[n].slice(choice.label.length+2) : choice.detail
      if (detail) label.append(el('small','',detail))
      row.append(input, label)
      box.append(row)
    }
    if (choices.length && !multiple && (codex || !field.required)) {
      const clear = el('button','clearChoice',codex ? t('Write my own answer','自行填写') : t('Clear','清除'))
      clear.type = 'button'
      clear.onclick = () => {
        for (const option of options) option.checked=false
        text?.focus()
        update()
      }
      box.append(clear)
    }
    let text
    if (codex || !choices.length) {
      const number = ['number','integer'].includes(field.type)
      text = el(field.secret || number || field.format==='email' ? 'input':'textarea','answerText')
      if (text.tagName==='INPUT') {
        text.type = field.secret ? 'password' : number ? 'number' : 'email'
        if (number) {
          text.step = field.type==='integer' ? '1':'any'
          if (field.minimum!=null) text.min=field.minimum
          if (field.maximum!=null) text.max=field.maximum
        }
      } else text.rows = choices.length ? 1 : 2
      text.autocomplete = 'off'
      text.spellcheck = false
      text.maxLength = 65536
      text.placeholder = choices.length ? t('Custom answer or extra context','自定义答案或补充说明') :
        t('Your answer','填写答案')
      text.setAttribute('aria-label',field.title || field.text)
      text.value = previous[codex?1:0] || ''
      box.append(text)
    }
    const validation = el('small','answerError')
    box.append(validation)
    body.append(box)
    readers.push(() => {
      const selected = options.filter(o=>o.checked).map(o=>o.value)
      const value = text?.value || ''
      const filled = value.trim().length>0
      const size = Array.from(value).length
      let error=''
      if (multiple && (selected.length || field.required)) {
        if (selected.length < (field.minItems ?? 1)) error=t('Select at least ','至少选择 ')+(field.minItems ?? 1)
        if (selected.length > field.maxItems) error=t('Select at most ','最多选择 ')+field.maxItems
      } else if (text && filled) {
        if (!text.validity.valid) error = text.validationMessage
        else if (size<field.minLength) error=t('Minimum length ','最少字符数 ')+field.minLength
        else if (size>field.maxLength) error=t('Maximum length ','最多字符数 ')+field.maxLength
      }
      validation.textContent = error
      const valid = !error && (!field.required || filled || selected.length>0 || (multiple && field.minItems===0))
      const values = codex ? [selected[0]||'',value] : filled ? [value] : selected
      return {values,valid:!!valid}
    })
  }
  form.values = () => readers.map(read=>read().values)
  const submit = el('button','submitAnswer',t('Submit','提交回答'))
  submit.type = 'submit'
  actions.append(count)
  for (const decision of prompt.form ? ['cancel','decline'] : ['cancel']) {
    const label = decision==='decline' ? t('Decline','拒绝') : prompt.form ? word('cancel') : t('Skip','跳过')
    const option = el('button','',label)
    option.type = 'button'
    option.onclick = attempt(()=>respond(decision))
    actions.append(option)
  }
  actions.append(submit)
  function update() {
    const complete = readers.filter(read=>read().valid).length
    count.textContent = readers.length>1 ? complete+' / '+readers.length : ''
    submit.disabled = sending || complete!==readers.length
  }
  async function respond(decision) {
    if (sending || !form.isConnected) return
    update()
    if (decision==='accept' && submit.disabled) return
    sending = true
    form.inert = true
    try {
      const result = await api('answer',{id,requestId:prompt.id,decision,values:decision==='accept' ? form.values() : undefined})
      if (form.isConnected) onSent(result)
    } catch (error) {
      if (error.message==='AI_PERMISSION_EXPIRED' && form.isConnected) onSent({})
      throw error
    } finally {
      sending = false
      form.inert = false
      update()
    }
  }
  form.oninput = update
  form.onsubmit = e => {
    e.preventDefault()
    attempt(respond)('accept')
  }
  form.onkeydown = e => {
    if (e.key!=='Enter' || inComposition(e)) return
    if (e.metaKey) {
      e.preventDefault()
      if (!e.repeat) submit.click()
    } else if (e.target.tagName==='INPUT') e.preventDefault()
  }
  form.append(header,body,actions)
  panel.append(form)
  update()
  return true
}
