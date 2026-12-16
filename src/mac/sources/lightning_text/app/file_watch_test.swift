import AppKit

/// Integration probe. Changes must arrive from the native event sources, never
/// from a test calling checkExternalChanges or activating the application.
enum FileWatchTest {
    static func run() -> Int32 {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.mainMenu = MainMenu.build(appName: "LightningText")
        SyntaxRegistry.register(DefaultSyntaxes.all)
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        var checks = 0, failures = 0
        func check(_ ok: Bool, _ message: String) {
            checks += 1
            if !ok { failures += 1; print("watch FAIL", message); fflush(stdout) }
        }
        var expectCancel = false
        let dismiss = Timer(timeInterval: 0.08, repeats: true) { _ in
            guard NSApp.modalWindow != nil else { return }
            check(expectCancel, "only the expected save conflict is presented")
            expectCancel = false
            NSApp.stopModal(withCode: .alertFirstButtonReturn)
        }
        RunLoop.main.add(dismiss, forMode: .modalPanel)
        defer { dismiss.invalidate() }
        func spin(_ time: Double) { RunLoop.main.run(until: Date().addingTimeInterval(time)) }
        func wait(_ ready: () -> Bool) -> Bool {
            let deadline = Date().addingTimeInterval(3)
            while !ready() && Date() < deadline { spin(0.02) }
            return ready()
        }
        func write(_ string: String, _ url: URL) throws { try Data(string.utf8).write(to: url, options: .atomic) }
        func outside(_ string: String, _ url: URL, preserve: Bool = false) throws {
            let child = Process()
            child.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            child.arguments = ["-c", """
                import os,sys
                from pathlib import Path
                f = Path(sys.argv[1])
                if sys.argv[3] == 'same':
                    s = f.stat()
                    f.write_text(sys.argv[2])
                    os.utime(f, ns=(s.st_atime_ns,s.st_mtime_ns))
                else:
                    tmp = f.with_suffix('.pending')
                    tmp.write_text(sys.argv[2])
                    os.replace(tmp, f)
                """, url.path, string, preserve ? "same" : "atomic"]
            try child.run()
            child.waitUntilExit()
            if child.terminationStatus != 0 { throw CocoaError(.fileWriteUnknown) }
        }
        func evaluate(_ view: NSView?, _ script: String) -> String {
            guard let view else { return "" }
            var result: String?
            let block: @convention(block) (AnyObject?, NSError?) -> Void = { item, _ in
                result = item as? String ?? ""
            }
            _ = view.perform(NSSelectorFromString("evaluateJavaScript:completionHandler:"), with: script, with: block)
            _ = wait { result != nil }
            return result ?? ""
        }

        do {
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            let file = root.appendingPathComponent("中文 1.txt")
            let other = root.appendingPathComponent("two.txt")
            let md = root.appendingPathComponent("readme.md")
            let bin = root.appendingPathComponent("bytes.bin")
            try write("one", file)
            try write("second", other)
            let win = MainWindowController(pasteboard: .withUniqueName())
            win.showWindow(nil)
            let bar = win.tabBarForPreview
            win.open(urls: [file])
            win.startWatchingFiles()
            let identity = win.activeDocument.pluginTabID
            try outside("two", file, preserve: true)
            check(wait { win.activeDocument.lineText(0) == "two" }, "cross-process same-size write with preserved mtime")
            try outside("three", file)
            check(wait { win.activeDocument.lineText(0) == "three" }, "external atomic replacement")
            let stable = win.activeDocument
            try write("three", file)
            spin(0.3)
            check(stable === win.activeDocument, "equal bytes leave undo and tab intact")
            try outside("four!", file, preserve: true)
            check(wait { win.activeDocument.lineText(0) == "four!" }, "rebind after equal-content replacement")
            for n in 0..<12 { try write("burst \(n)", file) }
            check(wait { win.activeDocument.lineText(0) == "burst 11" }, "rapid atomic replacements")
            let body = String(repeating: "A long line " + String(repeating: "x", count: 190) + "\n", count: 145)
            try write("A\n" + body, file)
            check(wait { win.activeDocument.lineCount > 120 }, "long document")
            let caret = win.activeDocument.offset(line: 32, column: 8)
            win.activeDocument.selections.setMany([Selection(0, 1), Selection(caret + 3, caret)], primary: 1)
            win.activeEditorForPreview.setScroll(y: 410, x: 140)
            let y = win.activeEditorForPreview.scrollY, x = win.activeEditorForPreview.scrollX
            try write("More\n" + body, file)
            check(wait { win.activeDocument.lineText(0) == "More" }, "update visible text")
            check(win.activeDocument.selections.items == [Selection(0,1), Selection(caret + 6, caret + 3)] &&
                  win.activeDocument.selections.primaryIndex == 1, "selection direction, line and column, multiple cursors")
            check(x > 0 && y > 0 && win.activeEditorForPreview.scrollX == x && win.activeEditorForPreview.scrollY == y,
                  "both scroll axes survive reload")
            check(win.activeDocument.pluginTabID == identity, "stable tab identity")
            win.open(urls: [other])
            try write("pending", file)
            check(wait { bar.tabs[0].changedOnDisk } && !bar.tabs[0].isDirty &&
                  win.tabs[0].document.lineText(0) == "More", "background badge without a buffer swap")
            win.selectTab(at: 0)
            check(wait { win.activeDocument.lineText(0) == "pending" && !bar.tabs[0].changedOnDisk }, "activate pending tab")
            win.performTabAction(.openRight, on: win.tabs[1])
            let responder = win.window?.firstResponder
            try write("split update", file)
            check(wait { win.split?.other?.document.lineText(0) == "split update" }, "unfocused visible split pane")
            check(win.activeDocument.url == other && win.window?.firstResponder === responder, "peer reload does not steal focus")
            try write("second updated", other)
            check(wait { win.activeDocument.lineText(0) == "second updated" } && win.split?.other?.document.url == file,
                  "focused split pane retains its peer")
            let left = win.tabs[0].document
            left.insertPastedText("draft ")
            win.documentDidChangeText(left)
            try write("conflict", file)
            check(wait { bar.tabs[0].changedOnDisk } && left.isDirty && left.lineText(0).contains("draft"), "unsaved peer remains intact")
            do { try left.save(); check(false, "overwrote external data") }
            catch DiskVersion.Change.modified { check(try String(contentsOf: file) == "conflict", "save blocks conflict") }
            try left.save(to: file, overwriteExternalChanges: true)
            win.refreshChromeForTesting()
            win.toggleSplit(nil)
            let input = win.activeEditorForPreview
            input.setMarkedText("中文", selectedRange: NSRange(location: 2, length: 0),
                                replacementRange: NSRange(location: NSNotFound, length: 0))
            try write("updated during IME", other)
            check(wait { win.activeDocument.pendingDiskChange != nil } && input.hasMarkedText(), "defer during composition")
            input.setMarkedText("", selectedRange: NSRange(location: 0, length: 0),
                                replacementRange: NSRange(location: NSNotFound, length: 0))
            check(wait { win.activeDocument.lineText(0) == "updated during IME" }, "resume after cancelling composition")
            win.activeDocument.insertPastedText("own ")
            win.documentDidChangeText(win.activeDocument)
            let mine = win.activeDocument
            win.saveDocument(nil)
            spin(0.3)
            check(!mine.isDirty && mine === win.activeDocument && mine.pendingDiskChange == nil, "own save is not external")
            try outside("next", other)
            check(wait { win.activeDocument.lineText(0) == "next" }, "watch after local atomic save")

            try fm.removeItem(at: file)
            check(wait { left.pendingDiskChange == .missing }, "missing background file is marked")
            check(try left.draft() != nil, "retain missing file in recovery")
            try write("restored", file)
            win.selectTab(at: 0)
            check(wait { win.activeDocument.lineText(0) == "restored" }, "recreated path")
            let link = root.appendingPathComponent("link.txt")
            try fm.createSymbolicLink(at: link, withDestinationURL: file)
            win.open(urls: [link])
            try write("target updated", file)
            check(wait { win.activeDocument.lineText(0) == "target updated" }, "symlink target replaced")
            try fm.removeItem(at: link)
            try fm.createSymbolicLink(at: link, withDestinationURL: other)
            check(wait { win.activeDocument.lineText(0) == "next" }, "retargeted symlink")
            try write("01234567", bin)
            win.open(urls: [bin])
            win.activeDocument.binary?.select(Selection(5,2))
            try write("abcdefg", bin)
            check(wait { win.activeDocument.binary?.data == Data("abcdefg".utf8) } &&
                win.activeDocument.binary?.selection == Selection(5,2), "binary bytes and selection")

            let paragraphs = String(repeating: "some text\n\n", count: 110)
            try write("# First\n\n" + paragraphs, md)
            win.open(urls: [md])
            win.tabBarDidTogglePreview()
            let view = win.preview?.view
            check(wait { evaluate(view, "document.querySelector('h1')?.textContent") == "First" }, "preview ready")
            _ = evaluate(view, "window.scrollTo(0,210);'ok'")
            try outside("# Second\n\n" + paragraphs, md)
            check(wait { evaluate(view, "document.querySelector('h1')?.textContent") == "Second" } &&
                  view === win.preview?.view && win.activeEditorForPreview.isHidden, "reuse visible preview and update HTML")
            check(evaluate(view, "String(window.scrollY)") == "210", "preview scroll restored")
            win.toggleSplit(nil)
            try write("# Third\n\n" + paragraphs, md)
            check(wait { evaluate(view, "document.querySelector('h1')?.textContent") == "Third" } &&
                  win.split?.source === win.activeDocument && win.split?.live?.view === view, "retain live preview split")
            win.activeDocument.insertPastedText("local ")
            win.documentDidChangeText(win.activeDocument)
            check(wait { evaluate(view, "String(document.body.textContent.includes('local'))") == "true" }, "live editing after reload")
            win.toggleSplit(nil)
            let subdir = root.appendingPathComponent("folder")
            let nested = subdir.appendingPathComponent("file.txt")
            try fm.createDirectory(at: subdir, withIntermediateDirectories: true)
            try write("copy", nested)
            win.open(urls: [nested])
            let copy = win.activeDocument
            win.newDocument()
            win.activeDocument.insertPastedText("remain active")
            win.documentDidChangeText(win.activeDocument)
            try fm.removeItem(at: subdir)
            check(wait { copy.pendingDiskChange == .missing }, "removed parent directory")
            win.performTabAction(.clean)
            check(win.tabs.contains { $0.document === copy }, "close unmodified protects the only remaining copy")
            try fm.createDirectory(at: subdir, withIntermediateDirectories: true)
            try write("back", nested)
            check(wait { copy.pendingDiskChange == .modified }, "watch rebinds after parent directory recreation")
            if let index = win.tabs.firstIndex(where: { $0.document === copy }) { win.selectTab(at: index) }
            check(wait { win.activeDocument.lineText(0) == "back" }, "restored parent and file")
            try checkPlugin(root, win, check, wait, evaluate) {
                expectCancel = true
                win.saveDocument(nil)
                check(!expectCancel, "cancel presented save conflict")
                expectCancel = false
            }
        } catch { print("watch FAIL", error); return 1 }
        print("file watch \(checks) checks, \(failures) failures")
        return failures == 0 ? 0 : 1
    }

    private static func checkPlugin(_ root: URL, _ win: MainWindowController,
                                    _ check: (Bool, String) -> Void, _ wait: (() -> Bool) -> Bool,
                                    _ evaluate: @escaping (NSView?, String) -> String,
                                    cancelSave: () -> Void) throws {
        let bundled = root.appendingPathComponent("catalog")
        let plugin = bundled.appendingPathComponent("org.example.note")
        try FileManager.default.createDirectory(at: plugin, withIntermediateDirectories: true)
        let manifest = #"""
        [{"id":"org.example.note","name":{"en":"Note"},"version":"1.0.0","apiVersion":2,"kind":"editor",
          "defaultEnabled":true,"entry":"index.html","document":{"extensions":["slnote"],"defaultExtension":"slnote","encoding":"utf-8"}}]
        """#
        try Data(manifest.utf8).write(to: bundled.appendingPathComponent("index.json"))
        try Data(#"<script src="editor.js"></script>"#.utf8).write(to: plugin.appendingPathComponent("index.html"))
        let js = """
        LT.register({
          open({text}) { window.note = text; window.events = [] },
          async snapshot({reason}) {
            events.push(reason)
            if (reason === 'checkpoint') window.elapsed = performance.now() - window.since
            if (window.reject) throw Error('WAIT')
            const text = note
            if (reason === 'save' && window.interrupt) {
              window.interrupt = false
              await new Promise(resolve => setTimeout(resolve, 10))
              note = 'newer edit'
              LT.changed()
            }
            return text
          },
          saved({revision}) { events.push('saved-' + revision) }
        })
        """
        try Data(js.utf8).write(to: plugin.appendingPathComponent("editor.js"))
        PluginLibrary.shared = PluginLibrary(directory: root.appendingPathComponent("plugins"), bundled: bundled)
        let file = root.appendingPathComponent("sample.slnote")
        try Data("start".utf8).write(to: file)
        win.open(urls: [file])
        func call(_ script: String) -> String { evaluate(win.activeWebEditor?.webView, script) }
        check(wait { win.activeWebEditor?.ready == true }, "loaded API v2 document")
        check(call("(() => {try {LT.requestSave()} catch(e) {return e.message}})()") == "PERMISSION_DENIED",
              "ordinary editors cannot request a host write")
        _ = call("note='edited';LT.changed();'done'")
        check(wait { win.tabBarForPreview.tabs.last?.isDirty == true }, "changed signals dirty immediately")
        win.saveDocument(nil)
        let saved = try String(contentsOf: file, encoding: .utf8)
        check(wait { call("events.join(',')").contains("save,saved-1") } && saved == "edited" &&
              !win.activeDocument.isDirty, "save requests snapshot and acknowledges written revision")
        _ = call("window.reject=true;note='pending';LT.changed();'done'")
        check(wait { win.activeDocument.isDirty }, "second dirty revision")
        let rejected: Void? = try? win.activeWebEditor?.flush()
        let unchanged = try String(contentsOf: file, encoding: .utf8)
        check(rejected == nil && win.activeDocument.isDirty && unchanged == "edited" &&
              !call("events.join(',')").contains("saved-2"), "failed snapshot does not clear dirty state or acknowledge")
        _ = call("window.reject=false;'done'")
        let draftURL = root.appendingPathComponent("draft.json")
        try win.saveSession(to: draftURL)
        let draft = try EditorSession.read(from: draftURL).entries.last?.draft
        check(draft?.text == "pending" && call("events.at(-1)") == "save" && win.activeDocument.isDirty,
              "session snapshot may request save without writing or acknowledging the document")
        try Data("remote".utf8).write(to: file, options: .atomic)
        cancelSave()
        let remote = try String(contentsOf: file, encoding: .utf8)
        check(remote == "remote" && win.activeDocument.isDirty && !call("events.join(',')").contains("saved-2"),
              "cancel preserves external bytes and dirty state without acknowledgement")
        try Data("edited".utf8).write(to: file, options: .atomic)
        _ = call("window.interrupt=true;'done'")
        win.saveDocument(nil)
        let latest = try String(contentsOf: file, encoding: .utf8)
        check(wait { call("events.join(',')").contains("saved-3") } && latest == "newer edit" && !win.activeDocument.isDirty,
              "async save uses the newest revision if input arrives during snapshot")
        _ = call("window.since=performance.now();events.length=0;note='temporary';LT.changed();note='newer edit';LT.changed();'done'")
        check(wait { call("events.at(-1)") == "checkpoint" && win.tabBarForPreview.tabs.last?.isDirty == false },
              "returning to saved content clears the dirty marker")
        check(call("String(window.elapsed >= 950 && events.join(',') === 'checkpoint')") == "true",
              "input burst produces one checkpoint after one second")
        try Data("outside".utf8).write(to: file, options: .atomic)
        check(wait { win.activeWebEditor?.ready == true && call("note") == "outside" }, "clean plug-in editor reloaded")

        let editor = win.activeWebEditor
        let document = win.activeDocument
        guard let index = win.tabs.firstIndex(where: { $0.document === document }) else {
            check(false, "editor still attached")
            return
        }
        _ = call("events.length=0;note='before hide';LT.changed();'done'")
        win.newDocument()
        func hidden(_ js: String) -> String { evaluate(editor?.webView, js) }
        check(wait { hidden("events.join(',')") == "hide" && document.webDocument?.content == "before hide" },
              "switching away captures pending input once")
        _ = hidden("note='background';LT.changed();LT.changed();'done'")
        RunLoop.main.run(until: Date().addingTimeInterval(2.35))
        check(hidden("events.join(',')") == "hide" && document.webDocument?.pending == true,
              "inactive page has no automatic checkpoint even after calling changed")
        win.selectTab(at: index)
        check(wait { document.webDocument?.content == "background" && call("events.join(',')") == "hide,checkpoint" },
              "reactivation captures the pending revision once")
        RunLoop.main.run(until: Date().addingTimeInterval(1.25))
        check(call("events.join(',')") == "hide,checkpoint", "no idle snapshots after reactivation")
    }
}
