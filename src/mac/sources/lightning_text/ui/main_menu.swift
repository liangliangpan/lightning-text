import AppKit

extension NSApplication {
    @objc func newLightningWindow(_ sender: Any?) {
        (delegate as? AppDelegate)?.createEditor()
    }

    @objc func switchTheme(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        SettingsStore.shared.mutate {
            guard CustomTheme.builtIns.contains(name) || $0.customThemes[name] != nil else { return }
            $0.colors.removeAll()
            $0.colorScheme = name
        }
    }

    @objc func togglePreviewType(_ sender: NSMenuItem) {
        guard let type = sender.representedObject as? PreviewType else { return }
        SettingsStore.shared.mutate { $0.previewTypes.formSymmetricDifference([type]) }
    }

    @objc func showLightningTextAbout(_ sender: Any?) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        let credits = NSMutableAttributedString(
            string: T("Fast by nature.", "Fast by nature.\n闪电文本 · 天生极速。") + "\n",
            attributes: [.font: NSFont.systemFont(ofSize: 14, weight: .medium),
                         .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph])
        let repository = URL(string: "https://github.com/liangliangpan/lightning-text")!
        let linkStyle = NSMutableParagraphStyle()
        linkStyle.alignment = .center
        linkStyle.paragraphSpacingBefore = 6
        credits.append(NSAttributedString(string: repository.absoluteString, attributes: [
            .link: repository, .font: NSFont.systemFont(ofSize: 11),
            .paragraphStyle: linkStyle, .foregroundColor: NSColor.linkColor]))
        let release = AppVersion.current
        orderFrontStandardAboutPanel(options: [.applicationName: "LightningText", .credits: credits,
                                               .applicationVersion: release.version, .version: release.buildLabel])
    }
}

// Populate on opening so renamed themes and external preference changes are reflected immediately.
private final class QuickSettingsMenu: NSMenu, NSMenuDelegate {
    let themes: Bool
    init(themes: Bool) {
        self.themes = themes
        super.init(title: themes ? "Theme" : "Open in Preview")
        delegate = self
    }

    required init(coder: NSCoder) { fatalError() }

    func menuNeedsUpdate(_ menu: NSMenu) {
        removeAllItems()
        let settings = SettingsStore.shared.settings
        if themes {
            let custom = settings.customThemes.keys.sorted()
            for name in CustomTheme.builtIns + custom {
                if name == custom.first { addItem(.separator()) }
                let title = name == "Monokai" ? L("Monokai (Dark)") : name == "Light" ? L("Light") : name
                let item = addItem(withTitle: title, action: #selector(NSApplication.switchTheme(_:)), keyEquivalent: "")
                item.target = NSApp
                item.representedObject = name
                item.state = name == settings.colorScheme ? .on : .off
            }
        } else {
            for type in PreviewType.allCases {
                let item = addItem(withTitle: type.title, action: #selector(NSApplication.togglePreviewType(_:)), keyEquivalent: "")
                item.target = NSApp
                item.representedObject = type
                item.state = settings.previewTypes.contains(type) ? .on : .off
                item.toolTip = L("Press Esc to edit. Markdown and HTML previews can load remote resources.")
            }
        }
    }
}

// The app registers syntax definitions after constructing its main menu.
// Build the same list on demand for View and the status bar.
final class SyntaxMenu: NSMenu, NSMenuDelegate {
    private weak var owner: MainWindowController?

    init(owner: MainWindowController? = nil) {
        self.owner = owner
        super.init(title: L("Syntax Highlighting"))
        delegate = self
    }

    required init(coder: NSCoder) { fatalError() }

    func menuNeedsUpdate(_ menu: NSMenu) {
        if title != L("Syntax Highlighting") {
            title = L("Syntax Highlighting")
            removeAllItems()
        }
        guard items.isEmpty, !SyntaxRegistry.all.isEmpty else { return }
        func add(_ name: String) {
            let entry = addItem(withTitle: L(name), action: #selector(MainWindowController.chooseSyntax(_:)), keyEquivalent: "")
            entry.target = owner
            entry.representedObject = name
        }
        add(SyntaxRegistry.plainText.name)
        addItem(.separator())
        for syntax in SyntaxRegistry.all.sorted(by: { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }) {
            add(syntax.name)
        }
    }
}

enum MainMenu {
    static func build(appName: String) -> NSMenu {
        let mainMenu = ShortcutMenu()

        func tool(_ action: DataTool) -> NSMenuItem {
            let shortcut = action == .sql ? "f" : action == .drafts ? "p" : ""
            let entry = item(action.rawValue, #selector(MainWindowController.performTool(_:)), shortcut,
                             shortcut.isEmpty ? [] : [.control, .option])
            entry.representedObject = action.rawValue
            return entry
        }

        // Application
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About \(appName)", action: #selector(NSApplication.showLightningTextAbout(_:)), keyEquivalent: "").target = NSApp
        appMenu.addItem(withTitle: "Check for Updates…", action: #selector(NSApplication.checkForLightningTextUpdates(_:)), keyEquivalent: "").target = NSApp
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Preferences…", action: #selector(MainWindowController.openPreferences(_:)), keyEquivalent: ",")
        for submenu in [QuickSettingsMenu(themes: true), QuickSettingsMenu(themes: false)] {
            appMenu.addItem(withTitle: submenu.title, action: nil, keyEquivalent: "").submenu = submenu
        }
        appMenu.addItem(.separator())
        let servicesItem = appMenu.addItem(withTitle: "Services", action: nil, keyEquivalent: "")
        let servicesMenu = NSMenu()
        servicesItem.submenu = servicesMenu
        NSApp.servicesMenu = servicesMenu
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide \(appName)", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = appMenu.addItem(withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit \(appName)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        // File
        let fileItem = NSMenuItem()
        let fileMenu = NSMenu(title: "File")
        fileMenu.addItem(item("New File", #selector(MainWindowController.newFile(_:)), "n"))
        let newWindow = item("New Window", #selector(NSApplication.newLightningWindow(_:)), "N", [.command, .shift])
        newWindow.target = NSApp
        fileMenu.addItem(newWindow)
        fileMenu.addItem(item("New Diagram", #selector(MainWindowController.newDiagram(_:)), ""))
        fileMenu.addItem(item("Open…", #selector(MainWindowController.openDocument(_:)), "o"))
        fileMenu.addItem(item("Open SSH Folder…", #selector(MainWindowController.openSSHFolder(_:)), ""))
        fileMenu.addItem(item("Open in Hex…", #selector(MainWindowController.openHex(_:)), "o", [.command, .option]))
        let recent = NSMenu(title: "Open Recent")
        fileMenu.addItem(withTitle: recent.title, action: nil, keyEquivalent: "").submenu = recent
        fileMenu.addItem(item("Reopen Closed Tab", #selector(MainWindowController.reopenClosedTab(_:)), "T", [.command, .shift]))
        let encodings = NSMenu(title: "Reopen with Encoding")
        for (name, encoding) in [("UTF-8", String.Encoding.utf8), ("Chinese (GB18030 / GBK)", Document.gb18030),
                                 ("Western (ISO 8859-1)", String.Encoding.isoLatin1)] {
            let entry = item(name, #selector(MainWindowController.reopenWithEncoding(_:)), "")
            entry.representedObject = encoding.rawValue
            encodings.addItem(entry)
        }
        fileMenu.addItem(withTitle: encodings.title, action: nil, keyEquivalent: "").submenu = encodings
        fileMenu.addItem(.separator())
        fileMenu.addItem(item("Close Tab", #selector(MainWindowController.closeTabAction(_:)), "w"))
        let closeWindow = item("Close Window", #selector(NSWindow.performClose(_:)), "W", [.command, .shift])
        fileMenu.addItem(closeWindow)
        fileMenu.addItem(.separator())
        fileMenu.addItem(item("Save", #selector(MainWindowController.saveDocument(_:)), "s"))
        let saveAs = item("Save As…", #selector(MainWindowController.saveDocumentAs(_:)), "S", [.command, .shift])
        fileMenu.addItem(saveAs)
        fileMenu.addItem(item("Save All", #selector(MainWindowController.saveAllDocuments(_:)), "s", [.command, .option]))
        let workspaces = NSMenu(title: "Workspaces")
        workspaces.addItem(tool(.saveSpace))
        workspaces.addItem(tool(.switchSpace))
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: workspaces.title, action: nil, keyEquivalent: "").submenu = workspaces
        fileItem.submenu = fileMenu
        mainMenu.addItem(fileItem)

        // Edit
        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(item("Undo", #selector(MainWindowController.undo(_:)), "z"))
        let redo = item("Redo", #selector(MainWindowController.redo(_:)), "Z", [.command, .shift])
        editMenu.addItem(redo)
        editMenu.addItem(.separator())
        editMenu.addItem(item("Cut", #selector(MainWindowController.cut(_:)), "x"))
        editMenu.addItem(item("Copy", #selector(MainWindowController.copy(_:)), "c"))
        editMenu.addItem(item("Paste", #selector(MainWindowController.paste(_:)), "v"))
        editMenu.addItem(.separator())
        editMenu.addItem(item("Select All", #selector(NSStandardKeyBindingResponding.selectAll(_:)), "a"))
        editMenu.addItem(item("Format JSON", #selector(MainWindowController.formatJSON(_:)), "f", [.option, .shift]))
        editMenu.addItem(item("Format XML", #selector(MainWindowController.formatXML(_:)), ""))
        editMenu.addItem(tool(.sql))
        editMenu.addItem(.separator())
        editMenu.addItem(item("Hex Mode", #selector(MainWindowController.toggleHex(_:)), "h", [.control]))
        editMenu.addItem(item("Insert Bytes", #selector(MainWindowController.toggleHexInsert(_:)), "i", [.control, .command]))
        editMenu.addItem(.separator())
        let duplicate = item("Duplicate Line", #selector(MainWindowController.duplicateLine(_:)), "D", [.command, .shift])
        editMenu.addItem(duplicate)
        let deleteLine = item("Delete Line", #selector(MainWindowController.deleteLine(_:)), "K", [.control, .shift])
        editMenu.addItem(deleteLine)
        let moveUp = item("Swap Line Up", #selector(MainWindowController.moveLineUp(_:)), "\u{F700}")
        moveUp.keyEquivalentModifierMask = [.command, .control]
        editMenu.addItem(moveUp)
        let moveDown = item("Swap Line Down", #selector(MainWindowController.moveLineDown(_:)), "\u{F701}")
        moveDown.keyEquivalentModifierMask = [.command, .control]
        editMenu.addItem(moveDown)
        editMenu.addItem(.separator())
        editMenu.addItem(item("Toggle Comment", #selector(MainWindowController.toggleComment(_:)), "/"))
        editMenu.addItem(item("Indent", #selector(MainWindowController.indentMore(_:)), "]"))
        editMenu.addItem(item("Outdent", #selector(MainWindowController.indentLess(_:)), "["))
        editMenu.addItem(item("Insert Line After", #selector(MainWindowController.insertLineAfter(_:)), "\r"))
        editItem.submenu = editMenu
        mainMenu.addItem(editItem)

        // Selection
        let selectionItem = NSMenuItem()
        let selectionMenu = NSMenu(title: "Selection")
        selectionMenu.addItem(item("Undo Selection", #selector(MainWindowController.undoSelection(_:)), "u"))
        selectionMenu.addItem(item("Redo Selection", #selector(MainWindowController.redoSelection(_:)), "U", [.command, .shift]))
        selectionMenu.addItem(item("Expand Selection to Line", #selector(MainWindowController.expandToLine(_:)), "l"))
        selectionMenu.addItem(item("Split into Lines", #selector(MainWindowController.splitIntoLines(_:)), "L", [.command, .shift]))
        selectionMenu.addItem(.separator())
        selectionMenu.addItem(item("Add Next Occurrence", #selector(MainWindowController.addNextOccurrence(_:)), "d"))
        let allOccurrences = item("Select All Occurrences", #selector(MainWindowController.selectAllOccurrences(_:)), "g")
        allOccurrences.keyEquivalentModifierMask = [.command, .control]
        selectionMenu.addItem(allOccurrences)
        selectionMenu.addItem(item("Sort and Unique Lines", #selector(MainWindowController.uniqueLines(_:)), ""))
        selectionItem.submenu = selectionMenu
        mainMenu.addItem(selectionItem)

        // Find
        let findItem = NSMenuItem()
        let findMenu = NSMenu(title: "Find")
        findMenu.addItem(item("Find in Files…", #selector(MainWindowController.showFindInFiles(_:)), "F", [.command, .shift]))
        findMenu.addItem(item("Find…", #selector(MainWindowController.showFind(_:)), "f"))
        findMenu.addItem(item("Find Next", #selector(MainWindowController.findNextAction(_:)), "g"))
        let findPrev = item("Find Previous", #selector(MainWindowController.findPreviousAction(_:)), "G", [.command, .shift])
        findMenu.addItem(findPrev)
        let replace = item("Replace…", #selector(MainWindowController.showReplacePanel(_:)), "f")
        replace.keyEquivalentModifierMask = [.command, .option]
        findMenu.addItem(replace)
        findMenu.addItem(item("Find All", #selector(MainWindowController.findAllAction(_:)), ""))
        findMenu.addItem(item("Replace Next", #selector(MainWindowController.replaceNextAction(_:)), "e", [.command, .option]))
        findMenu.addItem(item("Replace All", #selector(MainWindowController.replaceAllAction(_:)), ""))
        findMenu.addItem(.separator())
        findMenu.addItem(item("Use Selection for Find", #selector(MainWindowController.useSelectionForFind(_:)), "e"))
        findMenu.addItem(item("Use Selection for Replace", #selector(MainWindowController.useSelectionForReplace(_:)), "E", [.command, .shift]))
        findMenu.addItem(item("Quick Find", #selector(MainWindowController.quickFind(_:)), "g", [.command, .option]))
        findMenu.addItem(item("Quick Find Previous", #selector(MainWindowController.quickFindPrevious(_:)), "G", [.command, .option, .shift]))
        findMenu.addItem(item("Incremental Find", #selector(MainWindowController.showIncrementalFind(_:)), "i"))
        findMenu.addItem(item("Next Search Result", #selector(MainWindowController.nextSearchResult(_:)), String(UnicodeScalar(NSF4FunctionKey)!), []))
        findMenu.addItem(item("Previous Search Result", #selector(MainWindowController.previousSearchResult(_:)), String(UnicodeScalar(NSF4FunctionKey)!), [.shift]))
        findMenu.addItem(item("Hide Find Panel", #selector(MainWindowController.hideFindPanel(_:)), ""))
        findItem.submenu = findMenu
        mainMenu.addItem(findItem)

        // Goto
        let gotoItem = NSMenuItem()
        let gotoMenu = NSMenu(title: "Goto")
        gotoMenu.addItem(item("Goto Anything…", #selector(MainWindowController.showGotoAnything(_:)), "p"))
        gotoMenu.addItem(item("Goto Symbol…", #selector(MainWindowController.showSymbolPanel(_:)), "r"))
        gotoMenu.addItem(item("Goto Symbol in Project…", #selector(MainWindowController.showProjectSymbols(_:)), "R", [.command, .shift]))
        gotoMenu.addItem(item("Goto Line…", #selector(MainWindowController.showGotoLine(_:)), "g", [.control]))
        let palette = item("Command Palette…", #selector(MainWindowController.showCommandPalette(_:)), "P", [.command, .shift])
        gotoMenu.addItem(palette)
        gotoMenu.addItem(.separator())
        gotoMenu.addItem(tool(.drafts))
        gotoMenu.addItem(tool(.archive))
        gotoMenu.addItem(tool(.history))
        gotoItem.submenu = gotoMenu
        mainMenu.addItem(gotoItem)

        // View
        let viewItem = NSMenuItem()
        let viewMenu = NSMenu(title: "View")
        viewMenu.addItem(item("Split Editor", #selector(MainWindowController.toggleSplit(_:)), "\\"))
        viewMenu.addItem(.separator())
        viewMenu.addItem(item("Show Side Bar", #selector(MainWindowController.toggleSidebarAction(_:)), "s", [.control, .command]))
        viewMenu.addItem(item("Show Files Panel", #selector(MainWindowController.showFilesPanel(_:)), "1", [.control, .command]))
        viewMenu.addItem(item("Show Search Panel", #selector(MainWindowController.showSearchPanel(_:)), "2", [.control, .command]))
        viewMenu.addItem(item("Show Git Panel", #selector(MainWindowController.showGitPanel(_:)), "3", [.control, .command]))
        viewMenu.addItem(item("Show Console", #selector(MainWindowController.toggleConsole(_:)), "`", [.control]))
        viewMenu.addItem(.separator())
        let folding = NSMenu(title: "Code Folding")
        folding.addItem(item("Fold", #selector(MainWindowController.foldCode(_:)), "[", [.command, .option]))
        folding.addItem(item("Unfold", #selector(MainWindowController.unfoldCode(_:)), "]", [.command, .option]))
        folding.addItem(item("Fold All", #selector(MainWindowController.foldAllCode(_:)), ""))
        folding.addItem(item("Unfold All", #selector(MainWindowController.unfoldAllCode(_:)), ""))
        let syntax = SyntaxMenu()
        viewMenu.addItem(withTitle: syntax.title, action: nil, keyEquivalent: "").submenu = syntax
        viewMenu.addItem(withTitle: folding.title, action: nil, keyEquivalent: "").submenu = folding
        viewMenu.addItem(item("Show Line Numbers", #selector(MainWindowController.toggleLineNumbers(_:)), ""))
        viewMenu.addItem(item("Indent Guides", #selector(MainWindowController.toggleIndentGuides(_:)), ""))
        viewMenu.addItem(item("Highlight Occurrences", #selector(MainWindowController.toggleOccurrences(_:)), ""))
        viewMenu.addItem(item("Show Minimap", #selector(MainWindowController.toggleMinimap(_:)), ""))
        let wrap = item("Word Wrap", #selector(MainWindowController.toggleWordWrap(_:)), "w")
        wrap.keyEquivalentModifierMask = [.command, .option]
        viewMenu.addItem(wrap)
        viewMenu.addItem(.separator())
        viewMenu.addItem(item("Bigger Font", #selector(MainWindowController.increaseFontSize(_:)), "+"))
        viewMenu.addItem(item("Smaller Font", #selector(MainWindowController.decreaseFontSize(_:)), "-"))
        viewMenu.addItem(item("Reset Font Size", #selector(MainWindowController.resetFontSize(_:)), "0"))
        viewMenu.addItem(.separator())
        let fullScreen = item("Toggle Full Screen", #selector(MainWindowController.toggleFullScreen(_:)), "f")
        fullScreen.keyEquivalentModifierMask = [.command, .control]
        viewMenu.addItem(fullScreen)
        viewItem.submenu = viewMenu
        mainMenu.addItem(viewItem)

        let toolsItem = NSMenuItem()
        let tools = NSMenu(title: "Tools")
        let json = NSMenu(title: "JSON")
        for action in [DataTool.tree, .compact, .escape, .unescape] { json.addItem(tool(action)) }
        tools.addItem(withTitle: json.title, action: nil, keyEquivalent: "").submenu = json
        tools.addItem(tool(.log))
        tools.addItem(item("Log Monitor Mode", #selector(MainWindowController.toggleLogMonitor(_:)), ""))
        tools.addItem(item("Monitor File from End…", #selector(MainWindowController.monitorFileFromEnd(_:)), ""))
        tools.addItem(tool(.csv))
        tools.addItem(item("Compare Folders…", #selector(MainWindowController.compareFolders(_:)), ""))
        tools.addItem(.separator())
        let codecs = NSMenu(title: "Conversions")
        for action in [DataTool.encode64, .decode64, .encodeURL, .decodeURL, .timestamp, .epoch] { codecs.addItem(tool(action)) }
        tools.addItem(withTitle: codecs.title, action: nil, keyEquivalent: "").submenu = codecs
        toolsItem.submenu = tools
        mainMenu.addItem(toolsItem)

        // Window
        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windowMenu.addItem(.separator())
        let nextTab = item("Next Tab", #selector(MainWindowController.nextTab(_:)), "\t", [.control])
        windowMenu.addItem(nextTab)
        let prevTab = item("Previous Tab", #selector(MainWindowController.previousTab(_:)), "\t", [.control, .shift])
        windowMenu.addItem(prevTab)
        windowMenu.addItem(item("Select Next Tab", #selector(MainWindowController.nextTab(_:)), "}", [.command, .shift]))
        windowMenu.addItem(item("Select Previous Tab", #selector(MainWindowController.previousTab(_:)), "{", [.command, .shift]))
        let numbers = NSMenu(title: "Select Tab")
        for number in 1...9 {
            let entry = item(number == 9 ? "Last Tab" : "Tab \(number)",
                             #selector(MainWindowController.selectTabByNumber(_:)), String(number))
            entry.tag = number
            numbers.addItem(entry)
        }
        windowMenu.addItem(withTitle: numbers.title, action: nil, keyEquivalent: "").submenu = numbers
        NSApp.windowsMenu = windowMenu
        windowItem.submenu = windowMenu
        mainMenu.addItem(windowItem)

        // AppKit adds Spotlight to a visible menu if helpMenu is nil.
        // Assign a detached menu so Help contains only the commands below.
        NSApp.helpMenu = NSMenu()
        let helpItem = NSMenuItem()
        let helpMenu = NSMenu(title: "Help")
        helpMenu.addItem(item("Getting Started", #selector(MainWindowController.gettingStarted(_:)), ""))
        let samples = NSMenu(title: "Try Sample Files")
        for name in ["server.log", "before.json", "after.json", "notes.md"] {
            let entry = item(name, #selector(MainWindowController.openSample(_:)), "")
            entry.representedObject = name
            samples.addItem(entry)
        }
        helpMenu.addItem(withTitle: samples.title, action: nil, keyEquivalent: "").submenu = samples
        helpMenu.addItem(.separator())
        helpMenu.addItem(item("Keyboard Shortcuts", #selector(MainWindowController.openShortcutSettings(_:)), "?", [.command, .shift]))
        helpMenu.addItem(withTitle: "Plug-in Protocol", action: #selector(MainWindowController.openPluginProtocol(_:)), keyEquivalent: "")
        helpMenu.addItem(withTitle: "LightningText README", action: #selector(MainWindowController.openReadme(_:)), keyEquivalent: "")
        helpMenu.addItem(.separator())
        for (name, kind) in [("Report an Issue…", "bug"), ("Request a Feature…", "feature"),
                             ("View Issues", "issues"), ("GitHub Repository", "repository")] {
            let entry = item(name, #selector(MainWindowController.openProjectPage(_:)), "")
            entry.representedObject = kind
            helpMenu.addItem(entry)
        }
        helpItem.submenu = helpMenu
        mainMenu.addItem(helpItem)

        Localizer.menu(mainMenu)
        toolsItem.identifier = TextCommandMenu.toolsID
        let custom = SettingsStore.shared.settings.shortcuts
        if !custom.isEmpty { mainMenu.apply(custom) }
        TextCommandMenu.update(mainMenu)
        return mainMenu
    }

    // For Shift shortcuts, use the character produced with Shift held.
    // AppKit matches that character when dispatching a menu key equivalent.
    private static func item(_ title: String,
                             _ action: Selector,
                             _ key: String,
                             _ modifiers: NSEvent.ModifierFlags = [.command]) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        return item
    }
}
