'use strict'

// Host-scoped report, fetched on demand. Never combine different ledgers.
const tokenStats = (() => {
  const HARNESS_ORDER = ['codex', 'dsh', 'dsh-desktop', 'antigravity', 'opencode', 'claude']
  const UNSUPPORTED = ['qoder', 'pi']
  const inUse = id => providers.some(p => p.id === id)
  const visibleIds = map => HARNESS_ORDER.filter(id => map[id].total || inUse(id))
  const DIALOG_METRICS = ['total', 'input', 'output', 'cached', 'turns']
  const ZH_WEEKDAYS = ['周日', '周一', '周二', '周三', '周四', '周五', '周六']
  const EN_WEEKDAYS = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat']
  const EN_MONTHS = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec']

  function modelLabel({harness, model}) {
    if ((harness === 'dsh' || harness === 'dsh-desktop') && model?.startsWith('[')) {
      try {
        const pair = JSON.parse(model)
        if (Array.isArray(pair) && pair.length === 2 && pair.every(s=>typeof s === 'string' && s))
          return pair.join(' · ')
      } catch {}
    }
    return model
  }

  const state = {
    open: false,
    range: '7d',
    harness: '',
    tab: 'sessions',
    data: null,
    loading: false,
    error: null,
    request: 0,
    refreshSpin: false,
    dialogMetric: 'total',
    dialogTrigger: null,
  }

  const $id = id => document.getElementById(id)
  const l = (en, zh) => t(en, zh)
  const num = value => {
    const parsed = Number(value)
    return Number.isFinite(parsed) && parsed > 0 ? parsed : 0
  }

  const fmt = value => Math.round(num(value)).toLocaleString('en-US')
  const compact = value => {
    const amount = num(value)
    if (amount >= 1000000) return (amount / 1000000).toFixed(2).replace(/\.0+$/, '') + 'M'
    if (amount >= 1000) return (amount / 1000).toFixed(1).replace(/\.0+$/, '') + 'K'
    return String(Math.round(amount))
  }

  const reportDay = data => {
    const date = parseKey(data?.hostDay) || new Date()
    date.setHours(0, 0, 0, 0)
    return date
  }
  const addDays = (date, days) => new Date(date.getFullYear(), date.getMonth(), date.getDate() + days)
  const sameDay = (a, b) => a.getFullYear() === b.getFullYear() && a.getMonth() === b.getMonth() && a.getDate() === b.getDate()
  const pad2 = value => String(value).padStart(2, '0')
  const fmtDate = date => LT.locale === 'zh-Hans'
    ? `${date.getMonth() + 1}月${date.getDate()}日`
    : `${EN_MONTHS[date.getMonth()]} ${date.getDate()}`
  const fmtShort = date => `${date.getMonth() + 1}/${date.getDate()}`
  const weekday = date => (LT.locale === 'zh-Hans' ? ZH_WEEKDAYS : EN_WEEKDAYS)[date.getDay()]
  const parseKey = key => {
    const match = /^(\d{4})-(\d{2})-(\d{2})(?: (\d{2}))?$/.exec(String(key || ''))
    if (!match) return null
    const date = new Date(Number(match[1]), Number(match[2]) - 1, Number(match[3]), match[4] ? Number(match[4]) : 0)
    return Number.isNaN(date.getTime()) ? null : date
  }
  const niceCeil = value => {
    if (!(value > 0)) return 1
    const magnitude = Math.pow(10, Math.floor(Math.log10(value)))
    const normalized = value / magnitude
    const steps = [1, 1.2, 1.5, 2, 2.5, 3, 4, 5, 6, 8, 10]
    const step = steps.find(candidate => normalized <= candidate + 1e-9) || 10
    return step * magnitude
  }

  const harnessName = id => {
    switch (id) {
      case 'codex': return 'Codex'
      case 'dsh': return 'DeepSeek Harness'
      case 'dsh-desktop': return 'DSH Desktop'
      case 'qoder': return 'Qoder'
      case 'antigravity': return 'Antigravity'
      case 'opencode': return 'OpenCode'
      case 'claude': return 'Claude Code'
      case 'pi': return 'Pi'
      default: return String(id || '')
    }
  }
  const harnessIcon = id => {
    const symbol = id === 'dsh-desktop' ? 'dsh' : id
    if (!['codex', 'dsh', 'qoder', 'antigravity', 'opencode', 'claude', 'pi'].includes(symbol)) return icon('chip')
    const svg = icon(symbol)
    svg.dataset.harness = id
    return svg
  }
  const rangeLabel = key => {
    if (key === 'today') return l('Today', '今日')
    if (key === '7d') return l('Last 7 days', '近 7 天')
    if (key === '30d') return l('Last 30 days', '近 30 天')
    return l('All time', '全部记录')
  }
  const rangeText = (key, data) => {
    const today = reportDay(data)
    if (key === 'today') return `${fmtDate(today)} · ${l('Hourly', '按小时')}`
    if (key === '7d') return `${fmtDate(addDays(today, -6))} – ${fmtDate(today)}`
    if (key === '30d') return `${fmtDate(addDays(today, -29))} – ${fmtDate(today)}`
    const firstKey = data && Array.isArray(data.buckets) && data.buckets[0] ? data.buckets[0].key : ''
    const first = parseKey(firstKey)
    if (!first) return `${l('All time', '全部记录')} · ${l('Weekly', '按周汇总')}`
    return `${fmtDate(first)} – ${fmtDate(today)} · ${l('Weekly', '按周汇总')}`
  }
  const chartSub = key => {
    if (key === 'today') return l('Hourly', '按小时')
    if (key === '7d' || key === '30d') return l('Daily', '按天')
    return l('Weekly', '按周汇总')
  }
  const conversationsText = count => l(
    count === 1 ? '1 conversation' : `${fmt(count)} conversations`,
    `${fmt(count)} 个对话`,
  )
  const turnsText = count => l(
    count === 1 ? '1 turn' : `${fmt(count)} turns`,
    `${fmt(count)} 轮`,
  )

  const labels = () => ({
    title: l('Token statistics', 'Token 统计'),
    local: isRemoteHost() ? $('activeHost').querySelector('span').textContent : l('Local', '本机'),
    rangeLabel: l('Time range', '统计时间范围'),
    metricTabsLabel: l('Breakdown metric', '统计指标'),
    rangeToday: l('Today', '今日'),
    range7d: l('7 days', '7 天'),
    range30d: l('30 days', '30 天'),
    rangeAll: l('All', '全部'),
    input: l('Input', '输入'),
    output: l('Output', '输出'),
    cached: l('Cached', '缓存命中'),
    turns: l('Turns', '对话轮次'),
    total: l('Total', '总计'),
    chart: l('Token trend', '消耗趋势'),
    byHarness: l('By harness', '按 Harness'),
    clickFilter: l('Click to filter', '点击筛选'),
    detail: l('Details', '消耗明细'),
    detailLabel: l('Detail group', '明细分组'),
    bySession: l('By conversation', '按对话'),
    byModels: l('By model', '按模型'),
    emptyTitle: l('No token records yet', '还没有 Token 记录'),
    emptyBody1: l('Start a conversation and token usage reported by harnesses will be collected here.', '开始一段对话后，Harness 上报的 Token 用量会统计在这里。'),
    emptyBody2: l('Qoder does not report token details yet, so it is not shown as zero.', 'Qoder 当前未上报明细，不会显示为 0。'),
    emptyStart: l('Start a new conversation', '开始新对话'),
    footnote: isRemoteHost() ? l('Reported by the selected host · Host time zone', '来自所选主机 · 按主机时区统计') : l('Data stays on this Mac · Only token usage reported by harnesses is counted', '数据仅保存在本机 · 仅统计 Harness 上报的 Token 用量'),
    back: l('Back to chat', '返回对话'),
    showConversations: l('Show conversations', '显示会话列表'),
    refresh: l('Refresh statistics', '刷新统计数据'),
    export: l('Export CSV', '导出 CSV'),
    entry: l('Token statistics', 'Token 统计'),
    metricHint: l('View trend and breakdown by harness', '查看趋势和 Harness 分布'),
  })

  const metricLabel = metric => {
    if (metric === 'total') return l('Total', '总计')
    if (metric === 'input') return l('Input', '输入')
    if (metric === 'output') return l('Output', '输出')
    if (metric === 'cached') return l('Cached', '缓存命中')
    return l('Turns', '对话轮次')
  }

  const harnessMap = data => {
    const map = {}
    for (const id of HARNESS_ORDER) {
      map[id] = { id, input: 0, cached: 0, output: 0, total: 0, turns: 0, sessions: 0, calls: 0 }
    }
    if (data && Array.isArray(data.harnesses)) {
      for (const row of data.harnesses) {
        if (!row || !HARNESS_ORDER.includes(row.id)) continue
        map[row.id] = {
          id: row.id,
          input: num(row.input),
          cached: num(row.cached),
          output: num(row.output),
          total: num(row.total),
          turns: num(row.turns),
          sessions: num(row.sessions),
          calls: num(row.calls),
        }
      }
    }
    return map
  }

  const readyData = () => {
    const data = state.data
    if (!state.open || state.error || !data) return null
    if (data.range !== state.range) return null
    if ((data.harness || '') !== state.harness) return null
    return data
  }

  const errorText = error => {
    const base = l('Could not load token statistics.', '无法加载 Token 统计。')
    const message = error && error.message ? String(error.message) : ''
    const known = message && word(message) !== message ? word(message) : ''
    return known ? `${base} ${known}` : base
  }

  const showTip = (node, text) => {
    node.title = text
    node.setAttribute('aria-label', text)
  }

  function renderRangeControls() {
    for (const button of $id('tsRangeTabs').querySelectorAll('[data-range]')) {
      button.setAttribute('aria-selected', String(button.dataset.range === state.range))
    }
    const data = state.data && state.data.range === state.range && (state.data.harness || '') === state.harness
      ? state.data
      : null
    $id('tsRangeMeta').textContent = rangeText(state.range, data)
  }

  function renderFilterRow() {
    const row = $id('tsFilterRow')
    row.replaceChildren()
    if (!state.harness) {
      row.hidden = true
      return
    }
    row.hidden = false
    row.append(el('span', 'tsFilterLabel', l('Filtered by', '当前筛选')))
    const chip = el('span', 'tsFilterChip')
    chip.append(harnessIcon(state.harness), el('span', '', harnessName(state.harness)))
    const clear = el('button', 'tsFilterClear')
    clear.type = 'button'
    clear.append(icon('close'))
    showTip(clear, l('Clear filter', '清除筛选'))
    clear.addEventListener('click', () => {
      state.harness = ''
      void load()
    })
    chip.append(clear)
    row.append(chip)
  }

  function renderDetailTabs() {
    for (const button of $id('tsDetailTabs').querySelectorAll('[data-tab]')) {
      button.setAttribute('aria-selected', String(button.dataset.tab === state.tab))
    }
  }

  function renderStatus() {
    const data = readyData()
    const ready = !!data
    const summary = ready ? data.summary || {} : {}
    const empty = ready && (num(summary.calls) === 0 || num(summary.total) === 0)
    const failed = !!state.error
    const loading = !ready && !failed

    const status = $id('tsStatus')
    status.hidden = !(loading || failed)
    const spinner = $id('tsStatusSpinner')
    spinner.hidden = !loading
    const text = $id('tsStatusText')
    text.setAttribute('role', failed ? 'alert' : 'status')
    text.textContent = failed
      ? errorText(state.error)
      : l('Loading token statistics…', '正在加载 Token 统计…')
    const retry = $id('tsRetry')
    retry.hidden = !failed
    retry.textContent = l('Retry', '重试')

    $id('tsContent').hidden = !(ready && !empty)
    $id('tsEmpty').hidden = !(ready && empty)

    if (ready && !empty) {
      renderHero(data)
      renderChart(data)
      renderHarnessList(data)
      renderDetail(data)
    }
    updateBusy(ready)
  }

  function updateBusy(ready = !!readyData()) {
    const busy = state.loading || state.refreshSpin
    $id('tsBody').setAttribute('aria-busy', String(busy))
    const refresh = $id('statsRefresh')
    refresh.disabled = state.loading || state.refreshSpin
    refresh.setAttribute('aria-busy', String(busy))
    refresh.classList.toggle('tsSpinning', state.refreshSpin)
    $id('statsExport').disabled = !(ready && !busy && !state.error)
  }

  function render() {
    renderRangeControls()
    renderFilterRow()
    renderDetailTabs()
    renderStatus()
  }

  function setMetric(id, value, sub) {
    $id(id).textContent = value
    $id(id + 'Sub').textContent = sub
  }

  function renderHero(data) {
    const summary = data.summary || {}
    const total = num(summary.total)
    const input = num(summary.input)
    const output = num(summary.output)
    const cached = num(summary.cached)
    const turns = num(summary.turns)
    const sessionCount = num(summary.sessions)
    const filtered = !!state.harness

    $id('tsHeroEyebrow').textContent = filtered
      ? harnessName(state.harness) + l(' token usage', ' Token 消耗')
      : l('Total token usage', '总 Token 消耗')
    const totalNode = $id('tsHeroTotal')
    totalNode.textContent = (total / 1_000_000).toLocaleString('en-US', {
      minimumFractionDigits: 2, maximumFractionDigits: 2,
    })
    totalNode.title = fmt(total) + ' tokens'

    const inPct = total > 0 ? input / total * 100 : 0
    const outPct = total > 0 ? output / total * 100 : 0
    const cachedPct = input > 0 ? cached / input * 100 : 0
    setMetric('tsMetricInput', compact(input), l(`${inPct.toFixed(1)}% of total`, `占比 ${inPct.toFixed(1)}%`))
    setMetric('tsMetricOutput', compact(output), l(`${outPct.toFixed(1)}% of total`, `占比 ${outPct.toFixed(1)}%`))
    setMetric('tsMetricCached', compact(cached), input > 0 ? l(`${cachedPct.toFixed(1)}% of input`, `占输入 ${cachedPct.toFixed(1)}%`) : '—')
    setMetric('tsMetricTurns', fmt(turns), conversationsText(sessionCount))

    $id('tsCompIn').style.width = `${inPct.toFixed(2)}%`
    $id('tsCompOut').style.width = `${outPct.toFixed(2)}%`
    $id('tsComposition').setAttribute('aria-label', l(
      `Input ${inPct.toFixed(1)}%, output ${outPct.toFixed(1)}%`,
      `输入 ${inPct.toFixed(1)}%，输出 ${outPct.toFixed(1)}%`,
    ))

    const sub = $id('tsHeroSub')
    sub.replaceChildren()
    const previous = data.previous
    if (previous && num(previous.total) > 0) {
      const previousTotal = num(previous.total)
      const delta = (total - previousTotal) / previousTotal * 100
      const arrow = delta >= 0 ? '↑' : '↓'
      sub.append(el('span', 'tsDelta', `${arrow} ${Math.abs(delta).toFixed(1)}%`))
      sub.append(el('span', '', state.range === 'today' ? l('vs yesterday', '较昨日') : l('vs previous period', '较上期')))
      sub.append(el('span', 'tsDotSep', '·'))
    } else {
      sub.append(el('span', '', state.range === 'all' ? l('All time', '全部记录') : l('No previous data', '无上期数据')))
      sub.append(el('span', 'tsDotSep', '·'))
    }

    let average
    if (state.range === 'today') {
      average = l(`Avg ${compact(total / Math.max(1, turns))} / turn`, `平均每轮 ${compact(total / Math.max(1, turns))}`)
    } else if (state.range === '7d') {
      average = l(`Daily avg ${compact(total / 7)}`, `日均 ${compact(total / 7)}`)
    } else if (state.range === '30d') {
      average = l(`Daily avg ${compact(total / 30)}`, `日均 ${compact(total / 30)}`)
    } else {
      const firstKey = Array.isArray(data.buckets) && data.buckets[0] ? data.buckets[0].key : ''
      const first = parseKey(firstKey)
      let days = 1
      if (first) {
        const start = Date.UTC(first.getFullYear(), first.getMonth(), first.getDate())
        const today = reportDay(data)
        const end = Date.UTC(today.getFullYear(), today.getMonth(), today.getDate())
        days = Math.max(1, Math.round((end - start) / 86400000) + 1)
      }
      average = l(`Daily avg ${compact(total / days)}`, `日均 ${compact(total / days)}`)
    }
    sub.append(el('span', '', average))
  }

  function binsFor(data) {
    const today = reportDay(data)
    const rows = Array.isArray(data.buckets) ? data.buckets : []
    const totalRows = rows.length
    return rows.map((bucket, index) => {
      const key = String(bucket.key || '')
      const date = parseKey(key)
      let label = ''
      let tooltip = key
      let showLabel = false
      if (data.range === 'today') {
        const hour = date ? date.getHours() : index
        label = pad2(hour)
        showLabel = hour % 3 === 0
        tooltip = date ? `${fmtDate(date)} ${pad2(hour)}:00–${pad2(hour + 1)}:00` : key
      } else if (data.range === '7d' || data.range === '30d') {
        const isToday = !!date && sameDay(date, today)
        if (data.range === '7d') {
          label = isToday ? l('Today', '今天') : (date ? weekday(date) : key)
          showLabel = true
        } else {
          label = date ? fmtShort(date) : key
          showLabel = index % 5 === 0 || index === totalRows - 1
        }
        tooltip = date ? `${fmtDate(date)} · ${weekday(date)}` : key
      } else {
        const start = date || today
        const end = addDays(start, 6)
        const fmtPeriod = value => value.getFullYear() !== today.getFullYear()
          ? `${value.getFullYear()}/${value.getMonth() + 1}/${value.getDate()}`
          : fmtShort(value)
        label = fmtShort(start)
        showLabel = index % 2 === 0 || index === totalRows - 1
        tooltip = `${fmtPeriod(start)} – ${fmtPeriod(end)}`
      }
      return {
        key,
        label,
        showLabel,
        tooltip,
        input: num(bucket.input),
        cached: num(bucket.cached),
        output: num(bucket.output),
        total: num(bucket.total),
        turns: num(bucket.turns),
      }
    })
  }

  function hideChartTip() {
    const oldTip = $id('tsChartTip')
    if (oldTip) oldTip.hidden = true
  }

  function renderChart(data) {
    const chart = $id('tsChart')
    hideChartTip()
    chart.replaceChildren()
    $id('tsChartSub').textContent = chartSub(state.range)
    const bins = binsFor(data)
    if (!bins.length) return

    const maxRaw = Math.max(...bins.map(bin => bin.total), 0)
    const max = niceCeil(maxRaw)
    const ticks = [1, 0.75, 0.5, 0.25, 0]
    const gap = bins.length > 20 ? '4px' : bins.length > 12 ? '7px' : '11px'
    const barMax = bins.length > 12 ? '100%' : '34px'

    const area = el('div', 'tsChartArea')
    const yAxis = el('div', 'tsYAxis')
    for (const tick of ticks) {
      const value = tick === 0 ? '0' : compact(max * tick)
      yAxis.append(el('span', '', value))
    }

    const plot = el('div', 'tsPlot')
    const plotMain = el('div', 'tsPlotMain')
    plotMain.style.setProperty('--gap', gap)
    plotMain.style.setProperty('--bar-max', barMax)

    const gridLines = el('div', 'tsGridLines')
    for (let index = 0; index < 5; index += 1) gridLines.append(el('i'))
    const bars = el('div', 'tsBars')
    const xAxis = el('div', 'tsXAxis')
    xAxis.style.setProperty('--gap', gap)

    for (const bin of bins) {
      const total = bin.total
      const height = total > 0 ? Math.max(2, Math.min(100, total / max * 100)) : 0
      const inputPct = total > 0 ? bin.input / total * 100 : 0
      const outputPct = total > 0 ? bin.output / total * 100 : 0

      const column = el('div', 'tsBarCol')
      column.tabIndex = 0
      column.setAttribute('role', 'img')
      column.setAttribute('aria-label', l(
        `${bin.tooltip}, total ${fmt(bin.total)}, input ${fmt(bin.input)}, output ${fmt(bin.output)}, turns ${fmt(bin.turns)}`,
        `${bin.tooltip}，总计 ${fmt(bin.total)}，输入 ${fmt(bin.input)}，输出 ${fmt(bin.output)}，轮次 ${fmt(bin.turns)}`,
      ))
      const stack = el('div', 'tsBarStack')
      stack.style.height = `${height.toFixed(2)}%`
      const inSegment = el('i', 'tsSeg tsIn')
      inSegment.style.height = `${inputPct.toFixed(2)}%`
      const outSegment = el('i', 'tsSeg tsOut')
      outSegment.style.height = `${outputPct.toFixed(2)}%`
      stack.append(inSegment, outSegment)
      column.append(stack)

      const tip = () => {
        const box = $id('tsChartTip')
        if (!box) return
        box.replaceChildren()
        box.append(el('strong', '', bin.tooltip))
        const line = (label, value, totalRow = false) => {
          const row = el('div', totalRow ? 'tsTipTotal' : '')
          row.append(el('span', '', label), el('span', '', value))
          box.append(row)
        }
        line(l('Total', '总计'), fmt(bin.total), true)
        line(l('Input', '输入'), fmt(bin.input))
        line(l('Output', '输出'), fmt(bin.output))
        line(l('Turns', '轮次'), fmt(bin.turns))
        box.hidden = false
        const colRect = column.getBoundingClientRect()
        const mainRect = plotMain.getBoundingClientRect()
        const tipWidth = box.offsetWidth
        const tipHeight = box.offsetHeight
        const ratio = height / 100
        const top = colRect.bottom - colRect.height * ratio
        let x = colRect.left - mainRect.left + colRect.width / 2
        x = Math.max(tipWidth / 2 + 4, Math.min(mainRect.width - tipWidth / 2 - 4, x))
        let y = top - mainRect.top - 8
        let transform = 'translate(-50%, -100%)'
        if (y - tipHeight < 3) {
          y = top - mainRect.top + 10
          transform = 'translate(-50%, 0)'
        }
        box.style.left = `${x}px`
        box.style.top = `${y}px`
        box.style.transform = transform
      }
      const hide = () => {
        const box = $id('tsChartTip')
        if (box) box.hidden = true
      }
      column.addEventListener('mouseenter', tip)
      column.addEventListener('focus', tip)
      column.addEventListener('mouseleave', hide)
      column.addEventListener('blur', hide)
      bars.append(column)

      const tick = el('div', 'tsXTick')
      if (bin.showLabel) tick.append(el('span', '', bin.label))
      xAxis.append(tick)
    }

    plotMain.append(gridLines, bars)
    plot.append(plotMain, xAxis)
    const tipBox = el('div', 'tsChartTip')
    tipBox.id = 'tsChartTip'
    tipBox.hidden = true
    plotMain.append(tipBox)
    area.append(yAxis, plot)
    chart.append(area)
  }

  function renderHarnessList(data) {
    const root = $id('tsHarnessList')
    root.replaceChildren()
    const map = harnessMap(data)
    const rows = visibleIds(map).map((id, index) => ({ ...map[id], order: index }))
    const totalAll = rows.reduce((sum, row) => sum + row.total, 0)
    rows.sort((a, b) => b.total - a.total || a.order - b.order)

    const wrap = el('div', 'tsHarnessRows')
    for (const row of rows) {
      const button = el('button', 'tsHarnessRow')
      button.type = 'button'
      button.dataset.harness = row.id
      button.setAttribute('aria-pressed', String(state.harness === row.id))
      button.title = l('Click to filter', '点击筛选')
      button.append(harnessIcon(row.id))
      const body = el('span', 'tsHBody')
      const top = el('span', 'tsHTop')
      top.append(el('span', 'tsHName', harnessName(row.id)))
      const value = el('span', 'tsHVal')
      const pct = totalAll > 0 ? Math.round(row.total / totalAll * 100) : 0
      value.append(compact(row.total), el('small', '', `${pct}%`))
      top.append(value)
      const track = el('span', 'tsHarnessTrack')
      const fill = el('i')
      fill.style.width = `${row.total > 0 && totalAll > 0 ? Math.max(1, row.total / totalAll * 100) : 0}%`
      track.append(fill)
      body.append(top, track)
      button.append(body)
      button.addEventListener('click', () => {
        state.harness = state.harness === row.id ? '' : row.id
        void load()
      })
      wrap.append(button)
    }
    root.append(wrap)

    const unreported = el('div', 'tsUnreported')
    unreported.append(el('span', 'tsULabel', l('Unreported', '未上报')))
    for (const id of UNSUPPORTED.filter(inUse)) {
      const item = el('span', 'tsUItem')
      item.append(harnessIcon(id), el('span', '', harnessName(id)))
      const hint = l(
        `${harnessName(id)} does not report token details yet`,
        `${harnessName(id)} 当前未上报 Token 明细`,
      )
      item.title = hint
      item.setAttribute('aria-label', hint)
      unreported.append(item)
    }
    if (unreported.childElementCount > 1) root.append(unreported)
  }

  function sessionAvailable(id) {
    if (!id || typeof sessions === 'undefined' || !Array.isArray(sessions)) return false
    return sessions.some(session => session && session.id === id)
  }

  function renderDetail(data) {
    const list = $id('tsDetailList')
    list.replaceChildren()
    const sub = $id('tsDetailSub')
    if (state.tab === 'sessions') {
      const rows = Array.isArray(data.conversations) ? data.conversations : []
      const totalSessions = num(data.summary && data.summary.sessions) || rows.length
      sub.textContent = conversationsText(totalSessions) + (totalSessions > rows.length
        ? ` · ${l(`showing top ${rows.length}`, `显示前 ${rows.length} 个`)}`
        : '')
      if (!rows.length) {
        list.append(el('p', 'tsDetailEmpty', l('No conversations in this range', '该时间范围内没有对话记录')))
        return
      }
      for (const row of rows) {
        const canOpen = sessionAvailable(row.id)
        const item = el(canOpen ? 'button' : 'section', 'tsDetailRow')
        if (canOpen) {
          item.type = 'button'
          item.title = l('Open conversation', '打开对话')
          item.addEventListener('click', () => { void openConversation(row.id) })
        } else {
          item.classList.add('tsStatic')
        }
        const main = el('span', 'tsDetailMain')
        const title = row.title || l('Untitled conversation', '未命名对话')
        const model = modelLabel(row) || '—'
        main.append(el('span', 'tsDetailTitle', title))
        const meta = el('span', 'tsDetailMeta')
        meta.append(harnessIcon(row.harness), el('span', '', `${harnessName(row.harness)} · ${model} · ${turnsText(num(row.turns))}`))
        main.append(meta)
        main.title = title
        const nums = el('span', 'tsDetailNums')
        nums.append(
          el('strong', '', fmt(row.total)),
          el('small', '', l(
            `Input ${compact(row.input)} · Output ${compact(row.output)}`,
            `输入 ${compact(row.input)} · 输出 ${compact(row.output)}`,
          )),
        )
        const chevron = el('span', 'tsChev')
        if (canOpen) chevron.append(icon('next'))
        item.append(main, nums, chevron)
        list.append(item)
      }
      return
    }

    const rows = Array.isArray(data.models) ? data.models : []
    sub.textContent = l(
      rows.length === 1 ? '1 model' : `${fmt(rows.length)} models`,
      `${fmt(rows.length)} 个模型`,
    ) + (rows.length >= 200 ? ` · ${l('top 200', '前 200')}` : '')
    if (!rows.length) {
      list.append(el('p', 'tsDetailEmpty', l('No models in this range', '该时间范围内没有模型记录')))
      return
    }
    for (const row of rows) {
      const item = el('section', 'tsDetailRow tsModelRow tsStatic')
      const main = el('span', 'tsDetailMain')
      const model = modelLabel(row) || '—'
      main.append(el('span', 'tsDetailTitle', model))
      const meta = el('span', 'tsDetailMeta')
      meta.append(harnessIcon(row.harness), el('span', '', `${harnessName(row.harness)} · ${conversationsText(num(row.sessions))} · ${turnsText(num(row.turns))}`))
      main.append(meta)
      main.title = model
      const nums = el('span', 'tsDetailNums')
      nums.append(
        el('strong', '', fmt(row.total)),
        el('small', '', l(
          `Input ${compact(row.input)} · Output ${compact(row.output)}`,
          `输入 ${compact(row.input)} · 输出 ${compact(row.output)}`,
        )),
      )
      item.append(main, nums, el('span', 'tsChev'))
      list.append(item)
    }
  }

  async function openConversation(id) {
    if (!sessionAvailable(id) || !tokenSupport || !hostOnline) return
    if (loading || submitting) {
      notify(word('AI_BUSY'))
      return
    }
    close()
    try {
      await openSession(id)
    } catch (error) {
      report(error)
    }
  }

  // Calendar keys belong to the reporting host. Step through dates in UTC
  // so a DST change on this Mac cannot drop or duplicate a calendar day.
  function trendPoints(data, metric) {
    if (data.range === 'all' && Array.isArray(data.dailyBuckets)) {
      const days = data.dailyBuckets
      const start = Date.parse(days[0]?.key)
      const end = Date.parse(data.hostDay)
      if (!Number.isFinite(start) || !Number.isFinite(end) || start < 0 || start > end || end - start > 36525 * 86400000) return []
      const values = new Map(days.map(row => [row.key, num(row[metric])]))
      const points = []
      for (let time = start; time <= end; time += 86400000) {
        const key = new Date(time).toISOString().slice(0, 10)
        points.push({ label: fmtShort(parseKey(key)), tooltip: key, value: values.get(key) || 0 })
      }
      return points
    }
    // Older hosts only supply weekly buckets for All. Keep their true resolution.
    const bins = binsFor(data)
    if (data.range === 'today' && Number.isInteger(data.hostHour))
      bins.splice(Math.max(0, data.hostHour + 1))
    return bins.map(bin => ({ label: bin.label, tooltip: bin.tooltip, value: bin[metric] }))
  }

  function renderTrend(data, metric) {
    const root = $id('tsTrend')
    root.replaceChildren()
    const points = trendPoints(data, metric)
    root.hidden = !points.length
    if (!points.length) return
    const last = points.length - 1
    const peak = points.reduce((max, point) => Math.max(max, point.value), 0)
    const top = Math.max(2, Math.ceil(niceCeil(peak) / 2) * 2)
    const x = i => last ? 100 * i / last : 50
    const y = i => 100 - points[i].value / top * 100
    const interval = data.range === 'today' ? l('Hourly', '按小时')
      : data.range === 'all' && !Array.isArray(data.dailyBuckets) ? l('Weekly', '按周') : l('Daily', '按日')
    const heading = metricLabel(metric) + ' · ' + interval
    const header = el('div', 'tsTrendHead')
    const readout = el('span')
    header.append(el('strong', '', heading), readout)
    const scale = el('div', 'tsTrendScale')
    for (const n of [top, top / 2, 0]) scale.append(el('span', '', compact(n)))
    const plot = el('div', 'tsTrendPlot')
    plot.tabIndex = 0
    plot.setAttribute('role', 'slider')
    plot.setAttribute('aria-label', heading)
    plot.setAttribute('aria-valuemin', '0')
    plot.setAttribute('aria-valuemax', String(last))
    const svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg')
    svg.setAttribute('viewBox', '0 0 100 100')
    svg.setAttribute('preserveAspectRatio', 'none')
    svg.setAttribute('aria-hidden', 'true')
    const line = points.map((_, i) => (i ? 'L' : 'M') + x(i).toFixed(3) + ' ' + y(i).toFixed(3)).join('')
    for (const d of [line + 'V100H0Z', line]) {
      const path = document.createElementNS(svg.namespaceURI, 'path')
      path.setAttribute('d', d)
      path.setAttribute('vector-effect', 'non-scaling-stroke')
      svg.append(path)
    }
    const cursor = el('i', 'tsTrendCursor')
    plot.append(svg, cursor)
    const axis = el('div', 'tsTrendAxis')
    const ticks = last <= 6 ? last : 4
    for (let i = 0; i <= ticks; ++i) {
      const index = ticks ? Math.round(last * i / ticks) : 0
      const label = el('span', '', points[index].label)
      label.style.left = x(index) + '%'
      axis.append(label)
    }
    let index = -1
    const select = i => {
      i = Math.max(0, Math.min(last, i))
      if (i === index) return
      index = i
      const point = points[i]
      const value = metric === 'turns' ? turnsText(point.value) : fmt(point.value) + ' tokens'
      readout.textContent = point.tooltip + ' · ' + value
      cursor.style.left = x(i) + '%'
      cursor.style.setProperty('--point', y(i) + '%')
      plot.setAttribute('aria-valuenow', String(i))
      plot.setAttribute('aria-valuetext', readout.textContent)
    }
    plot.addEventListener('pointermove', event => {
      const rect = plot.getBoundingClientRect()
      if (rect.width) select(Math.round(last * (event.clientX - rect.left) / rect.width))
    })
    plot.addEventListener('keydown', event => {
      const target = {ArrowLeft:index-1, ArrowRight:index+1, Home:0, End:last}[event.key]
      if (target === undefined) return
      event.preventDefault()
      select(target)
    })
    select(last)
    root.append(header, scale, plot, axis)
  }

  function renderDialog() {
    const data = readyData()
    if (!data) return
    const dialog = $id('tsHarnessDialog')
    const metric = DIALOG_METRICS.includes(state.dialogMetric) ? state.dialogMetric : 'total'
    state.dialogMetric = metric
    const map = harnessMap(data)
    const rows = visibleIds(map).map((id, index) => ({ ...map[id], order: index }))
    const metricValue = row => metric === 'total' ? row.total : num(row[metric])
    const chartRows = [...rows].sort((a, b) => metricValue(b) - metricValue(a) || a.order - b.order)
    const max = Math.max(...rows.map(metricValue), 0)
    const sum = rows.reduce((total, row) => total + metricValue(row), 0)

    $id('tsHarnessTitle').textContent = l('Metric details', '指标详情')
    const period = state.range === 'all' ? rangeLabel('all') : rangeText(state.range, data)
    $id('tsHarnessDesc').textContent = `${period} · ${state.harness ? harnessName(state.harness) : l('All harnesses', '全部 Harness')}`

    const tabs = $id('tsHarnessTabs')
    tabs.replaceChildren()
    for (const id of DIALOG_METRICS) {
      const button = el('button', '')
      button.type = 'button'
      button.setAttribute('role', 'tab')
      button.dataset.metric = id
      button.setAttribute('aria-selected', String(id === metric))
      button.tabIndex = id === metric ? 0 : -1
      button.textContent = metricLabel(id)
      tabs.append(button)
    }

    renderTrend(data, metric)
    const chart = $id('tsHarnessChart')
    chart.replaceChildren()
    if (sum === 0) {
      chart.append(el('p', 'tsDialogEmpty', l('No data for this metric in this range', '该时间范围内此项指标没有数据')))
    } else {
      for (const row of chartRows) {
        const value = metricValue(row)
        const share = sum > 0 ? Math.round(value / sum * 100) : 0
        const line = el('section', 'tsDialogRow')
        const label = el('span', 'tsDialogLabel')
        label.append(harnessIcon(row.id), el('span', '', harnessName(row.id)))
        const track = el('span', 'tsDialogTrack')
        const fill = el('i')
        fill.style.width = `${value > 0 && max > 0 ? Math.max(2, Math.min(100, value / max * 100)) : 0}%`
        track.append(fill)
        const valueBox = el('span', 'tsDialogValue')
        valueBox.append(compact(value), el('small', '', `${share}%`))
        line.setAttribute('aria-label', l(
          `${harnessName(row.id)}: ${fmt(value)} (${share}%)`,
          `${harnessName(row.id)}：${fmt(value)}（${share}%）`,
        ))
        line.append(label, track, valueBox)
        chart.append(line)
      }
    }

    const table = $id('tsHarnessTable')
    table.replaceChildren()
    const thead = document.createElement('thead')
    const headRow = document.createElement('tr')
    const columns = [
      ['harness', 'Harness', 'Harness'],
      ['total', 'Total', '总计'],
      ['input', 'Input', '输入'],
      ['output', 'Output', '输出'],
      ['cached', 'Cached', '缓存命中'],
      ['turns', 'Turns', '对话轮次'],
      ['sessions', 'Conversations', '对话'],
    ]
    for (const [key, en, zh] of columns) {
      const th = el('th', key === metric ? 'tsActiveCol' : '', l(en, zh))
      th.scope = 'col'
      headRow.append(th)
    }
    thead.append(headRow)
    const tbody = document.createElement('tbody')
    const tableRows = [...rows].sort((a, b) => b.total - a.total || a.order - b.order)
    for (const row of tableRows) {
      const tr = document.createElement('tr')
      const nameCell = document.createElement('td')
      const harness = el('span', 'tsTableHarness')
      harness.append(harnessIcon(row.id), el('span', '', harnessName(row.id)))
      nameCell.append(harness)
      tr.append(nameCell)
      const values = [
        ['total', row.total],
        ['input', row.input],
        ['output', row.output],
        ['cached', row.cached],
        ['turns', row.turns],
        ['sessions', row.sessions],
      ]
      for (const [key, value] of values) {
        const td = el('td', key === metric ? 'tsActiveCol' : '', fmt(value))
        tr.append(td)
      }
      tbody.append(tr)
    }
    table.append(thead, tbody)
    $id('tsHarnessNote').textContent = isRemoteHost() ? l('Qoder does not report token details','Qoder 当前未上报明细') : l(
      'Qoder does not report token details · Data stays on this Mac',
      'Qoder 当前未上报明细 · 数据仅保存在本机',
    )
  }

  function openDialog(metric, trigger) {
    if (!state.open || !tokenSupport || !readyData()) return
    const dialog = $id('tsHarnessDialog')
    state.dialogMetric = DIALOG_METRICS.includes(metric) ? metric : 'total'
    state.dialogTrigger = trigger instanceof HTMLElement ? trigger : null
    renderDialog()
    if (!dialog.open) dialog.showModal()
    const active = dialog.querySelector(`[data-metric="${state.dialogMetric}"]`)
    if (active) active.focus({ preventScroll: true })
  }

  function selectRange(range) {
    if (!['today', '7d', '30d', 'all'].includes(range) || state.range === range) return
    state.range = range
    state.error = null
    void load()
  }

  function selectDetail(tab) {
    if (!['sessions', 'models'].includes(tab) || state.tab === tab) return
    state.tab = tab
    renderDetailTabs()
    const data = readyData()
    if (data) renderDetail(data)
  }

  function bindTablistKeyboard(container, key, current, select) {
    const selector = `[data-${key}]`
    container.addEventListener('keydown', event => {
      if (!['ArrowLeft', 'ArrowRight', 'Home', 'End'].includes(event.key)) return
      const tabs = [...container.querySelectorAll(selector)]
      if (!tabs.length) return
      event.preventDefault()
      let index = tabs.findIndex(tab => tab.dataset[key] === current())
      if (index < 0) index = 0
      if (event.key === 'ArrowRight') index = (index + 1) % tabs.length
      else if (event.key === 'ArrowLeft') index = (index - 1 + tabs.length) % tabs.length
      else if (event.key === 'Home') index = 0
      else index = tabs.length - 1
      select(tabs[index].dataset[key])
      const target = container.querySelector(`[data-${key}="${current()}"]`)
      if (target) target.focus({ preventScroll: true })
    })
  }

  function csvCell(value) {
    const text = value === null || value === undefined ? '' : String(value)
    return /[",\r\n]/.test(text) ? '"' + text.replace(/"/g, '""') + '"' : text
  }
  function csvText(rows) {
    return '\uFEFF' + rows.map(row => row.map(csvCell).join(',')).join('\r\n') + '\r\n'
  }

  async function exportCsv() {
    const data = readyData()
    if (!data || state.loading || !tokenSupport) return
    const map = harnessMap(data)
    const rows = visibleIds(map).map(id => map[id])
    const totalAll = rows.reduce((sum, row) => sum + row.total, 0)
    const summary = data.summary || {}
    const csvRows = [
      [l('AI Hub Token Statistics', 'AI Hub Token 统计'), labels().local],
      [l('Range', '时间范围'), rangeLabel(state.range), rangeText(state.range, data)],
      [l('Filter', '筛选'), state.harness ? harnessName(state.harness) : l('All harnesses', '全部 Harness')],
      [],
      [l('Summary', '摘要'), l('Value', '数值')],
      [l('Total tokens', '总 Token'), num(summary.total)],
      [l('Input', '输入'), num(summary.input)],
      [l('Output', '输出'), num(summary.output)],
      [l('Cached', '缓存命中'), num(summary.cached)],
      [l('Turns', '对话轮次'), num(summary.turns)],
      [l('Conversations', '对话'), num(summary.sessions)],
      [l('Calls', '记录数'), num(summary.calls)],
      [],
      [l('By harness', '按 Harness'), l('Total tokens', '总 Token'), l('Share', '占比'), l('Input', '输入'), l('Output', '输出'), l('Cached', '缓存命中'), l('Turns', '对话轮次'), l('Conversations', '对话')],
      ...rows.map(row => [
        harnessName(row.id),
        row.total,
        totalAll > 0 ? `${Math.round(row.total / totalAll * 100)}%` : '',
        row.input,
        row.output,
        row.cached,
        row.turns,
        row.sessions,
      ]),
      [],
      [l('Conversations', '对话'), 'Harness', l('Model', '模型'), l('Total tokens', '总 Token'), l('Input', '输入'), l('Output', '输出'), l('Cached', '缓存命中'), l('Turns', '对话轮次')],
      ...(Array.isArray(data.conversations) ? data.conversations : []).map(row => [
        row.title || l('Untitled conversation', '未命名对话'),
        harnessName(row.harness),
        modelLabel(row) || '',
        num(row.total),
        num(row.input),
        num(row.output),
        num(row.cached),
        num(row.turns),
      ]),
      [],
      [l('Models', '模型'), 'Harness', l('Total tokens', '总 Token'), l('Input', '输入'), l('Output', '输出'), l('Cached', '缓存命中'), l('Turns', '对话轮次'), l('Conversations', '对话')],
      ...(Array.isArray(data.models) ? data.models : []).map(row => [
        modelLabel(row) || '',
        harnessName(row.harness),
        num(row.total),
        num(row.input),
        num(row.output),
        num(row.cached),
        num(row.turns),
        num(row.sessions),
      ]),
    ]

    const button = $id('statsExport')
    if (button.disabled) return
    button.disabled = true
    try {
      const now = new Date()
      const filename = `lightningtext-token-usage-${now.getFullYear()}${pad2(now.getMonth() + 1)}${pad2(now.getDate())}-${pad2(now.getHours())}${pad2(now.getMinutes())}.csv`
      const result = await api('export', { text: csvText(csvRows), filename })
      if (result && result.path && state.open) notify(l('Statistics exported', '统计数据已导出'))
    } catch (error) {
      report(error)
    } finally {
      if (state.open) updateBusy()
    }
  }

  async function load() {
    if (!state.open || !tokenSupport) return false
    const request = ++state.request
    const range = state.range
    const harness = state.harness
    const epoch = hostEpoch
    state.error = null
    if (!hostOnline) {
      state.loading = false
      state.data = null
      state.error = Error('AI_HOST_OFFLINE')
      render()
      return false
    }
    state.loading = true
    render()
    try {
      const options = harness ? { range, harness } : { range }
      const result = await api('tokenUsage', options)
      if (request !== state.request || epoch !== hostEpoch || !state.open) return false
      if (!result || typeof result !== 'object') throw Error('AI_INVALID_REQUEST')
      state.data = result
      state.loading = false
      render()
      return true
    } catch (error) {
      if (request !== state.request || epoch !== hostEpoch || !state.open) return false
      state.loading = false
      if (error && error.message === 'AI_HOST_CHANGED') return false
      state.error = !hostOnline ? Error('AI_HOST_OFFLINE') : (error || Error('UNKNOWN'))
      render()
      return false
    }
  }

  async function refresh() {
    if (!state.open || state.loading || state.refreshSpin) return
    state.refreshSpin = true
    render()
    const updated = await load()
    if (!state.open) return
    state.refreshSpin = false
    render()
    if (updated) notify(l('Statistics refreshed', '统计数据已刷新'))
  }

  function open() {
    scratchpad.leave()
    if (state.open || !tokenSupport || !hostOnline) return
    if (typeof schedules !== 'undefined' && schedules.isOpen()) schedules.close()
    if (narrow()) toggleSidebar(false)
    state.open = true
    language()
    $id('statsView').hidden = false
    document.body.classList.add('showStats')
    $id('tokenStats').setAttribute('aria-pressed', 'true')
    void load()
    $id('statsBack').focus({ preventScroll: true })
  }

  function close(focusEntry = false) {
    if (!state.open) return
    const dialog = $id('tsHarnessDialog')
    if (dialog.open) dialog.close()
    state.open = false
    ++state.request
    state.loading = false
    state.refreshSpin = false
    state.error = null
    state.data = null
    state.dialogTrigger = null
    hideChartTip()
    document.body.classList.remove('showStats')
    $id('statsView').hidden = true
    $id('tokenStats').setAttribute('aria-pressed', 'false')
    $id('tsChart').replaceChildren()
    $id('tsHarnessList').replaceChildren()
    $id('tsDetailList').replaceChildren()
    $id('tsHarnessChart').replaceChildren()
    $id('tsHarnessTable').replaceChildren()
    $id('tsFilterRow').replaceChildren()
    $id('tsFilterRow').hidden = true
    $id('tsStatus').hidden = true
    $id('tsContent').hidden = true
    $id('tsEmpty').hidden = true
    $id('tsBody').removeAttribute('aria-busy')
    $id('statsRefresh').classList.remove('tsSpinning')
    $id('statsRefresh').disabled = false
    $id('statsRefresh').setAttribute('aria-busy', 'false')
    $id('statsExport').disabled = true
    if (focusEntry) $id('tokenStats').focus({ preventScroll: true })
  }

  function bind() {
    $id('tokenStats').addEventListener('click', () => {
      if (state.open) close(true)
      else open()
    })
    $id('statsBack').addEventListener('click', () => close(true))
    $id('statsSidebar').addEventListener('click', () => toggleSidebar($id('sidebar').hidden))
    $id('statsRefresh').addEventListener('click', () => { void refresh() })
    $id('statsExport').addEventListener('click', () => { void exportCsv() })
    $id('tsRetry').addEventListener('click', () => { void load() })
    $id('tsEmptyStart').addEventListener('click', () => {
      if (loading || submitting) {
        notify(word('AI_BUSY'))
        return
      }
      close()
      newSession()
    })
    $id('tsBody').addEventListener('scroll', hideChartTip, { passive: true })
    $id('statsView').addEventListener('pointerdown', event => {
      if (narrow() && !$id('sidebar').hidden && event.target instanceof Element && !event.target.closest('#statsSidebar')) toggleSidebar(false)
    })

    $id('tsRangeTabs').addEventListener('click', event => {
      const button = event.target instanceof Element ? event.target.closest('[data-range]') : null
      if (button) selectRange(button.dataset.range)
    })
    bindTablistKeyboard($id('tsRangeTabs'), 'range', () => state.range, selectRange)

    $id('tsDetailTabs').addEventListener('click', event => {
      const button = event.target instanceof Element ? event.target.closest('[data-tab]') : null
      if (button) selectDetail(button.dataset.tab)
    })
    bindTablistKeyboard($id('tsDetailTabs'), 'tab', () => state.tab, selectDetail)

    document.querySelector('#statsView .tsHero').addEventListener('click', event => {
      const button = event.target instanceof Element ? event.target.closest('[data-metric]') : null
      if (!button) return
      openDialog(button.dataset.metric, button)
    })

    const dialog = $id('tsHarnessDialog')
    $id('tsHarnessClose').addEventListener('click', () => dialog.close())
    dialog.addEventListener('click', event => {
      if (event.target === dialog) dialog.close()
    })
    dialog.addEventListener('close', () => {
      const trigger = state.dialogTrigger
      state.dialogTrigger = null
      if (trigger && trigger.isConnected && state.open) trigger.focus({ preventScroll: true })
    })

    $id('tsHarnessTabs').addEventListener('click', event => {
      const button = event.target instanceof Element ? event.target.closest('[data-metric]') : null
      if (!button) return
      state.dialogMetric = button.dataset.metric
      renderDialog()
      const active = $id('tsHarnessTabs').querySelector(`[data-metric="${state.dialogMetric}"]`)
      if (active) active.focus({ preventScroll: true })
    })
    $id('tsHarnessTabs').addEventListener('keydown', event => {
      if (!['ArrowLeft', 'ArrowRight', 'Home', 'End'].includes(event.key)) return
      const tabs = [...$id('tsHarnessTabs').querySelectorAll('[data-metric]')]
      if (!tabs.length) return
      event.preventDefault()
      let index = tabs.findIndex(tab => tab.dataset.metric === state.dialogMetric)
      if (index < 0) index = 0
      if (event.key === 'ArrowRight') index = (index + 1) % tabs.length
      else if (event.key === 'ArrowLeft') index = (index - 1 + tabs.length) % tabs.length
      else if (event.key === 'Home') index = 0
      else index = tabs.length - 1
      state.dialogMetric = tabs[index].dataset.metric
      renderDialog()
      const active = $id('tsHarnessTabs').querySelector(`[data-metric="${state.dialogMetric}"]`)
      if (active) active.focus({ preventScroll: true })
    })

    document.addEventListener('keydown', event => {
      if (event.key !== 'Escape' || !state.open || event.defaultPrevented) return
      if (dialog.open) return
      if (document.querySelector('dialog[open]')) return
      event.preventDefault()
      event.stopImmediatePropagation()
      if (narrow() && !$id('sidebar').hidden) {
        toggleSidebar(false)
        return
      }
      close(true)
    }, true)
  }

  function language() {
    const map = labels()
    for (const node of document.querySelectorAll('#statsView [data-ts], #tsHarnessDialog [data-ts]')) {
      const key = node.dataset.ts
      if (key && Object.hasOwn(map, key)) node.textContent = map[key]
    }
    $id('tsRangeTabs').setAttribute('aria-label', map.rangeLabel)
    $id('tsDetailTabs').setAttribute('aria-label', map.detailLabel)
    $id('tsHarnessTabs').setAttribute('aria-label', map.metricTabsLabel)
    showTip($id('statsBack'), map.back)
    showTip($id('statsSidebar'), map.showConversations)
    showTip($id('statsRefresh'), map.refresh)
    showTip($id('statsExport'), map.export)
    showTip($id('tokenStats'), map.entry)
    showTip($id('tsHarnessClose'), l('Close', '关闭'))
    for (const button of document.querySelectorAll('#statsView .tsHero [data-metric]')) button.title = map.metricHint
    if (state.open) render()
    if ($id('tsHarnessDialog').open) renderDialog()
  }

  return { bind, language, open, close, isOpen: () => state.open }
})()
