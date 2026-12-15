import AppKit

enum NavigationTest {
    static func run() -> Int32 {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.mainMenu = MainMenu.build(appName: "LightningText")
        SyntaxRegistry.register(DefaultSyntaxes.all)
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: directory) }
        var checks = 0, failures = 0
        func check(_ ok: Bool, _ label: String) {
            checks += 1
            if !ok { failures += 1; print("navigation FAIL \(label)") }
        }
        func wait(_ ready: () -> Bool) -> Bool {
            let limit = Date().addingTimeInterval(12)
            while !ready() && Date() < limit {
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            }
            return ready()
        }
        func panel(in view: NSView) -> OverlayPanelView? {
            if let panel = view as? OverlayPanelView { return panel }
            for subview in view.subviews {
                if let overlay = panel(in: subview) { return overlay }
            }
            return nil
        }
        let controller = MainWindowController()
        controller.showWindow(nil)
        guard let window = controller.window, let root = window.contentView else { return 1 }
        do {
            let files = ["A/config.json", "B/config.json"].map { directory.appendingPathComponent($0) }
            for file in files {
                try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data("{}".utf8).write(to: file)
            }
            controller.open(urls: files)
            check(wait { !controller.scanningProject }, "small folder scan")
            controller.selectTab(at: 0)
            controller.showGotoAnything(nil)
            guard let match = controller.overlayItems.firstIndex(where: { $0.detail.hasSuffix("/B") }) else { return 1 }
            controller.overlayDidChoose(controller.overlayItems[match], index: match)
            check(controller.activeDocument.url == files[1], "switch to B/config.json rather than A/config.json")
            for i in 1...15 {
                controller.newDocument()
                controller.activeDocument.insertPastedText("draft \(i)")
            }
            controller.showGotoAnything(nil)
            guard let overlay = panel(in: root) else { return 1 }
            func move(_ selector: Selector) {
                _ = overlay.control(overlay.field, textView: NSTextView(), doCommandBy: selector)
            }
            for _ in 0..<12 { move(#selector(NSResponder.moveDown(_:))) }
            check(overlay.visibleRange.contains(12) && overlay.firstVisible > 0, "keyboard scrolls past ninth row")
            if let path = ProcessInfo.processInfo.environment["LT_NAV_PREVIEW"] {
                window.setContentSize(NSSize(width: 730, height: 410))
                window.contentView?.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                Preview.snapshot(window: window, to: path, suffix: "")
            }
            move(#selector(NSResponder.insertNewline(_:)))
            check(controller.activeDocument.lineText(0) == "draft 11", "Enter chooses the exact untitled buffer")
            controller.showGotoAnything(nil)
            guard let wrapped = panel(in: root) else { return 1 }
            _ = wrapped.control(wrapped.field, textView: NSTextView(), doCommandBy: #selector(NSResponder.moveUp(_:)))
            check(wrapped.visibleRange.contains(16) && wrapped.selected == 16, "up wraps to visible final result")
            let row = wrapped.firstVisible + 1
            if let click = NSEvent.mouseEvent(with: .leftMouseDown, location: wrapped.convert(NSPoint(x: 20, y: 76), to: nil),
                modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                clickCount: 1, pressure: 1) {
                wrapped.mouseDown(with: click)
                check(controller.activeDocument === controller.tabs[row].document, "mouse hit after scroll")
            }
            controller.showCommandPalette(nil)
            guard let palette = panel(in: root) else { return 1 }
            let size = root.bounds.size
            let sidebarHidden = controller.sidebarForPreview.isHidden
            if sidebarHidden { controller.toggleSidebar() }
            window.setContentSize(window.minSize)
            root.layoutSubtreeIfNeeded()
            check(palette.superview?.bounds.contains(palette.frame) == true,
                  "palette fits beside the sidebar at minimum window size")
            window.setContentSize(size)
            if sidebarHidden { controller.toggleSidebar() }
            for _ in 0..<12 {
                _ = palette.control(palette.field, textView: NSTextView(), doCommandBy: #selector(NSResponder.moveDown(_:)))
            }
            check(palette.visibleRange.contains(12), "palette scrolls with selection")
            for (query, id) in [("terminal", "view.console"), ("终端", "view.console"), ("SSH", "file.ssh"), ("跨文件符号", "goto.projectSymbols"),
                                ("tail", "tools.tail"), ("快捷键", "help.shortcuts"), ("new window", "file.newWindow")] {
                controller.overlayDidChangeQuery(query)
                check(palette.items.first?.payload as? String == id, "command alias " + query)
            }
            controller.overlayDidChangeQuery("Format JSON")
            check(palette.firstVisible == 0 && palette.selected == 0 && palette.items.first?.title.contains("Format JSON") == true,
                  "filter resets selection and viewport")
            controller.overlayDidCancel()

            controller.newDocument()
            let doc = controller.activeDocument
            doc.insertPastedText("abC 中文 xYz")
            doc.selections.setMany([Selection(0, 3), Selection(7, 10)])
            func chord(_ second: String, keyCode: UInt16) {
                for (letter, code) in [("k", UInt16(40)), (second, keyCode)] {
                    if let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, characters: letter, charactersIgnoringModifiers: letter, isARepeat: false, keyCode: code) {
                        controller.activeEditorForPreview.keyDown(with: event)
                    }
                }
            }
            chord("u", keyCode: 32)
            check(doc.lineText(0) == "ABC 中文 XYZ", "Command-K Command-U uppercase")
            controller.undo(nil)
            check(doc.lineText(0) == "abC 中文 xYz", "one undo restores both selections")
            chord("l", keyCode: 37)
            check(doc.lineText(0) == "abc 中文 xyz", "Command-K Command-L lowercase")

            let src = directory.appendingPathComponent("Source", isDirectory: true)
            try fm.createDirectory(at: src.appendingPathComponent("node_modules"), withIntermediateDirectories: true)
            func write(_ name: String, _ text: String) throws {
                try Data(text.utf8).write(to: src.appendingPathComponent(name))
            }
            try write("Editor.swift", "final class Editor {\n    @objc private func saveFile() {}\n}\n")
            try write("API.ts", "/*\nexport class Comment {}\n*/\nexport class Client {}\nexport async function saveFile() {}\n")
            try write("remote.go", "func (s *Server) Listen() {}\n")
            try write("test.py", "async def 测试():\n  pass\n")
            try write("big.swift", String(repeating: " ", count: ProjectSymbols.fileLimit + 1))
            try write("invalid.js", "const bytes = '\0'")
            try write("node_modules/deps.js", "function forbidden() {}")
            let swift = src.appendingPathComponent("Editor.swift")
            controller.open(urls: [src, swift])
            controller.activeDocument.selections.setPrimary(.caret(0))
            controller.activeDocument.insertPastedText("struct Unsaved {}\n")
            controller.showProjectSymbols(nil)
            controller.overlayDidChangeQuery("savefile")
            check(wait { controller.overlayItems.count == 2 && controller.overlayItems.allSatisfy { $0.title == "saveFile" } },
                  "duplicate symbols in different files while scanning")
            controller.overlayDidChangeQuery("")
            check(wait { Set(controller.overlayItems.map(\.title)) == ["Editor", "saveFile", "Unsaved", "Listen", "Client", "测试"] },
                  "dirty buffer, Go receiver, Unicode, comments, dependencies and size cap")
            guard let chooser = panel(in: root) else { return 1 }
            check(chooser.summary.contains("2 skipped"), "oversize and binary files reported")
            if let path = ProcessInfo.processInfo.environment["LT_SYMBOL_PREVIEW"] {
                root.layoutSubtreeIfNeeded()
                Preview.snapshot(window: window, to: path, suffix: "")
            }
            try write("API.ts", "export class Client {}\n\nexport function saveFile() {}\n")
            controller.overlayDidChangeQuery("saveFile api.ts")
            check(wait { controller.overlayItems.count == 1 && controller.overlayItems[0].detail.hasSuffix("API.ts:5") },
                  "typing filters the same snapshot without rescanning")
            if let row = controller.overlayItems.first { controller.overlayDidChoose(row, index: 0) }
            check(wait { controller.overlayItems.first?.detail.hasSuffix("API.ts:3") == true } && controller.activeDocument.url == swift,
                  "changed source refreshes results before jumping")
            controller.overlayDidChangeQuery("saveFile api.ts")
            controller.overlayDidChangeQuery("saveFile SWIFT")
            check(wait { controller.overlayItems.count == 1 && controller.overlayItems.first?.detail.hasSuffix("Editor.swift:3") == true },
                  "last project query wins")
            if let row = controller.overlayItems.first { controller.overlayDidChoose(row, index: 0) }
            let offset = controller.activeDocument.lineStart(2) + 23
            check(controller.activeDocument.url == swift && controller.activeDocument.selections.primary == Selection(offset, offset + 8),
                  "select exact declaration in an unsaved buffer")
            try write("Later.rs", "pub async fn newFile() {}\n")
            controller.showProjectSymbols(nil)
            controller.overlayDidCancel()
            controller.showProjectSymbols(nil)
            controller.overlayDidChangeQuery("newFile")
            check(wait { controller.overlayItems.first?.title == "newFile" }, "fresh files after cancel and reopen")
            if let row = controller.overlayItems.first { controller.overlayDidChoose(row, index: 0) }
            check(controller.activeDocument.displayName == "Later.rs" && controller.activeDocument.selections.primary == Selection(13, 20),
                  "open another source at the declaration")
            let slow = src.appendingPathComponent("slow.swift")
            try write("slow.swift", "one\nlet abc = 0\n" + String(repeating: "// hello\n", count: 120_000))
            controller.openSource(slow, at: SourceLocation(line: 2, column: 5))
            check(wait { !controller.isOpeningFiles && controller.activeDocument.url == slow &&
                         controller.activeDocument.selections.primary == .caret(8) }, "asynchronous source jump")

            let big = directory.appendingPathComponent("big")
            try fm.createDirectory(at: big, withIntermediateDirectories: true)
            for i in 0..<8100 {
                let file = big.appendingPathComponent(String(format: "doc%04d.txt", i))
                try Data().write(to: file)
            }
            let project = MainWindowController()
            project.showWindow(nil)
            project.open(urls: [big.appendingPathComponent("doc0000.txt")])
            project.toggleSidebar()
            project.showGotoAnything(nil)
            check(wait { !project.scanningProject && project.overlayItems.count == 8100 }, "all 8100 files searchable while opening")
            check(project.projectFiles.count == 8100, "scan has no 8000-file cutoff")
            let list = project.sidebarForPreview.listForTesting
            check(list.rowCount == 8103, "sidebar lists all files plus two headers and one tab")
            project.overlayDidChangeQuery("nonexistent-file")
            check(wait { project.overlayItems.first?.title == "No matching files" }, "no match for large project")
            project.overlayDidChangeQuery("doc")
            project.overlayDidChangeQuery("doc8099")
            check(wait { project.overlayItems.first?.title == "doc8099.txt" }, "new query wins across background searches")
            if let hit = project.overlayItems.first {
                project.overlayDidChoose(hit, index: 0)
                check(project.activeDocument.displayName == "doc8099.txt", "open last result")
            }
            project.selectTab(at: 0)
            let rect = list.rowFrameForTesting(at: list.rowCount - 1)
            let endMenu = project.tabBar(menuFor: 1)
            let command = endMenu?.indexOfItem(withTitle: "Reveal in Sidebar") ?? -1
            if command >= 0 { endMenu?.performActionForItem(at: command) }
            check(command >= 0 && list.visibleRect.contains(rect.center) &&
                  list.selectedURL?.lastPathComponent == "doc8099.txt", "reveal scrolls to file 8100")
            project.selectTab(at: 0)
            list.scrollToVisible(rect)
            if let click = NSEvent.mouseEvent(with: .leftMouseDown, location: list.convert(rect.center, to: nil),
                modifierFlags: [], timestamp: 0, windowNumber: project.window!.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1) {
                list.mouseDown(with: click)
                list.mouseUp(with: click)
                check(project.activeDocument.displayName == "doc8099.txt", "click final sidebar file")
            }
        } catch {
            print("navigation FAIL \(error)")
            return 1
        }
        print("navigation: \(checks - failures)/\(checks) passed")
        return failures == 0 ? 0 : 1
    }
}
