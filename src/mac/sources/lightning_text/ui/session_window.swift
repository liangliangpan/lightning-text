import AppKit

final class SessionWindow: DataWindow, NSTableViewDelegate, NSTableViewDataSource, NSSearchFieldDelegate {
    let search = NSSearchField()
    let table = NSTableView()
    let library: SessionLibrary
    private var items: [SessionLibrary.Item] = []
    var open: ((String) throws -> Void)?
    var changed: ((String,String?) -> Void)?

    init(title: String, library: SessionLibrary, owner: NSWindow?) {
        self.library = library
        super.init(title: title, table: table, owner: owner)
        search.placeholderString = T("Search by name…", "按名称查找…")
        search.delegate = self
        search.setContentHuggingPriority(.defaultLow, for: .horizontal)
        bar.addArrangedSubview(search)
        button(T("Rename", "重命名"), #selector(renameItem))
        button(T("Delete", "删除"), #selector(removeItem))
        button(T("Open", "打开"), #selector(openItem)).keyEquivalent = "\r"
        column(table, "name", T("Name","名称"), 470)
        column(table, "time", T("Last saved","上次保存"), 260)
        table.delegate = self
        table.dataSource = self
        table.doubleAction = #selector(openItem)
        table.target = self
        window?.initialFirstResponder = search
        reload()
    }
    required init?(coder: NSCoder) { fatalError() }
    static func nameDialog(title: String, value: String) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = T("Stored locally, including unsaved contents, without encryption.", "本地保存，包含未保存内容，未加密。")
        alert.addButton(withTitle: T("Save","保存"))
        alert.addButton(withTitle: T("Cancel","取消"))
        let field = NSTextField(string: value)
        field.frame = NSRect(x: 0, y: 0, width: 330, height: 26)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private func reload() {
        do {
            items = try library.items().filter { search.stringValue.isEmpty || $0.name.localizedCaseInsensitiveContains(search.stringValue) }
            table.reloadData()
            if !items.isEmpty { table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false) }
            status.stringValue = "\(items.count)   ·   " + (library.folder.path as NSString).abbreviatingWithTildeInPath
        } catch { status.stringValue = error.localizedDescription }
    }
    func controlTextDidChange(_ obj: Notification) { reload() }
    func numberOfRows(in tableView: NSTableView) -> Int { items.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let item = items[row]
        if tableColumn?.identifier.rawValue == "name" { return label(table, item.name) }
        return label(table, DateFormatter.localizedString(from: item.modified, dateStyle: .medium, timeStyle: .short), secondary: true)
    }
    private var selection: String? { items.indices.contains(table.selectedRow) ? items[table.selectedRow].name : nil }
    @objc private func openItem() {
        guard let name = selection else { return }
        do { try open?(name); window?.close() } catch { status.stringValue = error.localizedDescription }
    }
    @objc private func renameItem() {
        guard let name = selection, let next = Self.nameDialog(title: T("Rename","重命名"), value: name), name != next else { return }
        do { try library.rename(name, to: next); changed?(name,next); reload() }
        catch { status.stringValue = error.localizedDescription }
    }
    @objc private func removeItem() {
        guard let name = selection else { return }
        let alert = NSAlert()
        alert.messageText = T("Delete “\(name)” permanently?", "永久删除“\(name)”？")
        alert.addButton(withTitle: T("Cancel","取消"))
        alert.addButton(withTitle: T("Delete","删除")).hasDestructiveAction = true
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        do { try library.remove(name); changed?(name,nil); reload() }
        catch { status.stringValue = error.localizedDescription }
    }
}
