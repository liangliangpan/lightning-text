import AppKit

struct EditorCommand {
    var id: String
    private var sourceTitle: String
    var title: String { L(sourceTitle) }
    // Use the menu's stable untranslated identifier for bindings and dispatch.
    private var viaMenu = false
    private var menuID: String { Self.menuTitles[id] ?? sourceTitle.components(separatedBy: ": ").last ?? sourceTitle }
    var menuItem: NSMenuItem? {
        guard viaMenu, let menu = NSApp.mainMenu as? ShortcutMenu else { return nil }
        let key = menuID
        return menu.commands.first { $0.id == key }?.item
    }
    private static let aliases = [
        "view.console": "terminal shell zsh 终端 控制台", "tools.tail": "tail -f 日志尾部",
        "tools.monitor": "follow log 日志跟踪", "file.ssh": "ssh sftp remote connections reconnect 远程目录 连接管理 重连",
        "help.shortcuts": "keybindings hotkeys 快捷键", "app.settings": "settings 偏好设置",
        "git.history": "git log 文件历史", "view.git": "source control 源代码管理",
        "goto.projectSymbols": "workspace project symbols 跨文件符号搜索 项目符号",
        "goto.symbol": "outline 大纲", "tools.folders": "folder diff 目录比较"
    ]
    func match(_ query: String) -> Double? {
        let localized = Localizer.translations[menuID] ?? ""
        let candidates = [sourceTitle, localized, Self.aliases[id] ?? ""]
        return candidates.compactMap { FuzzyMatch.score(query, $0) }.max() ?? FuzzyMatch.score(query, title)
    }
    private var defaultShortcut: String
    var shortcut: String {
        if let item = menuItem { return Shortcut(item).display }
        let keys = SettingsStore.shared.settings.shortcuts
        if keys.isEmpty { return defaultShortcut }
        guard let raw = keys[menuID], let shortcut = Shortcut(stored: raw) else { return defaultShortcut }
        if id == "view.sidebar" { return (raw.isEmpty ? "" : shortcut.display + " / ") + "⌘K, ⌘B" }
        return shortcut.display
    }
    private static let menuTitles = ["file.open":"Open…", "view.indentGuides":"Indent Guides", "hex.toggle":"Hex Mode", "hex.insert":"Insert Bytes", "selection.unique":"Sort and Unique Lines",
        "view.sidebar":"Show Side Bar", "view.lineNumbers":"Show Line Numbers", "view.minimap":"Show Minimap",
        "view.occurrences":"Highlight Occurrences", "view.wrap":"Word Wrap", "view.zoomIn":"Bigger Font",
        "view.zoomOut":"Smaller Font", "view.zoomReset":"Reset Font Size", "find.show":"Find…", "goto.symbol":"Goto Symbol…"]
    init(id: String, title: String, shortcut: String = "", viaMenu: Bool = false) {
        self.viaMenu = viaMenu
        self.id = id; self.sourceTitle = title; self.defaultShortcut = shortcut
    }
}

enum CommandCatalog {
    static let all: [EditorCommand] = [
        .init(id: "file.new", title: "File: New File", shortcut: "⌘N"),
        .init(id: "file.newWindow", title: "File: New Window", viaMenu: true),
        .init(id: "file.ssh", title: "File: Open SSH Folder…", viaMenu: true),
        .init(id: "file.diagram", title: "File: New Diagram"),
        .init(id: "file.open", title: "File: Open File…", shortcut: "⌘O"),
        .init(id: "file.openHex", title: "File: Open in Hex…", shortcut: "⌥⌘O"),
        .init(id: "hex.toggle", title: "Edit: Toggle Hex Mode", shortcut: "⌃H"),
        .init(id: "hex.insert", title: "Edit: Toggle Insert Bytes", shortcut: "⌃⌘I"),
        .init(id: "file.save", title: "File: Save", shortcut: "⌘S"),
        .init(id: "file.saveAs", title: "File: Save As…", shortcut: "⇧⌘S"),
        .init(id: "file.close", title: "File: Close Tab", shortcut: "⌘W"),
        .init(id: "file.saveAll", title: "File: Save All", shortcut: "⌥⌘S"),
        .init(id: "file.reopen", title: "File: Reopen Closed Tab", shortcut: "⇧⌘T"),
        .init(id: "tab.others", title: "Tab: Close Other Tabs"),
        .init(id: "tab.left", title: "Tab: Close Tabs to the Left"),
        .init(id: "tab.right", title: "Tab: Close Tabs to the Right"),
        .init(id: "tab.clean", title: "Tab: Close Unmodified Tabs"),
        .init(id: "tab.all", title: "Tab: Close All Tabs"),
        .init(id: "edit.undo", title: "Edit: Undo", shortcut: "⌘Z"),
        .init(id: "edit.redo", title: "Edit: Redo", shortcut: "⇧⌘Z"),
        .init(id: "edit.formatJSON", title: "Edit: Format JSON", shortcut: "⌥⇧F"),
        .init(id: "edit.formatXML", title: "Edit: Format XML"),
        .init(id: "edit.duplicate", title: "Edit: Duplicate Line", shortcut: "⇧⌘D"),
        .init(id: "edit.deleteLine", title: "Edit: Delete Line", shortcut: "⌃⇧K"),
        .init(id: "edit.moveLineUp", title: "Edit: Swap Line Up", shortcut: "⌘⌃↑"),
        .init(id: "edit.moveLineDown", title: "Edit: Swap Line Down", shortcut: "⌘⌃↓"),
        .init(id: "edit.comment", title: "Edit: Toggle Comment", shortcut: "⌘/"),
        .init(id: "edit.indent", title: "Edit: Indent", shortcut: "⌘]"),
        .init(id: "edit.outdent", title: "Edit: Outdent", shortcut: "⌘["),
        .init(id: "edit.insertLineAfter", title: "Edit: Insert Line After", shortcut: "⌘↩"),
        .init(id: "selection.undo", title: "Selection: Undo Selection", shortcut: "⌘U"),
        .init(id: "selection.redo", title: "Selection: Redo Selection", shortcut: "⇧⌘U"),
        .init(id: "selection.line", title: "Selection: Expand Selection to Line", shortcut: "⌘L"),
        .init(id: "selection.split", title: "Selection: Split into Lines", shortcut: "⇧⌘L"),
        .init(id: "selection.nextOccurrence", title: "Selection: Add Next Occurrence", shortcut: "⌘D"),
        .init(id: "selection.allOccurrences", title: "Selection: Select All Occurrences", shortcut: "⌃⌘G"),
        .init(id: "selection.unique", title: "Selection: Sort / Unique Lines"),
        .init(id: "view.fold", title: "View: Fold", shortcut: "⌥⌘["),
        .init(id: "view.unfold", title: "View: Unfold", shortcut: "⌥⌘]"),
        .init(id: "view.foldAll", title: "View: Fold All", shortcut: ""),
        .init(id: "view.unfoldAll", title: "View: Unfold All", shortcut: ""),
        .init(id: "view.lineNumbers", title: "View: Toggle Line Numbers", shortcut: ""),
        .init(id: "view.indentGuides", title: "View: Toggle Indent Guides", shortcut: ""),
        .init(id: "view.occurrences", title: "View: Toggle Occurrence Highlights", shortcut: ""),
        .init(id: "find.files", title: "Find: Find in Files…", shortcut: "⇧⌘F"),
        .init(id: "find.show", title: "Find: Show Find Panel", shortcut: "⌘F"),
        .init(id: "find.next", title: "Find: Find Next", shortcut: "⌘G"),
        .init(id: "find.prev", title: "Find: Find Previous", shortcut: "⇧⌘G"),
        .init(id: "find.replace", title: "Find: Replace…", shortcut: "⌥⌘F"),
        .init(id: "find.all", title: "Find: Find All"),
        .init(id: "find.replaceNext", title: "Find: Replace Next", shortcut: "⌥⌘E"),
        .init(id: "find.replaceAll", title: "Find: Replace All"),
        .init(id: "find.selection", title: "Find: Use Selection for Find", shortcut: "⌘E"),
        .init(id: "find.replaceSelection", title: "Find: Use Selection for Replace", shortcut: "⇧⌘E"),
        .init(id: "find.incremental", title: "Find: Incremental Find", shortcut: "⌘I"),
        .init(id: "goto.anything", title: "Goto: Goto Anything…", shortcut: "⌘P"),
        .init(id: "goto.line", title: "Goto: Goto Line…", shortcut: "⌃G"),
        .init(id: "goto.projectSymbols", title: "Goto: Goto Symbol in Project…", viaMenu: true),
        .init(id: "goto.symbol", title: "Goto: Goto Symbol…", shortcut: "⌘R"),
        .init(id: "goto.commandPalette", title: "Goto: Command Palette…", shortcut: "⇧⌘P"),
        .init(id: "view.sidebar", title: "View: Toggle Side Bar", shortcut: "⌃⌘S / ⌘K, ⌘B"),
        .init(id: "view.files", title: "View: Show Files Panel", shortcut: "⌃⌘1"),
        .init(id: "view.search", title: "View: Show Search Panel", shortcut: "⌃⌘2"),
        .init(id: "view.git", title: "View: Show Git Panel", shortcut: "⌃⌘3"),
        .init(id: "view.minimap", title: "View: Toggle Minimap"),
        .init(id: "view.wrap", title: "View: Toggle Word Wrap", shortcut: "⌥⌘W"),
        .init(id: "view.zoomIn", title: "View: Increase Font Size", shortcut: "⌘+"),
        .init(id: "view.zoomOut", title: "View: Decrease Font Size", shortcut: "⌘-"),
        .init(id: "view.zoomReset", title: "View: Reset Font Size", shortcut: "⌘0"),
        .init(id: "view.fullscreen", title: "View: Toggle Full Screen", shortcut: "⌃⌘F"),
        .init(id: "view.console", title: "View: Show Console", viaMenu: true),
        .init(id: "view.split", title: "View: Split Editor", viaMenu: true),
        .init(id: "git.history", title: "Git: Show Git History"),
        .init(id: "find.nextResult", title: "Find: Next Search Result", viaMenu: true),
        .init(id: "find.prevResult", title: "Find: Previous Search Result", viaMenu: true),
        .init(id: "tools.monitor", title: "Tools: Log Monitor Mode", viaMenu: true),
        .init(id: "tools.tail", title: "Tools: Monitor File from End…", viaMenu: true),
        .init(id: "app.settings", title: "LightningText: Preferences…", viaMenu: true),
        .init(id: "app.update", title: "LightningText: Check for Updates…", viaMenu: true),
        .init(id: "help.shortcuts", title: "Help: Keyboard Shortcuts", viaMenu: true),
        .init(id: "help.start", title: "Help: Getting Started", viaMenu: true),
        .init(id: "tools.folders", title: "Tools: Compare Folders…"),
        .init(id: "tab.next", title: "Tab: Next Tab", shortcut: "⌃⇥"),
        .init(id: "tab.prev", title: "Tab: Previous Tab", shortcut: "⌃⇧⇥"),
    ] + DataTool.allCases.map { EditorCommand(id: $0.id, title: $0.rawValue, shortcut: $0.shortcut) }

    static func perform(id: String, on controller: MainWindowController) {
        if let item = all.first(where: { $0.id == id })?.menuItem, let action = item.action {
            guard controller.validateMenuItem(item) else { return }
            NSApp.sendAction(action, to: item.target ?? controller, from: item)
            return
        }
        if let tool = DataTool.allCases.first(where: { $0.id == id }) {
            controller.runTool(tool)
            return
        }
        switch id {
        case "git.history": controller.showCurrentGitHistory(nil)
        case "file.new": controller.newFile(nil)
        case "file.diagram": controller.newDiagram(nil)
        case "file.open": controller.openDocument(nil)
        case "file.openHex": controller.openHex(nil)
        case "hex.toggle": controller.toggleHex(nil)
        case "hex.insert": controller.toggleHexInsert(nil)
        case "file.save": controller.saveDocument(nil)
        case "file.saveAs": controller.saveDocumentAs(nil)
        case "file.close": controller.closeTab()
        case "file.saveAll": controller.saveAllDocuments(nil)
        case "file.reopen": controller.reopenClosedTab(nil)
        case "tab.others": controller.performTabAction(.others)
        case "tab.left": controller.performTabAction(.left)
        case "tab.right": controller.performTabAction(.right)
        case "tab.clean": controller.performTabAction(.clean)
        case "tab.all": controller.performTabAction(.all)
        case "edit.undo": controller.undo(nil)
        case "edit.redo": controller.redo(nil)
        case "edit.formatJSON": controller.formatJSON(nil)
        case "edit.formatXML": controller.formatXML(nil)
        case "edit.duplicate": controller.duplicateLine(nil)
        case "edit.deleteLine": controller.deleteLine(nil)
        case "edit.moveLineUp": controller.moveLineUp(nil)
        case "edit.moveLineDown": controller.moveLineDown(nil)
        case "edit.comment": controller.toggleComment(nil)
        case "edit.indent": controller.indentMore(nil)
        case "edit.outdent": controller.indentLess(nil)
        case "edit.insertLineAfter": controller.insertLineAfter(nil)
        case "selection.undo": controller.undoSelection(nil)
        case "selection.redo": controller.redoSelection(nil)
        case "selection.line": controller.expandToLine(nil)
        case "selection.split": controller.splitIntoLines(nil)
        case "selection.nextOccurrence": controller.addNextOccurrence(nil)
        case "selection.allOccurrences": controller.selectAllOccurrences(nil)
        case "selection.unique": controller.uniqueLines(nil)
        case "view.fold": controller.foldCode(nil)
        case "view.unfold": controller.unfoldCode(nil)
        case "view.foldAll": controller.foldAllCode(nil)
        case "view.unfoldAll": controller.unfoldAllCode(nil)
        case "view.lineNumbers": controller.toggleLineNumbers(nil)
        case "view.indentGuides": controller.toggleIndentGuides(nil)
        case "view.occurrences": controller.toggleOccurrences(nil)
        case "find.files": controller.showFindInFiles(nil)
        case "find.show": controller.showFind(nil)
        case "find.next": controller.findNextAction(nil)
        case "find.prev": controller.findPreviousAction(nil)
        case "find.replace": controller.showReplacePanel(nil)
        case "find.all": controller.findAllAction(nil)
        case "find.replaceNext": controller.replaceNextAction(nil)
        case "find.replaceAll": controller.replaceAllAction(nil)
        case "find.selection": controller.useSelectionForFind(nil)
        case "find.replaceSelection": controller.useSelectionForReplace(nil)
        case "find.incremental": controller.showIncrementalFind(nil)
        case "goto.anything": controller.showGotoAnything(nil)
        case "goto.line": controller.showGotoLine(nil)
        case "goto.symbol": controller.showSymbolPanel(nil)
        case "goto.commandPalette": controller.showCommandPalette(nil)
        case "view.sidebar": controller.toggleSidebar()
        case "view.files": controller.showFilesPanel(nil)
        case "view.search": controller.showSearchPanel(nil)
        case "view.git": controller.showGitPanel(nil)
        case "view.minimap": controller.toggleMinimap(nil)
        case "view.wrap": controller.toggleWordWrap(nil)
        case "view.zoomIn": controller.increaseFontSize(nil)
        case "view.zoomOut": controller.decreaseFontSize(nil)
        case "view.zoomReset": controller.resetFontSize(nil)
        case "view.fullscreen": controller.toggleFullScreen(nil)
        case "tools.folders": controller.compareFolders(nil)
        case "tab.next": controller.nextTab(nil)
        case "tab.prev": controller.previousTab(nil)
        default: break
        }
    }
}
