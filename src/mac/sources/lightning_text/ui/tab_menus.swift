import AppKit

enum TabAction: String {
    case openRight = "Open on Right"
    case diffSource = "Diff Source"
    case diffTarget = "Diff Target"
    case jsonTarget = "JSON Diff Target"
    case save = "Save"
    case reopenText = "Reopen as Text"
    case saveAs = "Save As…"
    case copyPath = "Copy File Path"
    case gitHistory = "Show Git History"
    case reveal = "Reveal in Finder"
    case revealSidebar = "Reveal in Sidebar"
    case close = "Close Tab"
    case others = "Close Other Tabs"
    case left = "Close Tabs to the Left"
    case right = "Close Tabs to the Right"
    case clean = "Close Unmodified Tabs"
    case all = "Close All Tabs"
    case reopen = "Reopen Closed Tab"
}

extension MainWindowController: NSMenuDelegate {
    func tabBar(menuFor index: Int) -> NSMenu? {
        guard tabs.indices.contains(index) else { return nil }
        let tab = tabs[index]
        let menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ action: TabAction, enabled: Bool = true) {
            let item = menu.addItem(withTitle: L(action.rawValue), action: #selector(chooseTabAction(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = (action, tab)
            item.isEnabled = enabled
        }
        if tab.gitDiff != nil {
            add(.close)
            add(.others, enabled: tabs.count > 1)
            add(.all)
            return menu
        }
        add(.diffSource)
        menu.items.last?.state = diffSource === tab.document ? .on : .off
        add(.diffTarget, enabled: canDiff(with: tab.document))
        menu.items.last?.toolTip = diffSource.map { (Localizer.chinese ? "与此标签对比：" : "Compare with ") + $0.displayName } ?? L("Choose Diff Source on another tab first.")
        if canDiff(with: tab.document) {
            add(.jsonTarget, enabled: [diffSource, tab.document].allSatisfy { $0?.binary == nil && $0?.webDocument == nil && $0?.richText == nil })
        }
        menu.addItem(.separator())
        add(.openRight, enabled: canOpenOnRight(tab))
        menu.addItem(.separator())
        let plugin = tab.document.webDocument?.plugin
        add(.save, enabled: plugin?.manifest.isTool != true)
        add(.saveAs, enabled: plugin?.manifest.isTool != true)
        if plugin != nil, tab.document.url != nil { add(.reopenText, enabled: !tab.document.isDirty) }
        menu.addItem(.separator())
        add(.copyPath, enabled: tab.document.url != nil)
        add(.reveal, enabled: tab.document.url != nil)
        add(.revealSidebar, enabled: projectFileIndex(for: tab.document) != nil)
        if tab.document.url != nil { add(.gitHistory) }
        menu.addItem(.separator())
        add(.close)
        add(.others, enabled: tabs.count > 1)
        add(.left, enabled: index > 0)
        add(.right, enabled: index + 1 < tabs.count)
        add(.clean, enabled: tabs.contains { !$0.document.isDirty })
        add(.all)
        menu.addItem(.separator())
        add(.reopen, enabled: !history.closed.isEmpty)
        return menu
    }

    @objc private func chooseTabAction(_ item: NSMenuItem) {
        guard let (action, tab) = item.representedObject as? (TabAction, EditorTab) else { return }
        performTabAction(action, on: tab)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.autoenablesItems = false
        let names = Dictionary(grouping: history.recent) { URL(fileURLWithPath: $0.path).lastPathComponent }
        for recent in history.recent {
            let url = URL(fileURLWithPath: recent.path)
            var title = url.lastPathComponent
            if let matches = names[title], matches.count > 1 {
                let parent = url.deletingLastPathComponent()
                let distinct = matches.filter {
                    URL(fileURLWithPath: $0.path).deletingLastPathComponent().lastPathComponent == parent.lastPathComponent
                }.count == 1
                let folder = distinct ? parent.lastPathComponent : (parent.path as NSString).abbreviatingWithTildeInPath
                title += " — " + folder
            }
            let item = menu.addItem(withTitle: title, action: #selector(openRecentFile(_:)), keyEquivalent: "")
            item.target = self
            item.toolTip = recent.path
            item.representedObject = recent
            item.isEnabled = FileManager.default.isReadableFile(atPath: recent.path)
        }
        if history.recent.isEmpty {
            menu.addItem(withTitle: L("No Recent Files"), action: nil, keyEquivalent: "").isEnabled = false
        }
        menu.addItem(.separator())
        let clear = menu.addItem(withTitle: L("Clear Recent and Closed Files"), action: #selector(clearFileHistory(_:)), keyEquivalent: "")
        clear.target = self
        clear.isEnabled = !history.recent.isEmpty || !history.closed.isEmpty
    }

    @objc private func openRecentFile(_ item: NSMenuItem) {
        guard let recent = item.representedObject as? FileHistory.Recent else { return }
        let url = URL(fileURLWithPath: recent.path)
        // A history choice must not change the mode of an already open buffer.
        let alreadyOpen = tabs.contains { $0.document.url == url }
        open(urls: [url], asHex: !alreadyOpen && recent.hex,
             encoding: recent.encoding.map(String.Encoding.init(rawValue:)))
    }
}
