import AppKit

protocol TabBarDelegate: AnyObject {
    func tabBar(didSelect index: Int)
    func tabBar(didClose index: Int)
    func tabBar(moveFrom source: Int, to destination: Int)
    func tabBar(menuFor index: Int) -> NSMenu?
    func tabBarDidRequestNewTab()
    func tabBarDidRequestPluginManager()
    func newPlugin(_ id: String)
    func tabBarDidTogglePreview()
    func toggleSplit(_ sender: Any?)
}

final class TabBarView: NSView, NSViewToolTipOwner {
    struct Tab: Equatable {
        var title: String
        var isDirty: Bool
        var isActive: Bool
        /// Full on-disk path, shown when the pointer rests on the tab.
        /// Empty for untitled buffers, which get no tooltip at all.
        var tooltip: String
        var rightPane: Bool? = nil
        var changedOnDisk = false
    }

    weak var delegate: TabBarDelegate?
    private var measuredFontSize: CGFloat = 0
    var tabs: [Tab] = [] {
        didSet {
            let font = Theme.shared.uiFont
            let fontChanged = measuredFontSize != font.pointSize
            guard fontChanged || tabs != oldValue else { return }
            measuredFontSize = font.pointSize
            if tabs.count != oldValue.count { endDrag() }
            let oldActive = oldValue.firstIndex(where: \.isActive)
            let wasVisible = oldActive.map { viewport.contains(tabFrame(at: $0)) } ?? false
            naturalWidths = tabs.map { tabWidth(for: $0, font: font) }
            naturalWidth = naturalWidths.reduce(0, +)
            widthLimit = nil
            // A dirty marker or closing an unrelated tab should not snap
            // back to the selected document while browsing distant tabs.
            updateViewport(revealActive: wasVisible || oldValue.count < tabs.count)
        }
    }

    /// Space reserved for the traffic lights.
    var leadingInset: CGFloat = 84 {
        didSet { updateViewport(revealActive: true) }
    }

    private var hoverIndex: Int?
    private var dragStart: (index: Int, point: NSPoint)?
    private var dragPoint: NSPoint?
    private var dragDestination: Int?
    private var scrollTimer: Timer?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        NotificationCenter.default.addObserver(self, selector: #selector(chromeSettingsChanged),
                                               name: .lightningTextSettingsChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(rebuildPlugins),
                                               name: .pluginsChanged, object: PluginLibrary.shared)
        NotificationCenter.default.addObserver(self, selector: #selector(rebuildPlugins),
                                               name: .pluginIconOrderChanged, object: SettingsStore.shared)
        rebuildPlugins()
    }

    required init?(coder: NSCoder) { fatalError() }
    deinit {
        scrollTimer?.invalidate()
        NotificationCenter.default.removeObserver(self)
    }
    private var trackingArea: NSTrackingArea?
    private var tooltipTexts: [NSView.ToolTipTag: String] = [:]
    private let tabHeight: CGFloat = 30
    private let arrowWidth: CGFloat = 28
    private let creationButtonWidth: CGFloat = 30
    let windowDragView = WindowDragView()
    private let trailingDragWidth: CGFloat = 60
    // Unscrolled tab coordinates. Draw, hit testing, close buttons and path
    // tooltips all use the same translation into the visible strip.
    private var tabRects: [NSRect] = []
    private var naturalWidths: [CGFloat] = []
    private var naturalWidth: CGFloat = 0
    private var widthLimit: CGFloat?
    private var viewport: NSRect = .zero
    private var scrollOffset: CGFloat = 0
    private var contentWidth: CGFloat { tabRects.last?.maxX ?? 0 }
    private var maximumOffset: CGFloat { max(0, contentWidth - viewport.width) }
    private lazy var leftArrow = makeArrow("chevron.left", label: "Scroll tabs left")
    private lazy var rightArrow = makeArrow("chevron.right", label: "Scroll tabs right")
    private(set) lazy var newTabButton = makeNewTabButton()
    private(set) var previewButton: NSButton?
    private(set) lazy var creationButtons = [newTabButton]
    private(set) lazy var splitButton: NSButton = {
        let button = makeArrow("rectangle.split.2x1", label: "Split Editor")
        button.action = #selector(toggleSplit)
        button.symbolConfiguration = .init(pointSize: 14, weight: .medium)
        return button
    }()
    var splitActive = false {
        didSet {
            guard splitActive != oldValue else { return }
            splitButton.image = NSImage(systemSymbolName: splitActive ? "rectangle.split.2x1.fill" : "rectangle.split.2x1",
                                        accessibilityDescription: nil)
            updateAppearance()
        }
    }
    private var previewActive = false

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func makeArrow(_ symbol: String, label: String, pluginIcon: Bool = false) -> NSButton {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)!
        let button = pluginIcon ? PluginIconButton(frame: .zero) : NSButton(frame: .zero)
        button.image = image
        button.target = self
        button.action = #selector(scrollTabs(_:))
        button.symbolConfiguration = .init(pointSize: 12, weight: .semibold)
        button.isBordered = false
        button.title = ""
        button.imagePosition = .imageOnly
        button.contentTintColor = Theme.shared.chromeColor("tabActiveForeground")
        button.refusesFirstResponder = true
        button.toolTip = label
        button.setAccessibilityLabel(label)
        addSubview(button)
        return button
    }

    private func makeNewTabButton() -> NSButton {
        let button = makeArrow("plus", label: "New Tab")
        button.action = #selector(newTab)
        button.symbolConfiguration = .init(pointSize: 14, weight: .medium)
        return button
    }

    @objc private func newTab() {
        delegate?.tabBarDidRequestNewTab()
    }

    func setPreview(available: Bool, active: Bool) {
        guard available != (previewButton != nil) || active != previewActive else { return }
        previewActive = active
        if available {
            let button = previewButton ?? makeArrow("eye", label: "Show Preview")
            button.action = #selector(togglePreview)
            button.symbolConfiguration = .init(pointSize: 14, weight: .medium)
            button.image = NSImage(systemSymbolName: active ? "eye.slash" : "eye", accessibilityDescription: nil)
            previewButton = button
        } else {
            previewButton?.removeFromSuperview()
            previewButton = nil
        }
        updateViewport(revealActive: true)
    }

    @objc private func togglePreview() {
        delegate?.tabBarDidTogglePreview()
    }

    @objc private func toggleSplit() {
        delegate?.toggleSplit(splitButton)
    }

    private var pluginCapacity = -1
    private var overflowPlugins: [InstalledPlugin] = []
    private var iconOrder: [String] {
        let available = PluginLibrary.shared.plugins.filter { !$0.manifest.isText }.map(\.id)
        var remaining = Set(available)
        let saved = SettingsStore.shared.settings.pluginIconOrder.filter { remaining.remove($0) != nil }
        return saved + available.filter { remaining.contains($0) }
    }

    @objc private func rebuildPlugins() {
        pluginCapacity = -1
        updateViewport(revealActive: true)
    }

    private func buildPluginButtons(capacity: Int) {
        pluginCapacity = capacity
        for case let button as PluginIconButton in creationButtons { button.cancelPress() }
        for button in creationButtons.dropFirst() { button.removeFromSuperview() }
        creationButtons = [newTabButton]
        let library = PluginLibrary.shared
        let enabled = library.plugins.filter { $0.enabled && !$0.manifest.isText }
        let byID = Dictionary(uniqueKeysWithValues: enabled.map { ($0.id, $0) })
        let order = iconOrder
        let plugins = order.compactMap { byID[$0] }
        let pinned = plugins.filter(\.pinned)
        let needsMenu = pinned.count > capacity || pinned.count < enabled.count
        let visible = Set(pinned.prefix(capacity - (needsMenu ? 1 : 0)).map(\.id))
        for id in order {
            guard visible.contains(id), let plugin = byID[id] else { continue }
            let button = makeArrow("puzzlepiece", label: plugin.title, pluginIcon: true)
            button.identifier = .init(id)
            if plugin.isAI { (button as? PluginIconButton)?.observeAI() }
            button.image = library.image(plugin)
            button.symbolConfiguration = .init(pointSize: 15, weight: .medium)
            button.action = #selector(createPlugin(_:))
            let menu = NSMenu()
            let actions = [
                (T("Hide", "隐藏"), "eye.slash", #selector(hideIcon(_:))),
                (T("Disable", "禁用"), "nosign", #selector(disableIcon(_:))),
                (T("View Settings…", "查看配置"), "gearshape", #selector(configureIcon(_:)))
            ]
            for (title, symbol, action) in actions {
                let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
                item.target = self
                item.identifier = .init(id)
                item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            }
            button.menu = menu
            creationButtons.append(button)
        }
        overflowPlugins = plugins.filter { !visible.contains($0.id) }
        if !overflowPlugins.isEmpty {
            let button = makeArrow("ellipsis", label: L("Plug-ins"))
            button.action = #selector(pluginMenu(_:))
            creationButtons.append(button)
        }
    }

    // Pinning is the user's choice. A narrow window can temporarily move a
    // pinned icon to the overflow menu without changing that choice.
    private func pluginVisibilityMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let library = PluginLibrary.shared
        let plugins = Dictionary(uniqueKeysWithValues: library.plugins.map { ($0.id, $0) })
        for id in iconOrder {
            guard let plugin = plugins[id] else { continue }
            let item = menu.addItem(withTitle: plugin.title, action: #selector(toggleIcon(_:)), keyEquivalent: "")
            item.identifier = .init(id)
            item.target = self
            item.image = library.image(plugin)
            item.isEnabled = plugin.enabled
            item.state = plugin.enabled && plugin.pinned ? .on : .off
        }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        let manage = menu.addItem(withTitle: T("Manage Plug-ins…", "插件管理…"),
                                  action: #selector(managePlugins), keyEquivalent: "")
        manage.target = self
        manage.image = NSImage(systemSymbolName: "puzzlepiece", accessibilityDescription: nil)
        return menu
    }

    @objc private func managePlugins() {
        delegate?.tabBarDidRequestPluginManager()
    }

    private func setIconVisible(_ visible: Bool, for item: NSMenuItem) {
        let library = PluginLibrary.shared
        guard let id = item.identifier?.rawValue, let plugin = library.enabled(id),
              plugin.pinned != visible else { return }
        do { try library.update(id) { $0.pinned = visible } }
        catch { NSAlert(error: error).runModal() }
    }

    @objc private func hideIcon(_ sender: NSMenuItem) {
        setIconVisible(false, for: sender)
    }

    @objc private func toggleIcon(_ sender: NSMenuItem) {
        setIconVisible(sender.state != .on, for: sender)
    }

    @objc private func configureIcon(_ sender: NSMenuItem) {
        guard let id = sender.identifier?.rawValue else { return }
        if let plugin = PluginLibrary.shared.enabled(id) { PluginOptionsPanel.edit(plugin) }
    }

    @objc private func disableIcon(_ sender: NSMenuItem) {
        guard let id = sender.identifier?.rawValue else { return }
        do { try PluginLibrary.shared.update(id) { $0.enabled = false } }
        catch { NSAlert(error: error).runModal() }
    }

    func commitIconOrder(_ ids: [String]) {
        let visible = creationButtons.compactMap { ($0 as? PluginIconButton)?.identifier?.rawValue }
        guard ids != visible, ids.count == visible.count, Set(ids) == Set(visible) else { return }
        // Hidden, unpinned and disabled icons keep their slots for later.
        let changed = Set(ids)
        var reordered = ids.makeIterator()
        let result = iconOrder.map { changed.contains($0) ? reordered.next() ?? $0 : $0 }
        saveIconPreferences { $0.pluginIconOrder = result }
    }

    private func saveIconPreferences(_ change: (inout EditorSettings) -> Void) {
        let store = SettingsStore.shared
        guard !store.update(change) else { return }
        let alert = NSAlert()
        alert.messageText = T("Could not save icon settings", "无法保存图标设置")
        alert.informativeText = store.errorMessage ?? ""
        alert.runModal()
    }

    @objc private func createPlugin(_ sender: NSUserInterfaceItemIdentification) {
        if let id = sender.identifier?.rawValue { delegate?.newPlugin(id) }
    }

    @objc private func pluginMenu(_ sender: NSButton) {
        let menu = NSMenu()
        for plugin in overflowPlugins {
            let item = menu.addItem(withTitle: plugin.title, action: #selector(createPlugin(_:)), keyEquivalent: "")
            item.identifier = .init(plugin.id)
            item.target = self
            item.image = PluginLibrary.shared.image(plugin)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.maxY), in: sender)
    }

    @objc private func chromeSettingsChanged() {
        rebuildPlugins()
    }

    private func updateAppearance() {
        windowDragView.setAccessibilityLabel(L("Move window"))
        var buttons = [(leftArrow, "Scroll tabs left"), (rightArrow, "Scroll tabs right"), (newTabButton, "New Tab")]
        if let previewButton { buttons.append((previewButton, previewActive ? "Back to Editor" : "Show Preview")) }
        buttons.append((splitButton, splitActive ? "Merge Panes" : "Split Editor"))
        for (button, label) in buttons {
            button.contentTintColor = Theme.shared.chromeColor(button === splitButton && splitActive ? "accent" : "tabActiveForeground")
            button.toolTip = L(label)
            button.setAccessibilityLabel(L(label))
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = frame.size != newSize
        super.setFrameSize(newSize)
        if changed { updateViewport(revealActive: true) }
    }

    func revealActiveTab() {
        guard let index = tabs.firstIndex(where: \.isActive), !viewport.contains(tabFrame(at: index)) else { return }
        updateViewport(revealActive: true)
    }

    private func updateViewport(revealActive: Bool) {
        if windowDragView.superview == nil { addSubview(windowDragView) }
        splitButton.frame = NSRect(x: bounds.width - 40, y: bounds.height - tabHeight, width: 34, height: tabHeight)
        let trailing = splitButton.frame.minX - (previewButton == nil ? 0 : 34)
        previewButton?.frame = NSRect(x: trailing, y: bounds.height - tabHeight, width: 34, height: tabHeight)
        windowDragView.frame = NSRect(x: max(leadingInset, trailing - trailingDragWidth), y: 0,
                                     width: min(trailingDragWidth, max(0, trailing - leadingInset)), height: bounds.height)
        let strip = max(0, windowDragView.frame.minX - leadingInset)
        // Leave a usable tab, scroll arrows and the window drag region even in a narrow window.
        let reserved = creationButtonWidth
        let room = max(2, Int((strip - reserved - 2 * arrowWidth - 150) / creationButtonWidth))
        let capacity = min(room, PluginLibrary.shared.plugins.count)
        if capacity != pluginCapacity { buildPluginButtons(capacity: capacity) }
        let available = max(0, strip - CGFloat(creationButtons.count) * creationButtonWidth)
        let overflow = naturalWidth > available
        let inset = overflow ? arrowWidth : 0
        viewport = NSRect(x: leadingInset + inset, y: bounds.height - tabHeight,
                          width: max(0, available - 2 * inset), height: tabHeight)
        // A long title must still leave its close button reachable in a
        // narrow window, even with preview, split and diagram controls.
        let limit = min(230, max(74, viewport.width))
        if widthLimit != limit {
            widthLimit = limit
            var x: CGFloat = 0
            tabRects = naturalWidths.map { natural in
                let width = min(limit, natural)
                defer { x += width }
                return NSRect(x: x, y: 0, width: width, height: tabHeight)
            }
        }
        leftArrow.isHidden = !overflow
        rightArrow.isHidden = !overflow
        if overflow {
            leftArrow.frame = NSRect(x: leadingInset, y: viewport.minY, width: arrowWidth, height: tabHeight)
            rightArrow.frame = NSRect(x: viewport.maxX, y: viewport.minY, width: arrowWidth, height: tabHeight)
        }
        if revealActive, let index = tabs.firstIndex(where: \.isActive) {
            let rect = tabRects[index]
            scrollOffset = min(rect.minX, max(scrollOffset, rect.maxX - viewport.width))
        }
        setScrollOffset(scrollOffset)
        updateAppearance()
    }

    @objc private func scrollTabs(_ sender: NSButton) {
        // Expose the nearest clipped tab without changing the selection.
        if sender === leftArrow {
            setScrollOffset(tabRects.last { $0.minX < scrollOffset }?.minX ?? 0)
        } else if let next = tabRects.first(where: { $0.maxX > scrollOffset + viewport.width }) {
            setScrollOffset(next.maxX - viewport.width)
        }
    }

    private func setScrollOffset(_ offset: CGFloat) {
        scrollOffset = min(maximumOffset, max(0, offset))
        // Creation actions follow the last tab, or stay outside both scroll arrows.
        let start = rightArrow.isHidden ? viewport.minX + contentWidth : rightArrow.frame.maxX
        for case let icon as PluginIconButton in creationButtons { icon.cancelPress() }
        for (index, button) in creationButtons.enumerated() {
            button.frame = NSRect(x: start + CGFloat(index) * creationButtonWidth, y: viewport.minY,
                                  width: creationButtonWidth, height: tabHeight)
            button.isHidden = viewport.width <= 0
        }
        leftArrow.isEnabled = scrollOffset > 0
        rightArrow.isEnabled = scrollOffset < maximumOffset
        hoverIndex = window.flatMap { index(at: convert($0.mouseLocationOutsideOfEventStream, from: nil)) }
        refreshToolTips()
        needsDisplay = true
    }

    private func tabFrame(at index: Int) -> NSRect {
        tabRects[index].offsetBy(dx: viewport.minX - scrollOffset, dy: viewport.minY)
    }

    private func closeRect(in rect: NSRect) -> NSRect? {
        let close = NSRect(x: rect.maxX - 22, y: rect.midY - 7, width: 14, height: 14)
        return viewport.contains(close.insetBy(dx: -2, dy: -2)) ? close : nil
    }

    override func draw(_ dirtyRect: NSRect) {
        let theme = Theme.shared
        theme.chromeColor("tabBarBackground").setFill()
        bounds.fill()
        theme.chromeColor("tabBarBorder").setFill()
        NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()

        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSBezierPath(rect: viewport).addClip()
        let font = Theme.shared.uiFont
        // Paint the proposed order only. Hit testing continues to use the
        // original frames, so unequal widths cannot make the target oscillate.
        var nextX = viewport.minX - scrollOffset
        for position in tabs.indices {
            let index = displayedIndex(at: position)
            let tab = tabs[index]
            var rect = tabFrame(at: index)
            rect.origin.x = nextX
            nextX += rect.width
            if rect.minX >= viewport.maxX { break }
            guard rect.maxX > viewport.minX else { continue }
            let isActive = tab.isActive

            let background: NSColor
            if isActive {
                background = theme.chromeColor("tabActiveBackground")
            } else if dragDestination == nil && hoverIndex == index {
                background = theme.chromeColor("tabHoverBackground")
            } else {
                background = theme.chromeColor("tabInactiveBackground")
            }
            background.setFill()
            let path = NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4)
            path.fill()
            if !isActive {
                // Square off the bottom so inactive tabs sit flush on the bar.
                background.setFill()
                NSRect(x: rect.minX, y: rect.maxY - 4, width: rect.width, height: 4).fill()
                theme.chromeColor("tabSeparator").setFill()
                NSRect(x: rect.maxX - 1, y: rect.minY + 7, width: 1, height: rect.height - 14).fill()
            }

            let textColor = isActive ? theme.chromeColor("tabActiveForeground") : theme.chromeColor("tabInactiveForeground")
            let attributes: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: textColor,
            ]
            let label = tab.isDirty ? "\(tab.title) •" : tab.title
            let attributed = NSAttributedString(string: label, attributes: attributes)
            let size = attributed.size()
            var textX = rect.minX + 12
            if tab.changedOnDisk {
                let mark = NSRect(x: textX - 3, y: rect.midY - 3.5, width: 7, height: 7)
                NSColor.systemOrange.setFill()
                NSBezierPath(ovalIn: mark).fill()
                textX += 11
            }
            if let right = tab.rightPane {
                let glyph = NSRect(x: textX - 3, y: rect.midY - 5, width: 13, height: 10)
                (isActive ? theme.chromeColor("accent") : textColor).set()
                NSBezierPath(roundedRect: glyph, xRadius: 1.5, yRadius: 1.5).stroke()
                NSRect(x: glyph.minX + (right ? 7 : 1), y: glyph.minY + 1, width: 5, height: 8).fill()
                textX += 16
            }
            let maxWidth = rect.maxX - textX - 22
            if size.width > maxWidth {
                let truncated = NSMutableAttributedString(attributedString: attributed)
                let paragraph = NSMutableParagraphStyle()
                paragraph.lineBreakMode = .byTruncatingMiddle
                truncated.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: truncated.length))
                truncated.draw(in: NSRect(x: textX, y: rect.minY + (rect.height - size.height) / 2, width: maxWidth, height: size.height))
            } else {
                attributed.draw(at: NSPoint(x: textX, y: rect.minY + (rect.height - size.height) / 2))
            }

            // Sublime only shows the close affordance on the active tab or
            // while hovering.
            if dragDestination == nil, isActive || hoverIndex == index, let closeRect = closeRect(in: rect) {
                let closeColor = isActive
                    ? theme.chromeColor("tabActiveForeground").withAlphaComponent(hoverIndex == index ? 1.0 : 0.6)
                    : theme.chromeColor("tabInactiveForeground").withAlphaComponent(0.9)
                drawClose(in: closeRect, color: closeColor)
            }

            let edge = isActive ? "tabActiveBackground" : "tabBarBorder"
            theme.chromeColor(edge).setFill()
            NSRect(x: rect.minX, y: bounds.height - 1, width: rect.width, height: 1).fill()
            if position == dragDestination {
                theme.chromeColor("accent").setFill()
                NSRect(x: rect.minX, y: rect.maxY - 3, width: rect.width, height: 3).fill()
            }
            if rect.minX < viewport.minX || rect.maxX > viewport.maxX {
                let left = rect.minX < viewport.minX
                let x = left ? viewport.minX : viewport.maxX
                let color = theme.chromeColor("tabBarBackground")
                let fade = NSGradient(starting: color, ending: color.withAlphaComponent(0))
                fade?.draw(from: NSPoint(x: x, y: 0), to: NSPoint(x: x + (left ? 14 : -14), y: 0), options: [])
            }
        }
    }

    private func drawClose(in rect: NSRect, color: NSColor) {
        let path = NSBezierPath()
        let inset: CGFloat = 3.5
        path.move(to: NSPoint(x: rect.minX + inset, y: rect.minY + inset))
        path.line(to: NSPoint(x: rect.maxX - inset, y: rect.maxY - inset))
        path.move(to: NSPoint(x: rect.maxX - inset, y: rect.minY + inset))
        path.line(to: NSPoint(x: rect.minX + inset, y: rect.maxY - inset))
        path.lineWidth = 1.2
        color.setStroke()
        path.stroke()
    }

    private func tabWidth(for tab: Tab, font: NSFont) -> CGFloat {
        let label = tab.isDirty ? "\(tab.title) •" : tab.title
        let width = (label as NSString).size(withAttributes: [.font: font]).width
        return min(230, max(74, ceil(width) + 46 + (tab.rightPane == nil ? 0 : 16) + (tab.changedOnDisk ? 11 : 0)))
    }

    // MARK: - Tooltips

    private func refreshToolTips() {
        for tag in tooltipTexts.keys { removeToolTip(tag) }
        tooltipTexts.removeAll()
        guard !viewport.isEmpty else { return }
        for (index, tab) in tabs.enumerated() where !tab.tooltip.isEmpty {
            let rect = tabFrame(at: index).intersection(viewport)
            guard !rect.isEmpty else { continue }
            let tag = addToolTip(rect, owner: self, userData: nil)
            tooltipTexts[tag] = tab.tooltip
        }
    }

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag,
              point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        tooltipTexts[tag] ?? ""
    }

    /// The text a tooltip over `point` would show, `nil` where there is none.
    func tooltipText(at point: NSPoint) -> String? {
        guard let index = index(at: point), tabs.indices.contains(index) else { return nil }
        let text = tabs[index].tooltip
        return text.isEmpty ? nil : text
    }

    /// Number of registered tooltip areas; used by `--chrometest`.
    var tooltipAreaCount: Int { tooltipTexts.count }

    /// Frame of a tab in bar coordinates; used by `--chrometest`.
    func tabFrameForTesting(at index: Int) -> NSRect {
        tabRects.indices.contains(index) ? tabFrame(at: index) : .zero
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        if let index = index(at: point) { return delegate?.tabBar(menuFor: index) }
        guard bounds.contains(point), let lastButton = creationButtons.last,
              point.x >= lastButton.frame.maxX,
              point.x < (previewButton ?? splitButton).frame.minX else { return nil }
        return pluginVisibilityMenu()
    }

    override func mouseDown(with event: NSEvent) {
        endDrag()
        if event.modifierFlags.contains(.control) {
            if let menu = menu(for: event) { NSMenu.popUpContextMenu(menu, with: event, for: self) }
            return
        }
        let point = convert(event.locationInWindow, from: nil)
        guard let index = index(at: point) else {
            guard bounds.contains(point), point.x >= leadingInset,
                  !subviews.contains(where: { $0 is NSButton && !$0.isHidden && $0.frame.contains(point) }) else { return }
            windowDragView.handleTitleBarClick(event)
            return
        }
        if let close = closeRect(in: tabFrame(at: index)), close.insetBy(dx: -2, dy: -2).contains(point) {
            delegate?.tabBar(didClose: index)
        } else {
            delegate?.tabBar(didSelect: index)
            dragStart = (index, point)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStart, tabs.count > 1 else { return }
        let point = convert(event.locationInWindow, from: nil)
        guard dragPoint != nil || abs(point.x - start.point.x) >= 4 else { return }
        dragPoint = point
        updateDragDestination()
        if scrollTimer == nil, maximumOffset > 0 {
            let timer = Timer(timeInterval: 0.08, repeats: true) { [weak self] _ in
                guard let self, let point = self.dragPoint, self.dragDestination != nil else { return }
                let delta: CGFloat = point.x < self.viewport.minX + 16 ? -32 : (point.x > self.viewport.maxX - 16 ? 32 : 0)
                let offset = min(self.maximumOffset, max(0, self.scrollOffset + delta))
                if offset != self.scrollOffset {
                    self.setScrollOffset(offset)
                    self.updateDragDestination()
                }
            }
            scrollTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    func displayedIndex(at position: Int) -> Int {
        guard let from = dragStart?.index, let to = dragDestination else { return position }
        if position == to { return from }
        if position >= from && position < to { return position + 1 }
        if position <= from && position > to { return position - 1 }
        return position
    }

    private func updateDragDestination() {
        defer { needsDisplay = true }
        // Allow the pointer to drift above the window during a horizontal drag.
        let dragArea = NSRect(x: leadingInset, y: bounds.minY - tabHeight,
                              width: max(0, windowDragView.frame.minX - leadingInset), height: bounds.height + tabHeight + 16)
        guard let point = dragPoint, dragArea.contains(point) else {
            dragDestination = nil
            return
        }
        let x = min(viewport.maxX, max(viewport.minX, point.x)) - viewport.minX + scrollOffset
        // Either half of the adjacent tab is a valid drop target.
        dragDestination = tabRects.firstIndex { x < $0.maxX } ?? tabs.count - 1
    }

    override func mouseUp(with event: NSEvent) {
        guard let start = dragStart else { return }
        let point = convert(event.locationInWindow, from: nil)
        // Fast gestures can arrive without an intermediate drag event.
        if dragPoint != nil || abs(point.x - start.point.x) >= 4 {
            dragPoint = point
            updateDragDestination()
        }
        let destination = dragDestination
        endDrag()
        guard let destination else { return }
        if destination != start.index { delegate?.tabBar(moveFrom: start.index, to: destination) }
        revealActiveTab()
    }

    private func endDrag() {
        scrollTimer?.invalidate()
        scrollTimer = nil
        dragStart = nil
        dragPoint = nil
        dragDestination = nil
        needsDisplay = true
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let index = index(at: point)
        if index != hoverIndex {
            hoverIndex = index
            needsDisplay = true
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds,
                                  options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseExited(with event: NSEvent) {
        hoverIndex = nil
        needsDisplay = true
    }

    private func index(at point: NSPoint) -> Int? {
        // The title bar has a small gap above the painted tabs. Extend their
        // hit area through it, keeping the close buttons at their drawn size.
        guard bounds.contains(point), point.x >= viewport.minX, point.x < viewport.maxX else { return nil }
        let x = point.x - viewport.minX + scrollOffset
        return tabRects.firstIndex { x >= $0.minX && x < $0.maxX }
    }
}

final class SyntaxButton: NSButton {
    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func draw(_ dirtyRect: NSRect) {
        let theme = Theme.shared
        let color = theme.chromeColor("statusBarForeground")
        if isHighlighted {
            theme.chromeColor("accent").withAlphaComponent(0.2).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 0, dy: 2), xRadius: 4, yRadius: 4).fill()
        }
        let attrs: [NSAttributedString.Key: Any] = [.font: theme.uiFont, .foregroundColor: color]
        let height = (title as NSString).size(withAttributes: attrs).height
        (title as NSString).draw(at: NSPoint(x: 6, y: floor(bounds.midY - height / 2)), withAttributes: attrs)
        let arrow = NSBezierPath()
        let x = bounds.maxX - 10, y = bounds.midY.rounded()
        let dy: CGFloat = isFlipped ? 1.5 : -1.5
        arrow.move(to: NSPoint(x: x - 3, y: y - dy))
        arrow.line(to: NSPoint(x: x, y: y + dy))
        arrow.line(to: NSPoint(x: x + 3, y: y - dy))
        arrow.lineWidth = 1.3
        arrow.lineJoinStyle = .round
        arrow.lineCapStyle = .round
        color.setStroke()
        arrow.stroke()
    }
}

final class StatusBarView: NSView {
    let consoleButton = ConsoleButton()
    let syntaxButton = SyntaxButton()
    var syntaxName: String? {
        didSet {
            guard syntaxName != oldValue else { return }
            needsLayout = true
            needsDisplay = true
        }
    }
    private(set) var cancelUploadButton: NSButton?
    private var uploadText: String?
    private(set) var uploadFraction: CGFloat = 0
    func showUpload(_ text: String?, fraction: CGFloat = 0, target: MainWindowController? = nil) {
        uploadText = text
        uploadFraction = min(1,max(0,fraction))
        if text != nil, cancelUploadButton == nil {
            let b = NSButton(title: T("Cancel", "取消"), target: target, action: #selector(MainWindowController.cancelUpload))
            b.bezelStyle = .inline
            b.controlSize = .small
            b.toolTip = T("Cancel upload", "取消上传")
            b.sizeToFit()
            addSubview(b)
            cancelUploadButton = b
        } else if text == nil {
            cancelUploadButton?.removeFromSuperview()
            cancelUploadButton = nil
        }
        needsLayout = true
        needsDisplay = true
    }
    private var consoleWidth: CGFloat { consoleButton.preferredWidth + 6 }
    override func layout() {
        super.layout()
        consoleButton.frame = NSRect(x: bounds.width-consoleWidth, y: 0, width: consoleWidth-6, height: bounds.height)
        syntaxButton.isHidden = syntaxName == nil || uploadText != nil
        if let syntaxName, !syntaxButton.isHidden {
            let title = L(syntaxName)
            syntaxButton.title = title
            syntaxButton.toolTip = L("Syntax Highlighting")
            syntaxButton.setAccessibilityLabel(L("Syntax Highlighting") + " · " + title)
            let width = ceil((title as NSString).size(withAttributes: [.font: Theme.shared.uiFont]).width) + 24
            syntaxButton.frame = NSRect(x: consoleButton.frame.minX - width - 6, y: 0, width: width, height: bounds.height)
            syntaxButton.needsDisplay = true
        }
        if let b = cancelUploadButton {
            b.setFrameOrigin(NSPoint(x: consoleButton.frame.minX - b.frame.width - 6, y: floor((bounds.height-b.frame.height)/2)))
        }
        consoleButton.setAccessibilityLabel(consoleButton.caption)
        consoleButton.toolTip = T("Toggle Console", "显示或收起控制台")
    }
    var leftText: String = "" { didSet { needsDisplay = true } }
    var compactText: String = "" { didSet { needsDisplay = true } }

    func contentLayout() -> (text: String, left: NSRect, right: [(text: String, rect: NSRect)]) {
        if let uploadText, let b = cancelUploadButton {
            let height = Theme.shared.uiLineHeight + 2
            return (uploadText, NSRect(x: 12, y: (bounds.height-height)/2,
                                       width: max(0,bounds.width-consoleWidth-b.frame.width-24), height: height), [])
        }
        let leftText = Localizer.status(self.leftText)
        let compactText = Localizer.status(self.compactText)
        let font = Theme.shared.uiFont
        func measure(_ text: String) -> NSSize { (text as NSString).size(withAttributes: [.font: font]) }
        let full = measure(leftText)
        let compact = compactText.isEmpty ? leftText : compactText
        let controls = consoleWidth + (syntaxButton.isHidden ? 0 : syntaxButton.frame.width + 2)
        let available = max(0, bounds.width - 24 - controls)
        let text = full.width > available * 0.72 ? compact : leftText
        let size = measure(text)
        var budget = max(0, available - size.width - 18)
        var x = bounds.width - 12 - controls
        var right: [(text: String, rect: NSRect)] = []
        for source in items {
            let item = L(source)
            let size = measure(item)
            guard size.width + 14 <= budget else { continue }
            x -= size.width
            right.append((item, NSRect(x: x, y: (bounds.height - size.height) / 2 - 1, width: size.width, height: size.height + 2)))
            x -= 14
            budget -= size.width + 14
        }
        let rect = NSRect(x: 12, y: (bounds.height - size.height) / 2 - 1,
                          width: max(0, x - 12), height: size.height + 2)
        return (text, rect, right)
    }
    var items: [String] = [] { didSet { needsDisplay = true } }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let theme = Theme.shared
        theme.chromeColor("statusBarBackground").setFill()
        bounds.fill()
        theme.chromeColor("statusBarBorder").setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()

        if let b = cancelUploadButton {
            theme.chromeColor("accent").setFill()
            NSRect(x: 0, y: 0, width: max(0,b.frame.minX)*uploadFraction, height: 2).fill()
        }
        let font = Theme.shared.uiFont
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: theme.chromeColor("statusBarForeground"),
        ]
        let layout = contentLayout()
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        var leftAttributes = attributes
        leftAttributes[.paragraphStyle] = paragraph
        NSAttributedString(string: layout.text, attributes: leftAttributes).draw(in: layout.left)
        for entry in layout.right {
            NSAttributedString(string: entry.text, attributes: attributes).draw(in: entry.rect)
        }
    }
}
