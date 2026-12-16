import AppKit

enum DividerHoverTest {
    static func event(_ type: NSEvent.EventType, _ view: NSView, x: CGFloat? = nil) -> NSEvent {
        let point = NSPoint(x: x ?? view.bounds.midX, y: view.bounds.midY)
        return NSEvent.enterExitEvent(with: type, location: view.convert(point, to: nil), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: view.window!.windowNumber,
            context: nil, eventNumber: 1, trackingNumber: 1, userData: nil)!
    }

    static func enter(_ view: NSView) {
        view.mouseEntered(with: event(.mouseEntered, view))
        view.cursorUpdate(with: event(.cursorUpdate, view))
    }

    static func verify(_ view: NSView, check: (Bool, String) -> Void) {
        let width = view.frame.width
        let focus = view.window?.firstResponder
        let resize: NSCursor
        if #available(macOS 15, *) { resize = .columnResize } else { resize = .resizeLeftRight }
        check(view.trackingAreas.filter { $0.owner === view &&
            $0.options.contains([.activeInKeyWindow, .cursorUpdate, .mouseEnteredAndExited, .inVisibleRect]) }.count == 1,
              "divider tracks hover and cursor changes over its visible bounds")
        // Accessory test windows can be inactive. Deliver the tracking callbacks
        // directly without sending any button events.
        for x in [-1, width + 1, -80, width + 80] {
            NSCursor.arrow.set()
            enter(view)
            check(NSCursor.current == resize, "hover displays the resize cursor")
            view.mouseExited(with: event(.mouseExited, view, x: x))
            check(NSCursor.current == .arrow, "leaving the divider without a click restores the arrow")
        }
        enter(view)
        NSCursor.iBeam.set()
        view.mouseExited(with: event(.mouseExited, view, x: -10))
        check(NSCursor.current == .iBeam, "a late divider exit preserves the next control's cursor")
        NSCursor.arrow.set()
        check(view.window?.areCursorRectsEnabled == true && view.frame.width == width &&
              view.window?.firstResponder === focus, "hover does not start resizing or change focus")
    }
}

#if DEBUG || LIGHTNINGTEXT_TESTS
private final class FileDrag: NSObject, NSDraggingInfo {
    let draggingPasteboard = NSPasteboard.withUniqueName()
    var draggingSourceOperationMask: NSDragOperation = .copy
    weak var draggingDestinationWindow: NSWindow?
    var draggingLocation = NSPoint.zero
    var draggedImageLocation = NSPoint.zero
    var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber = 1
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight = .none
    func resetSpringLoading() {}
    func slideDraggedImage(to screenPoint: NSPoint) {}
    override func namesOfPromisedFilesDropped(atDestination dropDestination: URL) -> [String]? { nil }
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions = [], for view: NSView?,
                                classes: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
                                using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    func set(_ urls: URL...) {
        draggingPasteboard.clearContents()
        draggingPasteboard.writeObjects(urls as [NSURL])
    }
}
#endif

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
        func hoverDivider(hide: Bool = false) {
            layout()
            let width = sidebar.frame.width, saved = SettingsStore.shared.settings.sidebarWidth
            let p = NSPoint(x: sidebar.bounds.maxX - 2, y: sidebar.bounds.midY)
            guard let divider = sidebar.hitTest(sidebar.convert(p, to: sidebar.superview)),
                  divider.accessibilityRole() == .splitter else { check(false, "hover hits divider"); return }
            DividerHoverTest.verify(divider, check: check)
            check(sidebar.frame.width == width && SettingsStore.shared.settings.sidebarWidth == saved,
                  "hover leaves the sidebar width unchanged")
            if hide {
                DividerHoverTest.enter(divider)
                controller.toggleSidebar()
                check(sidebar.isHidden && NSCursor.current == .arrow, "hiding a hovered sidebar clears its cursor")
            }
        }
        enum Interruption { case loseFocus, hide }
        func dragDivider(to width: CGFloat? = nil, overshoot: CGFloat = 0,
                         releaseDelta: CGFloat = 0, interrupt: Interruption? = nil) {
            layout()
            let p = NSPoint(x: sidebar.bounds.maxX - 3, y: sidebar.bounds.midY)
            guard let divider = sidebar.hitTest(sidebar.convert(p, to: sidebar.superview)),
                  divider.accessibilityRole() == .splitter else {
                check(false, "sidebar edge receives mouse events")
                return
            }
            let start = sidebar.convert(p, to: nil), initialWidth = sidebar.frame.width
            func mouse(_ kind: NSEvent.EventType, _ point: NSPoint) -> NSEvent {
                NSEvent.mouseEvent(with: kind, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                    clickCount: width == nil ? 2 : 1, pressure: 1)!
            }
            let previous = SettingsStore.shared.settings.sidebarWidth
            let down = mouse(.leftMouseDown, start)
            check(divider.acceptsFirstMouse(for: down), "first drag works in an inactive window")
            func resizing() -> Bool {
                if #available(macOS 15, *), NSCursor.current == .columnResize { return true }
                return NSCursor.current == .resizeLeftRight
            }
            // An inactive window may receive a press without any preceding hover.
            (width == nil ? NSCursor.resizeLeftRight : NSCursor.arrow).set()
            window.sendEvent(down)
            if width != nil {
                check(resizing(), "divider takes the resize cursor on press")
                divider.mouseExited(with: DividerHoverTest.event(.mouseExited, divider, x: -10))
                check(resizing(), "leaving the grip while pressed keeps the resize cursor")
                if interrupt != nil {
                    for x in [1, 932, 300, 950, 0, 450] {
                        window.sendEvent(mouse(.leftMouseDragged, NSPoint(x: CGFloat(x), y: start.y)))
                        window.contentView?.layoutSubtreeIfNeeded()
                        check(resizing() && SettingsStore.shared.settings.sidebarWidth == previous,
                              "reversing direction keeps resize cursor and defers save")
                    }
                }
            }
            var end = start
            if let width {
                end.x += width - initialWidth + overshoot
                // Simulate the cursor change from crossing a text view before the divider catches up.
                NSCursor.iBeam.set()
                window.sendEvent(mouse(.leftMouseDragged, end))
                window.contentView?.layoutSubtreeIfNeeded()
                check(resizing(), "resize cursor during drag, including beyond width limits")
                check(sidebar.frame.width == width && SettingsStore.shared.settings.sidebarWidth == previous,
                      "drag previews the width before saving")
            }
            if let interrupt {
                switch interrupt {
                case .loseFocus: controller.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: window))
                case .hide:
                    controller.toggleSidebar()
                    controller.toggleSidebar()
                }
                window.sendEvent(mouse(.leftMouseDragged, end))
            }
            end.x += releaseDelta
            window.sendEvent(mouse(.leftMouseUp, end))
            layout()
            if interrupt != nil {
                check(!resizing() && SettingsStore.shared.settings.sidebarWidth == previous &&
                      sidebar.frame.width == previous, "interrupted drag restores cursor and last saved width")
            } else if width != nil {
                check(resizing() == (overshoot == 0), "release restores the cursor at the final pointer location")
                divider.mouseExited(with: DividerHoverTest.event(.mouseExited, divider, x: -8))
                check(!resizing(), "moving away after a drag clears the resize cursor")
            } else {
                check(!resizing(), "double-click reset does not leave a stale resize cursor")
            }
            check(window.areCursorRectsEnabled, "AppKit cursor handling restored after drag")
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
            hoverDivider(hide: true)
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
            if let click = event(for: "Notebook", right: true) {
                check(list.menu(for: click)?.item(withTitle: "关闭文件夹")?.isEnabled == true, "localized close folder")
            }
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
            dragDivider(to: 220, overshoot: -90)
            dragDivider(to: 728, overshoot: 210)
            // Mouse-up can arrive at a different point from the last drag event.
            dragDivider(to: 380, releaseDelta: 22)
            check(sidebar.frame.width == 402 && SettingsStore.shared.settings.sidebarWidth == 402,
                  "finish widening at the release point")
            dragDivider(to: 398, releaseDelta: -3)
            check(sidebar.frame.width == 395 && SettingsStore.shared.settings.sidebarWidth == 395,
                  "finish narrowing at the release point")
            dragDivider(to: 395)
            check(sidebar.frame.width == 395 && view.query.bounds.width > 200 &&
                  SettingsStore.shared.settings.sidebarWidth == 395, "resize sidebar and inputs on mouse release")
            hoverDivider()
            check(view.replaceButton.title == "Replace All" && view.replaceButton.image == nil, "restore full action label")
            sidebar.showFiles()
            check(sidebar.frame.width == 395, "file tree shares search width")
            dragDivider(to: 220, overshoot: -70)
            dragDivider(to: 405)
            dragDivider(to: 525, interrupt: .loseFocus)
            dragDivider(to: 490, interrupt: .hide)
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

            controller.showFilesPanel(nil)
            layout()
            guard let rootClick = event(for: "Notebook", right: true), let childClick = event(for: "Sources", right: true),
                  let rootMenu = list.menu(for: rootClick), let close = rootMenu.item(withTitle: "Close Folder") else {
                print("sidebar FAIL missing close folder")
                return 1
            }
            check(close.isEnabled && rootMenu.item(withTitle: "Move to Trash…") == nil &&
                  list.menu(for: childClick)?.item(withTitle: "Close Folder") == nil, "close only on local root")
            let tabCount = controller.tabs.count, active = controller.activeDocument
            let originalDisk = try Data(contentsOf: store)
            storeDoc.insertPastedText("// keep me")
            let unsaved = storeDoc.string(in: 0..<storeDoc.length)
            view.startSearch()
            rootMenu.performActionForItem(at: rootMenu.index(of: close))
            layout()
            check(controller.projectRoot == nil && controller.projectFiles.isEmpty && !controller.scanningProject &&
                  !sidebar.isHidden && sidebar.showingFiles && list.rowCount == tabCount + 1, "remove tree, keep open files")
            if let index = controller.tabs.firstIndex(where: { $0.document === storeDoc }) {
                check(controller.tabBar(menuFor: index)?.item(withTitle: "Reveal in Sidebar")?.isEnabled == false,
                      "reveal disabled while tree is closed")
            }
            let afterClose = try Data(contentsOf: store)
            check(controller.activeDocument === active && controller.tabs.count == tabCount && storeDoc.isDirty &&
                  storeDoc.string(in: 0..<storeDoc.length) == unsaved && afterClose == originalDisk,
                  "preserve active tab, unsaved buffers and disk")
            check(view.root == nil && !view.searching && view.result.hits.isEmpty &&
                  view.whereField.stringValue == "<open files>", "clear stale folder search")
            controller.toggleSidebar()
            controller.showFilesPanel(nil)
            controller.showGotoAnything(nil)
            controller.overlayDidCancel()
            controller.showFindInFiles(nil)
            check(controller.projectRoot == nil && view.root == nil && !controller.scanningProject, "panel commands do not reopen folder")
            let state = try JSONDecoder().decode(EditorSession.self, from: JSONEncoder().encode(controller.snapshot()))
            let restored = MainWindowController(pasteboard: board)
            try restored.installSession(state, switching: false)
            restored.showFilesPanel(nil)
            check(restored.projectRoot == nil && !restored.scanningProject &&
                  restored.tabs.contains { $0.document.url == store && $0.document.isDirty }, "closed folder survives restore")
            let large = try write("pending.txt", String(repeating: "line\n", count: 220_000))
            controller.showFilesPanel(nil)
            controller.open(urls: [root, large])
            check(controller.isOpeningFiles && controller.scanningProject, "background file and folder pending")
            controller.sidebarAction(.closeFolder, at: root)
            check(wait { !controller.isOpeningFiles } && controller.activeDocument.url == large &&
                  controller.projectRoot == nil && !controller.scanningProject && controller.projectFiles.isEmpty,
                  "late scan and file completions cannot reopen the folder")
            controller.open(urls: [root])
            check(wait { !controller.scanningProject } && visible("README.md") && !visible("Store.swift"),
                  "explicit open restores a fresh tree")
            controller.showGitPanel(nil)
            hoverDivider()
            dragDivider(to: 410)
            dragDivider(to: 728, overshoot: 100)
            controller.showFilesPanel(nil)
            let child = root.appendingPathComponent("Sources", isDirectory: true)
            controller.open(urls: [child])
            rootMenu.performActionForItem(at: rootMenu.index(of: close))
            check(wait { !controller.scanningProject } && controller.projectRoot == child, "stale menu cannot close another root")
            #if DEBUG || LIGHTNINGTEXT_TESTS
            let drag = FileDrag()
            defer { drag.draggingPasteboard.releaseGlobally() }
            drag.draggingDestinationWindow = window
            guard let target = window.contentView else { return 1 }
            let types = Bundle.main.object(forInfoDictionaryKey: "CFBundleDocumentTypes") as? [[String: Any]]
            check(types?.contains { ($0["LSItemContentTypes"] as? [String]) == ["public.folder"] &&
                $0["LSHandlerRank"] as? String == "Alternate" } == true, "Dock accepts project folders")
            check(target.registeredDraggedTypes.contains(.fileURL), "window accepts Finder drags")
            controller.toggleSidebar()
            let beforeDrop = controller.activeDocument, count = controller.tabs.count
            drag.set(readme)
            check(target.draggingEntered(drag) == .copy && controller.activeDocument === beforeDrop &&
                  controller.tabs.count == count && sidebar.isHidden, "hover accepts files without opening them")
            drag.set(URL(string: "https://example.org/folder/")!)
            check(target.draggingEntered(drag).isEmpty, "ignore remote URLs")
            drag.set(URL(fileURLWithPath: root.path, isDirectory: false))
            drag.draggingSourceOperationMask = .move
            check(target.draggingEntered(drag).isEmpty, "never accept a move")
            drag.draggingSourceOperationMask = .copy
            check(target.draggingEntered(drag) == .copy && sidebar.isHidden && controller.projectRoot == child,
                  "hover does not open a project")
            check(target.performDragOperation(drag) && !sidebar.isHidden && sidebar.showingFiles &&
                  controller.projectRoot == root && wait { !controller.scanningProject && visible("README.md") },
                  "drop opens hidden Files panel and expands project")
            expand("Notebook")
            check(!visible("README.md"), "collapse dropped project")
            controller.showSearchPanel(nil)
            check(target.performDragOperation(drag) && sidebar.showingFiles &&
                  wait { !controller.scanningProject && visible("README.md") }, "drop same folder from Search expands it again")
            controller.showGitPanel(nil)
            drag.set(child)
            check(target.performDragOperation(drag) && sidebar.showingFiles && controller.projectRoot == child &&
                  wait { !controller.scanningProject && visible("Store.swift") }, "drop replaces Git with Files")
            check(controller.activeDocument === beforeDrop && controller.tabs.count == count &&
                  controller.tabs.contains { $0.document.url == store && $0.document.isDirty }, "drop preserves tabs and edits")
            let rich = Document(string: "draft")
            rich.enterRichText()
            controller.addTab(document: rich)
            drag.set(root)
            func drop(over view: NSView?, direct: Bool = false) -> Bool {
                var destination = view
                while !direct, let candidate = destination, candidate !== target,
                      drag.draggingPasteboard.availableType(from: candidate.registeredDraggedTypes) == nil {
                    destination = candidate.superview
                }
                guard let destination, destination.draggingEntered(drag) == .copy,
                      // NSView's inherited draggingUpdated uses AppKit's private session state.
                      destination === target || destination.draggingUpdated(drag).contains(.copy),
                      destination.prepareForDragOperation(drag), destination.performDragOperation(drag) else { return false }
                destination.concludeDragOperation(drag)
                return true
            }
            check(drop(over: controller.activeRich) && controller.projectRoot == root &&
                  controller.activeRich?.string == "draft", "drop over rich text preserves content")
            controller.open(urls: [readme], allowPreview: false)
            controller.tabBarDidTogglePreview()
            drag.set(child)
            check(drop(over: controller.preview?.view, direct: true) && controller.projectRoot == child &&
                  controller.preview != nil && wait { !controller.scanningProject && visible("Store.swift") },
                  "drop over WebKit leaves the preview in place")
            controller.toggleSidebar()
            let oldCount = controller.tabs.count
            let note = try write("拖入 文字.txt", "Note 📝")
            drag.set(note)
            check(drop(over: controller.preview?.view, direct: true) && controller.tabs.count == oldCount + 1 &&
                  controller.activeDocument.url == note && controller.activeDocument.lineText(0) == "Note 📝" &&
                  controller.activeHex == nil && sidebar.isHidden && controller.projectRoot == child,
                  "file dropped over preview opens a new tab without changing the project")
            let noteDoc = controller.activeDocument
            noteDoc.insertText("draft ")
            let raw = root.appendingPathComponent("raw.unknown")
            let bytes = Data(UInt8.min...UInt8.max)
            try bytes.write(to: raw)
            drag.set(raw)
            check(drop(over: controller.activeEditorForPreview) && controller.tabs.count == oldCount + 2 &&
                  controller.activeDocument.url == raw && controller.activeHex?.buffer.data == bytes &&
                  !controller.activeDocument.isDirty, "detect binary content without a known extension")
            drag.set(note)
            check(drop(over: controller.activeHex) && controller.tabs.count == oldCount + 2 &&
                  controller.activeDocument === noteDoc && noteDoc.isDirty && noteDoc.lineText(0) == "draft Note 📝",
                  "repeat drop activates the same edited tab")
            let utf16 = root.appendingPathComponent("utf16.txt")
            try Data([0xff, 0xfe, 65, 0, 66, 0]).write(to: utf16)
            let forced = try write("readable.bin", "abc")
            drag.set(root, utf16, forced)
            check(drop(over: target) && controller.tabs.count == oldCount + 4 &&
                  controller.tabs.dropLast().last?.document.lineText(0) == "AB" &&
                  controller.activeDocument.url == forced && controller.activeHex?.buffer.data == Data("abc".utf8) &&
                  !sidebar.isHidden && sidebar.showingFiles && controller.projectRoot == root,
                  "mixed drop opens folder and separate text and binary tabs")
            let big = root.appendingPathComponent("large.txt")
            let block = Data(repeating: 0, count: 1_048_576)
            try block.write(to: big)
            drag.set(big)
            check(drop(over: target) && controller.isOpeningFiles && drop(over: target) &&
                  wait { !controller.isOpeningFiles } && controller.tabs.count == oldCount + 5 &&
                  controller.activeDocument.url == big && controller.activeHex?.buffer.data == block,
                  "large binary detected by background loader with a single pending open")
            let gone = try write("gone.txt", "temporary")
            drag.set(gone)
            check(target.draggingEntered(drag) == .copy, "accept a live file")
            try fm.removeItem(at: gone)
            check(!target.performDragOperation(drag) && controller.tabs.count == oldCount + 5,
                  "ignore file removed during drag")
            let disguised = root.appendingPathComponent("data.mindmap")
            let controls = Data([65, 1, 0, 66])
            try controls.write(to: disguised)
            drag.set(disguised)
            check(drop(over: target) && controller.activeHex?.buffer.data == controls &&
                  controller.activeWebEditor == nil, "binary controls take precedence over a plug-in extension")
            SettingsStore.shared.mutate { $0.previewTypes = [.markdown] }
            let markdown = try write("preview.md", "# Preview")
            drag.set(markdown)
            check(drop(over: target) && controller.preview != nil && controller.activeDocument.url == markdown,
                  "dropped Markdown honors the preview preference")
            let binaryMarkdown = root.appendingPathComponent("data.md")
            try controls.write(to: binaryMarkdown)
            drag.set(binaryMarkdown)
            check(drop(over: target) && controller.activeHex?.buffer.data == controls &&
                  controller.preview == nil, "binary data takes precedence over automatic preview")
            let transient = root.appendingPathComponent("临时 文件夹", isDirectory: true)
            try fm.createDirectory(at: transient, withIntermediateDirectories: false)
            drag.set(transient)
            check(target.draggingEntered(drag) == .copy, "folder with spaces and Unicode")
            try fm.removeItem(at: transient)
            check(!target.performDragOperation(drag) && controller.projectRoot == root,
                  "ignore a folder removed during the drag")
            #endif
        } catch {
            print("sidebar FAIL \(error)")
            return 1
        }
        print("sidebar \(checks) checks, \(failed) failures")
        return failed == 0 ? 0 : 1
    }
}
