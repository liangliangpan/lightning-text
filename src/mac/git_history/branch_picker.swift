import AppKit

/// Loaded only while the branch popover is open.
final class BranchPicker: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    private let search = NSSearchField()
    private let table = NSTableView()
    private let create = NSButton()
    private let empty = NSTextField(wrappingLabelWithString: "")
    private let branches: [GitBranch]
    private let current: String?
    private let chinese: Bool
    private var matches = [GitBranch]()
    private let choose: (GitBranch) -> Void
    private var query: String { search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }

    init(_ branches: [GitBranch], current: String?, chinese: Bool, choose: @escaping (GitBranch) -> Void) {
        self.branches = branches
        self.current = current
        self.chinese = chinese
        self.choose = choose
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let height = CGFloat(min(9, max(3, branches.count))) * 28
        view = NSView(frame: NSRect(x: 0, y: 0, width: 292, height: height + 90))
        search.frame = NSRect(x: 10, y: height + 53, width: 272, height: 25)
        search.placeholderString = chinese ? "搜索或输入新分支名称" : "Search or name a new branch"
        search.delegate = self
        search.identifier = .init("git.branchSearch")
        view.addSubview(search)
        let scroll = NSScrollView(frame: NSRect(x: 6, y: 44, width: 280, height: height))
        let column = NSTableColumn(identifier: .init("name"))
        column.width = 266
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = .clear
        table.rowHeight = 28
        table.intercellSpacing = .zero
        table.delegate = self
        table.dataSource = self
        table.target = self
        table.action = #selector(selectBranch)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = table
        view.addSubview(scroll)
        empty.frame = NSRect(x: 18, y: 25 + height / 2, width: 256, height: 40)
        empty.alignment = .center
        empty.textColor = .secondaryLabelColor
        empty.stringValue = (chinese ? "从以下分支创建新分支" : "Create a new branch from") + "\n" + (current ?? "HEAD")
        empty.maximumNumberOfLines = 2
        view.addSubview(empty)
        create.frame = NSRect(x: 5, y: 4, width: 282, height: 32)
        create.identifier = .init("git.createBranch")
        create.bezelStyle = .rounded
        create.image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)
        create.imagePosition = .imageLeading
        create.title = chinese ? "创建并切换分支" : "Create and Switch"
        create.target = self
        create.action = #selector(createBranch)
        view.addSubview(create)
        filter()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(search)
    }

    private func filter() {
        let text = query
        matches = text.isEmpty ? branches : branches.filter { $0.name.localizedCaseInsensitiveContains(text) }
        create.isEnabled = !text.isEmpty && !matches.contains { $0.kind == .local && $0.name == text }
        empty.isHidden = !matches.isEmpty
        table.reloadData()
        if !matches.isEmpty {
            let selected = matches.firstIndex { $0.name == (text.isEmpty ? current : text) } ?? 0
            table.selectRowIndexes(IndexSet(integer: selected), byExtendingSelection: false)
            table.scrollRowToVisible(selected)
        }
    }

    func controlTextDidChange(_ obj: Notification) { filter() }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        switch command {
        case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.moveDown(_:)):
            guard !matches.isEmpty else { return true }
            let delta = command == #selector(NSResponder.moveUp(_:)) ? -1 : 1
            let next = min(matches.count - 1, max(0, table.selectedRow + delta))
            table.selectRowIndexes(IndexSet(integer: next), byExtendingSelection: false)
            table.scrollRowToVisible(next)
        case #selector(NSResponder.insertNewline(_:)):
            if matches.isEmpty { createBranch() } else { selectBranch() }
        default: return false
        }
        return true
    }

    @objc private func createBranch() {
        guard create.isEnabled else { return }
        choose(GitBranch(name: query, kind: .create))
    }

    @objc private func selectBranch() {
        guard matches.indices.contains(table.selectedRow) else { return }
        choose(matches[table.selectedRow])
    }

    func numberOfRows(in tableView: NSTableView) -> Int { matches.count }
    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let branch = matches[row]
        let selected = branch.kind == .local && branch.name == current
        let cell = NSTableCellView()
        let icon = NSImageView(frame: NSRect(x: 6, y: 5, width: 17, height: 17))
        let symbol = selected ? "checkmark" : branch.kind == .remote ? "cloud" : "arrow.triangle.branch"
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        icon.contentTintColor = selected ? .controlAccentColor : .secondaryLabelColor
        let text = NSTextField(labelWithString: branch.name)
        text.frame = NSRect(x: 30, y: 5, width: 229, height: 18)
        text.font = .systemFont(ofSize: 13, weight: selected ? .semibold : .regular)
        text.lineBreakMode = .byTruncatingMiddle
        cell.toolTip = branch.name
        cell.textField = text
        cell.imageView = icon
        cell.addSubview(icon)
        cell.addSubview(text)
        return cell
    }
}
