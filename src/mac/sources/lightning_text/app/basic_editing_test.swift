import AppKit

/// AppKit responder / clipboard integration and Unicode editing regressions.
/// This does not replace testing a particular IME's live candidate window.
enum BasicEditingTest {
    static func run() -> Int32 {
        NSApplication.shared.setActivationPolicy(.accessory)
        NSApp.mainMenu = MainMenu.build(appName: "LightningText")
        SyntaxRegistry.register(DefaultSyntaxes.all)
        let originalSettings = SettingsStore.shared.settings
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); SettingsStore.shared.mutate { $0 = originalSettings } }
        var checks = 0, failures = 0
        func check(_ value: Bool, _ name: String) {
            checks += 1
            if !value { failures += 1; print("basic FAIL \(name)") }
        }
        let controller = MainWindowController(pasteboard: board)
        controller.showWindow(nil)
        let unspecified = NSRange(location: NSNotFound, length: 0)
        func make(_ text: String, selection: Selection? = nil) -> (Document, EditorView) {
            let document = Document(string: text)
            controller.addTab(document: document)
            if let selection { document.selections.setPrimary(selection) }
            let editor = controller.activeEditorForPreview
            controller.window?.makeFirstResponder(editor)
            return (document, editor)
        }
        func text(_ doc: Document) -> String { doc.string(in: 0..<doc.length) }
        func press(_ editor: EditorView, _ code: UInt16, flags: NSEvent.ModifierFlags = [], characters: String = "") {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: controller.window!.windowNumber,
                context: nil, characters: characters, charactersIgnoringModifiers: characters,
                isARepeat: false, keyCode: code)!
            editor.keyDown(with: event)
        }
        func put(_ value: String) { board.clearContents(); board.setString(value, forType: .string) }

        do {
            let (doc, editor) = make("前后", selection: .caret(1))
            editor.insertText("中文 English，。！？", replacementRange: unspecified)
            check(text(doc) == "前中文 English，。！？后", "mixed Chinese/English insertion in middle")
            doc.endUndoGroup(); controller.undo(nil)
            check(text(doc) == "前后", "undo mixed insertion")
            controller.redo(nil)
            check(text(doc) == "前中文 English，。！？后", "redo mixed insertion")
            doc.selections.setPrimary(Selection(3, 1))
            editor.insertText("替换", replacementRange: unspecified)
            check(text(doc) == "前替换 English，。！？后", "replace reversed Chinese selection")
            controller.selectAll(nil); editor.insertText("", replacementRange: unspecified)
            check(text(doc) == "前替换 English，。！？后", "unspecified empty insertion is no-op")
        }
        for unit in ["中", "😀", "𠀀", "e\u{301}", "👨‍👩‍👧‍👦", "🇨🇳"] {
            let length = unit.utf16.count
            let (doc, editor) = make("A" + unit + "B", selection: .caret(1 + length))
            press(editor, 51)
            check(text(doc) == "AB", "backspace complete grapheme \(unit)")
            controller.undo(nil)
            check(text(doc) == "A" + unit + "B", "undo grapheme deletion \(unit)")
            doc.selections.setPrimary(.caret(1)); press(editor, 117)
            check(text(doc) == "AB", "forward delete complete grapheme \(unit)")
            controller.undo(nil); doc.selections.setPrimary(.caret(1))
            press(editor, 124, flags: .shift)
            check(doc.selections.primary == Selection(1, 1 + length), "shift-right selects whole grapheme \(unit)")
            controller.copy(nil)
            check(board.string(forType: .string) == unit, "copy selected grapheme \(unit)")
            press(editor, 51)
            check(text(doc) == "AB", "delete selected grapheme \(unit)")
        }
        do {
            let (doc, editor) = make("甲\n乙", selection: .caret(2))
            press(editor, 51); check(text(doc) == "甲乙", "backspace merges lines")
            controller.undo(nil); doc.selections.setPrimary(.caret(1))
            press(editor, 117); check(text(doc) == "甲乙", "forward delete merges lines")
            doc.selections.setPrimary(.caret(0)); press(editor, 51)
            check(text(doc) == "甲乙", "backspace at document start")
            doc.selections.setPrimary(.caret(doc.length)); press(editor, 117)
            check(text(doc) == "甲乙", "forward delete at document end")
        }
        do {
            let (doc, editor) = make("abcdef", selection: Selection(2, 4))
            press(editor, 123, flags: .command)
            check(doc.selections.primary == .caret(0), "Command-left from selection goes to line start")
            doc.selections.setPrimary(Selection(4, 2)); press(editor, 124, flags: .command)
            check(doc.selections.primary == .caret(6), "Command-right from selection goes to line end")
            doc.selections.setPrimary(Selection(2, 4)); press(editor, 123)
            check(doc.selections.primary == .caret(2), "left collapses selection to start")
            doc.selections.setPrimary(Selection(4, 2)); press(editor, 124)
            check(doc.selections.primary == .caret(4), "right collapses selection to end")
        }
        do {
            let (doc, editor) = make("    中文", selection: .caret(6))
            SettingsStore.shared.mutate { $0.autoIndent = false }
            press(editor, 36)
            check(text(doc) == "    中文\n", "Return respects disabled auto-indent")
            SettingsStore.shared.mutate { $0.autoIndent = true }
            let (selected, e) = make("  abc\n    def", selection: Selection(3, 12))
            press(e, 36)
            check(text(selected) == "  a\n  f", "Return replacement uses insertion-line indentation")
        }
        do {
            let (doc, _) = make("甲乙丙", selection: Selection(1, 2))
            controller.copy(nil); check(board.string(forType: .string) == "乙", "copy Chinese selection")
            controller.cut(nil); check(text(doc) == "甲丙", "cut Chinese selection")
            controller.paste(nil); check(text(doc) == "甲乙丙", "paste at cut location")
            controller.undo(nil); check(text(doc) == "甲丙", "undo paste separately")
            controller.undo(nil); check(text(doc) == "甲乙丙", "undo cut")
            put("第一行\r\n第二行\r第三行\n😀")
            controller.selectAll(nil); controller.paste(nil)
            check(text(doc) == "第一行\n第二行\n第三行\n😀", "multiline Chinese paste normalizes CRLF and CR")
            put(""); controller.paste(nil)
            check(text(doc) == "第一行\n第二行\n第三行\n😀", "empty clipboard leaves content intact")
            let rtf = NSAttributedString(string: "富文本中文").rtf(from: NSRange(location: 0, length: 5), documentAttributes: [:])!
            board.clearContents(); board.setData(rtf, forType: .rtf)
            controller.selectAll(nil); controller.paste(nil)
            check(text(doc) == "富文本中文", "RTF clipboard fallback")
            let (multi, _) = make("甲乙\n丙丁")
            multi.selections.setMany([.caret(1), .caret(4)])
            put("中"); controller.paste(nil)
            check(text(multi) == "甲中乙\n丙中丁", "paste at multiple Chinese carets")
            controller.undo(nil); check(text(multi) == "甲乙\n丙丁", "multi-caret paste undoes in one step")
        }
        do {
            let (doc, editor) = make("前缀甲乙后缀", selection: Selection(2, 4))
            let reference = NSTextView()
            reference.string = text(doc); reference.setSelectedRange(NSRange(location: 2, length: 2))
            func mark(_ value: String, _ selection: NSRange, _ replacement: NSRange) {
                reference.setMarkedText(value, selectedRange: selection, replacementRange: replacement)
                editor.setMarkedText(value, selectedRange: selection, replacementRange: replacement)
            }
            mark("nihao", NSRange(location: 2, length: 1), unspecified)
            check(text(doc) == "前缀甲乙后缀", "composition stays out of persistent document")
            check(editor.markedRange() == reference.markedRange(), "marked range uses document coordinates")
            check(editor.selectedRange() == reference.selectedRange(), "selection within composition matches NSTextView")
            let proposed = NSRange(location: 0, length: (reference.string as NSString).length)
            check(editor.attributedSubstring(forProposedRange: proposed, actualRange: nil)?.string == reference.string,
                  "IME substring includes virtual composition and surrounding text")
            mark("你好", NSRange(location: 2, length: 0), unspecified)
            editor.insertText("你好", replacementRange: unspecified)
            reference.insertText("你好", replacementRange: unspecified)
            check(text(doc) == reference.string && text(doc) == "前缀你好后缀", "Chinese commit replaces selected text exactly once")
            check(!editor.hasMarkedText(), "commit clears composition")
            controller.undo(nil); check(text(doc) == "前缀甲乙后缀", "undo Chinese composition restores original selection text")
            doc.selections.setPrimary(.caret(doc.length))
            editor.insertText("替换", replacementRange: NSRange(location: 2, length: 2))
            check(text(doc) == "前缀替换后缀", "explicit IME replacement range overrides caret")
            editor.insertText("", replacementRange: NSRange(location: 2, length: 2))
            check(text(doc) == "前缀后缀", "explicit empty replacement removes requested text")
        }
        do {
            let (doc, editor) = make("甲乙", selection: .caret(1))
            editor.setMarkedText("zhong", selectedRange: NSRange(location: 5, length: 0), replacementRange: unspecified)
            editor.doCommand(by: #selector(NSResponder.moveLeft(_:)))
            check(doc.selections.primary == .caret(1), "composition arrows cannot move document caret")
            editor.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
            check(text(doc) == "甲乙", "composition backspace cannot delete committed text")
            editor.setMarkedText("", selectedRange: NSRange(location: 0, length: 0), replacementRange: unspecified)
            check(!editor.hasMarkedText() && text(doc) == "甲乙", "empty composition cancels safely")
            editor.setMarkedText("中文", selectedRange: NSRange(location: 2, length: 0), replacementRange: unspecified)
            editor.unmarkText()
            check(text(doc) == "甲中文乙" && !editor.hasMarkedText(), "unmark accepts pending text per NSTextInputClient")
        }
        do {
            let (doc, editor) = make("中😀e\u{301}👨‍👩‍👧‍👦𠀀文")
            var boundaries: Set<Int> = [0], offset = 0
            for c in text(doc) { offset += String(c).utf16.count; boundaries.insert(offset) }
            let first = editor.pointFor(line: 0, column: 0), last = editor.pointFor(line: 0, column: doc.length)
            var valid = true
            for x in stride(from: first.x, through: last.x, by: 0.5) {
                if !boundaries.contains(editor.offsetAtPoint(NSPoint(x: x, y: first.y))) { valid = false; break }
            }
            check(valid, "mouse positions cannot split emoji, supplementary Han or combining characters")
            let word = Document(string: "cafe\u{301} 𠀀中文")
            check(word.wordRange(at: 3) == 0..<5, "word selection includes combining mark")
            check(word.wordRange(at: 6) == 6..<10, "word selection includes supplementary Han")
            var cursor = 0
            for character in text(doc) {
                let value = String(character), end = cursor + value.utf16.count
                let left = editor.pointFor(line: 0, column: cursor), right = editor.pointFor(line: 0, column: end)
                let width = (value as NSString).size(withAttributes: [.font: SettingsStore.shared.settings.font]).width
                check(abs(right.x - left.x - width) < 0.1, "caret geometry measures full grapheme \(value)")
                check(editor.offsetAtPoint(NSPoint(x: left.x + width * 0.25, y: left.y)) == cursor,
                      "mouse left half of grapheme \(value)")
                check(editor.offsetAtPoint(NSPoint(x: left.x + width * 0.75, y: left.y)) == end,
                      "mouse right half of grapheme \(value)")
                cursor = end
            }
            let crossing = "👨‍👩‍👧‍👦"
            let (_, crossEditor) = make(String(repeating: "a", count: 1023) + crossing + "文")
            let a = crossEditor.pointFor(line: 0, column: 1023), b = crossEditor.pointFor(line: 0, column: 1023 + crossing.utf16.count)
            check(abs(b.x - a.x - (crossing as NSString).size(withAttributes: [.font: SettingsStore.shared.settings.font]).width) < 0.1,
                  "grapheme across sparse-layout block boundary")
            SettingsStore.shared.mutate { $0.wordWrap = true }
            let (wrapped, wrapEditor) = make(String(repeating: "中文👨‍👩‍👧‍👦e\u{301}", count: 100))
            var legal: Set<Int> = [0], position = 0
            for c in text(wrapped) { position += String(c).utf16.count; legal.insert(position) }
            check(legal.allSatisfy { offset in
                legal.contains(wrapEditor.visualLineStart(offset) ?? 0) && legal.contains(wrapEditor.visualLineEnd(offset) ?? wrapped.length)
            }, "wrapped row boundaries preserve complete graphemes")
            SettingsStore.shared.mutate { $0.wordWrap = false }
        }
        do {
            let (doc, editor) = make("甲乙丙丁\n第二行")
            func mouse(_ type: NSEvent.EventType, column: Int) -> NSEvent {
                let local = editor.pointFor(line: 0, column: column)
                return NSEvent.mouseEvent(with: type, location: editor.convert(local, to: nil), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: controller.window!.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
            }
            editor.mouseDown(with: mouse(.leftMouseDown, column: 3))
            editor.mouseDragged(with: mouse(.leftMouseDragged, column: 1))
            editor.mouseUp(with: mouse(.leftMouseUp, column: 1))
            check(doc.selections.primary == Selection(3, 1), "mouse drag selects Chinese in reverse")
            controller.copy(nil); check(board.string(forType: .string) == "乙丙", "copy mouse-dragged Chinese selection")
            editor.insertText("中", replacementRange: unspecified)
            check(text(doc) == "甲中丁\n第二行", "typing replaces mouse-dragged selection")
        }
        do {
            let (doc, editor) = make("前缀甲乙后缀", selection: Selection(2, 4))
            editor.setMarkedText("abcde", selectedRange: NSRange(location: 5, length: 0), replacementRange: unspecified)
            editor.setMarkedText("中", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: 3, length: 2))
            check(editor.markedRange() == NSRange(location: 3, length: 1), "partial IME conversion has the exact marked range")
            check(editor.attributedSubstring(forProposedRange: NSRange(location: 0, length: 8), actualRange: nil)?.string == "前缀a中de后缀",
                  "partial conversion preserves surrounding preedit")
            if let view = controller.window?.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: rep)
                check(rep.pixelsWide > 0, "composition renders with replacement and suffix")
                if let path = ProcessInfo.processInfo.environment["LT_BASIC_EDITING_PREVIEW"] {
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                }
            } else { check(false, "composition renders with replacement and suffix") }
            editor.insertText("文", replacementRange: unspecified)
            check(text(doc) == "前缀a文de后缀" && doc.selections.primary == .caret(4), "partial conversion commit matches NSTextView")
            controller.undo(nil); check(text(doc) == "前缀甲乙后缀", "partial conversion undoes atomically")
            doc.selections.setMany([.caret(0), .caret(doc.length)])
            editor.setMarkedText("nihao", selectedRange: NSRange(location: 5, length: 0), replacementRange: unspecified)
            editor.insertText("你好", replacementRange: unspecified)
            check(text(doc) == "你好前缀甲乙后缀你好", "Chinese composition commits at all carets")
            controller.undo(nil); check(text(doc) == "前缀甲乙后缀", "multi-caret composition undoes atomically")
            let before = text(doc)
            editor.insertText("wrong", replacementRange: NSRange(location: Int.max - 1, length: 3))
            check(text(doc) == before, "invalid IME replacement cannot overflow or edit document")
            var actual = NSRange(location: 0, length: 0)
            check(editor.attributedSubstring(forProposedRange: NSRange(location: 2, length: Int.max), actualRange: &actual)?.string == "甲乙后缀"
                  && actual == NSRange(location: 2, length: 4), "IME context query safely clips excessive length")
        }
        do {
            let (doc, editor) = make(String(repeating: "a", count: 500) + "中文", selection: .caret(502))
            editor.scrollToCaret()
            let before = editor.firstRect(forCharacterRange: unspecified, actualRange: nil)
            editor.setMarkedText("nihao", selectedRange: NSRange(location: 2, length: 0), replacementRange: unspecified)
            var actual = NSRange(location: 0, length: 0)
            let after = editor.firstRect(forCharacterRange: unspecified, actualRange: &actual)
            let expected = ("ni" as NSString).size(withAttributes: [.font: SettingsStore.shared.settings.font]).width
            check(abs(after.minX - before.minX - expected) < 0.1 && abs(after.minY - before.minY) < 0.1,
                  "scrolled IME candidate anchor follows selected position in preedit")
            check(actual.location == 504, "candidate rectangle reports virtual document offset")
            editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
            check(text(doc).hasSuffix("中文") && !editor.hasMarkedText(), "Escape cancels scrolled composition without data loss")
            editor.setMarkedText("测试", selectedRange: NSRange(location: 2, length: 0), replacementRange: unspecified)
            _ = editor.resignFirstResponder()
            check(text(doc).hasSuffix("中文测试") && !editor.hasMarkedText(), "focus change accepts composition once")
        }
        controller.window?.orderOut(nil)
        print("basic: \(checks - failures)/\(checks) passed")
        return failures == 0 ? 0 : 1
    }
}
