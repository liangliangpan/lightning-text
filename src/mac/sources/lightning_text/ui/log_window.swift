import AppKit

final class LogWindow: DataWindow, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    let table = NSTableView()
    let filter = NSSearchField()
    let regex = NSButton(checkboxWithTitle: ".*", target: nil, action: nil)
    let sensitive = NSButton(checkboxWithTitle: "Aa", target: nil, action: nil)
    let invert = NSButton(checkboxWithTitle: T("Exclude", "排除"), target: nil, action: nil)
    let follow = NSButton(checkboxWithTitle: T("Follow", "跟踪"), target: nil, action: nil)
    private(set) var rows: [LogChunk.Row] = []
    let autoScroll = NSButton(checkboxWithTitle: T("Auto-scroll", "自动滚动"), target: nil, action: nil)
    let rowField = NSTextField(string: "50000")
    let sizeField = NSTextField(string: "16")
    // While filtering, retain the bounded, unfiltered window so changing a
    // query never seeks back through the file or interrupts live collection.
    private var retained: [LogChunk.Row] = []
    private var rule: LineFilter?
    private var pendingFrom: Int?
    private var filtering = false
    private var revision = 0
    private var invalid = false
    private let limits = NSStackView()
    private var rowLimit = 50_000
    private var sizeLimit = 16
    private(set) var bytes = 0
    private(set) var evicted = 0
    private var total = 0
    private var feed: LogFeed? { didSet { oldValue?.cancel() } }
    var monitoring: Bool { follow.state == .on && feed != nil }
    func monitors(_ file: URL?) -> Bool { file != nil && file == url && monitoring }
    private var serial = 0
    private let queue = OperationQueue()
    private let snapshot: GapBuffer
    private let url: URL?
    private weak var source: Document?
    private let clipboard: NSPasteboard
    var jump: ((Int) -> Void)?
    var followChanged: ((Bool) -> Void)?

    init(doc: Document, clipboard: NSPasteboard, owner: NSWindow?, monitor: Bool = false) {
        self.source = doc
        self.clipboard = clipboard
        snapshot = doc.buffer
        url = doc.url
        super.init(title: (monitor ? T("Log Monitor", "日志监控") : T("Filter Lines", "按行筛选")) + " — " + doc.tabTitle, table: table, owner: owner)
        filter.placeholderString = T("Filter lines…", "筛选行…")
        filter.delegate = self
        filter.setContentHuggingPriority(.defaultLow, for: .horizontal)
        bar.addArrangedSubview(filter)
        regex.toolTip = T("Regular expression", "正则表达式")
        sensitive.toolTip = T("Match case", "区分大小写")
        filter.toolTip = T("Filter retained and incoming lines", "筛选保留的日志和新行")
        follow.isEnabled = url != nil && !doc.isDirty && doc.encoding == .utf8
        follow.toolTip = T("Watch a saved UTF-8 file on disk", "跟踪磁盘上已保存的 UTF-8 文件")
        for control in [sensitive, regex, invert, follow] {
            control.target = self
            control.action = #selector(rebuild)
            bar.addArrangedSubview(control)
        }
        follow.state = monitor && follow.isEnabled ? .on : .off
        autoScroll.state = .on
        autoScroll.target = self
        autoScroll.action = #selector(scrollChanged)
        autoScroll.toolTip = T("Pause scrolling without stopping collection", "暂停滚动时仍会接收新日志")
        let bottom = button("", #selector(latest))
        bottom.image = NSImage(systemSymbolName: "arrow.down.to.line", accessibilityDescription: T("Jump to latest", "跳至最新"))
        bottom.toolTip = T("Jump to latest and resume auto-scroll", "跳至最新并恢复自动滚动")
        button(T("Clear", "清空"), #selector(clearRows)).toolTip = T("Clear the list only", "只清空显示列表")
        button(T("Copy Lines", "复制行"), #selector(copyLines))
        let actions = bar.arrangedSubviews
        for view in actions { view.removeFromSuperview() }
        let tools = NSStackView(views: actions)
        tools.spacing = 8
        bar.orientation = .vertical
        bar.alignment = .leading
        bar.addArrangedSubview(tools)
        tools.widthAnchor.constraint(equalTo: bar.widthAnchor).isActive = true
        configureLimits()
        window?.minSize = NSSize(width: 776, height: 310)
        NotificationCenter.default.addObserver(self, selector: #selector(userScrolled),
                                               name: NSScrollView.didLiveScrollNotification, object: scroll)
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
        revision += 1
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
    private func configureLimits() {
        func label(_ title: String) -> NSTextField {
            let view = NSTextField(labelWithString: title)
            view.font = .systemFont(ofSize: 12)
            view.textColor = .secondaryLabelColor
            return view
        }
        for (field, title, width) in [(rowField, T("Maximum rows", "最大行数"), 88), (sizeField, T("Maximum MiB", "最大 MiB"), 60)] {
            field.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            field.alignment = .right
            field.bezelStyle = .roundedBezel
            field.widthAnchor.constraint(equalToConstant: CGFloat(width)).isActive = true
            field.setAccessibilityLabel(title)
            field.target = self
            field.action = #selector(applyLimits)
            field.delegate = self
        }
        rowField.toolTip = "1 – 1,000,000"
        sizeField.toolTip = "1 – 512 MiB"
        let reset = NSButton(title: T("Reset", "恢复默认"), target: self, action: #selector(resetLimits))
        reset.controlSize = .small
        reset.toolTip = T("50,000 rows or 16 MiB, whichever comes first", "默认 50,000 行或 16 MiB，先达到的限制生效")
        limits.spacing = 7
        for view in [label(T("Keep last", "保留最近")), rowField, label(T("rows or", "行或")), sizeField, label("MiB"), reset,
                     NSView(), autoScroll] as [NSView] { limits.addArrangedSubview(view) }
        bar.addArrangedSubview(limits)
        limits.widthAnchor.constraint(equalTo: bar.widthAnchor).isActive = true
    }

    @objc func resetLimits() {
        rowField.stringValue = "50000"
        sizeField.stringValue = "16"
        applyLimits()
    }
    @objc func applyLimits() {
        guard let count = Int(rowField.stringValue.replacingOccurrences(of: ",", with: "")),
              (1...1_000_000).contains(count), let mib = Int(sizeField.stringValue), (1...512).contains(mib) else {
            rowField.integerValue = rowLimit
            sizeField.integerValue = sizeLimit
            status.stringValue = T("Use 1–1,000,000 rows and 1–512 MiB.", "请输入 1 至 1,000,000 行和 1 至 512 MiB。")
            return
        }
        rowLimit = count
        sizeLimit = mib
        if monitoring { refreshRows(live: true, reset: false) }
    }
    func controlTextDidEndEditing(_ obj: Notification) {
        if let field = obj.object as? NSTextField, field === rowField || field === sizeField { applyLimits() }
    }
    func controlTextDidChange(_ obj: Notification) {
        if obj.object as? NSSearchField === filter { rebuild() }
    }
    @objc func rebuild() {
        let live = follow.state == .on && url != nil
        let matcher: LineFilter
        do {
            matcher = try LineFilter(filter.stringValue, regex: regex.state == .on,
                                     invert: invert.state == .on, sensitive: sensitive.state == .on)
            invalid = false
            filter.textColor = .labelColor
        } catch {
            invalid = true
            filter.textColor = .systemRed
            status.stringValue = T("Invalid regular expression. Keeping previous results.", "正则表达式无效，继续使用上次的筛选条件。")
            follow.state = feed != nil ? .on : .off
            return
        }
        revision += 1
        queue.cancelAllOperations()
        pendingFrom = nil
        filtering = false
        if live && feed != nil {
            if rule == nil { retained = rows }
            rule = matcher.query.isEmpty ? nil : matcher
            rows = []
            if rule == nil { rows = retained; retained = [] }
            refreshRows(live: true, reset: true)
            return
        }
        serial += 1
        let current = serial
        feed = nil
        retained = []
        rule = live && !matcher.query.isEmpty ? matcher : nil
        followChanged?(live)
        limits.isHidden = !live
        autoScroll.isEnabled = live
        rows = []
        total = 0
        bytes = 0
        evicted = 0
        table.reloadData()
        status.stringValue = T("Filtering…", "正在筛选…")
        if live, let url {
            feed = LogFeed(url: url) { [weak self] result in
                guard let self, current == self.serial else { return }
                do { self.accept(try result.get(), live: true) }
                catch { self.status.stringValue = error.localizedDescription }
            }
            return
        }
        let snapshot = snapshot
        let op = BlockOperation()
        op.addExecutionBlock { [weak self, weak op] in
            var reader = LogReader(filter: matcher)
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
    }
    @objc private func userScrolled() {
        if monitoring && scroll.documentVisibleRect.maxY < table.bounds.maxY - 2 { autoScroll.state = .off }
    }
    @objc private func scrollChanged() {
        if autoScroll.state == .on { latest() }
    }
    @objc func latest() {
        if monitoring { autoScroll.state = .on }
        if !rows.isEmpty { table.scrollRowToVisible(rows.count - 1) }
    }
    @objc func clearRows() {
        revision += 1
        filtering = false
        pendingFrom = nil
        retained = []
        rows = []
        bytes = 0
        evicted = 0
        table.reloadData()
        updateStatus(live: monitoring)
    }
    private func updateStatus(live: Bool) {
        guard !invalid else { return }
        let kept = rule == nil ? rows.count : retained.count
        let mode = live ? T("Following disk", "跟踪磁盘") : T("Tab snapshot", "标签快照")
        let count = live ? T("\(rows.count) matched  /  \(kept) retained  ·  \(total) read",
                             "匹配 \(rows.count)  /  保留 \(kept)  ·  已读 \(total) 行") : "\(rows.count) / \(total)"
        status.stringValue = count + "   ·   " + mode + (filtering ? T("   ·   Filtering…", "   ·   筛选中…") : "")
        status.toolTip = live ? T("Last \(rowLimit) lines or \(sizeLimit) MiB before filtering. Long lines show the first 256 KiB.",
                                   "筛选前保留最近 \(rowLimit) 行或 \(sizeLimit) MiB，超长行只显示前 256 KiB。") : nil
    }

    // Process just the changed suffix. At most one job and one dirty range
    // are outstanding even when input is faster than the filter.
    private func filterPending() {
        guard let rule, !filtering, let start = pendingFrom, let first = retained.first else { return }
        let suffix = retained.dropFirst(max(0, start - first.number))
        pendingFrom = nil
        filtering = true
        let version = revision
        let op = BlockOperation()
        op.addExecutionBlock { [weak self, weak op] in
            var matches: [LogChunk.Row] = []
            for row in suffix {
                guard op?.isCancelled == false else { return }
                if rule.accepts(row.text) { matches.append(row) }
            }
            DispatchQueue.main.async { [weak self, matches] in
                guard let self, version == self.revision else { return }
                self.filtering = false
                let floor = self.retained.first?.number ?? Int.max
                let ceiling = self.pendingFrom ?? Int.max
                self.rows.append(contentsOf: matches.lazy.filter { $0.number >= floor && $0.number < ceiling })
                self.table.reloadData()
                if self.autoScroll.state == .on { self.latest() }
                self.filterPending()
                self.updateStatus(live: true)
            }
        }
        queue.addOperation(op)
    }
    func accept(_ chunk: LogChunk, live: Bool) {
        total = chunk.total
        let reset = chunk.from == 1
        if reset {
            rows = []; retained = []; bytes = 0; evicted = 0
            if live {
                revision += 1
                queue.cancelAllOperations()
                pendingFrom = nil
                filtering = false
            }
        }
        func append(_ list: inout [LogChunk.Row]) {
            while let last = list.last, last.number >= chunk.from {
                if live { bytes -= last.text.utf8.count }
                list.removeLast()
            }
            list.append(contentsOf: chunk.rows)
        }
        if rule == nil { append(&rows) }
        else {
            append(&retained)
            while let last = rows.last, last.number >= chunk.from { rows.removeLast() }
            pendingFrom = min(pendingFrom ?? chunk.from, chunk.from)
        }
        if live { for row in chunk.rows { bytes += row.text.utf8.count } }
        refreshRows(live: live, reset: reset)
    }
    private func refreshRows(live: Bool, reset: Bool) {
        let origin = scroll.contentView.bounds.origin
        let selected = table.selectedRowIndexes
        var trim = 0
        if live {
            func prune(_ list: inout [LogChunk.Row]) -> Int {
                var n = 0
                while list.count - n > rowLimit || bytes > sizeLimit * 1024 * 1024 {
                    bytes -= list[n].text.utf8.count
                    n += 1
                }
                if n > 0 { list.removeFirst(n); evicted += n }
                return n
            }
            if rule == nil { trim = prune(&rows) }
            else {
                if prune(&retained) > 0 {
                    let floor = retained.first?.number ?? Int.max
                    trim = rows.prefix(while: { $0.number < floor }).count
                    rows.removeFirst(trim)
                }
                if reset { pendingFrom = retained.first?.number }
                filterPending()
            }
        }
        table.reloadData()
        if reset { table.deselectAll(nil) }
        else if trim > 0 {
            let kept = selected.compactMap { $0 >= trim && $0 - trim < rows.count ? $0 - trim : nil }
            table.selectRowIndexes(IndexSet(kept), byExtendingSelection: false)
            if autoScroll.state == .off {
                let step = table.rowHeight + table.intercellSpacing.height
                table.scroll(NSPoint(x: origin.x, y: max(0, origin.y - CGFloat(trim) * step)))
            }
        }
        if live && autoScroll.state == .on { latest() }
        updateStatus(live: live)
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
