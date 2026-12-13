import AppKit

final class SidebarList: NSView {
    enum Row {
        case header(String)
        case tab(index: Int, title: String, dirty: Bool, active: Bool)
        case folder(ProjectTree.Folder)
        case file(url: URL, title: String, detail: String)
    }
    private enum Item {
        case folder(ProjectTree.Folder)
        case file(Int)
    }

    var onSelect: ((Row) -> Void)?
    var onSearch: ((URL) -> Void)?
    var onResize: (() -> Void)?
    private var rowHeight: CGFloat { max(22, Theme.shared.uiLineHeight + 6) }
    private var hoverRow: Int?
    private var rows: [Row] = []
    private var tabsExpanded = true
    private var tabRows: Int { tabsExpanded ? rows.count : min(rows.count, 1) }
    private var tree: ProjectTree?
    private var items: [Item] = []
    private var expanded = Set<URL>()
    private var rootURL: URL?
    private var selectedURL: URL?
    var rowCount: Int { tabRows + items.count }
    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: 12 + CGFloat(rowCount) * rowHeight)
    }

    func update(rows: [Row], tree: ProjectTree?, selected: URL?) {
        self.rows = rows
        selectedURL = selected
        if self.tree !== tree {
            self.tree = tree
            if let root = tree?.root.url, root != rootURL {
                rootURL = root
                expanded = [root]
            }
            rebuildTree()
        }
        needsDisplay = true
    }

    // Ordinary layout, tab changes and typing never walk the project tree.
    private func rebuildTree() {
        items.removeAll(keepingCapacity: true)
        func append(_ folder: ProjectTree.Folder) {
            items.append(.folder(folder))
            guard expanded.contains(folder.url) else { return }
            for child in folder.folders { append(child) }
            for index in folder.files { items.append(.file(index)) }
        }
        if let tree { append(tree.root) }
        hoverRow = nil
        invalidateIntrinsicContentSize()
        needsDisplay = true
        onResize?()
    }

    private func row(at index: Int) -> Row {
        if index < tabRows { return rows[index] }
        switch items[index - tabRows] {
        case .folder(let folder): return .folder(folder)
        case .file(let i):
            let file = tree!.files[i]
            return .file(url: file.url, title: file.name, detail: file.directory)
        }
    }

    private func index(at y: CGFloat) -> Int? {
        guard y >= 6 else { return nil }
        let index = Int((y - 6) / rowHeight)
        return index < rowCount ? index : nil
    }

    private func rect(for index: Int) -> NSRect {
        NSRect(x: 0, y: 6 + CGFloat(index) * rowHeight, width: bounds.width, height: rowHeight)
    }

    var rowsForTesting: [Row] { (0..<rowCount).map(row(at:)) }
    func rowFrameForTesting(at index: Int) -> NSRect {
        (0..<rowCount).contains(index) ? rect(for: index) : .zero
    }

    override func draw(_ dirtyRect: NSRect) {
        let theme = Theme.shared
        theme.chromeColor("sidebarBackground").setFill()
        dirtyRect.fill()
        let visible = visibleRect.intersection(dirtyRect)
        guard !visible.isEmpty, let first = index(at: max(6, visible.minY)) else { return }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingMiddle
        let muted = theme.chromeColor("sidebarMutedForeground")
        let regular = theme.chromeColor("sidebarForeground")
        let heading = NSFont.systemFont(ofSize: theme.uiFontSmall.pointSize, weight: .semibold)
        for index in first..<rowCount {
            let frame = rect(for: index)
            if frame.minY >= visible.maxY { break }
            func label(_ name: String, x: CGFloat, font: NSFont, color: NSColor) {
                let value = NSAttributedString(string: name, attributes: [
                    .font: font, .paragraphStyle: style, .foregroundColor: color
                ])
                value.draw(in: NSRect(x: x, y: floor(frame.midY - value.size().height / 2),
                                      width: max(1, frame.width - x - 7), height: rowHeight))
            }
            func symbol(_ name: String, x: CGFloat, size: CGFloat, tint: NSColor) {
                let config = NSImage.SymbolConfiguration(pointSize: size, weight: .medium)
                    .applying(.init(paletteColors: [tint]))
                guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                    .withSymbolConfiguration(config) else { return }
                let point = NSPoint(x: floor(x - image.size.width / 2), y: floor(frame.midY - image.size.height / 2))
                image.draw(in: NSRect(origin: point, size: image.size),
                           from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
            func background(active: Bool = false) {
                guard active || hoverRow == index else { return }
                theme.chromeColor(active ? "sidebarSelection" : "sidebarHover").setFill()
                NSBezierPath(roundedRect: frame.insetBy(dx: 5, dy: 0), xRadius: 5, yRadius: 5).fill()
            }
            func indent(_ depth: Int) -> CGFloat { min(CGFloat(depth) * 14, bounds.width * 0.44) }
            switch row(at: index) {
            case .header(let title):
                background()
                symbol(tabsExpanded ? "chevron.down" : "chevron.right", x: 15, size: 9, tint: muted)
                label(L(title).uppercased(), x: 27, font: heading, color: muted)
            case .tab(_, let title, let dirty, let active):
                background(active: active)
                label(dirty ? "\(title) •" : title, x: 27, font: theme.uiFont,
                      color: active ? theme.chromeColor("sidebarHeading") : regular)
            case .folder(let folder):
                background()
                let expanded = expanded.contains(folder.url)
                let x = indent(folder.depth)
                symbol(expanded ? "chevron.down" : "chevron.right", x: x + 15, size: 9, tint: muted)
                symbol(expanded ? "folder.fill" : "folder", x: x + 33, size: 13, tint: muted)
                label(folder.url.lastPathComponent, x: x + 46,
                      font: folder.depth == 0 ? .systemFont(ofSize: theme.uiFont.pointSize, weight: .semibold) : theme.uiFont,
                      color: regular)
            case .file(let url, let title, let path):
                let x = indent(path.split(separator: "/").count + 1)
                let selected = url == selectedURL
                background(active: selected)
                symbol("doc", x: x + 33, size: 12, tint: muted)
                label(title, x: x + 46, font: theme.uiFont, color: selected ? theme.chromeColor("sidebarHeading") : regular)
            }
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard let i = index(at: convert(event.locationInWindow, from: nil).y) else { return }
        switch row(at: i) {
        case .header:
            if event.clickCount > 1 { return }
            tabsExpanded.toggle()
            invalidateIntrinsicContentSize()
            needsDisplay = true
            onResize?()
        case .folder(let folder):
            if event.clickCount > 1 { return }
            if !expanded.insert(folder.url).inserted { expanded.remove(folder.url) }
            rebuildTree()
        case let selected: onSelect?(selected)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let i = index(at: convert(event.locationInWindow, from: nil).y),
              case .folder(let folder) = row(at: i) else { return nil }
        let menu = NSMenu()
        let item = menu.addItem(withTitle: T("Find in Folder…", "在此文件夹中查找…"),
                                action: #selector(findInFolder(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = folder.url
        return menu
    }

    @objc private func findInFolder(_ item: NSMenuItem) {
        if let url = item.representedObject as? URL { onSearch?(url) }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseMoved(with event: NSEvent) {
        let next = index(at: convert(event.locationInWindow, from: nil).y)
        if next != hoverRow { hoverRow = next; needsDisplay = true }
    }
    override func mouseExited(with event: NSEvent) { hoverRow = nil; needsDisplay = true }
}

private final class SidebarDivider: NSView {
    var resize: ((SidebarView.Resize) -> Void)?
    private var offset: CGFloat = 0
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
    override func mouseDown(with event: NSEvent) {
        offset = (superview?.bounds.width ?? 0) - event.locationInWindow.x
        if event.clickCount == 2 { resize?(.reset) }
    }
    override func mouseDragged(with event: NSEvent) { resize?(.drag(event.locationInWindow.x + offset)) }
    override func mouseUp(with event: NSEvent) { resize?(.end) }
    override func draw(_ rect: NSRect) {
        Theme.shared.chromeColor("sidebarBorder").setFill()
        NSRect(x: bounds.maxX - 1, y: 0, width: 1, height: bounds.height).fill()
    }
}

final class SidebarView: NSView {
    private let scrollView = NSScrollView()
    private let list = SidebarList()
    private let divider = SidebarDivider()
    private let filesButton = FindButton()
    let searchButton = FindButton()
    private var search: ProjectSearchView?
    private var headerHeight: CGFloat { max(34, Theme.shared.uiLineHeight + 15) }
    let closeButton = PanelCloseButton(label: "Close Side Bar", setting: \.showSidebar)
    var onSelectTab: ((Int) -> Void)?
    var onOpenFile: ((URL) -> Void)?
    var onSearch: ((URL?) -> Void)?
    var onFiles: (() -> Void)?
    enum Resize { case drag(CGFloat), end, reset }
    var onResize: ((Resize) -> Void)?
    private(set) var showingSearch = false
    var listForTesting: SidebarList { list }
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.documentView = list
        for view in [scrollView, filesButton, searchButton, closeButton, divider] { addSubview(view) }
        filesButton.target = self
        filesButton.action = #selector(showFiles)
        searchButton.target = self
        searchButton.action = #selector(showSearch)
        list.onSelect = { [weak self] row in
            switch row {
            case .tab(let index, _, _, _): self?.onSelectTab?(index)
            case .file(let url, _, _): self?.onOpenFile?(url)
            default: break
            }
        }
        list.onResize = { [weak self] in self?.needsLayout = true }
        list.onSearch = { [weak self] folder in self?.onSearch?(folder) }
        divider.resize = { [weak self] event in self?.onResize?(event) }
        divider.setAccessibilityRole(.splitter)
        updateHeader()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func updateHeader() {
        filesButton.title = T("Files", "文件")
        searchButton.title = T("Search", "搜索")
        searchButton.toolTip = L("Find in Files…") + "  ⇧⌘F"
        filesButton.isOn = !showingSearch
        searchButton.isOn = showingSearch
        divider.setAccessibilityLabel(T("Resize Side Bar", "调整侧边栏宽度"))
        divider.toolTip = T("Drag to resize. Double-click to reset.", "拖动调整宽度，双击恢复默认宽度。")
        needsDisplay = true
    }

    @objc private func showSearch() { onSearch?(nil) }

    @objc func showFiles() {
        showingSearch = false
        search?.isHidden = true
        scrollView.isHidden = false
        updateHeader()
        onFiles?()
    }

    func show(_ search: ProjectSearchView) {
        if self.search == nil {
            self.search = search
            addSubview(search, positioned: .below, relativeTo: divider)
        }
        showingSearch = true
        scrollView.isHidden = true
        search.isHidden = false
        updateHeader()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let width = max(1, bounds.width - 5)
        let buttonWidth = min(94, max(1, floor((width - 38) / 2)))
        filesButton.frame = NSRect(x: 7, y: 4, width: buttonWidth, height: headerHeight - 8)
        searchButton.frame = filesButton.frame.offsetBy(dx: buttonWidth + 2, dy: 0)
        closeButton.frame = NSRect(x: width - 22, y: 5, width: 22, height: 22)
        divider.frame = NSRect(x: width, y: 0, width: 5, height: bounds.height)
        let body = NSRect(x: 0, y: headerHeight, width: width, height: max(0, bounds.height - headerHeight))
        if showingSearch { search?.frame = body }
        else {
            scrollView.frame = body
            list.frame = NSRect(x: 0, y: 0, width: scrollView.contentSize.width,
                                height: max(scrollView.contentSize.height, list.intrinsicContentSize.height))
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        Theme.shared.chromeColor("sidebarBackground").setFill()
        dirtyRect.fill()
        Theme.shared.chromeColor("sidebarBorder").setFill()
        NSRect(x: 0, y: headerHeight - 1, width: bounds.width, height: 1).fill()
    }

    func reload(tabs: [EditorTab], activeIndex: Int, tree: ProjectTree?) {
        var rows: [SidebarList.Row] = []
        if !tabs.isEmpty {
            rows.append(.header("Open Files"))
            for (index, tab) in tabs.enumerated() {
                rows.append(.tab(index: index, title: tab.document.tabTitle, dirty: tab.document.isDirty, active: index == activeIndex))
            }
        }
        list.update(rows: rows, tree: tree, selected: tabs.indices.contains(activeIndex) ? tabs[activeIndex].document.url : nil)
        needsLayout = true
    }

    func applySettings() {
        updateHeader()
        search?.applySettings()
    }
}
