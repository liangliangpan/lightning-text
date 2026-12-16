// MindElixir 6 renders the root independently of the branch expanders.
// Leave its children in the document, hiding them only during DOM layout.
export async function initWithFolding(map, data, cn, isComposing) {
  const layout = map.layout.bind(map)
  map.layout = () => {
    const root = map.nodeData
    if (root.expanded !== false) return layout()
    const children = root.children
    root.children = []
    try { layout() } finally { root.children = children }
  }

  function decorate(force = false) {
    const root = map.nodes.querySelector('.me-root')
    let control = root.querySelector('.me-epd')
    if (map.nodeData.children?.length) {
      if (!control) {
        control = document.createElement('div')
        control.className = 'me-epd'
        root.append(control)
      }
      control.classList.toggle('minus', map.nodeData.expanded !== false)
    } else control?.remove()

    for (const button of map.nodes.querySelectorAll('.me-epd')) {
      const open = button.classList.contains('minus')
      const count = open ? '' : String(button.previousElementSibling.nodeObj.children.length)
      if (!force && button.dataset.count === count) continue
      button.dataset.count = count
      button.setAttribute('role', 'button')
      button.setAttribute('aria-expanded', String(open))
      button.title = open ? (cn ? '折叠所有子主题' : 'Collapse branch')
        : cn ? `展开 ${count} 个子主题，⌘ 点击展开全部` : `Show ${count} direct children · ⌘ click to expand all`
      button.setAttribute('aria-label', button.title)
    }
  }
  map.bus.addListener('linkDiv', () => decorate())
  LT.on('languageChanged', locale => {
    cn = locale === 'zh-Hans'
    decorate(true)
  })

  // Layout can change both the size and the transform origin of the canvas.
  // Anchor the topic across a rebuild, including consecutive undo/redo steps.
  function rebuild(topic, data) {
    map.map.style.transition = 'none'
    const before = topic.getBoundingClientRect()
    map.refresh(data)
    const current = map.findEle(topic.nodeObj.id)
    const after = current.getBoundingClientRect()
    map.move(before.left - after.left, before.top - after.top)
    return current
  }

  // The normal expander can update a single branch in place. Root changes
  // need a fresh layout, including when adding to a collapsed root.
  const expand = map.expandNode.bind(map)
  map.expandNode = (topic, open = topic.nodeObj.expanded === false, options) => {
    const node = topic.nodeObj
    if (open && node.expanded === false) {
      for (const child of node.children ?? []) {
        if (child.children?.length) child.expanded = false
      }
    }
    if (node !== map.nodeData) return expand(topic, open, options)
    node.expanded = open
    map.selectNodes([rebuild(topic)])
    map.bus.fire('operation', {name: open ? 'expandNode' : 'collapseNode', target:node, silent:options?.silent})
  }

  function handle(event) {
    if (!event.target.classList.contains('me-epd')) return
    event.preventDefault()
    event.stopImmediatePropagation()
    if (event.type !== 'click' || isComposing()) return
    const topic = event.target.previousElementSibling
    const node = topic.nodeObj
    map.clearSelection()
    map.selectNodes([topic])
    if (node.expanded === false && (event.metaKey || event.ctrlKey)) {
      map.expandNodeAll(topic, true)
      map.selectNode(map.findEle(node.id))
    } else map.expandNode(topic)
    map.container.focus()
  }
  for (const name of ['pointerdown', 'mousedown', 'click', 'dblclick'])
    map.container.addEventListener(name, handle, true)

  const error = await map.init(data)
  if (error) throw error
  // The engine's incremental undo assumes the presence of a branch wrapper.
  const diff = map.diffRefresh.bind(map)
  map.diffRefresh = snapshot => {
    if (map.nodeData.expanded !== false && snapshot.nodeData.expanded !== false) return diff(snapshot)
    if (map.isFocusMode) map.refresh(snapshot)
    else rebuild(map.findEle(map.nodeData.id), snapshot)
    return false
  }
}
