import AppKit

enum AdvancedEditingTest {
    static func run() -> Int32 {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.mainMenu = MainMenu.build(appName: "LightningText")
        SyntaxRegistry.register(DefaultSyntaxes.all)
        var checks = 0, failures = 0
        func check(_ ok: Bool, _ label: String) {
            checks += 1
            if !ok { failures += 1; print("advanced FAIL \(label)") }
        }
        func wait(_ predicate: () -> Bool) -> Bool {
            let deadline = Date().addingTimeInterval(10)
            while !predicate() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
            return predicate()
        }
        let board = NSPasteboard.withUniqueName()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: directory) }
        let controller = MainWindowController(pasteboard: board)
        controller.showWindow(nil)
        guard let window = controller.window else { return 1 }
        func key(_ text: String, modifiers: NSEvent.ModifierFlags, code: UInt16) {
            func bind(_ menu: NSMenu) {
                for item in menu.items {
                    if let sub = item.submenu { bind(sub) }
                    else if let action = item.action, controller.responds(to: action) { item.target = controller }
                }
            }
            bind(app.mainMenu!)
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)!
            check(app.mainMenu!.performKeyEquivalent(with: event), "shortcut \(text)")
        }
        let source = "{\n    \"nested\": {\n        \"text\": \"} [ escaped \\\"\",\n        \"array\": [\n            1,\n            2\n        ]\n    },\n    \"tail\": true\n}\nend"
        let doc = Document(string: source)
        doc.syntax = SyntaxRegistry.syntax(named: "JSON")
        controller.addTab(document: doc)
        let editor = controller.activeEditorForPreview
        editor.prepareFolds()
        let ranges = Folding.ranges(in: doc, tabSize: 4)
        check(ranges[0] == 1..<10 && ranges[1] == 2..<8 && ranges[3] == 4..<7, "nested JSON ignores string brackets")
        doc.selections.setPrimary(.caret(doc.lineStart(3)))
        let alpha = window.alphaValue
        key("[", modifiers: [.command, .option], code: 33)
        check(editor.rowCount == doc.lineCount - 3 && window.alphaValue == alpha, "fold shortcut keeps transparency")
        check(editor.offsetAtPoint(editor.pointFor(line: 7, column: 2)) == doc.offset(line: 7, column: 2), "hit testing after fold")
        let neighbor = editor.verticalNeighbor(from: doc.lineStart(3), rowDelta: 1, goalX: nil)
        check(neighbor.map { doc.lineIndex(for: $0.offset) } == 7, "down arrow skips hidden lines")
        doc.selections.setPrimary(.caret(doc.lineStart(5)))
        editor.afterEdit()
        check(editor.foldedLines.isEmpty, "goto hidden caret unfolds block")
        editor.fold(all: true)
        check(editor.rowCount == 2 && editor.foldedLines.count == 3, "fold all keeps opening line and tail")
        check(doc.string(in: 0..<doc.length) == source && !doc.isDirty, "folding leaves contents and undo untouched")
        key("]", modifiers: [.command, .option], code: 30)
        check(editor.rowCount == 5, "unfold outer keeps nested folds")
        editor.unfold(all: true)
        check(editor.rowCount == doc.lineCount, "unfold all")
        editor.fold(at: 1)
        let settings = SettingsStore.shared.settings
        SettingsStore.shared.mutate { $0.wordWrap = true }
        window.setContentSize(NSSize(width: 500, height: 400))
        check(editor.rowCount > 0 && editor.offsetAtPoint(editor.pointFor(line: 8, column: 4)) == doc.offset(line: 8, column: 4),
              "folding combines with wrap and hit testing")
        editor.unfold(all: true)
        SettingsStore.shared.mutate { $0.wordWrap = settings.wordWrap }
        editor.fold(at: 0)
        doc.insertPastedText("edited")
        editor.afterEdit()
        check(editor.foldedLines.isEmpty && editor.rowCount == doc.lineCount, "editing invalidates folded offsets")
        doc.undoLast()
        check(doc.string(in: 0..<doc.length) == source, "text undo after folding")
        let python = Document(string: "def run():\n\tif ready:\n\t\tprint('}')\n\treturn 1\nend")
        python.syntax = SyntaxRegistry.syntax(named: "Python")
        let pythonFolds = Folding.ranges(in: python, tabSize: 4)
        check(pythonFolds[0] == 1..<4 && pythonFolds[1] == 2..<3, "Python indentation and tabs")
        let swift = Document(string: "func f() {\n // }\n let s = \"{\"\n}\n")
        swift.syntax = SyntaxRegistry.syntax(named: "Swift")
        check(Folding.ranges(in: swift, tabSize: 4)[0] == 1..<4, "code ignores comments and quoted braces")
        check(Folding.indentColumns(" \t  x", tabSize: 4) == 6, "mixed indentation stops")
        let rectangular = Document(string: "alpha\nbravo\nx\n中文😀abc")
        controller.addTab(document: rectangular)
        let grid = controller.activeEditorForPreview
        func mouse(_ type: NSEvent.EventType, _ line: Int, _ column: Int) {
            let point = NSPoint(x: grid.pointFor(line: 0, column: column).x, y: grid.pointFor(line: line, column: 0).y)
            let event = NSEvent.mouseEvent(with: type, location: grid.convert(point, to: nil),
                modifierFlags: .option, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            switch type {
            case .leftMouseDown: grid.mouseDown(with: event)
            case .leftMouseDragged: grid.mouseDragged(with: event)
            default: grid.mouseUp(with: event)
            }
        }
        mouse(.leftMouseDown, 0, 1)
        mouse(.leftMouseDragged, 2, 4)
        mouse(.leftMouseUp, 2, 4)
        check(rectangular.selections.items == [Selection(1, 4), Selection(7, 10), .caret(13)], "rectangle clamps short lines")
        rectangular.insertPastedText("Q")
        check(rectangular.lineText(0) == "aQa" && rectangular.lineText(1) == "bQo" && rectangular.lineText(2) == "xQ", "column typing edits each row")
        rectangular.undoLast()
        check(rectangular.lineText(0) == "alpha" && rectangular.lineText(1) == "bravo", "one undo restores column edit")
        let repeats = Document(string: "中文😀 中文😀 aaaa")
        controller.addTab(document: repeats)
        repeats.selections.setPrimary(Selection(0, 4))
        let repeatView = controller.activeEditorForPreview
        check(repeatView.occurrenceRanges(in: 0..<repeats.length) == [5..<9], "Unicode occurrence highlighting")
        repeats.selections.setPrimary(Selection(repeats.length + 1, repeats.length - 1))
        check(repeatView.occurrenceRanges(in: 0..<repeats.length).isEmpty, "ignore stale selection during redraw")
        repeats.selections.setPrimary(.caret(0))
        check(repeatView.occurrenceRanges(in: 0..<repeats.length).isEmpty, "no occurrence highlight without selection")
        let guides = Document(string: "\t\tvalue")
        controller.addTab(document: guides)
        let guideView = controller.activeEditorForPreview
        check(guideView.indentGuidePositions(line: 0).count == 2, "tab indent guides")
        do {
            let fm = FileManager.default
            try fm.createDirectory(at: directory.appendingPathComponent("nested"), withIntermediateDirectories: true)
            try fm.createDirectory(at: directory.appendingPathComponent("node_modules"), withIntermediateDirectories: true)
            let file = directory.appendingPathComponent("one.txt")
            let other = directory.appendingPathComponent("nested/two.txt")
            try Data("needle Needle needles\n中文😀 needle".utf8).write(to: file)
            try Data("needle".utf8).write(to: other)
            try Data("needle".utf8).write(to: directory.appendingPathComponent("node_modules/skip.txt"))
            try Data([0, 1, 2, 3]).write(to: directory.appendingPathComponent("raw.bin"))
            try Data("中文 needle".data(using: Document.gb18030)!).write(to: directory.appendingPathComponent("gbk.txt"))
            let expression = try ProjectSearch.expression("needle", regex: false, caseSensitive: false, wholeWord: true)
            let result = ProjectSearch.search(root: directory, snapshots: [], expression: expression, cancelled: { false })
            check(result.hits.count == 5 && result.scanned == 3 && result.skipped == 1, "recursive search skips dependencies and binary")
            check(result.hits.contains { $0.line == 2 && $0.column == 6 }, "UTF16 columns after emoji")
            check(result.hits.contains { $0.source.title == "nested/two.txt" }, "relative paths")
            let strict = try ProjectSearch.expression("^needle", regex: true, caseSensitive: true, wholeWord: false)
            check(ProjectSearch.search(root: directory, snapshots: [], expression: strict, cancelled: { false }).hits.count == 2,
                  "regex anchors and case")
            do {
                _ = try ProjectSearch.expression("[", regex: true, caseSensitive: true, wholeWord: false)
                check(false, "invalid regex rejected")
            } catch { check(true, "invalid regex rejected") }
            let cancelled = ProjectSearch.search(root: directory, snapshots: [], expression: expression, cancelled: { true })
            check(cancelled.scanned == 0 && cancelled.hits.isEmpty, "cancelled search stops")
            let unsaved = SearchSource(id: "draft", url: file, title: "one.txt", text: "unsaved needle")
            let overlaid = ProjectSearch.search(root: directory, snapshots: [unsaved], expression: expression, cancelled: { false })
            check(overlaid.hits.filter { $0.source.url == file }.count == 1 &&
                  overlaid.hits.contains { $0.source.id == "draft" }, "open unsaved buffer replaces disk contents")
            controller.open(urls: [file])
            controller.activeDocument.insertPastedText("draft ")
            key("F", modifiers: [.command, .shift], code: 3)
            guard let search = controller.projectSearch else { return 1 }
            search.root = directory
            search.query.stringValue = "needle"
            search.wordButton.state = .on
            search.startSearch()
            check(wait { !search.searching } && search.result.hits.count == 5, "search window asynchronous results")
            if let hit = search.result.hits.first(where: { $0.source.url == file }) {
                check(controller.openSearchHit(hit) == nil && controller.activeDocument.selections.primary.start == 6,
                      "result jumps to unsaved selection")
                controller.activeDocument.insertPastedText("changed")
                check(controller.openSearchHit(hit) != nil, "stale results do not select wrong content")
            } else { check(false, "missing open file result") }
            search.query.stringValue = "["
            search.regexButton.state = .on
            search.startSearch()
            check(!search.searching && search.status.stringValue.contains("Invalid"), "invalid regex in window")
            search.query.stringValue = "needle"
            search.startSearch()
            search.cancelSearch()
            RunLoop.main.run(until: Date().addingTimeInterval(0.15))
            check(!search.searching && search.status.stringValue.contains("cancelled"), "cancel discards late results")
            search.regexButton.state = .off
            search.startSearch()
            check(wait { !search.searching }, "restart after cancel")
            if let path = ProcessInfo.processInfo.environment["LT_ADVANCED_PREVIEW"], let panel = search.window {
                panel.displayIfNeeded()
                Preview.snapshot(window: panel, to: path, suffix: "-search")
                controller.selectTab(at: 1)
                editor.fold(at: 1)
                window.displayIfNeeded()
                Preview.snapshot(window: window, to: path, suffix: "-fold")
            }
            search.close()
            let markdown = directory.appendingPathComponent("images.md")
            let imageDir = directory.appendingPathComponent("assets")
            try fm.createDirectory(at: imageDir, withIntermediateDirectories: true)
            let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8,
                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            try bitmap.representation(using: .png, properties: [:])!.write(to: imageDir.appendingPathComponent("tiny.png"))
            let markdownText = "![image](assets/tiny.png) needle"
            try Data(markdownText.utf8).write(to: markdown)
            let raw = SearchSource(id: markdown.path, url: markdown, title: "images.md", text: markdownText)
            let markdownHit = ProjectSearchHit(source: raw, range: (markdownText as NSString).range(of: "needle"),
                line: 1, column: 26, preview: markdownText)
            check(controller.openSearchHit(markdownHit) == nil && controller.activeRich?.selectedRange() == NSRange(location: 2, length: 6),
                  "disk Markdown search maps offsets past inline image")
            search.root = directory.appendingPathComponent("nested")
            check(search.result.hits.isEmpty, "changing scope clears old results")
            let large = directory.appendingPathComponent("large.txt")
            fm.createFile(atPath: large.path, contents: Data())
            let handle = try FileHandle(forWritingTo: large)
            try handle.truncate(atOffset: UInt64(ProjectSearch.fileLimit + 1))
            try handle.close()
            let limitCheck = ProjectSearch.search(root: directory, snapshots: [], expression: expression, cancelled: { false })
            check(!limitCheck.hits.contains { $0.source.url == large } && limitCheck.skipped >= 2, "large files skipped and reported")
            check(limitCheck.omissions.contains { $0.url == large && $0.reason == .size } &&
                  limitCheck.omissions.contains { $0.reason == .binary }, "skip reasons")
            search.root = directory
            search.whereField.stringValue = "<open folders>"
            search.query.stringValue = "LT-unique"
            search.startSearch()
            check(wait { !search.searching } && search.largeFiles.state == .off && !search.skipped.isHidden, "skip count is actionable")
            search.skipped.performClick(nil)
            search.largeFiles.performClick(nil)
            let count = ProcessInfo.processInfo.environment["LT_SEARCH_100"] == "1" ? 100 : 17
            let block = Data(String(repeating: String(repeating: "x", count: 126) + "\r\n", count: 8192).utf8)
            let output = try FileHandle(forWritingTo: large)
            for _ in 0..<count { try output.write(contentsOf: block) }
            try output.write(contentsOf: Data("汉😀 LT-unique\n".utf8))
            try output.close()
            search.startSearch()
            check(wait { !search.searching } && search.result.hits.count == 1 && !search.replaceButton.isEnabled,
                  "opt-in search returns a read-only match")
            guard let last = search.result.hits.first else { return 1 }
            check(last.line == count * 8192 + 1 && last.column == 5 && last.source.text.isEmpty,
                  "UTF-16 coordinates and bounded hit content")
            search.results.activate(row: 1)
            check(wait { !controller.isOpeningFiles } && controller.activeDocument.url == large &&
                  controller.activeDocument.selections.primary.start == last.range.location, "navigate to last line")
            let openSnapshot = search.snapshots(try SearchScope("<open files>", root: directory))
            let streamedTab = ProjectSearch.search(root: nil, snapshots: openSnapshot,
                expression: try ProjectSearch.expression("LT-unique", regex: false, caseSensitive: true, wholeWord: false),
                singleLine: true, cancelled: { false })
            check(streamedTab.hits.first?.range == last.range && streamedTab.hits.first?.source.buffer == nil &&
                  streamedTab.hits.first?.source.generation != nil, "open buffer search has bounded results")
            try fm.removeItem(at: large)
            let sample = Data(repeating: 97, count: ProjectSearch.blockSize - 1)
            let writer = try FileHandle(forWritingTo: {
                fm.createFile(atPath: large.path, contents: nil)
                return large
            }())
            try writer.write(contentsOf: sample)
            try writer.write(contentsOf: Data("😀\r\n".utf8))
            try writer.write(contentsOf: Data(repeating: 98, count: ProjectSearch.blockSize - 7))
            try writer.write(contentsOf: Data(" 汉😀word-END!\r\n".utf8))
            for _ in 0..<31 { try writer.write(contentsOf: sample) }
            try writer.close()
            let literal = try ProjectSearch.expression("汉😀word-END", regex: false, caseSensitive: false, wholeWord: true)
            let boundary = ProjectSearch.search(root: directory, snapshots: [], expression: literal,
                includeLarge: true, singleLine: true, cancelled: { false })
            check(boundary.hits.count == 1 && boundary.hits[0].line == 2 &&
                  boundary.hits[0].column == ProjectSearch.blockSize - 5 &&
                  boundary.hits[0].range.location == 2 * ProjectSearch.blockSize - 4, "UTF8 split, CRLF and whole word across blocks")
            let guarded = ProjectSearch.search(root: directory, snapshots: [], expression: literal, includeLarge: true, cancelled: { false })
            check(guarded.needsFullSearch, "no silent full-file fallback")
            var visits = 0
            _ = ProjectSearch.search(root: directory, snapshots: [], expression: literal, includeLarge: true, singleLine: true) {
                visits += 1; return visits > 80
            }
            check(visits >= 81 && visits < 100, "cancel mid-block")
            let many = SearchSource(id: "many", url: nil, title: "many", text: String(repeating: "needle\n", count: 10002))
            let bounded = ProjectSearch.search(root: directory, snapshots: [many], expression: expression, cancelled: { false })
            check(bounded.hits.count == 10_000 && bounded.limited, "result limit reported")
        } catch { check(false, error.localizedDescription) }
        print("advanced: \(checks - failures)/\(checks) passed")
        return failures == 0 ? 0 : 1
    }
}
