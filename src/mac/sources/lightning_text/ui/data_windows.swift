import AppKit

/// Native, document-scoped tools. Closing a window releases its snapshot.
class DataWindow: NSWindowController, NSWindowDelegate {
    let bar = NSStackView()
    let scroll = NSScrollView()
    let status = NSTextField(labelWithString: "")
    var onClose: (() -> Void)?
    let font = NSFont.monospacedSystemFont(ofSize: SettingsStore.shared.settings.uiFontSize, weight: .regular)

    init(title: String, table: NSTableView, owner: NSWindow?) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 830, height: 520),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: true)
        super.init(window: window)
        window.title = title
        window.delegate = self
        window.appearance = owner?.appearance
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 640, height: 300)
        let content = window.contentView!
        bar.spacing = 8
        bar.orientation = .horizontal
        bar.alignment = .centerY
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingMiddle
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        scroll.hasHorizontalScroller = true
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = table
        table.usesAlternatingRowBackgroundColors = true
        table.style = .fullWidth
        table.rowHeight = ceil(font.pointSize) + 11
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.allowsColumnReordering = false
        for v in [bar, scroll, status] as [NSView] {
            content.addSubview(v)
            v.translatesAutoresizingMaskIntoConstraints = false
        }
        NSLayoutConstraint.activate([
            bar.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
            bar.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
            bar.topAnchor.constraint(equalTo: content.topAnchor, constant: 11),
            scroll.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 11),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            status.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 7),
            status.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -8),
            status.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
            status.trailingAnchor.constraint(equalTo: bar.trailingAnchor)
        ])
        window.center()
    }
    required init?(coder: NSCoder) { fatalError() }
    func windowWillClose(_ notification: Notification) {
        onClose?()
        onClose = nil
    }
    @discardableResult func button(_ title: String, _ action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.bezelStyle = .rounded
        button.setContentHuggingPriority(.required, for: .horizontal)
        bar.addArrangedSubview(button)
        return button
    }
    @discardableResult func column(_ table: NSTableView, _ id: String, _ title: String, _ width: CGFloat) -> NSTableColumn {
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
        col.title = title
        col.width = width
        col.minWidth = 54
        table.addTableColumn(col)
        return col
    }
    func label(_ table: NSTableView, _ string: String, secondary: Bool = false) -> NSTextField {
        let id = NSUserInterfaceItemIdentifier("label")
        let field = table.makeView(withIdentifier: id, owner: nil) as? NSTextField ?? NSTextField(labelWithString: "")
        field.identifier = id
        field.font = font
        field.textColor = secondary ? .secondaryLabelColor : .labelColor
        field.lineBreakMode = .byTruncatingTail
        field.stringValue = string
        return field
    }
}

final class TreeWindow: DataWindow, NSOutlineViewDataSource, NSOutlineViewDelegate, NSSearchFieldDelegate {
    let outline = NSOutlineView()
    let path = NSSearchField()
    let root: JSONNode
    private(set) var results: [JSONNode]
    private let clipboard: NSPasteboard
    private var search: DispatchWorkItem?
    private var serial = 0
    private var flatMatches = false

    init(title: String, root: JSONNode, clipboard: NSPasteboard, owner: NSWindow?) {
        self.root = root
        self.clipboard = clipboard
        results = [root]
        super.init(title: title, table: outline, owner: owner)
        path.placeholderString = "JSONPath    $.items[0]     $..id     $.items[*].name"
        path.delegate = self
        path.setContentHuggingPriority(.defaultLow, for: .horizontal)
        bar.addArrangedSubview(path)
        button(T("Copy JSON", "复制 JSON"), #selector(copyJSON))
        button(T("Copy Value", "复制值"), #selector(copyValue))
        button(T("Copy Path", "复制路径"), #selector(copyPath))
        outline.outlineTableColumn = column(outline, "key", T("Key / Index", "键 / 索引"), 315)
        column(outline, "value", T("Value", "值"), 490)
        outline.dataSource = self
        outline.delegate = self
        outline.target = self
        outline.doubleAction = #selector(copyValue)
        display([root])
        window?.initialFirstResponder = path
    }
    required init?(coder: NSCoder) { fatalError() }
    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        (item as? JSONNode)?.children.count ?? results.count
    }
    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        !flatMatches && !(item as! JSONNode).children.isEmpty
    }
    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        ((item as? JSONNode)?.children ?? results)[index]
    }
    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        let node = item as! JSONNode
        if tableColumn?.identifier.rawValue == "key" { return label(outline, flatMatches ? node.path : node.label) }
        return label(outline, node.summary, secondary: !node.children.isEmpty)
    }
    func outlineViewSelectionDidChange(_ notification: Notification) {
        status.stringValue = "\(results.count)  ·  " + (selected?.path ?? "")
    }
    var selected: JSONNode? { outline.selectedRow >= 0 ? outline.item(atRow: outline.selectedRow) as? JSONNode : nil }
    @objc func copyJSON() { copy(selected?.raw) }
    @objc func copyValue() { copy(selected?.value) }
    @objc func copyPath() { copy(selected?.path) }
    private func copy(_ text: String?) {
        guard let text else { NSSound.beep(); return }
        clipboard.clearContents()
        clipboard.setString(text, forType: .string)
        status.stringValue = T("Copied", "已复制") + "  ·  " + (selected?.path ?? "")
    }
    private func display(_ items: [JSONNode]) {
        flatMatches = items.count > 1 && path.stringValue.contains("..")
        results = items
        outline.reloadData()
        if !items.isEmpty {
            if items.count == 1 { outline.expandItem(items[0]) }
            outline.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            outline.scrollRowToVisible(0)
        }
        status.stringValue = "\(items.count)  ·  " + (items.first?.path ?? T("No results", "没有结果"))
    }
    func controlTextDidChange(_ obj: Notification) { runQuery() }
    func runQuery() {
        serial += 1
        search?.cancel()
        let input = path.stringValue, ticket = serial, root = root
        let task = DispatchWorkItem { [weak self] in
            let result = Result { try root.query(input) }
            DispatchQueue.main.async {
                guard let self, self.serial == ticket else { return }
                do { self.display(try result.get()) }
                catch { self.display([]); self.status.stringValue = error.localizedDescription }
            }
        }
        search = task
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now()+0.12, execute: task)
    }
}

final class CSVWindow: DataWindow, NSTableViewDelegate, NSTableViewDataSource {
    let table = NSTableView()
    private(set) var model: CSVTable
    var apply: ((String) -> Bool)?
    private var dirty = false
    private let clipboard: NSPasteboard
    private var rowHeights: [Int: CGFloat] = [:]
    init(title: String, model: CSVTable, clipboard: NSPasteboard, owner: NSWindow?) {
        self.clipboard = clipboard
        self.model = model
        super.init(title: title, table: table, owner: owner)
        button(T("+ Row", "+ 行"), #selector(addRow))
        button(T("+ Column", "+ 列"), #selector(addColumn))
        button(T("Remove Row", "删除行"), #selector(removeRow))
        bar.addArrangedSubview(NSView())
        button(T("Copy Table", "复制表格"), #selector(copyTable))
        button(T("Apply to Tab", "应用到标签"), #selector(commit)).keyEquivalent = "\r"
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.gridStyleMask = [.solidVerticalGridLineMask, .solidHorizontalGridLineMask]
        column(table, "row", "#", 60)
        for i in 0..<model.columnCount { column(table, "\(i)", "\(i+1)", 165) }
        table.dataSource = self
        table.delegate = self
        update(false)
    }
    required init?(coder: NSCoder) { fatalError() }
    func numberOfRows(in tableView: NSTableView) -> Int { model.rowCount }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let id = tableColumn?.identifier, let col = Int(id.rawValue) else { return label(table, "\(row+1)", secondary: true) }
        let field = table.makeView(withIdentifier: id, owner: nil) as? NSTextField ?? NSTextField(string: "")
        field.identifier = id
        field.tag = col
        field.delegate = self
        field.isBordered = false
        field.drawsBackground = false
        field.font = font
        field.isEditable = true
        field.lineBreakMode = .byClipping
        field.stringValue = model[row, col]
        field.toolTip = field.stringValue
        return field
    }
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        if let value = rowHeights[row] { return value }
        let lines = model.visibleLines(in: row)
        let height = tableView.rowHeight + CGFloat(lines-1) * ceil(font.pointSize * 1.4)
        if lines > 1 { rowHeights[row] = height }
        return height
    }
    @objc func copyTable() {
        window?.makeFirstResponder(nil)
        clipboard.clearContents()
        clipboard.setString(model.serialize(), forType: .string)
        status.stringValue = T("Table copied", "表格已复制")
    }
    private func update(_ changed: Bool) {
        dirty = changed
        window?.isDocumentEdited = dirty
        status.stringValue = "\(model.rowCount) × \(model.columnCount)   ·   " + T("Apply writes one undoable edit to the tab. Use ⌘S there to save.", "应用后可在原标签撤销，按 ⌘S 保存文件。")
    }
    @objc func addRow() {
        window?.makeFirstResponder(nil)
        model.appendRow()
        table.reloadData()
        table.scrollRowToVisible(model.rowCount-1)
        update(true)
    }
    @objc func addColumn() {
        window?.makeFirstResponder(nil)
        model.appendColumn()
        column(table, "\(model.columnCount-1)", "\(model.columnCount)", 165)
        table.reloadData()
        table.scrollColumnToVisible(model.columnCount)
        update(true)
    }
    @objc func removeRow() {
        window?.makeFirstResponder(nil)
        guard table.selectedRow >= 0 else { NSSound.beep(); return }
        rowHeights.removeAll()
        model.removeRow(table.selectedRow)
        table.reloadData()
        update(true)
    }
    @objc func commit() {
        window?.makeFirstResponder(nil)
        guard apply?(model.serialize()) == true else {
            status.stringValue = T("Source changed or closed. Copy your edits and reopen the table.", "原标签已更改或关闭，请复制更改后重新打开表格。")
            return
        }
        update(false)
        window?.close()
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        window?.makeFirstResponder(nil)
        guard dirty else { return true }
        let alert = NSAlert()
        alert.messageText = T("Discard unapplied table edits?", "放弃未应用的表格修改？")
        alert.addButton(withTitle: T("Cancel","取消"))
        alert.addButton(withTitle: T("Discard","放弃"))
        return alert.runModal() == .alertSecondButtonReturn
    }
}
extension CSVWindow: NSTextFieldDelegate {
    func controlTextDidEndEditing(_ obj: Notification) {
        guard let field = obj.object as? NSTextField else { return }
        let row = table.row(for: field)
        guard row >= 0, model[row,field.tag] != field.stringValue else { return }
        model[row,field.tag] = field.stringValue
        field.toolTip = field.stringValue
        rowHeights[row] = nil
        table.noteHeightOfRows(withIndexesChanged: IndexSet(integer: row))
        update(true)
    }
}
