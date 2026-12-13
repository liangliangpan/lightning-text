import AppKit

final class LogWindow: DataWindow, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    let table = NSTableView()
    let filter = NSSearchField()
    let regex = NSButton(checkboxWithTitle: ".*", target: nil, action: nil)
    let invert = NSButton(checkboxWithTitle: T("Exclude", "排除"), target: nil, action: nil)
    let follow = NSButton(checkboxWithTitle: T("Follow", "跟踪"), target: nil, action: nil)
    private(set) var rows: [LogChunk.Row] = []
    private var feed: LogFeed?
    private var serial = 0
    private let queue = OperationQueue()
    private let snapshot: GapBuffer
    private let url: URL?
    private weak var source: Document?
    private let clipboard: NSPasteboard
    var jump: ((Int) -> Void)?
    var followChanged: ((Bool) -> Void)?

    init(doc: Document, clipboard: NSPasteboard, owner: NSWindow?) {
        self.source = doc
        self.clipboard = clipboard
        snapshot = doc.buffer
        url = doc.url
        super.init(title: T("Filter Lines", "按行筛选") + " — " + doc.tabTitle, table: table, owner: owner)
        filter.placeholderString = T("Filter lines…", "筛选行…")
        filter.delegate = self
        filter.setContentHuggingPriority(.defaultLow, for: .horizontal)
        bar.addArrangedSubview(filter)
        regex.toolTip = T("Regular expression", "正则表达式")
        follow.isEnabled = url != nil && !doc.isDirty && doc.encoding == .utf8
        follow.toolTip = T("Watch a saved UTF-8 file on disk", "跟踪磁盘上已保存的 UTF-8 文件")
        for control in [regex, invert, follow] {
            control.target = self
            control.action = #selector(rebuild)
            bar.addArrangedSubview(control)
        }
        button(T("Copy Lines", "复制行"), #selector(copyLines))
        column(table, "line", T("Line", "行"), 90)
        column(table, "text", T("Content", "内容"), 710)
        table.allowsMultipleSelection = true
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(jumpToLine)
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        window?.initialFirstResponder = filter
        rebuild()
    }
    required init?(coder: NSCoder) { fatalError() }
    override func windowWillClose(_ notification: Notification) {
        queue.cancelAllOperations()
        serial += 1
        feed = nil
        followChanged?(false)
        super.windowWillClose(notification)
    }
    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let r = rows[row]
        if tableColumn?.identifier.rawValue == "line" { return label(table, "\(r.number)", secondary: true) }
        return label(table, String(r.text.prefix(8192)))
    }
    func controlTextDidChange(_ obj: Notification) { rebuild() }
    @objc func rebuild() {
        serial += 1
        let current = serial
        queue.cancelAllOperations()
        feed = nil
        let live = follow.state == .on && url != nil
        followChanged?(live)
        rows = []
        table.reloadData()
        status.stringValue = T("Filtering…", "正在筛选…")
        do {
            let rule = try LineFilter(filter.stringValue, regex: regex.state == .on, invert: invert.state == .on)
            if live, let url {
                feed = LogFeed(url: url, filter: rule) { [weak self] result in
                    guard let self, current == self.serial else { return }
                    do { self.accept(try result.get(), live: true) }
                    catch { self.status.stringValue = error.localizedDescription }
                }
                return
            }
            let snapshot = snapshot
            let op = BlockOperation()
            op.addExecutionBlock { [weak self, weak op] in
                var reader = LogReader(filter: rule)
                var i = 0
                while i < snapshot.count && op?.isCancelled == false {
                    var end = min(snapshot.count, i+262144)
                    if end < snapshot.count && (0xdc00...0xdfff).contains(snapshot.unit(at: end)) { end += 1 }
                    let chunk = reader.append(Data(snapshot.substring(i..<end).utf8), reset: i == 0)
                    DispatchQueue.main.async {
                        guard let self, self.serial == current else { return }
                        self.accept(chunk, live: false)
                    }
                    i = end
                }
            }
            queue.addOperation(op)
        } catch { status.stringValue = error.localizedDescription }
    }
    private func accept(_ chunk: LogChunk, live: Bool) {
        if chunk.from == 1 { rows.removeAll(keepingCapacity: true) }
        while let last = rows.last, last.number >= chunk.from { rows.removeLast() }
        rows.append(contentsOf: chunk.rows)
        table.reloadData()
        if live && !rows.isEmpty { table.scrollRowToVisible(rows.count-1) }
        let mode = live ? T("Following disk", "跟踪磁盘") : T("Tab snapshot", "标签快照")
        status.stringValue = "\(rows.count) / \(chunk.total)   ·   " + mode
    }
    @objc private func jumpToLine() {
        guard rows.indices.contains(table.clickedRow) else { return }
        jump?(rows[table.clickedRow].number)
    }
    @objc func copyLines() {
        let selection = table.selectedRowIndexes
        let lines = selection.isEmpty ? rows : selection.map { rows[$0] }
        clipboard.clearContents()
        clipboard.setString(lines.map(\.text).joined(separator: "\n"), forType: .string)
    }
}
