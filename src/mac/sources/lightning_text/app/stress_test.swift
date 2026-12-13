import AppKit

enum StressTest {
    static func run() -> Int32 {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        SyntaxRegistry.register(DefaultSyntaxes.all)
        app.mainMenu = MainMenu.build(appName: "LightningText")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let c = MainWindowController(pasteboard: .withUniqueName())
        c.showWindow(nil)
        var failures = 0, checks = 0
        func check(_ value: Bool, _ name: String) {
            checks += 1
            if !value { failures += 1; print("stress FAIL", name) }
        }
        func wait(_ condition: () -> Bool) -> Bool {
            let deadline = Date().addingTimeInterval(12)
            while !condition() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
            return condition()
        }
        do {
            if let work = ProcessInfo.processInfo.environment["LT_STRESS_WRITER"] {
                let root = URL(fileURLWithPath: work)
                guard root.lastPathComponent.hasPrefix("writer-"), root.deletingLastPathComponent().lastPathComponent.count == 36 else { return 1 }
                let session = RecoveryStore(url: root.appendingPathComponent("state.json"))
                let data = root.appendingPathComponent("atomic.txt")
                let record = String(repeating: "写入🧪", count: 5000)
                for n in 0..<400 {
                    let string = "v\(n)\n" + record + "\nv\(n)"
                    let file = Document(string: string)
                    try file.save(to: data)
                    let scratch = Document(string: "")
                    scratch.perform([.init(range: 0..<0, units: Array(string.utf16))])
                    let entry = EditorTab(document: scratch, host: c)
                    try session.flush(EditorSession(tabs: [entry], activeIndex: 0, root: nil))
                }
                return 0
            }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent("large.log")
            let record = String(repeating: "x", count: 120) + "needle!\n"
            let text = String(repeating: record, count: 32768)
            try Data(text.utf8).write(to: file)
            c.open(urls: [file])
            check(c.isOpeningFiles, "returns immediately")
            c.cancelPendingOpens()
            c.open(urls: [file, file])
            c.newFile(nil)
            let other = c.activeDocument
            check(wait { !c.isOpeningFiles } && c.activeDocument === other, "no focus theft")
            check(c.tabs.filter { $0.document.url == file }.count == 1, "deduplicate opens")
            c.open(urls: [file])
            let doc = c.activeDocument
            check(doc.url == file && doc.buffer.compactASCII && doc.lineCount == 32769, "paged bytes and line table")
            let original = doc.buffer
            let startup = MainWindowController(pasteboard: .withUniqueName())
            let resume = folder.appendingPathComponent("async-session.json")
            doc.selections = SelectionSet([Selection(125,129)])
            try c.saveSession(to: resume)
            try startup.restoreSession(from: resume)
            check(startup.isOpeningFiles, "clean large session file loads in background")
            check(try startup.snapshot().entries.contains { $0.path == file.path }, "checkpoint preserves pending restore")
            check(wait { !startup.isOpeningFiles } && startup.activeDocument.selections.primary == Selection(125,129),
                  "asynchronous restore keeps selection")
            doc.selections = SelectionSet([.caret(0)])
            let unicodeURL = folder.appendingPathComponent("unicode.txt")
            let unicode = Data(String(repeating: "有中文的日志🙂 abc\n", count: 30000).utf8)
            try unicode.write(to: unicodeURL)
            let mixed = try Document.load(url: unicodeURL)
            check(try mixed.encodedText() == unicode, "Unicode memory path lossless")
            try mixed.enterHex()
            check(mixed.binary?.data == unicode && !mixed.isDirty, "Unicode mode comparison by digest")
            let bom = Data([0xef,0xbb,0xbf]) + Data(text.utf8)
            let withBOM = Document.decode(bom, url: nil)!
            check(try withBOM.encodedText() == bom && withBOM.lineText(0).hasSuffix("needle!"), "paged BOM")
            for i in 0..<80 {
                let pos = (i * 16384 + 16383) % doc.length
                doc.perform([.init(range: pos..<(pos+2), units: Array("中🙂\n".utf16))])
                check(doc.string(in: pos..<(pos+4)) == "中🙂\n", "cross page edit")
                doc.undoLast()
                check(doc.length == text.utf16.count && doc.lineCount == 32769, "undo page")
            }
            check(doc.string(in: 0..<doc.length) == text && original.substring(0..<original.count) == text, "immutable snapshot")
            var pages = GapBuffer(ascii: Data("hello".utf8))
            _ = pages.remove(0..<5)
            pages.insert(Array((String(repeating: "a", count: 16383) + "🧪").utf16), at: 0)
            check(pages.substring(16383..<16385) == "🧪", "split surrogate")
            var copyOfPages = pages
            check(copyOfPages.remove(16382..<16385) == Array("a🧪".utf16) && copyOfPages.count == 16382, "bulk page removal")
            check(pages.simpleColumns(0..<16383) && !pages.simpleColumns(0..<16385), "wrap across an edited page")
            let tabbed = GapBuffer(ascii: Data((String(repeating: "a", count: 16384) + "\tend").utf8))
            check(tabbed.simpleColumns(0..<16384) && !tabbed.simpleColumns(16380..<16388), "wrap across a tab stop")
            doc.selections.setPrimary(Selection.caret(0))
            c.showIncrementalFind(nil)
            func query(_ text: String, regex: Bool = false) {
                c.findPanel?.options = SearchOptions(regex: regex)
                c.findPanel?.searchField.stringValue = text
                c.findPanel?.notify()
            }
            query("missing")
            query("Neee")
            query("NEEDLE")
            check(wait { c.largeFind.result?.count == 32768 }, "only latest async search arrives")
            check(doc.selections.primary == Selection(120, 126), "incremental selection on first hit")
            let scans = c.largeFind.scans
            c.findNextAction(nil)
            c.findPreviousAction(nil)
            check(c.largeFind.scans == scans && c.largeFind.result?.runCount == 1, "cached navigation, compressed runs")
            doc.perform([.init(range: 120..<126, units: Array("changed".utf16))])
            c.documentDidChangeText(doc)
            check(wait { c.largeFind.result?.count == 32767 }, "invalidated on edit")
            query("(?=needle)", regex: true)
            check(wait { c.largeFind.result?.count == 32767 }, "zero length regex")
            let previousEditor = c.activeEditorForPreview
            let sourceIndex = c.tabs.firstIndex(where: { $0.document === doc })!
            c.addTab(document: Document(string: "next"))
            check(previousEditor.findMatches.isEmpty && c.largeFind.result == nil, "inactive tab drops index")
            c.selectTab(at: sourceIndex)
            query("needle")
            c.findNextAction(nil)
            c.hideFindPanel()
            check(c.largeFind.pendingStep == nil && c.largeFind.key == nil, "escape cancels pending step")
            let hits = FindIndex.scan(buffer: original, query: "!\nx", search: try TextSearch("!\nx", options: SearchOptions()),
                                       scopes: nil, cancelled: { false }, preview: { _ in })
            check(hits.count == 32767, "chunk boundary and newline")
            let dest = folder.appendingPathComponent("roundtrip.txt")
            let session = folder.appendingPathComponent("stress.json")
            let small = Document(string: "")
            c.addTab(document: small)
            let store = RecoveryStore(url: session)
            for i in 0..<120 {
                let fragment = "第\(i)行 ☕️\n"
                small.perform([.init(range: small.length..<small.length, units: Array(fragment.utf16))])
                try small.save(to: dest)
                let copy = try Document.load(url: dest)
                check(copy.string(in: 0..<copy.length) == small.string(in: 0..<small.length), "atomic save")
                small.perform([.init(range: 0..<0, units: [65])])
                let snap = try EditorSession(tabs: [c.tabs.last!], activeIndex: 0, root: nil)
                try store.flush(snap)
                let restored = try EditorSession.read(from: session).entries.first?.restore()
                check(restored?.isDirty == true && restored?.length == small.length, "dirty recovery")
            }
            try Data("external".utf8).write(to: dest, options: .atomic)
            do { try small.save(); check(false, "conflict rejected") } catch {}
            check(try String(contentsOf: dest, encoding: .utf8) == "external" && small.isDirty, "external bytes safe")
            var drafts: [EditorTab] = []
            for n in 0..<500 {
                let d = Document(string: "")
                d.perform([.init(range: 0..<0, units: Array(("note \(n)\n" + record).utf16))])
                drafts.append(EditorTab(document: d, host: c))
            }
            try store.flush(EditorSession(tabs: drafts, activeIndex: 307, root: nil))
            let begin = ProcessInfo.processInfo.systemUptime
            try c.restoreSession(from: session)
            print("500 drafts restore ms", (ProcessInfo.processInfo.systemUptime-begin)*1000)
            check(c.tabs.count == 500 && c.activeDocument.tabTitle == "note 307", "restore active draft")
            check(c.tabs.filter { $0.loadedEditor != nil }.count == 1, "lazy editor views")
            check(c.tabs.filter { $0.document.deferredDraft != nil }.count >= 499, "hidden text remains deferred")
            try c.saveSession(to: session)
            check(try EditorSession.read(from: session).entries[400].draft?.text == "note 400\n"+record, "deferred draft persisted")
            c.selectTab(at: 400)
            check(c.activeDocument.lineText(0) == "note 400", "lazy materialization")
            // Kill only our isolated child while it alternates actual document
            // saves and recovery checkpoints. Both files must be whole revisions.
            for iteration in 0..<4 {
                let root = folder.appendingPathComponent("writer-\(iteration)")
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                let child = Process()
                child.executableURL = Bundle.main.executableURL
                child.arguments = ["--stresstest"]
                child.environment = ProcessInfo.processInfo.environment.merging(["LT_STRESS_WRITER":root.path]) { _, v in v }
                try child.run()
                let file = root.appendingPathComponent("atomic.txt")
                let state = root.appendingPathComponent("state.json")
                let ready = wait { FileManager.default.fileExists(atPath: state.path) || !child.isRunning }
                usleep(useconds_t(4000 + 13000 * iteration))
                let interrupted = child.isRunning
                if interrupted { kill(child.processIdentifier, SIGKILL) }
                child.waitUntilExit()
                check(ready && interrupted, "interrupted writer during stress")
                let raw = try String(contentsOf: file, encoding: .utf8)
                let resumed = try EditorSession.read(from: state).entries.first?.draft?.text ?? ""
                for value in [raw,resumed] {
                    let lines = value.components(separatedBy: "\n")
                    check(lines.count == 3 && lines[0] == lines[2] && lines[1] == String(repeating: "写入🧪", count: 5000), "whole version after kill")
                }
            }
            for iteration in 0..<5 {
                weak var web: NSView?
                weak var wrapper: WebEditorView?
                autoreleasepool {
                    c.newPlugin(PluginLibrary.mapID)
                    guard let editor = c.activeWebEditor, wait({ editor.ready }) else { check(false, "load plug-in"); return }
                    wrapper = editor
                    web = editor.webView
                    if iteration % 2 == 0, let view = web {
                        let content = c.activeDocument.webDocument?.content
                        editor.diagramView(view, event: ["event": "error"])
                        editor.diagramView(view, event: ["event": "changed", "revision": 99])
                        check(!editor.ready && editor.webView == nil && c.activeDocument.webDocument?.content == content, "failure detaches stale web view")
                    }
                    c.closeTab()
                    check(editor.webView == nil, "close releases page immediately")
                }
                check(wait { web == nil && wrapper == nil }, "web view and host released")
            }
        } catch { print("stress FAIL", error); return 1 }
        print("stress", checks, "checks,", failures, "failures")
        return failures == 0 ? 0 : 1
    }
}
