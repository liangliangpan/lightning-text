import AppKit

// Actions keep only IDs. Rebuilding the Tools section detaches old entries,
// invalidating outstanding requests on revocation, update or uninstall.
final class TextCommandMenu {
    let pluginID: String
    let commandID: String
    let inContextMenu: Bool
    init(_ pluginID: String, _ command: TextPluginCommand) {
        self.pluginID = pluginID
        self.commandID = command.id
        self.inContextMenu = command.contextMenu == true
    }

    private static let section = NSUserInterfaceItemIdentifier("text.plugins")
    static let toolsID = NSUserInterfaceItemIdentifier("Tools")
    private static let observer = NotificationCenter.default.addObserver(forName: .pluginsChanged,
        object: nil, queue: .main) { note in
        guard note.object as? PluginLibrary === PluginLibrary.shared, let menu = NSApp.mainMenu else { return }
        update(menu)
    }

    static func update(_ main: NSMenu) {
        _ = observer
        guard let tools = main.items.first(where: { $0.identifier == toolsID })?.submenu else { return }
        for item in tools.items where item.identifier == section { tools.removeItem(item) }
        let plugins = PluginLibrary.shared.plugins.filter { $0.manifest.isText && $0.canOpen }
        guard !plugins.isEmpty else { return }

        var used = Set<String>()
        func reserve(_ key: String, _ flags: NSEvent.ModifierFlags) -> Bool {
            let mods = flags.intersection([.command, .control, .option, .shift])
            return used.insert("\(mods.rawValue):\(key.lowercased())").inserted
        }
        func collect(_ menu: NSMenu) {
            for item in menu.items {
                if !item.keyEquivalent.isEmpty { _ = reserve(item.keyEquivalent, item.keyEquivalentModifierMask) }
                if let child = item.submenu { collect(child) }
            }
        }
        collect(main)
        let divider = NSMenuItem.separator()
        divider.identifier = section
        tools.addItem(divider)
        for plugin in plugins {
            let group = tools.addItem(withTitle: plugin.title, action: nil, keyEquivalent: "")
            group.identifier = section
            let menu = NSMenu(title: plugin.title)
            group.submenu = menu
            for command in plugin.manifest.textCommands ?? [] {
                let item = menu.addItem(withTitle: command.label,
                    action: #selector(MainWindowController.runTextCommand(_:)), keyEquivalent: "")
                item.representedObject = TextCommandMenu(plugin.id, command)
                if let (key, flags) = command.binding, reserve(key, flags) {
                    item.keyEquivalent = key
                    item.keyEquivalentModifierMask = flags
                }
            }
        }
    }

    // Reuse the authorized Tools items. Opening a menu never runs plug-in code
    // or takes a text snapshot, and closing it cannot cancel a running command.
    static func appendContextGroups(to menu: NSMenu, target: MainWindowController) {
        guard let tools = NSApp.mainMenu?.items.first(where: { $0.identifier == toolsID })?.submenu else { return }
        var needsDivider = true
        for group in tools.items where group.identifier == section {
            guard let commands = group.submenu?.items.filter({
                ($0.representedObject as? TextCommandMenu)?.inContextMenu == true
            }), !commands.isEmpty else { continue }
            if needsDivider { menu.addItem(.separator()); needsDivider = false }
            let submenu = NSMenu(title: group.title)
            menu.addItem(withTitle: group.title, action: nil, keyEquivalent: "").submenu = submenu
            for source in commands {
                let item = submenu.addItem(withTitle: source.title, action: source.action, keyEquivalent: "")
                item.target = target
                item.representedObject = source
            }
        }
    }
}

extension MainWindowController {
    func expireTextCommand(_ id: UUID) {
        guard activeTextCommand == id else { return }
        activeTextCommand = nil
        toolStatus(T("Text command timed out.", "文本命令执行超时。"))
    }

    @objc func runTextCommand(_ sender: NSMenuItem) {
        let item = sender.representedObject as? NSMenuItem ?? sender
        let library = PluginLibrary.shared
        guard canRunTextCommand, item.menu?.supermenu?.supermenu === NSApp.mainMenu,
              let binding = item.representedObject as? TextCommandMenu,
              let plugin = library.enabled(binding.pluginID), plugin.canOpen,
              let command = plugin.manifest.textCommands?.first(where: { $0.id == binding.commandID }),
              let folder = try? library.verifiedFolder(plugin) else { return }
        let doc = activeDocument, generation = doc.generation, mode = doc.modeID
        let run = TextCommandRun(command: command, plugin: plugin, folder: folder,
                                 language: doc.syntax.name, selections: doc.selections)
        // The worker cancels the helper after four seconds. A delayed pipe
        // completion must neither hold the menu busy nor edit a later run.
        let id = UUID()
        activeTextCommand = id
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            self?.expireTextCommand(id)
        }
        toolStatus(plugin.title + " · " + command.label + "…")
        run.start(doc) { [weak self, weak item] result in
            DispatchQueue.main.async {
                guard let self, self.activeTextCommand == id else { return }
                self.activeTextCommand = nil
                guard self.canRunTextCommand, self.activeDocument === doc, doc.modeID == mode,
                      doc.generation == generation, doc.syntax.name == run.language,
                      doc.selections.items == run.selections.items, doc.selections.primaryIndex == run.selections.primaryIndex,
                      item?.menu?.supermenu?.supermenu === NSApp.mainMenu,
                      library.enabled(binding.pluginID)?.canOpen == true else {
                    self.toolStatus(T("Text command cancelled. Context changed.", "编辑环境已变更，已取消文本命令。"))
                    return
                }
                do {
                    let (edits, link) = try result.get()
                    guard edits.allSatisfy({ TextCommandRun.boundary($0.range.lowerBound, doc.buffer) &&
                                             TextCommandRun.boundary($0.range.upperBound, doc.buffer) })
                    else { throw TextCommandRun.Failure.invalid }
                    defer {
                        if let link, let window = self.window {
                            PluginWebLink.request(link, from: plugin, in: window, isCurrent: { [weak self, weak item] in
                                self?.activeDocument === doc && self?.isTextEditor == true &&
                                    item?.menu?.supermenu?.supermenu === NSApp.mainMenu &&
                                    library.enabled(binding.pluginID)?.canOpen == true
                            }) { [weak self] error in
                                if let error, error != "CANCELLED" {
                                    self?.toolStatus(T("Could not open link.", "无法打开链接。"))
                                }
                            }
                        }
                    }
                    if edits.isEmpty { self.updateStatusBar(); return }
                    // Keep selections attached to the edited content. Carets follow insertions.
                    func moved(_ point: Int, left: Bool) -> Int {
                        var delta = 0
                        for edit in edits {
                            if point < edit.range.lowerBound || (left && point == edit.range.lowerBound) { break }
                            if point < edit.range.upperBound {
                                return edit.range.lowerBound + delta + (left ? 0 : edit.units.count)
                            }
                            delta += edit.units.count - edit.range.count
                        }
                        return point + delta
                    }
                    let after = run.selections.items.map { s in
                        Selection(moved(s.anchor, left: s.anchor < s.head), moved(s.head, left: s.head < s.anchor))
                    }
                    doc.endUndoGroup()
                    doc.perform(edits, selectionAfter: SelectionSet(after, primary: run.selections.primaryIndex))
                    doc.endUndoGroup()
                    self.activeEditorForPreview.afterEdit()
                } catch TextCommandRun.Failure.limit {
                    self.toolStatus(T("Text command exceeds the size limit.", "文本命令超出大小限制。"))
                } catch TextCommandRun.Failure.timeout {
                    self.toolStatus(T("Text command timed out.", "文本命令执行超时。"))
                } catch {
                    self.toolStatus(T("Text command failed. No changes applied.", "文本命令执行失败，未修改内容。"))
                }
            }
        }
    }
}
