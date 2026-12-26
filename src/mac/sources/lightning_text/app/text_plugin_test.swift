import AppKit

enum TextPluginTest {
    static func run() -> Int32 {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let lib = PluginLibrary(directory: root.appendingPathComponent("plugins"))
        PluginLibrary.shared = lib
        app.mainMenu = MainMenu.build(appName: "LightningText")
        SyntaxRegistry.register(DefaultSyntaxes.all)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let controller = MainWindowController(pasteboard: board)
        controller.showWindow(nil)
        guard let window = controller.window, let tools = app.mainMenu?.items.first(where: {
            $0.identifier == TextCommandMenu.toolsID
        })?.submenu else { print("TEXT FAIL missing Tools menu or window"); return 1 }
        var failures = 0, checks = 0
        func check(_ value: Bool, _ name: String) {
            checks += 1
            if !value { failures += 1; print("TEXT FAIL", name) }
        }
        func pack(_ source: URL) throws -> PluginLibrary.Package {
            let zip = root.appendingPathComponent("markdown_polish.zip")
            let process = Process()
            let mac = URL(fileURLWithPath: fm.currentDirectoryPath)
            let path = fm.fileExists(atPath: "src/mac/tools/pack_plugin.py") ? mac.appendingPathComponent("src/mac") : mac
            process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            process.arguments = [path.appendingPathComponent("tools/pack_plugin.py").path, source.path, zip.path]
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw PluginError.manifest }
            return try PluginLibrary.Package(url: zip)
        }
        func menu() -> NSMenu? { tools.item(withTitle: "Markdown Polish")?.submenu }
        func context(_ line: Int = 0, _ column: Int = 0) throws -> NSMenu {
            let editor = controller.activeEditorForPreview
            let point = editor.convert(editor.pointFor(line: line, column: column), to: nil)
            guard let event = NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1),
                let menu = editor.menu(for: event) else { throw PluginError.missing }
            return menu
        }
        func fromContext(_ index: Int, line: Int = 0, column: Int = 0) throws {
            guard let submenu = try context(line, column).item(withTitle: "Markdown Polish")?.submenu,
                  let item = submenu.item(at: index) else { throw PluginError.missing }
            check(item.keyEquivalent.isEmpty && controller.validateMenuItem(item), "context command enabled")
            submenu.performActionForItem(at: index)
            check(controller.textCommandBusy, "context command dispatched \(index)")
        }
        func start(_ index: Int, key: Bool = false) throws {
            guard let menu = menu(), let item = menu.item(at: index) else { throw PluginError.missing }
            item.target = controller
            menu.update()
            check(controller.validateMenuItem(item), "menu enabled")
            if key, let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command,.control],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: "\u{2}", charactersIgnoringModifiers: "b", isARepeat: false, keyCode: 11) {
                app.sendEvent(event)
            } else { menu.performActionForItem(at: index) }
            check(controller.textCommandBusy, "command dispatched \(index)")
        }
        func wait() {
            let deadline = Date().addingTimeInterval(6)
            while controller.textCommandBusy && Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            }
            check(!controller.textCommandBusy, "command finished")
        }
        do {
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            let repo = URL(fileURLWithPath: fm.currentDirectoryPath)
            let example = (fm.fileExists(atPath: "src/mac/tools/pack_plugin.py") ? repo : repo.deletingLastPathComponent().deletingLastPathComponent())
                .appendingPathComponent("plugins/examples/markdown_polish")
            let package = try pack(example)
            let id = package.manifest.id
            let panel = PluginOptionsPanel(plugin: InstalledPlugin(manifest: package.manifest), installing: true)
            check(panel.boxes.count == 1 && panel.grants.isEmpty, "opt in")
            panel.boxes["text.edit"]?.state = .on
            check(panel.grants == ["text.edit"] && panel.validateFields(), "explicit grant and settings")
            try lib.install(package, grants: panel.grants, values: panel.values)
            guard let installed = lib.enabled(id) else { print("TEXT FAIL install"); return 1 }
            check(!installed.pinned && lib.image(installed) == nil && lib.availableEditor(id) == nil, "no icon or file type")
            controller.newPlugin(id)
            check(controller.tabs.count == 1 && controller.isTextEditor, "no plug-in tab")
            check(menu()?.items.count == 4 && menu()?.items.first?.keyEquivalent == "b", "Tools bindings")
            check(PluginLibrary(directory: lib.directory).enabled(id)?.canOpen == true, "restore after relaunch")
            let doc = controller.activeDocument
            func text() -> String { doc.string(in: 0..<doc.length) }
            func set(_ value: String) {
                doc.perform([.init(range: 0..<doc.length, units: Array(value.utf16))])
                doc.selections.setPrimary(.caret(0))
                doc.endUndoGroup()
                window.makeFirstResponder(controller.activeEditorForPreview)
            }
            set("😀中 / abc")
            doc.selections.setMany([Selection(3, 0), Selection(6, 9)], primary: 1)
            try start(0, key: true); wait()
            check(text() == "> 😀中 / > abc", "shortcut and multi selection")
            try start(1); wait()
            check(text() == "😀中 / abc", "remove prefixes")
            controller.undo(nil)
            check(text() == "> 😀中 / > abc", "one undo")
            controller.undo(nil)
            check(text() == "😀中 / abc" && doc.selections.primaryIndex == 1, "undo all and restore primary")
            controller.redo(nil)
            check(text() == "> 😀中 / > abc", "redo")
            controller.undo(nil)
            try fromContext(0, column: 2); wait()
            check(text() == "> 😀中 / > abc" && doc.selections.primaryIndex == 1, "right-click secondary selection")
            set("a\u{60}b")
            doc.selections.setPrimary(Selection(0, 3))
            try start(2); wait()
            check(text() == "\u{60}\u{60}a\u{60}b\u{60}\u{60}", "backticks")
            let headings = "# A\n~~~\n# skip\n~~~\n## 中文\n## 中文\n"
            set(headings)
            try start(3); wait()
            check(text() == "- [A](#a)\n  - [中文](#中文)\n  - [中文](#中文-1)\n" + headings, "whole document")
            try lib.update(id) { $0.values = ["depth":.number(1)] }
            set(headings)
            try start(3); wait()
            check(text() == "- [A](#a)\n" + headings, "settings applied")
            set("Title old\n# New")
            doc.selections.setPrimary(Selection(9, 6))
            try fromContext(3, column: 7); wait()
            check(text() == "Title \n- [New](#new)\n\n# New", "replace old contents from context menu")
            controller.undo(nil)
            check(text() == "Title old\n# New" && doc.selections.primary == Selection(9, 6), "undo restores direction")
            let large = String(repeating: "a", count: TextPluginCommand.unitLimit + 1)
            set(large)
            doc.selections.setPrimary(Selection(0, 1))
            try start(0); wait()
            check(doc.length == large.utf16.count + 2 && doc.string(in: 0..<3) == "> a", "small selection on large file")
            let before = doc.generation
            try start(3); wait()
            check(doc.generation == before, "whole file size limit")
            set("new")
            controller.toggleHex(nil)
            check(!controller.canRunTextCommand, "hex editor blocked")
            controller.toggleHex(nil)
            check(controller.canRunTextCommand, "return to plain text")
            check(NSClassFromString("LTDiagramEditor") == nil, "no web runtime")
            set("new")
            try start(0)
            doc.insertTransient("x", at: 0)
            wait()
            check(text() == "xnew", "stale response")
            try start(0)
            doc.selections.setPrimary(.caret(2))
            wait()
            check(text() == "xnew", "changed selection")
            doc.selections.setPrimary(Selection(0, doc.length))
            try start(0)
            guard let expired = controller.activeTextCommand else { return 1 }
            controller.expireTextCommand(expired)
            check(!controller.textCommandBusy, "expired run releases menu")
            try start(0)
            controller.expireTextCommand(expired)
            check(controller.textCommandBusy, "old timeout cannot clear a later run")
            wait()
            check(text() == "> xnew", "late completion cannot apply an expired command")
            set("xnew")
            doc.selections.setPrimary(.caret(2))
            let oldMenu = try context(0, 2).item(withTitle: "Markdown Polish")?.submenu
            try fromContext(0, column: 2)
            try lib.update(id) { $0.grants = [] }
            wait()
            check(menu() == nil && text() == "xnew", "revocation while running")
            let revoked = try context()
            check(revoked.item(withTitle: "Markdown Polish") == nil, "revoked context menu removed")
            try lib.update(id) { $0.grants = ["text.edit"]; $0.enabled = false }
            check(menu() == nil, "disabled")
            try lib.update(id) { $0.enabled = true }
            oldMenu?.performActionForItem(at: 0)
            check(!controller.textCommandBusy, "detached menu cannot dispatch after reauthorization")
            try Data("LT.register({quote(v){v.insert(0,'bad')}})".utf8).write(to: lib.folder(installed).appendingPathComponent("commands.js"))
            try start(0); wait()
            check(text() == "xnew", "changed script rejected")
            try lib.uninstall(id)
            check(menu() == nil && lib.enabled(id) == nil, "uninstall")

            // Exercise failures using modified copies, never the published example.
            let copy = root.appendingPathComponent("copy")
            try fm.copyItem(at: example, to: copy)
            let manifestURL = copy.appendingPathComponent("manifest.json")
            let json = try String(contentsOf: manifestURL)
            for invalid in [json.replacingOccurrences(of: "text.edit", with: "network"),
                            json.replacingOccurrences(of: #""contextMenu": true"#, with: #""contextMenu": 1"#),
                            json.replacingOccurrences(of: #""apiVersion": 4"#, with: #""apiVersion": 3"#),
                            json.replacingOccurrences(of: "cmd+ctrl+b", with: "cmd+b"),
                            json.replacingOccurrences(of: "document", with: "all"),
                            json.replacingOccurrences(of: "unquote", with: "quote")] {
                try invalid.write(to: manifestURL, atomically: true, encoding: .utf8)
                check((try? pack(copy)) == nil, "invalid manifest")
            }
            let entry = copy.appendingPathComponent("commands.js")
            func writeScript(_ body: String) throws {
                try body.write(to: entry, atomically: true, encoding: .utf8)
            }
            let browser = PluginWebLink.openInBrowser
            var opened = [URL]()
            PluginWebLink.openInBrowser = { url, done in opened.append(url); done(true) }
            defer { PluginWebLink.openInBrowser = browser }
            try json.write(to: manifestURL, atomically: true, encoding: .utf8)
            try writeScript("""
            LT.register({
              quote() { LT.openWebLink('https://example.org/guide#start') },
              unquote(v) { v.insert(v.primary.start,'bad'); LT.openWebLink('file:///tmp/a') },
              code() { LT.openWebLink('https://example.org/'); LT.openWebLink('https://example.org/b') }
            })
            """)
            try lib.install(pack(copy), grants: ["text.edit"])
            set("unchanged")
            for index in [1, 2] {
                try start(index); wait()
                check(window.attachedSheet == nil && text() == "unchanged" && opened.isEmpty, "reject invalid link command")
            }
            try start(0); wait()
            guard let sheet = window.attachedSheet else { print("TEXT FAIL missing URL review"); return 1 }
            window.endSheet(sheet, returnCode: .alertFirstButtonReturn)
            let deadline = Date().addingTimeInterval(3)
            while (window.attachedSheet != nil || opened.isEmpty) && Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            }
            check(opened.map(\.absoluteString) == ["https://example.org/guide#start"] && text() == "unchanged",
                  "synchronous link-only command hands off after review")
            try lib.uninstall(id)
            let legacy = json.replacingOccurrences(of: #""apiVersion": 4"#, with: #""apiVersion": 3"#)
                .replacingOccurrences(of: #", "contextMenu": true"#, with: "")
            try legacy.write(to: manifestURL, atomically: true, encoding: .utf8)
            try writeScript("LT.register({quote(v){if(v.text===null && !v.scope) v.insert(v.primary.start,'v3')}})")
            try lib.install(pack(copy), grants: ["text.edit"])
            set("old")
            let legacyMenu = try context()
            check(legacyMenu.item(withTitle: "Markdown Polish") == nil, "v3 stays in Tools")
            try start(0); wait()
            check(text() == "v3old", "legacy command")
            try lib.uninstall(id)

            let partial = json.replacingOccurrences(of: #""cmd+ctrl+b", "contextMenu": true"#,
                                                    with: #""cmd+ctrl+b", "contextMenu": false"#)
            try partial.write(to: manifestURL, atomically: true, encoding: .utf8)
            try writeScript(#"""
            LT.register({
                quote(v) {
                    if (v.scope === "selection" && v.text === null && v.primary.text === "ab" &&
                        v.primary.startPosition.column === 3 && v.lineCount === 3)
                        v.replaceSelection(v.primaryIndex, "ok");
                },
                unquote(v) { v.insert(v.primary.start, "bad"); v.setText("bad"); },
                code(v) { v.insert(v.primary.start, "bad"); v.replaceSelection(99, "bad"); },
                contents(v) {
                    const s = v.primary, caret = v.selections[1];
                    if (v.scope !== "document" || v.text !== "😀ab\n中x\n" || v.size !== 8 ||
                        !v.isUntitled || !v.syntax || v.lineCount !== 3 || v.lineEnding !== "\r\n" ||
                        s.text !== "ab\n中" || s.isEmpty || s.start !== 2 || s.end !== 6 ||
                        s.startPosition.line !== 1 || s.startPosition.column !== 3 ||
                        s.endPosition.line !== 2 || s.endPosition.column !== 2 ||
                        s.anchorPosition !== s.endPosition || s.headPosition !== s.startPosition ||
                        !caret.isEmpty || caret.startPosition.line !== 3 || caret.endPosition.column !== 1)
                        throw Error("Wrong snapshot");
                    v.setText("first\r\nsecond");
                }
            });
            """#)
            try lib.install(pack(copy), grants: ["text.edit"])
            set("😀ab\n中x\n")
            doc.lineEnding = "\r\n"
            let partialMenu = try context().item(withTitle: "Markdown Polish")?.submenu
            check(partialMenu?.items.count == 3 && partialMenu?.items.first?.title == "Remove One Quote Level",
                  "per-command context opt-in")
            doc.selections.setMany([Selection(6, 2), .caret(8)], primary: 0)
            try fromContext(2, line: 1, column: 0); wait()
            check(text() == "first\nsecond", "v4 document snapshot and writeback")
            controller.undo(nil)
            check(text() == "😀ab\n中x\n" && doc.selections.count == 2, "undo whole-document write")
            doc.selections.setPrimary(Selection(2, 4))
            for index in [1, 2] {
                try start(index); wait()
                check(text() == "😀ab\n中x\n", "reject unauthorized or invalid write atomically")
            }
            try start(0); wait()
            check(text() == "😀ok\n中x\n", "selection positions without full text")
            try lib.uninstall(id)
            try json.replacingOccurrences(of: "cmd+ctrl+b", with: "cmd+ctrl+i")
                .write(to: manifestURL, atomically: true, encoding: .utf8)
            let script = """
            LT.register({
                quote(v) { v.insert(0, "outside"); },
                unquote(v) { v.replace(2, 4, "A"); v.erase(3, 4); },
                code(v) { v.insert(3, "split surrogate"); },
                contents(v) { while (true) {} }
            });
            """
            try script.write(to: copy.appendingPathComponent("commands.js"), atomically: true, encoding: .utf8)
            try lib.install(pack(copy), grants: ["text.edit"])
            check(menu()?.items.first?.keyEquivalent == "", "native binding wins")
            set("aa😀")
            doc.selections.setPrimary(Selection(2, 4))
            for index in 0...3 {
                try start(index); wait()
                check(text() == "aa😀", "atomic rejection or timeout \(index)")
            }
            try lib.uninstall(id)
        } catch { print("TEXT FAIL", error); return 1 }
        print("Text plugins:", checks, "checks,", failures, "failures")
        return failures == 0 ? 0 : 1
    }
}
