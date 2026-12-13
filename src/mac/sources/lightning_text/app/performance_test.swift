import AppKit

enum PerformanceTest {
    static func run() -> Int32 {
        NSApplication.shared.setActivationPolicy(.accessory)
        SyntaxRegistry.register(DefaultSyntaxes.all)
        var failures = 0, checks = 0
        func check(_ ok: Bool, _ label: String) {
            checks += 1
            if !ok { failures += 1; print("performance FAIL \(label)") }
        }

        // Compare edits in both directions across the movable gap, including
        // immutable snapshots held by asynchronous readers.
        var buffer = GapBuffer(string: "alpha\n中文😀\nomega\n")
        var expected = buffer.units
        var lines = LineIndex(units: expected)
        var seed: UInt64 = 0x739ca1
        func random(_ limit: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1
            return Int((seed >> 32) % UInt64(max(1, limit)))
        }
        var matched = true
        for _ in 0..<2000 {
            let before = buffer, beforeUnits = expected
            let start = random(expected.count + 1)
            let removed = random(min(12, expected.count - start) + 1)
            let added = (0..<random(8)).map { _ in [UInt16(10), 9, 97, 98, 20013][random(5)] }
            buffer.remove(start..<(start + removed)); buffer.insert(added, at: start)
            lines.adjust(offset: start, removed: removed, inserted: added)
            expected.replaceSubrange(start..<(start + removed), with: added)
            if buffer.units != expected || before.units != beforeUnits || lines.starts != LineIndex(units: expected).starts {
                matched = false; break
            }
            let a = random(expected.count + 1), b = random(expected.count + 1)
            let range = min(a, b)..<max(a, b)
            if buffer.substring(range) != String(decoding: expected[range], as: UTF16.self) { matched = false; break }
        }
        check(matched, "2000 gap/index edits agree with reference and preserve snapshots")

        let controller = MainWindowController()
        controller.showWindow(nil)
        guard let window = controller.window else { return 1 }
        window.setContentSize(NSSize(width: 900, height: 600))
        func render(_ editor: EditorView) {
            if let rep = editor.bitmapImageRepForCachingDisplay(in: editor.bounds) {
                editor.cacheDisplay(in: editor.bounds, to: rep)
            }
        }
        let long = Document(string: String(repeating: "a", count: 10 * 1024 * 1024))
        controller.addTab(document: long)
        let editor = controller.activeEditorForPreview
        render(editor)
        check(editor.maximumShapedRunForTesting < 8192 && editor.cachedPositionsForTesting < 8192,
              "10 MiB line shapes only visible text and keeps bounded positions")
        check(long.characterCount == long.length, "long ASCII character count")
        for _ in 0..<30 { editor.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0)) }
        check(long.characterCount == 10 * 1024 * 1024 + 30, "incremental long-line statistics")
        long.endUndoGroup(); long.undoLast(); editor.afterEdit()
        check(long.characterCount == 10 * 1024 * 1024, "long-line undo restores count")
        long.redoLast(); editor.afterEdit()
        check(long.characterCount == 10 * 1024 * 1024 + 30, "long-line redo restores count")
        long.selections.setPrimary(.caret(long.length)); editor.scrollToCaret(); render(editor)
        let endPoint = editor.pointFor(line: 0, column: long.length)
        check(editor.offsetAtPoint(endPoint) == long.length, "far-end click maps to the full UTF-16 offset")
        check(editor.cachedPositionsForTesting < 20_000 && editor.maximumShapedRunForTesting < 8192,
              "far-end scrolling retains sparse geometry and bounded shaping")
        long.selections.setPrimary(.caret(0)); editor.scrollToCaret()
        editor.insertText("👨‍👩‍👧‍👦e\u{301}", replacementRange: NSRange(location: NSNotFound, length: 0))
        check(long.characterCount == 10 * 1024 * 1024 + 32, "ASCII fast path falls back for composed Unicode")
        let saved = FileManager.default.temporaryDirectory.appendingPathComponent("long-line-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: saved) }
        do {
            try long.save(to: saved)
            let reopened = try Document.load(url: saved)
            check(reopened.characterCount == long.characterCount && reopened.buffer.units == long.buffer.units,
                  "long-line save/reopen preserves the complete Unicode contents")
        } catch { check(false, "long-line save/reopen: \(error)") }

        let text = String(repeating: "ab\t中文", count: 1200)
        let unicode = Document(string: text)
        controller.addTab(document: unicode)
        let u = controller.activeEditorForPreview
        for column in [0, 1, 1023, 1024, 1025, 2047, unicode.length] {
            unicode.selections.setPrimary(.caret(column)); u.scrollToCaret()
            check(u.offsetAtPoint(u.pointFor(line: 0, column: column)) == column, "sparse Unicode/tab hit testing at \(column)")
        }
        SettingsStore.shared.mutate { $0.wordWrap = true }
        check(u.rowCount > 1, "long lines still support word wrap")
        for column in [0, 1023, 1024, 2048, unicode.length] {
            unicode.selections.setPrimary(.caret(column)); u.scrollToCaret()
            check(u.offsetAtPoint(u.pointFor(line: 0, column: column)) == column, "wrapped Unicode/tab hit testing at \(column)")
        }
        render(u)
        unicode.selections.setPrimary(Selection(0, unicode.length))
        render(u)
        check(unicode.selectedCharacterCount == text.count, "wrapped select-all retains complete contents")
        SettingsStore.shared.mutate { $0.wordWrap = false }

        let json = Document(string: "[\n" + String(repeating: "{\"a\": [1, 2], \"b\": \"{ignored}\"},\n", count: 12_000) + "{}\n]\n")
        json.syntax = SyntaxRegistry.syntax(named: "JSON")
        let folds = Folding.ranges(in: json, tabSize: 4)
        check(folds[0] == 1..<(json.lineCount - 1) && folds.count == 1, "streaming JSON folding ignores string braces")
        check(json.cachedTokenCountForTesting == 0, "fold analysis does not retain document token objects")
        let originalTokens = json.tokens(forLine: 1).tokens.map { "\($0.start):\($0.end):\($0.role.rawValue)" }
        for line in 0..<json.lineCount { _ = json.tokens(forLine: line) }
        check(json.cachedTokenCountForTesting <= 32_768, "syntax cache stays bounded after visiting the whole file")
        check(json.tokens(forLine: 1).tokens.map { "\($0.start):\($0.end):\($0.role.rawValue)" } == originalTokens,
              "evicted syntax tokens reproduce identical highlighting")
        var calls = 0
        let cancelled = Folding.ranges(in: json, tabSize: 4) { calls += 1; return calls > 5 }
        check(cancelled.isEmpty && calls == 6, "fold analysis cancels between lines")
        let huge = Document(string: String(repeating: "a", count: Document.syntaxLineLimit + 1) + "\n{\n1\n}\n")
        huge.syntax = SyntaxRegistry.syntax(named: "JSON")
        check(huge.tokens(forLine: 0).tokens.isEmpty && Folding.ranges(in: huge, tabSize: 4)[1] == 2..<4,
              "oversized-line fallback preserves subsequent normal folds")

        controller.addTab(document: json)
        let jsonEditor = controller.activeEditorForPreview
        render(jsonEditor)
        json.insertText(" "); jsonEditor.afterEdit(); render(jsonEditor)
        let deadline = Date().addingTimeInterval(10)
        while jsonEditor.foldAnalysisGenerationForTesting != json.generation && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        check(jsonEditor.foldAnalysisGenerationForTesting == json.generation, "debounced folds finish for the current generation")
        window.orderOut(nil)
        print("performance: \(checks - failures)/\(checks) passed")
        return failures == 0 ? 0 : 1
    }
}
