import AppKit

/// The sheet owns its controls and history only while it is presented.
final class SSHManager: NSPanel, NSTableViewDelegate, NSTableViewDataSource {
    private let store: SSHConnections
    private(set) var entries: [SSHConnection] = []
    let table = NSTableView()
    let host = NSTextField(), port = NSTextField(), path = NSTextField(), alias = NSTextField()
    let pin = NSButton(checkboxWithTitle: T("Pin to top", "置顶"), target: nil, action: nil)
    private let forget = NSButton()
    private let empty = NSTextField(wrappingLabelWithString:
        T("Your recent connections\nwill appear here.", "最近的连接将显示在这里。"))
    private let note = NSTextField(wrappingLabelWithString: "")
    var onConnect: ((SSHProfile, SSHConnection) -> Void)?

    init(store: SSHConnections = SSHConnections(), current: SSHConnection? = nil) {
        self.store = store
        super.init(contentRect: NSRect(x: 0, y: 0, width: 618, height: 344),
                   styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        title = T("SSH Connections", "SSH 连接管理")
        titlebarAppearsTransparent = true
        titleVisibility = .hidden
        isReleasedWhenClosed = false
        guard let view = contentView else { return }
        func caption(_ title: String, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, heading: Bool = false) {
            let label = NSTextField(labelWithString: title)
            label.font = .systemFont(ofSize: heading ? 14 : 12, weight: heading ? .semibold : .medium)
            label.textColor = heading ? .labelColor : .secondaryLabelColor
            label.frame = NSRect(x: x, y: y, width: w, height: 20)
            view.addSubview(label)
        }
        let rail = NSView(frame: NSRect(x: 0, y: 0, width: 226, height: 344))
        rail.wantsLayer = true
        rail.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.035).cgColor
        view.addSubview(rail)
        caption(T("Connections", "连接列表"), 18, 301, 184, heading: true)
        caption(T("SSH Folder", "SSH 远程文件夹"), 248, 301, 320, heading: true)

        table.headerView = nil
        table.rowHeight = 45
        table.style = .fullWidth
        table.selectionHighlightStyle = .regular
        table.intercellSpacing = NSSize(width: 0, height: 1)
        table.backgroundColor = .clear
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        let column = NSTableColumn(identifier: .init("connection"))
        column.width = 206
        table.addTableColumn(column)
        table.delegate = self
        table.dataSource = self
        table.target = self
        table.doubleAction = #selector(doubleClick)
        table.setAccessibilityLabel(T("SSH connections", "SSH 连接"))
        let scroll = NSScrollView(frame: NSRect(x: 10, y: 58, width: 206, height: 230))
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.documentView = table
        view.addSubview(scroll)
        empty.frame = NSRect(x: 18, y: 144, width: 190, height: 48)
        empty.alignment = .center
        empty.font = .systemFont(ofSize: 12)
        empty.textColor = .secondaryLabelColor
        view.addSubview(empty)
        func field(_ text: NSTextField, _ label: String, _ hint: String, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat) {
            caption(label, x - 1, y + 25, w)
            text.frame = NSRect(x: x, y: y, width: w, height: 24)
            text.placeholderString = hint
            text.setAccessibilityLabel(label)
            text.lineBreakMode = .byTruncatingMiddle
            text.cell?.usesSingleLineMode = true
            view.addSubview(text)
        }
        field(host, T("Host", "主机"), T("SSH alias or user@host", "SSH 别名或 user@host"), 250, 238, 242)
        field(port, T("Port", "端口"), T("Default", "默认"), 504, 238, 90)
        field(path, T("Remote folder", "远程目录"), "~", 250, 178, 344)
        field(alias, T("Name", "连接名称"), T("Optional", "可选"), 250, 118, 228)
        pin.frame = NSRect(x: 490, y: 117, width: 106, height: 24)
        view.addSubview(pin)
        note.frame = NSRect(x: 248, y: 62, width: 348, height: 42)
        note.font = .systemFont(ofSize: 11.5)
        view.addSubview(note)
        func button(_ title: String, _ action: Selector, _ x: CGFloat, _ w: CGFloat, _ key: String = "", _ b: NSButton = NSButton()) {
            b.title = title
            b.bezelStyle = .rounded
            b.target = self
            b.action = action
            b.frame = NSRect(x: x, y: 14, width: w, height: 32)
            b.keyEquivalent = key
            view.addSubview(b)
        }
        button(T("New", "新建"), #selector(create), 12, 87)
        button(T("Forget", "移除"), #selector(removeEntry), 116, 97, "", forget)
        button(L("Save"), #selector(saveEntry), 243, 83)
        button(L("Cancel"), #selector(dismissSheet), 410, 90, "\u{1b}")
        button(T("Connect", "连接"), #selector(connect), 498, 103, "\r")
        initialFirstResponder = host
        do {
            entries = try store.load()
            reload(current ?? entries.first)
        } catch { reload(current); fail(error) }
    }

    private var selected: SSHConnection? { entries.indices.contains(table.selectedRow) ? entries[table.selectedRow] : nil }
    private func reload(_ item: SSHConnection?) {
        table.reloadData()
        empty.isHidden = !entries.isEmpty
        if let item, let row = entries.firstIndex(where: { $0.matches(item) }) {
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            table.scrollRowToVisible(row)
            fill(entries[row])
        } else {
            table.deselectAll(nil)
            fill(item)
        }
    }
    private func fill(_ item: SSHConnection?) {
        host.stringValue = item?.host ?? ""
        port.stringValue = item?.port ?? ""
        path.stringValue = item?.path ?? ""
        alias.stringValue = item?.name ?? ""
        pin.state = item?.pinned == true ? .on : .off
        forget.isEnabled = selected != nil
        note.textColor = .secondaryLabelColor
        note.stringValue = T("Double-click to reconnect. Uses your SSH keys or agent.\nOnly connection details are saved on this Mac.",
                             "双击列表即可重连。使用 SSH 密钥或代理认证。\n仅在本机保存连接信息，不保存密码。")
    }
    private func fail(_ error: Error) {
        note.textColor = .systemRed
        note.stringValue = error.localizedDescription
    }
    private func values() throws -> (SSHProfile, SSHConnection) {
        let profile = try SSHProfile(host.stringValue.trimmingCharacters(in: .whitespaces),
                                     port: port.stringValue.trimmingCharacters(in: .whitespaces))
        return (profile, try SSHConnection(profile, path: path.stringValue, name: alias.stringValue, pinned: pin.state == .on))
    }

    @objc func create() {
        table.deselectAll(nil)
        fill(nil)
        makeFirstResponder(host)
    }
    @objc func saveEntry() {
        do {
            let (_, item) = try values()
            entries = try store.update(item)
            reload(item)
        } catch { fail(error) }
    }
    @objc func removeEntry() {
        guard let selected else { return }
        do {
            entries = try store.update(selected, remove: true)
            reload(entries.first)
        } catch { fail(error) }
    }
    @objc private func dismissSheet() { sheetParent?.endSheet(self) }
    @objc func connect() {
        do {
            let (profile, item) = try values()
            dismissSheet()
            onConnect?(profile, item)
        } catch { fail(error) }
    }
    @objc private func doubleClick() { reconnect(row: table.clickedRow) }
    func reconnect(row: Int) {
        guard entries.indices.contains(row) else { return }
        fill(entries[row])
        connect()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { entries.count }
    func tableViewSelectionDidChange(_ notification: Notification) { if let selected { fill(selected) } }
    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let item = entries[row]
        let width = column?.width ?? 206
        let cell = NSTableCellView(frame: NSRect(x: 0, y: 0, width: width, height: tableView.rowHeight))
        let name = NSTextField(labelWithString: item.title)
        name.font = .systemFont(ofSize: 12.5, weight: .medium)
        name.frame = NSRect(x: 9, y: 23, width: width - (item.pinned ? 42 : 18), height: 17)
        let folder = NSTextField(labelWithString: item.path)
        folder.font = .systemFont(ofSize: 11.5)
        folder.textColor = .secondaryLabelColor
        folder.frame = NSRect(x: 9, y: 5, width: width - 18, height: 16)
        for label in [name, folder] {
            label.lineBreakMode = .byTruncatingMiddle
            label.autoresizingMask = .width
            cell.addSubview(label)
        }
        cell.toolTip = item.label + " · " + item.path
        cell.textField = name
        if item.pinned {
            let image = NSImageView(frame: NSRect(x: width - 26, y: 24, width: 15, height: 15))
            image.image = NSImage(systemSymbolName: "pin.fill", accessibilityDescription: T("Pinned", "已置顶"))
            image.autoresizingMask = .minXMargin
            image.contentTintColor = .secondaryLabelColor
            cell.addSubview(image)
        }
        return cell
    }
}
