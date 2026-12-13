import AppKit

enum UndoTest {
    static func run() -> Int32 {
        NSApplication.shared.setActivationPolicy(.accessory)
        NSApp.mainMenu = MainMenu.build(appName: "LightningText")
        SyntaxRegistry.register(DefaultSyntaxes.all)
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent("undo-" + UUID().uuidString)
        let board = NSPasteboard(name: .init("undo-" + UUID().uuidString))
        defer { try? fm.removeItem(at: directory); board.releaseGlobally() }
        var total = 0, failures = 0
        func check(_ ok: Bool, _ label: String) {
            total += 1
            if !ok { failures += 1; print("undo FAIL \(label)") }
        }
        func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.015)) }
        func contents(_ doc: Document) -> String { doc.string(in: 0..<doc.length) }
        let controller = MainWindowController(pasteboard: board)
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
        let undoItem = NSMenuItem(title: "Undo", action: #selector(MainWindowController.undo(_:)), keyEquivalent: "z")
        let redoItem = NSMenuItem(title: "Redo", action: #selector(MainWindowController.redo(_:)), keyEquivalent: "Z")
        let undoSelectionItem = NSMenuItem(title: "Undo Selection", action: #selector(MainWindowController.undoSelection(_:)), keyEquivalent: "u")
        let redoSelectionItem = NSMenuItem(title: "Redo Selection", action: #selector(MainWindowController.redoSelection(_:)), keyEquivalent: "U")
        func plain(_ text: String = "") -> Document {
            let doc = Document(string: text)
            controller.addTab(document: doc)
            return doc
        }
        func type(_ value: String) {
            controller.activeEditorForPreview.insertText(value, replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        func undo() { controller.undo(nil); settle() }
        func redo() { controller.redo(nil); settle() }
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8,
                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            let png = bitmap.representation(using: .png, properties: [:])!
            board.setData(png, forType: .png)

            let doc = plain()
            check(!controller.validateMenuItem(undoItem) && !controller.validateMenuItem(redoItem), "empty text disables undo and redo")
            type("before")
            doc.endUndoGroup()
            check(controller.validateMenuItem(undoItem) && !controller.validateMenuItem(redoItem), "typing enables only undo")
            controller.paste(nil); settle()
            let imageView = controller.activeRich!
            check(doc.richText?.storage.string == "before\u{fffc}", "first image after text editing")
            check(controller.validateMenuItem(undoItem), "image undo enabled")
            undo()
            check(imageView.string == "before" && doc.canUndoContent, "native image undo leaves previous text history accessible")
            // Native NSTextView undo requests must cross the boundary too.
            imageView.undoManager?.undo(); settle()
            check(controller.activeRich == nil && contents(doc).isEmpty && !doc.isDirty, "native undo crosses into earlier text edit")
            check(controller.activeDocument === doc, "mode history preserves document identity")
            check(!controller.validateMenuItem(undoItem) && controller.validateMenuItem(redoItem), "menu at oldest revision")
            redo()
            check(contents(doc) == "before" && controller.activeRich == nil, "redo previous text edit")
            redo()
            check(controller.activeRich === imageView && imageView.string == "before\u{fffc}", "redo restores cached native image editor")
            check(!controller.validateMenuItem(redoItem), "redo disabled at newest revision")
            let markdown = directory.appendingPathComponent("note.md")
            try doc.save(to: markdown)
            check(!doc.isDirty, "save image document clean")
            undo(); undo()
            check(controller.activeRich == nil && doc.isDirty && doc.url == markdown, "cross-mode undo keeps saved filename and dirty state")
            redo(); redo()
            check(controller.activeRich?.string == "before\u{fffc}" && !doc.isDirty, "cross-mode redo returns to saved image state")
            undo(); undo()
            type("branch")
            check(!doc.canRedoContent, "new text edit clears future image branch")
            redo()
            check(contents(doc) == "branch" && controller.activeRich == nil, "discarded image cannot reappear")
            controller.paste(nil); settle()
            undo(); undo()
            check(contents(doc).isEmpty, "second image transition keeps branched history")

            let queued = plain()
            type("queued"); queued.endUndoGroup()
            controller.paste(nil); settle()
            undo(); undo()
            controller.toggleHex(nil)
            redo()
            check(controller.activeRich == nil && controller.activeHex == nil && contents(queued) == "queued",
                  "peek redo restores earlier text before a queued image")
            redo()
            check(controller.activeRich?.string == "queued\u{fffc}", "image redo remains after peek")
            undo(); undo()
            check(contents(queued).isEmpty, "peek preserves complete undo chain")

            let file = directory.appendingPathComponent("bytes.txt")
            let original = Data([0xef, 0xbb, 0xbf]) + Data("ab\r\n中文\n".utf8)
            try original.write(to: file)
            controller.open(urls: [file])
            let bytesDoc = controller.activeDocument
            bytesDoc.selections.setPrimary(.caret(0))
            type("x"); bytesDoc.endUndoGroup()
            controller.toggleHex(nil)
            let grid = controller.activeHex!
            grid.buffer.select(.caret(3))
            grid.buffer.write(Data("Y".utf8)); grid.changed()
            controller.toggleHex(nil)
            check(controller.activeDocument === bytesDoc && bytesDoc.lineText(0) == "Yab", "hex edits return to text without replacing the document")
            type("z"); bytesDoc.endUndoGroup()
            undo()
            check(bytesDoc.lineText(0) == "Yab", "undo latest text edit")
            undo()
            check(controller.activeHex === grid && grid.buffer.data.starts(with: [0xef, 0xbb, 0xbf, 120]), "undo crosses from text to prior byte edit")
            undo()
            check(controller.activeHex == nil && bytesDoc.lineText(0) == "ab" && !bytesDoc.isDirty, "undo earlier text before hex")
            redo(); redo(); redo()
            check(controller.activeHex == nil && bytesDoc.lineText(0) == "zYab", "redo text byte text sequence")
            try bytesDoc.save()
            check(!bytesDoc.isDirty, "save mixed-mode edits")
            undo(); undo(); undo()
            check(bytesDoc.isDirty && bytesDoc.lineText(0) == "ab", "undo across new saved baseline remains dirty")
            redo(); redo(); redo()
            check(!bytesDoc.isDirty && bytesDoc.lineText(0) == "zYab", "redo across modes restores saved baseline")
            undo(); undo()
            check(controller.activeHex != nil, "hex branch point")
            controller.activeHex!.buffer.write(Data("Q".utf8))
            controller.activeHex!.changed()
            check(!bytesDoc.canRedoContent, "new byte edit discards future text edits")

            let peek = plain()
            type("abc"); peek.endUndoGroup()
            undo()
            controller.toggleHex(nil)
            check(controller.validateMenuItem(redoItem), "peek in hex retains plain redo availability")
            redo()
            check(controller.activeHex == nil && contents(peek) == "abc", "redo from an unedited hex view")
            controller.toggleHex(nil); controller.toggleHex(nil)
            check(contents(peek) == "abc" && peek.canUndoContent, "read-only peek keeps original undo")
            undo()
            check(contents(peek).isEmpty, "undo after read-only peek")

            let invalid = directory.appendingPathComponent("raw.bin")
            try Data([0x41]).write(to: invalid)
            controller.open(urls: [invalid], asHex: true)
            let raw = controller.activeDocument
            let rawGrid = controller.activeHex!
            rawGrid.buffer.select(.caret(0)); rawGrid.buffer.write(Data([0])); rawGrid.changed()
            rawGrid.buffer.select(.caret(0)); rawGrid.buffer.write(Data([0x42])); rawGrid.changed()
            controller.toggleHex(nil)
            check(raw.lineText(0) == "B", "edited binary becomes text")
            undo()
            check(controller.activeHex === rawGrid && rawGrid.buffer.data == Data([0]), "undo can restore bytes that cannot be shown as text")
            undo()
            check(rawGrid.buffer.data == Data([0x41]) && !raw.isDirty, "loaded binary undo returns clean")
            redo(); redo()
            check(rawGrid.buffer.data == Data([0x42]), "redo invalid intermediate bytes")
            controller.toggleHex(nil)
            type("C"); raw.endUndoGroup()
            undo(); undo()
            check(controller.activeHex != nil, "loaded binary re-enters original history")
            rawGrid.buffer.write(Data([0x44])); rawGrid.changed()
            check(!raw.canRedoContent, "loaded binary edits clear future mode branches")

            let selected = plain("alpha beta")
            check(!controller.validateMenuItem(undoSelectionItem) && !controller.validateMenuItem(redoSelectionItem), "selection history starts disabled")
            selected.selections = SelectionSet([Selection(0, 5), Selection(6, 10)], primary: 1)
            let ranges = selected.selections
            selected.selections = SelectionSet([.caret(2)])
            controller.undoSelection(nil)
            check(selected.selections.items == ranges.items && selected.selections.primaryIndex == 1, "selection undo restores multi-range primary")
            check(controller.validateMenuItem(redoSelectionItem), "selection redo enabled")
            let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .shift],
                timestamp: 0, windowNumber: controller.window!.windowNumber, context: nil,
                characters: "U", charactersIgnoringModifiers: "U", isARepeat: false, keyCode: 32)!
            // Accessory test processes do not always have a key window.
            let selectionMenu = NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.title == "Selection" }
            selectionMenu?.item(withTitle: "Redo Selection")?.target = controller
            NSApp.mainMenu?.update()
            NSApp.mainMenu?.items.compactMap(\.submenu).forEach { $0.update() }
            check(NSApp.mainMenu!.performKeyEquivalent(with: key), "Redo Selection shortcut dispatches")
            settle()
            check(selected.selections.items == [.caret(2)] && !selected.isDirty, "selection redo changes no text: \(selected.selections.items) dirty=\(selected.isDirty)")
            controller.undoSelection(nil)
            selected.selections = SelectionSet([.caret(3)])
            check(!selected.canRedoSelection, "new selection clears selection redo")
            controller.undoSelection(nil)
            type("X")
            check(!selected.canRedoSelection && !selected.canUndoSelection, "text edit invalidates selection history")
            undo()
            check(!selected.canRedoSelection, "text undo does not revive stale selection offsets")

            let focus = plain()
            type("document")
            controller.showFind(nil)
            let field = controller.findPanel!.searchField
            field.stringValue = ""
            field.focus()
            check(!controller.validateMenuItem(undoItem), "find input does not use document undo availability")
            field.textView.insertText("query", replacementRange: NSRange(location: NSNotFound, length: 0)); settle()
            check(controller.validateMenuItem(undoItem), "find input has its own undo")
            undo()
            check(contents(focus) == "document" && field.stringValue.isEmpty, "input undo leaves document unchanged")
            redo()
            check(field.stringValue == "query" && contents(focus) == "document", "input redo stays in input")
            controller.hideFindPanel()
            undo()
            check(contents(focus).isEmpty, "editor undo resumes after closing input")

            // The native image undo manager remains attached to its original tab.
            controller.addTab(document: Document(string: "other"))
            check(!controller.validateMenuItem(undoItem), "new tab does not inherit another tab's undo")
            controller.previousTab(nil)
            check(controller.validateMenuItem(redoItem), "switching tabs retains redo")
        } catch { check(false, "unexpected error \(error)") }
        print("undo: \(total - failures)/\(total) passed")
        return failures == 0 ? 0 : 1
    }
}
