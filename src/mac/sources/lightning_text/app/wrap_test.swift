import AppKit

/// Exercises soft word wrap and the overlay scrollbars without a human:
/// row math, caret navigation across visual rows, hit testing, and the
/// scrollbar geometry/drag path.
enum WrapTest {
    private static var failures = 0
    private static var checks = 0

    private static func check(_ name: String, _ condition: Bool, _ detail: @autoclosure () -> String = "") {
        checks += 1
        if condition {
            print("wrap PASS \(name)")
        } else {
            failures += 1
            let extra = detail()
            print("wrap FAIL \(name)\(extra.isEmpty ? "" : " — \(extra)")")
        }
    }

    static func run() -> Int32 {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        NSApp.mainMenu = MainMenu.build(appName: "LightningText")
        SyntaxRegistry.register(DefaultSyntaxes.all)

        let controller = MainWindowController()
        controller.showWindow(nil)
        guard let window = controller.window else {
            print("wrap FAIL no window")
            return 1
        }
        window.setFrame(NSRect(x: 0, y: 0, width: 900, height: 620), display: true)

        print("wrap: loaded opacity \(SettingsStore.shared.settings.opacity) alpha \(window.alphaValue)")
        check("window alpha matches the loaded preference",
              abs(window.alphaValue - (1 - CGFloat(SettingsStore.shared.settings.opacity) / 100)) < 0.001,
              "alpha=\(window.alphaValue) opacity=\(SettingsStore.shared.settings.opacity)")

        let longLine = String(repeating: "abcdefghij ", count: 40)   // 440 cells
        let tail = (1...400).map { "line \($0)" }.joined(separator: "\n")
        let text = longLine + "\n" + tail + "\n"
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("wrap-sample.txt")
        try? text.write(to: url, atomically: true, encoding: .utf8)

        controller.open(urls: [url])
        let editor = controller.activeEditorForPreview
        let document = controller.activeDocument
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        controller.focusEditor()

        // MARK: wrap off
        SettingsStore.shared.mutate { $0.wordWrap = false }
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        check("unwrapped rows equal lines", editor.rowCount == document.lineCount,
              "rows=\(editor.rowCount) lines=\(document.lineCount)")
        let plainScrollbars = editor.scrollbarState
        check("vertical scrollbar visible", plainScrollbars.vertical)
        check("horizontal scrollbar visible", plainScrollbars.horizontal)
        let gutter = NSRect(x: 0, y: 0, width: editor.gutterWidth, height: editor.lineHeightForPreview)
        editor.caretAlwaysVisible = true
        let beforeScroll = Preview.renderedRegion(gutter, in: editor)
        editor.setScroll(y: 0, x: editor.textOriginX / 2)
        check("horizontal scrolling keeps the caret out of the gutter",
              beforeScroll != nil && Preview.renderedRegion(gutter, in: editor) == beforeScroll)
        editor.setScroll(y: 0, x: 0)
        editor.caretAlwaysVisible = false
        let narrow = EditorView(document: Document(string: "12345678901234"))
        narrow.setFrameSize(NSSize(width: 220, height: 200))
        check("a hidden minimap reserves no horizontal space",
              narrow.minimapCloseButton.isHidden && !narrow.scrollbarState.horizontal)
        check("vertical knob inside track",
              plainScrollbars.verticalKnob.minY >= 0 &&
                  plainScrollbars.verticalKnob.maxY <= editor.bounds.height + 0.5,
              "knob=\(plainScrollbars.verticalKnob)")
        check("horizontal knob inside track",
              plainScrollbars.horizontalKnob.minX >= 0 &&
                  plainScrollbars.horizontalKnob.maxX <= editor.bounds.width + 0.5,
              "knob=\(plainScrollbars.horizontalKnob)")

        // A click past the end of a short line clamps to that line's last column.
        let shortLineY = editor.pointFor(line: 1, column: 0).y
        let farRight = NSPoint(x: editor.bounds.width - 40, y: shortLineY)
        let shortEnd = document.lineStart(1) + document.lineContentRange(1).count
        check("click past end clamps to line end",
              editor.offsetAtPoint(farRight) == shortEnd,
              "offset=\(editor.offsetAtPoint(farRight)) expected=\(shortEnd)")

        // MARK: scrollbar dragging
        let beforeDrag = editor.scrollY
        let knob = plainScrollbars.verticalKnob
        let grab = NSPoint(x: editor.bounds.width - 4, y: knob.midY)
        check("scrollbar grab starts drag", editor.beginScrollbarDragForTesting(at: grab))
        editor.continueScrollbarDragForTesting(to: NSPoint(x: grab.x, y: grab.y + 80))
        editor.endScrollbarDragForTesting()
        check("drag scrolls down", editor.scrollY > beforeDrag,
              "before=\(beforeDrag) after=\(editor.scrollY)")

        // The horizontal bar drags the same way.
        let beforeX = editor.scrollX
        let hKnob = editor.scrollbarState.horizontalKnob
        let hGrab = NSPoint(x: hKnob.midX, y: editor.bounds.height - 4)
        check("horizontal scrollbar grab starts drag", editor.beginScrollbarDragForTesting(at: hGrab))
        editor.continueScrollbarDragForTesting(to: NSPoint(x: hGrab.x + 120, y: hGrab.y))
        editor.endScrollbarDragForTesting()
        check("horizontal drag scrolls right", editor.scrollX > beforeX,
              "before=\(beforeX) after=\(editor.scrollX)")

        // MARK: wrap on
        SettingsStore.shared.mutate { $0.wordWrap = true }
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        check("wrapping clears the horizontal scroll offset", editor.scrollX == 0,
              "scrollX=\(editor.scrollX)")
        editor.scrollToTopForTesting()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        check("wrapped rows exceed lines", editor.rowCount > document.lineCount,
              "rows=\(editor.rowCount) lines=\(document.lineCount)")
        check("no horizontal scrollbar when wrapped", editor.scrollbarState.horizontal == false)
        check("wrapped content is taller", editor.contentHeight > CGFloat(document.lineCount) * editor.lineHeightForPreview - 1,
              "content=\(editor.contentHeight)")

        let y0 = editor.pointFor(line: 0, column: 0).y
        let y5 = editor.pointFor(line: 0, column: 5).y
        let y200 = editor.pointFor(line: 0, column: 200).y
        let yEnd = editor.pointFor(line: 0, column: longLine.utf16.count).y
        check("same row shares y", abs(y0 - y5) < 0.5, "y0=\(y0) y5=\(y5)")
        check("later column is on a lower row", y200 > y0 && yEnd > y200, "y0=\(y0) y200=\(y200) yEnd=\(yEnd)")
        check("wrapped x stays inside the text area",
              editor.pointFor(line: 0, column: 200).x < editor.bounds.width - 70,
              "x=\(editor.pointFor(line: 0, column: 200).x)")

        for column in [0, 7, 55, 120, 260, 439] {
            let target = editor.offsetAtPoint(editor.pointFor(line: 0, column: column))
            check("hit test column \(column)", target == column, "got \(target)")
        }

        // MARK: navigation
        document.selections.setPrimary(Selection.caret(0))
        document.moveCaret(.down, extend: false)
        let afterDown = document.selections.primary.head
        check("down moves a visual row, not a line",
              afterDown > 0 && document.lineIndex(for: afterDown) == 0,
              "head=\(afterDown) line=\(document.lineIndex(for: afterDown))")
        document.moveCaret(.up, extend: false)
        check("up returns to the first row", document.selections.primary.head == 0,
              "head=\(document.selections.primary.head)")

        document.moveCaret(.down, extend: false)
        document.moveCaret(.down, extend: false)
        let onThirdRow = document.selections.primary.head
        check("third row still on line 0", document.lineIndex(for: onThirdRow) == 0, "head=\(onThirdRow)")

        // Caret mid-row: Home must stop at the start of that visual row, not at
        // column 0 of the document line.
        document.selections.setPrimary(Selection.caret(200))
        let midRow = editor.pointFor(line: 0, column: 200).y
        document.moveCaret(.lineStart, extend: false)
        let home = document.selections.primary.head
        check("home goes to the visual row start", home > 0 && home < 200,
              "home=\(home)")
        check("home stays on the same visual row",
              abs(editor.pointFor(line: 0, column: home).y - midRow) < 0.5,
              "homeY=\(editor.pointFor(line: 0, column: home).y) rowY=\(midRow)")
        document.moveCaret(.lineStart, extend: false)
        check("home twice reaches the line start", document.selections.primary.head == 0,
              "head=\(document.selections.primary.head)")
        document.selections.setPrimary(Selection.caret(0))

        document.moveCaret(.lineEnd, extend: false)
        let visualEnd = document.selections.primary.head
        check("end stops at the visual row end", visualEnd < longLine.utf16.count,
              "end=\(visualEnd) lineEnd=\(longLine.utf16.count)")

        // MARK: editing keeps the rows consistent
        let rowsBefore = editor.rowCount
        document.selections.setPrimary(Selection.caret(100))
        document.insertText("XYZ")
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        // Depending on the font and available width, the inserted text may
        // push a word onto a new row. Compare the edit with a full layout.
        let rowsAfterTyping = editor.rowCount
        editor.invalidateAll()
        check("typing matches a fresh wrap layout", editor.rowCount == rowsAfterTyping &&
              document.string(in: 100..<103) == "XYZ", "rows=\(rowsAfterTyping) fresh=\(editor.rowCount)")
        editor.layoutForBench()
        let hit = editor.offsetAtPoint(editor.pointFor(line: 0, column: 160))
        check("hit testing works after typing", hit == 160, "got \(hit)")

        document.selections.setPrimary(Selection.caret(120))
        document.insertText("\n")
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        let rowsAfterEnter = editor.rowCount
        editor.invalidateAll()
        check("enter adds a line with the correct wrapping", document.lineCount == 403 && editor.rowCount == rowsAfterEnter,
              "lines=\(document.lineCount) rows=\(rowsAfterEnter) fresh=\(editor.rowCount)")
        editor.layoutForBench()
        check("caret lands on the new line", document.lineIndex(for: document.selections.primary.head) == 1,
              "head=\(document.selections.primary.head)")

        document.undoLast()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        check("undo removes the line again", document.lineCount == 402, "lines=\(document.lineCount)")
        check("undoing Enter keeps the typed text and its wrapping",
              document.string(in: 100..<103) == "XYZ" && editor.rowCount == rowsAfterTyping)
        let undoColumn = document.selections.primary.head
        editor.layoutForBench()
        check("geometry is sane after undo",
              editor.pointFor(line: 0, column: undoColumn).x >= editor.textOriginX - 1,
              "x=\(editor.pointFor(line: 0, column: undoColumn).x)")
        document.undoLast()
        check("undoing typing restores the original rows and text",
              editor.rowCount == rowsBefore && document.lineText(0) == longLine)

        // Splitting a preceding line shifts an already-wrapped line down.
        document.selections.setPrimary(.caret(0))
        document.insertPastedText("prefix\n")
        let beforeSplit = editor.rowCount
        document.selections.setPrimary(.caret(2))
        document.insertText("\n")
        let shiftedHit = editor.offsetAtPoint(editor.pointFor(line: 2, column: 200))
        check("clicking the shifted wrapped row still hits its text",
              editor.rowCount == beforeSplit + 1 && shiftedHit == document.lineStart(2) + 200,
              "got \(shiftedHit) expected \(document.lineStart(2) + 200)")
        document.undoLast()
        let restoredHit = editor.offsetAtPoint(editor.pointFor(line: 1, column: 200))
        check("undoing the split moves the wrapped hit target back",
              editor.rowCount == beforeSplit && restoredHit == document.lineStart(1) + 200)
        document.undoLast()

        // MARK: wrap off again
        SettingsStore.shared.mutate { $0.wordWrap = false }
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        check("rows collapse again", editor.rowCount == document.lineCount,
              "rows=\(editor.rowCount)")
        check("horizontal scrollbar returns", editor.scrollbarState.horizontal)

        // MARK: transparency
        SettingsStore.shared.mutate { $0.opacity = 40 }
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        check("window alpha follows opacity", abs((window.alphaValue) - 0.6) < 0.001,
              "alpha=\(window.alphaValue)")
        SettingsStore.shared.mutate { $0.opacity = 0 }
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        check("opaque by default", abs(window.alphaValue - 1) < 0.001, "alpha=\(window.alphaValue)")

        print("wrap: \(checks - failures)/\(checks) passed")
        return failures == 0 ? 0 : 1
    }
}
