import AppKit

extension NSRect {
    var center: NSPoint { NSPoint(x: midX, y: midY) }
}

/// Exercises the chrome widgets that are easy to leave unwired: clicking a
/// file in the project sidebar, and the path tooltip shown while the pointer
/// rests on a tab.
enum ChromeTest {
    private static var failures = 0
    private static var checks = 0

    private static func check(_ name: String, _ condition: Bool, _ detail: @autoclosure () -> String = "") {
        checks += 1
        if condition {
            print("chrome PASS \(name)")
        } else {
            failures += 1
            let extra = detail()
            print("chrome FAIL \(name)\(extra.isEmpty ? "" : " — \(extra)")")
        }
    }

    static func run() -> Int32 {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        NSApp.mainMenu = MainMenu.build(appName: "LightningText")
        SyntaxRegistry.register(DefaultSyntaxes.all)

        // A small project: two files at the root, one nested.
        let rootPath = NSTemporaryDirectory() + "chrometest-\(ProcessInfo.processInfo.processIdentifier)"
        let fileManager = FileManager.default
        try? fileManager.removeItem(atPath: rootPath)
        try? fileManager.createDirectory(atPath: rootPath, withIntermediateDirectories: true)
        let outline = URL(fileURLWithPath: rootPath).appendingPathComponent("outline.md")
        let notes = URL(fileURLWithPath: rootPath).appendingPathComponent("notes.txt")
        let nestedDir = URL(fileURLWithPath: rootPath).appendingPathComponent("deep")
        let nested = nestedDir.appendingPathComponent("nested.txt")
        try? fileManager.createDirectory(atPath: nestedDir.path, withIntermediateDirectories: true)
        try? "# Heading\nsome markdown\n".write(to: outline, atomically: true, encoding: .utf8)
        try? "notes line one\nnotes line two\n".write(to: notes, atomically: true, encoding: .utf8)
        try? "nested\n".write(to: nested, atomically: true, encoding: .utf8)

        let controller = MainWindowController()
        controller.showWindow(nil)
        guard let window = controller.window else {
            print("chrome FAIL no window")
            return 1
        }
        window.setFrame(NSRect(x: 0, y: 0, width: 1240, height: 780), display: true)
        window.makeKeyAndOrderFront(nil)
        controller.open(urls: [outline])
        let deadline = Date().addingTimeInterval(5)
        while controller.scanningProject && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        window.contentView?.layoutSubtreeIfNeeded()

        controller.toggleSidebar()
        window.contentView?.layoutSubtreeIfNeeded()

        let sidebar = controller.sidebarForPreview
        let list = sidebar.listForTesting
        list.frame = NSRect(x: 0, y: 0, width: 220, height: list.intrinsicContentSize.height)
        window.contentView?.layoutSubtreeIfNeeded()
        list.needsDisplay = true

        let rows = list.rowsForTesting
        check("sidebar lists the project files",
              rows.contains { row in
                  if case .file(let url, _, _) = row { return url.lastPathComponent == "notes.txt" }
                  return false
              },
              "\(rows.count) rows")

        func fileRowIndex(named name: String) -> Int? {
            list.rowsForTesting.firstIndex { row in
                if case .file(let url, _, _) = row { return url.lastPathComponent == name }
                return false
            }
        }

        /// Send both phases so the list can distinguish a click from a drag.
        func clickRow(at index: Int, clicks: Int) {
            let frame = list.rowFrameForTesting(at: index)
            let inside = NSPoint(x: frame.minX + 40, y: frame.midY)
            let inWindow = list.convert(inside, to: nil)
            guard let event = NSEvent.mouseEvent(
                with: .leftMouseDown, location: inWindow, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: clicks, pressure: 1
            ) else { return }
            list.mouseDown(with: event)
            list.mouseUp(with: event)
        }

        /// Rows are rebuilt after every open, so always resolve the index
        /// again before clicking (the file list shifts down by a row).
        func clickFile(named name: String, clicks: Int) -> Bool {
            guard let index = fileRowIndex(named: name) else { return false }
            clickRow(at: index, clicks: clicks)
            window.contentView?.layoutSubtreeIfNeeded()
            return true
        }

        // Double-click is what people try first; the row opens on either click.
        check("sidebar row for notes.txt exists", clickFile(named: "notes.txt", clicks: 2))
        check("double-clicking a sidebar file opens it",
              controller.tabs.contains { $0.document.url?.lastPathComponent == "notes.txt" },
              "tabs=\(controller.tabs.map { $0.document.displayName })")
        check("the opened file becomes the active tab",
              controller.activeDocument.url?.lastPathComponent == "notes.txt",
              "active=\(controller.activeDocument.displayName)")

        let tabCountAfterOpen = controller.tabs.count
        _ = clickFile(named: "notes.txt", clicks: 2)
        check("reopening an open file does not duplicate the tab",
              controller.tabs.count == tabCountAfterOpen,
              "tabs=\(controller.tabs.count) expected=\(tabCountAfterOpen)")

        func clickFolder(_ name: String) -> Bool {
            guard let index = list.rowsForTesting.firstIndex(where: { row in
                if case .folder(let folder) = row { return folder.url.lastPathComponent == name }
                return false
            }) else { return false }
            clickRow(at: index, clicks: 1)
            window.contentView?.layoutSubtreeIfNeeded()
            return true
        }
        check("subfolders start folded", fileRowIndex(named: "nested.txt") == nil)
        check("expand folder", clickFolder("deep") && fileRowIndex(named: "nested.txt") != nil)
        check("collapse folder", clickFolder("deep") && fileRowIndex(named: "nested.txt") == nil)
        check("expand nested folder again", clickFolder("deep"))
        _ = clickFile(named: "nested.txt", clicks: 2)
        check("a nested file opens from the sidebar",
              controller.activeDocument.url?.lastPathComponent == "nested.txt",
              "active=\(controller.activeDocument.displayName)")

        // The Outline row of "Open Files" switches back to the first tab.
        // Start on another tab so a no-op click cannot pass by accident.
        if let notesTab = controller.tabs.firstIndex(where: { $0.document.url?.lastPathComponent == "notes.txt" }) {
            controller.selectTab(at: notesTab)
        }
        controller.refreshChromeForTesting()
        let refreshed = list.rowsForTesting
        if let tabRow = refreshed.firstIndex(where: {
            if case .tab(_, let title, _, _) = $0 { return title == "outline.md" }
            return false
        }) {
            clickRow(at: tabRow, clicks: 1)
            window.contentView?.layoutSubtreeIfNeeded()
            check("clicking an open-files row switches tabs",
                  controller.activeDocument.url?.lastPathComponent == "outline.md",
                  "active=\(controller.activeDocument.displayName)")
        } else {
            check("clicking an open-files row switches tabs", false, "no outline.md row")
        }

        // Tabs: file tabs carry their full path, untitled buffers carry none.
        controller.selectTab(at: 0)
        controller.newFile(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        let tabBar = controller.tabBarForPreview
        check("one tooltip area per file tab",
              tabBar.tooltipAreaCount == controller.tabs.filter { $0.document.url != nil }.count,
              "areas=\(tabBar.tooltipAreaCount) tabs=\(controller.tabs.count)")
        let firstTabCenter = tabBar.tabFrameForTesting(at: 0).center
        check("tooltip shows the full path of a file tab",
              tabBar.tooltipText(at: firstTabCenter) == outline.path,
              "tooltip=\(tabBar.tooltipText(at: firstTabCenter) ?? "nil") expected=\(outline.path)")
        if controller.tabs.count > 2 {
            let untitledCenter = tabBar.tabFrameForTesting(at: controller.tabs.count - 1).center
            check("untitled buffers get no tooltip",
                  tabBar.tooltipText(at: untitledCenter) == nil,
                  "tooltip=\(tabBar.tooltipText(at: untitledCenter) ?? "nil")")
        }

        // The tooltip belongs to the tab under the pointer, not the whole bar.
        check("empty space right of the tabs has no tooltip",
              tabBar.tooltipText(at: NSPoint(x: tabBar.bounds.width - 4, y: 8)) == nil,
              "tooltip=\(tabBar.tooltipText(at: NSPoint(x: tabBar.bounds.width - 4, y: 8)) ?? "nil")")

        controller.selectTab(at: 1)
        let original = controller.activeDocument
        controller.closeTab(index: 0)
        check("closing an earlier tab preserves active file", controller.activeDocument === original)
        controller.newDocument()
        let text = controller.activeDocument
        text.insertPastedText("aaa")
        text.selections.setPrimary(.caret(0))
        controller.showFind(nil)
        controller.findPanel?.searchField.stringValue = "a"
        controller.findPanelDidChangeQuery("a", caseSensitive: false, regex: false, wholeWord: false)
        controller.findNextAction(nil)
        check("find includes caret", text.selections.primary == Selection(0, 1))
        controller.findNextAction(nil)
        check("find includes adjacent match", text.selections.primary == Selection(1, 2))
        controller.findPanelReplace(with: "b", all: false)
        check("replace edits selected match", text.lineText(0) == "aba")
        controller.findPanelReplace(with: "", all: true)
        check("replace all removes both matches", text.lineText(0) == "b")
        controller.hideFindPanel()
        controller.undo(nil)
        controller.redo(nil)
        check("replace all redos in order", text.lineText(0) == "b")

        checkPanelVisibility(root: outline.deletingLastPathComponent())
        checkTabScrolling(root: outline.deletingLastPathComponent())
        try? fileManager.removeItem(atPath: rootPath)
        print("chrome: \(checks - failures)/\(checks) passed")
        return failures == 0 ? 0 : 1
    }

    private static func checkPanelVisibility(root: URL) {
        let original = SettingsStore.shared.settings
        defer { SettingsStore.shared.mutate { $0 = original } }
        SettingsStore.shared.mutate { $0.showSidebar = true; $0.showMinimap = true }
        let controller = MainWindowController()
        controller.showWindow(nil)
        guard let window = controller.window else { check("panel window", false); return }
        defer { window.orderOut(nil) }
        window.setContentSize(NSSize(width: 1000, height: 620))
        window.contentView?.layoutSubtreeIfNeeded()
        let editor = controller.activeEditorForPreview
        let sidebar = controller.sidebarForPreview
        let sideClose = sidebar.closeButton
        let mapClose = editor.minimapCloseButton
        check("sidebar close button has its own top-right mouse target",
              sideClose.frame.maxY <= 28 && sideClose.frame.maxX >= sidebar.bounds.width - 5 &&
              sidebar.hitTest(sidebar.convert(sideClose.frame.center, to: sidebar.superview)) === sideClose)
        check("sidebar close button does not cover the scrolling file list",
              sidebar.listForTesting.enclosingScrollView.map { !$0.frame.intersects(sideClose.frame) } ?? false)
        check("minimap close button has its own mouse target clear of scrollbar",
              mapClose.frame.maxY <= 28 && mapClose.frame.maxX < editor.bounds.width - 11 &&
              editor.hitTest(editor.convert(mapClose.frame.center, to: editor.superview)) === mapClose)
        for language in ["zh-Hans", "en"] {
            SettingsStore.shared.mutate { $0.language = language }
            check("panel icons and accessible labels follow \(language)",
                  sideClose.title.isEmpty && mapClose.title.isEmpty &&
                  sideClose.toolTip == L("Close Side Bar") && mapClose.toolTip == L("Close Minimap") &&
                  sideClose.accessibilityLabel() == L("Close Side Bar") &&
                  mapClose.accessibilityLabel() == L("Close Minimap"))
        }
        controller.activeDocument.insertPastedText((1...100).map { "Line \($0)" }.joined(separator: "\n"))
        controller.activeDocument.selections.setPrimary(.caret(0))
        editor.scrollToTopForTesting()
        func clickMap(y: CGFloat) {
            let point = NSPoint(x: editor.bounds.width - 60, y: y)
            if let event = NSEvent.mouseEvent(with: .leftMouseDown, location: editor.convert(point, to: nil),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { editor.mouseDown(with: event) }
        }
        clickMap(y: 10)
        check("minimap header does not navigate the document", editor.scrollY == 0)
        clickMap(y: 210)
        check("minimap body still navigates below the new header", editor.scrollY > 0)
        let before = controller.activeDocument.selections.primary
        mapClose.performClick(nil)
        mapClose.performClick(nil)
        check("minimap closes idempotently without altering selection or editor focus",
              !SettingsStore.shared.settings.showMinimap && mapClose.isHidden &&
              controller.activeDocument.selections.primary == before && window.firstResponder === editor)
        check("closing minimap leaves sidebar open", !sidebar.isHidden)
        let editorWidth = editor.bounds.width
        sideClose.performClick(nil)
        sideClose.performClick(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        check("sidebar closes idempotently and returns its width to the editor",
              !SettingsStore.shared.settings.showSidebar && sidebar.isHidden && editor.bounds.width > editorWidth)
        controller.newDocument()
        check("new tabs inherit closed minimap", controller.activeEditorForPreview.minimapCloseButton.isHidden)
        controller.toggleSidebar()
        controller.toggleMinimap(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        check("View actions reopen both panels", !sidebar.isHidden && !controller.activeEditorForPreview.minimapCloseButton.isHidden)

        // Reload the actual JSON format into fresh stores and windows, including
        // mixed states so the two independent preferences cannot mask each other.
        let preferences = root.appendingPathComponent("panel-preferences.json")
        let disk = SettingsStore(url: preferences)
        for (showSidebar, showMinimap) in [(false, false), (true, false), (false, true), (true, true)] {
            SettingsStore.shared.mutate { $0.showSidebar = true; $0.showMinimap = true }
            if !showSidebar { sideClose.performClick(nil) }
            if !showMinimap { controller.activeEditorForPreview.minimapCloseButton.performClick(nil) }
            check("panel states write to disk \(showSidebar)/\(showMinimap)", disk.update { $0 = SettingsStore.shared.settings })
            let restored = SettingsStore(url: preferences)
            SettingsStore.shared.mutate { $0 = restored.settings }
            let fresh = MainWindowController()
            fresh.window?.contentView?.layoutSubtreeIfNeeded()
            check("fresh window restores panel visibility \(showSidebar)/\(showMinimap)",
                  fresh.sidebarForPreview.isHidden == !showSidebar &&
                  fresh.activeEditorForPreview.minimapCloseButton.isHidden == !showMinimap)
            fresh.window?.orderOut(nil)
        }
        editor.setFrameSize(NSSize(width: 240, height: 300))
        check("narrow editor hides the unavailable minimap close button", mapClose.isHidden)
        editor.setFrameSize(NSSize(width: 600, height: 300))
        check("wide editor restores the minimap close button", !mapClose.isHidden)
    }

    private static func checkTabScrolling(root: URL) {
        let controller = MainWindowController()
        controller.showWindow(nil)
        guard let window = controller.window else { check("scrolling window", false); return }
        let bar = controller.tabBarForPreview
        func resize(_ width: CGFloat) {
            window.setContentSize(NSSize(width: width, height: 360))
            window.contentView?.layoutSubtreeIfNeeded()
        }
        func click(_ point: NSPoint, clicks: Int = 1) {
            guard let event = NSEvent.mouseEvent(with: .leftMouseDown, location: bar.convert(point, to: nil),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                clickCount: clicks, pressure: 1) else { return }
            bar.mouseDown(with: event)
        }
        func snapshot(_ suffix: String) {
            if let path = ProcessInfo.processInfo.environment["LT_TAB_PREVIEW"] {
                window.displayIfNeeded()
                Preview.snapshot(window: window, to: path, suffix: suffix)
            }
        }

        // Render all siblings together. Hit testing a tab still works when a
        // later view paints its background over the entire strip.
        func tabBarIsPainted() -> Bool {
            guard let root = window.contentView, let active = bar.tabs.firstIndex(where: \.isActive),
                  let image = root.bitmapImageRepForCachingDisplay(in: root.bounds) else { return false }
            root.cacheDisplay(in: root.bounds, to: image)
            let scale = CGFloat(image.pixelsWide) / root.bounds.width
            func hasInk(_ rect: NSRect) -> Bool {
                let area = bar.convert(rect, to: root).intersection(root.bounds)
                guard !area.isEmpty else { return false }
                var low: CGFloat = 1, high: CGFloat = 0
                for y in Int(area.minY * scale)..<Int(area.maxY * scale) {
                    for x in Int(area.minX * scale)..<Int(area.maxX * scale) {
                        guard let value = image.colorAt(x: x, y: y)?.brightnessComponent else { continue }
                        low = min(low, value)
                        high = max(high, value)
                        if high - low > 0.25 { return true }
                    }
                }
                return false
            }
            var title = bar.tabFrameForTesting(at: active).insetBy(dx: 10, dy: 7)
            title.size.width -= 14 // Exclude the close button.
            return hasInk(title) && hasInk(bar.newTabButton.frame.insetBy(dx: 5, dy: 5))
        }

        resize(640)
        check("single tab and plus survive a full redraw", tabBarIsPainted())
        controller.toggleSidebar()
        check("single tab and plus survive a sidebar toggle", tabBarIsPainted())
        controller.toggleSidebar()
        let buttons = bar.subviews.compactMap { $0 as? NSButton }.filter {
            !bar.creationButtons.contains($0) && $0 !== bar.splitButton
        }
        check("no arrows when tabs fit", buttons.allSatisfy(\.isHidden))
        let plus = bar.newTabButton
        func creationButtonsAdjacent() -> Bool {
            plus.frame.maxX == bar.creationButtons.first { $0.identifier?.rawValue == PluginLibrary.aiID }?.frame.minX &&
                zip(bar.creationButtons, bar.creationButtons.dropFirst()).allSatisfy { $0.frame.maxX == $1.frame.minX } &&
                bar.creationButtons.allSatisfy { button in
                    !button.isHidden && button.frame.maxX <= bar.windowDragView.frame.minX &&
                        bar.hitTest(bar.convert(button.frame.center, to: bar.superview)) === button
                }
        }
        Localizer.apply(to: bar)
        check("localization preserves pure icons on plus and arrows",
              (buttons + [plus]).allSatisfy { $0.title.isEmpty && $0.imagePosition == .imageOnly })
        snapshot("-few")
        check("plus follows the last tab rather than the window edge",
              !plus.isHidden && plus.frame.minX == bar.tabFrameForTesting(at: 0).maxX &&
              creationButtonsAdjacent())
        check("plus has its own mouse target and no file tooltip",
              bar.hitTest(bar.convert(plus.frame.center, to: bar.superview)) === plus &&
              bar.tooltipText(at: plus.frame.center) == nil)
        let initial = controller.activeDocument
        plus.performClick(nil)
        check("plus appends and focuses a new empty temporary tab",
              controller.tabs.count == 2 && controller.activeDocument !== initial &&
              controller.activeDocument.url == nil && controller.activeDocument.length == 0 &&
              window.firstResponder === controller.activeEditorForPreview)
        check("creation buttons move with the newly appended tab",
              plus.frame.minX == bar.tabFrameForTesting(at: 1).maxX && creationButtonsAdjacent())
        controller.closeTab()
        check("plus moves back after closing the final tab", plus.frame.minX == bar.tabFrameForTesting(at: 0).maxX)
        let names = ["Intro.md", "ViewController.swift", "App.swift", "Settings.json", "Resources.md",
                     "A-very-long-tab-name-that-needs-to-be-truncated.txt", "Tests.swift", "Build.sh",
                     "Notes.txt", "Package.swift", "README.md", "Models.swift"]
        for name in names {
            controller.addTab(document: Document(string: "// \(name)\n", url: root.appendingPathComponent(name)))
        }
        let arrows = buttons.filter { !$0.isHidden }.sorted { $0.frame.minX < $1.frame.minX }
        guard arrows.count == 2 else { check("two overflow arrows", false); return }
        let left = arrows[0], right = arrows[1]
        let last = controller.tabs.count - 1
        let active = controller.activeDocument
        let focus = window.firstResponder
        func visible(_ index: Int) -> Bool {
            let rect = bar.tabFrameForTesting(at: index)
            return !rect.isEmpty && rect.minX >= left.frame.maxX && rect.maxX <= right.frame.minX
        }
        check("buttons clear the traffic lights and sit on opposite edges",
              left.frame.minX >= bar.leadingInset && right.frame.maxX == plus.frame.minX)
        check("new tab scrolls fully into view at end", visible(last) && left.isEnabled && !right.isEnabled)
        check("arrow hit targets are above clipped tabs", arrows.allSatisfy {
            bar.hitTest(bar.convert($0.frame.center, to: bar.superview)) === $0
        })
        check("arrow areas have no tab tooltip", arrows.allSatisfy { bar.tooltipText(at: $0.frame.center) == nil })
        let endX = bar.tabFrameForTesting(at: last).maxX
        let fixedPlus = plus.frame
        check("overflow keeps creation buttons together after the right arrow",
              right.frame.minX == endX && right.frame.maxX == plus.frame.minX && creationButtonsAdjacent())
        snapshot("-end")
        right.performClick(nil)
        click(right.frame.center, clicks: 2)
        check("disabled edge does not scroll or open a tab",
              endX == bar.tabFrameForTesting(at: last).maxX && controller.tabs.count == last + 1)
        left.performClick(nil)
        check("left arrow scrolls but keeps focus and selection",
              bar.tabFrameForTesting(at: last).maxX > endX && left.isEnabled && right.isEnabled &&
              controller.activeDocument === active && window.firstResponder === focus)
        snapshot("-middle")
        click(NSPoint(x: bar.tabFrameForTesting(at: last).minX + 8, y: left.frame.midY))
        check("clicking a partially visible active tab reveals it", visible(last) && controller.activeDocument === active)
        left.performClick(nil)
        let xAfterScroll = bar.tabFrameForTesting(at: 0).minX
        active.insertText("x")
        controller.documentDidChangeText(active)
        check("dirty indicator does not undo manual scroll", bar.tabFrameForTesting(at: 0).minX == xAfterScroll)
        for _ in 0...last where left.isEnabled { left.performClick(nil) }
        check("left end stops exactly at first tab", bar.tabFrameForTesting(at: 0).minX == left.frame.maxX &&
              !left.isEnabled && right.isEnabled && controller.activeDocument === active)
        check("plus stays visible while browsing the start of overflowing tabs",
              plus.frame == fixedPlus && creationButtonsAdjacent() &&
              bar.hitTest(bar.convert(plus.frame.center, to: bar.superview)) === plus)
        snapshot("-start")
        let firstFile = bar.tabFrameForTesting(at: 1)
        check("path tooltip follows scrolling", bar.tooltipText(at: firstFile.center) == root.appendingPathComponent(names[0]).path)
        check("only visible file tabs own tooltips", bar.tooltipAreaCount == (1...last).filter {
            let rect = bar.tabFrameForTesting(at: $0)
            return rect.maxX > left.frame.maxX && rect.minX < right.frame.minX
        }.count)
        click(firstFile.center)
        check("scrolled tab click selects the correct file", controller.activeDocument.displayName == names[0])
        let selection = controller.activeDocument
        for _ in 0...last where right.isEnabled { right.performClick(nil) }
        check("right end exposes final tab", visible(last) && left.isEnabled && !right.isEnabled &&
              controller.activeDocument === selection)
        let close = bar.tabFrameForTesting(at: last - 1)
        click(NSPoint(x: close.maxX - 15, y: close.midY))
        check("scrolled close button closes only its own tab", controller.tabs.count == last &&
              !controller.tabs.contains { $0.document.displayName == names[names.count - 2] } &&
              controller.activeDocument === selection)
        check("closing a distant tab keeps the browsed end in view", visible(last - 1) && !right.isEnabled)
        controller.selectTab(at: 0)
        controller.previousTab(nil)
        check("keyboard navigation reveals final tab", controller.activeDocument === active && visible(last - 1))
        resize(480)
        check("narrowing window keeps selection visible", visible(last - 1) && !right.isEnabled)
        check("overflow tabs and plus survive a narrow redraw", tabBarIsPainted())
        let beforeNew = controller.tabs.count
        plus.performClick(nil)
        check("plus creates and reveals a tab in a minimum-width overflowing bar",
              controller.tabs.count == beforeNew + 1 && controller.activeDocument === controller.tabs.last?.document &&
              visible(controller.tabs.count - 1) && creationButtonsAdjacent())
        controller.closeTab()
        controller.nextTab(nil)
        check("wrapping back reveals first tab", visible(0) && !left.isEnabled)
        controller.selectTab(at: 5)
        check("jumping to a middle tab reveals it", visible(5))
        resize(2000)
        check("widening removes arrows and resets offset",
              left.isHidden && right.isHidden && bar.tabFrameForTesting(at: 0).minX == bar.leadingInset)
        resize(480)
        check("shrinking restores controls", !left.isHidden && !right.isHidden && visible(5))
        controller.selectTab(at: 6)
        check("long titles fit the remaining strip at minimum window width", visible(6))
        controller.selectTab(at: 0)
        let clipped = bar.tabFrameForTesting(at: 3)
        resize(clipped.maxX - 15 + bar.bounds.width - right.frame.minX)
        click(NSPoint(x: right.frame.minX - 2, y: clipped.midY))
        check("partially clipped close target selects instead of closing",
              controller.tabs.count == last && controller.activeDocument === controller.tabs[3].document && visible(3))
        controller.selectTab(at: 0)
        while controller.tabs.count > 2 { controller.closeTab(index: 1) }
        check("closing down to a few tabs hides arrows", left.isHidden && right.isHidden &&
              bar.tabFrameForTesting(at: 0).minX == bar.leadingInset)
    }
}
