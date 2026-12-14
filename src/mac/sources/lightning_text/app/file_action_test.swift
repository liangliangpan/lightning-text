import AppKit

enum FileActionTest {
    static func run() -> Int32 {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.mainMenu = MainMenu.build(appName: "LightningText")
        SyntaxRegistry.register(DefaultSyntaxes.all)
        let fm = FileManager.default
        let board = NSPasteboard.withUniqueName()
        let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let root = base.appendingPathComponent("Notebook", isDirectory: true)
        let folder = root.appendingPathComponent("Sources", isDirectory: true)
        let to = root.appendingPathComponent("Archive", isDirectory: true)
        let original = folder.appendingPathComponent("Metrics.swift")
        // Simulate upgrading with Git History turned off without touching disk preferences.
        let defaults = UserDefaults.standard
        let arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        var legacy = arguments
        legacy["DisableBundledGitHistory"] = true
        defaults.setVolatileDomain(legacy, forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain) }
        let controller = MainWindowController(pasteboard: board)
        defer { board.releaseGlobally(); try? fm.removeItem(at: base) }
        var passed = 0
        func check(_ value: Bool, _ message: String) throws {
            guard value else { throw FileActionError(message) }
            passed += 1
        }
        func reject(_ message: String, _ body: () throws -> Void) throws {
            do { try body() } catch { passed += 1; return }
            throw FileActionError(message)
        }
        func wait(_ condition: () -> Bool) -> Bool {
            let until = Date().addingTimeInterval(8)
            while Date() < until {
                RunLoop.main.run(until: Date().addingTimeInterval(0.04))
                if condition() { return true }
            }
            return false
        }
        func git(_ arguments: String...) throws {
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            task.arguments = ["-C", root.path, "-c", "user.name=Test Author", "-c",
                              "user.email=example@example.invalid", "-c", "commit.gpgSign=false"] + arguments
            task.standardOutput = FileHandle.nullDevice
            try task.run()
            task.waitUntilExit()
            guard task.terminationStatus == 0 else { throw FileActionError("Git fixture failed") }
        }
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try fm.createDirectory(at: to, withIntermediateDirectories: true)
            try git("init", "-q")
            func sample(_ limit: Int) throws {
                let source = """
                import Foundation

                struct Metrics {
                    let retryLimit = \(limit)
                    let interval = 1.5

                    func shouldRetry(_ attempt: Int) -> Bool {
                        attempt < retryLimit
                    }
                }
                """
                try (source + "\n").write(to: original, atomically: true, encoding: .utf8)
            }
            for (i, message) in ["Add retry metrics", "Handle the initial attempt", "Adjust backoff for slow connections"].enumerated() {
                try sample(i + 1)
                if i == 2 {
                    try "let delay = 3\n".write(to: folder.appendingPathComponent("RetryPolicy.swift"),
                                                 atomically: true, encoding: .utf8)
                }
                try git("add", ".")
                try git("commit", "-qm", message)
            }
            try "Notes".write(to: to.appendingPathComponent("Log.txt"), atomically: true, encoding: .utf8)
            try git("add", ".")
            try git("commit", "-qm", "Archive notes")
            try sample(5)
            controller.showWindow(nil)
            let reveal = "Reveal in Sidebar"
            let blank = controller.tabBar(menuFor: 0)
            try check(blank?.item(withTitle: reveal)?.isEnabled == false, "empty sidebar disables reveal")
            controller.open(urls: [root])
            controller.open(urls: [original])
            try check(wait { !controller.scanningProject }, "initial scan")
            let list = controller.sidebarForPreview.listForTesting
            func event(_ url: URL, _ type: NSEvent.EventType = .rightMouseDown, open: Bool = false) throws -> NSEvent {
                controller.layoutChrome()
                controller.window?.contentView?.layoutSubtreeIfNeeded()
                let index = list.rowsForTesting.firstIndex {
                    if open {
                        if case .tab(let index, _, _, _) = $0 { return list.openPaths[index] == url }
                        return false
                    }
                    switch $0 {
                    case .file(let path, _, _): return path == url
                    case .folder(let item): return item.url == url
                    default: return false
                    }
                }
                guard let index, let window = controller.window, let event = NSEvent.mouseEvent(
                    with: type,
                    location: list.convert(list.rowFrameForTesting(at: index).center, to: nil), modifierFlags: [],
                    timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
                else { throw FileActionError("missing row " + url.lastPathComponent) }
                return event
            }
            let sidebar = controller.sidebarForPreview
            func revealFile() throws {
                guard let menu = controller.tabBar(menuFor: 0), let item = menu.item(withTitle: reveal),
                      item.isEnabled, menu.index(of: item) == menu.indexOfItem(withTitle: "Reveal in Finder") + 1
                else { throw FileActionError("reveal command order or availability") }
                menu.performActionForItem(at: menu.index(of: item))
                try check(!sidebar.isHidden && !sidebar.showingSearch && list.selectedURL == original &&
                          controller.activeDocument.url == original, "reveal activates target and shows Files")
                _ = try event(original)
            }
            controller.newFile(nil)
            controller.showFindInFiles(nil)
            try check(sidebar.showingSearch, "search visible before reveal")
            try revealFile()
            func clickRow(_ url: URL) throws {
                list.mouseDown(with: try event(url, .leftMouseDown))
                list.mouseUp(with: try event(url, .leftMouseUp))
            }
            try clickRow(folder)
            try clickRow(root)
            controller.toggleSidebar()
            try check(sidebar.isHidden, "sidebar hidden before reveal")
            try revealFile()
            try clickRow(folder)
            let openMenu = list.menu(for: try event(original, open: true))
            guard let rename = openMenu?.indexOfItem(withTitle: "Rename"), rename >= 0 else {
                throw FileActionError("missing rename in open files")
            }
            openMenu?.performActionForItem(at: rename)
            guard let field = list.subviews.compactMap({ $0 as? NSTextField }).first else {
                throw FileActionError("missing inline editor")
            }
            field.stringValue = "cancel.swift"
            _ = list.control(field, textView: NSTextView(), doCommandBy: #selector(NSResponder.cancelOperation(_:)))
            try check(field.superview == nil && fm.fileExists(atPath: original.path), "Escape cancels inline rename")
            list.mouseDown(with: try event(folder, .leftMouseDown))
            list.mouseUp(with: try event(folder, .leftMouseUp))
            let onAction = list.onAction
            var drags = 0
            list.onAction = { action, source in
                if case .move(let dest) = action, source == original && dest == to { drags += 1 }
            }
            for target in [folder, to] {
                list.mouseDown(with: try event(original, .leftMouseDown))
                list.mouseDragged(with: try event(target, .leftMouseDragged))
                list.mouseUp(with: try event(target, .leftMouseUp))
            }
            list.onAction = onAction
            try check(drags == 1, "drop only into a different folder")
            let fileMenu = list.menu(for: try event(original))
            let folderMenu = list.menu(for: try event(to))
            try check(["Rename", "Copy", "Paste", "Reveal in Finder", "Move to Trash…", "Show Git History"].allSatisfy {
                fileMenu?.item(withTitle: $0) != nil
            }, "file menu")
            guard let tailItem = fileMenu?.item(withTitle: "Monitor from End…") else {
                throw FileActionError("missing tail command")
            }
            let originalTab = controller.activeDocument
            fileMenu?.performActionForItem(at: fileMenu!.index(of: tailItem))
            let tail = controller.dataWindows.values.compactMap { $0 as? LogWindow }.first
            try check(tail?.tailURL == original && tail?.monitoring == true && controller.activeDocument === originalTab,
                      "file context menu opens independent tail")
            tail?.close()
            controller.window?.makeKeyAndOrderFront(nil)
            try check(folderMenu?.item(withTitle: "Monitor from End…") == nil, "tail action is only for files")
            try check(folderMenu?.item(withTitle: "New Folder…") != nil && folderMenu?.item(withTitle: "Show Git History")?.isEnabled == true,
                      "folder-specific menu")
            try check(list.menu(for: try event(root))?.item(withTitle: "Move to Trash…") == nil, "project root protected")
            func views(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap(views) }
            func folderPanel(_ url: URL) throws -> NSWindow {
                guard let menu = list.menu(for: try event(url)), let command = menu.item(withTitle: "Show Git History"),
                      command.isEnabled else { throw FileActionError("missing folder command") }
                menu.performActionForItem(at: menu.index(of: command))
                guard let window = controller.gitHistory.panels[url.standardizedFileURL]?.window else {
                    throw FileActionError("missing folder panel")
                }
                return window
            }
            let rootPanel = try folderPanel(root)
            let rootControls = views(rootPanel.contentView!)
            try check(wait {
                rootControls.compactMap { $0 as? NSTableView }.contains { $0.numberOfRows == 5 }
            }, "project root includes all commits")
            rootPanel.close()
            let directoryPanel = try folderPanel(folder)
            let folderControls = views(directoryPanel.contentView!)
            guard let paths = folderControls.first(where: { $0.identifier?.rawValue == "git.changedFiles" }) as? NSTableView,
                  let commits = folderControls.compactMap({ $0 as? NSTableView }).first(where: { $0 !== paths }),
                  let openFile = folderControls.first(where: { $0.identifier?.rawValue == "git.openFile" }) as? NSButton
            else { throw FileActionError("directory history controls") }
            let diffs = folderControls.compactMap { $0 as? NSTextView }.filter { !$0.isEditable }
            try check(wait { commits.numberOfRows == 4 && paths.numberOfRows == 1 &&
                diffs.contains { $0.string.contains("+    let retryLimit = 5") } }, "scoped working tree")
            try check(folderControls.first { $0.identifier?.rawValue == "git.commit" }?.isHidden == true,
                      "no bulk commit in directory mode")
            commits.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
            try check(wait { paths.numberOfRows == 2 && diffs.contains { $0.string.contains("+    let retryLimit = 3") } },
                      "revision has two changed files, first selected")
            if let path = ProcessInfo.processInfo.environment["LT_GIT_PREVIEW"] {
                directoryPanel.contentView?.layoutSubtreeIfNeeded()
                Preview.snapshot(window: directoryPanel, to: path, suffix: "-folder")
            }
            paths.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
            try check(wait { diffs.contains { $0.string.contains("+let delay = 3") } }, "switch per-file diff")
            paths.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            openFile.performClick(nil)
            try check(controller.gitHistory.panels[original.standardizedFileURL] != nil, "drill into single-file panel")
            directoryPanel.close()
            let idx = fileMenu!.indexOfItem(withTitle: "Show Git History")
            fileMenu?.performActionForItem(at: idx)
            guard let panel = controller.gitHistory.panels[original.standardizedFileURL]?.window,
                  let content = panel.contentView else { throw FileActionError("bundled panel") }
            let controls = views(content)
            let table = controls.compactMap { $0 as? NSTableView }.first
            let code = controls.compactMap { $0 as? NSTextView }.first { !$0.isEditable && !$0.isHiddenOrHasHiddenAncestor }
            try check(wait { table?.numberOfRows == 4 && code?.string.contains("+    let retryLimit = 5") == true },
                      "history rows and working changes")
            if let path = ProcessInfo.processInfo.environment["LT_GIT_PREVIEW"] {
                content.layoutSubtreeIfNeeded()
                Preview.snapshot(window: panel, to: path, suffix: "")
            }
            table?.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
            try check(wait { code?.string.contains("+    let retryLimit = 3") == true }, "historical patch")
            guard let mode = controls.compactMap({ $0 as? NSSegmentedControl }).first,
                  let filter = controls.compactMap({ $0 as? NSSearchField }).first else { throw FileActionError("panel controls") }
            mode.selectedSegment = 1
            _ = mode.sendAction(mode.action, to: mode.target)
            try check(wait {
                let fields = controls.compactMap { $0 as? NSTextView }
                return fields.contains { $0.string.contains("let retryLimit = 2") } &&
                    fields.contains { $0.string.contains("let retryLimit = 3") }
            }, "split diff compares parent with selected commit")
            if let path = ProcessInfo.processInfo.environment["LT_GIT_PREVIEW"] {
                content.layoutSubtreeIfNeeded()
                Preview.snapshot(window: panel, to: path, suffix: "-split")
            }
            mode.selectedSegment = 2
            _ = mode.sendAction(mode.action, to: mode.target)
            try check(wait { code?.string.hasPrefix("import Foundation") == true }, "historical file")
            filter.stringValue = "backoff"
            filter.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: filter))
            try check(table?.numberOfRows == 2, "filter by message")
            controller.showGitHistory(original)
            try check(controller.gitHistory.panels.count == 1, "reuse history panel")
            let manager = PluginManagerView()
            try check(!views(manager).contains { $0.identifier?.rawValue == "org.lightningtext.git-history" ||
                ($0 as? NSButton)?.title == "Git History" }, "no Git History setting")
            let click = try event(original)
            let editor = controller.activeEditorForPreview.menu(for: click)
            editor?.update()
            let menus = [list.menu(for: click), list.menu(for: try event(original, open: true)),
                         list.menu(for: try event(root)), list.menu(for: try event(folder)),
                         controller.tabBar(menuFor: 0), editor]
            try check(menus.allSatisfy { menu in
                guard let git = menu?.item(withTitle: "Show Git History") else { return false }
                return git.isEnabled && git.image == nil
            }, "all six Git menus remain enabled without icons despite a legacy opt-out")
            try check(controller.canCommitGitFile(original).boolValue, "legacy opt-out does not block saved files")
            panel.close()
            try check(controller.gitHistory.panels.isEmpty, "release closed panel")

            // Exercise the native Git sidebar against the disposable repository.
            try git("config", "user.name", "Test Author")
            try git("config", "user.email", "example@example.invalid")
            try git("config", "commit.gpgSign", "false")
            let remote = base.appendingPathComponent("test.git")
            try git("init", "-q", "--bare", remote.path)
            try git("remote", "add", "origin", remote.path)
            try git("push", "-uq", "origin", "HEAD:refs/heads/test-main")
            try check(sidebar.gitView == nil, "source control view is lazy")
            sidebar.gitButton.performClick(nil)
            guard let source = sidebar.gitView, let window = controller.window else { throw FileActionError("Git tab") }
            func control(_ id: String) -> NSView? { views(source).first { $0.identifier?.rawValue == "git." + id } }
            guard let changes = control("changes") as? NSTableView, let message = control("message") as? NSTextView,
                  let commit = control("commit") as? NSButton, let refresh = control("refresh") as? NSButton else {
                throw FileActionError("Git sidebar controls")
            }
            func action(_ name: String, row: Int) throws {
                guard changes.numberOfRows > row, let cell = changes.view(atColumn: 0, row: row, makeIfNecessary: true),
                      let button = views(cell).first(where: { $0.identifier?.rawValue == "git." + name }) as? NSButton
                else { throw FileActionError("Git button \(name)") }
                button.performClick(nil)
            }
            try check(wait { sidebar.showingGit && !source.isHidden && refresh.isEnabled && changes.numberOfRows == 2 },
                      "project repository loads working change")
            guard let pull = control("pull") as? NSButton, let push = control("push") as? NSButton,
                  let fetch = control("fetch") as? NSButton, let branch = control("branch") as? NSButton,
                  let commitMenu = control("commitMenu") as? NSButton else { throw FileActionError("sync controls") }
            try check(pull.title == "0" && push.title == "0" && pull.isEnabled && push.isEnabled && fetch.isEnabled,
                      "tracking counts and remote commands")
            fetch.performClick(nil)
            try check(wait { refresh.isEnabled && push.title == "0" }, "fetch preserves worktree")
            let size = window.contentView!.bounds.size
            window.setContentSize(window.minSize)
            window.contentView?.layoutSubtreeIfNeeded()
            try check(branch.frame.maxX <= pull.frame.minX && pull.frame.maxX <= push.frame.minX &&
                      push.frame.maxX <= fetch.frame.minX && source.bounds.contains(fetch.frame) &&
                      commit.frame.maxX <= commitMenu.frame.minX && source.bounds.contains(commit.convert(commit.bounds, to: source)) &&
                      changes.enclosingScrollView!.frame.height > 52 &&
                      message.bounds.width > 125 && sidebar.gitButton.frame.maxX < sidebar.closeButton.frame.minX,
                      "Git tab and controls fit the minimum window")
            window.setContentSize(size)
            window.contentView?.layoutSubtreeIfNeeded()
            message.string = "Update backoff from the sidebar"
            message.didChangeText()
            try check(!commit.isEnabled, "no implicit commit of unstaged files")
            let marks = GitLineMarks.compare("a\nold\nb\ngone\nc", "a\nnew\nb\nc\nd")
            try check(marks.added == IndexSet(integer: 4) && marks.changed == IndexSet(integer: 1) &&
                      marks.deleted == IndexSet(integer: 3), "line change kinds and removal boundary")
            try check(GitLineMarks.compare("first\nsecond", "first").deleted.contains(1) &&
                      GitLineMarks.compare("first", "").deleted.contains(0), "end and whole-file removals")
            try check(GitLineMarks.compare("a", String(repeating: "b", count: 262145)).isEmpty, "skip large buffers")
            try check(GitLineMarks.compare("", "a\nb\n").added == IndexSet(integersIn: 0..<2),
                      "new file skips synthetic final row")
            let editorView = controller.activeEditorForPreview
            try check(wait { editorView.gitLines?.marks.changed.contains(3) == true }, "gutter compares saved text with HEAD")
            editorView.insertText("// live\n", replacementRange: NSRange(location: 0, length: 0))
            try check(wait { editorView.gitLines?.marks.added.contains(0) == true }, "gutter includes unsaved input")
            controller.undo(nil)
            try check(wait { editorView.gitLines?.marks.added.isEmpty == true && !controller.activeDocument.isDirty },
                      "gutter updates after undo")
            let beforeEdit = controller.activeDocument.lineText(0)
            controller.activeDocument.insertText("// unsaved")
            try action("stage", row: 1)
            try check(!controller.canUpdateGitWorktree(root).boolValue, "worktree operations guard unsaved files")
            try check(refresh.isEnabled && !commit.isEnabled, "block staging a file with unsaved edits")
            controller.undo(nil)
            try check(!controller.activeDocument.isDirty && controller.activeDocument.lineText(0) == beforeEdit, "undo pending edit")
            let initialTabs = controller.tabs.count
            let originalDoc = controller.activeDocument
            func select(_ row: Int, pin: Bool = false) {
                changes.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                _ = changes.sendAction(pin ? changes.doubleAction : changes.action, to: changes.target)
            }
            func panes() -> [DiffTextView] {
                views(window.contentView!).compactMap { $0 as? DiffTextView }
            }
            func tool(_ id: String) -> NSButton? {
                views(window.contentView!).first { $0.identifier?.rawValue == "git.diff." + id } as? NSButton
            }
            func menu(_ row: Int) throws -> NSMenu {
                let rect = changes.rect(ofRow: row)
                let point = changes.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
                guard let event = NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [],
                    timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1),
                      let menu = changes.menu(for: event) else { throw FileActionError("change menu") }
                return menu
            }
            let actions = try menu(1)
            try check(["Open File", "Open Changes", "Stage Changes", "Discard Changes…", "Show Git History",
                       "Reveal in Finder", "Copy File Path"].allSatisfy { actions.item(withTitle: $0)?.isEnabled == true },
                      "working file menu")
            var cancelled = false
            let cancelDiscard = Timer(timeInterval: 0.05, repeats: true) { timer in
                guard NSApp.modalWindow != nil else { return }
                timer.invalidate()
                cancelled = true
                NSApp.stopModal(withCode: .alertFirstButtonReturn)
            }
            RunLoop.main.add(cancelDiscard, forMode: .modalPanel)
            actions.performActionForItem(at: actions.indexOfItem(withTitle: "Discard Changes…"))
            cancelDiscard.invalidate()
            try check(try cancelled && String(contentsOf: original, encoding: .utf8).contains("retryLimit = 5"), "cancel discard")
            try check(wait { refresh.isEnabled }, "ready after cancel")
            select(1)
            try check(wait { panes().count == 2 }, "single click shows side by side in main window")
            try check(!controller.isTextEditor && controller.tabs.count == initialTabs + 1 &&
                      panes()[0].string.contains("retryLimit = 3") && panes()[1].string.contains("retryLimit = 5") &&
                      panes().allSatisfy { !$0.isEditable && $0.activeChange != nil }, "read-only working comparison")
            try check(panes()[0].frame.width > 100 && panes()[1].frame.width > 100, "diff viewport has width")
            tool("layout")?.performClick(nil)
            try check(panes().count == 1 && panes()[0].string.contains("retryLimit = 3") &&
                      panes()[0].string.contains("retryLimit = 5") && !panes()[0].inlineNumbers.isEmpty, "inline old and new")
            tool("layout")?.performClick(nil)
            try check(panes().count == 2, "restore split")
            tool("stage")?.performClick(nil)
            try check(wait { commit.isEnabled && panes().isEmpty && tool("stage")?.isEnabled == false },
                      "toolbar stages and clears obsolete diff")
            select(1)
            try check(wait { panes().count == 2 && controller.tabs.last?.gitDiff?.group == "staged" },
                      "staged preview replaces working preview")
            try check(controller.tabs.count == initialTabs + 1 && panes()[0].string.contains("retryLimit = 3"), "reuse preview")
            select(1, pin: true)
            try check(controller.tabs.last?.gitDiff?.pinned == true, "double click pins diff")
            let extra = root.appendingPathComponent("New.txt")
            try "temporary\n".write(to: extra, atomically: true, encoding: .utf8)
            refresh.performClick(nil)
            try check(wait { refresh.isEnabled && changes.numberOfRows == 4 }, "new file alongside staging")
            select(3)
            select(1)
            select(3)
            try check(wait { panes().count == 2 && panes()[0].originalLines.isEmpty && panes()[1].string.hasPrefix("temporary") },
                      "rapid selection keeps only latest result")
            try check(controller.tabs.count == initialTabs + 2, "preserve pinned comparison")
            let lines = (0..<150).map { "unchanged \($0)" }
            let stagedText = lines.joined(separator: "\n")
            try stagedText.write(to: extra, atomically: true, encoding: .utf8)
            try git("add", "--", "New.txt")
            var changedLines = lines
            changedLines[45] = "first edit"
            changedLines[130] = "second edit"
            try changedLines.joined(separator: "\n").write(to: extra, atomically: true, encoding: .utf8)
            refresh.performClick(nil)
            try check(wait { refresh.isEnabled && changes.numberOfRows == 5 && panes().first?.activeChange?.lowerBound == 45 },
                      "refresh partial diff from index and jump to first change")
            try check(panes()[0].originalLines == lines && panes()[1].originalLines == changedLines,
                      "working comparison excludes staged content")
            tool("next")?.performClick(nil)
            try check(panes().allSatisfy { $0.activeChange?.lowerBound == 130 }, "next difference")
            tool("previous")?.performClick(nil)
            try check(panes().allSatisfy { $0.activeChange?.lowerBound == 45 }, "previous difference")
            panes()[0].enclosingScrollView?.contentView.scroll(to: NSPoint(x: 0, y: 200))
            try check(wait { panes().allSatisfy { abs($0.visibleRect.minY - 200) < 1 } }, "vertical scroll synchronized")
            tool("layout")?.performClick(nil)
            tool("next")?.performClick(nil)
            try check(panes().count == 1 && panes()[0].activeChange == 131..<133, "inline block navigation")
            try git("reset", "-q", "--", "New.txt")
            try Data(repeating: 65, count: 8193).write(to: extra)
            refresh.performClick(nil)
            try check(wait { refresh.isEnabled && panes().isEmpty && tool("layout")?.isEnabled == false &&
                             views(window.contentView!).compactMap { $0 as? NSTextField }.contains { $0.stringValue.contains("8 KiB") } },
                      "long line shows lightweight summary")
            controller.closeTab()
            try fm.removeItem(at: extra)
            refresh.performClick(nil)
            try check(wait { refresh.isEnabled && changes.numberOfRows == 2 && tool("file")?.isEnabled == true },
                      "restore pinned preview")
            tool("file")?.performClick(nil)
            try check(controller.activeDocument === originalDoc && panes().isEmpty, "open existing original")
            controller.closeTab(index: initialTabs)
            try action("open", row: 1)
            try check(controller.activeDocument === originalDoc && controller.tabs.count == initialTabs, "file icon opens original")
            try check(wait { commit.isEnabled }, "stage one file")
            try action("unstageAll", row: 0)
            try check(wait { refresh.isEnabled && !commit.isEnabled }, "unstage without discarding edits")
            try action("stageAll", row: 0)
            try check(wait { commit.isEnabled }, "stage group")
            sidebar.showFiles()
            controller.toggleSidebar()
            CommandCatalog.perform(id: "view.git", on: controller)
            try check(wait { commit.isEnabled && sidebar.gitView === source && window.firstResponder === changes &&
                message.string == "Update backoff from the sidebar" }, "Git command restores draft and focuses changes")
            window.makeFirstResponder(message)
            controller.showGitPanel(nil)
            try check(window.firstResponder === changes && commit.isEnabled && !message.string.isEmpty,
                      "repeated Git command refocuses changes without refreshing")
            let shortcut = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
            try check(!message.performKeyEquivalent(with: shortcut), "unfocused message leaves Command-Return to editor")
            func confirm(_ response: NSApplication.ModalResponse, keyboard: Bool = false) throws {
                var answered = false
                let timer = Timer(timeInterval: 0.05, repeats: true) { timer in
                    guard NSApp.modalWindow != nil else { return }
                    timer.invalidate()
                    answered = true
                    NSApp.stopModal(withCode: response)
                }
                RunLoop.main.add(timer, forMode: .modalPanel)
                if keyboard {
                    window.makeFirstResponder(message)
                    _ = window.performKeyEquivalent(with: shortcut)
                } else {
                    commit.performClick(nil)
                }
                timer.invalidate()
                try check(answered, "commit confirmation")
            }
            try confirm(.alertSecondButtonReturn, keyboard: true)
            try check(wait { commit.isEnabled && !message.string.isEmpty }, "cancel preserves selection and message")
            try confirm(.alertFirstButtonReturn)
            try check(wait { refresh.isEnabled && changes.numberOfRows == 0 && message.string.isEmpty },
                      "commit refreshes changes and clears the message")
            try git("diff", "--quiet", "HEAD", "--", "Sources/Metrics.swift")
            try check(push.title == "1" && pull.title == "0", "commit updates outgoing count")
            try check(wait { editorView.gitLines?.marks.isEmpty == true }, "commit clears gutter decorations")
            func syncAction(_ action: () -> Void, ready: () -> Bool) throws {
                var confirmed = false
                let timer = Timer(timeInterval: 0.04, repeats: true) { timer in
                    guard NSApp.modalWindow != nil else { return }
                    timer.invalidate()
                    confirmed = true
                    NSApp.stopModal(withCode: .alertFirstButtonReturn)
                }
                RunLoop.main.add(timer, forMode: .modalPanel)
                defer { timer.invalidate() }
                action()
                try check(wait { confirmed && refresh.isEnabled && ready() }, "sync confirmed and refreshed")
            }
            try syncAction({ push.performClick(nil) }, ready: { push.title == "0" })
            try syncAction({ pull.performClick(nil) }, ready: { pull.title == "0" })
            let example = base.appendingPathComponent("Notebook/Archive/Log.txt")
            try "Notes v2".write(to: example, atomically: true, encoding: .utf8)
            try git("add", "--", "Archive/Log.txt")
            refresh.performClick(nil)
            try check(wait { refresh.isEnabled && changes.numberOfRows == 2 }, "stage before combined action")
            message.string = "Commit and push"
            message.didChangeText()
            try syncAction({ _ = source.perform(NSSelectorFromString("commitAndPush")) },
                           ready: { message.string.isEmpty && push.title == "0" && changes.numberOfRows == 0 })
            try git("diff", "--quiet", "origin/test-main", "HEAD")
            branch.performClick(nil)
            func popoverControl(_ id: String) -> NSView? {
                NSApp.windows.compactMap(\.contentView).flatMap(views).first { $0.identifier?.rawValue == "git." + id }
            }
            try check(wait { popoverControl("branchSearch") != nil }, "searchable branch picker")
            guard let search = popoverControl("branchSearch") as? NSSearchField,
                  let create = popoverControl("createBranch") as? NSButton else { throw FileActionError("branch controls") }
            search.stringValue = "topic/ui"
            search.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: search))
            create.performClick(nil)
            try check(wait { refresh.isEnabled && branch.title.contains("topic/ui") && !pull.isEnabled && push.isEnabled },
                      "created and switched to unpublished branch")
            sidebar.showFiles()
            try check(source.isHidden && !sidebar.showingGit, "back to Files")

            controller.sidebarAction(.copy, at: original)
            try check(board.availableType(from: [.fileURL]) != nil, "copy to isolated pasteboard")
            controller.sidebarAction(.paste, at: folder)
            let duplicate = folder.appendingPathComponent("Metrics copy.swift")
            try check(wait { !controller.scanningProject && controller.projectFiles.contains { $0.url == duplicate } }, "paste a unique copy")
            try check(try Data(contentsOf: duplicate) == Data(contentsOf: original), "copy bytes")
            let doc = controller.activeDocument
            // The editor context menu above places the caret at the click.
            doc.selections.setPrimary(Selection.caret(0))
            doc.insertPastedText("// Local edit\n")
            try check(!controller.canCommitGitFile(original).boolValue, "block unsaved commit")
            var confirmations = 0
            func cancel(_ source: URL, _ destination: URL?) -> Bool { confirmations += 1; return false }
            try controller.changeSidebarItem(.move(to), at: original, confirm: cancel)
            try controller.changeSidebarItem(.trash, at: folder, confirm: cancel)
            try check(confirmations == 2 && fm.fileExists(atPath: original.path), "cancel move and trash")
            try reject("dirty folder deletion") {
                try controller.changeSidebarItem(.trash, at: folder) { _, _ in true }
            }
            try reject("duplicate name") {
                try controller.changeSidebarItem(.changeName(duplicate.lastPathComponent), at: original, confirm: cancel)
            }
            try reject("path escape") {
                try controller.changeSidebarItem(.changeName("../Escaped"), at: original, confirm: cancel)
            }
            try reject("move inside self") {
                try controller.changeSidebarItem(.move(folder), at: folder) { _, _ in true }
            }
            try controller.changeSidebarItem(.changeName("Revised"), at: folder, confirm: cancel)
            let revised = root.appendingPathComponent("Revised", isDirectory: true)
            let file = revised.appendingPathComponent("Metrics.swift")
            try check(doc.url == file && doc.isDirty && confirmations == 2 && doc.externalChange(beforeSaving: true) == nil,
                      "rename preserves dirty child without confirmation")
            try controller.changeSidebarItem(.move(to), at: file) { source, dest in
                confirmations += 1
                return source == file && dest == to
            }
            let moved = to.appendingPathComponent("Metrics.swift")
            try check(doc.url == moved && confirmations == 3 && !fm.fileExists(atPath: file.path), "confirmed move")
            try doc.save(to: moved)
            try check(try String(contentsOf: moved).hasPrefix("// Local edit") && !doc.isDirty, "save to new path")
            try check(wait { !controller.scanningProject && controller.projectFiles.contains { $0.url == moved } }, "refresh tree")
            let bin = base.appendingPathComponent("fixture-trash.swift")
            try controller.changeSidebarItem(.trash, at: moved, trash: { try fm.moveItem(at: $0, to: bin) }) {
                source, destination in source == moved && destination == nil
            }
            try check(wait { !controller.scanningProject && !controller.projectFiles.contains { $0.url == moved } } &&
                      !controller.tabs.contains { $0.document.url == moved } && fm.fileExists(atPath: bin.path),
                      "confirmed trash updates project and closes the clean tab")
            let outside = base.appendingPathComponent("outside", isDirectory: true)
            let link = root.appendingPathComponent("link", isDirectory: true)
            try fm.createDirectory(at: outside, withIntermediateDirectories: true)
            try fm.createSymbolicLink(at: link, withDestinationURL: outside)
            try reject("paste through symlink") { _ = try SidebarFiles.copy(bin, into: link, root: root) }
            try reject("rename across symlink") {
                try SidebarFiles.move(revised.appendingPathComponent(duplicate.lastPathComponent),
                                      to: link.appendingPathComponent("x"), root: root)
            }
            controller.open(urls: [bin])
            try check(controller.tabBar(menuFor: controller.tabs.firstIndex { $0.document.url == bin } ?? -1)?.item(withTitle: reveal)?.isEnabled == false,
                      "file outside the current tree disables reveal")
        } catch {
            print("file actions FAIL after \(passed): \(error.localizedDescription)")
            return 1
        }
        print("file actions: \(passed) passed")
        return 0
    }
}
