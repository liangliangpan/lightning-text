import AppKit

private final class PanelBody: NSView {
    var arrange: (() -> Void)?
    override var isFlipped: Bool { true }
    override func layout() { super.layout(); arrange?() }
}

private final class RevisionCell: NSTableCellView {
    let icon = NSImageView()
    let title = NSTextField(labelWithString: "")
    let detail = NSTextField(labelWithString: "")
    override init(frame: NSRect) {
        super.init(frame: frame)
        title.font = .systemFont(ofSize: 13, weight: .medium)
        detail.font = .systemFont(ofSize: 11)
        for field in [title, detail] {
            field.lineBreakMode = .byTruncatingTail
            addSubview(field)
        }
        addSubview(icon)
        updateColors()
    }
    required init?(coder: NSCoder) { fatalError() }
    override var backgroundStyle: NSView.BackgroundStyle { didSet { updateColors() } }
    private func updateColors() {
        let selected = backgroundStyle == .emphasized
        title.textColor = selected ? .white : .labelColor
        detail.textColor = selected ? .white.withAlphaComponent(0.85) : .secondaryLabelColor
        icon.contentTintColor = selected ? .white : .controlAccentColor
    }
    override func layout() {
        super.layout()
        icon.frame = NSRect(x: 8, y: 17, width: 17, height: 17)
        title.frame = NSRect(x: 33, y: 26, width: max(1, bounds.width - 40), height: 18)
        detail.frame = NSRect(x: 33, y: 7, width: max(1, bounds.width - 40), height: 16)
    }
}

@objc(LTGitHistory)
final class GitHistoryPanel: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate, NSTextFieldDelegate {
    private let chinese: Bool
    private let file: URL
    private weak var host: NSObject?
    private let body = PanelBody()
    private let filename = NSTextField(labelWithString: "")
    private let location = NSTextField(labelWithString: "")
    private let branch = NSTextField(labelWithString: "")
    private let header = NSTextField(labelWithString: "")
    private let details = NSTextField(labelWithString: "")
    private let status = NSTextField(labelWithString: "")
    private let filter = NSSearchField()
    private let table = NSTableView()
    private let list = NSScrollView()
    private let files = NSTableView()
    private let fileList = NSScrollView()
    private let openFile = NSButton()
    private var changes: [GitChange] = []
    private var changingFiles = false
    private var folder: Bool { file.hasDirectoryPath }
    private let code = NSTextView()
    private let content = NSScrollView()
    private let after = NSScrollView()
    private let newCode = NSTextView()
    private let gutter = NSBox()
    private let beforeLabel = NSTextField(labelWithString: "")
    private let afterLabel = NSTextField(labelWithString: "")
    private var comparing = false
    private var syncing = false
    private let refresh = NSButton()
    private let more = NSButton()
    private let copy = NSButton()
    private let mode = NSSegmentedControl()
    private let message = NSTextField()
    private let commit = NSButton()
    private let spinner = NSProgressIndicator()
    private let rules = [NSBox(), NSBox(), NSBox(), NSBox()]
    private let queue = OperationQueue()
    private var repository: GitHistory?
    private var state: Checkout?
    private var rows: [Revision] = []
    private var visible: [Revision] = []
    private var limit = 100
    private var loading = false
    private var committing = false
    private var request = 0
    private var closed = false

    private func t(_ en: String, _ zh: String) -> String { chinese ? zh : en }
    @objc(panelWithOptions:) static func panel(options: NSDictionary) -> NSWindowController? {
        guard let url = options["file"] as? URL, let host = options["host"] as? NSObject else { return nil }
        return GitHistoryPanel(file: url, chinese: options["chinese"] as? Bool ?? false, host: host)
    }

    private init(file: URL, chinese: Bool, host: NSObject) {
        self.file = file
        self.chinese = chinese
        self.host = host
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 710),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.contentMinSize = NSSize(width: 850, height: 480)
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.title = t("Git History", "Git 历史") + " — " + file.lastPathComponent
        window.delegate = self
        window.contentView = body
        window.center()
        queue.maxConcurrentOperationCount = 1
        configure()
        body.arrange = { [weak self] in self?.layout() }
        layout()
        load()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func configure() {
        filename.stringValue = file.lastPathComponent
        filename.font = .systemFont(ofSize: 17, weight: .semibold)
        filename.toolTip = file.path
        header.font = .systemFont(ofSize: 14, weight: .semibold)
        branch.font = .systemFont(ofSize: 13, weight: .medium)
        branch.textColor = .controlAccentColor
        branch.alignment = .right
        for field in [location, details, status] {
            field.font = .systemFont(ofSize: 12)
            field.textColor = .secondaryLabelColor
        }
        for field in [filename, location, header, details, branch, status] {
            field.lineBreakMode = .byTruncatingMiddle
            field.maximumNumberOfLines = 1
        }
        func button(_ button: NSButton, _ label: String, _ symbol: String, _ action: Selector) {
            button.bezelStyle = .rounded
            button.title = label
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
            button.imagePosition = .imageLeading
            button.target = self
            button.action = action
        }
        button(refresh, t("Refresh", "刷新"), "arrow.clockwise", #selector(reload))
        button(more, t("Load older commits", "加载更早的提交"), "chevron.down", #selector(loadMore))
        button(copy, t("Copy hash", "复制哈希"), "doc.on.doc", #selector(copyHash))
        button(commit, t("Commit file…", "提交文件…"), "checkmark.circle", #selector(performCommit))
        commit.bezelColor = .controlAccentColor
        message.placeholderString = t("Commit message for this file", "此文件的提交说明")
        message.bezelStyle = .roundedBezel
        message.delegate = self
        message.identifier = .init("git.message")
        commit.identifier = .init("git.commit")
        if folder {
            message.isHidden = true
            commit.isHidden = true
            button(openFile, t("File History…", "文件历史…"), "arrow.up.forward", #selector(openSelectedFile))
            openFile.identifier = .init("git.openFile")
            files.identifier = .init("git.changedFiles")
            files.addTableColumn(NSTableColumn(identifier: .init("path")))
            files.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
            files.headerView = nil
            files.style = .inset
            files.rowHeight = 22
            files.delegate = self
            files.dataSource = self
            files.allowsEmptySelection = false
            files.setAccessibilityLabel(t("Changed files", "变更文件"))
            files.target = self
            files.doubleAction = #selector(openSelectedFile)
            fileList.documentView = files
            fileList.hasVerticalScroller = true
            fileList.autohidesScrollers = true
            body.addSubview(fileList)
            body.addSubview(openFile)
        }
        filter.placeholderString = t("Filter by message, author or hash", "筛选提交说明、作者或哈希")
        filter.delegate = self
        mode.segmentCount = 3
        mode.setLabel(t("Changes", "变更"), forSegment: 0)
        mode.setLabel(t("Split", "并排"), forSegment: 1)
        mode.setLabel(t("File", "文件"), forSegment: 2)
        mode.selectedSegment = 0
        mode.target = self
        mode.action = #selector(showPatch)
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        for rule in rules { rule.boxType = .separator; body.addSubview(rule) }

        let column = NSTableColumn(identifier: .init("history"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.style = .inset
        table.rowHeight = 52
        table.intercellSpacing = NSSize(width: 0, height: 2)
        table.delegate = self
        table.dataSource = self
        table.allowsEmptySelection = false
        table.setAccessibilityLabel(folder ? t("Folder history", "文件夹历史") : t("File history", "文件历史"))
        list.documentView = table
        list.hasVerticalScroller = true
        list.autohidesScrollers = true

        gutter.boxType = .separator
        for view in [after, gutter, beforeLabel, afterLabel] as [NSView] {
            body.addSubview(view)
            view.isHidden = true
        }
        for label in [beforeLabel, afterLabel] {
            label.font = .systemFont(ofSize: 11, weight: .semibold)
            label.textColor = .secondaryLabelColor
        }
        for (code, content) in [(code, content), (newCode, after)] {
            code.isEditable = false
            code.isSelectable = true
            code.isRichText = false
            code.isHorizontallyResizable = true
            code.isVerticallyResizable = true
            code.maxSize = .init(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            code.textContainer?.widthTracksTextView = false
            code.textContainer?.containerSize = code.maxSize
            code.textContainerInset = NSSize(width: 12, height: 11)
            code.font = .monospacedSystemFont(ofSize: 12.5, weight: .regular)
            code.usesFindBar = true
            code.allowsUndo = false
            content.documentView = code
            content.hasHorizontalScroller = true
            content.hasVerticalScroller = true
            content.autohidesScrollers = true
            content.contentView.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(syncScroll(_:)),
                                                   name: NSView.boundsDidChangeNotification, object: content.contentView)
        }
        for view in [filename, location, branch, refresh, filter, list, more, header, details, copy,
                     mode, content, status, message, commit, spinner] as [NSView] { body.addSubview(view) }
    }

    @objc private func syncScroll(_ note: Notification) {
        guard comparing, !syncing, let source = note.object as? NSClipView else { return }
        let destination = source === content.contentView ? after : content
        var origin = destination.contentView.bounds.origin
        guard origin.y != source.bounds.origin.y else { return }
        syncing = true
        origin.y = source.bounds.origin.y
        destination.contentView.scroll(to: origin)
        destination.reflectScrolledClipView(destination.contentView)
        syncing = false
    }

    private func layout() {
        let w = body.bounds.width, h = body.bounds.height, left = min(425, max(275, floor(w * 0.32)))
        func place(_ v: NSView, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) {
            v.frame = NSRect(x: x, y: y, width: max(1, width), height: max(1, height))
        }
        place(filename, 18, 10, w - 380, 23)
        place(location, 18, 35, w - 380, 17)
        place(branch, w - 365, 23, 200, 19)
        place(spinner, w - 153, 23, 16, 16)
        place(refresh, w - 128, 14, 116, 34)
        place(rules[0], 0, 62, w, 1)
        place(filter, 10, 76, left - 20, 25)
        let bottom = h - (folder ? 52 : 85)
        place(list, 0, 113, left, bottom - 154)
        place(more, 12, bottom - 35, left - 24, 32)
        place(rules[1], left, 63, 1, bottom - 62)
        place(header, left + 15, 75, w - left - 154, 20)
        place(details, left + 15, 101, w - left - 205, 17)
        place(copy, w - 129, 68, 121, 31)
        place(mode, w - 185, 99, 174, 25)
        place(rules[2], left + 1, 132, w - left - 1, 1)
        let middle = floor((w + left) / 2)
        let fileHeight: CGFloat = folder ? min(160, floor(h * 0.22), CGFloat(changes.count) * 24 + 14) : 0
        if folder {
            place(fileList, left + 1, 133, w - left - 1, fileHeight)
            place(openFile, w - 176, bottom + 8, 165, 34)
        }
        let top = 133 + fileHeight
        let y = top + (comparing ? 25 : 0)
        place(content, left + 1, y, (comparing ? middle : w) - left - 1, bottom - y)
        place(beforeLabel, left + 15, top + 5, middle - left - 24, 18)
        place(afterLabel, middle + 15, top + 5, w - middle - 24, 18)
        place(gutter, middle, top, 1, bottom - top)
        place(after, middle + 1, y, w - middle - 1, bottom - y)
        place(rules[3], 0, bottom, w, 1)
        place(status, 15, bottom + (folder ? 16 : 11), w - (folder ? 200 : 30), 19)
        place(message, 15, h - 46, w - 184, 27)
        place(commit, w - 159, h - 50, 150, 34)
    }

    private func tell(_ text: String, error: Bool = false) {
        status.stringValue = text
        status.toolTip = text
        status.textColor = error ? .systemRed : .secondaryLabelColor
    }

    private func controls() {
        let busy = loading || committing
        if busy { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        refresh.isEnabled = !busy
        more.isEnabled = !busy && rows.count >= limit
        filter.isEnabled = !busy && !rows.isEmpty
        message.isEnabled = !folder && !busy && state?.changed == true
        commit.isEnabled = message.isEnabled && !message.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        copy.isEnabled = selected != nil
        mode.isEnabled = !busy && (selected != nil || state?.changed == true)
        mode.setEnabled(selected != nil && (!folder || selectedChange?.status != "D"), forSegment: 2)
        if folder {
            files.isEnabled = !busy
            mode.isEnabled = !busy && selectedChange != nil
            openFile.isEnabled = !busy && selectedChange != nil && selectedChange?.status.contains("D") != true
        }
        table.isEnabled = !busy
    }

    @objc private func reload() { load() }
    @objc private func loadMore() { limit += 100; load(keep: selected?.hash) }

    private func load(keep hash: String? = nil, notice: String? = nil) {
        guard !loading, !committing else { return }
        loading = true
        request += 1
        controls()
        tell(t("Reading Git history…", "正在读取 Git 历史…"))
        let file = file, chinese = chinese, count = limit
        queue.addOperation { [weak self] in
            do {
                let repo = try GitHistory(file: file, chinese: chinese)
                let state = try repo.checkout()
                let rows = state.head.isEmpty ? [] : try repo.revisions(limit: count)
                DispatchQueue.main.async {
                    guard let self, !self.closed else { return }
                    self.repository = repo
                    self.state = state
                    self.rows = rows
                    self.loading = false
                    self.location.stringValue = repo.directory.lastPathComponent + (repo.path == "." ? "" : "  /  " + repo.path)
                    self.branch.stringValue = "⑂  " + state.branch
                    self.applyFilter(keep: hash)
                    if self.folder {
                        self.tell(self.t("\(rows.count) commits · Double-click a file for history and commits.",
                                         "\(rows.count) 条提交 · 双击文件可查看历史或提交该文件。"))
                    } else {
                        self.tell(notice ?? self.t("\(rows.count) commits loaded · Commits use saved content only.",
                                                   "已加载 \(rows.count) 条提交 · 仅提交已保存的内容。"))
                    }
                }
            } catch {
                let reason = error.localizedDescription
                DispatchQueue.main.async {
                    guard let self, !self.closed else { return }
                    self.loading = false
                    self.repository = nil
                    self.rows = []
                    self.state = nil
                    if self.folder { self.setChanges([]) }
                    self.visible = []
                    self.table.reloadData()
                    self.header.stringValue = self.t("History unavailable", "无法读取历史")
                    self.branch.stringValue = ""
                    self.details.stringValue = ""
                    self.location.stringValue = file.deletingLastPathComponent().path
                    self.display(reason, patch: false)
                    self.tell(self.t("Check the repository and Git installation, then refresh.", "请检查仓库和 Git 安装状态，再刷新。"), error: true)
                    self.controls()
                }
            }
        }
    }

    func controlTextDidChange(_ obj: Notification) {
        if obj.object as? NSSearchField === filter { applyFilter() }
        controls()
    }

    private func applyFilter(keep hash: String? = nil) {
        let query = filter.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        visible = query.isEmpty ? rows : rows.filter { r in
            [r.hash, r.subject, r.author, r.path, r.time].contains { $0.localizedCaseInsensitiveContains(query) }
        }
        table.reloadData()
        let index = hash.flatMap { hash in visible.firstIndex { $0.hash == hash } }
        let row = index.map { $0 + 1 } ?? (state?.changed == true || visible.isEmpty ? 0 : 1)
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
        showDetail()
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        if tableView === files { return changes.count }
        return state == nil ? 0 : visible.count + 1
    }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if tableView === files {
            guard changes.indices.contains(row) else { return nil }
            let id = NSUserInterfaceItemIdentifier("change")
            let cell = files.makeView(withIdentifier: id, owner: self) as? NSTextField ?? NSTextField(labelWithString: "")
            cell.identifier = id
            cell.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
            cell.lineBreakMode = .byTruncatingMiddle
            let change = changes[row]
            cell.stringValue = change.status.padding(toLength: 2, withPad: " ", startingAt: 0) + "   " + change.path
            cell.toolTip = change.path
            return cell
        }
        let id = NSUserInterfaceItemIdentifier("revision")
        let cell = table.makeView(withIdentifier: id, owner: self) as? RevisionCell ?? RevisionCell()
        cell.identifier = id
        if row == 0 {
            cell.title.stringValue = t("Working tree", "工作区")
            cell.detail.stringValue = state?.changed == true
                ? (state?.untracked == true ? t("Untracked file", "未跟踪文件") : t("Saved changes", "已保存的改动"))
                : t("Up to date", "没有改动")
            cell.icon.image = NSImage(systemSymbolName: "doc.badge.clock", accessibilityDescription: nil)
        } else {
            guard visible.indices.contains(row - 1) else { return nil }
            let r = visible[row - 1]
            cell.title.stringValue = r.subject
            cell.detail.stringValue = "\(r.short)  ·  \(r.time.prefix(10))  ·  \(r.author)"
            cell.icon.image = NSImage(systemSymbolName: "circle.inset.filled", accessibilityDescription: nil)
        }
        cell.toolTip = cell.title.stringValue + "\n" + cell.detail.stringValue
        return cell
    }

    private var selected: Revision? {
        let i = table.selectedRow - 1
        return visible.indices.contains(i) ? visible[i] : nil
    }
    func tableViewSelectionDidChange(_ notification: Notification) {
        if notification.object as? NSTableView === files {
            if !changingFiles { showPatch() }
        } else { showDetail() }
    }

    private var selectedChange: GitChange? {
        changes.indices.contains(files.selectedRow) ? changes[files.selectedRow] : nil
    }

    private func setChanges(_ paths: [GitChange]) {
        changingFiles = true
        changes = paths
        files.reloadData()
        if !paths.isEmpty {
            files.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            files.scrollRowToVisible(0)
        }
        changingFiles = false
        controls()
    }

    @objc private func openSelectedFile() {
        guard openFile.isEnabled, let change = selectedChange, let repo = repository else { return }
        guard let url = repo.localFile(change) else {
            tell(t("This file is no longer available locally.", "此文件在本地已不可用。"), error: true)
            return
        }
        _ = host?.perform(NSSelectorFromString("showGitHistory:"), with: url)
    }

    @objc private func copyHash() {
        guard let hash = selected?.hash else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(hash, forType: .string)
        tell(t("Copied commit hash", "已复制提交哈希"))
    }

    private func showDetail() {
        guard let repo = repository, let state, !loading, !committing else { return }
        if let revision = selected {
            header.stringValue = revision.subject
            header.toolTip = revision.subject
            details.stringValue = "\(revision.author)  ·  \(revision.time)  ·  \(revision.short)"
            details.toolTip = revision.path
        } else {
            if mode.selectedSegment == 2 { mode.selectedSegment = 0 }
            header.toolTip = file.path
            details.toolTip = state.head
            header.stringValue = t("Working tree", "工作区")
            details.stringValue = state.head.isEmpty ? t("Initial commit", "首次提交") : "HEAD  ·  \(state.head.prefix(9))"
        }
        guard folder else { showPatch(); return }
        guard let revision = selected else {
            setChanges(state.changes)
            showPatch()
            return
        }
        setChanges([])
        request += 1
        let token = request
        display(t("Loading…", "正在加载…"), patch: false)
        queue.cancelAllOperations()
        queue.addOperation { [weak self] in
            let result = Result { try repo.changedFiles(in: revision) }
            DispatchQueue.main.async {
                guard let self, !self.closed, token == self.request else { return }
                switch result {
                case .success(let paths):
                    self.setChanges(paths)
                    self.showPatch()
                case .failure(let error): self.display(error.localizedDescription, patch: false)
                }
            }
        }
    }

    @objc private func showPatch() {
        guard let repo = repository, let state, !loading, !committing else { return }
        let change = selectedChange, revision = selected
        if revision == nil || change?.status == "D" {
            if mode.selectedSegment == 2 { mode.selectedSegment = 0 }
        }
        controls()
        request += 1
        let token = request
        if folder && change == nil {
            display(t("No changes in this folder.", "当前文件夹没有改动。"), patch: false)
            return
        }
        if !folder && revision == nil {
            display(state.patch, patch: !state.untracked)
            return
        }
        let snapshot = mode.selectedSegment == 2
        display(t("Loading…", "正在加载…"), patch: false)
        queue.cancelAllOperations()
        queue.addOperation { [weak self] in
            let result = Result { () -> String in
                if let revision { return try repo.detail(revision, snapshot: snapshot, change: change) }
                if let change { return try repo.workingPatch(change, head: state.head) }
                return ""
            }
            DispatchQueue.main.async {
                guard let self, !self.closed, token == self.request else { return }
                switch result {
                case .success(let text): self.display(text, patch: !snapshot)
                case .failure(let error): self.display(error.localizedDescription, patch: false)
                }
            }
        }
    }

    private func display(_ text: String, patch: Bool) {
        let columns = patch && mode.selectedSegment == 1 ? PatchColumns(text) : nil
        comparing = columns != nil
        for view in [after, gutter, beforeLabel, afterLabel] as [NSView] { view.isHidden = !comparing }
        layout()
        if let columns {
            beforeLabel.stringValue = selected == nil ? "HEAD" : t("Before", "修改前")
            afterLabel.stringValue = selected?.short ?? t("Working tree", "工作区")
            for (side, ink, view) in [(columns.old, NSColor.systemRed, code), (columns.new, NSColor.systemGreen, newCode)] {
                let output = NSMutableAttributedString(string: side.text, attributes: [
                    .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular), .foregroundColor: NSColor.textColor
                ])
                for range in side.changes { output.addAttribute(.backgroundColor, value: ink.withAlphaComponent(0.18), range: range) }
                for range in side.headings { output.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: range) }
                view.textStorage?.setAttributedString(output)
                view.scrollRangeToVisible(NSRange(location: 0, length: 0))
            }
            return
        }
        newCode.string = ""
        let output = NSMutableAttributedString(string: text, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular), .foregroundColor: NSColor.textColor
        ])
        if patch && output.length <= 524288 {
            let s = text as NSString
            var offset = 0
            while offset < s.length {
                let line = s.lineRange(for: NSRange(location: offset, length: 0))
                let ch = s.character(at: offset)
                let ink: NSColor? = ch == 43 ? .systemGreen : ch == 45 ? .systemRed : ch == 64 ? .systemBlue : nil
                if let ink {
                    output.addAttribute(.backgroundColor, value: ink.withAlphaComponent(0.15), range: line)
                    output.addAttribute(.foregroundColor, value: ink, range: NSRange(location: offset, length: 1))
                }
                offset = NSMaxRange(line)
            }
        }
        code.textStorage?.setAttributedString(output)
        code.scrollRangeToVisible(NSRange(location: 0, length: 0))
    }

    @objc private func performCommit() {
        guard !folder, let repo = repository, let state, commit.isEnabled else { return }
        let check = NSSelectorFromString("canCommitGitFile:")
        guard let allowed = host?.perform(check, with: file)?.takeUnretainedValue() as? NSNumber, allowed.boolValue else {
            tell(t("Save this file in the editor first, then refresh.", "请先在编辑器中保存文件，再刷新。"), error: true)
            return
        }
        table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        table.scrollRowToVisible(0)
        let title = message.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let alert = NSAlert()
        alert.messageText = t("Commit this file to \(state.branch)?", "将此文件提交到 \(state.branch)？")
        alert.informativeText = repo.path + "\n\n" + title + "\n\n" +
            t("Only the saved version of this file will be committed locally. Git may run repository hooks.",
              "只在本地提交这个文件的已保存版本。Git 可能执行仓库的钩子脚本。")
        if state.untracked {
            alert.informativeText += t("\nGit will stage this new file first. If the commit fails it may stay staged.",
                                       "\nGit 会先暂存这个新文件。若提交失败，文件可能仍在暂存区。")
        }
        alert.addButton(withTitle: t("Commit", "提交"))
        alert.addButton(withTitle: t("Cancel", "取消"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        committing = true
        request += 1
        controls()
        tell(t("Committing…", "正在提交…"))
        queue.addOperation { [weak self] in
            let result = Result { try repo.commit(title, reviewed: state) }
            DispatchQueue.main.async {
                guard let self else { return }
                self.committing = false
                self.controls()
                switch result {
                case .success(let hash):
                    self.message.stringValue = ""
                    self.filter.stringValue = ""
                    self.load(notice: self.t("Committed \(hash) locally", "已在本地提交 \(hash)"))
                case .failure(let error): self.tell(error.localizedDescription, error: true)
                }
            }
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool { !committing }
    func windowWillClose(_ notification: Notification) {
        closed = true
        queue.cancelAllOperations()
    }
}
