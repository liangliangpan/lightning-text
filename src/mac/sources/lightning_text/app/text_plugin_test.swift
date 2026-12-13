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
            try start(0)
            try lib.update(id) { $0.grants = [] }
            wait()
            check(menu() == nil && text() == "xnew", "revocation while running")
            try lib.update(id) { $0.grants = ["text.edit"]; $0.enabled = false }
            check(menu() == nil, "disabled")
            try lib.update(id) { $0.enabled = true }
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
                            json.replacingOccurrences(of: "cmd+ctrl+b", with: "cmd+b"),
                            json.replacingOccurrences(of: "document", with: "all"),
                            json.replacingOccurrences(of: "unquote", with: "quote")] {
                try invalid.write(to: manifestURL, atomically: true, encoding: .utf8)
                check((try? pack(copy)) == nil, "invalid manifest")
            }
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
