import AppKit
import UniformTypeIdentifiers

final class EditorTab {
    // Persist the user's choice, never the WebKit view or a rendered copy.
    enum PreviewMode: Codable, Equatable {
        case full
        case live(ratio: CGFloat, collapsed: Bool)
    }
    var previewMode: PreviewMode?

    func restorePreviewMode(_ mode: PreviewMode?) {
        guard let mode else { return }
        if let plugin = document.webDocument?.plugin {
            if plugin.isDrawIO && mode == .full { previewMode = mode }
        } else if DocumentPreview.available(for: document) {
            previewMode = mode
        }
    }

    let document: Document
    let modeID: UUID
    private weak var owner: MainWindowController?
    private(set) var loadedEditor: EditorView?
    var editor: EditorView {
        if let loadedEditor { return loadedEditor }
        let view = EditorView(document: document)
        view.host = owner
        view.scrollY = scrollY
        loadedEditor = view
        return view
    }
    var scrollY: CGFloat = 0
    // Native scroll views need a laid-out viewport before restoring the offset.
    var pendingScrollY: CGFloat?
    let hexEditor: HexEditorView?
    let richEditor: RichTextView?
    let webEditor: WebEditorView?
    let scrollView: NSScrollView?
    var formatting: StructuredFormat?
    var gitDiff: GitDiffView?
    var title: String { gitDiff?.tabTitle ?? document.tabTitle }
    var surface: NSView { gitDiff ?? webEditor ?? scrollView ?? editor }
    var focus: NSView {
        if let gitDiff { return gitDiff }
        if let webEditor { return webEditor.ready ? (webEditor.webView ?? webEditor) : webEditor }
        return richEditor ?? hexEditor ?? editor
    }

    init(document: Document, host: MainWindowController) {
        self.document = document
        self.modeID = document.modeID
        self.document.layout = nil
        self.owner = host
        webEditor = document.webDocument.map { WebEditorView(buffer: $0, document: document, host: host) }
        if let buffer = document.richText {
            let view = RichTextView(buffer: buffer, document: document, host: host, pasteboard: host.pasteboard)
            let scroll = NSScrollView()
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            scroll.backgroundColor = Theme.shared.color("background")
            scroll.documentView = view
            richEditor = view
            scrollView = scroll
            hexEditor = nil
        } else if let buffer = document.binary {
            richEditor = nil
            let grid = HexEditorView(buffer: buffer)
            grid.onChange = { [weak host, weak document] in
                if let document { host?.documentDidChangeText(document) }
            }
            let scroll = NSScrollView()
            scroll.hasVerticalScroller = true
            scroll.hasHorizontalScroller = true
            scroll.autohidesScrollers = true
            scroll.backgroundColor = Theme.shared.color("background")
            scroll.documentView = grid
            hexEditor = grid
            scrollView = scroll
        } else {
            richEditor = nil
            hexEditor = nil
            scrollView = nil
        }
    }
}

private extension EditorTab {
    func restoreSelection(from old: EditorTab) {
        if let binary = document.binary {
            binary.select(old.document.binary?.selection ?? old.document.selections.primary)
        } else if let richEditor {
            let range = old.richEditor?.selectedRange() ?? NSRange(location: old.document.selections.primary.head, length: 0)
            let length = richEditor.string.utf16.count
            let start = min(range.location, length)
            richEditor.setSelectedRange(NSRange(location: start, length: min(range.length, length - start)))
        } else if webEditor == nil {
            if let binary = old.document.binary {
                document.selections.setPrimary(.caret(min(document.length, binary.offset)))
            } else if let rich = old.richEditor {
                document.selections.setPrimary(.caret(min(document.length, rich.selectedRange().location)))
            } else {
                func position(_ offset: Int) -> Int {
                    let line = old.document.lineIndex(for: offset)
                    guard line < document.lineCount else { return document.length }
                    let index = document.offset(line: line, column: old.document.column(of: offset))
                    if index > 0, index < document.length, (0xdc00...0xdfff).contains(document.buffer.unit(at: index)) {
                        return index - 1
                    }
                    return index
                }
                let oldSet = old.document.selections
                document.selections.setMany(oldSet.items.map { Selection(position($0.anchor), position($0.head)) },
                                            primary: oldSet.primaryIndex)
            }
        }
    }

    func restoreScroll(_ point: NSPoint) {
        if let scrollView {
            scrollView.layoutSubtreeIfNeeded()
            let clip = scrollView.contentView
            clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: point, size: clip.bounds.size)).origin)
            scrollView.reflectScrolledClipView(clip)
        } else if webEditor == nil {
            editor.setScroll(y: point.y, x: point.x)
        }
    }
}

/// Content the editor area lives in; flipped so the find panel can sit at the
/// bottom like Sublime's.
final class FlippedContainer: NSView {
    override var isFlipped: Bool { true }
}

final class RootView: NSView {
    weak var controller: MainWindowController?

    // Finder URLs can lack a trailing slash. Inspect metadata only on
    // entry and recheck on drop, before opening anything on disk.
    private func droppedURLs(_ sender: NSDraggingInfo) -> [URL] {
        guard sender.draggingSourceOperationMask.contains(.copy),
              sender.draggingPasteboard.availableType(from: [.fileURL]) != nil,
              let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                  options: [.urlReadingFileURLsOnly: true]) as? [URL] else { return [] }
        return urls.compactMap { url in
            var info = stat()
            guard url.isFileURL, stat(url.path, &info) == 0 else { return nil }
            let kind = info.st_mode & S_IFMT
            // Do not block the document loader on a pipe or device.
            guard kind == S_IFREG || kind == S_IFDIR else { return nil }
            return URL(fileURLWithPath: url.path, isDirectory: kind == S_IFDIR)
        }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        droppedURLs(sender).isEmpty ? [] : .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = droppedURLs(sender)
        guard let controller, !urls.isEmpty else { return false }
        controller.open(urls: urls)
        return true
    }

    override var isFlipped: Bool { true }

    /// Splice the window controller into the responder chain so menu actions
    /// and `validateMenuItem` reach it.
    override var nextResponder: NSResponder? {
        get { controller ?? super.nextResponder }
        set { super.nextResponder = newValue }
    }
    override func layout() {
        super.layout()
        controller?.layoutChrome()
    }
}

final class MainWindowController: NSWindowController, EditorHost, TabBarDelegate, NSWindowDelegate, NSMenuItemValidation {
    weak var editorOwner: AppDelegate?
    var siblingEditors: [MainWindowController] { editorOwner?.editors ?? [self] }
    private(set) var tabs: [EditorTab] = [] {
        didSet { watchesNeedSync = true }
    }
    private var watchesNeedSync = true
    private var fileMonitor: FileMonitor?
    lazy var gitHistory = GitHistoryPlugin()
    private let loadQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        return queue
    }()
    private typealias PendingEntry = (index: Int, entry: EditorSession.Entry)
    private var restoring: [URL: PendingEntry] = [:]
    private var pendingOpens: [URL: UUID] = [:]
    private var sourceAfterOpen: [URL: SourceLocation] = [:]
    private var searchAfterOpen: [URL: ProjectSearchHit] = [:]
    private var previewAfterOpen: [URL: String] = [:]
    private var focusRequest: UUID?
    var isOpeningFiles: Bool { !pendingOpens.isEmpty }
    private var processingFileChange = false
    private var deferredFileCheck: DispatchWorkItem?
    private var activeIndex = 0
    private var modeTabs: [UUID: EditorTab] = [:]
    private weak var placeholderTab: EditorTab?
    private weak var lastHiddenWebEditor: WebEditorView?
    private(set) var history = FileHistory()
    private(set) weak var diffSource: Document?
    weak var aiSource: Document?
    var aiPending: [String: Any]?
    var aiLastSession: String? {
        didSet { if oldValue != aiLastSession { scheduleRecovery() } }
    }
    private(set) var diffWindows: [UUID: DiffWindow] = [:]

    private var recovery: RecoveryStore?
    private var frameBeforeFullScreen: String?
    var restorableFrame: String? { frameBeforeFullScreen ?? window?.frameDescriptor }
    var libraryRoot = AppPaths.current.root
    var workspaceName: String?
    var dataWindows: [UUID: DataWindow] = [:]
    var toolBusy = false
    var activeTextCommand: UUID?
    var textCommandBusy: Bool { activeTextCommand != nil }
    private var following: [UUID: URL] = [:]
    func followLog(_ id: UUID, url: URL?) {
        guard following[id] != url else { return }
        following[id] = url
        watchesNeedSync = true
        synchronizeWatches()
        if url == nil { checkExternalChanges() }
    }
    func toolStatus(_ message: String) { statusBar.leftText = message; statusBar.compactText = message }
    func showDraftSearch() { presentOverlay(mode: .drafts) }
    func showToolError(_ error: Error, title: String) { presentError(error, message: title) }
    private let rootView = RootView()
    private let tabBar = TabBarView()
    let statusBar = StatusBarView()
    lazy var syntaxMenu = SyntaxMenu(owner: self)
    var upload: FolderUpload?
    private(set) var console: ConsolePanel?
    var consoleUsesSSH = false
    private let editorArea = FlippedContainer()
    private(set) var preview: DocumentPreview?
    private(set) var split: EditorSplit?
    private var splitRatio: CGFloat = 0.5
    private var previewSplitRatio: CGFloat {
        if case let .live(ratio, _) = activeTab.previewMode { return ratio }
        return 0.5
    }
    private(set) var findPanel: FindPanelView?
    private weak var findDocument: Document?
    private var findModeID: UUID?
    private var findScopes: [NSRange]?
    private var findScopeText = ""
    private var findScopeGeneration = 0
    private var findScopeInvalid = false
    private var lastFindRange: NSRange?
    private var lastFindText = ""
    private var skipEmptyReplacement: NSRange?
    private var incrementalFind = false
    let largeFind = FindWorker()
    private var useLargeFind: Bool { activeRich == nil && activeHex == nil && activeDocument.length >= 262144 }
    private func selectedString(_ range: NSRange) -> String {
        if let rich = activeRich { return (rich.string as NSString).substring(with: range) }
        return activeDocument.string(in: range.location..<NSMaxRange(range))
    }
    private var overlayPanel: OverlayPanelView?
    private var overlayMode: OverlayMode = .files
    private(set) var overlayItems: [OverlayItem] = []

    private var sidebarVisible = false
    private(set) var settingsWindow: SettingsWindow?
    private var interfaceLanguage = SettingsStore.shared.settings.language
    let sidebar = SidebarView()
    var sshFolder: SSHFolder?
    var connectingSSH: SSHSession?
    private var folderClosed = false
    private var sidebarRoot: URL? {
        folderClosed ? nil : projectRoot ?? activeTab.gitDiff?.root ?? activeDocument.url?.deletingLastPathComponent()
    }
    private(set) var projectRoot: URL? {
        didSet {
            if oldValue != projectRoot {
                if overlayMode == .projectSymbols, overlayPanel != nil { hideOverlay() }
                notifyPluginEnvironment()
                updateGitSidebar()
                syncConsole()
            }
        }
    }
    private(set) var projectSearch: ProjectSearchView?
    private var projectTree: ProjectTree?
    var projectFiles: [ProjectFile] { projectTree?.files ?? [] }
    private(set) var scanningProject = false
    private var scanTask: Task<Void, Never>?
    private var searchTask: Task<Void, Never>?
    private var overlayQuery = ""

    private enum OverlayMode {
        case files
        case commands
        case drafts
        case projectSymbols
        case outline
    }

    private var activeTab: EditorTab { tabs[activeIndex] }
    var activeDocument: Document { activeTab.document }
    private var activeEditor: EditorView { activeTab.editor }
    var activeHex: HexEditorView? { activeTab.hexEditor }
    var activeRich: RichTextView? { activeTab.richEditor }
    var activeWebEditor: WebEditorView? { activeTab.webEditor }
    private var collapsedPreview: DocumentPreview? { split?.sourceCollapsed == true ? split?.live : nil }
    private var documentFocus: NSView { preview?.view ?? collapsedPreview?.view ?? activeTab.focus }
    private var previewFocused: Bool {
        activeTab.gitDiff != nil || preview != nil || collapsedPreview != nil || split?.live?.hasFocus == true || activeWebEditor?.presenting == true
    }
    var isTextEditor: Bool { !previewFocused && activeHex == nil && activeRich == nil && activeWebEditor == nil }

    // MARK: - Init

    let pasteboard: NSPasteboard

    init(pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
        let window = EditorWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1240, height: 780),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.backgroundColor = Theme.shared.color("background")
        window.minSize = NSSize(width: 480, height: 320)
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.tabbingMode = .disallowed
        super.init(window: window)

        window.delegate = self
        window.didFocusEditor = { [weak self] view in self?.didFocusEditor(view) }
        window.contentView = rootView
        rootView.controller = self
        rootView.registerForDraggedTypes([.fileURL])
        rootView.wantsLayer = true

        bindRecentMenu()
        // On macOS 14+ a full redraw can extend beyond a view's bounds.
        // Keep editor and sidebar backgrounds from painting over the tab bar.
        editorArea.applyBoundsClipping()
        sidebar.applyBoundsClipping()
        tabBar.delegate = self
        rootView.addSubview(tabBar)
        rootView.addSubview(editorArea)
        rootView.addSubview(statusBar)
        let button = statusBar.consoleButton
        button.isBordered = false
        button.title = ""
        button.target = self
        button.action = #selector(toggleConsole(_:))
        statusBar.addSubview(button)
        let syntax = statusBar.syntaxButton
        syntax.isBordered = false
        syntax.target = self
        syntax.action = #selector(showSyntaxMenu(_:))
        statusBar.addSubview(syntax)
        rootView.addSubview(sidebar)
        sidebar.isHidden = true
        sidebar.list.fileClipboard = pasteboard
        sidebar.list.onAction = { [weak self] action, url in self?.sidebarAction(action, at: url) }
        sidebar.onSelectTab = { [weak self] index in self?.selectTab(at: index) }
        sidebar.onOpenFile = { [weak self] url in self?.sidebarAction(.open, at: url) }
        sidebar.onSearch = { [weak self] folder in
            guard let self else { return }
            if let folder { self.showProjectSearch(root: folder, resetScope: true) }
            else { self.showSearchPanel(nil) }
        }
        sidebar.onFiles = { [weak self] in
            guard let self else { return }
            self.layoutChrome()
            self.window?.makeFirstResponder(self.documentFocus)
        }
        sidebar.onResize = { [weak self] event in self?.resizeSidebar(event) }
        sidebar.onGit = { [weak self] in self?.showGitPanel(nil) }
        editorArea.wantsLayer = true
        // The padding above the first line shows this, so it must match the
        // editor background rather than the (transparent) window backing.
        editorArea.layer?.backgroundColor = Theme.shared.color("background").cgColor

        window.center()
        addTab(document: Document(string: ""))
        placeholderTab = activeTab
        sidebarVisible = SettingsStore.shared.settings.showSidebar
        applyWindowOpacity()
        NotificationCenter.default.addObserver(self, selector: #selector(settingsDidChange),
                                               name: .lightningTextSettingsChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(sidebarLayoutChanged),
                                               name: .lightningTextSidebarLayoutChanged, object: SettingsStore.shared)
        NotificationCenter.default.addObserver(self, selector: #selector(settingsError), name: .lightningTextSettingsError, object: SettingsStore.shared)
        settingsDidChange()
        settingsError()
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        scanTask?.cancel()
        searchTask?.cancel()
        deferredFileCheck?.cancel()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        NotificationCenter.default.removeObserver(self)
    }

    private func setSidebarVisible(_ visible: Bool) {
        if sidebarVisible && !visible {
            if let responder = window?.firstResponder as? NSView, responder.isDescendant(of: sidebar) ||
                projectSearch?.ownsFieldEditor(responder) == true {
                window?.makeFirstResponder(documentFocus)
            }
            if projectSearch?.searching == true { projectSearch?.cancelSearch() }
        }
        sidebarVisible = visible
    }

    @objc private func sidebarLayoutChanged() {
        let visible = SettingsStore.shared.settings.showSidebar
        if visible != sidebarVisible {
            setSidebarVisible(visible)
            if visible { updateGitSidebar() }
        }
        layoutChrome()
    }

    @objc private func settingsDidChange() {
        let settings = SettingsStore.shared.settings
        lastHiddenWebEditor?.updateKeepAlive()
        if !tabs.isEmpty { activeTab.gitDiff?.applySettings() }
        applyWindowOpacity()
        let reopening = !sidebarVisible && settings.showSidebar
        setSidebarVisible(settings.showSidebar)
        sidebar.applySettings()
        updateGitSidebar(refresh: reopening)
        window?.backgroundColor = Theme.shared.color("background")
        window?.appearance = settings.windowAppearance
        (preview ?? split?.live)?.view.appearance = settings.windowAppearance
        editorArea.layer?.backgroundColor = Theme.shared.color("background").cgColor
        if interfaceLanguage != settings.language {
            interfaceLanguage = settings.language
            (preview ?? split?.live)?.updateLanguage()
            NSApp.mainMenu = MainMenu.build(appName: "LightningText")
            ((NSApp.mainWindow?.windowController as? MainWindowController) ?? self).bindRecentMenu()
            if let overlayPanel { rebuildOverlayItems(query: overlayPanel.field.stringValue) }
        }
        if let window { Localizer.apply(to: window) }
        statusBar.needsLayout = true
        statusBar.consoleButton.needsDisplay = true
        console?.applyTheme()
        overlayPanel?.applyTheme()
        if activeRich != nil && findPanel?.isHidden == false { refreshFindMatches() }
        layoutChrome()
        refreshChrome()
    }

    @objc private func settingsError() {
        if let error = SettingsStore.shared.errorMessage {
            statusBar.leftText = L("Could not save settings.") + " " + L(error)
            statusBar.toolTip = statusBar.leftText
        }
    }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        window?.makeKeyAndOrderFront(sender)
        window?.makeFirstResponder(documentFocus)
    }

    // MARK: - Layout

    private let tabBarHeight: CGFloat = 38
    private var statusBarHeight: CGFloat { max(24, Theme.shared.uiLineHeight + 6) }
    /// Breathing room between the tab bar and the first line of text.
    private let editorTopInset: CGFloat = 8
    private var draggingSidebarWidth: CGFloat?
    private var maxSidebarWidth: CGFloat {
        let width = window?.contentView?.bounds.width ?? 480
        return max(EditorSettings.minSidebarWidth, min(width - 260, floor(width * 0.65)))
    }

    private func resizeSidebar(_ event: SidebarView.Resize) {
        switch event {
        case .drag(let width):
            let adjusted = min(maxSidebarWidth, max(EditorSettings.minSidebarWidth, width.rounded()))
            guard adjusted != sidebar.frame.width else { return }
            draggingSidebarWidth = adjusted
            layoutChrome()
            return
        case .cancel:
            draggingSidebarWidth = nil
            rootView.needsLayout = true
            return
        case .end:
            guard draggingSidebarWidth != nil else { return }
        case .reset:
            draggingSidebarWidth = nil
        }

        let width = draggingSidebarWidth
        draggingSidebarWidth = nil
        let store = SettingsStore.shared
        guard width != store.settings.preferredWidth(for: projectRoot) else { return }
        if !store.update({ $0.setSidebarWidth(width, root: projectRoot) }) {
            layoutChrome()
        }
    }

    @objc func layoutChrome() {
        guard let window, let content = window.contentView else { return }
        guard !tabs.isEmpty else {
            tabBar.frame = NSRect(x: 0, y: 0, width: content.bounds.width, height: tabBarHeight)
            statusBar.frame = NSRect(x: 0, y: content.bounds.height - statusBarHeight, width: content.bounds.width, height: statusBarHeight)
            return
        }
        let bounds = content.bounds
        tabBar.frame = NSRect(x: 0, y: 0, width: bounds.width, height: tabBarHeight)
        statusBar.frame = NSRect(x: 0, y: bounds.height - statusBarHeight, width: bounds.width, height: statusBarHeight)

        let bodyTop = tabBarHeight
        let bodyHeight = max(0, bounds.height - tabBarHeight - statusBarHeight)
        var editorLeft: CGFloat = 0
        if sidebarVisible {
            let preferred = draggingSidebarWidth ?? SettingsStore.shared.settings.preferredWidth(for: projectRoot)
            let sidebarWidth = min(preferred ?? (sidebar.showingSearch || sidebar.showingGit ? 326 : 236), maxSidebarWidth)
            sidebar.frame = NSRect(x: 0, y: bodyTop, width: sidebarWidth, height: bodyHeight)
            sidebar.isHidden = false
            editorLeft = sidebarWidth
        } else {
            sidebar.isHidden = true
        }
        var panelHeight: CGFloat = 0
        if let console, !console.isHidden {
            panelHeight = min(console.preferredHeight, max(0,bodyHeight-96))
            console.frame = NSRect(x: editorLeft, y: bodyTop + bodyHeight-panelHeight,
                                   width: bounds.width-editorLeft, height: panelHeight)
        }
        editorArea.frame = NSRect(x: editorLeft, y: bodyTop, width: bounds.width-editorLeft, height: bodyHeight-panelHeight)

        layoutPanes()
        if let overlayPanel {
            let available = editorArea.bounds.width
            let width = min(620, max(320, available - 120), max(0, available - 28))
            overlayPanel.fit(height: editorArea.bounds.height - 28)
            let height = overlayPanel.frame.height
            overlayPanel.frame = NSRect(x: (available - width) / 2, y: 14, width: width, height: height)
        }
        sidebar.reload(tabs: tabs, activeIndex: activeIndex, tree: projectTree)
        updateStatusBar()
    }

    private func layoutPanes() {
        let panelVisible = findPanel?.isHidden == false
        let panelHeight = panelVisible ? (findPanel?.preferredHeight(for: editorArea.bounds.size) ?? 0) : 0
        let editorHeight = max(0, editorArea.bounds.height - panelHeight)
        let body = NSRect(x: 0, y: 0, width: editorArea.bounds.width, height: editorHeight)
        func place(_ tab: EditorTab, in frame: NSRect) {
            if let web = tab.webEditor { web.frame = frame; return }
            tab.surface.frame = NSRect(x: frame.minX, y: editorTopInset, width: frame.width,
                                       height: max(0, frame.height - editorTopInset))
            tab.hexEditor?.updateSize()
            tab.richEditor?.fitImages()
        }
        if let preview {
            // Resizing the hidden source would rewrap every line (or refit
            // image attachments) for every tick of the window drag.
            if preview.view.frame != body { preview.view.frame = body }
        } else if let split {
            let ratio = split.live == nil ? splitRatio : previewSplitRatio
            let (active, other) = split.frames(in: body, ratio: ratio)
            // Keep the hidden editor's scroll position and avoid reflowing it at zero width.
            if !split.sourceCollapsed { place(activeTab, in: active) }
            if let peer = split.other { place(peer, in: other) }
            split.live?.view.frame = other
        } else {
            place(activeTab, in: body)
        }
        if let findPanel, panelVisible {
            findPanel.frame = NSRect(x: 0, y: editorHeight, width: editorArea.bounds.width, height: panelHeight)
        }
    }

    // MARK: - Tabs

    func newDocument() {
        let document = Document(string: "")
        addTab(document: document)
    }

    func newPlugin(_ id: String) {
        guard var plugin = PluginLibrary.shared.enabled(id), !plugin.manifest.isText else { return }
        if plugin.isBuiltIn && plugin.manifest.isTool,
           let index = tabs.firstIndex(where: { $0.document.webDocument?.plugin.id == id }) {
            selectTab(at: index)
            return
        }
        if !plugin.configured {
            guard PluginOptionsPanel.edit(plugin), let updated = PluginLibrary.shared.enabled(id), updated.configured else { return }
            plugin = updated
        }
        addTab(document: Document(webDocument: WebDocumentBuffer(content: "", plugin: plugin, isNew: true)))
    }

    @objc func newDiagram(_ sender: Any?) {
        newPlugin(PluginLibrary.drawIOID)
    }

    // Keep at most one warm background canvas, including during bulk open.
    func webEditorDidHide(_ editor: WebEditorView) {
        if lastHiddenWebEditor !== editor { lastHiddenWebEditor?.releaseIfHidden() }
        lastHiddenWebEditor = editor
    }

    func addTab(document: Document) {
        insertTab(EditorTab(document: document, host: self), at: tabs.count, replacePlaceholder: false)
    }

    func insertTab(_ tab: EditorTab, at index: Int, replacePlaceholder: Bool = true, restorePreview: Bool = true) {
        if tab.document.webDocument?.plugin.isAI == true,
           let existing = tabs.firstIndex(where: { $0.document.webDocument?.plugin.isAI == true }) {
            selectTab(at: existing)
            return
        }
        if !tabs.isEmpty {
            if tab.document.webDocument?.plugin.isAI == true && isTextEditor { aiSource = activeDocument }
            activeTab.scrollY = activeEditor.scrollY
        }
        if replacePlaceholder, tabs.count == 1, activeTab === placeholderTab,
           !activeDocument.isDirty, activeDocument.url == nil, activeDocument.length == 0, isTextEditor {
            tabs.removeAll()
        }
        placeholderTab = nil
        focusRequest = nil
        activeIndex = min(max(index, 0), tabs.count)
        tabs.insert(tab, at: activeIndex)
        installActiveEditor(restorePreview: restorePreview)
        if isTextEditor { activeEditor.setScroll(y: tab.scrollY) }
        if let rich = activeRich { rich.scrollRangeToVisible(rich.selectedRange()) }
        refreshChrome()
        tabBar.revealActiveTab()
        window?.makeFirstResponder(documentFocus)
    }

    var chooseLargeLog: (URL, Int) -> LargeLogOpen = LargeLogOpen.prompt

    private func shouldLoadInBackground(_ url: URL, asHex: Bool, encoding: String.Encoding?, size: Int? = nil) -> Bool {
        guard (size ?? (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) >= 1_048_576 else { return false }
        return asHex || encoding != nil || PluginLibrary.shared.match(url) == nil
    }

    private func newFileTab(_ document: Document, allowPreview: Bool) -> EditorTab {
        let tab = EditorTab(document: document, host: self)
        if allowPreview, document.binary == nil, document.webDocument == nil,
           let url = document.url, let type = PreviewType(url: url),
           SettingsStore.shared.settings.previewTypes.contains(type) {
            tab.previewMode = .full
        }
        return tab
    }

    private func requestOpen(_ url: URL, asHex: Bool, encoding: String.Encoding?, focus: Bool = true,
                             allowPreview: Bool = true) {
        if let ticket = pendingOpens[url] { focusRequest = ticket; return }
        let ticket = UUID()
        pendingOpens[url] = ticket
        if focus { focusRequest = ticket }
        updateStatusBar()
        let task = BlockOperation()
        task.addExecutionBlock { [weak self, weak task] in
            guard let task, !task.isCancelled else { return }
            let result = Result { () -> Document in
                let doc = try Document.load(url: url, asHex: asHex, encoding: encoding,
                                            renderMarkdown: false, allowPlugin: false)
                if !task.isCancelled && doc.binary == nil { _ = doc.characterCount }
                return doc
            }
            DispatchQueue.main.async {
                guard let self, self.pendingOpens[url] == ticket else { return }
                self.pendingOpens[url] = nil
                let saved = self.restoring.removeValue(forKey: url)
                let activate = self.focusRequest == ticket
                let location = self.sourceAfterOpen.removeValue(forKey: url)
                let hit = self.searchAfterOpen.removeValue(forKey: url)
                let fragment = self.previewAfterOpen.removeValue(forKey: url)
                defer { self.updateStatusBar() }
                do {
                    let document = try result.get()
                    guard !self.tabs.contains(where: { $0.document.url == url }) else { return }
                    document.finishMarkdown()
                    self.ensureProjectRoot(for: url)
                    if saved == nil { self.history.opened(document) }
                    let tab = try saved?.entry.makeTab(host: self, loaded: document)
                        ?? self.newFileTab(document, allowPreview: allowPreview && saved == nil && hit == nil && location == nil)
                    let position = min(saved?.index ?? self.tabs.count, self.tabs.count)
                    if activate || (self.tabs.count == 1 && self.activeTab === self.placeholderTab && !self.activeDocument.isDirty) {
                        let request = self.focusRequest
                        self.insertTab(tab, at: position)
                        if !activate { self.focusRequest = request }
                        if activate, let location { self.revealSource(location) }
                        else if let hit, let error = self.openSearchHit(hit) { self.statusBar.leftText = error }
                        else if activate, hit == nil, let fragment { self.showLinkedPreview(fragment) }
                    } else {
                        self.tabs.insert(tab, at: position)
                        if position <= self.activeIndex { self.activeIndex += 1 }
                        self.refreshChrome()
                    }
                } catch {
                    self.presentError(error, message: T("Could not open \(url.lastPathComponent)", "无法打开 \(url.lastPathComponent)"))
                }
            }
        }
        loadQueue.addOperation(task)
    }

    func cancelPendingOpens() {
        loadQueue.cancelAllOperations()
        restoring.removeAll()
        pendingOpens.removeAll()
        sourceAfterOpen.removeAll()
        searchAfterOpen.removeAll()
        previewAfterOpen.removeAll()
        focusRequest = nil
        updateStatusBar()
    }

    func open(urls: [URL], asHex: Bool = false, encoding: String.Encoding? = nil, allowPreview: Bool = true) {
        if !asHex, let directory = urls.first(where: { $0.hasDirectoryPath }) {
            consoleUsesSSH = false
            folderClosed = false
            projectRoot = directory
            syncConsole()
            sidebar.showFiles()
            projectSearch?.root = directory
            refreshProjectFiles(revealRoot: true)
            if !sidebarVisible { SettingsStore.shared.mutate { $0.showSidebar = true } }
            layoutChrome()
            scheduleRecovery()
        }
        // In a batch, remember each tab's mode but only render the final visible file.
        var pendingPreview: EditorTab?
        for url in urls where !url.hasDirectoryPath {
            if let existing = tabs.firstIndex(where: { $0.document.url == url }) {
                activate(index: existing)
                if asHex && activeHex == nil { toggleHex(nil) }
                history.opened(activeDocument)
                continue
            }
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            if !asHex && pendingOpens[url] == nil && LargeLogOpen.shouldOffer(url, size: size) {
                switch chooseLargeLog(url, size) {
                case .tail: monitorTail(url); continue
                case .cancel: continue
                case .normal: break
                }
            }
            if shouldLoadInBackground(url, asHex: asHex, encoding: encoding, size: size) {
                requestOpen(url, asHex: asHex, encoding: encoding, allowPreview: allowPreview)
                continue
            }
            do {
                let document = try Document.load(url: url, asHex: asHex, encoding: encoding)
                history.opened(document)
                ensureProjectRoot(for: url)
                let tab = newFileTab(document, allowPreview: allowPreview)
                insertTab(tab, at: tabs.count, restorePreview: urls.count == 1)
                if urls.count > 1 { pendingPreview = tab }
            } catch {
                presentError(error, message: T("Could not open \(url.lastPathComponent)", "无法打开 \(url.lastPathComponent)"))
            }
        }
        if let pendingPreview, pendingPreview === activeTab, preview == nil, let mode = pendingPreview.previewMode {
            showPreview(mode)
        }
    }

    private func installActiveEditor(restorePreview: Bool = true) {
        defer { checkVisibleFiles() }
        if activeTab.gitDiff != nil {
            if split != nil { discardSplit() }
            findPanel?.isHidden = true
        }
        if preview?.document !== activeDocument || activeTab.previewMode != .full { preview = nil }
        if let split {
            if let peer = split.other {
                if peer === activeTab || !tabs.contains(where: { $0 === peer }) ||
                    (activeTab.previewMode != nil && activeWebEditor == nil) { discardSplit() }
            } else if split.source !== activeDocument || !DocumentPreview.available(for: activeDocument) {
                discardSplit()
            } else {
                split.live?.scheduleUpdate(for: activeDocument)
            }
        }
        activeDocument.layout = activeEditor
        searchTask?.cancel()
        searchTask = nil
        headings = nil
        projectSymbols = nil
        overlayItems = []
        let editor = activeTab.surface
        let secondary = split?.other?.surface ?? split?.live?.view
        for subview in editorArea.subviews where subview !== findPanel && subview !== editor &&
                subview !== secondary && subview !== split?.divider && subview !== preview?.view {
            subview.removeFromSuperview()
        }
        overlayPanel = nil
        editor.isHidden = preview != nil || collapsedPreview != nil
        bindFindDocument()
        findPanel?.configureForBinary(activeHex != nil)
        for view in [editor, secondary, split?.divider].compactMap({ $0 }) where view.superview == nil {
            editorArea.addSubview(view)
        }
        if let peer = split?.other { peer.document.layout = peer.editor }
        if let findPanel, !findPanel.isHidden {
            editorArea.addSubview(findPanel)
        }
        layoutChrome()
        if let scroll = activeTab.scrollView, let y = activeTab.pendingScrollY {
            activeTab.pendingScrollY = nil
            scroll.layoutSubtreeIfNeeded()
            let clip = scroll.contentView
            let target = clip.constrainBoundsRect(NSRect(x: 0, y: y, width: clip.bounds.width, height: clip.bounds.height))
            clip.scroll(to: target.origin)
            scroll.reflectScrolledClipView(clip)
        }
        refreshFindMatches()
        editor.needsDisplay = true
        if restorePreview, preview == nil, split == nil, activeWebEditor == nil, let mode = activeTab.previewMode {
            showPreview(mode)
        }
    }

    func selectTab(at index: Int) {
        activate(index: index)
    }

    var activeEditorForPreview: EditorView { activeEditor }
    var tabBarFrameForPreview: NSRect { tabBar.frame }

    var tabBarForPreview: TabBarView { tabBar }
    var statusBarForTesting: StatusBarView { statusBar }
    var sidebarForPreview: SidebarView { sidebar }
    var overlayFrameForPreview: NSRect { overlayPanel?.frame ?? .zero }
    var editorAreaFrameForPreview: NSRect { editorArea.frame }

    func refreshChromeForTesting() {
        refreshChrome()
    }

    private func activate(index: Int) {
        focusRequest = nil
        guard index >= 0, index < tabs.count else { return }
        if let peer = split?.other, tabs[index] === peer {
            window?.makeFirstResponder(peer.focus)
            return
        }
        if tabs[index].document.webDocument?.plugin.isAI == true && isTextEditor { aiSource = activeDocument }
        tabs[activeIndex].scrollY = activeEditor.scrollY
        activeIndex = index
        installActiveEditor()
        if isTextEditor { activeEditor.setScroll(y: tabs[index].scrollY) }
        refreshChrome()
        tabBar.revealActiveTab()
        window?.makeFirstResponder(documentFocus)
    }

    func closeTab() {
        closeTab(index: activeIndex)
    }

    func closeTab(index: Int) {
        guard tabs.indices.contains(index) else { return }
        closeTabs([index])
    }

    private func closeTabs(_ indices: [Int]) {
        guard !indices.isEmpty else { return }
        guard checkRemoteSaves(indices.map { tabs[$0].document }), flushWebEditors(indices.map { tabs[$0] }) else { return }
        let previous = activeTab
        let previousIndex = activeIndex
        // Confirm the whole batch before removing anything. Cancellation keeps
        // even a previously declined draft available.
        for index in indices where tabs[index].document.needsRecovery {
            if index != activeIndex { activate(index: index) }
            guard confirmClose(document: tabs[index].document) else { return }
        }
        activeTab.scrollY = activeEditor.scrollY
        var survivor: EditorTab?
        if let split, indices.contains(activeIndex) || indices.contains(where: { tabs[$0] === split.other }) {
            survivor = indices.contains(activeIndex) ? split.other : activeTab
            discardSplit()
        }
        // Removing right to left lets repeated Reopen restore the order.
        for index in indices.reversed() {
            tabs[index].webEditor?.discardPage()
            history.recordClose(tabs.remove(at: index), at: index)
        }
        defer { checkpointNow() }
        if tabs.isEmpty {
            newDocument()
            placeholderTab = activeTab
            return
        }
        let fallback = previousIndex - indices.filter { $0 < previousIndex }.count
        activeIndex = tabs.firstIndex { $0 === (survivor ?? previous) } ?? min(fallback, tabs.count - 1)
        installActiveEditor()
        if isTextEditor { activeEditor.setScroll(y: activeTab.scrollY) }
        refreshChrome()
        if previous !== activeTab { tabBar.revealActiveTab() }
        window?.makeFirstResponder(documentFocus)
    }

    @objc func reopenClosedTab(_ sender: Any?) {
        defer { checkpointNow() }
        while let closed = history.popClosed() {
            guard let path = closed.entry.path, closed.entry.draft == nil else { continue }
            if let index = tabs.firstIndex(where: { $0.document.url?.path == path }) {
                activate(index: index)
                return
            }
            guard let tab = try? closed.entry.makeTab(host: self) else { continue }
            history.opened(tab.document)
            insertTab(tab, at: closed.index)
            return
        }
        statusBar.leftText = "No closed files available to reopen"
    }

    func tabBar(moveFrom source: Int, to destination: Int) {
        guard tabs.indices.contains(source), tabs.indices.contains(destination), source != destination else { return }
        let selected = activeTab
        let moving = tabs.remove(at: source)
        tabs.insert(moving, at: destination)
        activeIndex = tabs.firstIndex { $0 === selected } ?? destination
        refreshChrome()
        tabBar.revealActiveTab()
        checkpointNow()
    }

    func projectFileIndex(for document: Document) -> Int? {
        guard let url = document.url else { return nil }
        return projectTree?.fileIndex(for: url)
    }

    func performTabAction(_ action: TabAction, on target: EditorTab? = nil) {
        let tab = target ?? activeTab
        guard let index = tabs.firstIndex(where: { $0 === tab }) else { return }
        switch action {
        case .openRight:
            openOnRight(tab)
        case .diffSource:
            diffSource = tab.document
            statusBar.leftText = T("Diff Source — " + tab.document.displayName + ". Choose Diff Target on another tab.", "对比源：" + tab.document.displayName + "。请在另一个标签上选择对比目标。")
        case .diffTarget:
            openDiff(target: tab.document)
        case .jsonTarget:
            openDiff(target: tab.document, json: true)
        case .reopenText:
            guard tab.document.webDocument != nil, !tab.document.isDirty else { return }
            activate(index: index)
            guard flushWebEditors([tab]), !tab.document.isDirty else { return }
            reloadActiveFile(encoding: .utf8)
        case .save, .saveAs:
            if action == .saveAs || tab.document.url == nil || tab.document.needsRichSaveAs {
                activate(index: index)
            }
            save(document: tab.document, forceDialog: action == .saveAs)
        case .copyPath:
            guard let path = tab.document.url?.path else { return }
            pasteboard.clearContents()
            pasteboard.setString(path, forType: .string)
        case .gitHistory:
            if let url = tab.document.url { showGitHistory(url) }
        case .reveal:
            if let url = tab.document.url { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        case .revealSidebar:
            guard let file = projectFileIndex(for: tab.document) else { return }
            if index != activeIndex { activate(index: index) }
            if !sidebarVisible { toggleSidebar() }
            sidebar.reveal(file: file)
        case .close: closeTab(index: index)
        case .others: closeTabs(tabs.indices.filter { $0 != index })
        case .left: closeTabs(Array(0..<index))
        case .right: closeTabs(Array((index + 1)..<tabs.count))
        case .clean:
            if flushWebEditors(tabs) { closeTabs(tabs.indices.filter { !tabs[$0].document.needsRecovery }) }
        case .all: closeTabs(Array(tabs.indices))
        case .reopen: reopenClosedTab(nil)
        }
    }

    func canDiff(with document: Document) -> Bool {
        guard let source = diffSource, source !== document else { return false }
        return tabs.contains { $0.document === source } && tabs.contains { $0.document === document }
    }

    @objc func compareFolders(_ sender: Any?) {
        let panel = FolderWindow(owner: window, folder: projectRoot ?? activeDocument.url?.deletingLastPathComponent())
        panel.open = { [weak self] a, b in
            guard let self else { return }
            if let b {
                let id = UUID(), diff = DiffWindow()
                diff.diskFiles = (a,b)
                self.diffWindows[id] = diff
                diff.onClose = { [weak self] in self?.diffWindows[id] = nil }
                diff.showWindow(nil)
                diff.reload()
            } else { self.open(urls: [a]) }
        }
        showDataWindow(panel)
    }

    func showAIComparison(original: DiffSnapshot, suggestion: String) {
        let id = UUID(), comparison = DiffWindow()
        diffWindows[id] = comparison
        comparison.capture = {
            (original, DiffSnapshot(title: T("AI suggestion", "AI 建议"), detail: "", text: suggestion, mode: original.mode))
        }
        comparison.onClose = { [weak self] in self?.diffWindows.removeValue(forKey: id) }
        comparison.showWindow(nil)
        comparison.reload()
    }

    private func openDiff(target: Document, json: Bool = false) {
        guard canDiff(with: target), let source = diffSource else { return }
        let id = UUID()
        let comparison = DiffWindow()
        comparison.structuredJSON = json
        diffWindows[id] = comparison
        comparison.capture = { [weak self, weak source, weak target] in
            guard let self, let source, let target,
                  let sourceIndex = self.tabs.firstIndex(where: { $0.document === source }),
                  let targetIndex = self.tabs.firstIndex(where: { $0.document === target }) else { return nil }
            let hex = source.binary != nil || target.binary != nil
            return (try DiffSnapshot.capture(source, tabNumber: sourceIndex + 1, asHex: hex),
                    try DiffSnapshot.capture(target, tabNumber: targetIndex + 1, asHex: hex))
        }
        comparison.onClose = { [weak self] in self?.diffWindows.removeValue(forKey: id) }
        comparison.showWindow(nil)
        comparison.window?.makeKeyAndOrderFront(nil)
        comparison.reload()
    }

    @objc func clearFileHistory(_ sender: Any?) {
        history = FileHistory()
        checkpointNow()
    }

    private func confirmClose(document: Document) -> Bool {
        guard document.needsRecovery else { return true }
        let alert = NSAlert()
        alert.messageText = T("Do you want to save the changes you made to \(document.displayName)?", "要保存对“\(document.displayName)”的修改吗？")
        alert.informativeText = L("Your changes will be lost if you don't save them.")
        alert.addButton(withTitle: L("Save"))
        alert.addButton(withTitle: L("Cancel"))
        alert.addButton(withTitle: L("Don't Save"))
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            return save(document: document, forceDialog: document.url == nil && document.remote == nil)
        case .alertThirdButtonReturn:
            return true
        default:
            return false
        }
    }

    func pluginEnvironment() -> PluginEnvironment {
        let items = tabs.map { ["id": $0.document.pluginTabID, "title": $0.document.tabTitle] }
        let project = projectRoot.map { ["name": $0.lastPathComponent, "path": $0.path] }
        return PluginEnvironment(tabs: items, activeTab: items[activeIndex], project: project)
    }

    private func notifyPluginEnvironment() {
        // Don't collect any metadata when no plug-in is resident.
        var environment: PluginEnvironment?
        for tab in tabs {
            guard let editor = tab.webEditor, editor.wantsEnvironment else { continue }
            if environment == nil { environment = pluginEnvironment() }
            if let environment { editor.updateEnvironment(environment) }
        }
    }

    // MARK: - Chrome refresh

    func updatePreviewButton(for sender: WebEditorView? = nil) {
        guard tabs.indices.contains(activeIndex) else { return }
        if let sender, sender !== activeWebEditor { return }
        if let editor = activeWebEditor {
            tabBar.setPreview(available: editor.canPresent, active: editor.presenting)
        } else {
            tabBar.setPreview(available: DocumentPreview.available(for: activeDocument), active: preview != nil)
        }
    }

    func presentationChanged(_ editor: WebEditorView) {
        guard let tab = tabs.first(where: { $0.webEditor === editor }) else { return }
        tab.previewMode = editor.presenting ? .full : nil
        scheduleRecovery()
        updatePreviewButton(for: editor)
    }

    func refreshChrome() {
        guard !tabs.isEmpty else { return }
        synchronizeWatches()
        if let preview, !preview.matches(activeDocument) { endPreview() }
        if let live = split?.live, !live.matches(activeDocument) { mergePanes(); return }
        tabBar.splitActive = split != nil
        split?.divider.setAccessibilityLabel(L("Resize Panes"))
        split?.divider.needsDisplay = true
        updatePreviewButton()
        let retained = Set(tabs.flatMap { $0.document.retainedModeIDs })
        modeTabs = modeTabs.filter { retained.contains($0.key) }
        scheduleRecovery()
        tabBar.tabs = tabs.enumerated().map { index, tab in
            TabBarView.Tab(title: tab.title,
                           isDirty: tab.document.isDirty,
                           isActive: index == activeIndex,
                           // Empty for untitled buffers: the tab shows no
                           // tooltip until the document has a path.
                           tooltip: tab.gitDiff?.url.path ?? externalChangeTooltip(tab.document),
                           rightPane: paneMarker(for: tab),
                           changedOnDisk: tab.document.pendingDiskChange != nil)
        }
        if let url = activeDocument.url {
            window?.title = "\(url.lastPathComponent) — \(url.deletingLastPathComponent().lastPathComponent)"
            window?.representedURL = url
        } else {
            window?.title = activeDocument.remote?.title ?? activeTab.gitDiff?.tabTitle ?? (activeDocument.isDirty ? L("untitled — Edited") : L("untitled"))
            window?.representedURL = nil
        }
        updateStatusBar()
        sidebar.reload(tabs: tabs, activeIndex: activeIndex, tree: projectTree)
        notifyPluginEnvironment()
    }

    @objc private func showSyntaxMenu(_ sender: NSButton) {
        guard !tabs.isEmpty, isTextEditor else { return }
        syntaxMenu.popUp(positioning: nil, at: .zero, in: sender)
    }

    @objc func chooseSyntax(_ sender: NSMenuItem) {
        guard !tabs.isEmpty, isTextEditor, let name = sender.representedObject as? String,
              name != activeDocument.syntax.name else { return }
        activeDocument.selectSyntax(named: name)
        if let live = split?.live, !live.matches(activeDocument) { mergePanes() }
        activeEditor.syntaxDidChange()
        updateStatusBar()
        updatePreviewButton()
        scheduleRecovery()
    }

    func updateStatusBar() {
        guard !tabs.isEmpty else { return }
        statusBar.syntaxName = isTextEditor ? activeDocument.syntax.name : nil
        if let diff = activeTab.gitDiff {
            statusBar.leftText = "Git · " + T("Read-only", "只读") + " · " + diff.path
            statusBar.compactText = diff.tabTitle
            statusBar.toolTip = diff.url.path
            statusBar.items = []
            return
        }
        if let url = pendingOpens.keys.first {
            statusBar.leftText = T("Opening \(url.lastPathComponent)…   Esc to cancel", "正在打开 \(url.lastPathComponent)…   Esc 取消")
            statusBar.compactText = statusBar.leftText
            return
        }
        let document = activeDocument
        if let web = document.webDocument {
            let title = web.plugin.title
            statusBar.compactText = title
            statusBar.leftText = title == document.displayName ? title : title + "  ·  " + document.displayName
            statusBar.items = web.plugin.manifest.isTool ? [] :
                ["UTF-8", web.plugin.manifest.document?.defaultExtension ?? ""]
            statusBar.toolTip = statusBar.leftText
            return
        }
        if let rich = activeRich, let buffer = document.richText {
            let total = buffer.count()
            // SelectionSet merges overlaps so overlapping native ranges count once.
            var selections = SelectionSet()
            selections.setMany(rich.selectedRanges.map { Selection($0.rangeValue.location, NSMaxRange($0.rangeValue)) })
            var selected = TextStatistics.RichCount()
            for range in selections.items where !range.isEmpty {
                let count = buffer.count(in: NSRange(location: range.start, length: range.length))
                selected.characters += count.characters
                selected.images += count.images
            }
            var summary = "\(total.characters) chars"
            if total.images > 0 { summary += " · \(total.images) images" }
            if selections.items.contains(where: { !$0.isEmpty }) {
                summary += " · \(selected.characters) selected"
                if selected.images > 0 { summary += " · \(selected.images) images selected" }
            }
            statusBar.compactText = summary
            statusBar.leftText = summary + " · Position \(rich.selectedRange().location + 1)"
            statusBar.items = [document.encodingName, "Markdown"]
            statusBar.toolTip = L("Characters include spaces and line breaks. Emoji and composed characters count as one. Images are counted separately. All selections are included.")
            return
        }
        if let format = activeTab.formatting {
            let message = L("Formatting \(format.rawValue)…")
            statusBar.compactText = message
            statusBar.leftText = message
            return
        }
        if let buffer = document.binary {
            let address = String(format: "0x%08llX", Int64(buffer.offset))
            let selected = buffer.range.isEmpty ? "" : "    \(buffer.range.count) bytes selected"
            statusBar.compactText = "\(buffer.data.count) bytes\(selected)"
            statusBar.toolTip = L("Total bytes and selected bytes in the binary buffer.")
            statusBar.leftText = "\(address)  (\(buffer.offset))    \(buffer.data.count) bytes\(selected)"
            if buffer.offset < buffer.data.count, statusBar.bounds.width > 720 {
                let byte = buffer.data[buffer.offset]
                let bits = String(byte, radix: 2)
                statusBar.leftText += String(format: "    %02X  ·  %d  ·  ", byte, byte)
                    + String(repeating: "0", count: 8 - bits.count) + bits
            }
            statusBar.items = [buffer.inserting ? "INS" : "OVR", buffer.ascii ? "ASCII" : "HEX", "Binary"]
            return
        }
        let selection = document.selections.primary
        let line = document.lineIndex(for: selection.head) + 1
        let column = document.column(of: selection.head) + 1
        var summary = "\(document.characterCount) chars"
        if document.selections.items.contains(where: { !$0.isEmpty }) {
            summary += " · \(document.selectedCharacterCount) selected"
        }
        if document.selections.count > 1 { summary += " · \(document.selections.count) selections" }
        statusBar.compactText = summary
        statusBar.leftText = summary + " · \(document.lineCount) lines · Ln \(line), Col \(column)"
        statusBar.toolTip = L("Characters include spaces and line breaks. Emoji and composed characters count as one. All selections are included.\n") + statusBar.leftText
        statusBar.items = [document.lineEndingName, document.encodingName]
        if statusBar.syntaxName == nil { statusBar.items.insert(document.syntax.name, at: 0) }
        if let file = document.remote {
            let state = document.savingRemote ? T("Saving…", "保存中…") :
                (sshFolder?.session.profile == file.profile ? "SSH" : T("Offline", "已断开"))
            let prefix = state + " · " + file.profile.label
            statusBar.leftText = prefix + "   " + statusBar.leftText
            statusBar.compactText = prefix
            statusBar.toolTip = file.location
        }
    }

    // MARK: - TabBarDelegate

    func tabBar(didSelect index: Int) {
        activate(index: index)
    }

    func tabBarDidRequestNewTab() {
        addTab(document: Document(string: ""))
    }

    @objc func openShortcutSettings(_ sender: Any?) {
        openPreferences(sender)
        settingsWindow?.selectPage(named: "Keyboard Shortcuts")
    }

    func tabBarDidRequestPluginManager() {
        openPreferences(nil)
        settingsWindow?.selectPluginPage()
    }

    func tabBarDidTogglePreview() {
        if let editor = activeWebEditor {
            if overlayPanel != nil { hideOverlay() }
            editor.togglePresentation()
            return
        }
        if preview != nil { endPreview(); return }
        guard DocumentPreview.available(for: activeDocument) else { return }
        let live = split?.live
        if split != nil { mergePanes() }
        if overlayPanel != nil { hideOverlay() }
        showPreview(.full, reusing: live)
    }

    private func showPreview(_ mode: EditorTab.PreviewMode, reusing live: DocumentPreview? = nil) {
        guard let type = PreviewType(document: activeDocument) else { activeTab.previewMode = nil; return }
        if mode == .full && findPanel?.isHidden == false { hideFindPanel() }
        // Finish any marked input before snapshotting. Resigning the editor
        // can itself commit text and send a document change notification.
        guard window?.makeFirstResponder(nil) == true else { return }
        do {
            let session = try live ?? createPreview(type)
            activeTab.previewMode = mode
            switch mode {
            case .full:
                preview = session
            case let .live(_, collapsed):
                preview = nil
                let panes = EditorSplit(source: activeDocument, live: session)
                panes.sourceCollapsed = collapsed
                beginSplit(panes)
            }
            activeTab.surface.isHidden = preview != nil || collapsedPreview != nil
            editorArea.addSubview(session.view)
            layoutPanes()
            window?.makeFirstResponder(documentFocus)
            updatePreviewButton()
            scheduleRecovery()
        } catch {
            activeTab.previewMode = nil
            window?.makeFirstResponder(activeTab.focus)
            presentError(error, message: "Could not display the preview.")
        }
    }

    private func endPreview() {
        // Commands such as Find need a visible source, but can keep the live pane.
        if let split, split.sourceCollapsed {
            expandSource(in: split)
            return
        }
        guard preview != nil else { return }
        activeTab.previewMode = nil
        preview = nil
        layoutPanes()
        activeTab.surface.isHidden = false
        window?.makeFirstResponder(activeTab.focus)
        scheduleRecovery()
        tabBar.setPreview(available: DocumentPreview.available(for: activeDocument), active: false)
    }

    func tabBar(didClose index: Int) {
        closeTab(index: index)
    }

    // MARK: - EditorHost

    func documentDidChangeText(_ document: Document) {
        if preview != nil && document === activeDocument { endPreview() }
        if split?.source === document { split?.live?.scheduleUpdate(for: document) }
        if document === activeDocument && document.isDirty && document.url == nil { focusRequest = nil }
        if document === activeDocument || document.webDocument?.pending != true { scheduleRecovery() }
        if let index = tabs.firstIndex(where: { $0.document === document }) {
            tabs[index].loadedEditor?.refreshGitLines()
            let title = document.tabTitle
            if tabBar.tabs[index].isDirty != document.isDirty || tabBar.tabs[index].title != title {
                var tab = tabBar.tabs[index]
                tab.title = title
                tab.isDirty = document.isDirty
                tabBar.tabs[index] = tab
                notifyPluginEnvironment()
                if sidebarVisible {
                    sidebar.reload(tabs: tabs, activeIndex: activeIndex, tree: projectTree)
                }
            }
            if index == activeIndex {
                if let url = document.url {
                    window?.title = "\(url.lastPathComponent) — \(url.deletingLastPathComponent().lastPathComponent)"
                } else {
                    window?.title = document.remote?.title ?? (document.isDirty ? L("untitled — Edited") : L("untitled"))
                }
            }
        }
        if document === activeDocument {
            updateStatusBar()
            if !(findPanel?.isHidden ?? true) { refreshFindMatches() }
        }
        tabBar.needsDisplay = true
    }

    func documentDidChangeSelection(_ document: Document) {
        if document === activeDocument { updateStatusBar() }
    }

    func escapePressed() {
        if isOpeningFiles { cancelPendingOpens(); return }
        if preview != nil { endPreview(); return }
        if let findPanel, !findPanel.isHidden {
            hideFindPanel()
            return
        }
        if overlayPanel != nil {
            hideOverlay()
        }
    }

    func toggleSidebar() {
        SettingsStore.shared.mutate { $0.showSidebar.toggle() }
        sidebarVisible = SettingsStore.shared.settings.showSidebar
        if sidebarVisible { ensureProjectRoot() }
        layoutChrome()
    }

    private func ensureProjectRoot(for file: URL? = nil) {
        guard !folderClosed, projectRoot == nil, let url = file ?? activeDocument.url else { return }
        projectRoot = url.deletingLastPathComponent()
        refreshProjectFiles()
    }

    private func clearProjectTree() {
        scanTask?.cancel()
        scanTask = nil
        scanningProject = false
        projectTree = nil
        sidebar.list.forgetLocalFolder()
    }

    private func closeFolder(_ url: URL) {
        guard url == projectRoot else { return }
        if overlayPanel != nil { hideOverlay(restoreFocus: false) }
        clearProjectTree()
        folderClosed = true
        projectRoot = nil
        if let scope = projectSearch?.root, SidebarFiles.includes(url, scope) {
            projectSearch?.setFolder(nil)
        }
        layoutChrome()
        window?.makeFirstResponder(documentFocus)
        scheduleRecovery()
    }

    // MARK: - File actions

    @objc func newFile(_ sender: Any?) {
        newDocument()
    }

    @objc func openDocument(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.message = L("Open files or a folder")
        guard panel.runModal() == .OK else { return }
        open(urls: panel.urls)
    }

    @objc func openHex(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.prompt = L("Open in Hex")
        if panel.runModal() == .OK { open(urls: panel.urls, asHex: true) }
    }

    @objc func toggleHex(_ sender: Any?) {
        guard activeTab.gitDiff == nil else { return }
        guard activeRich == nil, activeWebEditor == nil else { return }
        do {
            let document = activeDocument
            guard checkRemoteSaves([document]) else { return }
            let next: Document
            if document.binary == nil {
                try document.enterHex()
                next = document
            } else {
                next = try document.textDocument()
            }
            installCurrentMode(next)
            history.updateMode(next)
            installActiveEditor()
            refreshChrome()
            window?.makeFirstResponder(activeTab.focus)
        } catch {
            presentError(error, message: "Could not change editing mode")
        }
    }

    @objc func toggleHexInsert(_ sender: Any?) {
        guard let hex = activeHex else { return }
        hex.buffer.inserting.toggle()
        hex.changed()
    }

    @objc func saveDocument(_ sender: Any?) {
        let doc = activeDocument
        if let file = doc.remote, let session = sshFolder?.session, file.profile == session.profile,
           doc.binary == nil, doc.richText == nil {
            saveRemoteSnapshot(doc, file: file, session: session)
            return
        }
        _ = save(document: activeDocument, forceDialog: false)
    }

    @objc func saveAllDocuments(_ sender: Any?) {
        guard checkRemoteSaves(tabs.map { $0.document }), flushWebEditors(tabs) else { return }
        let selected = activeTab
        defer {
            refreshChrome()
            checkpointNow()
        }
        for (index, tab) in tabs.enumerated() where tab.document.isDirty {
            if tab.document.url == nil || tab.document.needsRichSaveAs { activate(index: index) }
            guard save(document: tab.document, forceDialog: false, checkpoint: false, flushed: true) else {
                if index != activeIndex { activate(index: index) }
                return
            }
        }
        if activeTab !== selected, let index = tabs.firstIndex(where: { $0 === selected }) {
            activate(index: index)
        }
    }

    @objc func saveDocumentAs(_ sender: Any?) {
        _ = save(document: activeDocument, forceDialog: true)
    }

    private func flushWebEditors(_ targets: [EditorTab]) -> Bool {
        do {
            for tab in targets { try tab.webEditor?.flush() }
            return true
        } catch {
            presentError(error, message: L("Could not save the file"))
            return false
        }
    }

    @discardableResult
    private func save(document: Document, forceDialog: Bool, checkpoint: Bool = true, flushed: Bool = false) -> Bool {
        guard document.webDocument?.plugin.manifest.isTool != true,
              !tabs.contains(where: { $0.gitDiff != nil && $0.document === document }) else { return false }
        guard checkRemoteSaves([document]) else { return false }
        if !flushed, document.webDocument != nil, let tab = tabs.first(where: { $0.document === document }),
           !flushWebEditors([tab]) { return false }
        if !forceDialog, let file = document.remote, document.richText == nil {
            return saveRemote(document, file: file, checkpoint: checkpoint)
        }
        let destination: URL
        if document.url == nil || document.needsRichSaveAs || forceDialog || HelpPage.matching(document.url) != nil {
            let panel = NSSavePanel()
            let defaultName = document.syntax.name == "JSON" ? "untitled.json" : "untitled.txt"
            panel.nameFieldStringValue = document.url?.lastPathComponent ?? document.remote?.url.lastPathComponent ?? (document.binary == nil ? defaultName : "untitled.bin")
            if let format = document.webDocument?.plugin.manifest.document {
                let ext = format.defaultExtension
                if !ext.contains("."), let type = UTType(filenameExtension: ext) { panel.allowedContentTypes = [type] }
                let current = document.url?.lastPathComponent
                if let current, current.lowercased().hasSuffix("." + ext + ".xml") {
                    panel.nameFieldStringValue = String(current.dropLast(4))
                } else {
                    panel.nameFieldStringValue = current ?? L("untitled") + "." + ext
                }
                panel.directoryURL = document.url?.deletingLastPathComponent()
            } else if document.richText != nil {
                if let type = UTType(filenameExtension: "md") { panel.allowedContentTypes = [type] }
                panel.directoryURL = document.url?.deletingLastPathComponent()
                let name = document.url?.deletingPathExtension().lastPathComponent ?? L("untitled")
                panel.nameFieldStringValue = name + ".md"
            } else if document.binary == nil, let type = document.syntax.fileExtensions.first,
               let utType = UTType(filenameExtension: type) {
                panel.allowedContentTypes = [utType]
            }
            guard panel.runModal() == .OK, let url = panel.url else { return false }
            if tabs.contains(where: { $0.document !== document && $0.document.url?.standardizedFileURL == url.standardizedFileURL }) {
                let alert = NSAlert()
                alert.messageText = T("\(url.lastPathComponent) is already open.", "“\(url.lastPathComponent)”已经打开。")
                alert.informativeText = L("Choose another name or close the other tab first.")
                alert.runModal()
                return false
            }
            destination = url
        } else if let url = document.url {
            destination = url
        } else {
            return false
        }
        do {
            do {
                try document.save(to: destination)
            } catch let change as DiskVersion.Change {
                let alert = NSAlert()
                alert.messageText = T("\(document.displayName) has changed on disk.", "“\(document.displayName)”在磁盘上已发生变化。")
                alert.informativeText = change == .missing
                    ? L("The file was removed. Recreate it here or save a copy elsewhere.")
                    : L("Saving over this file could erase someone else's changes. You can save a separate copy.")
                alert.addButton(withTitle: L("Cancel"))
                alert.addButton(withTitle: L("Save As…"))
                if change != .unreadable {
                    alert.addButton(withTitle: L(change == .missing ? "Recreate" : "Overwrite")).hasDestructiveAction = true
                }
                switch alert.runModal() {
                case .alertSecondButtonReturn: return save(document: document, forceDialog: true, checkpoint: checkpoint)
                case .alertThirdButtonReturn: try document.save(to: destination, overwriteExternalChanges: true)
                default: return false
                }
            }
        } catch {
            presentError(error, message: "Could not save the file")
            return false
        }
        watchesNeedSync = true
        synchronizeWatches()
        tabs.first { $0.document === document }?.webEditor?.didSave()
        if destination.standardizedFileURL == EditorSettings.preferencesURL.standardizedFileURL {
            SettingsStore.shared.reload()
            settingsError()
        }
        history.opened(document)
        if let savedTab = tabs.first(where: { $0.document === document }) { savedTab.loadedEditor?.refreshGitLines() }
        updateGitSidebar()
        if checkpoint {
            refreshChrome()
            checkpointNow()
        }
        return true
    }

    @objc func reopenWithEncoding(_ sender: NSMenuItem) {
        guard activeWebEditor == nil, !activeDocument.isDirty, let encoding = sender.representedObject as? UInt else { return }
        reloadActiveFile(encoding: String.Encoding(rawValue: encoding))
    }

    private func reloadActiveFile(encoding: String.Encoding? = nil) {
        reloadFile(activeTab, encoding: encoding)
    }

    /// Replace only this pane. Reinstalling the active editor tears down a
    /// preview and may move keyboard focus away from a different document.
    private func reloadFile(_ tab: EditorTab, encoding: String.Encoding? = nil, snapshot: DiskSnapshot? = nil) {
        let old = tab.document
        guard let index = tabs.firstIndex(where: { $0 === tab }), let url = old.url else { return }
        let active = index == activeIndex
        let focused = (window?.firstResponder as? NSView).map { $0 === tab.surface || $0.isDescendant(of: tab.surface) } ?? false
        let scroll = tab.scrollView?.contentView.bounds.origin ?? NSPoint(x: tab.editor.scrollX, y: tab.editor.scrollY)
        do {
            let new = try Document.load(url: url, asHex: encoding == nil && old.binary != nil,
                                        encoding: encoding ?? (old.binary == nil ? old.explicitEncoding : nil),
                                        snapshot: snapshot)
            new.pluginTabID = old.pluginTabID
            let replacement = EditorTab(document: new, host: self)
            replacement.restorePreviewMode(tab.previewMode)
            replacement.restoreSelection(from: tab)
            replacement.scrollY = scroll.y
            if active && !DocumentPreview.available(for: new) {
                if preview != nil { endPreview() }
                if split?.live != nil { discardSplit() }
            }
            if split?.other === tab { split?.other = replacement }
            if split?.source === old {
                split?.source = new
                split?.live?.scheduleUpdate(for: new)
            }
            if active { preview?.scheduleUpdate(for: new) }
            if diffSource === old { diffSource = new }
            tabs[index] = replacement
            new.layout = replacement.editor
            replacement.surface.isHidden = active && (preview != nil || collapsedPreview != nil)
            editorArea.replaceSubview(tab.surface, with: replacement.surface)
            if active {
                bindFindDocument()
                findPanel?.configureForBinary(activeHex != nil)
            }
            layoutPanes()
            if active { refreshFindMatches() }
            if focused { window?.makeFirstResponder(replacement.focus) }
            replacement.restoreScroll(scroll)
            if encoding != nil { history.opened(new) }
            refreshChrome()
            if old.needsRecovery || encoding != nil { checkpointNow() }
        } catch {
            old.keepLocalCopy = true
            refreshChrome()
            presentError(error, message: T("Could not reopen \(url.lastPathComponent)", "无法重新打开 \(url.lastPathComponent)"))
        }
    }

    // MARK: - Changes made by other applications

    func startWatchingFiles() {
        guard fileMonitor == nil else { return }
        fileMonitor = FileMonitor { [weak self] url, snapshot in
            self?.receivedChange(url, snapshot)
        }
        watchesNeedSync = true
        synchronizeWatches()
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(checkExternalChanges),
                                                          name: NSWorkspace.didWakeNotification, object: nil)
    }

    private func synchronizeWatches() {
        guard watchesNeedSync, let fileMonitor else { return }
        watchesNeedSync = false
        fileMonitor.synchronize(tabs.compactMap { tab in
            guard let url = tab.document.url, !following.values.contains(url), let version = tab.document.diskVersion else { return nil }
            return (url, version.lastChecked)
        })
        fileMonitor.setVisible(visibleFiles)
    }

    private func externalChangeTooltip(_ document: Document) -> String {
        if let remote = document.remote { return remote.location }
        guard let url = document.url else { return "" }
        guard let change = document.pendingDiskChange else { return url.path }
        let text = change == .modified ? T("Changed on disk", "磁盘文件已修改") :
            T("File deleted or unavailable", "文件已删除或无法读取")
        return url.path + "\n" + text
    }

    private func markDiskChange(_ change: DiskVersion.Change?, on tab: EditorTab) {
        let document = tab.document
        guard change != document.pendingDiskChange else { return }
        let wasRecoverable = document.needsRecovery
        document.pendingDiskChange = change
        if let i = tabs.firstIndex(where: { $0 === tab }), tabBar.tabs.indices.contains(i) {
            var item = tabBar.tabs[i]
            item.changedOnDisk = change != nil
            item.tooltip = externalChangeTooltip(document)
            tabBar.tabs[i] = item
        }
        if wasRecoverable != document.needsRecovery { scheduleRecovery() }
    }

    private var visibleFiles: [(URL, Bool)] {
        guard !tabs.isEmpty else { return [] }
        return [activeTab, split?.other].compactMap { tab in
            guard let doc = tab?.document, let url = doc.url else { return nil }
            return (url, doc.pendingDiskChange != nil)
        }
    }

    private func checkVisibleFiles() {
        guard let fileMonitor else { return }
        if watchesNeedSync { synchronizeWatches() }
        else { fileMonitor.setVisible(visibleFiles) }
    }

    func bindRecentMenu() {
        NSApp.mainMenu?.items.compactMap(\.submenu).first { Localizer.english($0.title) == "File" }?
            .items.first { ($0.identifier?.rawValue ?? $0.title) == "Open Recent" }?.submenu?.delegate = self
    }

    func windowDidResignKey(_ notification: Notification) {
        sidebar.cancelResize()
        split?.divider.cancelTracking()
        console?.cancelResize()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        editorOwner?.didFocus(self)
        checkVisibleFiles()
        updateGitSidebar()
    }

    @objc func checkExternalChanges() {
        if let fileMonitor {
            fileMonitor.reconcile()
            checkVisibleFiles()
        } else if !tabs.isEmpty, let change = activeDocument.externalChange() {
            // Controllers without a live monitor can still request a synchronous check.
            handleDiskChange(change, tab: activeTab, snapshot: nil)
        }
    }

    private func receivedChange(_ url: URL, _ snapshot: DiskSnapshot) {
        guard !tabs.isEmpty else { return }
        for tab in tabs where tab.document.url == url {
            guard let version = tab.document.diskVersion else { continue }
            let document = tab.document
            guard snapshot.stamp == DiskStamp(url) else {
                fileMonitor?.reconcile(url, force: true)
                return
            }
            guard let change = version.difference(from: snapshot) else {
                document.handledDiskStamp = nil
                markDiskChange(nil, on: tab)
                continue
            }
            if document.handledDiskStamp == snapshot.stamp { continue }
            handleDiskChange(change, tab: tab, snapshot: snapshot)
        }
    }

    private func reloadBlocked(_ tab: EditorTab) -> Bool {
        processingFileChange || NSApp.modalWindow != nil || window?.attachedSheet != nil || overlayPanel != nil ||
            tab.editor.hasMarkedText() || tab.richEditor?.hasMarkedText() == true
    }

    private func handleDiskChange(_ change: DiskVersion.Change, tab: EditorTab, snapshot: DiskSnapshot?) {
        let document = tab.document
        let active = tab === activeTab
        let canPrompt = active && (fileMonitor == nil || (NSApp.isActive && window?.isKeyWindow == true))
        guard active || tab === split?.other else {
            markDiskChange(change, on: tab)
            return
        }
        guard !reloadBlocked(tab) else {
            markDiskChange(change, on: tab)
            deferVisibleCheck()
            return
        }
        processingFileChange = true
        defer { processingFileChange = false }
        if change == .modified && !document.isDirty {
            // A hidden tab may have been selected while its digest was being read.
            if let snapshot, snapshot.bytes == nil {
                markDiskChange(change, on: tab)
                checkVisibleFiles()
                return
            }
            // A WebView can have an input transaction not yet sent to the host.
            do { try tab.webEditor?.flush(reason: "checkpoint") }
            catch {
                markDiskChange(change, on: tab)
                return
            }
            guard tabs.contains(where: { $0 === tab }), tab === activeTab || tab === split?.other else { return }
            if let snapshot, let url = document.url, tab.webEditor != nil, snapshot.stamp != DiskStamp(url) {
                fileMonitor?.reconcile(url, force: true)
                return
            }
            if !document.isDirty {
                reloadFile(tab, snapshot: snapshot)
                return
            }
        }
        guard canPrompt else {
            markDiskChange(change, on: tab)
            return
        }
        // Retain this copy in recovery even after Undo back to the old baseline.
        document.keepLocalCopy = true
        document.handledDiskStamp = snapshot?.stamp
        markDiskChange(nil, on: tab)
        refreshChrome()
        let alert = NSAlert()
        alert.messageText = T("\(document.displayName) changed outside LightningText.", "“\(document.displayName)”被其他程序修改。")
        alert.informativeText = change == .modified
            ? L("Reloading from disk will discard your edits. Keeping your edits leaves the disk file untouched.")
            : L("The original file is missing or unreadable. Keep editing and save a separate copy.")
        alert.addButton(withTitle: L("Keep Editing"))
        alert.addButton(withTitle: L("Save As…"))
        if change == .modified {
            alert.addButton(withTitle: L("Reload from Disk")).hasDestructiveAction = true
        }
        switch alert.runModal() {
        case .alertSecondButtonReturn: _ = save(document: document, forceDialog: true)
        case .alertThirdButtonReturn: reloadFile(tab)
        default: break
        }
    }

    // Retry only while a pending update is blocked by composition or a modal UI.
    private func deferVisibleCheck() {
        guard fileMonitor != nil, deferredFileCheck == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.deferredFileCheck = nil
            guard !self.tabs.isEmpty else { return }
            for tab in [self.activeTab, self.split?.other].compactMap({ $0 }) where tab.document.pendingDiskChange != nil {
                if self.reloadBlocked(tab) { self.deferVisibleCheck() }
                else if let url = tab.document.url { self.fileMonitor?.reconcile(url, force: true) }
            }
        }
        deferredFileCheck = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    private func presentError(_ error: Error, message: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L(message)
        alert.informativeText = error.localizedDescription
        alert.runModal()
    }

    // MARK: - Edit actions

    private func installCurrentMode(_ document: Document) {
        guard activeTab.modeID != document.modeID else { return }
        let mode = activeTab.previewMode
        activeTab.previewMode = nil
        modeTabs[activeTab.modeID] = activeTab
        tabs[activeIndex] = modeTabs[document.modeID] ?? EditorTab(document: document, host: self)
        activeTab.restorePreviewMode(mode)
    }

    private var fieldUndoManager: UndoManager? {
        guard let textView = window?.firstResponder as? NSTextView, textView !== activeRich else { return nil }
        return textView.undoManager
    }

    private var editingInputField: Bool {
        guard let view = window?.firstResponder as? NSTextView else { return false }
        return view !== activeRich
    }

    private func finishHistoryAction() {
        let changedMode = activeTab.modeID != activeDocument.modeID
        installCurrentMode(activeDocument)
        if changedMode {
            installActiveEditor()
            history.updateMode(activeDocument)
            window?.makeFirstResponder(activeTab.focus)
        }
        if let rich = activeRich {
            rich.applySettings()
            rich.fitImages(force: true)
            rich.scrollRangeToVisible(rich.selectedRange())
        } else if let hex = activeHex { hex.changed() }
        else { activeEditor.afterEdit() }
        refreshChrome()
    }

    @objc func undo(_ sender: Any?) {
        guard !previewFocused else { return }
        if editingInputField { fieldUndoManager?.undo(); return }
        if let activeWebEditor { activeWebEditor.invoke("undo"); return }
        activeRich?.breakUndoCoalescing()
        activeDocument.undoContent()
        finishHistoryAction()
    }

    @objc func redo(_ sender: Any?) {
        guard !previewFocused else { return }
        if editingInputField { fieldUndoManager?.redo(); return }
        if let activeWebEditor { activeWebEditor.invoke("redo"); return }
        activeRich?.breakUndoCoalescing()
        activeDocument.redoContent()
        finishHistoryAction()
    }

    private var clipboardRanges: [Range<Int>] {
        let document = activeDocument
        var ranges: [Range<Int>] = []
        for selection in document.selections.items {
            let line = document.lineIndex(for: selection.head)
            let range = selection.isEmpty
                ? document.lineStart(line)..<document.lineEndWithNewline(line)
                : selection.start..<selection.end
            if let last = ranges.last, last.overlaps(range) {
                ranges[ranges.count - 1] = min(last.lowerBound, range.lowerBound)..<max(last.upperBound, range.upperBound)
            } else {
                ranges.append(range)
            }
        }
        return ranges
    }

    @objc func copy(_ sender: Any?) {
        guard !previewFocused else { return }
        if let activeWebEditor { activeWebEditor.invoke("copy"); return }
        if let rich = activeRich {
            rich.copy(sender)
            return
        }
        if let hex = activeHex {
            hex.copyBytes(to: pasteboard)
            return
        }
        let text = clipboardRanges.map { activeDocument.string(in: $0) }.joined(separator: "\n")
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    @objc func cut(_ sender: Any?) {
        guard !previewFocused else { return }
        if let activeWebEditor { activeWebEditor.invoke("cut"); return }
        if let rich = activeRich {
            rich.cut(sender)
            return
        }
        if let hex = activeHex {
            if hex.copyBytes(to: pasteboard) {
                hex.buffer.delete(backward: false)
                hex.changed()
            }
            return
        }
        copy(sender)
        activeDocument.replaceRanges(clipboardRanges.map { .init(range: $0, units: []) })
        activeEditor.afterEdit()
    }

    @objc func paste(_ sender: Any?) {
        guard !previewFocused else { return }
        if let activeWebEditor { activeWebEditor.invoke("paste"); return }
        if let hex = activeHex {
            hex.pasteBytes(from: pasteboard)
            return
        }
        if let rich = activeRich {
            rich.paste(sender)
            return
        }
        if let image = RichTextBuffer.image(from: pasteboard) {
            let document = activeDocument
            let ranges = document.selections.items.map { NSValue(range: NSRange(location: $0.start, length: $0.length)) }
            document.enterRichText()
            installCurrentMode(document)
            installActiveEditor()
            window?.makeFirstResponder(activeTab.focus)
            activeRich?.selectedRanges = ranges
            activeRich?.insertContent(image, replacing: ranges)
            refreshChrome()
            return
        }
        guard let text = RichTextBuffer.plainText(from: pasteboard), !text.isEmpty else { return }
        activeDocument.insertPastedText(text)
        activeEditor.afterEdit()
    }

    @objc override func selectAll(_ sender: Any?) {
        guard !previewFocused else { return }
        if let activeWebEditor { activeWebEditor.invoke("selectAll"); return }
        if let rich = activeRich {
            rich.selectAll(sender)
            return
        }
        if let hex = activeHex {
            hex.selectAll(sender)
            return
        }
        activeDocument.selectAll()
        activeEditor.afterEdit(scroll: false)
    }

    @objc func duplicateLine(_ sender: Any?) {
        activeDocument.duplicateLines()
        activeEditor.afterEdit()
    }

    @objc func deleteLine(_ sender: Any?) {
        activeDocument.deleteLines()
        activeEditor.afterEdit()
    }

    @objc func moveLineUp(_ sender: Any?) {
        activeDocument.moveLines(by: -1)
        activeEditor.afterEdit()
    }

    @objc func moveLineDown(_ sender: Any?) {
        activeDocument.moveLines(by: 1)
        activeEditor.afterEdit()
    }

    @objc func toggleComment(_ sender: Any?) {
        activeDocument.toggleLineComment()
        activeEditor.afterEdit()
    }

    @objc func indentMore(_ sender: Any?) {
        activeDocument.indentSelection()
        activeEditor.afterEdit()
    }

    @objc func indentLess(_ sender: Any?) {
        activeDocument.indentSelection(outdent: true)
        activeEditor.afterEdit()
    }

    @objc func insertLineAfter(_ sender: Any?) {
        activeDocument.insertLineAfter()
        activeEditor.afterEdit()
    }

    @objc func foldCode(_ sender: Any?) { if isTextEditor { activeEditor.fold() } }
    @objc func unfoldCode(_ sender: Any?) { if isTextEditor { activeEditor.unfold() } }
    @objc func foldAllCode(_ sender: Any?) { if isTextEditor { activeEditor.fold(all: true) } }
    @objc func unfoldAllCode(_ sender: Any?) { if isTextEditor { activeEditor.unfold(all: true) } }
    @objc func toggleLineNumbers(_ sender: Any?) {
        SettingsStore.shared.mutate { $0.lineNumbers.toggle() }
    }
    @objc func toggleIndentGuides(_ sender: Any?) {
        SettingsStore.shared.mutate { $0.showIndentGuides.toggle() }
        activeEditor.needsDisplay = true
    }
    @objc func toggleOccurrences(_ sender: Any?) {
        SettingsStore.shared.mutate { $0.highlightOccurrences.toggle() }
        activeEditor.needsDisplay = true
    }

    @objc func undoSelection(_ sender: Any?) {
        guard isTextEditor, !activeEditor.finishCaseChord(uppercase: true) else { return }
        activeDocument.undoSelection()
        activeEditor.afterEdit()
    }

    @objc func redoSelection(_ sender: Any?) {
        guard isTextEditor else { return }
        activeDocument.redoSelection()
        activeEditor.afterEdit()
    }

    @objc func expandToLine(_ sender: Any?) {
        guard isTextEditor, !activeEditor.finishCaseChord(uppercase: false) else { return }
        activeDocument.selectLine(extendIfSelected: true)
        activeEditor.afterEdit()
    }

    @objc func splitIntoLines(_ sender: Any?) {
        guard isTextEditor else { return }
        activeDocument.splitIntoLines()
        activeEditor.afterEdit()
    }

    @objc func addNextOccurrence(_ sender: Any?) {
        activeDocument.addNextOccurrence()
        activeEditor.afterEdit()
    }

    @objc func selectAllOccurrences(_ sender: Any?) {
        activeDocument.findAllOccurrences()
        activeEditor.afterEdit()
    }

    @objc func uniqueLines(_ sender: Any?) {
        activeDocument.sortUniqueLines()
        activeEditor.afterEdit()
    }

    var canRunTextCommand: Bool {
        !tabs.isEmpty && !textCommandBusy && !toolBusy && isTextEditor && activeTab.formatting == nil &&
            window?.firstResponder === activeEditor && !activeEditor.hasMarkedText()
    }

    private var canFormatText: Bool {
        isTextEditor && activeDocument.length > 0 && activeTab.formatting == nil && !activeEditor.hasMarkedText()
    }

    @objc func formatJSON(_ sender: Any?) { formatText(.json) }
    @objc func formatXML(_ sender: Any?) { formatText(.xml) }

    private func formatText(_ format: StructuredFormat) {
        guard canFormatText else { return }
        let tab = activeTab
        let document = tab.document
        let generation = document.generation
        let selections = document.selections
        let buffer = document.buffer
        let lines = document.lineIndex
        let indent = SettingsStore.shared.settings.indentUnit
        let work = {
            Result { try format.changes(buffer: buffer, lines: lines, selections: selections, indent: indent) }
        }
        let finish = { [weak self, weak tab] (result: Result<StructuredFormat.Changes, Error>) in
            guard let self, let tab else { return }
            tab.formatting = nil
            guard self.activeTab === tab else { return }
            self.updateStatusBar()
            guard self.activeDocument === document, self.isTextEditor, document.generation == generation,
                  document.selections.items == selections.items, !tab.editor.hasMarkedText() else { return }
            self.applyFormatting(result, format: format)
        }
        if buffer.count < 64 * 1024 {
            finish(work())
        } else {
            tab.formatting = format
            updateStatusBar()
            DispatchQueue.global(qos: .userInitiated).async {
                let result = work()
                DispatchQueue.main.async { finish(result) }
            }
        }
    }

    private func applyFormatting(_ result: Result<StructuredFormat.Changes, Error>, format: StructuredFormat) {
        let document = activeDocument
        window?.makeFirstResponder(activeEditor)
        do {
            let changes = try result.get()
            let selected = document.selections.items.filter { !$0.isEmpty }
            let whole = selected.isEmpty || selected.first?.length == document.length
            if whole && document.canInferSyntax {
                document.syntax = SyntaxRegistry.syntax(named: format.rawValue)
                activeEditor.syntaxDidChange()
            }
            if !changes.edits.isEmpty {
                document.perform(changes.edits, selectionAfter: changes.selections)
                document.endUndoGroup()
            }
            activeEditor.afterEdit()
        } catch let failure as StructuredFormat.Failure {
            let offset = failure.offset
            document.endUndoGroup()
            document.selections.setPrimary(.caret(offset))
            activeEditor.scrollToCaret()
            let line = document.lineIndex(for: offset) + 1
            let column = document.column(of: offset) + 1
            let message = T("Invalid \(format.rawValue) at line \(line), column \(column) — \(failure.reason)",
                            "\(format.rawValue) 格式有误，第 \(line) 行第 \(column) 列 — \(L(failure.reason))")
            statusBar.leftText = message
            statusBar.compactText = message
        } catch {
            presentError(error, message: "Could not format \(format.rawValue)")
        }
    }

    // MARK: - Find

    private var findText: String { activeRich?.string ?? activeDocument.string(in: 0..<activeDocument.length) }
    private var findSelection: NSRange {
        activeRich?.selectedRange() ?? NSRange(location: activeDocument.selections.primary.start, length: activeDocument.selections.primary.length)
    }

    private func bindFindDocument() {
        if activeWebEditor != nil { findPanel?.isHidden = true }
        guard findDocument !== activeDocument || findModeID != activeDocument.modeID else { return }
        if let old = findDocument?.layout as? EditorView {
            old.findMatches = FindIndex()
            old.findQuery = ""
            old.needsDisplay = true
        }
        largeFind.cancel()
        lastFindText = ""
        findDocument = activeDocument
        findModeID = activeDocument.modeID
        findScopes = nil; findScopeText = ""; lastFindRange = nil; skipEmptyReplacement = nil
        findScopeGeneration = activeDocument.generation; findScopeInvalid = false
        findPanel?.setSelectionScope(false)
    }

    private func updateFindScope() {
        bindFindDocument()
        if activeRich == nil {
            let generation = activeDocument.generation
            if generation != findScopeGeneration {
                if var scopes = findScopes {
                    if generation == findScopeGeneration + 1 {
                        for edit in activeDocument.lastAppliedEdits { scopes = TextSearch.shifted(scopes, by: [edit]) }
                        findScopes = scopes
                    } else { findScopes = []; findScopeInvalid = true }
                }
                lastFindRange = nil
                skipEmptyReplacement = nil
                findScopeGeneration = generation
            }
            return
        }
        let text = findText
        if let scopes = findScopes, findScopeText != text {
            do {
                let old = Array(findScopeText.utf16), new = Array(text.utf16)
                var start = 0, end = 0
                while start < min(old.count, new.count) && old[start] == new[start] { start += 1 }
                while end < min(old.count, new.count) - start && old[old.count-1-end] == new[new.count-1-end] { end += 1 }
                let edit = Document.EditRequest(range: start..<(old.count-end), units: Array(new[start..<(new.count-end)]))
                // An untracked compound rich-text edit must not expand a scope
                // across its unselected gaps. Require recapture in that case.
                if scopes.contains(where: {
                    edit.range.lowerBound < NSMaxRange($0) && edit.range.upperBound > $0.location &&
                    !(edit.range.lowerBound >= $0.location && edit.range.upperBound <= NSMaxRange($0))
                }) {
                    findScopes = []; findScopeInvalid = true
                } else { findScopes = TextSearch.shifted(scopes, by: [edit]) }
            }
        }
        findScopeText = text
        findScopeGeneration = activeDocument.generation
        if lastFindText != text { lastFindRange = nil; skipEmptyReplacement = nil; lastFindText = text }
    }

    @objc func showFind(_ sender: Any?) {
        if let activeWebEditor { activeWebEditor.invoke("findReplace"); return }
        incrementalFind = false
        showFindPanel()
    }
    @objc func showIncrementalFind(_ sender: Any?) {
        showFindPanel(); incrementalFind = true
        findPanelDidChangeQuery(findPanel?.query ?? "", caseSensitive: false, regex: false, wholeWord: false)
    }
    @objc func findNextAction(_ sender: Any?) { findStep(forward: true) }
    @objc func findPreviousAction(_ sender: Any?) { findStep(forward: false) }
    @objc func findAllAction(_ sender: Any?) { findPanelSelectAll() }
    @objc func replaceNextAction(_ sender: Any?) {
        if findPanel == nil { showReplacePanel(nil); return }
        findPanelReplace(with: findPanel?.replacement ?? "", all: false)
    }
    @objc func replaceAllAction(_ sender: Any?) {
        if findPanel == nil { showReplacePanel(nil); return }
        findPanelReplace(with: findPanel?.replacement ?? "", all: true)
    }
    @objc func quickFind(_ sender: Any?) { quickFind(forward: true) }
    @objc func quickFindPrevious(_ sender: Any?) { quickFind(forward: false) }
    private func quickFind(forward: Bool) {
        endPreview()
        guard activeHex == nil else { return }
        if findSelection.length == 0, activeRich == nil, let word = activeDocument.wordRange(at: findSelection.location) {
            activeDocument.selections = SelectionSet([Selection(word.lowerBound, word.upperBound)])
        }
        useSelection(replace: false)
        if var options = findPanel?.options { options.regex = false; findPanel?.options = options }
        findStep(forward: forward)
    }

    @objc func useSelectionForFind(_ sender: Any?) { useSelection(replace: false) }
    @objc func useSelectionForReplace(_ sender: Any?) { useSelection(replace: true) }
    private func useSelection(replace: Bool) {
        endPreview()
        guard activeHex == nil else { return }
        var range = findSelection
        if range.length == 0, activeRich == nil, let word = activeDocument.wordRange(at: range.location) {
            range = NSRange(location: word.lowerBound, length: word.count)
        }
        guard range.length > 0 else { return }
        let text = selectedString(range)
        if findPanel == nil { showFindPanel(seedSelection: false); hideFindPanel() }
        if replace { findPanel?.replaceField.stringValue = text }
        else { findPanel?.searchField.stringValue = text; lastFindRange = nil }
        findPanel?.remember(replacement: replace)
        refreshFindMatches()
    }

    private func showFindPanel(seedSelection: Bool = true) {
        guard activeTab.gitDiff == nil else { return }
        guard activeWebEditor == nil else { return }
        endPreview()
        bindFindDocument()
        if findPanel == nil {
            let panel = FindPanelView()
            panel.delegate = self
            panel.isHidden = true
            findPanel = panel
            editorArea.addSubview(panel)
        }
        guard let findPanel else { return }
        findPanel.configureForBinary(activeHex != nil)
        findPanel.showReplaceRow(false)
        findPanel.isHidden = false
        let selection = findSelection
        if seedSelection, activeHex == nil, selection.length > 0, !findPanel.inSelection {
            findPanel.searchField.stringValue = selectedString(selection)
            lastFindRange = nil
        }
        layoutChrome()
        findPanel.focusSearch()
        refreshFindMatches()
    }

    @objc func hideFindPanel(_ sender: Any? = nil) {
        guard let findPanel else { return }
        findPanel.remember()
        findPanel.isHidden = true
        // Esc must also cancel a queued Next/Select All on a slow scan.
        if largeFind.result == nil { largeFind.cancel() }
        incrementalFind = false
        activeEditor.findQuery = ""
        activeEditor.findMatches = FindIndex()
        activeEditor.needsDisplay = true
        activeRich?.clearFindHighlights()
        layoutChrome()
        window?.makeFirstResponder(documentFocus)
    }

    @objc func showReplacePanel(_ sender: Any?) {
        if let activeWebEditor { activeWebEditor.invoke("findReplace"); return }
        incrementalFind = false
        showFindPanel(seedSelection: findPanel?.isHidden != false)
        findPanel?.showReplaceRow(true)
        layoutChrome()
    }

    private func currentSearch() -> TextSearch? {
        guard activeWebEditor == nil else { return nil }
        guard let findPanel, !findPanel.query.isEmpty else { return nil }
        do { return try TextSearch(findPanel.query, options: findPanel.options) }
        catch { findPanel.setMatchCount(error.localizedDescription, error: true); return nil }
    }

    private func largeMatches(_ search: TextSearch, panel: FindPanelView, incremental: Bool = false) -> FindIndex? {
        let document = activeDocument
        let key = FindWorker.Key(mode: document.modeID, generation: document.generation,
                                 query: panel.query, options: panel.options, scopes: findScopes)
        if key != largeFind.key { panel.setMatchCount(T("Searching…", "查找中…")) }
        largeFind.start(key, buffer: document.buffer, search: search,
                        incremental: incremental ? findSelection.location : nil) { [weak self, weak document, weak panel] index, complete in
            guard let self, let document, let panel, self.activeDocument === document,
                  document.generation == key.generation, document.modeID == key.mode,
                  panel.query == key.query, self.findScopes == key.scopes else { return }
            if !panel.isHidden {
                self.activeEditor.findMatches = index
                self.activeEditor.needsDisplay = true
            }
            let selection = self.findSelection
            let i = index.lowerBound(selection.location)
            let prefix = i < index.count && index.range(i) == selection ? "\(i+1) / " : ""
            panel.setMatchCount(complete ? (index.isEmpty ? "No results" : "\(prefix)\(index.count) matches") : T("Searching…", "查找中…"))
            if self.findScopeInvalid { panel.setMatchCount("Selection changed; turn Selection off and on to recapture.", error: true); return }
            if complete, let step = self.largeFind.pendingStep {
                self.largeFind.pendingStep = nil
                self.findStep(forward: step)
            } else if complete, self.largeFind.selectAll {
                self.largeFind.selectAll = false
                self.findPanelSelectAll()
            } else if let start = self.largeFind.incrementalStart, self.incrementalFind && !panel.isHidden {
                let match = index.lowerBound(start)
                if complete || match < index.count { self.largeFind.incrementalStart = nil }
                if match < index.count || (complete && panel.options.wrap && !index.isEmpty) {
                    self.selectFindRange(index.range(match < index.count ? match : 0))
                }
            }
        }
        return largeFind.result
    }

    private func refreshFindMatches(incremental: Bool = false) {
        guard activeWebEditor == nil else { return }
        guard let panel = findPanel, !panel.isHidden else { return }
        updateFindScope()
        guard activeHex == nil else {
            let invalid = !panel.query.isEmpty && panel.byteQuery == nil
            panel.setMatchCount(invalid ? "Invalid bytes" : "", error: invalid)
            return
        }
        if panel.query.isEmpty || !useLargeFind { largeFind.cancel() }
        activeEditor.findQuery = panel.isHidden ? "" : panel.query
        activeEditor.findMatches = FindIndex()
        activeRich?.clearFindHighlights()
        defer { activeEditor.needsDisplay = true }
        guard !panel.query.isEmpty else { panel.setMatchCount(""); return }
        guard let search = currentSearch() else { largeFind.cancel(); return }
        if useLargeFind {
            _ = largeMatches(search, panel: panel, incremental: incremental)
            return
        }
        let matches = search.matches(in: findText, scopes: findScopes).map(\.range)
        if !panel.isHidden {
            for range in matches { activeEditor.findMatches.append(range) }
            activeRich?.showFindHighlights(matches)
        }
        let selected = matches.firstIndex(of: findSelection)
        if findScopeInvalid {
            panel.setMatchCount("Selection changed; turn Selection off and on to recapture.", error: true)
            return
        }
        panel.setMatchCount(matches.isEmpty ? "No results" : "\(selected.map { "\($0 + 1) of " } ?? "")\(matches.count) \(matches.count == 1 ? "match" : "matches")")
    }

    private func selectFindRange(_ range: NSRange) {
        if let rich = activeRich {
            rich.setSelectedRange(range); rich.scrollRangeToVisible(range)
        } else {
            activeDocument.selections = SelectionSet([Selection(range.location, NSMaxRange(range))])
            activeEditor.afterEdit()
        }
        lastFindRange = range; skipEmptyReplacement = nil; lastFindText = activeRich?.string ?? ""
        refreshFindMatches()
    }

    private func findStep(forward: Bool) {
        endPreview()
        if findPanel == nil {
            showFindPanel(seedSelection: false)
            if findPanel?.query.isEmpty == false { hideFindPanel() }
        }
        guard let panel = findPanel, !panel.query.isEmpty else { showFindPanel(); return }
        panel.remember()
        if let hex = activeHex {
            guard let bytes = panel.byteQuery, !bytes.isEmpty else { panel.setMatchCount("Invalid bytes", error: true); return }
            let found = hex.buffer.find(bytes, backwards: !forward)
            if found { hex.changed() }
            panel.setMatchCount(found ? String(format: "0x%08llX", Int64(hex.buffer.offset)) : "No results")
            return
        }
        updateFindScope()
        guard let search = currentSearch() else { return }
        if useLargeFind {
            guard let index = largeMatches(search, panel: panel) else { largeFind.pendingStep = forward; return }
            let selection = findSelection
            if let hit = index.next(selection, forward: forward, skipEmpty: selection.length == 0 && lastFindRange == selection, wrap: panel.options.wrap) {
                selectFindRange(hit)
            } else { panel.setMatchCount(index.isEmpty ? "No results" : (forward ? "End of search range" : "Start of search range")) }
            return
        }
        let matches = search.matches(in: findText, scopes: findScopes).map(\.range)
        let selection = findSelection
        let repeatedZero = selection.length == 0 && lastFindRange == selection
        let candidate: NSRange?
        if forward {
            candidate = matches.first { $0.location >= NSMaxRange(selection) && !(repeatedZero && $0 == selection) }
                ?? (panel.options.wrap ? matches.first : nil)
        } else {
            candidate = matches.last { NSMaxRange($0) <= selection.location && !(repeatedZero && $0 == selection) }
                ?? (panel.options.wrap ? matches.last : nil)
        }
        guard let candidate else {
            panel.setMatchCount(matches.isEmpty ? "No results" : (forward ? "End of search range" : "Start of search range"))
            return
        }
        selectFindRange(candidate)
    }

    // MARK: - Goto Anything / Command palette

    @objc func nextSearchResult(_ sender: Any?) { projectSearch?.moveResult(forward: true) }
    @objc func previousSearchResult(_ sender: Any?) { projectSearch?.moveResult(forward: false) }

    @objc func showFindInFiles(_ sender: Any?) {
        showProjectSearch(root: sidebarRoot, seed: true)
    }

    private func chooseSearchFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = L("Search Folder")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        showProjectSearch(root: url, resetScope: true)
    }

    func showProjectSearch(root: URL?, seed: Bool = false, resetScope: Bool = false) {
        let search = projectSearch ?? ProjectSearchView(root: root)
        projectSearch = search
        if search.root != root || resetScope { search.setFolder(root) }
        if seed, activeHex == nil, activeWebEditor == nil, !editingInputField {
            let range = findSelection
            if range.length > 0 {
                let text = activeRich.map { ($0.string as NSString).substring(with: range) }
                    ?? activeDocument.string(in: range.location..<NSMaxRange(range))
                search.seed(text)
            }
        }
        search.snapshots = { [weak self, weak search] scope in
            guard let self, let search else { return [] }
            return self.tabs.compactMap { tab in
                let doc = tab.document
                guard doc.binary == nil, doc.webDocument == nil else { return nil }
                let id = doc.modeID.uuidString
                let prefix = search.root.map { $0.standardizedFileURL.path + "/" } ?? ""
                let title = doc.url.map { $0.path.hasPrefix(prefix) ? String($0.path.dropFirst(prefix.count)) : $0.path } ?? doc.remote?.title ?? doc.tabTitle + T(" (unsaved)", "（未保存）")
                guard scope.contains(doc.url, title: title, isOpen: true, isCurrent: doc === self.activeDocument) else { return nil }
                if doc.richText == nil && doc.length > ProjectSearch.fileLimit {
                    return SearchSource(id: id, url: doc.url, title: title, text: "", isCurrent: doc === self.activeDocument,
                                        buffer: doc.buffer, generation: doc.generation)
                }
                let text = doc.richText?.storage.string ?? doc.string(in: 0..<doc.length)
                return SearchSource(id: id, url: doc.url, title: title, text: text, isCurrent: doc === self.activeDocument)
            }
        }
        search.onChooseFolder = { [weak self] in self?.chooseSearchFolder() }
        search.onOpen = { [weak self] hit in self?.openSearchHit(hit) }
        search.onClose = { [weak self] in self?.sidebar.showFiles() }
        search.onReplace = { [weak self] sources, search, replacement, hit in
            guard let self else { throw SearchFailure(message: "Editor window is closed.") }
            return try self.replaceProjectSources(sources, search: search, replacement: replacement, single: hit)
        }
        presentSearch(search)
    }

    private func presentSearch(_ search: ProjectSearchView) {
        if overlayPanel != nil { hideOverlay(restoreFocus: false) }
        search.sshLabel = sshFolder?.session.profile.label ?? activeDocument.remote?.profile.label
        sidebar.show(search)
        showSelectedPanel()
        sidebar.layoutSubtreeIfNeeded()
        search.query.focus()
        search.query.scrollToVisible(search.query.bounds)
    }

    /// Preflight every file before changing any buffer. Closed files become
    /// undoable modified tabs; disk writes use the existing Save All conflict checks.
    func replaceProjectSources(_ sources: [SearchSource], search: TextSearch, replacement: String, single: ProjectSearchHit? = nil) throws -> (Int, Int) {
        struct Plan {
            let document: Document
            let existing: EditorTab?
            let edits: [Document.EditRequest]
        }
        var plans: [Plan] = []
        for source in sources {
            let existing = tabs.first { tab in
                tab.document.modeID.uuidString == source.id ||
                    source.url != nil && tab.document.url?.standardizedFileURL == source.url?.standardizedFileURL
            }
            let document: Document
            if let existing { document = existing.document }
            else if let url = source.url {
                // Match disk Markdown source without changing its image links.
                document = try Document.load(url: url, renderMarkdown: false)
            } else { throw SearchFailure(message: "An unsaved search tab was closed. Run Find again.") }
            guard document.binary == nil else { throw SearchFailure(message: "\(source.title) is in Hex Mode. Run Find again.") }
            guard document.webDocument == nil else { throw SearchFailure(message: "\(source.title) is managed by a visual editor.") }
            let current = document.richText?.storage.string ?? document.string(in: 0..<document.length)
            let unchanged = source.generation.map { document.modeID.uuidString == source.id && document.generation == $0 }
                ?? current.utf8.elementsEqual(source.text.utf8)
            guard unchanged else {
                throw SearchFailure(message: "\(source.title) changed after the search. Run Find again.")
            }
            if document.externalChange(beforeSaving: true) != nil {
                throw SearchFailure(message: "\(source.title) changed on disk. Reload it and run Find again.")
            }
            // Match in the complete document so lookarounds and capture groups survive a single replacement.
            let matches = search.matches(in: current).filter { single == nil || $0.range == single?.range }
            if let single, single.source.id != source.id || matches.count != 1 {
                throw SearchFailure(message: L("Run Find with the current query and scope before replacing."))
            }
            let edits = try search.edits(in: current, matches: matches, replacement: replacement)
            if !edits.isEmpty { plans.append(Plan(document: document, existing: existing, edits: edits)) }
        }
        for plan in plans {
            if let rich = plan.existing?.richEditor { rich.replaceSearchResults(plan.edits) }
            else {
                plan.document.perform(plan.edits, selectionAfter: SelectionSet([.caret(plan.edits[0].range.lowerBound)]))
                if plan.existing == nil { addTab(document: plan.document) }
                else { plan.existing?.editor.afterEdit(scroll: false) }
            }
        }
        refreshChrome()
        return (plans.reduce(0) { $0 + $1.edits.count }, plans.count)
    }

    func openSearchHit(_ hit: ProjectSearchHit) -> String? {
        if let index = tabs.firstIndex(where: { $0.document.modeID.uuidString == hit.source.id }) {
            activate(index: index)
        } else if let url = hit.source.url {
            guard FileManager.default.isReadableFile(atPath: url.path) else { return "File is no longer available. Run Find again." }
            open(urls: [url], allowPreview: false)
            if pendingOpens[url] != nil { sourceAfterOpen[url] = nil; searchAfterOpen[url] = hit; return nil }
            guard activeDocument.url == url else { return "Could not open the result." }
        } else { return "This unsaved tab was closed. Run Find again." }
        guard activeHex == nil else { return "This file is open in Hex Mode. Switch to text and run Find again." }
        guard activeWebEditor == nil else { return T("This file now uses a visual editor.", "此文件当前使用可视化编辑器。") }
        var range = hit.range
        if let revision = hit.source.generation {
            guard activeDocument.modeID.uuidString == hit.source.id, activeDocument.generation == revision else {
                return T("File changed. Run Find again.", "文件已变化，请重新搜索。")
            }
        } else if let stamp = hit.source.stamp {
            guard let url = hit.source.url, !activeDocument.isDirty, activeDocument.diskVersion?.lastChecked == stamp,
                  DiskStamp(url) == stamp else { return T("File changed. Run Find again.", "文件已变化，请重新搜索。") }
            if let rich = activeDocument.richText { range = rich.displayedRange(for: range) }
        } else {
            let current = activeRich?.string ?? activeDocument.string(in: 0..<activeDocument.length)
            if !current.utf8.elementsEqual(hit.source.text.utf8) {
                if let buffer = activeDocument.richText, !activeDocument.isDirty,
                   activeDocument.string(in: 0..<activeDocument.length) == hit.source.text {
                    range = buffer.displayedRange(for: range)
                } else { return "The contents changed. Run Find again to update the results." }
            }
        }
        guard NSMaxRange(range) <= (activeRich?.textStorage?.length ?? activeDocument.length)
        else { return "Run Find again to update the results." }
        endPreview()
        if let rich = activeRich {
            rich.setSelectedRange(range)
            rich.scrollRangeToVisible(range)
        } else {
            activeDocument.selections.setPrimary(Selection(range.location, NSMaxRange(range)))
            activeEditor.afterEdit()
        }
        window?.makeKeyAndOrderFront(nil)
        if let split, split.sourceCollapsed { expandSource(in: split) }
        else { window?.makeFirstResponder(activeTab.focus) }
        return nil
    }

    @objc func showGotoAnything(_ sender: Any?) {
        presentOverlay(mode: .files)
    }

    @objc func showCommandPalette(_ sender: Any?) {
        presentOverlay(mode: .commands)
    }

    @objc func showGotoLine(_ sender: Any?) {
        presentOverlay(mode: .files)
        let prefix = activeHex == nil ? ":" : ":0x"
        overlayPanel?.field.stringValue = prefix
        overlayPanel?.field.currentEditor()?.selectedRange = NSRange(location: prefix.utf16.count, length: 0)
        rebuildOverlayItems(query: prefix)
    }

    private var symbolResultsQuery: String?
    private var projectSymbols: ProjectSymbols?
    private var headings: [MarkdownHeading]?
    private var hasOutline: Bool {
        guard !tabs.isEmpty, activeTab.gitDiff == nil, activeHex == nil, activeWebEditor == nil else { return false }
        let doc = activeDocument
        return doc.syntax.name == "Markdown" || doc.url.map(MarkdownAssets.isMarkdown) == true || activeRich != nil
    }

    private func showOutline(_ panel: OverlayPanelView, query: String) {
        guard let headings else {
            if searchTask != nil { return }
            panel.setItems([OverlayItem(title: T("Reading headings…", "正在读取标题…"), detail: "")])
            let doc = activeDocument, rich = activeRich?.string
            let source = rich == nil ? (doc.buffer, doc.lineIndex) : nil
            searchTask = Task.detached(priority: .userInitiated) { [weak self, weak panel] in
                let buffer = source?.0 ?? GapBuffer(string: rich ?? "")
                let index = source?.1 ?? LineIndex(units: buffer.units)
                let matches = MarkdownHeading.scan(buffer, index)
                await MainActor.run { [weak self, weak panel] in
                    guard let self, let panel, !Task.isCancelled, self.overlayPanel === panel,
                          self.activeDocument === doc else { return }
                    self.headings = matches
                    self.showOutline(panel, query: self.overlayQuery)
                }
            }
            return
        }
        let caret = activeRich?.selectedRange().location ?? activeDocument.selections.primary.start
        var selected = 0
        var items: [OverlayItem] = []
        for h in headings where query.isEmpty || h.title.localizedCaseInsensitiveContains(query) {
            if h.offset <= caret && query.isEmpty { selected = items.count }
            let label = String(repeating: "    ", count: h.level-1) + (h.title.isEmpty ? T("Untitled", "无标题") : h.title)
            items.append(OverlayItem(title: label, detail: T("Line \(h.line + 1)", "第 \(h.line + 1) 行"),
                                     keyHint: "H\(h.level)", payload: h))
        }
        if items.isEmpty { items.append(OverlayItem(title: T("No matching headings", "没有匹配的标题"), detail: "")) }
        showOverlayResults(items, query: query, in: panel)
        panel.highlight(selected)
    }

    @objc func showProjectSymbols(_ sender: Any?) {
        presentOverlay(mode: .projectSymbols)
    }

    private func showProjectSymbols(_ panel: OverlayPanelView, query: String) {
        guard let root = projectRoot else {
            showOverlayResults([OverlayItem(title: T("Open a local folder to search symbols", "请先打开本地目录"), detail: "")],
                               query: query, in: panel)
            return
        }
        guard let symbols = projectSymbols else {
            if searchTask != nil { return }
            var buffers: [URL:ProjectSymbols.Snapshot] = [:]
            for tab in tabs {
                let doc = tab.document
                guard let url = doc.url, doc.isDirty, SidebarFiles.includes(root, url) else { continue }
                let useText = doc.binary == nil && doc.webDocument == nil && doc.length <= ProjectSymbols.fileLimit / 2
                buffers[url] = (useText ? doc.buffer : nil, doc.generation)
            }
            panel.summary = T("Scanning…", "扫描中…")
            panel.setItems([OverlayItem(title: root.lastPathComponent, detail: T("Local folder", "本地目录"))])
            searchTask = Task.detached(priority: .userInitiated) { [weak self, weak panel, buffers] in
                let result = ProjectSymbols(root: root, edited: buffers)
                await MainActor.run { [weak self, weak panel] in
                    guard let self, let panel, !Task.isCancelled, self.overlayPanel === panel, self.projectRoot == root else { return }
                    self.projectSymbols = result
                    self.showProjectSymbols(panel, query: self.overlayQuery)
                }
            }
            return
        }
        searchTask?.cancel()
        symbolResultsQuery = nil
        searchTask = Task.detached(priority: .userInitiated) { [weak self, weak panel] in
            let matches = symbols.filter(query)
            await MainActor.run { [weak self, weak panel] in
                guard let self, let panel, !Task.isCancelled, self.overlayPanel === panel, self.overlayQuery == query else { return }
                var items = matches.rows.map {
                    OverlayItem(title: $0.name, detail: "\($0.kind)  ·  \($0.file.path):\($0.line)", payload: $0)
                }
                if items.isEmpty { items.append(OverlayItem(title: T("No matching symbols", "没有匹配的符号"), detail: root.lastPathComponent)) }
                var summary = matches.total > matches.rows.count ? "\(matches.rows.count)/\(matches.total)" : "\(matches.total)"
                if symbols.truncated { summary += T(" · Partial", " · 部分结果") }
                if symbols.skipped > 0 { summary += T(" · \(symbols.skipped) skipped", " · 跳过 \(symbols.skipped)") }
                self.symbolResultsQuery = query
                panel.summary = summary
                self.showOverlayResults(items, query: query, in: panel)
            }
        }
    }

    @objc func showSymbolPanel(_ sender: Any?) {
        if hasOutline { presentOverlay(mode: .outline); return }
        presentOverlay(mode: .files)
        overlayPanel?.field.stringValue = "@"
        rebuildOverlayItems(query: "@")
    }

    private func presentOverlay(mode: OverlayMode) {
        hideOverlay()
        overlayMode = mode
        if mode != .outline { ensureProjectRoot() }
        let panel = OverlayPanelView(frame: NSRect(x: 0, y: 44, width: 600, height: 40))
        panel.delegate = self
        panel.placeholder = mode == .drafts ? T("Search temporary tabs by title or text…","搜索临时标签标题或正文…") : L(mode == .files ? "Goto Anything…  (⌘P)" : "Command Palette…  (⇧⌘P)")
        if mode == .projectSymbols {
            panel.placeholder = T("Project symbols · Name or path…", "项目符号 · 输入名称或路径…")
        }
        if mode == .outline { panel.placeholder = T("Markdown Outline · Filter headings…", "Markdown 大纲 · 筛选标题…") }
        overlayPanel = panel
        editorArea.addSubview(panel)
        layoutChrome()
        rebuildOverlayItems(query: "")
        panel.field.stringValue = ""
        window?.makeFirstResponder(panel.field)
    }

    private func hideOverlay(restoreFocus: Bool = true) {
        searchTask?.cancel()
        searchTask = nil
        headings = nil
        projectSymbols = nil
        overlayItems = []
        overlayPanel?.removeFromSuperview()
        overlayPanel = nil
        if restoreFocus { window?.makeFirstResponder(documentFocus) }
    }

    private func rebuildOverlayItems(query: String) {
        guard let overlayPanel else { return }
        if overlayMode != .outline && overlayMode != .projectSymbols { searchTask?.cancel() }
        overlayQuery = query
        var items: [OverlayItem] = []
        switch overlayMode {
        case .projectSymbols:
            showProjectSymbols(overlayPanel, query: query)
            return
        case .outline:
            showOutline(overlayPanel, query: query)
            return
        case .files:
            if query.hasPrefix(":") {
                let lineText = query.dropFirst()
                if let hex = activeHex {
                    let value = lineText.lowercased()
                    let offset = value.hasPrefix("0x") ? Int(value.dropFirst(2), radix: 16) : Int(value)
                    if let offset, (0...hex.buffer.data.count).contains(offset) {
                        let address = String(format: "0x%08llX", Int64(offset))
                        items.append(OverlayItem(title: T("Go to byte \(address)", "跳转到字节 \(address)"), detail: "\(offset) decimal",
                                                 payload: ["offset": offset]))
                    } else {
                        items.append(OverlayItem(title: L("Enter a byte offset in hex (0x…) or decimal"),
                                                 detail: "0 – \(hex.buffer.data.count)", payload: nil))
                    }
                } else if isTextEditor, let line = Int(lineText), line > 0 {
                    items.append(OverlayItem(title: T("Go to line \(line)", "跳转到第 \(line) 行"), detail: "", payload: ["line": line]))
                }
            } else if query.hasPrefix("@") && isTextEditor {
                let needle = String(query.dropFirst())
                for symbol in symbols() where needle.isEmpty || symbol.title.lowercased().contains(needle.lowercased()) {
                    items.append(symbol)
                }
            } else {
                let open = tabs.enumerated().map { index, tab in
                    let doc = tab.document
                    let detail: String
                    if let url = doc.url {
                        detail = url.deletingLastPathComponent().path
                    } else {
                        let sample = doc.richText.map { String($0.storage.string.prefix(80)) }
                            ?? doc.string(in: 0..<min(doc.length, 80))
                        let line = sample.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
                        detail = "unsaved buffer #\(index + 1)" + (line.isEmpty ? "" : "  ·  " + line)
                    }
                    return OverlayItem(title: doc.displayName, detail: detail, payload: doc)
                }
                let opened = Set(tabs.compactMap { $0.document.url })
                let files = projectFiles
                if files.count > 1000 {
                    // Do not let a slow result replace a later query or open
                    // the previous query's selection while it is pending.
                    overlayItems = []
                    overlayPanel.setItems([])
                    searchTask = Task.detached(priority: .userInitiated) { [weak self, weak overlayPanel] in
                        let matches = Self.fileMatches(query, open: open, opened: opened, files: files)
                        await MainActor.run { [weak self, weak overlayPanel] in
                            guard let self, let overlayPanel, self.overlayPanel === overlayPanel,
                                  !Task.isCancelled, self.overlayQuery == query else { return }
                            self.showOverlayResults(matches, query: query, in: overlayPanel)
                        }
                    }
                    return
                }
                items = Self.fileMatches(query, open: open, opened: opened, files: files)
            }
        case .drafts:
            let drafts = tabs.enumerated().compactMap { i, tab -> (Int, Document, String)? in
                guard tab.document.url == nil else { return nil }
                return (i, tab.document, tab.title)
            }
            items = drafts.compactMap { i, doc, title in
                guard query.isEmpty || title.localizedCaseInsensitiveContains(query) else { return nil }
                return OverlayItem(title: title, detail: T("Temporary tab","临时标签") + " #\(i+1)", payload: doc)
            }
            if !query.isEmpty {
                let candidates = drafts.compactMap { i, doc, title -> (UUID, String?, GapBuffer?)? in
                    guard doc.binary == nil, doc.webDocument == nil, !title.localizedCaseInsensitiveContains(query) else { return nil }
                    let text = doc.deferredDraft ?? doc.richText?.storage.string
                    return (doc.modeID, text, text == nil ? doc.buffer : nil)
                }
                let titles = items
                searchTask = Task.detached(priority: .userInitiated) { [weak self, weak overlayPanel] in
                    var hits: [(UUID,String)] = []
                    for (id, text, gap) in candidates {
                        if Task.isCancelled { return }
                        guard let value = text ?? gap.map({ $0.substring(0..<$0.count) }),
                              let hit = value.range(of: query, options: .caseInsensitive) else { continue }
                        hits.append((id, String(value[hit.lowerBound...].prefix(100)).replacingOccurrences(of: "\n", with: " ")))
                    }
                    let matches = hits
                    await MainActor.run { [weak self, weak overlayPanel] in
                        guard let self, !Task.isCancelled, let overlayPanel, self.overlayPanel === overlayPanel, self.overlayQuery == query else { return }
                        let docs = Dictionary(uniqueKeysWithValues: self.tabs.map { ($0.document.modeID, $0.document) })
                        let extra = matches.compactMap { id, preview -> OverlayItem? in
                            guard let doc = docs[id] else { return nil }
                            return OverlayItem(title: doc.tabTitle, detail: preview, payload: doc)
                        }
                        self.showOverlayResults(titles + extra, query: query, in: overlayPanel)
                    }
                }
            }
        case .commands:
            let commands = CommandCatalog.all.filter { command in
                if let item = command.menuItem { return self.validateMenuItem(item) }
                if command.id == "git.history" { return activeDocument.url != nil }
                if command.id.hasPrefix("tools."), let tool = DataTool.allCases.first(where: { $0.id == command.id }) { return canRun(tool) }
                if command.id == "file.diagram" { return PluginLibrary.shared.enabled(PluginLibrary.drawIOID) != nil }
                if command.id == "goto.symbol" && hasOutline { return true }
                if isTextEditor { return command.id != "hex.insert" }
                if (activeRich != nil || activeWebEditor != nil) && (command.id.hasPrefix("hex.") || command.id == "goto.line") { return false }
                if activeWebEditor != nil && command.id.hasPrefix("find.") &&
                    !["find.files", "find.show", "find.replace"].contains(command.id) { return false }
                if command.id.hasPrefix("edit.") { return ["edit.undo", "edit.redo"].contains(command.id) }
                return !command.id.hasPrefix("selection.") &&
                    !["goto.symbol", "view.wrap", "view.minimap", "view.fold", "view.unfold", "view.foldAll", "view.unfoldAll", "view.indentGuides", "view.occurrences"].contains(command.id)
            }.map { command in
                if hasOutline && command.id == "goto.symbol" {
                    return EditorCommand(id: command.id, title: T("Goto: Markdown Outline…", "跳转：Markdown 大纲…"), shortcut: command.shortcut)
                }
                if activeHex != nil && command.id == "goto.line" {
                    return EditorCommand(id: command.id, title: "Goto: Go to Byte Offset…", shortcut: command.shortcut)
                }
                return command
            }
            if query.isEmpty {
                items = commands.map { OverlayItem(title: $0.title, detail: "", keyHint: $0.shortcut, payload: $0.id) }
            } else {
                items = commands.compactMap { command -> (OverlayItem, Double)? in
                    guard let score = command.match(query) else { return nil }
                    return (OverlayItem(title: command.title, detail: "", keyHint: command.shortcut, payload: command.id), score)
                }
                .sorted { $0.1 > $1.1 }
                .map(\.0)
            }
        }
        showOverlayResults(items, query: query, in: overlayPanel)
    }

    private func showOverlayResults(_ items: [OverlayItem], query: String, in panel: OverlayPanelView) {
        if items.isEmpty, case .files = overlayMode, !query.hasPrefix(":") {
            overlayItems = [OverlayItem(title: L(scanningProject ? "Scanning files…" : "No matching files"), detail: "")]
        } else {
            overlayItems = items
        }
        panel.setItems(overlayItems)
        layoutChrome()
    }

    private func symbols() -> [OverlayItem] {
        let definition = activeDocument.syntax
        let interesting: String
        switch definition.name {
        case "Swift": interesting = #"^\s*(?:func|class|struct|enum|protocol|extension|typealias|let|var)\s+"#
        case "Python": interesting = #"^\s*(?:def|class)\s+"#
        case "JavaScript", "TypeScript": interesting = #"^\s*(?:function|class|const|let|var|interface|type)\s+"#
        case "Go": interesting = #"^\s*(?:func|type|const|var)\s+"#
        case "Rust": interesting = #"^\s*(?:fn|struct|enum|impl|trait|mod)\s+"#
        default: interesting = #"^\s*(?:func|def|function|class|struct|enum|interface|impl|fn|void|int|public|private|protected|static)\b"#
        }
        guard let regex = try? NSRegularExpression(pattern: interesting) else { return [] }
        var items: [OverlayItem] = []
        let document = activeDocument
        for line in 0..<document.lineCount {
            let text = document.lineText(line)
            guard !text.isEmpty else { continue }
            let range = NSRange(location: 0, length: (text as NSString).length)
            guard regex.firstMatch(in: text, options: [], range: range) != nil else { continue }
            items.append(OverlayItem(title: text.trimmingCharacters(in: .whitespaces),
                                     detail: "line \(line + 1)",
                                     payload: ["line": line + 1]))
        }
        return items
    }

    nonisolated private static func fileMatches(_ query: String, open: [OverlayItem],
                                                   opened: Set<URL>, files: [ProjectFile]) -> [OverlayItem] {
        var matches: [(OverlayItem, Double)] = []
        func add(_ item: OverlayItem) {
            if query.isEmpty {
                matches.append((item, 0))
            } else if let score = FuzzyMatch.score(query, item.title + " " + item.detail) {
                matches.append((item, score))
            }
        }
        for item in open { add(item) }
        for file in files {
            if Task.isCancelled { return [] }
            if !opened.contains(file.url) {
                add(OverlayItem(title: file.name, detail: file.relativePath, payload: file.url))
            }
        }
        if !query.isEmpty { matches.sort { $0.1 > $1.1 } }
        return matches.map(\.0)
    }

    // MARK: - File operations from the project tree

    private func confirmFileAction(_ url: URL, destination: URL?) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        let name = url.lastPathComponent
        if let destination {
            alert.messageText = T("Move “\(name)”?", "移动“\(name)”？")
            alert.informativeText = T("Move to \(destination.path)", "移到 \(destination.path)")
            alert.addButton(withTitle: T("Move", "移动"))
        } else {
            alert.messageText = T("Move “\(name)” to the Trash?", "将“\(name)”移到废纸篓？")
            alert.informativeText = url.path + (url.hasDirectoryPath
                ? T("\nAll contents will move with this folder.", "\n文件夹中的所有内容都会一起移到废纸篓。") : "")
            alert.addButton(withTitle: T("Move to Trash", "移到废纸篓")).hasDestructiveAction = true
        }
        alert.addButton(withTitle: L("Cancel")).keyEquivalent = "\u{1b}"
        return alert.runModal() == .alertFirstButtonReturn
    }

    func sidebarAction(_ action: SidebarAction, at url: URL) {
        if !url.isFileURL { remoteAction(action, at: url); return }
        do {
            switch action {
            case .open: open(urls: [url])
            case .monitorTail: monitorTail(url)
            case .git: showGitHistory(url)
            case .reveal: NSWorkspace.shared.activateFileViewerSelecting([url])
            case .copyPath:
                pasteboard.clearContents()
                pasteboard.setString(url.path, forType: .string)
            case .copy:
                pasteboard.clearContents()
                pasteboard.writeObjects([url as NSURL])
            case .closeFolder: closeFolder(url)
            case .refresh: refreshProjectFiles()
            case .upload, .disconnect, .rename: return // Inline editing belongs to the list.
            case .newFile, .newFolder:
                let folder: Bool
                if case .newFolder = action { folder = true } else { folder = false }
                let alert = NSAlert()
                alert.messageText = folder ? T("New Folder", "新建文件夹") : T("New File", "新建文件")
                alert.informativeText = url.path
                let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
                field.stringValue = folder ? T("New Folder", "新建文件夹") : "untitled.txt"
                alert.accessoryView = field
                alert.window.initialFirstResponder = field
                alert.addButton(withTitle: T("Create", "创建"))
                alert.addButton(withTitle: L("Cancel"))
                guard alert.runModal() == .alertFirstButtonReturn, let root = projectRoot else { return }
                try SidebarFiles.validate(url, root: root, allowRoot: true)
                let next = try SidebarFiles.destination(field.stringValue, folder: url, directory: folder)
                if folder { try FileManager.default.createDirectory(at: next, withIntermediateDirectories: false) }
                else { try Data().write(to: next, options: .withoutOverwriting) }
                sidebar.list.filesChanged(from: nil, to: next)
                refreshProjectFiles()
                if !folder { open(urls: [next]) }
            case .paste:
                guard let root = projectRoot,
                      let sources = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
                      !sources.isEmpty else { return }
                let folder = url.hasDirectoryPath ? url : url.deletingLastPathComponent()
                toolStatus(T("Copying files…", "正在复制文件…"))
                Task { [weak self] in
                    do {
                        let last = try await Task.detached(priority: .userInitiated) {
                            try sources.map { try SidebarFiles.copy($0, into: folder, root: root) }.last
                        }.value
                        guard self?.projectRoot == root else { return }
                        self?.sidebar.list.filesChanged(from: nil, to: last)
                        self?.toolStatus(T("Copied \(sources.count) items", "已复制 \(sources.count) 项"))
                    } catch { self?.presentError(error, message: T("Copy failed", "复制失败")) }
                    if self?.projectRoot == root { self?.refreshProjectFiles() }
                }
            case .move, .trash, .changeName:
                try changeSidebarItem(action, at: url, confirm: confirmFileAction)
            }
        } catch { presentError(error, message: T("Could not update this item", "无法更改此项目")) }
    }

    func changeSidebarItem(_ action: SidebarAction, at url: URL,
                           trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) },
                           confirm: (URL, URL?) -> Bool) throws {
        guard let root = projectRoot else { return }
        try SidebarFiles.validate(url, root: root)
        let target: URL?
        switch action {
        case .move(let folder):
            guard confirm(url, folder) else { return }
            target = folder.appendingPathComponent(url.lastPathComponent, isDirectory: url.hasDirectoryPath)
        case .trash:
            guard confirm(url, nil) else { return }
            target = nil
        case .changeName(let name):
            target = try SidebarFiles.destination(name, folder: url.deletingLastPathComponent(), directory: url.hasDirectoryPath)
        default: return
        }
        guard projectRoot == root else { return }
        let affected = siblingEditors.map { editor in
            (editor, editor.tabs.indices.filter { i in
                editor.tabs[i].document.url.map { SidebarFiles.includes(url, $0) } == true
            })
        }
        for (editor, indices) in affected {
            guard !editor.pendingOpens.keys.contains(where: { SidebarFiles.includes(url, $0) }),
                  !editor.following.values.contains(where: { SidebarFiles.includes(url, $0) }) else {
                throw FileActionError(T("Wait for loading or stop following the log first.", "请等待文件加载完成，或先停止跟踪日志。"))
            }
            if let target {
                guard !editor.tabs.indices.contains(where: { i in
                    !indices.contains(i) && editor.tabs[i].document.url.map { SidebarFiles.includes(target, $0) } == true
                }) else { throw FileActionError(T("The destination is open in another tab.", "目标已在其他标签页中打开。")) }
            } else {
                guard editor.flushWebEditors(indices.map { editor.tabs[$0] }),
                      indices.allSatisfy({ !editor.tabs[$0].document.needsRecovery }) else {
                    throw FileActionError(T("Save or close unsaved tabs before moving this item to the Trash.",
                                            "请先保存或关闭有未保存编辑的标签页，再移到废纸篓。"))
                }
            }
        }
        if let target { try SidebarFiles.move(url, to: target, root: root) }
        else {
            try SidebarFiles.validate(url, root: root)
            try trash(url)
        }
        for (editor, indices) in affected {
            editor.syncSidebarChange(url, to: target, affected: indices)
        }
    }

    private func syncSidebarChange(_ url: URL, to target: URL?, affected: [Int]) {
        if let root = projectRoot, SidebarFiles.includes(url, root) {
            projectRoot = target.map { SidebarFiles.relocated(root, from: url, to: $0) }
            if projectRoot == nil { clearProjectTree() }
        }
        if let target {
            for tab in tabs + Array(modeTabs.values) {
                let doc = tab.document
                guard let path = doc.url, SidebarFiles.includes(url, path) else { continue }
                doc.relocated(to: SidebarFiles.relocated(path, from: url, to: target))
                if tabs.contains(where: { $0 === tab }) { history.opened(doc) }
            }
        } else {
            closeTabs(affected)
        }
        gitHistory.dismiss(under: url)
        history.removeReferences(under: url)
        sidebar.list.filesChanged(from: url, to: target)
        updateGitSidebar()
        watchesNeedSync = true
        if let root = projectRoot, SidebarFiles.includes(root, url) || target.map({ SidebarFiles.includes($0, root) }) == true {
            projectSearch?.setFolder(projectRoot)
            refreshProjectFiles()
        } else if projectRoot == nil {
            projectSearch?.setFolder(nil)
        }
        refreshChrome()
        checkpointNow()
    }


    private func refreshProjectFiles(revealRoot: Bool = false) {
        guard let root = projectRoot else { return }
        scanTask?.cancel()
        projectTree = nil
        scanningProject = true
        scanTask = Task.detached(priority: .userInitiated) { [weak self] in
            let tree = ProjectTree(root: root) { Task.isCancelled }
            await MainActor.run { [weak self] in
                guard let self, !Task.isCancelled, self.projectRoot == root else { return }
                self.projectTree = tree
                self.scanningProject = false
                self.sidebar.reload(tabs: self.tabs, activeIndex: self.activeIndex, tree: tree)
                if self.sidebarVisible, self.sidebar.showingFiles {
                    if revealRoot {
                        self.sidebar.revealRoot()
                    } else if self.window?.firstResponder === self.sidebar.list,
                              let file = self.projectFileIndex(for: self.activeDocument) {
                        self.sidebar.scrollToFile(file)
                    }
                }
                if self.overlayPanel != nil, self.overlayMode == .files {
                    self.rebuildOverlayItems(query: self.overlayQuery)
                }
            }
        }
    }

    func jumpToLogLine(_ line: Int, live: Bool) {
        guard isTextEditor else { return }
        if live, let url = activeDocument.url, activeDocument.diskVersion?.lastChecked != DiskStamp(url) {
            guard !activeDocument.isDirty, !reloadBlocked(activeTab) else {
                toolStatus(T("Save your changes before reloading the log.", "请先保存修改再刷新日志。"))
                return
            }
            reloadFile(activeTab)
        }
        gotoLine(line)
    }

    func openSource(_ url: URL, at location: SourceLocation) {
        open(urls: [url], allowPreview: false)
        if pendingOpens[url] != nil {
            searchAfterOpen[url] = nil
            sourceAfterOpen[url] = location
        } else if activeDocument.url == url { revealSource(location) }
    }

    func revealSource(_ location: SourceLocation) {
        guard activeTab.gitDiff == nil, activeWebEditor == nil, activeHex == nil else {
            toolStatus(T("Open the file as text to jump to a line.", "请以文本方式打开文件后定位。"))
            return
        }
        endPreview()
        let doc = activeDocument
        let line = min(doc.lineCount - 1, max(0, location.line - 1))
        var offset = doc.offset(line: line, column: location.column - 1)
        if offset > 0 && offset < doc.length && UTF16.isTrailSurrogate(doc.buffer.unit(at: offset)) { offset -= 1 }
        var length = 0
        if let name = location.symbol, offset + name.utf16.count <= doc.length,
           doc.string(in: offset..<(offset + name.utf16.count)) == name { length = name.utf16.count }
        if let rich = activeRich, let buffer = doc.richText {
            let range = buffer.displayedRange(for: NSRange(location: offset, length: length))
            rich.setSelectedRange(range)
            rich.scrollRangeToVisible(range)
        } else {
            doc.selections.setPrimary(Selection(offset, offset + length))
            activeEditor.afterEdit()
        }
        if let split, split.sourceCollapsed { expandSource(in: split) }
        else { window?.makeFirstResponder(activeTab.focus) }
    }

    func gotoLine(_ line: Int) {
        endPreview()
        let document = activeDocument
        let target = max(0, min(document.lineCount - 1, line - 1))
        document.selections.setPrimary(Selection.caret(document.lineStart(target)))
        activeEditor.afterEdit()
        activeEditor.needsDisplay = true
    }

    // MARK: - Menu validation

    /// Keep the check marks in the View menu in sync with the live settings.
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(runTextCommand(_:)) { return canRunTextCommand }
        if !tabs.isEmpty, activeTab.gitDiff != nil {
            switch item.action {
            case #selector(toggleSplit(_:)), #selector(toggleHex(_:)), #selector(showGotoLine(_:)),
                 #selector(showFind(_:)), #selector(showReplacePanel(_:)), #selector(saveDocument(_:)), #selector(saveDocumentAs(_:)):
                return false
            default: break
            }
        }
        let settings = SettingsStore.shared.settings
        switch item.action {
        case #selector(chooseSyntax(_:)):
            let available = !tabs.isEmpty && isTextEditor
            item.state = available && (item.representedObject as? String) == activeDocument.syntax.name ? .on : .off
            return available
        case #selector(toggleLogMonitor(_:)):
            let active = activeLogMonitor != nil
            item.state = active ? .on : .off
            item.toolTip = T("Monitor a saved UTF-8 file without local edits", "监控已保存且没有本地改动的 UTF-8 文件")
            let remote = activeDocument.remote.map { $0.profile == sshFolder?.session.profile } ?? false
            return active || (isTextEditor && (activeDocument.url != nil || remote) && !activeDocument.isDirty && activeDocument.encoding == .utf8)
        case #selector(showCurrentGitHistory(_:)):
            return activeDocument.url != nil
        case #selector(newDiagram(_:)):
            return PluginLibrary.shared.enabled(PluginLibrary.drawIOID) != nil
        case #selector(toggleSplit(_:)):
            item.title = L(split == nil ? "Split Editor" : "Merge Panes")
            return true
        case #selector(cut(_:)), #selector(paste(_:)):
            return !previewFocused
        case #selector(undo(_:)):
            if let activeWebEditor, !editingInputField { return activeWebEditor.ready && !activeWebEditor.presenting }
            return editingInputField ? fieldUndoManager?.canUndo == true : !previewFocused && activeDocument.canUndoContent
        case #selector(redo(_:)):
            if let activeWebEditor, !editingInputField { return activeWebEditor.ready && !activeWebEditor.presenting }
            return editingInputField ? fieldUndoManager?.canRedo == true : !previewFocused && activeDocument.canRedoContent
        case #selector(undoSelection(_:)):
            return isTextEditor && activeDocument.canUndoSelection
        case #selector(redoSelection(_:)):
            return isTextEditor && activeDocument.canRedoSelection
        case #selector(toggleLineNumbers(_:)):
            item.state = SettingsStore.shared.settings.lineNumbers ? .on : .off
            return true
        case #selector(saveDocument(_:)), #selector(saveDocumentAs(_:)):
            return activeDocument.webDocument?.plugin.manifest.isTool != true
        case #selector(toggleIndentGuides(_:)):
            item.state = activeEditor.showIndentGuides ? .on : .off
            return isTextEditor
        case #selector(toggleOccurrences(_:)):
            item.state = activeEditor.highlightOccurrences ? .on : .off
            return isTextEditor
        case #selector(foldCode(_:)), #selector(unfoldCode(_:)), #selector(foldAllCode(_:)), #selector(unfoldAllCode(_:)):
            return isTextEditor
        case #selector(saveAllDocuments(_:)):
            return hasUnsavedChanges
        case #selector(reopenClosedTab(_:)):
            return !history.closed.isEmpty
        case #selector(selectTabByNumber(_:)):
            let index = item.tag == 9 ? tabs.count - 1 : item.tag - 1
            item.state = index == activeIndex && (item.tag != 9 || index >= 8) ? .on : .off
            return tabs.indices.contains(index)
        case #selector(reopenWithEncoding(_:)):
            return activeWebEditor == nil && activeDocument.url != nil && !activeDocument.isDirty
        case #selector(showIncrementalFind(_:)),
             #selector(findNextAction(_:)), #selector(findPreviousAction(_:)), #selector(findAllAction(_:)),
             #selector(replaceNextAction(_:)), #selector(replaceAllAction(_:)), #selector(useSelectionForFind(_:)),
             #selector(useSelectionForReplace(_:)), #selector(quickFind(_:)), #selector(quickFindPrevious(_:)):
            return activeWebEditor == nil && activeTab.gitDiff == nil
        case #selector(performTool(_:)):
            guard let name = item.representedObject as? String, let tool = DataTool(rawValue: name) else { return false }
            return canRun(tool)
        case #selector(formatJSON(_:)), #selector(formatXML(_:)):
            return canFormatText
        case #selector(toggleHex(_:)):
            item.state = activeHex == nil ? .off : .on
            return activeRich == nil && activeWebEditor == nil
        case #selector(toggleHexInsert(_:)):
            item.state = activeHex?.buffer.inserting == true ? .on : .off
            return activeHex != nil
        case #selector(showGotoLine(_:)):
            item.title = L(activeHex == nil ? "Goto Line…" : "Go to Byte Offset…")
            return activeRich == nil && activeWebEditor == nil
        case #selector(duplicateLine(_:)), #selector(deleteLine(_:)), #selector(moveLineUp(_:)),
             #selector(moveLineDown(_:)), #selector(toggleComment(_:)), #selector(indentMore(_:)),
             #selector(indentLess(_:)), #selector(insertLineAfter(_:)), #selector(addNextOccurrence(_:)),
             #selector(expandToLine(_:)), #selector(splitIntoLines(_:)),
             #selector(selectAllOccurrences(_:)), #selector(uniqueLines(_:)):
            return isTextEditor
        case #selector(showSymbolPanel(_:)):
            item.title = hasOutline ? T("Markdown Outline…", "Markdown 大纲…") : L("Goto Symbol…")
            return isTextEditor || hasOutline
        case #selector(toggleWordWrap(_:)):
            guard isTextEditor else { return false }
            item.state = settings.wordWrap ? .on : .off
        case #selector(toggleMinimap(_:)):
            guard isTextEditor else { return false }
            item.state = settings.showMinimap ? .on : .off
        case #selector(toggleSidebarAction(_:)):
            item.state = sidebarVisible ? .on : .off
        case #selector(toggleConsole(_:)):
            item.state = console?.isHidden == false ? .on : .off
        case #selector(showFilesPanel(_:)):
            item.state = sidebarVisible && sidebar.showingFiles ? .on : .off
        case #selector(showSearchPanel(_:)):
            item.state = sidebarVisible && sidebar.showingSearch ? .on : .off
        case #selector(showGitPanel(_:)):
            item.state = sidebarVisible && sidebar.showingGit ? .on : .off
        default:
            break
        }
        return true
    }

    // MARK: - View actions

    // Select the page before revealing the sidebar. Reopening refreshes the visible page.
    private func showSelectedPanel() {
        if sidebarVisible { layoutChrome() }
        else { SettingsStore.shared.mutate { $0.showSidebar = true } }
    }

    @objc func toggleConsole(_ sender: Any?) {
        if let console, !console.isHidden {
            console.isHidden = true
            statusBar.consoleButton.showing = false
            layoutChrome()
            window?.makeFirstResponder(documentFocus)
            return
        }
        if console == nil {
            let panel = ConsolePanel(owner: self)
            rootView.addSubview(panel)
            console = panel
        }
        console?.isHidden = false
        statusBar.consoleButton.showing = true
        layoutChrome()
        syncConsole()
        window?.makeFirstResponder(console?.terminal)
    }

    func syncConsole() {
        guard let console, !console.isHidden else { return }
        if consoleUsesSSH, let sshFolder {
            console.show(.remote(sshFolder.session.profile, sshFolder.root.path))
        } else {
            // Removing the tree must not start a new shell or switch away from a running task.
            if folderClosed, case .local? = console.target { return }
            console.show(.local(projectRoot ?? FileManager.default.homeDirectoryForCurrentUser))
        }
    }

    @objc func showFilesPanel(_ sender: Any?) {
        if overlayPanel != nil { hideOverlay(restoreFocus: false) }
        sidebar.showFiles()
        ensureProjectRoot()
        if !sidebarVisible { SettingsStore.shared.mutate { $0.showSidebar = true } }
        window?.makeFirstResponder(sidebar.list)
        if let file = projectFileIndex(for: activeDocument) { sidebar.scrollToFile(file) }
    }

    @objc func showSearchPanel(_ sender: Any?) {
        if let projectSearch { presentSearch(projectSearch) }
        else { showProjectSearch(root: sidebarRoot) }
    }

    @objc func showGitPanel(_ sender: Any?) {
        guard let view = sidebar.gitView ?? gitHistory.makeSidebar(host: self) else {
            toolStatus(T("Could not load Git History.", "无法加载 Git 历史插件。"))
            return
        }
        if overlayPanel != nil { hideOverlay(restoreFocus: false) }
        if !sidebarVisible || !sidebar.showingGit {
            let wasVisible = sidebarVisible
            sidebar.showGit(view)
            showSelectedPanel()
            if wasVisible { updateGitSidebar() }
        }
        _ = view.perform(NSSelectorFromString("focusChanges"))
    }

    @objc func openGitFile(_ url: URL) {
        let path = url.resolvingSymlinksInPath()
        if let index = tabs.firstIndex(where: { $0.document.url?.resolvingSymlinksInPath() == path }) {
            activate(index: index)
        } else {
            open(urls: [url], allowPreview: false)
        }
    }

    @objc func openGitDiff(_ options: NSDictionary) {
        guard let diff = GitDiffView(options: options, host: self) else { return }
        if let i = tabs.firstIndex(where: { $0.gitDiff?.url == diff.url && $0.gitDiff?.group == diff.group }),
           let current = tabs[i].gitDiff {
            if diff.pinned { current.pinned = true }
            if i == activeIndex { current.reload() }
            activate(index: i)
        } else if let i = tabs.firstIndex(where: { $0.gitDiff?.pinned == false }) {
            tabs[i].gitDiff = diff
            activate(index: i)
        } else {
            let tab = EditorTab(document: Document(string: ""), host: self)
            tab.gitDiff = diff
            insertTab(tab, at: tabs.count)
        }
    }

    @objc func canUpdateGitWorktree(_ root: URL) -> NSNumber {
        let directory = root.resolvingSymlinksInPath()
        for editor in siblingEditors {
            for tab in editor.tabs {
                guard let url = tab.document.url,
                      tab.document.needsRecovery || tab.document.webDocument?.pending == true else { continue }
                if SidebarFiles.includes(directory, url.resolvingSymlinksInPath()) { return false }
            }
        }
        return true
    }

    @objc func gitWorktreeDidChange(_ root: URL) {
        for editor in siblingEditors {
            editor.checkExternalChanges()
            if let project = editor.projectRoot?.resolvingSymlinksInPath(),
               SidebarFiles.includes(root, project) || SidebarFiles.includes(project, root) {
                editor.refreshProjectFiles()
            }
            if editor !== self { editor.updateGitSidebar() }
        }
    }

    private func refreshGitViews() {
        guard !tabs.isEmpty else { return }
        activeTab.gitDiff?.reload()
        activeTab.loadedEditor?.refreshGitLines(reload: true)
        split?.other?.loadedEditor?.refreshGitLines(reload: true)
    }

    @objc func gitSidebarDidRefresh(_ view: NSView) {
        if view === sidebar.gitView { refreshGitViews() }
    }

    func updateGitSidebar(refresh: Bool = true) {
        guard sidebarVisible, sidebar.showingGit, let view = sidebar.gitView else {
            if refresh { refreshGitViews() }
            return
        }
        let theme = Theme.shared
        var options: [String: Any] = ["chinese": Localizer.chinese, "refresh": refresh,
            "foreground": theme.chromeColor("sidebarForeground"), "muted": theme.chromeColor("sidebarMutedForeground"),
            "accent": theme.chromeColor("accent"), "size": theme.uiFont.pointSize]
        options["root"] = sidebarRoot
        options["hasSSH"] = sshFolder != nil || activeDocument.remote != nil
        _ = view.perform(NSSelectorFromString("updateSourceControl:"), with: options)
    }

    @objc func toggleSidebarAction(_ sender: Any?) {
        toggleSidebar()
    }

    @objc func toggleMinimap(_ sender: Any?) {
        SettingsStore.shared.mutate { $0.showMinimap.toggle() }
    }

    @objc func toggleWordWrap(_ sender: Any?) {
        SettingsStore.shared.mutate { $0.wordWrap.toggle() }
        activeEditor.invalidateAll()
        layoutChrome()
    }

    // MARK: - Window transparency

    private func applyWindowOpacity() {
        let percent = min(90, max(0, SettingsStore.shared.settings.opacity))
        window?.alphaValue = 1 - CGFloat(percent) / 100
    }

    @objc func increaseFontSize(_ sender: Any?) {
        SettingsStore.shared.mutate { $0.fontSize = min(72, $0.fontSize + 1) }
        activeEditor.invalidateAll()
        layoutChrome()
    }

    @objc func decreaseFontSize(_ sender: Any?) {
        SettingsStore.shared.mutate { $0.fontSize = max(6, $0.fontSize - 1) }
        activeEditor.invalidateAll()
        layoutChrome()
    }

    @objc func resetFontSize(_ sender: Any?) {
        SettingsStore.shared.mutate { $0.fontSize = EditorSettings.defaults.fontSize }
        activeEditor.invalidateAll()
        layoutChrome()
    }

    @objc func nextTab(_ sender: Any?) {
        guard tabs.count > 1 else { return }
        activate(index: (activeIndex + 1) % tabs.count)
    }

    @objc func previousTab(_ sender: Any?) {
        guard tabs.count > 1 else { return }
        activate(index: (activeIndex - 1 + tabs.count) % tabs.count)
    }

    @objc func selectTabByNumber(_ sender: Any?) {
        guard let item = sender as? NSMenuItem else { return }
        let index = item.tag == 9 ? tabs.count - 1 : item.tag - 1
        if index >= 0 && index < tabs.count { activate(index: index) }
    }

    @objc func toggleFullScreen(_ sender: Any?) {
        window?.toggleFullScreen(sender)
    }

    // MARK: - App-level actions

    @objc func performClose(_ sender: Any?) {
        window?.performClose(sender)
    }

    @objc func performMiniaturize(_ sender: Any?) {
        window?.performMiniaturize(sender)
    }

    @objc func performZoom(_ sender: Any?) {
        window?.performZoom(sender)
    }

    @objc func closeTabAction(_ sender: Any?) {
        closeTab()
    }

    @objc func openPreferences(_ sender: Any?) {
        if settingsWindow == nil {
            let dialog = SettingsWindow()
            dialog.onLaunchPlugin = { [weak self] id in self?.newPlugin(id) }
            dialog.onPluginProtocol = { [weak self] in self?.openPluginProtocol(nil) }
            dialog.onOpenJSON = { [weak self] in self?.openPreferencesJSON(nil) }
            settingsWindow = dialog
        }
        settingsWindow?.showWindow(sender)
    }

    @objc func openPreferencesJSON(_ sender: Any?) {
        EditorSettings.writeDefaultFileIfNeeded()
        open(urls: [EditorSettings.preferencesURL])
    }

    @objc func openPluginProtocol(_ sender: Any?) {
        openHelpPreview(Localizer.chinese ? .protocolGuide : .protocolEnglish)
    }

    @objc func gettingStarted(_ sender: Any?) { openHelpPreview(Localizer.chinese ? .chinese : .guide) }

    @objc func openReadme(_ sender: Any?) { openHelpPreview(.readme) }

    var openExternalLink: (URL) -> Void = { NSWorkspace.shared.open($0) }

    @objc func previewView(_ view: NSView, openURL url: URL) {
        guard view === preview?.view || view === split?.live?.view else { return }
        switch url.scheme?.lowercased() {
        case "https", "http", "mailto":
            openExternalLink(url)
        case "lightning-preview":
            guard url.host == "local", url.path.hasPrefix("/") else { return }
            let target = URL(fileURLWithPath: url.path, isDirectory: url.hasDirectoryPath)
            let fragment = URLComponents(url: url, resolvingAgainstBaseURL: false)?.fragment ?? ""
            if let path = HelpPage.relativePath(for: target, from: activeDocument.url) {
                if let page = HelpPage(rawValue: path) {
                    openHelpPreview(page)
                    preview?.scrollToFragment(fragment)
                } else {
                    // Source files and vendor directories are not bundled with the guide.
                    let kind = url.hasDirectoryPath ? "tree" : "blob"
                    let repo = URL(string: "https://github.com/liangliangpan/lightning-text/\(kind)/main/")!
                    openExternalLink(repo.appendingPathComponent(path))
                }
                return
            }
            guard let values = try? target.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey]),
                  values.isRegularFile == true || values.isDirectory == true else {
                statusBar.leftText = T("Could not open \(target.lastPathComponent)", "无法打开 \(target.lastPathComponent)")
                return
            }
            if values.isDirectory == true {
                open(urls: [URL(fileURLWithPath: target.path, isDirectory: true)])
                return
            }
            open(urls: [target])
            if pendingOpens[target] != nil { previewAfterOpen[target] = fragment }
            else if activeDocument.url == target { showLinkedPreview(fragment) }
        default: break
        }
    }

    /// Keep a link outside the chat's read scope in a native editor.
    func openAIHubDocument(_ url: URL, markdown: Bool) -> Bool {
        guard let owner = editorOwner else { return false }
        for other in owner.editors where other !== self {
            if let index = other.tabs.firstIndex(where: { $0.document.url == url }) {
                other.activate(index: index)
                other.window?.makeKeyAndOrderFront(nil)
                if markdown { other.showLinkedPreview("") }
                return true
            }
        }
        guard let editor = owner.createEditor() else { return false }
        if markdown { editor.previewAfterOpen[url] = "" }
        editor.requestOpen(url, asHex: false, encoding: nil, allowPreview: false)
        return true
    }

    private func showLinkedPreview(_ fragment: String) {
        guard DocumentPreview.available(for: activeDocument) else { return }
        if preview == nil && split?.live == nil { tabBarDidTogglePreview() }
        (preview ?? split?.live)?.scrollToFragment(fragment)
    }

    private func openHelpPreview(_ page: HelpPage) {
        guard let url = page.url else { return }
        // Reuse unsaved edits and keep the user's project rooted outside the help files.
        if let index = tabs.firstIndex(where: { $0.document.url == url }) {
            if index != activeIndex { activate(index: index) }
        } else {
            do {
                addTab(document: try Document.load(url: url, renderMarkdown: false))
            } catch {
                presentError(error, message: (page == .protocolGuide || page == .protocolEnglish) ? L("Plug-in Protocol") : L("LightningText README"))
                return
            }
        }
        guard activeDocument.url == url else { return }
        if activeHex != nil { toggleHex(nil) }
        if preview == nil { tabBarDidTogglePreview() }
    }

    var hasUnsavedChanges: Bool {
        tabs.contains { $0.document.isDirty }
    }

    // MARK: - Session

    static var sessionURL: URL {
        AppPaths.current.session
    }

    func enableRecovery(at url: URL = MainWindowController.sessionURL) {
        recovery = RecoveryStore(url: url)
        scheduleRecovery()
    }

    func snapshot() throws -> EditorSession {
        var session = try EditorSession(tabs: tabs, activeIndex: activeIndex, root: projectRoot)
        if folderClosed { session.folderClosed = true }
        session.history = history
        session.workspace = workspaceName
        session.windowFrame = restorableFrame
        // A checkpoint during startup must retain clean files still loading.
        for (url, saved) in restoring.sorted(by: { $0.value.index < $1.value.index }) {
            let i = min(saved.index, session.entries.count)
            session.entries.insert(saved.entry, at: i)
            if focusRequest == pendingOpens[url] { session.active = i }
            else if session.active >= i { session.active += 1 }
        }
        if !session.entries.isEmpty { session.active = min(session.active, session.entries.count - 1) }
        return session
    }

    private func scheduleRecovery() {
        recovery?.schedule(snapshot: { [weak self] in try self?.snapshot() }, onError: { [weak self] error in
            self?.statusBar.leftText = "Draft recovery failed — \(error.localizedDescription)"
        })
    }

    func checkpointNow() {
        guard let recovery else { return }
        do { try recovery.flush(snapshot()) }
        catch { statusBar.leftText = "Draft recovery failed — \(error.localizedDescription)" }
    }

    func saveSession(to destination: URL? = nil) throws {
        for tab in tabs { try tab.webEditor?.flush() }
        let session = try snapshot()
        if let recovery, destination == nil {
            try recovery.flush(session)
        } else {
            try RecoveryStore(url: destination ?? Self.sessionURL).flush(session)
        }
    }

    func restoreSession(from source: URL) throws {
        let session = try EditorSession.read(from: source)
        // Restore even an empty window, but leave workspace switches in place.
        if let frame = session.windowFrame { window?.setFrame(from: frame) }
        try installSession(session, switching: false)
    }

    func installSession(_ session: EditorSession, switching: Bool) throws {
        var restored: [EditorTab] = []
        var waiting: [(URL, PendingEntry, Bool)] = []
        var selected = 0
        for (index, entry) in session.entries.enumerated() {
            if entry.draft == nil, let path = entry.path {
                let url = URL(fileURLWithPath: path)
                if shouldLoadInBackground(url, asHex: entry.hex, encoding: entry.explicitEncoding.map(String.Encoding.init(rawValue:))) {
                    waiting.append((url, (restored.count + waiting.count, entry), index == session.active))
                    continue
                }
            }
            guard let tab = try entry.makeTab(host: self) else { continue }
            if tab.document.webDocument?.plugin.isAI == true,
               let existing = restored.firstIndex(where: { $0.document.webDocument?.plugin.isAI == true }) {
                if index == session.active { selected = existing }
                continue
            }
            if index == session.active { selected = restored.count }
            restored.append(tab)
        }
        if switching {
            if !session.entries.isEmpty && restored.isEmpty && waiting.isEmpty { throw CocoaError(.fileReadNoSuchFile) }
            disconnectSSH()
            cancelPendingOpens()
            hideOverlay(restoreFocus: false)
            hideFindPanel()
            discardSplit()
            for tab in tabs { tab.webEditor?.discardPage() }
            for inspector in Array(dataWindows.values) where !(inspector is SessionWindow) { inspector.window?.close() }
            clearProjectTree()
            projectSearch?.root = session.projectRoot.map { URL(fileURLWithPath: $0) }
            diffSource = nil
        }
        history = session.history ?? FileHistory()
        workspaceName = session.workspace
        if restored.isEmpty && (switching || !waiting.isEmpty) {
            let placeholder = EditorTab(document: Document(string: ""), host: self)
            placeholderTab = placeholder
            restored.append(placeholder)
        }
        guard !restored.isEmpty else { return }
        tabs = restored
        activeIndex = selected
        for (url, saved, focus) in waiting {
            restoring[url] = saved
            requestOpen(url, asHex: saved.entry.hex, encoding: saved.entry.explicitEncoding.map(String.Encoding.init(rawValue:)), focus: focus)
        }
        folderClosed = session.folderClosed == true && session.projectRoot == nil
        projectRoot = session.projectRoot.map { URL(fileURLWithPath: $0) }
            ?? (folderClosed ? nil : tabs.compactMap { $0.document.url }.first?.deletingLastPathComponent())
        if projectRoot != nil { refreshProjectFiles() }
        // Don't render the temporary fallback tab while the selected large file loads.
        installActiveEditor(restorePreview: !waiting.contains { $0.2 })
        if isTextEditor { activeEditor.setScroll(y: activeTab.scrollY) }
        if let rich = activeRich { rich.scrollRangeToVisible(rich.selectedRange()) }
        refreshChrome()
        window?.makeFirstResponder(documentFocus)
    }

    // MARK: - Window delegate

    func windowWillEnterFullScreen(_ notification: Notification) {
        frameBeforeFullScreen = window?.frameDescriptor
    }

    func windowDidFailToEnterFullScreen(_ window: NSWindow) { frameBeforeFullScreen = nil }
    func windowDidExitFullScreen(_ notification: Notification) { frameBeforeFullScreen = nil }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard let editorOwner, editorOwner.editors.count > 1 else {
            NSApp.terminate(sender)
            return false
        }
        guard console?.confirmEnding() != false, canLeaveTables(), flushWebEditors(tabs) else { return false }
        for tab in tabs where tab.document.needsRecovery {
            guard confirmClose(document: tab.document) else { return false }
        }
        do { try recovery?.discard() }
        catch {
            presentError(error, message: T("Could not close this window", "无法关闭窗口"))
            return false
        }
        recovery = nil
        return true
    }

    func windowWillClose(_ notification: Notification) {
        guard notification.object as? NSWindow === window else { return }
        sidebar.cancelResize()
        split?.divider.cancelTracking()
        console?.cancelResize()
        console?.stop()
        disconnectSSH()
        cancelPendingOpens()
        scanTask?.cancel()
        hideOverlay(restoreFocus: false)
        fileMonitor = nil
        for panel in Array(diffWindows.values) { panel.close() }
        for panel in Array(dataWindows.values) { panel.close() }
        gitHistory.closePanels()
        settingsWindow?.close()
        for tab in tabs { tab.webEditor?.discardPage() }
        editorOwner?.didClose(self)
    }

    func windowDidResize(_ notification: Notification) {
        layoutChrome()
        if preview == nil && collapsedPreview == nil { activeEditor.needsDisplay = true }
    }
}

// MARK: - Side-by-side editing

extension MainWindowController {
    private func paneMarker(for tab: EditorTab) -> Bool? {
        guard let split, let other = split.other else { return nil }
        if tab === activeTab { return split.activeOnRight }
        return tab === other ? !split.activeOnRight : nil
    }

    private func createPreview(_ type: PreviewType) throws -> DocumentPreview {
        try DocumentPreview(document: activeDocument, type: type, target: self) { [weak self] in
            guard let self else { return }
            if split?.live != nil { mergePanes() }
            else { endPreview() }
        }
    }

    @objc func toggleSplit(_ sender: Any?) {
        guard activeTab.gitDiff == nil else { return }
        if split != nil { mergePanes(); return }
        if overlayPanel != nil { hideOverlay() }
        if DocumentPreview.available(for: activeDocument) {
            showPreview(.live(ratio: 0.5, collapsed: false), reusing: preview)
            refreshChrome()
        } else if tabs.count == 1 {
            openOnRight(nil)
        } else {
            let button = tabBar.splitButton
            splitMenu().popUp(positioning: nil, at: NSPoint(x: button.bounds.minX, y: button.bounds.minY), in: button)
        }
    }

    func splitMenu() -> NSMenu {
        let menu = NSMenu(title: L("Open on Right"))
        menu.autoenablesItems = false
        let names = Dictionary(grouping: tabs, by: { $0.document.tabTitle })
        for (index, tab) in tabs.enumerated() where canOpenOnRight(tab) {
            var title = tab.document.tabTitle
            if (names[title]?.count ?? 0) > 1 {
                let folder = tab.document.url?.deletingLastPathComponent().lastPathComponent ?? ""
                title += "  —  \(folder) #\(index + 1)"
            }
            let item = menu.addItem(withTitle: title, action: #selector(chooseRightTab(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = tab
            item.toolTip = tab.document.url?.path
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: L("New Tab on Right"), action: #selector(chooseRightTab(_:)), keyEquivalent: "").target = self
        return menu
    }

    @objc private func chooseRightTab(_ sender: NSMenuItem) {
        openOnRight(sender.representedObject as? EditorTab)
    }

    private var leftTab: EditorTab {
        if let split, split.activeOnRight, let left = split.other { return left }
        return activeTab
    }

    func canOpenOnRight(_ tab: EditorTab) -> Bool { tab.gitDiff == nil && leftTab.gitDiff == nil && tab !== leftTab }

    private func openOnRight(_ tab: EditorTab?) {
        let left = leftTab
        if let tab, !canOpenOnRight(tab) { return }
        let index = tabs.firstIndex { $0 === tab }
        guard tab == nil || index != nil else { return }
        if overlayPanel != nil { hideOverlay() }
        endPreview()
        window?.makeFirstResponder(nil)
        activeTab.scrollY = activeEditor.scrollY
        // Open on Right explicitly requests two editable documents.
        if left.webEditor == nil { left.previewMode = nil }
        if tab?.webEditor == nil { tab?.previewMode = nil }
        discardSplit()
        beginSplit(EditorSplit(left: left))
        if let index { activate(index: index) }
        else { newDocument() }
    }

    private func beginSplit(_ state: EditorSplit) {
        split = state
        state.divider.move = { [weak self] ratio in self?.moveDivider(to: ratio) }
        editorArea.addSubview(state.divider)
    }

    private func moveDivider(to ratio: CGFloat) {
        guard let split else { return }
        guard let live = split.live else {
            splitRatio = ratio
            layoutPanes()
            return
        }
        // Only a drag can collapse the source. Resizing the window or sidebar
        // must not snap the divider or overwrite the last expanded ratio.
        let width = editorArea.bounds.width - split.divider.bounds.width
        if round(width * ratio) <= EditorSplit.collapseThreshold {
            guard !split.sourceCollapsed, window?.makeFirstResponder(live.view) == true else { return }
            activeTab.previewMode = .live(ratio: previewSplitRatio, collapsed: true)
            split.sourceCollapsed = true
            activeTab.surface.isHidden = true
            layoutPanes()
        } else {
            activeTab.previewMode = .live(ratio: ratio, collapsed: false)
            if split.sourceCollapsed { expandSource(in: split) }
            else { layoutPanes() }
        }
        scheduleRecovery()
    }

    private func expandSource(in split: EditorSplit) {
        activeTab.previewMode = .live(ratio: previewSplitRatio, collapsed: false)
        scheduleRecovery()
        split.sourceCollapsed = false
        activeTab.surface.isHidden = false
        layoutPanes()
        window?.makeFirstResponder(activeTab.focus)
    }

    private func discardSplit() {
        guard let state = split else { return }
        if state.sourceCollapsed { activeTab.surface.isHidden = false }
        split = nil
        state.divider.removeFromSuperview()
        state.live?.view.removeFromSuperview()
        if let peer = state.other {
            peer.scrollY = peer.editor.scrollY
            peer.surface.removeFromSuperview()
        }
    }

    private func mergePanes() {
        if split?.live != nil { activeTab.previewMode = nil }
        discardSplit()
        checkVisibleFiles()
        layoutChrome()
        refreshChrome()
        window?.makeFirstResponder(activeTab.focus)
    }

    private func didFocusEditor(_ view: NSView) {
        guard let split, let peer = split.other, view === peer.focus || view.isDescendant(of: peer.surface),
              let index = tabs.firstIndex(where: { $0 === peer }), index != activeIndex else { return }
        if overlayPanel != nil { hideOverlay(restoreFocus: false) }
        activeTab.scrollY = activeEditor.scrollY
        activeEditor.findMatches = FindIndex()
        activeEditor.findQuery = ""
        activeEditor.needsDisplay = true
        activeRich?.clearFindHighlights()
        split.other = activeTab
        split.activeOnRight.toggle()
        activeIndex = index
        checkVisibleFiles()
        bindFindDocument()
        findPanel?.configureForBinary(activeHex != nil)
        if findPanel?.isHidden == false { layoutPanes() }
        refreshFindMatches()
        refreshChrome()
        tabBar.revealActiveTab()
    }
}

// MARK: - Find panel delegate

extension MainWindowController: FindPanelDelegate {
    func findPanelDidChangeQuery(_ query: String, caseSensitive: Bool, regex: Bool, wholeWord: Bool) {
        lastFindRange = nil; skipEmptyReplacement = nil
        layoutChrome()
        refreshFindMatches(incremental: incrementalFind)
        if !useLargeFind, incrementalFind, let search = currentSearch(),
           let match = search.matches(in: findText, scopes: findScopes).first(where: { $0.range.location >= findSelection.location }) {
            selectFindRange(match.range)
        }
    }

    func findPanelSetSelectionScope(_ enabled: Bool) {
        bindFindDocument()
        findScopeInvalid = false
        findScopeGeneration = activeDocument.generation
        if enabled {
            let ranges = activeRich?.selectedRanges.map(\.rangeValue) ??
                activeDocument.selections.items.map { NSRange(location: $0.start, length: $0.length) }
            findScopes = ranges.filter { $0.length > 0 }
            findScopeText = activeRich?.string ?? ""
        } else { findScopes = nil }
        findPanel?.setSelectionScope(enabled)
        lastFindRange = nil
        refreshFindMatches()
    }

    func findPanelNext() {
        if incrementalFind { hideFindPanel() }
        else { findStep(forward: true) }
    }
    func findPanelPrevious() { findStep(forward: false) }

    func findPanelSelectAll() {
        endPreview()
        guard activeHex == nil else { return }
        if findPanel == nil { showFindPanel(seedSelection: false) }
        updateFindScope()
        guard let search = currentSearch() else { return }
        let ranges: [NSRange]
        if useLargeFind, let panel = findPanel {
            guard let index = largeMatches(search, panel: panel) else { largeFind.selectAll = true; return }
            guard index.count <= 100_000 else {
                panel.setMatchCount(T("Over 100,000 cursors. Narrow the query.", "超过十万个光标，请缩小范围。"), error: true)
                return
            }
            ranges = (0..<index.count).map(index.range)
        } else { ranges = search.matches(in: findText, scopes: findScopes).map(\.range) }
        guard !ranges.isEmpty else { refreshFindMatches(); return }
        findPanel?.remember()
        if let rich = activeRich {
            rich.selectedRanges = ranges.map { NSValue(range: $0) }
            rich.scrollRangeToVisible(ranges[0])
        } else {
            // Adjacent matches must remain separate editing selections.
            activeDocument.selections = SelectionSet(ranges.map { Selection($0.location, NSMaxRange($0)) })
            activeEditor.afterEdit()
        }
        hideFindPanel()
    }

    func findPanelReplace(with replacement: String, all: Bool) {
        guard !previewFocused else { return }
        guard let panel = findPanel, !panel.query.isEmpty else { return }
        panel.replaceField.stringValue = replacement
        panel.remember(replacement: true)
        if let hex = activeHex {
            guard let bytes = panel.byteQuery, !bytes.isEmpty,
                  let value = BinaryBuffer.parse(replacement, ascii: panel.findASCII),
                  replacement.isEmpty || !value.isEmpty else { panel.setMatchCount("Invalid bytes", error: true); return }
            let count = hex.buffer.replaceMatches(bytes, with: value, all: all)
            hex.changed(); panel.setMatchCount("\(count) replaced"); return
        }
        updateFindScope()
        guard let search = currentSearch() else { return }
        let text = findText
        var results = search.matches(in: text, scopes: findScopes)
        if !all, !panel.options.wrap, let skip = skipEmptyReplacement { results.removeAll { $0.range == skip } }
        guard !results.isEmpty else { panel.setMatchCount("No results"); return }
        if !all {
            let selection = findSelection
            guard let match = results.first(where: { $0.range == selection }) ??
                results.first(where: { $0.range.location >= selection.location }) ??
                (panel.options.wrap ? results.first : nil) else { panel.setMatchCount("End of search range"); return }
            results = [match]
        }
        do {
            let edits = try search.edits(in: text, matches: results, replacement: replacement)
            if activeRich != nil {
                if let scopes = findScopes { findScopes = TextSearch.shifted(scopes, by: edits) }
                let newText = NSMutableString(string: text)
                for edit in edits.reversed() {
                    newText.replaceCharacters(in: NSRange(location: edit.range.lowerBound, length: edit.range.count),
                                              with: String(decoding: edit.units, as: UTF16.self))
                }
                findScopeText = newText as String
            }
            let end = edits[0].range.lowerBound + edits[0].units.count
            if let rich = activeRich {
                rich.replaceSearchResults(edits)
                rich.setSelectedRange(NSRange(location: end, length: 0))
            } else {
                activeDocument.perform(edits, selectionAfter: SelectionSet([.caret(end)]))
                activeDocument.selections = SelectionSet([.caret(end)])
                activeEditor.afterEdit()
            }
            lastFindText = activeRich?.string ?? ""
            // A zero-length replacement must advance past the same empty match.
            lastFindRange = NSRange(location: end, length: 0)
            skipEmptyReplacement = results[0].range.length == 0 ? lastFindRange : nil
            if !all { findStep(forward: true) }
            else { refreshFindMatches(); panel.setMatchCount("\(results.count) replaced") }
        } catch { panel.setMatchCount(error.localizedDescription, error: true) }
    }

    func findPanelClose() {
        hideFindPanel()
    }
}

// MARK: - Overlay delegate

extension MainWindowController: OverlayPanelDelegate {
    func overlayDidChangeQuery(_ query: String) {
        rebuildOverlayItems(query: query)
    }

    func overlayDidChoose(_ item: OverlayItem, index: Int) {
        if overlayMode == .projectSymbols {
            guard symbolResultsQuery == overlayQuery, let hit = item.payload as? ProjectSymbols.Hit else { return }
            let url = hit.file.url
            let open = tabs.first { $0.document.url == url }?.document
            let current = hit.file.generation.map { open?.generation == $0 } ??
                (open?.isDirty != true && hit.file.stamp == DiskStamp(url))
            if !current {
                let query = overlayQuery
                presentOverlay(mode: .projectSymbols)
                overlayPanel?.field.stringValue = query
                rebuildOverlayItems(query: query)
                toolStatus(T("Source changed. Refreshed symbols.", "源码已变化，已重新扫描符号。"))
                return
            }
            hideOverlay()
            openSource(url, at: SourceLocation(line: hit.line, column: hit.column, symbol: hit.name))
            return
        }
        if let h = item.payload as? MarkdownHeading {
            hideOverlay()
            let live = preview ?? split?.live
            live?.scrollToHeading(h.ordinal)
            if preview != nil || collapsedPreview != nil { return }
            if let rich = activeRich {
                let range = NSRange(location: min(h.offset, (rich.string as NSString).length), length: 0)
                rich.setSelectedRange(range)
                rich.scrollRangeToVisible(range)
            } else { gotoLine(h.line + 1) }
            return
        }
        if case .commands = overlayMode {
            if let id = item.payload as? String {
                hideOverlay()
                CommandCatalog.perform(id: id, on: self)
            }
            return
        }
        if let payload = item.payload as? [String: Int], let offset = payload["offset"], let hex = activeHex {
            hideOverlay()
            hex.buffer.move(to: offset)
            hex.changed()
            return
        }
        if let payload = item.payload as? [String: Int], let line = payload["line"] {
            hideOverlay()
            gotoLine(line)
            return
        }
        if let url = item.payload as? URL {
            hideOverlay()
            open(urls: [url])
            return
        }
        if let document = item.payload as? Document,
           let index = tabs.firstIndex(where: { $0.document === document }) {
            hideOverlay()
            activate(index: index)
        }
    }

    func overlayDidCancel() {
        hideOverlay()
    }
}

// MARK: - Fuzzy matching

enum FuzzyMatch {
    static func score(_ needle: String, _ haystack: String) -> Double? {
        guard !needle.isEmpty else { return 0 }
        let needleChars = Array(needle.lowercased())
        let haystackChars = Array(haystack.lowercased())
        guard haystackChars.count >= needleChars.count else { return nil }
        var score: Double = 0
        var haystackIndex = 0
        var lastMatch = -2
        for character in needleChars {
            var found = false
            while haystackIndex < haystackChars.count {
                if haystackChars[haystackIndex] == character {
                    score += 1
                    if haystackIndex == lastMatch + 1 { score += 3 }
                    if haystackIndex == 0 || haystackChars[haystackIndex - 1] == "/" || haystackChars[haystackIndex - 1] == " " || haystackChars[haystackIndex - 1] == "_" {
                        score += 2
                    }
                    lastMatch = haystackIndex
                    haystackIndex += 1
                    found = true
                    break
                }
                haystackIndex += 1
            }
            if !found { return nil }
        }
        return score - Double(haystackChars.count) * 0.01
    }
}
