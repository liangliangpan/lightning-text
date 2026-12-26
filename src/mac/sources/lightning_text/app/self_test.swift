import Foundation

enum SelfTest {
    static func run() {
        var failures = 0

        func check(_ condition: Bool, _ message: String) {
            if !condition {
                print("FAIL: \(message)")
                failures += 1
            }
        }

        // Gap buffer
        var buffer = GapBuffer(string: "hello world")
        buffer.insert(Array(" cruel".utf16), at: 5)
        check(buffer.substring(0..<buffer.count) == "hello cruel world", "insert middle")
        buffer.remove(5..<11)
        check(buffer.substring(0..<buffer.count) == "hello world", "remove middle")
        buffer.insert(Array("!".utf16), at: 0)
        check(buffer.substring(0..<buffer.count) == "!hello world", "insert at start")
        buffer.remove((buffer.count - 1)..<buffer.count)
        check(buffer.substring(0..<buffer.count) == "!hello worl", "remove at end")

        // Line index vs full rebuild
        let doc = Document(string: "one\ntwo\nthree\nfour")
        check(doc.lineCount == 4, "line count \(doc.lineCount)")
        check(doc.lineText(1) == "two", "line text")
        doc.perform([Document.EditRequest(range: 3..<3, units: Array("\ninserted".utf16))])
        check(doc.lineText(1) == "inserted", "inserted line: \(doc.lineText(1))")
        check(doc.lineText(2) == "two", "line after insert: \(doc.lineText(2))")
        var rebuilt = LineIndex(units: doc.buffer.units)
        check(rebuilt.starts == doc.lineIndex.starts, "incremental index matches rebuild")

        // Delete across lines
        doc.perform([Document.EditRequest(range: 0..<8, units: [])])
        rebuilt = LineIndex(units: doc.buffer.units)
        check(rebuilt.starts == doc.lineIndex.starts, "index after cross-line delete: \(rebuilt.starts) vs \(doc.lineIndex.starts)")

        // Undo / redo
        let doc2 = Document(string: "abc")
        doc2.selections.setPrimary(Selection.caret(3))
        doc2.insertText("d")
        doc2.endUndoGroup()
        check(doc2.string(in: 0..<doc2.length) == "abcd", "typing")
        doc2.undoLast()
        check(doc2.string(in: 0..<doc2.length) == "abc", "undo: \(doc2.string(in: 0..<doc2.length))")
        doc2.redoLast()
        check(doc2.string(in: 0..<doc2.length) == "abcd", "redo")

        // Word motion
        let doc3 = Document(string: "let alpha = beta + gamma")
        doc3.selections.setPrimary(Selection.caret(4))
        doc3.moveCaret(.wordRight, extend: false)
        check(doc3.selections.primary.head == 9, "word right -> \(doc3.selections.primary.head)")
        doc3.moveCaret(.wordLeft, extend: false)
        check(doc3.selections.primary.head == 4, "word left -> \(doc3.selections.primary.head)")

        // Multi-cursor insert
        let doc4 = Document(string: "aaa\nbbb\nccc")
        doc4.selections.setMany([Selection.caret(0), Selection.caret(4), Selection.caret(8)])
        doc4.insertText("X")
        check(doc4.string(in: 0..<doc4.length) == "Xaaa\nXbbb\nXccc", "multi insert: \(doc4.string(in: 0..<doc4.length))")

        // Undo of multi-cursor insert is one step
        doc4.undoLast()
        check(doc4.string(in: 0..<doc4.length) == "aaa\nbbb\nccc", "multi undo")
        check(!doc4.isDirty, "undo to initial state clears the dirty flag")
        doc4.redoLast()
        check(doc4.string(in: 0..<doc4.length) == "Xaaa\nXbbb\nXccc", "multi redo in original order")
        check(doc4.selections.items.map(\.head) == [1, 6, 11], "multi insert caret positions")
        doc4.markSaved()
        doc4.insertPastedText("!\r\n")
        check(doc4.selections.items.map(\.head) == [3, 10, 17], "multi paste positions")
        doc4.undoLast()
        check(!doc4.isDirty, "saved revision restored")
        doc4.undoLast()
        check(doc4.isDirty, "before the saved revision")
        doc4.redoLast()
        check(!doc4.isDirty, "redo to saved revision")
        doc4.undoLast()
        doc4.insertText("Z")
        check(doc4.isDirty && !doc4.undo.canRedo, "new edit after undo cannot reuse saved revision")

        let deletion = Document(string: "A👨‍👩‍👧‍👦BCD")
        deletion.selections.setPrimary(.caret(1))
        deletion.deleteForward()
        deletion.deleteForward()
        check(deletion.lineText(0) == "ACD", "forward delete grapheme and following character")
        deletion.undoLast()
        check(deletion.lineText(0) == "A👨‍👩‍👧‍👦BCD", "undo coalesced forward deletes")
        deletion.selectAll()
        deletion.smartBackspace()
        check(deletion.length == 0, "backspace deletes a selection")
        deletion.insertText("a\nb\nc")
        deletion.selections.setPrimary(.caret(0))
        deletion.moveLines(by: 1)
        check(deletion.string(in: 0..<deletion.length) == "b\na\nc", "swap preserves following newline")
        deletion.selections.setPrimary(.caret(deletion.length))
        deletion.duplicateLines()
        check(deletion.selections.primary.head == deletion.length, "duplicate at end preserves caret")
        deletion.sortUniqueLines()
        check(deletion.string(in: 0..<deletion.length) == "a\nb\nc", "sort and unique")

        let separated = Document(string: "x\nb\nb\nx\n")
        separated.selections = SelectionSet([Selection(0, 1), Selection(6, 7)])
        separated.sortUniqueLines()
        check(separated.string(in: 0..<separated.length) == "x\nb\nb\nx\n" && !separated.isDirty &&
              separated.selections.count == 2, "sort skips unselected lines without creating a no-op edit")
        let original = "z\nz\na\n保留\n保留\nc\nb\nb"
        let blocks = Document(string: original)
        let originalSelections = SelectionSet([Selection(0, 6), Selection(blocks.length, blocks.lineStart(5))], primary: 1)
        blocks.selections = originalSelections
        blocks.sortUniqueLines()
        let sorted = "a\nz\n保留\n保留\nb\nc"
        check(blocks.string(in: 0..<blocks.length) == sorted && blocks.selections.count == 2 &&
              blocks.selections.primary.start == blocks.lineStart(4) && blocks.selections.primary.end == blocks.length,
              "independent sort blocks track offsets, primary selection and final newline")
        blocks.undoLast()
        check(blocks.string(in: 0..<blocks.length) == original && blocks.selections.items == originalSelections.items,
              "one undo restores both sorted blocks")
        blocks.redoLast()
        check(blocks.string(in: 0..<blocks.length) == sorted && blocks.selections.count == 2, "redo both sorted blocks")

        let testFile = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do {
            defer { try? FileManager.default.removeItem(at: testFile) }
            for bytes in [Data([0xFF, 0xFE, 65, 0, 13, 0, 10, 0]), Data([0xFE, 0xFF, 0, 90]),
                          Data([0xEF, 0xBB, 0xBF, 97, 13, 98]), Data("中文\r\n".utf8)] {
                try bytes.write(to: testFile)
                let loaded = try Document.load(url: testFile)
                try loaded.save()
                check(try Data(contentsOf: testFile) == bytes, "encoding and line break round trip")
            }
            for size in [199_999, 200_000, 200_001, 300_000] {
                let bytes = Data((String(repeating: "x", count: size) + "\r\nB\r\n").utf8)
                try bytes.write(to: testFile)
                let loaded = try Document.load(url: testFile)
                loaded.insertPastedText("Z")
                try loaded.save()
                check(try Data(contentsOf: testFile) == Data("Z".utf8) + bytes, "long first line preserves CRLF at \(size)")
            }
            let prefix = String(repeating: "中", count: 70_000)
            for ending in ["\n", "\r", "\r\n"] {
                check(Document.detectLineEnding(prefix + ending + "B" + ending) == ending, "long Unicode line ending")
            }
        } catch {
            check(false, "file round trip \(error)")
        }

        // Token caching consistency
        SyntaxRegistry.register(DefaultSyntaxes.all)
        let doc5 = Document(string: "func f() { /* hi\n there */ return 1 }", url: nil)
        doc5.syntax = SyntaxRegistry.syntax(named: "Swift")
        let t0 = doc5.tokens(forLine: 0)
        let t1 = doc5.tokens(forLine: 1)
        check(!t1.tokens.isEmpty, "multiline comment continuation tokenized")
        check(t0.endState != 0, "block comment state carried")

        let mermaid = SyntaxRegistry.syntax(forURL: URL(fileURLWithPath: "/flow.MMD"))
        check(mermaid.name == "Mermaid" && mermaid.lineComment == "%%", "Mermaid syntax and line comments")
        func highlighted(_ line: String, _ text: String, _ role: TokenRole) -> Bool {
            let range = (line as NSString).range(of: text)
            return mermaid.tokenize(line: line, startState: 0).tokens.contains {
                $0.role == role && $0.range == range.location..<NSMaxRange(range)
            }
        }
        check(highlighted("flowchart LR", "flowchart", .keyword) &&
              highlighted("flowchart LR", "LR", .constant) &&
              highlighted("stateDiagram-v2", "stateDiagram-v2", .keyword), "Mermaid headers and directions")
        let edge = "A[开始🚀] -->|是| B{继续} %% comment"
        check(highlighted(edge, "[开始🚀]", .string) && highlighted(edge, "-->", .operatorTok) &&
              highlighted(edge, "|是|", .string) && highlighted(edge, "%% comment", .comment),
              "Mermaid labels, edges and comments use UTF-16 offsets")
        check(highlighted("Alice->>Bob: Hello", "->>", .operatorTok) &&
              highlighted(#""50%%" : 5"#, #""50%%""#, .string), "sequence arrows and quoted percent signs")
        check(highlighted("CUSTOMER ||--o{ ORDER : places", "||--o{", .operatorTok) &&
              highlighted("Animal <|-- Dog", "<|--", .operatorTok), "entity and class relationships")

        if failures == 0 {
            print("selftest: all checks passed")
        } else {
            print("selftest: \(failures) failure(s)")
        }
        exit(failures == 0 ? 0 : 1)
    }
}
