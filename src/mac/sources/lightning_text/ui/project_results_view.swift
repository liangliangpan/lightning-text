import AppKit

private final class ResultCell: NSTableCellView {
    let prefix = NSTextField(labelWithString: "")
    let text = NSTextField(labelWithString: "")
    let count = NSTextField(labelWithString: "")
    let replace = NSButton()
    private var canReplace = false
    private var hovering = false
    private func updateAction() {
        replace.isHidden = !(canReplace && hovering)
        needsLayout = true
    }

    override func mouseEntered(with event: NSEvent) { hovering = true; updateAction() }
    override func mouseExited(with event: NSEvent) { hovering = false; updateAction() }
    override func prepareForReuse() {
        super.prepareForReuse()
        hovering = false
        replaceAction = nil
    }
    private var group = false
    var replaceAction: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        for view in [prefix, text, count, replace] { addSubview(view) }
        replace.title = ""
        replace.bezelStyle = .inline
        replace.controlSize = .small
        replace.isBordered = true
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
        replace.refusesFirstResponder = true
        replace.target = self
        replace.action = #selector(performReplacement)
        prefix.alignment = .right
        count.alignment = .center
        text.usesSingleLineMode = true
    }

    required init?(coder: NSCoder) { fatalError() }
    @objc private func performReplacement() { replaceAction?() }

    override func layout() {
        super.layout()
        let height = bounds.height
        let w = bounds.width
        let left: CGFloat = group ? 18 : max(35, prefix.intrinsicContentSize.width + 5)
        let right = w - 4 - (replace.isHidden ? 0 : replace.intrinsicContentSize.width + 4)
        let badge = group ? max(20, count.intrinsicContentSize.width + 6) : 0
        func place(_ field: NSTextField, _ x: CGFloat, _ width: CGFloat) {
            let h = ceil(field.intrinsicContentSize.height)
            field.frame = NSRect(x: x, y: floor((height - h) / 2), width: max(width, 1), height: h)
        }
        place(prefix, 0, left)
        place(text, left + 5, right - left - badge - 7)
        place(count, right - badge, badge)
        let button = replace.intrinsicContentSize
        replace.frame = NSRect(x: right + 4, y: floor((height - button.height) / 2), width: button.width, height: button.height)
    }

    func configure(hit: ProjectSearchHit, total: Int?, collapsed: Bool, canReplace: Bool) {
        let theme = Theme.shared
        let muted = theme.chromeColor("sidebarMutedForeground")
        prefix.textColor = muted
        count.textColor = muted
        prefix.font = .monospacedDigitSystemFont(ofSize: theme.uiFontSmall.pointSize, weight: .regular)
        count.font = prefix.font
        group = total != nil
        count.isHidden = !group
        self.canReplace = canReplace
        replace.title = group ? T("Replace in File", "文件内替换") : L("Replace")
        updateAction()
        replace.toolTip = group ? T("Replace in this file", "替换此文件中的匹配项") : T("Replace this match", "替换此处")
        replace.setAccessibilityLabel(replace.toolTip)
        if let total {
            prefix.stringValue = collapsed ? "▸" : "▾"
            count.stringValue = String(total)
            let name = hit.source.url?.lastPathComponent ?? hit.source.title
            let title = NSMutableAttributedString(string: name, attributes: [
                .font: NSFont.systemFont(ofSize: theme.uiFont.pointSize, weight: .semibold),
                .foregroundColor: theme.chromeColor("sidebarHeading")
            ])
            let path = (hit.source.title as NSString).deletingLastPathComponent
            if hit.source.url != nil && !path.isEmpty {
                title.append(NSAttributedString(string: "  " + path, attributes: [
                    .font: theme.uiFontSmall, .foregroundColor: muted
                ]))
            }
            text.attributedStringValue = title
            toolTip = hit.source.url?.path ?? hit.source.title
        } else {
            prefix.stringValue = String(hit.line)
            // Keep the match visible even when a long line would truncate the preview.
            let line = hit.preview as NSString
            let location = min(80, hit.column - 1, line.length)
            let start = max(0, location - 10)
            let value = line.substring(from: start).replacingOccurrences(of: "\t", with: " ")
            let preview = NSMutableAttributedString(string: value, attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: theme.uiFontSmall.pointSize, weight: .regular),
                .foregroundColor: theme.chromeColor("sidebarForeground")
            ])
            let offset = location - start
            let length = min(hit.range.length, max(0, preview.length - offset))
            if length > 0 {
                preview.addAttributes([.backgroundColor: theme.color("findMatchBackground"),
                                       .foregroundColor: theme.color("findHighlightForeground")],
                                      range: NSRange(location: offset, length: length))
            } else if offset <= preview.length {
                preview.insert(NSAttributedString(string: "│", attributes: [.foregroundColor: theme.chromeColor("accent")]), at: offset)
            }
            text.attributedStringValue = preview
            toolTip = "\(hit.source.title)  ·  \(hit.line):\(hit.column)\n\(hit.preview)"
        }
        text.lineBreakMode = .byTruncatingTail
        needsLayout = true
    }
}

private final class SearchResultsTable: NSTableView {
    var activate: ((Int) -> Void)?
    var rowMenu: ((Int) -> NSMenu?)?
    override func menu(for event: NSEvent) -> NSMenu? {
        rowMenu?(row(at: convert(event.locationInWindow, from: nil)))
    }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76 { activate?(selectedRow) }
        else { super.keyDown(with: event) }
    }
}

/// Keep the original search order for F4, even when some groups are folded.
/// Only visible rows allocate AppKit cells.
final class ProjectResultsView: NSScrollView, NSTableViewDataSource, NSTableViewDelegate {
    private let table = SearchResultsTable()
    private let column = NSTableColumn(identifier: .init("match"))
    private var hits: [ProjectSearchHit] = []
    private var groups: [Range<Int>] = []
    private var collapsed = Set<String>()
    private(set) var currentHit: Int?
    private enum Row { case group(Range<Int>), hit(Int) }
    private var rows: [Row] = []
    var onOpen: ((ProjectSearchHit) -> Void)?
    var onReplace: ((ProjectSearchHit, Bool) -> Void)?
    var groupCount: Int { groups.count }
    var rowCount: Int { rows.count }
    private var canReplace = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        table.headerView = nil
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.intercellSpacing = .zero
        table.style = .plain
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked)
        table.doubleAction = #selector(openMatch)
        table.activate = { [weak self] row in self?.activate(row: row) }
        table.rowMenu = { [weak self] row in self?.menuForRow(row) }
        table.selectionHighlightStyle = .regular
        documentView = table
        hasVerticalScroller = true
        autohidesScrollers = true
        drawsBackground = false
        applySettings()
    }
    required init?(coder: NSCoder) { fatalError() }

    func applySettings() {
        table.backgroundColor = Theme.shared.chromeColor("sidebarBackground")
        table.rowHeight = max(24, Theme.shared.uiLineHeight + 7)
        table.reloadData()
    }

    override func layout() {
        super.layout()
        if column.width != contentSize.width { column.width = max(1, contentSize.width) }
    }

    func update(_ result: ProjectSearchResult) {
        hits = result.hits
        canReplace = !result.readOnly
        currentHit = nil
        groups.removeAll()
        collapsed.removeAll()
        var start = 0
        while start < hits.count {
            var end = start + 1
            while end < hits.count && hits[end].source.id == hits[start].source.id { end += 1 }
            groups.append(start..<end)
            start = end
        }
        rebuildRows()
        if !rows.isEmpty { table.scrollRowToVisible(0) }
    }

    private func rebuildRows() {
        rows.removeAll(keepingCapacity: true)
        for group in groups {
            rows.append(.group(group))
            if !collapsed.contains(hits[group.lowerBound].source.id) {
                for i in group { rows.append(.hit(i)) }
            }
        }
        table.deselectAll(nil)
        table.reloadData()
    }

    @objc private func openMatch() {
        let row = table.clickedRow
        guard rows.indices.contains(row), case .hit = rows[row] else { return }
        activate(row: row)
    }
    @objc private func clicked() { activate(row: table.clickedRow) }
    func activate(row: Int) {
        guard rows.indices.contains(row) else { return }
        switch rows[row] {
        case .group(let range):
            let id = hits[range.lowerBound].source.id
            if !collapsed.insert(id).inserted { collapsed.remove(id) }
            rebuildRows()
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        case .hit(let index):
            currentHit = index
            onOpen?(hits[index])
        }
    }

    func move(forward: Bool) {
        guard !hits.isEmpty else { return }
        let next = currentHit.map { ($0 + (forward ? 1 : hits.count - 1)) % hits.count } ?? (forward ? 0 : hits.count - 1)
        if collapsed.remove(hits[next].source.id) != nil { rebuildRows() }
        guard let index = rows.firstIndex(where: {
            if case .hit(let i) = $0 { return i == next }
            return false
        }) else { return }
        table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        table.scrollRowToVisible(index)
        activate(row: index)
    }

    func menuForRow(_ index: Int) -> NSMenu? {
        guard canReplace, rows.indices.contains(index) else { return nil }
        let menu = NSMenu()
        let title: String
        switch rows[index] {
        case .group: title = T("Replace in this file", "替换此文件中的匹配项")
        case .hit: title = T("Replace this match", "替换此处")
        }
        let item = menu.addItem(withTitle: title, action: #selector(replaceItem(_:)), keyEquivalent: "")
        item.target = self
        item.tag = index
        return menu
    }
    @objc private func replaceItem(_ sender: NSMenuItem) { replace(row: sender.tag) }

    func replace(row: Int) {
        guard canReplace, rows.indices.contains(row) else { return }
        switch rows[row] {
        case .group(let range): onReplace?(hits[range.lowerBound], true)
        case .hit(let i): onReplace?(hits[i], false)
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row) else { return nil }
        let id = NSUserInterfaceItemIdentifier("searchCell")
        let cell = tableView.makeView(withIdentifier: id, owner: self) as? ResultCell ?? ResultCell()
        cell.identifier = id
        switch rows[row] {
        case .group(let range):
            let first = hits[range.lowerBound]
            cell.configure(hit: first, total: range.count, collapsed: collapsed.contains(first.source.id), canReplace: canReplace)
        case .hit(let index):
            cell.configure(hit: hits[index], total: nil, collapsed: false, canReplace: canReplace)
        }
        cell.replaceAction = { [weak self, weak cell] in
            guard let self, let cell else { return }
            self.replace(row: self.table.row(for: cell))
        }
        return cell
    }
}
