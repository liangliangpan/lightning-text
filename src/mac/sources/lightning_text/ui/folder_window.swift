import AppKit

final class FolderWindow: DataWindow, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    private let table = NSTableView()
    private let paths = [NSButton(), NSButton()]
    private let filter = NSSearchField()
    let scope = NSSegmentedControl(labels: [T("Differences", "差异"), T("All", "全部"), T("Left only", "仅左侧"), T("Right only", "仅右侧")],
                                   trackingMode: .selectOne, target: nil, action: nil)
    private var scan: Task<Void, Never>?
    private var folders: [URL?]
    private var all: [FolderComparison.Entry] = []
    private(set) var visible: [FolderComparison.Entry] = []
    var open: ((URL, URL?) -> Void)?

    init(owner: NSWindow?, folder: URL?) {
        folders = [folder, nil]
        super.init(title: L("Compare Folders…").replacingOccurrences(of: "…", with: ""), table: table, owner: owner)
        bar.orientation = .vertical
        let swap = NSButton(image: NSImage(systemSymbolName: "arrow.left.arrow.right", accessibilityDescription: T("Swap", "交换"))!,
                            target: self, action: #selector(swapSides))
        swap.bezelStyle = .rounded
        let pair = NSStackView(views: [paths[0], swap, paths[1]])
        for (index, button) in paths.enumerated() {
            button.tag = index
            button.target = self
            button.action = #selector(choose(_:))
            button.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
            button.imagePosition = .imageLeading
            button.bezelStyle = .rounded
            button.lineBreakMode = .byTruncatingMiddle
            button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        paths[0].widthAnchor.constraint(equalTo: paths[1].widthAnchor).isActive = true
        scope.selectedSegment = 0
        scope.target = self
        scope.action = #selector(refine)
        filter.placeholderString = T("Filter paths…", "筛选路径…")
        filter.delegate = self
        let refresh = NSButton(title: T("Refresh", "刷新"), target: self, action: #selector(reload))
        let controls = NSStackView(views: [scope, filter, refresh])
        for row in [pair,controls] {
            bar.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: bar.widthAnchor).isActive = true
        }
        column(table, "state", T("Status", "状态"), 128)
        column(table, "path", T("Relative path", "相对路径"), 660)
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(activate)
        let menu = NSMenu()
        for (i, name) in [T("Reveal Left in Finder", "在访达中显示左侧"), T("Reveal Right in Finder", "在访达中显示右侧")].enumerated() {
            let item = menu.addItem(withTitle: name, action: #selector(reveal(_:)), keyEquivalent: "")
            item.target = self
            item.tag = i
        }
        table.menu = menu
        reload()
    }
    required init?(coder: NSCoder) { fatalError() }
    override func windowWillClose(_ notification: Notification) {
        scan?.cancel()
        super.windowWillClose(notification)
    }
    @objc private func choose(_ sender: NSButton) {
        guard let window else { return }
        let panel = NSOpenPanel(), side = sender.tag
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.directoryURL = folders[side] ?? folders[1-side]?.deletingLastPathComponent()
        panel.beginSheetModal(for: window) { [weak self] result in
            if result == .OK, let path = panel.url { self?.setFolder(path, at: side) }
        }
    }
    func setFolder(_ url: URL, at index: Int) {
        folders[index] = url
        reload()
    }
    @objc func swapSides() {
        folders.swapAt(0,1)
        reload()
    }
    @objc private func reload() {
        scan?.cancel()
        for (i, button) in paths.enumerated() {
            let side = i == 0 ? T("Left", "左侧") : T("Right", "右侧")
            button.title = side + "   " + (folders[i]?.path ?? T("Choose folder…", "选择文件夹…"))
            button.toolTip = folders[i]?.path
        }
        all = []
        refine()
        guard let a = folders[0], let b = folders[1] else { return }
        status.stringValue = T("Comparing file contents…", "正在对比文件内容…")
        scan = Task.detached(priority: .userInitiated) { [weak self] in
            guard let entries = try? FolderComparison.scan(a,b) else { return }
            await MainActor.run { [weak self] in
                guard !Task.isCancelled else { return }
                self?.all = entries
                self?.scan = nil
                self?.refine()
            }
        }
    }
    func controlTextDidChange(_ obj: Notification) { refine() }
    @objc func refine() {
        let query = filter.stringValue
        visible = all.filter {
            if !query.isEmpty && !$0.path.localizedCaseInsensitiveContains(query) { return false }
            switch scope.selectedSegment {
            case 0: return $0.state != .same
            case 2: return $0.state == .left
            case 3: return $0.state == .right
            default: return true
            }
        }
        table.deselectAll(nil)
        table.reloadData()
        if folders.contains(nil) {
            status.stringValue = T("Choose both folders to compare. Files stay unchanged.", "选择两个文件夹开始只读对比。")
        } else if scan == nil {
            let skipped = all.lazy.filter { $0.state == .skipped }.count
            let diff = all.count - skipped - all.lazy.filter { $0.state == .same }.count
            status.stringValue = T("\(diff) differences  ·  \(skipped) skipped  ·  Double-click to inspect  ·  Ignoring .git and .DS_Store",
                                   "\(diff) 项差异  ·  跳过 \(skipped) 项  ·  双击查看  ·  忽略 .git 和 .DS_Store")
        }
    }
    func numberOfRows(in tableView: NSTableView) -> Int { visible.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let item = visible[row]
        if tableColumn?.identifier.rawValue == "path" {
            let text = label(table, item.path + (item.reason.isEmpty ? "" : "   ·   " + item.reason))
            text.toolTip = text.stringValue
            text.lineBreakMode = .byTruncatingMiddle
            return text
        }
        let name: String, color: NSColor
        switch item.state {
        case .changed: name = T("Changed", "已更改"); color = .systemOrange
        case .left: name = T("← Left only", "← 仅左侧"); color = .systemBlue
        case .right: name = T("Right only →", "仅右侧 →"); color = .systemGreen
        case .skipped: name = T("Skipped", "跳过"); color = .systemRed
        case .same: name = T("Identical", "相同"); color = .secondaryLabelColor
        }
        let text = label(table, name)
        text.textColor = color
        text.toolTip = nil
        return text
    }
    @objc private func reveal(_ sender: NSMenuItem) {
        guard visible.indices.contains(table.clickedRow) else { return }
        let item = visible[table.clickedRow]
        if let url = sender.tag == 0 ? item.left : item.right { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }
    @objc private func activate() { inspect(table.clickedRow) }
    func inspect(_ row: Int) {
        guard visible.indices.contains(row) else { return }
        let item = visible[row]
        guard item.state != .skipped, !item.directory else {
            status.stringValue = item.reason.isEmpty ? item.path : item.reason
            return
        }
        if let left = item.left { open?(left, item.right) }
        else if let right = item.right { open?(right, nil) }
    }
}
