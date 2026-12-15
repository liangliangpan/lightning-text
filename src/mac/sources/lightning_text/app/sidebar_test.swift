import AppKit

enum SidebarTest {
    static func run() -> Int32 {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.mainMenu = MainMenu.build(appName: "LightningText")
        SyntaxRegistry.register(DefaultSyntaxes.all)
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let root = temp.appendingPathComponent("Notebook", isDirectory: true)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); try? fm.removeItem(at: temp) }
        var checks = 0, failed = 0
        func check(_ ok: Bool, _ name: String) {
            checks += 1
            if !ok { print("sidebar FAIL \(name)"); failed += 1 }
        }
        func wait(_ predicate: () -> Bool) -> Bool {
            let deadline = Date().addingTimeInterval(5)
            while !predicate() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
            return predicate()
        }
        let controller = MainWindowController(pasteboard: board)
        controller.showWindow(nil)
        guard let window = controller.window else { return 1 }
        let sidebar = controller.sidebarForPreview, list = sidebar.listForTesting
        func layout() {
            controller.layoutChrome()
            window.contentView?.layoutSubtreeIfNeeded()
        }
        func dragDivider(to width: CGFloat? = nil) {
            layout()
            let p = NSPoint(x: sidebar.bounds.maxX - 3, y: sidebar.bounds.midY)
            guard let divider = sidebar.hitTest(sidebar.convert(p, to: sidebar.superview)),
                  divider.accessibilityRole() == .splitter else {
                check(false, "sidebar edge receives mouse events")
                return
            }
            let start = sidebar.convert(p, to: nil)
            func mouse(_ kind: NSEvent.EventType, _ point: NSPoint) -> NSEvent {
                NSEvent.mouseEvent(with: kind, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                    clickCount: width == nil ? 2 : 1, pressure: 1)!
            }
            let previous = SettingsStore.shared.settings.sidebarWidth
            let down = mouse(.leftMouseDown, start)
            check(divider.acceptsFirstMouse(for: down), "first drag works in an inactive window")
            window.sendEvent(down)
            var end = start
            if let width {
                end.x += width - sidebar.frame.width
                window.sendEvent(mouse(.leftMouseDragged, end))
                check(sidebar.frame.width == width && SettingsStore.shared.settings.sidebarWidth == previous,
                      "drag previews the width before saving")
            }
            window.sendEvent(mouse(.leftMouseUp, end))
            layout()
        }
        func snapshot(_ name: String) {
            guard let path = ProcessInfo.processInfo.environment["LT_SIDEBAR_PREVIEW"] else { return }
            layout()
            RunLoop.main.run(until: Date().addingTimeInterval(0.15))
            window.displayIfNeeded()
            Preview.snapshot(window: window, to: path, suffix: "-" + name)
        }
        func event(for name: String, right: Bool = false) -> NSEvent? {
            guard let index = list.rowsForTesting.firstIndex(where: { row in
                if case .folder(let folder) = row { return folder.url.lastPathComponent == name }
                return false
            }) else { return nil }
            let p = list.convert(list.rowFrameForTesting(at: index).center, to: nil)
            return NSEvent.mouseEvent(with: right ? .rightMouseDown : .leftMouseDown, location: p,
                modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1)
        }
        func expand(_ name: String) {
            guard let click = event(for: name) else { check(false, "missing folder \(name)"); return }
            list.mouseDown(with: click)
            list.mouseUp(with: click)
            layout()
        }
        func visible(_ file: String) -> Bool {
            list.rowsForTesting.contains { row in
                if case .file(let url, _, _) = row { return url.lastPathComponent == file }
                return false
            }
        }
        let original = SettingsStore.shared.settings
        defer { SettingsStore.shared.mutate { $0 = original } }
        do {
            func write(_ name: String, _ text: String) throws -> URL {
                let path = root.appendingPathComponent(name)
                try fm.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(text.utf8).write(to: path)
                return path
            }
            let readme = try write("README.md", "# Notebook\n\nLocal notes for user1 and user2.\n")
            let store = try write("Sources/Store.swift", "let user1 = 10\nlet user2 = 20\n")
            let api = try write("Sources/Network/API.swift", "let route = \"/user3\"\n")
            _ = try write("Tests/Store.swift", "let user4 = 42\n")
            _ = try write("node_modules/index.js", "user5")
            try fm.createDirectory(at: root.appendingPathComponent("Assets"), withIntermediateDirectories: true)

            check(controller.projectSearch == nil && sidebar.isHidden, "search UI is lazy")
            let viewMenu = app.mainMenu?.items.compactMap(\.submenu).first { $0.title == "View" }
            let toggle = viewMenu?.items.first { $0.action == #selector(MainWindowController.toggleSidebarAction(_:)) }
            toggle?.target = controller
            let panels = viewMenu?.items.filter { $0.title.hasSuffix(" Panel") } ?? []
            check(panels.map(\.title) == ["Show Files Panel", "Show Search Panel", "Show Git Panel"], "View panel order")
            for panel in panels { panel.target = controller }
            func checked(_ active: String?) -> Bool {
                guard let toggle, controller.validateMenuItem(toggle),
                      toggle.state == (active == nil ? .off : .on) else { return false }
                return panels.allSatisfy { controller.validateMenuItem($0) && $0.state == ($0.title == active ? .on : .off) }
            }
            func key(_ letter: String, _ code: UInt16, _ modifiers: NSEvent.ModifierFlags = .command) -> NSEvent {
                NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, characters: letter, charactersIgnoringModifiers: letter, isARepeat: false, keyCode: code)!
            }
            check(app.mainMenu?.performKeyEquivalent(with: key("s", 1, [.control, .command])) == true &&
                  !sidebar.isHidden && SettingsStore.shared.settings.showSidebar, "Control-Command-S shows sidebar")
            controller.activeEditorForPreview.keyDown(with: key("k", 40))
            controller.activeEditorForPreview.keyDown(with: key("b", 11))
            check(sidebar.isHidden && !SettingsStore.shared.settings.showSidebar, "Command-K then Command-B still toggles sidebar")
            func panelKey(_ number: Int) -> Bool {
                app.mainMenu?.performKeyEquivalent(with: key(String(number), UInt16(17 + number), [.control, .command])) == true
            }
            check(checked(nil) && panelKey(1) && checked("Show Files Panel") && window.firstResponder === list,
                  "Files shortcut shows hidden sidebar and focuses list")
            check(sidebar.gitView == nil && controller.projectSearch == nil, "Files does not load other panels")
            controller.toggleSidebar()
            controller.activeDocument.insertPastedText("user6 新笔记")
            controller.activeDocument.selections.setPrimary(Selection(0, 4))
            check(panelKey(2) && checked("Show Search Panel") && controller.projectSearch?.query.stringValue == "",
                  "show Search from hidden sidebar without seeding selection")
            sidebar.showFiles()
            controller.showFindInFiles(nil)
            guard let view = controller.projectSearch else { return 1 }
            check(view.window === window && sidebar.showingSearch && !sidebar.isHidden, "search in main window")
            check(view.query.stringValue == "user" && window.firstResponder === view.query.textView, "seed from selection and focus")
            check(view.whereField.stringValue == "<open files>", "no folder defaults to open tabs")
            view.startSearch()
            check(wait { !view.searching } && view.result.hits.count == 1 && view.result.hits.first?.source.url == nil,
                  "scratch tab searchable without choosing a folder")
            controller.toggleSidebar()
            check(checked(nil) && panelKey(3) && checked("Show Git Panel") && sidebar.gitView != nil,
                  "Git shortcut works without a project")
            controller.toggleSidebar()
            controller.toggleSidebar()
            check(checked("Show Git Panel"), "toggle restores Git")
            CommandCatalog.perform(id: "view.files", on: controller)
            controller.open(urls: [readme])
            controller.showFilesPanel(nil)
            controller.showSearchPanel(nil)
            check(wait { !controller.scanningProject } && window.firstResponder === view.query.textView,
                  "finishing project scan does not steal focus from Search")
            sidebar.showFiles()
            layout()
            check(visible("README.md") && !visible("Store.swift") && event(for: "Assets") != nil &&
                  event(for: "node_modules") == nil, "root expanded, empty folder shown, exclusions retained")
            expand("Sources")
            check(visible("Store.swift") && !visible("API.swift"), "expand just one level")
            expand("Network")
            check(visible("API.swift"), "nested expansion")
            expand("Notebook")
            check(!visible("README.md") && event(for: "Sources") == nil, "root collapses")
            expand("Notebook")
            check(visible("API.swift"), "child expansion retained")
            controller.open(urls: [store])
            check(visible("API.swift"), "active tab changes preserve expansion")
            expand("Sources")
            check(!visible("Store.swift") && panelKey(1) && visible("Store.swift") && list.selectedURL == store &&
                  window.firstResponder === list && checked("Show Files Panel"), "Files refocus reveals active file")
            list.keyDown(with: key("\u{f700}", 126, []))
            list.keyDown(with: key("\r", 36, []))
            check(controller.activeDocument.url == api, "Files arrow and Return open previous row")
            controller.open(urls: [store])
            let openCount = list.rowCount
            if let click = NSEvent.mouseEvent(with: .leftMouseDown, location: list.convert(list.rowFrameForTesting(at: 0).center, to: nil),
                modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1) {
                list.mouseDown(with: click)
                check(list.rowCount == openCount - controller.tabs.count && visible("API.swift"), "fold open tabs independently")
                list.mouseDown(with: click)
                check(list.rowCount == openCount, "restore open tabs")
            }
            SettingsStore.shared.mutate { $0.language = "zh-Hans" }
            check(CommandCatalog.all.filter { ["view.files", "view.search", "view.git"].contains($0.id) }.map(\.title) ==
                  ["视图：显示文件面板", "视图：显示搜索面板", "视图：显示 Git 面板"], "localized palette commands")
            check(sidebar.gitButton.toolTip?.contains("⌃⌘3") == true && sidebar.searchButton.toolTip?.contains("⌃⌘2") == true,
                  "localized panel shortcuts")
            snapshot("tree")
            guard let menuEvent = event(for: "Sources", right: true), let item = list.menu(for: menuEvent)?.items.first,
                  let action = item.action else { print("sidebar FAIL folder menu"); return 1 }
            app.sendAction(action, to: item.target, from: item)
            check(view.root?.lastPathComponent == "Sources" && view.whereField.stringValue == "<open folders>", "folder action scopes search")
            view.regexButton.performClick(nil)
            check(view.options.regex, "toggle regex from sidebar")
            view.regexButton.performClick(nil)
            check(!view.options.regex, "toggle regex off")
            view.query.stringValue = "user"
            check(view.replaceButton.isHidden && view.whereField.isHidden && view.largeFiles.isHidden, "compact search defaults")
            snapshot("default")
            view.toggleReplacement()
            check(!view.replaceButton.isHidden && view.whereField.isHidden, "replacement opens independently")
            view.replacement.stringValue = "account"
            view.caseButton.isOn = false
            view.regexButton.isOn = false
            view.wordButton.isOn = false
            view.preserveButton.isOn = false
            view.startSearch()
            check(wait { !view.searching } && view.result.hits.count == 3 && view.results.groupCount == 2, "only chosen subtree")
            view.results.activate(row: 0)
            check(view.results.rowCount == 3 && view.results.currentHit == nil, "file group folds")
            sidebar.showFiles()
            check(!sidebar.showingSearch && visible("API.swift"), "back to tree")
            sidebar.searchButton.performClick(nil)
            check(sidebar.showingSearch && view.results.rowCount == 3 && view.query.stringValue == "user", "results retained across modes")
            controller.showFilesPanel(nil)
            controller.activeDocument.selections.setPrimary(Selection(0, 3))
            CommandCatalog.perform(id: "view.search", on: controller)
            check(view.root?.lastPathComponent == "Sources" && view.results.rowCount == 3 &&
                  view.query.stringValue == "user" && view.replacement.stringValue == "account" &&
                  window.firstResponder === view.query.textView, "palette retains scope, query, replacement and folded results")
            controller.nextSearchResult(nil)
            check(view.results.currentHit == 0 && view.results.rowCount == 5 && controller.activeDocument.url == store,
                  "F4 opens folded group")
            controller.previousSearchResult(nil)
            check(view.results.currentHit == 2 && controller.activeDocument.url == api, "previous result wraps")
            view.results.activate(row: 2)
            check(controller.activeDocument.url == store && controller.activeDocument.selections.primary.start == 19,
                  "click second result selects exact range")

            controller.showProjectSearch(root: root)
            view.toggleFilters()
            view.includeField.stringValue = "*.swift"
            view.excludeField.stringValue = "Tests/"
            view.startSearch()
            check(wait { !view.searching } && view.result.hits.count == 3, "include and exclude fields apply")
            view.excludeField.stringValue = ""
            view.startSearch()
            check(wait { !view.searching } && view.result.hits.count == 4 && view.results.groupCount == 3,
                  "duplicate file names stay separate")
            snapshot("search")
            for language in ["zh-Hans", "en"] {
                SettingsStore.shared.mutate { $0.uiFontSize = 18; $0.language = language; $0.colorScheme = language == "en" ? "Light" : "Monokai" }
                window.setContentSize(NSSize(width: 480, height: 320))
                layout()
                check(view.bounds.contains(view.results.frame) && view.results.frame.height >= 46 &&
                      view.query.bounds.width > 60 && view.results.frame.minY >= view.status.frame.maxY,
                      "compact search retains results \(language)")
                check(view.replaceButton.imagePosition == .imageOnly && view.replaceButton.title.isEmpty,
                      "compact action has no overlapping text \(language)")
                snapshot("compact-" + language)
            }
            window.setContentSize(NSSize(width: 1120, height: 700))
            SettingsStore.shared.mutate { $0.uiFontSize = 13 }
            dragDivider(to: 395)
            check(sidebar.frame.width == 395 && view.query.bounds.width > 200 &&
                  SettingsStore.shared.settings.sidebarWidth == 395, "resize sidebar and inputs on mouse release")
            check(view.replaceButton.title == "Replace All" && view.replaceButton.image == nil, "restore full action label")
            sidebar.showFiles()
            check(sidebar.frame.width == 395, "file tree shares search width")
            dragDivider(to: 405)
            sidebar.closeButton.performClick(nil)
            controller.toggleSidebar()
            check(!sidebar.isHidden && sidebar.frame.width == 405, "reopen at last dragged width")
            window.setContentSize(NSSize(width: 480, height: 320))
            layout()
            check(sidebar.frame.width == 220 && SettingsStore.shared.settings.sidebarWidth == 405,
                  "narrow window limits size without overwriting preference")
            window.setContentSize(NSSize(width: 1120, height: 700))
            layout()
            check(sidebar.frame.width == 405, "wider window restores preferred size")

            let preferences = temp.appendingPathComponent("Preferences.json")
            let disk = SettingsStore(url: preferences)
            check(disk.update { $0 = SettingsStore.shared.settings }, "save sidebar layout to disk")
            var perProject = SettingsStore(url: preferences).settings
            let otherProject = root.appendingPathComponent("Another")
            perProject.setSidebarWidth(320, root: otherProject)
            check(perProject.preferredWidth(for: controller.projectRoot) == 405 && perProject.preferredWidth(for: otherProject) == 320,
                  "project widths survive disk reload and switching")
            SettingsStore.shared.mutate { $0 = original }
            SettingsStore.shared.mutate { $0 = SettingsStore(url: preferences).settings }
            let fresh = MainWindowController(pasteboard: board)
            fresh.window?.contentView?.layoutSubtreeIfNeeded()
            check(!fresh.sidebarForPreview.isHidden && fresh.sidebarForPreview.frame.width == 405,
                  "fresh window restores width from disk")
            fresh.activeDocument.insertPastedText(String(repeating: "row\n", count: 300))
            fresh.activeEditorForPreview.setScroll(y: 120)
            sidebar.searchButton.performClick(nil)
            check(sidebar.frame.width == 405 && sidebar.showingSearch, "search shares file tree width")
            dragDivider()
            check(sidebar.frame.width == 326 && SettingsStore.shared.settings.sidebarWidth == nil,
                  "double-click restores search default")
            check(fresh.sidebarForPreview.frame.width == 236 && fresh.activeEditorForPreview.scrollY == 120,
                  "width changes preserve editor scroll and restore files default")
            fresh.window?.orderOut(nil)
            check(disk.update { $0 = SettingsStore.shared.settings } &&
                  SettingsStore(url: preferences).settings.sidebarWidth == nil, "width reset survives relaunch")
            view.toggleFilters()
            snapshot("light")
            view.query.stringValue = #"user(\d)"#
            view.regexButton.isOn = true
            view.replacement.stringValue = "member$1"
            view.startSearch()
            check(wait { !view.searching } && view.result.hits.count == 4, "regex capture query")
            guard let replace = view.results.menuForRow(2)?.items.first, let replaceAction = replace.action else { return 1 }
            app.sendAction(replaceAction, to: replace.target, from: replace)
            let storeDoc = controller.tabs.first { $0.document.url == store }!.document
            check(wait { !view.searching } && view.result.hits.count == 3 && storeDoc.lineText(0) == "let user1 = 10" &&
                  storeDoc.lineText(1) == "let member2 = 20", "single replacement preserves captures and siblings")
            view.results.replace(row: 0)
            check(wait { !view.searching } && view.result.hits.count == 2 && storeDoc.lineText(0) == "let member1 = 10",
                  "file replacement changes just that file")
            check(try String(contentsOf: store, encoding: .utf8) == "let user1 = 10\nlet user2 = 20\n", "disk untouched")
            controller.window?.makeFirstResponder(controller.activeEditorForPreview)
            controller.undo(nil)
            check(storeDoc.lineText(0) == "let user1 = 10", "file replacement undo")
            let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.control], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
                isARepeat: false, keyCode: 36)!
            let priorQuery = view.query.stringValue
            _ = view.query.textView.performKeyEquivalent(with: key)
            check(view.query.stringValue == priorQuery, "inactive query does not intercept editor shortcuts")
            view.query.focus()
            sidebar.closeButton.performClick(nil)
            check(sidebar.isHidden && window.firstResponder === controller.activeEditorForPreview, "close restores editing focus")
        } catch {
            print("sidebar FAIL \(error)")
            return 1
        }
        print("sidebar \(checks) checks, \(failed) failures")
        return failed == 0 ? 0 : 1
    }
}
