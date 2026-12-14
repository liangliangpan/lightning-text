import AppKit

final class ShortcutPage: NSView, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    private let store: SettingsStore
    let filter = NSSearchField()
    let table = NSTableView()
    private let record = NSButton()
    private let clear = NSButton()
    private let reset = NSButton()
    private let resetAll = NSButton()
    private let hint = NSTextField(labelWithString: "")
    private var monitor: Any?
    private var commands: [ShortcutMenu.Entry] = []
    private var selected: ShortcutMenu.Entry? { commands.indices.contains(table.selectedRow) ? commands[table.selectedRow] : nil }

    init(store: SettingsStore) {
        self.store = store
        super.init(frame: .zero)
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        table.rowHeight = 26
        table.style = .fullWidth
        table.allowsColumnReordering = false
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        for (id, title, width) in [("command", T("Command", "命令"), 281), ("section", T("Menu", "菜单"), 140),
                                   ("keys", L("Keyboard Shortcuts"), 144)] {
            let column = NSTableColumn(identifier: .init(id))
            column.width = CGFloat(width)
            column.title = title
            table.addTableColumn(column)
        }
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(beginRecording)
        filter.placeholderString = T("Find a command or shortcut…", "查找命令或快捷键…")
        filter.delegate = self
        for (button, title, action) in [(record, T("Record…", "录制…"), #selector(beginRecording)),
                                        (clear, T("Remove", "移除"), #selector(removeBinding)),
                                        (reset, T("Reset", "还原"), #selector(restore)),
                                        (resetAll, T("Reset All Shortcuts", "还原所有快捷键"), #selector(restoreAll))] {
            button.title = title
            button.bezelStyle = .rounded
            button.target = self
            button.action = action
        }
        let actions = NSStackView(views: [record,clear,reset,NSView(),resetAll])
        hint.font = .systemFont(ofSize: 12)
        hint.lineBreakMode = .byTruncatingTail
        let list = NSStackView(views: [filter,scroll,actions,hint])
        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 10
        list.translatesAutoresizingMaskIntoConstraints = false
        addSubview(list)
        for view in [filter,scroll,actions,hint] as [NSView] { view.widthAnchor.constraint(equalTo: list.widthAnchor).isActive = true }
        NSLayoutConstraint.activate([
            list.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12), list.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            list.topAnchor.constraint(equalTo: topAnchor, constant: 10), list.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8)
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    func refresh() {
        guard monitor == nil else { return }
        let id = selected?.id, query = filter.stringValue
        commands = (NSApp.mainMenu as? ShortcutMenu)?.commands.filter {
            query.isEmpty || L($0.id).localizedCaseInsensitiveContains(query) || $0.section.localizedCaseInsensitiveContains(query)
                || Shortcut($0.item).display.localizedCaseInsensitiveContains(query)
        } ?? []
        table.reloadData()
        if !commands.isEmpty {
            let i = commands.firstIndex { $0.id == id } ?? 0
            table.selectRowIndexes(IndexSet(integer: i), byExtendingSelection: false)
            table.scrollRowToVisible(i)
        }
        stopRecording()
    }
    func numberOfRows(in tableView: NSTableView) -> Int { commands.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = tableColumn!.identifier
        let label = table.makeView(withIdentifier: id, owner: nil) as? NSTextField ?? NSTextField(labelWithString: "")
        label.identifier = id
        label.lineBreakMode = .byTruncatingTail
        let command = commands[row]
        switch id.rawValue {
        case "command": label.stringValue = L(command.id)
        case "section": label.stringValue = command.section; label.textColor = .secondaryLabelColor
        default:
            label.stringValue = command.item.keyEquivalent.isEmpty ? "—" : Shortcut(command.item).display
            label.textColor = store.settings.shortcuts[command.id] == nil ? .labelColor : .controlAccentColor
        }
        return label
    }
    func controlTextDidChange(_ obj: Notification) { stopRecording(); refresh() }
    func tableViewSelectionDidChange(_ notification: Notification) { stopRecording() }
    func stopRecording() {
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        record.title = T("Record…", "录制…")
        record.isEnabled = selected != nil
        clear.isEnabled = selected?.item.keyEquivalent.isEmpty == false
        reset.isEnabled = selected.map { store.settings.shortcuts[$0.id] != nil } ?? false
        resetAll.isEnabled = !store.settings.shortcuts.isEmpty
        let key = selected?.original.display ?? ""
        hint.textColor = .secondaryLabelColor
        hint.stringValue = T("Default", "默认") + "   " + (key.isEmpty ? "—" : key)
    }
    @objc func beginRecording() {
        guard selected != nil, monitor == nil else { stopRecording(); return }
        window?.makeFirstResponder(table)
        record.title = L("Cancel")
        hint.textColor = .controlAccentColor
        hint.stringValue = T("Press a shortcut using ⌘ or ⌃, or a function key. Esc cancels.", "按下含 ⌘ 或 ⌃ 的组合键，或功能键。Esc 取消。")
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let window = self.window, event.window === window else { return event }
            self.handle(event)
            return nil
        }
    }
    func handle(_ event: NSEvent) {
        if event.keyCode == 53 { stopRecording(); return }
        guard let shortcut = Shortcut(event: event) else { NSSound.beep(); return }
        assign(shortcut)
    }
    @objc private func removeBinding() { assign(Shortcut("", [])) }
    @objc func restore() { if let selected { assign(selected.original) } }
    @objc private func restoreAll() {
        stopRecording()
        store.mutate { $0.shortcuts.removeAll() }
        refresh()
    }
    private func assign(_ value: Shortcut) {
        guard let entry = selected, let menu = NSApp.mainMenu as? ShortcutMenu else { return }
        stopRecording()
        if let conflict = menu.conflict(value, except: entry.item) {
            hint.textColor = .systemRed
            hint.stringValue = T("\(value.display) is already used by \(conflict).", "\(value.display) 已被「\(conflict)」占用。")
            return
        }
        store.mutate { $0.shortcuts[entry.id] = value == entry.original ? nil : value.stored }
        refresh()
    }
}
