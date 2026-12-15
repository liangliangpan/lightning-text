import AppKit

extension GitHistoryPanel {
    @objc(sidebarForHost:) static func sidebar(for host: NSObject) -> NSView {
        GitSidebar(host: host)
    }
}

private final class CommitMessage: NSTextView {
    private let history = UndoManager()
    override var undoManager: UndoManager? { history }
    var placeholder = "" { didSet { needsDisplay = true } }
    var submit: (() -> Void)?

    func reset() {
        string = ""
        history.removeAllActions()
        needsDisplay = true
    }

    override func draw(_ rect: NSRect) {
        super.draw(rect)
        if string.isEmpty {
            (placeholder as NSString).draw(in: bounds.insetBy(dx: 9, dy: 6), withAttributes: [
                .font: font ?? NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.placeholderTextColor])
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self, !hasMarkedText(),
           event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command,
           event.keyCode == 36 || event.keyCode == 76 {
            submit?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

private enum ChangeGroup: Int, CaseIterable {
    case conflicts, staged, changes

    func entries(_ state: GitStatus) -> [GitStatus.Entry] {
        switch self {
        case .conflicts: return state.conflicts
        case .staged: return state.staged
        case .changes: return state.unstaged
        }
    }
}

private final class ChangeTable: NSTableView {
    var menuForRow: ((Int) -> NSMenu?)?
    override func menu(for event: NSEvent) -> NSMenu? {
        let row = row(at: convert(event.locationInWindow, from: nil))
        guard row >= 0, let menu = menuForRow?(row) else { return nil }
        selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        return menu
    }
}

// Only the immutable repository and file identity are read on the worker.
// Commands return to the sidebar on the main thread to reuse its write queue.
private final class DiffSource: NSObject {
    let repo: GitHistory
    let path: String
    let group: GitComparison
    var stage: (() -> Void)?
    init(_ repo: GitHistory, _ path: String, _ group: GitComparison) {
        self.repo = repo
        self.path = path
        self.group = group
    }

    @objc func readVersions() -> NSDictionary {
        do {
            let result = try repo.versions(path, group)
            return ["left": result.left, "right": result.right, "notice": result.notice, "mode": result.mode]
        } catch { return ["error": error.localizedDescription] }
    }
    @objc func toggleStaging() { stage?() }
}

private final class ChangeCell: NSTableCellView {
    let name = NSTextField(labelWithString: "")
    let badge = NSTextField(labelWithString: "")
    let symbol = NSButton()
    let action = NSButton()
    let disclosure = NSButton()
    var header = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        name.lineBreakMode = .byTruncatingTail
        badge.alignment = .center
        badge.font = .systemFont(ofSize: 11, weight: .semibold)
        badge.wantsLayer = true
        badge.layer?.cornerRadius = 8
        badge.layer?.masksToBounds = true
        for button in [action, disclosure, symbol] {
            button.isBordered = false
            button.imagePosition = .imageOnly
            button.title = ""
            button.symbolConfiguration = .init(pointSize: 12, weight: .semibold)
        }
        symbol.symbolConfiguration = .init(pointSize: 12, weight: .medium)
        for view in [name, symbol, badge, action, disclosure] { addSubview(view) }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let h = bounds.height
        let right = bounds.width - (action.isHidden ? 6 : 29)
        let count = header ? max(22, ceil(badge.intrinsicContentSize.width) + 10) : 17
        let left: CGFloat = header ? 25 : 37
        action.frame = NSRect(x: right, y: 0, width: 26, height: h)
        badge.frame = NSRect(x: right - count, y: floor((h - 16) / 2), width: count, height: 16)
        symbol.frame = NSRect(x: header ? 6 : 15, y: 0, width: 16, height: h)
        name.frame = NSRect(x: left, y: floor((h - name.intrinsicContentSize.height) / 2),
                            width: max(1, badge.frame.minX - left - 4), height: name.intrinsicContentSize.height)
        disclosure.frame = NSRect(x: 0, y: 0, width: right, height: h)
    }
}

/// Loaded from the signed Git bundle only when the user opens the third tab.
private final class GitSidebar: NSView, NSTableViewDelegate, NSTableViewDataSource, NSTextViewDelegate {
    private weak var host: NSObject?
    private var hasSSH = false
    private let branch = NSButton()
    private let pull = NSButton(), push = NSButton(), fetch = NSButton()
    private let commitBar = NSView(), divider = NSBox(), commitMenu = NSButton()
    private var branchMenu: NSPopover?
    private let history = NSButton()
    private let refresh = NSButton()
    private let repository = NSButton()
    private let message = CommitMessage()
    private let input = NSScrollView()
    private let commit = NSButton()
    private let list = NSScrollView()
    private let table = ChangeTable()
    private let note = NSTextField(wrappingLabelWithString: "")
    private let queue = DispatchQueue(label: "LightningText.sourceControl", qos: .userInitiated)
    private var project: URL?
    private var chosen: URL?
    private var source: URL? { chosen ?? project }
    private var repo: GitHistory?
    private var state = GitStatus()
    private var rows: [(group: ChangeGroup, change: GitStatus.Entry?)] = []
    private var collapsed = Set<ChangeGroup>()
    private var loading = false
    private var writing = false
    private var pending = false
    private var confirming = false
    private var notice: (text: String, error: Bool)?
    private var chinese = false
    private var ink = NSColor.labelColor
    private var muted = NSColor.secondaryLabelColor
    private var accent = NSColor.controlAccentColor
    private var size: CGFloat = 13
    private var busy: Bool { loading || writing }
    private var draft: String { message.string.trimmingCharacters(in: .whitespacesAndNewlines) }
    override var isFlipped: Bool { true }

    init(host: NSObject) {
        self.host = host
        super.init(frame: .zero)
        identifier = .init("git.sidebar")
        for view in [history, refresh, repository, branch, pull, push, fetch, input, commitBar, list, note] { addSubview(view) }
        commitBar.wantsLayer = true
        commitBar.layer?.cornerRadius = 6
        commitBar.layer?.cornerCurve = .continuous
        divider.boxType = .separator
        for view in [commit, divider, commitMenu] { commitBar.addSubview(view) }
        func button(_ button: NSButton, _ id: String, _ image: String, _ selector: Selector) {
            button.identifier = .init("git." + id)
            button.title = ""
            button.image = NSImage(systemSymbolName: image, accessibilityDescription: nil)
            button.imagePosition = .imageOnly
            button.isBordered = false
            button.target = self
            button.action = selector
            button.symbolConfiguration = .init(pointSize: 13, weight: .medium)
        }
        button(history, "history", "clock.arrow.circlepath", #selector(showHistory))
        button(refresh, "refresh", "arrow.clockwise", #selector(reload))
        button(repository, "repository", "folder", #selector(chooseRepository))
        button(branch, "branch", "arrow.triangle.branch", #selector(chooseBranch))
        button(pull, "pull", "arrow.down", #selector(sync(_:)))
        button(push, "push", "arrow.up", #selector(sync(_:)))
        button(fetch, "fetch", "icloud.and.arrow.down", #selector(sync(_:)))
        branch.imagePosition = .imageLeading
        branch.alignment = .left
        branch.lineBreakMode = .byTruncatingMiddle
        for control in [pull, push] {
            control.imagePosition = .imageLeading
            control.imageHugsTitle = true
            control.symbolConfiguration = .init(pointSize: 11, weight: .semibold)
            control.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        }
        repository.imagePosition = .imageLeading
        repository.alignment = .left
        repository.lineBreakMode = .byTruncatingMiddle
        button(commit, "commit", "checkmark", #selector(commitSelection))
        button(commitMenu, "commitMenu", "chevron.down", #selector(chooseCommit))
        commitMenu.symbolConfiguration = .init(pointSize: 10, weight: .semibold)
        commit.imagePosition = .imageLeading
        commit.imageHugsTitle = true
        commit.font = .systemFont(ofSize: 13, weight: .semibold)
        note.maximumNumberOfLines = 2
        note.lineBreakMode = .byTruncatingTail
        input.wantsLayer = true
        input.layer?.cornerRadius = 5
        input.layer?.borderWidth = 1
        input.layer?.masksToBounds = true
        input.hasVerticalScroller = true
        input.autohidesScrollers = true
        input.documentView = message
        message.identifier = .init("git.message")
        message.isRichText = false
        message.allowsUndo = true
        message.isAutomaticQuoteSubstitutionEnabled = false
        message.isAutomaticDashSubstitutionEnabled = false
        message.isVerticallyResizable = true
        message.isHorizontallyResizable = false
        message.autoresizingMask = .width
        message.textContainer?.widthTracksTextView = true
        message.textContainer?.containerSize = NSSize(width: 300, height: CGFloat.greatestFiniteMagnitude)
        message.textContainerInset = NSSize(width: 4, height: 6)
        message.delegate = self
        message.submit = { [weak self] in self?.commitSelection() }
        table.identifier = .init("git.changes")
        table.headerView = nil
        table.backgroundColor = .clear
        table.style = .plain
        table.intercellSpacing = .zero
        let column = NSTableColumn(identifier: .init("change"))
        column.resizingMask = .autoresizingMask
        column.minWidth = 1
        table.addTableColumn(column)
        table.delegate = self
        table.dataSource = self
        table.target = self
        table.action = #selector(previewChange)
        table.doubleAction = #selector(pinChange)
        table.menuForRow = { [weak self] in self?.changeMenu($0) }
        list.documentView = table
        list.drawsBackground = false
        list.hasVerticalScroller = true
        list.autohidesScrollers = true
    }

    required init?(coder: NSCoder) { fatalError() }
    private func t(_ en: String, _ zh: String) -> String { chinese ? zh : en }

    @objc func focusChanges() {
        window?.makeFirstResponder(table)
    }

    @objc(updateSourceControl:) func update(_ options: NSDictionary) {
        let root = options["root"] as? URL
        hasSSH = options["hasSSH"] as? Bool ?? false
        let changed = root != project
        let language = options["chinese"] as? Bool ?? false
        let translate = language != chinese
        chinese = language
        ink = options["foreground"] as? NSColor ?? .labelColor
        muted = options["muted"] as? NSColor ?? .secondaryLabelColor
        accent = options["accent"] as? NSColor ?? .controlAccentColor
        size = options["size"] as? CGFloat ?? 13
        branch.font = .systemFont(ofSize: size)
        branch.contentTintColor = ink
        fetch.contentTintColor = muted
        fetch.toolTip = t("Fetch from remote", "从远端获取更新")
        commitMenu.toolTip = t("More commit actions", "更多提交操作")
        note.font = .systemFont(ofSize: max(11, size - 2))
        note.textColor = muted
        repository.font = .systemFont(ofSize: size, weight: .semibold)
        for button in [repository, refresh, history] { button.contentTintColor = ink }
        history.toolTip = t("Show repository history", "显示仓库历史")
        refresh.toolTip = t("Refresh", "刷新")
        message.font = .systemFont(ofSize: size)
        message.placeholder = t("Message (⌘↩ to commit)", "提交说明（⌘↩ 提交）")
        message.setAccessibilityLabel(t("Commit message", "提交说明"))
        commit.toolTip = t("Commit staged changes locally (⌘↩)", "在本地提交已暂存的更改（⌘↩）")
        table.rowHeight = max(26, size + 13)
        input.layer?.borderColor = muted.withAlphaComponent(0.45).cgColor
        if changed {
            project = root
            switchFolder(nil)
        } else if translate || options["refresh"] as? Bool == true {
            reload()
        } else {
            table.reloadData()
            updateButtons()
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        let inner = max(1, w - 20)
        let compact = bounds.height < 344
        let box: CGFloat = compact ? 38 : 62
        history.frame = NSRect(x: w - 59, y: 3, width: 26, height: 26)
        refresh.frame = history.frame.offsetBy(dx: 26, dy: 0)
        repository.frame = NSRect(x: 11, y: 3, width: max(1, history.frame.minX - 15), height: 26)
        fetch.frame = NSRect(x: w - 33, y: 30, width: 26, height: 25)
        let width: CGFloat = w < 260 ? 36 : 46
        push.frame = NSRect(x: fetch.frame.minX - width, y: 30, width: width, height: 25)
        pull.frame = push.frame.offsetBy(dx: -width, dy: 0)
        branch.frame = NSRect(x: 11, y: 30, width: max(1, pull.frame.minX - 15), height: 25)
        input.frame = NSRect(x: 10, y: compact ? 56 : 62, width: inner, height: box)
        message.minSize = NSSize(width: 0, height: input.contentSize.height)
        message.setFrameSize(NSSize(width: input.contentSize.width, height: max(message.frame.height, input.contentSize.height)))
        commitBar.frame = NSRect(x: 10, y: input.frame.maxY + 7, width: inner, height: 28)
        commit.frame = NSRect(x: 0, y: 0, width: max(1, inner - 32), height: 28)
        divider.frame = NSRect(x: commit.frame.maxX, y: 5, width: 1, height: 18)
        commitMenu.frame = NSRect(x: divider.frame.maxX, y: 0, width: 31, height: 28)
        let footer: CGFloat = note.stringValue.isEmpty ? 0 : (compact ? 21 : 42)
        note.maximumNumberOfLines = compact ? 1 : 2
        let y = commitBar.frame.maxY + (compact ? 4 : 8)
        list.frame = NSRect(x: 0, y: y, width: w, height: max(1, bounds.height - y - footer))
        table.tableColumns.first?.width = max(1, list.contentSize.width)
        note.frame = NSRect(x: 10, y: list.frame.maxY + 2, width: inner, height: max(0, footer - 4))
    }

    private func updateButtons() {
        let count = state.staged.count
        commit.title = t("Commit", "提交") + (count == 0 ? "" : " (\(count))")
        commit.isEnabled = !busy && state.canCommit && !draft.isEmpty
        commitMenu.isEnabled = !busy && repo != nil
        let fill = commit.isEnabled ? accent : muted.withAlphaComponent(0.14)
        commitBar.layer?.backgroundColor = fill.cgColor
        let rgb = accent.usingColorSpace(.sRGB)
        let bright = rgb.map { 0.299 * $0.redComponent + 0.587 * $0.greenComponent + 0.114 * $0.blueComponent > 0.57 } ?? false
        let foreground = bright ? NSColor(white: 0.1, alpha: 1) : NSColor.white
        commit.contentTintColor = commit.isEnabled ? foreground : muted
        commitMenu.contentTintColor = commit.isEnabled ? foreground : ink
        refresh.isEnabled = !busy
        let ready = !busy && repo != nil
        branch.isEnabled = ready && state.head != "(initial)"
        fetch.isEnabled = ready
        push.isEnabled = ready && !state.detached && state.head != "(initial)"
        pull.isEnabled = ready && state.upstream != nil && state.conflicts.isEmpty
        let upstream = state.upstream.map { " · " + $0 } ?? ""
        func counter(_ button: NSButton, _ n: Int?, _ label: String) {
            button.title = n.map { $0 > 99 ? "99+" : String($0) } ?? ""
            button.contentTintColor = (n ?? 0) > 0 ? accent : muted
            button.toolTip = label + upstream + (n.map { " (\($0))" } ?? "")
            button.setAccessibilityLabel(button.toolTip)
        }
        counter(pull, state.behind, t("Pull (fast-forward only)", "拉取（仅快进）"))
        counter(push, state.ahead, state.upstream == nil ? t("Publish Branch", "发布分支") : t("Push", "推送"))
        branch.title = repo == nil ? t("  No repository", "  未选择仓库") : "  " + state.branch + "  ▾"
        branch.toolTip = t("Switch or create branch", "切换或创建分支") + " · " + state.branch + upstream
        history.isEnabled = !busy && repo != nil
        repository.isEnabled = !writing
        message.isEditable = !writing
        let prefix = hasSSH ? t("Local · ", "本地 · ") : ""
        repository.title = "  " + prefix + (repo.map { $0.directory.lastPathComponent + "  ▾" }
            ?? t("Choose Repository…", "选择仓库…"))
        repository.toolTip = repo?.directory.path ?? source?.path ?? repository.title
    }

    func textDidChange(_ notification: Notification) { updateButtons() }
    func textDidBeginEditing(_ notification: Notification) { input.layer?.borderColor = accent.cgColor }
    func textDidEndEditing(_ notification: Notification) { input.layer?.borderColor = muted.withAlphaComponent(0.45).cgColor }

    private func tell(_ text: String, error: Bool = false) {
        note.stringValue = text
        note.toolTip = text
        note.textColor = error ? .systemRed : muted
        needsLayout = true
    }

    private func switchFolder(_ url: URL?) {
        branchMenu?.close()
        chosen = url
        notice = nil
        repo = nil
        state = GitStatus()
        message.reset()
        collapsed.removeAll()
        rebuild()
        reload()
    }

    @objc private func chooseRepository() {
        let menu = NSMenu()
        if let project {
            let item = menu.addItem(withTitle: project.path, action: #selector(useProject), keyEquivalent: "")
            item.target = self
            item.state = chosen == nil ? .on : .off
        }
        let choose = menu.addItem(withTitle: t("Choose Repository…", "选择仓库…"), action: #selector(browse), keyEquivalent: "")
        choose.target = self
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: 0), in: repository)
    }

    @objc private func useProject() { if chosen != nil { switchFolder(nil) } }

    @objc private func browse() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = source
        panel.beginSheetModal(for: window) { [weak self] result in
            if result == .OK, let url = panel.url { self?.switchFolder(url) }
        }
    }

    @objc private func showHistory() {
        if let repo { _ = host?.perform(NSSelectorFromString("showGitHistory:"), with: repo.directory) }
    }

    @objc private func reload() {
        if confirming { return }
        if busy { pending = true; return }
        guard let folder = source else {
            tell(t("Choose a Git repository to view changes.", "请选择 Git 仓库以查看更改。"))
            updateButtons()
            return
        }
        loading = true
        updateButtons()
        if repo == nil { tell(t("Loading changes…", "正在读取更改…")) }
        let language = chinese
        queue.async { [weak self] in
            let result = Result { () -> (GitHistory, GitStatus) in
                let repo = try GitHistory(file: folder, chinese: language, wholeRepository: true)
                return (repo, try repo.sourceControl())
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.loading = false
                if self.pending || self.source != folder {
                    self.pending = false
                    self.reload()
                    return
                }
                switch result {
                case .success(let (repo, snapshot)):
                    self.repo = repo
                    self.state = snapshot
                    if let notice = self.notice {
                        self.tell(notice.text, error: notice.error)
                        self.notice = nil
                    } else if !snapshot.conflicts.isEmpty {
                        self.tell(self.t("Resolve conflicts before committing.", "提交前请先解决冲突。"), error: true)
                    } else {
                        self.tell(snapshot.staged.isEmpty && snapshot.unstaged.isEmpty ?
                                  self.t("No changes", "没有更改") : "")
                    }
                case .failure(let error):
                    self.repo = nil
                    self.state = GitStatus()
                    let reason = error.localizedDescription
                    self.tell(reason.contains("not a git repository") ?
                              self.t("This folder is not a Git repository.", "当前文件夹不是 Git 仓库。") : reason, error: true)
                }
                self.rebuild()
                _ = self.host?.perform(NSSelectorFromString("gitSidebarDidRefresh:"), with: self)
            }
        }
    }

    private func rebuild() {
        rows.removeAll(keepingCapacity: true)
        for group in ChangeGroup.allCases {
            let entries = group.entries(state)
            if entries.isEmpty { continue }
            rows.append((group, nil))
            if !collapsed.contains(group) {
                for entry in entries { rows.append((group, entry)) }
            }
        }
        table.reloadData()
        updateButtons()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { rows[row].change != nil }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row index: Int) -> NSView? {
        let (group, change) = rows[index]
        let header = change == nil
        let id = NSUserInterfaceItemIdentifier(header ? "group" : "file")
        let cell = table.makeView(withIdentifier: id, owner: nil) as? ChangeCell ?? ChangeCell(frame: .zero)
        cell.identifier = id
        cell.header = header
        cell.disclosure.isHidden = !header
        cell.action.isHidden = group == .conflicts
        cell.action.target = self
        cell.action.action = #selector(stage(_:))
        cell.action.tag = index
        let add = group == .changes
        let command = add ? "stage" : "unstage"
        cell.action.identifier = .init("git." + command + (header ? "All" : ""))
        cell.action.image = NSImage(systemSymbolName: add ? "plus" : "minus", accessibilityDescription: nil)
        cell.action.contentTintColor = ink
        let label = add ? (header ? t("Stage All Changes", "暂存所有更改") : t("Stage Changes", "暂存更改"))
                        : (header ? t("Unstage All Changes", "取消全部暂存") : t("Unstage Changes", "取消暂存"))
        cell.action.toolTip = label
        cell.action.setAccessibilityLabel(label + (change.map { " " + $0.path } ?? ""))
        if let change {
            let path = change.path as NSString
            let filename = path.lastPathComponent
            let directory = path.deletingLastPathComponent
            let text = NSMutableAttributedString(string: filename, attributes: [.foregroundColor: ink, .font: NSFont.systemFont(ofSize: size)])
            if !directory.isEmpty {
                text.append(NSAttributedString(string: "  " + directory, attributes: [
                    .foregroundColor: muted, .font: NSFont.systemFont(ofSize: max(10, size - 2))]))
            }
            cell.name.attributedStringValue = text
            cell.toolTip = change.path
            cell.symbol.image = NSImage(systemSymbolName: "doc.text", accessibilityDescription: nil)
            cell.symbol.contentTintColor = muted
            cell.symbol.target = self
            cell.symbol.tag = index
            cell.symbol.identifier = .init("git.open")
            cell.symbol.toolTip = t("Open File", "打开文件")
            cell.symbol.action = #selector(openOriginal(_:))
            cell.badge.stringValue = change.code
            switch change.code {
            case "D", "!": cell.badge.textColor = .systemRed
            case "A", "U": cell.badge.textColor = .systemGreen
            default: cell.badge.textColor = .systemOrange
            }
        } else {
            switch group {
            case .conflicts: cell.name.stringValue = t("Merge Changes", "合并冲突")
            case .staged: cell.name.stringValue = t("Staged Changes", "已暂存的更改")
            case .changes: cell.name.stringValue = t("Changes", "更改")
            }
            cell.name.font = .systemFont(ofSize: size, weight: .semibold)
            cell.name.textColor = ink
            cell.symbol.image = NSImage(systemSymbolName: collapsed.contains(group) ? "chevron.right" : "chevron.down",
                                        accessibilityDescription: nil)
            cell.symbol.contentTintColor = ink
            cell.symbol.target = self
            cell.symbol.tag = group.rawValue
            cell.symbol.action = #selector(fold(_:))
            cell.disclosure.target = self
            cell.disclosure.action = #selector(fold(_:))
            cell.disclosure.tag = group.rawValue
            cell.disclosure.setAccessibilityLabel(cell.name.stringValue)
            cell.badge.stringValue = String(group.entries(state).count)
            cell.badge.textColor = ink
            cell.badge.layer?.backgroundColor = ink.withAlphaComponent(0.13).cgColor
            cell.wantsLayer = true
            cell.layer?.backgroundColor = ink.withAlphaComponent(0.055).cgColor
        }
        cell.needsLayout = true
        return cell
    }

    @objc private func fold(_ sender: NSButton) {
        guard let group = ChangeGroup(rawValue: sender.tag) else { return }
        if !collapsed.insert(group).inserted { collapsed.remove(group) }
        rebuild()
    }

    private var activeRow: Int { table.clickedRow >= 0 ? table.clickedRow : table.selectedRow }
    @objc private func previewChange() { preview(activeRow, pin: false) }
    @objc private func pinChange() { preview(activeRow, pin: true) }

    private func preview(_ row: Int, pin: Bool) {
        guard let repo, rows.indices.contains(row), let entry = rows[row].change else { return }
        let group = rows[row].group
        let kind: GitComparison = group == .staged ? .staged : group == .changes ? .working : .conflict
        let provider = DiffSource(repo, entry.path, kind)
        provider.stage = { [weak self] in
            guard let self, !self.busy, self.repo?.directory == repo.directory,
                  let current = group.entries(self.state).first(where: { $0.path == entry.path }) else {
                self?.tell(repo.t("Refresh this repository first.", "请先刷新此仓库。"), error: true)
                return
            }
            self.stage(group, current)
        }
        let options: [String: Any] = ["root": repo.directory, "path": entry.path, "pin": pin,
                                      "group": kind.rawValue, "source": provider]
        _ = host?.perform(NSSelectorFromString("openGitDiff:"), with: options)
    }

    @objc private func openOriginal(_ button: NSButton) { openFile(button.tag) }

    private func openFile(_ row: Int) {
        guard let repo, rows.indices.contains(row), let entry = rows[row].change else { return }
        guard let url = repo.localFile(.init(status: entry.code, path: entry.path)) else {
            tell(t("No regular file on disk.", "磁盘上没有此普通文件。"), error: true)
            return
        }
        _ = host?.perform(NSSelectorFromString("openGitFile:"), with: url)
    }

    private func changeMenu(_ row: Int) -> NSMenu? {
        guard let repo, rows.indices.contains(row), let entry = rows[row].change else { return nil }
        let group = rows[row].group
        let file = repo.localFile(.init(status: entry.code, path: entry.path))
        let menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ id: String, _ title: String, _ enabled: Bool = true) {
            let item = menu.addItem(withTitle: title, action: #selector(runChangeAction(_:)), keyEquivalent: "")
            item.target = self
            item.identifier = .init(id)
            item.representedObject = (repo.directory, group, entry)
            item.isEnabled = enabled
        }
        add("open", t("Open File", "打开文件"), file != nil)
        add("diff", t("Open Changes", "打开更改"))
        menu.addItem(.separator())
        if group != .conflicts {
            add("stage", group == .staged ? t("Unstage Changes", "取消暂存") : t("Stage Changes", "暂存更改"), !busy)
            add("discard", t("Discard Changes…", "放弃更改…"), !busy && group == .changes && (file != nil || entry.code == "D"))
            menu.addItem(.separator())
        }
        add("history", t("Show Git History", "显示 Git 历史"), file != nil)
        add("reveal", t("Reveal in Finder", "在访达中显示"), file != nil)
        add("copy", t("Copy File Path", "复制文件路径"))
        return menu
    }

    @objc private func runChangeAction(_ item: NSMenuItem) {
        guard let (root, group, entry) = item.representedObject as? (URL, ChangeGroup, GitStatus.Entry),
              let repo, repo.directory == root,
              let row = rows.firstIndex(where: { $0.group == group && $0.change == entry }) else { return }
        let file = repo.localFile(.init(status: entry.code, path: entry.path))
        switch item.identifier?.rawValue {
        case "open": openFile(row)
        case "diff": preview(row, pin: false)
        case "stage": stage(group, entry)
        case "discard": if group == .changes { discard(entry, in: repo) }
        case "history": if let file { _ = host?.perform(NSSelectorFromString("showGitHistory:"), with: file) }
        case "reveal": if let file { NSWorkspace.shared.activateFileViewerSelecting([file]) }
        case "copy":
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(root.appendingPathComponent(entry.path).path, forType: .string)
        default: break
        }
    }

    private func discard(_ entry: GitStatus.Entry, in repo: GitHistory) {
        guard !busy, !confirming, saved([entry], in: repo) else { return }
        let reviewed = state
        do {
            let stamp = try repo.discardStamp(entry)
            let alert = NSAlert()
            alert.alertStyle = .warning
            let trash = entry.code == "U"
            alert.messageText = trash ? t("Move this file to Trash?", "将此文件移到废纸篓？") :
                t("Discard unstaged changes?", "放弃未暂存的更改？")
            alert.informativeText = entry.path + (trash ? "" : "\n\n" +
                t("Restore the staged version. This cannot be undone.", "将恢复为暂存区版本。此操作无法撤销。"))
            alert.addButton(withTitle: t("Cancel", "取消"))
            alert.addButton(withTitle: trash ? t("Move to Trash", "移到废纸篓") : t("Discard", "放弃")).hasDestructiveAction = true
            confirming = true
            let answer = alert.runModal()
            confirming = false
            guard answer == .alertSecondButtonReturn, saved([entry], in: repo) else { return }
            write {
                try repo.discard(entry, stamp: stamp, reviewed: reviewed)
                return nil
            }
        } catch { tell(error.localizedDescription, error: true) }
    }

    private func saved(_ entries: [GitStatus.Entry], in repo: GitHistory) -> Bool {
        let paths = entries.map { repo.directory.appendingPathComponent($0.path, isDirectory: false) }
        let check = NSSelectorFromString("canCommitGitFiles:")
        guard let allowed = host?.perform(check, with: paths)?.takeUnretainedValue() as? NSNumber, allowed.boolValue else {
            tell(t("Save the selected files in all windows first.", "请先在所有窗口中保存选中的文件。"), error: true)
            return false
        }
        return true
    }

    @objc private func stage(_ sender: NSButton) {
        guard rows.indices.contains(sender.tag) else { return }
        let (group, change) = rows[sender.tag]
        stage(group, change)
    }

    private func stage(_ group: ChangeGroup, _ change: GitStatus.Entry?) {
        guard !busy, !confirming, let repo else { return }
        let entries = change.map { [$0] } ?? group.entries(state)
        let add = group == .changes
        guard group != .conflicts, !add || saved(entries, in: repo) else { return }
        let reviewed = state
        write {
            try repo.setStaged(add, entries: entries, reviewed: reviewed)
            return nil
        }
    }

    // Run preparatory Git queries off the UI thread. A user can switch
    // projects or close the sidebar while the query is pending.
    private func prepare<T>(_ read: @escaping () throws -> T, then apply: @escaping (T) -> Void) {
        let origin = source
        loading = true
        updateButtons()
        queue.async { [weak self] in
            let result = Result { try read() }
            DispatchQueue.main.async {
                guard let self else { return }
                self.loading = false
                self.updateButtons()
                if self.pending || self.source != origin {
                    self.pending = false
                    self.reload()
                    return
                }
                guard self.window != nil, !self.isHiddenOrHasHiddenAncestor else { return }
                switch result {
                case .success(let value): apply(value)
                case .failure(let error): self.tell(error.localizedDescription, error: true)
                }
            }
        }
    }

    private func mayChangeWorktree(_ repo: GitHistory) -> Bool {
        let check = NSSelectorFromString("canUpdateGitWorktree:")
        guard let ok = host?.perform(check, with: repo.directory)?.takeUnretainedValue() as? NSNumber, ok.boolValue else {
            tell(t("Save open edits in this repository first.", "请先保存此仓库中打开的文件。"), error: true)
            return false
        }
        return true
    }

    @objc private func chooseBranch() {
        guard !busy, let repo else { return }
        let reviewed = state
        prepare({ try repo.branches() }) { [weak self] branches in
            guard let self else { return }
            let menu = NSPopover()
            menu.behavior = .transient
            menu.animates = false
            menu.contentViewController = BranchPicker(branches, current: reviewed.detached ? nil : reviewed.branch,
                                                       chinese: self.chinese) { [weak self, weak menu] selection in
                menu?.close()
                guard let self, self.repo?.directory == repo.directory, !self.busy,
                      !(selection.kind == .local && !reviewed.detached && selection.name == reviewed.branch),
                      self.mayChangeWorktree(repo) else { return }
                self.write(worktree: true) {
                    try repo.switchBranch(selection, reviewed: reviewed)
                    return Receipt(text: repo.t("Switched to ", "已切换至 ") + selection.name)
                }
            }
            self.branchMenu = menu
            menu.show(relativeTo: self.branch.bounds, of: self.branch, preferredEdge: .maxY)
        }
    }

    @objc private func chooseCommit() {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let local = menu.addItem(withTitle: t("Commit", "提交"), action: #selector(commitSelection), keyEquivalent: "")
        local.target = self
        local.isEnabled = commit.isEnabled
        let send = menu.addItem(withTitle: t("Commit & Push…", "提交并推送…"), action: #selector(commitAndPush), keyEquivalent: "")
        send.target = self
        send.isEnabled = commit.isEnabled && !state.detached
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: commitMenu.bounds.minY), in: commitMenu)
    }

    @objc private func commitAndPush() { performSync(.commitAndPush) }

    @objc private func sync(_ sender: NSButton) {
        performSync(sender === fetch ? .fetch : sender === pull ? .pull : .push)
    }

    private func performSync(_ operation: GitOperation) {
        guard let repo, !busy, !confirming else { return }
        let reviewed = state
        prepare({ try repo.target(for: operation, reviewed: reviewed) }) { [weak self] target in
            guard let self else { return }
            let text = self.draft
            if operation == .pull && !self.mayChangeWorktree(repo) { return }
            if operation == .commitAndPush && (!self.commit.isEnabled || !self.saved(reviewed.staged, in: repo)) { return }
            let label: String
            let detail: String
            switch operation {
            case .fetch:
                label = repo.t("Fetch", "获取")
                detail = ""
            case .pull:
                label = repo.t("Pull", "拉取")
                detail = target.label + " → " + reviewed.branch + "\n" + repo.t("Fast-forward only.", "仅允许快进更新。")
            case .push, .commitAndPush:
                label = operation == .commitAndPush ? repo.t("Commit & Push", "提交并推送") :
                    (target.publish ? repo.t("Publish Branch", "发布分支") : repo.t("Push", "推送"))
                let summary = operation == .commitAndPush ?
                    repo.t("Commit \(reviewed.staged.count) staged changes locally first.",
                           "先在本地提交 \(reviewed.staged.count) 项暂存更改。") + "\n\n" + String(text.prefix(250)) + "\n\n" : ""
                detail = summary + reviewed.branch + " → " + target.label + "\n" +
                    repo.t("Push all outgoing commits on this branch.", "推送该分支所有尚未上传的提交。")
            }
            if operation != .fetch {
                let alert = NSAlert()
                alert.messageText = label + " · " + repo.directory.lastPathComponent
                alert.informativeText = detail
                alert.addButton(withTitle: label)
                alert.addButton(withTitle: repo.t("Cancel", "取消"))
                self.confirming = true
                let answer = alert.runModal()
                self.confirming = false
                guard answer == .alertFirstButtonReturn else { return }
            }
            self.write(worktree: operation == .pull, progress: label + "…") {
                switch operation {
                case .fetch:
                    try repo.fetch(target, reviewed: reviewed)
                    return Receipt(text: repo.t("Fetched ", "已获取 ") + target.remote)
                case .pull:
                    try repo.pull(target, reviewed: reviewed)
                    return Receipt(text: repo.t("Up to date with ", "已同步至 ") + target.label)
                case .push:
                    try repo.push(target, reviewed: reviewed)
                    return Receipt(text: repo.t("Pushed to ", "已推送至 ") + target.label)
                case .commitAndPush:
                    let outcome = try repo.commitAndPush(text, target: target, reviewed: reviewed)
                    if let failure = outcome.failure {
                        return Receipt(text: repo.t("Committed \(outcome.hash) locally. Push failed. ",
                                                    "已在本地提交 \(outcome.hash)，推送失败。") + failure,
                                       error: true, committed: true)
                    }
                    return Receipt(text: repo.t("Pushed \(outcome.hash) to ", "已推送 \(outcome.hash) 至 ") + target.label,
                                   committed: true)
                }
            }
        }
    }

    @objc private func commitSelection() {
        guard let repo, commit.isEnabled, !confirming, !busy, saved(state.staged, in: repo) else { return }
        let reviewed = state
        let text = draft
        let count = state.staged.count
        let alert = NSAlert()
        alert.messageText = t("Commit \(count) staged changes to \(state.branch)?", "将 \(count) 项暂存更改提交到 \(state.branch)？")
        alert.informativeText = repo.directory.path + "\n\n" + String(text.prefix(250)) + "\n\n" +
            t("Only staged versions will be committed locally. Git may run repository hooks.",
              "仅在本地提交暂存版本。Git 可能执行仓库的钩子脚本。")
        alert.addButton(withTitle: t("Commit", "提交"))
        alert.addButton(withTitle: t("Cancel", "取消"))
        confirming = true
        let answer = alert.runModal()
        confirming = false
        guard answer == .alertFirstButtonReturn else { return }
        write {
            let hash = try repo.commitStaged(text, reviewed: reviewed)
            return Receipt(text: repo.t("Committed \(hash) locally", "已在本地提交 \(hash)"), committed: true)
        }
    }

    private struct Receipt {
        let text: String
        var error = false
        var committed = false
    }

    private func write(worktree: Bool = false, progress: String? = nil, _ action: @escaping () throws -> Receipt?) {
        let root = repo?.directory
        writing = true
        let origin = source
        updateButtons()
        tell(progress ?? t("Updating…", "正在更新…"))
        queue.async { [weak self] in
            let result = Result { try action() }
            DispatchQueue.main.async {
                guard let self else { return }
                self.writing = false
                if worktree, let root, case .success = result {
                    _ = self.host?.perform(NSSelectorFromString("gitWorktreeDidChange:"), with: root)
                }
                self.pending = false
                if self.source == origin {
                    switch result {
                    case .success(let receipt):
                        if let receipt {
                            if receipt.committed { self.message.reset() }
                            self.notice = (receipt.text, receipt.error)
                        }
                    case .failure(let error): self.notice = (error.localizedDescription, true)
                    }
                }
                self.reload()
            }
        }
    }
}

extension GitHistoryPanel {
    @objc(gutterBase:) static func gutterBase(_ url: URL) -> NSString? {
        guard let repo = try? GitHistory(file: url, chinese: false),
              let text = try? repo.gutterBase() else { return nil }
        return text as NSString
    }
}
