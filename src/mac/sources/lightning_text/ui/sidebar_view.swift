import AppKit

final class SidebarList: NSView, NSMenuDelegate, NSTextFieldDelegate {
    enum Row {
        case header(String)
        case tab(index: Int, title: String, dirty: Bool, active: Bool)
        case folder(ProjectTree.Folder)
        case file(url: URL, title: String, detail: String)
    }
    private enum Item {
        case folder(ProjectTree.Folder)
        case file(Int)
        case remote(URL)
    }

    var onSelect: ((Row) -> Void)?
    var onSearch: ((URL) -> Void)?
    var onResize: (() -> Void)?
    private var rowHeight: CGFloat { max(22, Theme.shared.uiLineHeight + 6) }
    private var hoverRow: Int?
    private var keyboardRow: Int? { didSet { needsDisplay = true } }
    private var rows: [Row] = []
    private var tabsExpanded = true
    private var tabRows: Int { tabsExpanded ? rows.count : min(rows.count, 1) }
    private var tree: ProjectTree?
    private var items: [Item] = []
    weak var ssh: SSHFolder? { didSet { rebuildTree() } }
    func reloadSSH() { rebuildTree() }
    private var expanded = Set<URL>()
    private var rootURL: URL?
    private(set) var selectedURL: URL?
    var rowCount: Int { tabRows + items.count }
    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: 12 + CGFloat(rowCount) * rowHeight)
    }

    func update(rows: [Row], tree: ProjectTree?, selected: URL?) {
        if rows.count != self.rows.count {
            keyboardRow = nil
            finishRename(save: false)
        }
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

    // Refreshes keep disclosure state. An explicit close should forget it.
    func forgetLocalFolder() {
        rootURL = nil
        expanded.removeAll()
        contextURL = nil
    }

    // Ordinary layout, tab changes and typing never walk the project tree.
    private func rebuildTree() {
        finishRename(save: false)
        keyboardRow = nil
        items.removeAll(keepingCapacity: tree != nil || ssh != nil)
        func append(_ folder: ProjectTree.Folder) {
            items.append(.folder(folder))
            guard expanded.contains(folder.url) else { return }
            for child in folder.folders { append(child) }
            for index in folder.files { items.append(.file(index)) }
        }
        if let ssh {
            func remote(_ url: URL, _ depth: Int) {
                items.append(.folder(ProjectTree.Folder(url: url, depth: depth)))
                guard ssh.expanded.contains(url) else { return }
                for child in ssh.children[url] ?? [] {
                    if child.hasDirectoryPath { remote(child, depth + 1) }
                    else { items.append(.remote(child)) }
                }
            }
            remote(ssh.root, 0)
        }
        if let tree { append(tree.root) }
        hoverRow = nil
        invalidateIntrinsicContentSize()
        needsDisplay = true
        onResize?()
    }

    func expandToFile(_ index: Int) -> NSRect? {
        guard let tree, tree.files.indices.contains(index) else { return nil }
        let file = tree.files[index]
        var parent = tree.root.url
        var changed = expanded.insert(parent).inserted
        for folder in file.directory.split(separator: "/") {
            parent = parent.appendingPathComponent(String(folder), isDirectory: true)
            if expanded.insert(parent).inserted { changed = true }
        }
        if changed { rebuildTree() }
        guard let position = items.firstIndex(where: {
            if case .file(let i) = $0 { return i == index }
            return false
        }) else { return nil }
        selectedURL = file.url
        needsDisplay = true
        if window?.firstResponder === self { keyboardRow = tabRows + position }
        return rect(for: tabRows + position)
    }

    override var acceptsFirstResponder: Bool { true }

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        keyboardRow = (0..<tabRows).first {
            if case .tab(_, _, _, true) = rows[$0] { return true }
            return false
        } ?? 0
        return true
    }

    override func resignFirstResponder() -> Bool {
        keyboardRow = nil
        return super.resignFirstResponder()
    }

    override func keyDown(with event: NSEvent) {
        guard rowCount > 0, event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else {
            super.keyDown(with: event)
            return
        }
        let current = min(keyboardRow ?? 0, rowCount - 1)
        switch event.keyCode {
        case 125, 126:
            let next = max(0, min(rowCount - 1, current + (event.keyCode == 125 ? 1 : -1)))
            keyboardRow = next
            scrollToVisible(rect(for: next))
        case 36, 76:
            activate(current, clicks: 1)
            if window?.firstResponder === self { keyboardRow = current }
        default: super.keyDown(with: event)
        }
    }

    private func row(at index: Int) -> Row {
        if index < tabRows { return rows[index] }
        switch items[index - tabRows] {
        case .folder(let folder): return .folder(folder)
        case .remote(let url):
            let path = String(url.deletingLastPathComponent().path.dropFirst(ssh?.root.path.count ?? 0))
            return .file(url: url, title: url.lastPathComponent, detail: path)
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
            defer {
                if keyboardRow == index {
                    theme.chromeColor("accent").setStroke()
                    NSBezierPath(roundedRect: frame.insetBy(dx: 5.5, dy: 0.5), xRadius: 5, yRadius: 5).stroke()
                }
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
                background(active: contextURL == folder.url || dropIndex == index)
                if dropIndex == index {
                    theme.chromeColor("accent").setStroke()
                    let outline = NSBezierPath(roundedRect: frame.insetBy(dx: 5, dy: 1), xRadius: 5, yRadius: 5)
                    outline.lineWidth = 1.5
                    outline.stroke()
                }
                let remote = folder.url.isFileURL ? nil : ssh
                let expanded = remote?.expanded.contains(folder.url) ?? expanded.contains(folder.url)
                let x = indent(folder.depth)
                symbol(expanded ? "chevron.down" : "chevron.right", x: x + 15, size: 9, tint: muted)
                let server = remote != nil && folder.depth == 0
                let prefix = ssh != nil && folder.depth == 0 ? T("Local · ", "本地 · ") : ""
                let name = server ? (remote?.title ?? "") : prefix + folder.url.lastPathComponent
                let loading = remote?.loading.contains(folder.url) == true
                symbol(server ? "network" : (expanded ? "folder.fill" : "folder"), x: x + 33, size: 13,
                       tint: server ? theme.chromeColor("accent") : muted)
                label(name + (loading ? " …" : ""), x: x + 46,
                      font: folder.depth == 0 ? .systemFont(ofSize: theme.uiFont.pointSize, weight: .semibold) : theme.uiFont,
                      color: regular)
            case .file(let url, let title, let path):
                let x = indent(path.split(separator: "/").count + 1)
                let selected = url == (contextURL ?? selectedURL)
                background(active: selected)
                symbol("doc", x: x + 33, size: 12, tint: muted)
                label(title, x: x + 46, font: theme.uiFont, color: selected ? theme.chromeColor("sidebarHeading") : regular)
            }
        }
    }

    private func itemURL(_ index: Int) -> URL? {
        guard index >= 0, index < rowCount else { return nil }
        switch row(at: index) {
        case .tab(let i, _, _, _) where openPaths.indices.contains(i): return openPaths[i]
        case .file(let url, _, _): return url
        case .folder(let folder): return folder.url
        default: return nil
        }
    }

    private var press: (url: URL, origin: NSPoint)?
    private var dragging = false
    private var dropIndex: Int?
    private var renameField: NSTextField?
    private var renameURL: URL?
    private var contextURL: URL?
    var onAction: ((SidebarAction, URL) -> Void)?
    var fileClipboard = NSPasteboard.general
    var openPaths: [URL?] = []
    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(nil)
        let point = convert(event.locationInWindow, from: nil)
        guard let i = index(at: point.y) else { return }
        if event.modifierFlags.contains(.control) {
            if let m = menu(for: event) { NSMenu.popUpContextMenu(m, with: event, for: self) }
            return
        }
        if event.clickCount == 1, let url = itemURL(i), let root = tree?.root.url,
           url.isFileURL, url != root, SidebarFiles.includes(root, url) {
            press = (url, point)
            contextURL = url
            needsDisplay = true
            return
        }
        activate(i, clicks: event.clickCount)
    }

    private func activate(_ i: Int, clicks: Int) {
        switch row(at: i) {
        case .header:
            guard clicks == 1 else { return }
            tabsExpanded.toggle()
            invalidateIntrinsicContentSize()
            needsDisplay = true
            onResize?()
        case .folder(let folder):
            guard clicks == 1 else { return }
            if !folder.url.isFileURL {
                ssh?.toggle(folder.url)
                return
            }
            if !expanded.insert(folder.url).inserted { expanded.remove(folder.url) }
            rebuildTree()
        case let selected: onSelect?(selected)
        }
    }

    private func targetIndex(_ point: NSPoint, source: URL) -> Int? {
        guard bounds.contains(point), let i = index(at: point.y), let target = itemURL(i),
              target.isFileURL, target.hasDirectoryPath, target.path != source.deletingLastPathComponent().path,
              !SidebarFiles.includes(source, target) else { return nil }
        return i
    }

    override func mouseDragged(with event: NSEvent) {
        guard let press else { return }
        let p = convert(event.locationInWindow, from: nil)
        guard dragging || hypot(p.x - press.origin.x, p.y - press.origin.y) >= 5 else { return }
        dragging = true
        autoscroll(with: event)
        dropIndex = targetIndex(convert(event.locationInWindow, from: nil), source: press.url)
        (dropIndex == nil ? NSCursor.operationNotAllowed : NSCursor.closedHand).set()
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let press else { return }
        let p = convert(event.locationInWindow, from: nil)
        let moved = dragging
        self.press = nil
        contextURL = nil
        dragging = false
        dropIndex = nil
        NSCursor.arrow.set()
        needsDisplay = true
        if moved, let i = targetIndex(p, source: press.url), let folder = itemURL(i) {
            onAction?(.move(folder), press.url)
        } else if !moved, let i = index(at: p.y), itemURL(i) == press.url {
            activate(i, clicks: 1)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let i = index(at: convert(event.locationInWindow, from: nil).y) else { return nil }
        guard let url = itemURL(i) else { return nil }
        contextURL = url
        needsDisplay = true
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        func add(_ action: SidebarAction, _ title: String, _ icon: String? = nil, enabled: Bool = true) {
            let item = menu.addItem(withTitle: title, action: #selector(choose(_:)), keyEquivalent: "")
            if let icon { item.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil) }
            item.target = self
            item.representedObject = (action, url)
            item.tag = i
            item.isEnabled = enabled
        }
        let folder = url.hasDirectoryPath
        if !url.isFileURL {
            guard let ssh, ssh.contains(url) else { return nil }
            if folder {
                add(.newFile, T("New File…", "新建文件…"), "doc.badge.plus")
                add(.newFolder, T("New Folder…", "新建文件夹…"), "folder.badge.plus")
                add(.upload, T("Upload Folder…", "上传本地文件夹…"), "arrow.up.circle", enabled: ssh.owner?.upload == nil)
                add(.refresh, T("Refresh", "刷新"), "arrow.clockwise")
            } else {
                add(.open, L("Open"), "doc")
                add(.monitorTail, T("Monitor from End…", "从尾部监控…"), "waveform.path.ecg")
            }
            menu.addItem(.separator())
            add(.copyPath, L("Copy File Path"), "link")
            if url == ssh.root {
                add(.disconnect, T("Disconnect SSH", "断开 SSH 连接"), "eject")
            } else {
                add(.rename, T("Rename", "重命名"), "pencil")
                add(.trash, T("Delete on Server…", "从服务器删除…"), "trash")
            }
            return menu
        }
        let inTree = tree.map { SidebarFiles.includes($0.root.url, url) } == true
        if folder {
            let item = menu.addItem(withTitle: T("Find in Folder…", "在此文件夹中查找…"),
                                    action: #selector(findInFolder(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = url
            item.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)
            menu.addItem(.separator())
            add(.newFile, T("New File…", "新建文件…"), "doc.badge.plus")
            add(.newFolder, T("New Folder…", "新建文件夹…"), "folder.badge.plus")
        } else {
            add(.open, L("Open"), "doc")
            add(.monitorTail, T("Monitor from End…", "从尾部监控…"), "waveform.path.ecg")
        }
        add(.git, L("Show Git History"))
        menu.addItem(.separator())
        if inTree && url != rootURL { add(.rename, T("Rename", "重命名"), "pencil") }
        add(.copy, L("Copy"), "doc.on.doc")
        add(.copyPath, L("Copy File Path"), "link")
        if inTree {
            add(.paste, L("Paste"), "doc.on.clipboard", enabled: fileClipboard.availableType(from: [.fileURL]) != nil)
        }
        menu.addItem(.separator())
        add(.reveal, L("Reveal in Finder"), "folder")
        if folder { add(.refresh, T("Refresh", "刷新"), "arrow.clockwise") }
        if folder && url == tree?.root.url {
            menu.addItem(.separator())
            add(.closeFolder, T("Close Folder", "关闭文件夹"), "xmark.circle")
        } else if inTree && url != rootURL {
            menu.addItem(.separator())
            add(.trash, T("Move to Trash…", "移到废纸篓…"), "trash")
        }
        return menu
    }

    func menuDidClose(_ menu: NSMenu) {
        contextURL = nil
        needsDisplay = true
    }

    @objc private func choose(_ item: NSMenuItem) {
        guard let (action, url) = item.representedObject as? (SidebarAction, URL) else { return }
        if case .rename = action { beginRename(url, row: item.tag) }
        else { onAction?(action, url) }
    }

    private func beginRename(_ url: URL, row i: Int) {
        guard itemURL(i) == url, url != rootURL else { return }
        finishRename(save: false)
        let depth = url.pathComponents.count - ((url.isFileURL ? rootURL : ssh?.root)?.pathComponents.count ?? 0)
        let left = i < tabRows ? 22 : min(CGFloat(depth) * 14, bounds.width * 0.44) + 42
        var box = rect(for: i)
        box.origin.x = left
        box.size.width = max(48, bounds.width - left - 7)
        let field = NSTextField(frame: box)
        field.stringValue = url.lastPathComponent
        field.font = Theme.shared.uiFont
        field.delegate = self
        field.setAccessibilityLabel(T("Rename", "重命名"))
        renameField = field
        renameURL = url
        addSubview(field)
        scrollToVisible(box)
        field.selectText(nil)
        if !url.hasDirectoryPath {
            let stem = url.deletingPathExtension().lastPathComponent
            field.currentEditor()?.selectedRange = NSRange(location: 0, length: stem.utf16.count)
        }
    }

    private func finishRename(save: Bool) {
        guard let field = renameField, let url = renameURL else { return }
        let name = field.stringValue
        renameField = nil
        renameURL = nil
        field.delegate = nil
        field.removeFromSuperview()
        if save && name != url.lastPathComponent { onAction?(.changeName(name), url) }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        if command == #selector(NSResponder.cancelOperation(_:)) { finishRename(save: false); return true }
        if command == #selector(NSResponder.insertNewline(_:)) { finishRename(save: true); return true }
        return false
    }

    func controlTextDidEndEditing(_ obj: Notification) { finishRename(save: false) }

    func filesChanged(from old: URL?, to next: URL?) {
        if let old {
            let affected = expanded.filter { SidebarFiles.includes(old, $0) }
            expanded.subtract(affected)
            if let next { expanded.formUnion(affected.map { SidebarFiles.relocated($0, from: old, to: next) }) }
        }
        if let next { expanded.insert(next.deletingLastPathComponent()) }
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
    private var offset: CGFloat?
    private weak var trackingWindow: NSWindow?
    private var resizeCursor: NSCursor {
        if #available(macOS 15, *) { return .columnResize }
        return .resizeLeftRight
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func resetCursorRects() { addCursorRect(bounds, cursor: resizeCursor) }
    override func mouseDown(with event: NSEvent) {
        cancelDrag()
        if event.clickCount == 2 {
            resize?(.reset)
            restoreCursor(at: event.locationInWindow)
            return
        }
        offset = (superview?.bounds.width ?? 0) - event.locationInWindow.x
        // The pointer can outrun the moving divider or pass a width limit.
        // Keep AppKit from switching to the cursor of the view underneath.
        if let window, window.areCursorRectsEnabled {
            trackingWindow = window
            window.disableCursorRects()
        }
        resizeCursor.set()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let offset else { return }
        resize?(.drag(event.locationInWindow.x + offset))
        if NSCursor.current != resizeCursor { resizeCursor.set() }
    }

    override func mouseUp(with event: NSEvent) {
        guard offset != nil else { return }
        offset = nil
        resize?(.end)
        restoreCursor(at: event.locationInWindow)
    }

    func cancelDrag() {
        guard offset != nil else { return }
        offset = nil
        resize?(.cancel)
        restoreCursor(at: nil)
    }

    override func viewDidHide() {
        super.viewDidHide()
        cancelDrag()
    }

    private func restoreCursor(at point: NSPoint?) {
        trackingWindow?.enableCursorRects()
        trackingWindow = nil
        if point != nil { superview?.layoutSubtreeIfNeeded() }
        window?.invalidateCursorRects(for: self)
        if let point, !isHiddenOrHasHiddenAncestor, bounds.contains(convert(point, from: nil)) {
            resizeCursor.set()
        } else {
            NSCursor.arrow.set()
        }
    }

    override func draw(_ rect: NSRect) {
        Theme.shared.chromeColor("sidebarBorder").setFill()
        NSRect(x: bounds.maxX - 1, y: 0, width: 1, height: bounds.height).fill()
    }
}

final class SidebarView: NSView {
    private let scrollView = NSScrollView()
    let list = SidebarList()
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
    enum Resize { case drag(CGFloat), end, reset, cancel }
    func cancelResize() { divider.cancelDrag() }
    var onResize: ((Resize) -> Void)?
    let gitButton = FindButton()
    var onGit: (() -> Void)?
    private(set) var gitView: NSView?
    private enum Page { case files, search, git }
    private var page = Page.files
    var showingFiles: Bool { page == .files }
    var showingSearch: Bool { page == .search }
    var showingGit: Bool { page == .git }
    var listForTesting: SidebarList { list }
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.documentView = list
        for view in [scrollView, filesButton, searchButton, gitButton, closeButton, divider] { addSubview(view) }
        gitButton.target = self
        gitButton.action = #selector(showGitPage)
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
        filesButton.toolTip = L("Show Files Panel") + "  ⌃⌘1"
        searchButton.title = T("Search", "搜索")
        searchButton.toolTip = L("Show Search Panel") + "  ⌃⌘2"
        gitButton.title = "Git"
        gitButton.toolTip = L("Show Git Panel") + "  ⌃⌘3"
        gitButton.isOn = showingGit
        filesButton.isOn = showingFiles
        searchButton.isOn = showingSearch
        divider.setAccessibilityLabel(T("Resize Side Bar", "调整侧边栏宽度"))
        divider.toolTip = T("Drag to resize. Double-click to reset.", "拖动调整宽度，双击恢复默认宽度。")
        needsDisplay = true
    }

    @objc private func showSearch() { onSearch?(nil) }

    @objc private func showGitPage() { onGit?() }

    private func select(_ page: Page) {
        self.page = page
        search?.isHidden = !showingSearch
        gitView?.isHidden = !showingGit
        scrollView.isHidden = !showingFiles
        updateHeader()
        needsLayout = true
    }

    @objc func showFiles() {
        select(.files)
        onFiles?()
    }

    func reveal(file index: Int) {
        showFiles()
        scrollToFile(index)
    }

    func scrollToFile(_ index: Int) {
        guard let row = list.expandToFile(index) else { return }
        layoutSubtreeIfNeeded()
        list.scrollToVisible(row)
    }

    func show(_ search: ProjectSearchView) {
        if self.search == nil {
            self.search = search
            addSubview(search, positioned: .below, relativeTo: divider)
        }
        select(.search)
    }

    func showGit(_ view: NSView) {
        if gitView == nil {
            gitView = view
            addSubview(view, positioned: .below, relativeTo: divider)
        }
        select(.git)
    }

    override func layout() {
        super.layout()
        let width = max(1, bounds.width - 5)
        let buttonWidth = min(82, max(1, floor((width - 38) / 3)))
        filesButton.frame = NSRect(x: 7, y: 4, width: buttonWidth, height: headerHeight - 8)
        searchButton.frame = filesButton.frame.offsetBy(dx: buttonWidth + 2, dy: 0)
        gitButton.frame = searchButton.frame.offsetBy(dx: buttonWidth + 2, dy: 0)
        closeButton.frame = NSRect(x: width - 22, y: 5, width: 22, height: 22)
        divider.frame = NSRect(x: width, y: 0, width: 5, height: bounds.height)
        let body = NSRect(x: 0, y: headerHeight, width: width, height: max(0, bounds.height - headerHeight))
        if showingSearch { search?.frame = body }
        else if showingGit { gitView?.frame = body }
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
        list.openPaths = tabs.map { $0.document.url ?? $0.document.remote?.url }
        var rows: [SidebarList.Row] = []
        if !tabs.isEmpty {
            rows.append(.header("Open Files"))
            var seen = Set<String>(), duplicates = Set<String>()
            for tab in tabs where !seen.insert(tab.title).inserted { duplicates.insert(tab.title) }
            for (index, tab) in tabs.enumerated() {
                var title = tab.title
                if duplicates.contains(title), let url = list.openPaths[index] {
                    title += "  ·  " + url.deletingLastPathComponent().lastPathComponent
                }
                rows.append(.tab(index: index, title: title, dirty: tab.document.isDirty, active: index == activeIndex))
            }
        }
        list.update(rows: rows, tree: tree, selected: tabs.indices.contains(activeIndex) ? list.openPaths[activeIndex] : nil)
        needsLayout = true
    }

    func applySettings() {
        updateHeader()
        search?.applySettings()
    }
}
