import AppKit

enum ImagePasteTest {
    static func run() -> Int32 {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.mainMenu = MainMenu.build(appName: "LightningText")
        SyntaxRegistry.register(DefaultSyntaxes.all)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer {
            board.releaseGlobally()
            try? FileManager.default.removeItem(at: directory)
        }
        var checks = 0
        var failures = 0
        func check(_ ok: Bool, _ message: String) {
            checks += 1
            if !ok {
                failures += 1
                print("image FAIL \(message)")
            }
        }
        func images(_ doc: Document) -> [Data] {
            guard let storage = doc.richText?.storage else { return [] }
            var values: [Data] = []
            storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { item, _, _ in
                if let attachment = item as? NSTextAttachment, let data = attachment.fileWrapper?.regularFileContents {
                    values.append(data)
                }
            }
            return values
        }
        func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1200, pixelsHigh: 400,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return 1 }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        NSColor.systemBlue.setFill()
        NSRect(x: 0, y: 0, width: 1200, height: 400).fill()
        NSGraphicsContext.restoreGraphicsState()
        guard let png = bitmap.representation(using: .png, properties: [:]),
              let tiff = bitmap.tiffRepresentation else { return 1 }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let plain = directory.appendingPathComponent("notes.txt")
            let file = directory.appendingPathComponent("notes.md")
            let manager = FileManager.default
            let assets = directory.appendingPathComponent("assets")
            let name = MarkdownAssets.pngName(for: png)
            let reference = "![image](assets/\(name))"
            let original = "前😀replace后\nsecond line"
            try Data(original.utf8).write(to: plain)
            let controller = MainWindowController(pasteboard: board)
            controller.showWindow(nil)
            controller.open(urls: [plain])
            let doc = controller.activeDocument
            doc.selections.setPrimary(Selection(3, 10))
            board.clearContents()
            board.setData(png, forType: .png)
            guard let edit = app.mainMenu?.items.compactMap(\.submenu).first(where: { $0.title == "Edit" }),
                  let paste = edit.item(withTitle: "Paste") else { return 1 }
            paste.target = controller
            edit.performActionForItem(at: edit.index(of: paste))
            settle()
            guard let rich = controller.activeRich, let storage = doc.richText?.storage else {
                print("image FAIL Paste did not switch to rich text")
                return 1
            }
            let first = "前😀\u{fffc}后\nsecond line"
            check(storage.string == first, "selection replaced at UTF-16 offset")
            check(images(doc) == [png], "original PNG embedded")
            check(rich.selectedRange() == NSRange(location: 4, length: 0), "caret follows image")
            check(doc.isDirty && controller.hasUnsavedChanges && doc.needsRichSaveAs, "save as and dirty state")
            check(controller.window?.firstResponder === rich, "focus on rich text")
            if let attachment = storage.attribute(.attachment, at: 3, effectiveRange: nil) as? NSTextAttachment,
               let cell = attachment.attachmentCell {
                check(cell.cellSize().width > 0 && cell.cellSize().width <= 800, "preview fits editor")
            } else { check(false, "attachment has a visible cell") }
            controller.undo(nil)
            settle()
            check(storage.string == original && images(doc).isEmpty, "undo restores original selection")
            check(!doc.isDirty, "undo returns to clean state")
            controller.redo(nil)
            settle()
            check(storage.string == first && images(doc) == [png], "redo restores image data")
            do {
                try doc.save()
                check(false, "refuse to overwrite plain file")
            } catch {
                check(try Data(contentsOf: plain) == Data(original.utf8), "source text protected")
            }
            check(!manager.fileExists(atPath: assets.path), "paste and undo do not write files")
            let draftURL = directory.appendingPathComponent("draft.json")
            try controller.saveSession(to: draftURL)
            let resumed = MainWindowController(pasteboard: board)
            try resumed.restoreSession(from: draftURL)
            check(resumed.activeRich?.string == first && images(resumed.activeDocument) == [png] &&
                  resumed.activeDocument.isDirty && resumed.activeDocument.needsRichSaveAs,
                  "recover unsaved image data at the original selection")
            check(!manager.fileExists(atPath: assets.path), "recovery does not create Markdown assets")
            try doc.save(to: file)
            check(try String(contentsOf: file, encoding: .utf8) == "前😀\(reference)后\nsecond line",
                  "UTF-8 Markdown with an inline relative path")
            check(try Data(contentsOf: assets.appendingPathComponent(name)) == png, "original PNG in assets/")
            try doc.save()
            check(try manager.contentsOfDirectory(atPath: assets.path) == [name], "repeat save reuses image")
            let fileInfo = try file.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey])
            check(fileInfo.isRegularFile == true && fileInfo.isDirectory == false, "single regular file")
            check(!doc.isDirty && doc.url == file && !doc.needsRichSaveAs, "rich save completed")
            rich.setSelectedRange(NSRange(location: storage.length, length: 0))
            board.clearContents()
            board.setData(tiff, forType: .tiff)
            paste.target = rich
            if let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: controller.window!.windowNumber,
                context: nil, characters: "v", charactersIgnoringModifiers: "v", isARepeat: false, keyCode: 9) {
                app.sendEvent(event)
            } else { check(false, "create paste shortcut") }
            paste.target = nil
            settle()
            check(images(doc).count == 2 && doc.isDirty, "paste TIFF into open rich tab")
            rich.insertText("尾部", replacementRange: rich.selectedRange())
            settle()
            check(storage.string == first + "\u{fffc}尾部", "continue typing beside attachment")
            controller.saveDocument(nil)
            check(!doc.isDirty, "save in place")
            let second = MainWindowController(pasteboard: board)
            second.showWindow(nil)
            second.open(urls: [file])
            settle()
            let restored = second.activeDocument
            guard let editor = second.activeRich else { print("image FAIL reopen"); return 1 }
            check(!restored.isDirty && editor.string == storage.string, "reopen text and locations")
            check(images(restored) == images(doc), "all image bytes persisted")
            check(second.window?.firstResponder === editor, "reopen in editor")
            if let window = second.window {
                window.setContentSize(NSSize(width: 570, height: 620))
                window.contentView?.layoutSubtreeIfNeeded()
                settle()
                let attachment = editor.textStorage?.attribute(.attachment, at: 3, effectiveRange: nil) as? NSTextAttachment
                let width = attachment?.attachmentCell?.cellSize().width ?? 0
                check(width > 100 && width < 570, "large image fits after resizing")
                if let path = ProcessInfo.processInfo.environment["LT_IMAGE_PREVIEW"] {
                    Preview.snapshot(window: window, to: path, suffix: "")
                }
            }
            editor.setSelectedRange(NSRange(location: 3, length: 1))
            editor.deleteBackward(nil)
            settle()
            check(images(restored).count == 1 && restored.isDirty, "delete just the selected image")
            second.undo(nil)
            settle()
            check(images(restored) == images(doc) && !restored.isDirty, "undo image deletion after reopening")
            editor.setSelectedRange(NSRange(location: 0, length: 0))
            editor.insertText("Edited ", replacementRange: editor.selectedRange())
            settle()
            second.saveDocument(nil)
            let again = try Document.load(url: file)
            check(again.richText?.storage.string == "Edited " + storage.string, "edit and resave after reopen")
            check(images(again) == images(doc), "editing text preserves original images")
            let export = directory.appendingPathComponent("副本 2")
            let copy = export.appendingPathComponent("copy.md")
            let exportedAssets = export.appendingPathComponent("assets")
            try manager.createDirectory(at: exportedAssets, withIntermediateDirectories: true)
            let collision = exportedAssets.appendingPathComponent(name)
            try Data("keep".utf8).write(to: collision)
            try again.save(to: copy)
            check(try Data(contentsOf: collision) == Data("keep".utf8), "never overwrite unrelated image")
            check(try images(Document.load(url: copy)) == images(doc), "save as copies local assets")
            let snapshot = try Data(contentsOf: copy)
            try again.save()
            check(try Data(contentsOf: copy) == snapshot, "stable collision resolution on resave")
            let links = directory.appendingPathComponent("links")
            try manager.createDirectory(at: links, withIntermediateDirectories: false)
            let link = links.appendingPathComponent("linked.md")
            try manager.createSymbolicLink(at: link, withDestinationURL: copy)
            let linked = try Document.load(url: link)
            check(images(linked) == images(again), "linked Markdown loads images beside its target")
            linked.richText?.storage.insert(NSAttributedString(string: "Linked "), at: 0)
            try linked.save()
            check(try Data(contentsOf: copy) == Data("Linked ".utf8) + snapshot &&
                  manager.destinationOfSymbolicLink(atPath: link.path) == copy.path &&
                  !manager.fileExists(atPath: links.appendingPathComponent("assets").path),
                  "linked Markdown saves beside its target without replacing the link")
            let raw = try Document.load(url: file, asHex: true)
            check(try raw.binary?.data == Data(contentsOf: file), "explicit hex open reads raw Markdown")
            let session = directory.appendingPathComponent("session.json")
            try second.saveSession(to: session)
            let third = MainWindowController(pasteboard: board)
            try third.restoreSession(from: session)
            check(third.activeRich != nil && images(third.activeDocument) == images(doc), "session restores rich tab")
            controller.newDocument()
            board.clearContents()
            board.setData(png, forType: .png)
            controller.paste(nil)
            settle()
            check(controller.activeRich?.string == "\u{fffc}" && controller.activeDocument.isDirty, "image in blank tab")
            let blank = controller.activeDocument
            let failureDir = directory.appendingPathComponent("failure")
            let failure = failureDir.appendingPathComponent("blocked.md")
            let blocked = failureDir.appendingPathComponent("assets")
            try manager.createDirectory(at: failure, withIntermediateDirectories: true)
            do {
                try blank.save(to: failure)
                check(false, "save to directory should fail")
            } catch {
                check(blank.isDirty && blank.url == nil && !manager.fileExists(atPath: blocked.path),
                      "failed Markdown write rolls back newly created assets")
            }
            try Data("occupied".utf8).write(to: blocked)
            let old = failureDir.appendingPathComponent("old.md")
            try Data("old".utf8).write(to: old)
            do {
                try blank.save(to: old)
                check(false, "assets path already a regular file")
            } catch {
                check(try blank.isDirty && Data(contentsOf: old) == Data("old".utf8)
                      && Data(contentsOf: blocked) == Data("occupied".utf8), "failed asset write protects existing files")
            }
            try manager.removeItem(at: blocked)
            try manager.createSymbolicLink(at: blocked, withDestinationURL: assets)
            do {
                try blank.save(to: old)
                check(false, "refuse to follow assets symlink")
            } catch { check(blank.isDirty, "symlink refusal preserves unsaved state") }

            let existing = directory.appendingPathComponent("existing.md")
            let bom = Data([0xef, 0xbb, 0xbf])
            try (bom + Data("# 标题\r\nAA\r\n".utf8)).write(to: existing)
            controller.open(urls: [existing])
            let existingDoc = controller.activeDocument
            check(controller.activeRich == nil, "Markdown without images uses the code editor")
            existingDoc.selections.setMany([.caret(5), .caret(7)])
            controller.paste(nil)
            settle()
            guard let existingEditor = controller.activeRich else { print("image FAIL existing Markdown"); return 1 }
            check(images(existingDoc) == [png, png] && !existingDoc.needsRichSaveAs, "multi-caret in an existing Markdown file")
            controller.saveDocument(nil)
            let expected = "# 标题\r\n\(reference)AA\(reference)\r\n"
            check(try Data(contentsOf: existing) == bom + Data(expected.utf8), "save in place preserves BOM and CRLF")
            check(try images(Document.load(url: existing)) == [png, png], "duplicate image occurrences reopen")
            controller.undo(nil)
            settle()
            check(existingEditor.string == "# 标题\nAA\n" && existingDoc.isDirty, "multi-caret paste undoes in one step")
            controller.redo(nil)
            settle()
            check(images(existingDoc) == [png, png] && !existingDoc.isDirty, "multi-caret redo restores saved state")
            existingEditor.setSelectedRange(NSRange(location: 6, length: 2))
            board.clearContents()
            board.setString("甲\r\n乙", forType: .string)
            existingEditor.paste(nil)
            check(existingEditor.string == "# 标题\n\u{fffc}甲\n乙\u{fffc}\n", "paste plain text between images")
            let mixed = try existingEditor.textStorage!.data(from: NSRange(location: 0, length: existingEditor.string.utf16.count),
                documentAttributes: [.documentType: NSAttributedString.DocumentType.rtfd])
            board.clearContents()
            board.setData(mixed, forType: .rtfd)
            controller.newDocument()
            controller.paste(nil)
            check(controller.activeRich?.string == existingEditor.string && images(controller.activeDocument).count == 2,
                  "paste a native mixed clipboard selection into a new tab")

            let tick = "\u{60}"
            let fence = String(repeating: tick, count: 3)
            let examples = [#"\!"# + reference.dropFirst(), tick + reference + tick, fence, reference, fence,
                            "![missing](assets/missing.png)", "![external](https://example.com/demo.png)",
                            "![outside](assets/../\(name))"].joined(separator: "\n")
            let custom = directory.appendingPathComponent("custom.markdown")
            let customSource = examples + "\n![原始说明](./assets/\(name))"
            try Data(customSource.utf8).write(to: custom)
            let parsed = try Document.load(url: custom)
            check(parsed.richText?.storage.string == examples + "\n\u{fffc}", "ignore code, escaped, unsafe and missing links")
            try parsed.save()
            check(try Data(contentsOf: custom) == Data(customSource.utf8), "preserve existing alt text, ./ and all other source")
            parsed.richText?.storage.deleteCharacters(in: NSRange(location: examples.utf16.count + 1, length: 1))
            try parsed.save()
            check(try Data(contentsOf: custom) == Data((examples + "\n").utf8) && images(Document.load(url: existing)).count == 2,
                  "deleting a reference leaves shared assets intact")
            controller.newDocument()
            board.clearContents()
            board.writeObjects([assets.appendingPathComponent(name) as NSURL])
            controller.paste(nil)
            check(images(controller.activeDocument) == [png], "copied local image file")
            controller.newDocument()
            board.clearContents()
            board.setData(Data("invalid".utf8), forType: .png)
            board.setString("fallback text", forType: .string)
            controller.paste(nil)
            check(controller.activeRich == nil && controller.activeDocument.lineText(0) == "fallback text",
                  "invalid image falls back to clipboard text")
            controller.newDocument()
            controller.toggleHex(nil)
            board.clearContents()
            board.setData(png, forType: .png)
            controller.paste(nil)
            check(controller.activeRich == nil && controller.activeHex?.buffer.data.isEmpty == true, "hex stays binary")
            controller.newDocument()
            board.clearContents()
            board.setString("ordinary", forType: .string)
            controller.paste(nil)
            check(controller.activeRich == nil && controller.activeDocument.lineText(0) == "ordinary", "text stays plain")
        } catch {
            print("image FAIL \(error)")
            return 1
        }
        print("image: \(checks - failures)/\(checks) passed")
        return failures == 0 ? 0 : 1
    }
}
