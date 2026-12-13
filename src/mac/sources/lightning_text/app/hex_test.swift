import AppKit

enum HexTest {
    static func run() -> Int32 {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.mainMenu = MainMenu.build(appName: "LightningText")
        SyntaxRegistry.register(DefaultSyntaxes.all)
        let clipboard = NSPasteboard.withUniqueName()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            clipboard.releaseGlobally()
            try? FileManager.default.removeItem(at: directory)
        }
        var checks = 0
        var failures = 0
        func check(_ ok: Bool, _ message: String) {
            checks += 1
            if !ok {
                print("hex FAIL \(message)")
                failures += 1
            }
        }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let url = directory.appendingPathComponent("sample.bin")
            let copy = directory.appendingPathComponent("copy.bin")
            let original = Data(UInt8.min...UInt8.max)
            try original.write(to: url)
            let controller = MainWindowController(pasteboard: clipboard)
            controller.showWindow(nil)
            controller.open(urls: [url])
            guard let grid = controller.activeHex, let window = controller.window else {
                print("hex FAIL automatic binary mode")
                return 1
            }
            let bytes = grid.buffer
            window.contentView?.layoutSubtreeIfNeeded()
            check(window.firstResponder === grid, "grid receives focus")
            check(bytes.data == original && !controller.hasUnsavedChanges, "all 256 byte values")
            check((try? controller.activeDocument.textDocument()) == nil, "unsafe text switch blocked")
            try controller.activeDocument.save()
            check(try Data(contentsOf: url) == original, "untouched file saves byte for byte")

            func key(_ characters: String, _ code: UInt16 = 0, _ flags: NSEvent.ModifierFlags = []) {
                guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, characters: characters, charactersIgnoringModifiers: characters,
                    isARepeat: false, keyCode: code) else { return }
                grid.keyDown(with: event)
            }
            func mouse(_ offset: Int, ascii: Bool = false, drag: Bool = false) {
                let point = grid.convert(grid.pointForByte(offset, ascii: ascii), to: nil)
                guard let event = NSEvent.mouseEvent(with: drag ? .leftMouseDragged : .leftMouseDown,
                    location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
                    else { return }
                if drag { grid.mouseDragged(with: event) } else { grid.mouseDown(with: event) }
            }

            mouse(15)
            key("a")
            check(bytes.data[15] == 0xAF && bytes.lowNibble, "first digit preserves low bits")
            key("5")
            check(bytes.data[15] == 0xA5 && bytes.offset == 16, "second digit crosses row")
            check(controller.hasUnsavedChanges, "dirty flag")
            controller.undo(nil)
            check(bytes.data == original && !controller.hasUnsavedChanges, "two digits undo as one byte")
            controller.redo(nil)
            check(bytes.data[15] == 0xA5, "byte redo")
            controller.saveDocument(nil)
            var expected = original
            expected[15] = 0xA5
            check(try Data(contentsOf: url) == expected && !bytes.isDirty, "save changes exactly one byte")
            controller.undo(nil)
            check(bytes.isDirty, "undo past save is dirty")
            controller.redo(nil)
            check(!bytes.isDirty, "return to saved state")
            mouse(20, ascii: true)
            key("Z")
            check(bytes.data[20] == 90 && bytes.ascii, "ASCII overtype")
            key("\t", 48)
            check(!bytes.ascii, "Tab switches columns")
            controller.toggleHexInsert(nil)
            key("f")
            key("f")
            check(bytes.data[21] == 255 && bytes.data[22] == 21 && bytes.data.count == 257, "insert byte")
            key("", 51)
            check(bytes.data[21] == 21 && bytes.data.count == 256, "backspace")
            mouse(7)
            mouse(17, drag: true)
            check(bytes.range == 7..<18, "drag across group and line")
            let selected = bytes.data.subdata(in: bytes.range)
            controller.cut(nil)
            check(bytes.data.count == 245 && bytes.offset == 7, "cut range")
            check(clipboard.string(forType: .string)?.hasPrefix("07 08 09") == true, "hex clipboard")
            controller.paste(nil)
            check(bytes.data[7..<18] == selected && bytes.data.count == 256, "raw paste round trip")
            clipboard.clearContents()
            clipboard.setString("0Z", forType: .string)
            let before = bytes.data
            controller.paste(nil)
            check(bytes.data == before, "invalid paste is atomic")
            clipboard.clearContents()
            clipboard.setString("00 ff\n1a", forType: .string)
            controller.paste(nil)
            check(bytes.data[18..<21] == Data([0, 255, 26]), "paste mixed case and whitespace")
            key("", 119)
            key("7")
            key("d")
            check(bytes.data.last == 0x7D && bytes.offset == bytes.data.count, "append at EOF")
            key("", 123, .shift)
            check(bytes.range.count == 1, "shift selection")
            key("", 117)
            check(bytes.data.last == 255, "forward delete selection")
            controller.showGotoLine(nil)
            controller.overlayDidChangeQuery(":0x1f")
            if let item = controller.overlayItems.first { controller.overlayDidChoose(item, index: 0) }
            check(bytes.offset == 31, "hex offset")
            controller.showGotoLine(nil)
            controller.overlayDidChangeQuery(":16")
            if let item = controller.overlayItems.first { controller.overlayDidChoose(item, index: 0) }
            check(bytes.offset == 16, "decimal offset")
            controller.showFind(nil)
            controller.findPanel?.searchField.stringValue = "00FF1A"
            controller.findPanelNext()
            check(bytes.range == 18..<21, "find bytes from caret")
            controller.findPanelReplace(with: "AB CD", all: false)
            check(bytes.data[18..<20] == Data([0xAB, 0xCD]), "replace match")
            controller.hideFindPanel()
            controller.selectAll(nil)
            check(bytes.range == 0..<bytes.data.count, "select all")
            key("", 51)
            check(bytes.data.isEmpty, "delete all")
            key("0")
            key("0")
            check(bytes.data == Data([0]), "edit empty file")
            try controller.activeDocument.save(to: copy)
            check(try Data(contentsOf: copy) == Data([0]), "binary Save As")
            check(try Data(contentsOf: url) == expected, "Save As preserves source")
            key("d")
            try controller.activeDocument.save()
            key("e")
            controller.undo(nil)
            check(bytes.data == Data([0, 0xD0]) && !bytes.isDirty, "save between nibbles")
            controller.redo(nil)
            do {
                try controller.activeDocument.save(to: directory)
                check(false, "write to directory must fail")
            } catch {
                check(controller.activeDocument.url == copy && bytes.isDirty, "failed save preserves path and edits")
            }
            controller.newDocument()
            controller.previousTab(nil)
            check(controller.activeHex === grid && window.firstResponder === grid, "switch tabs keeps hex state")
            let plain = directory.appendingPathComponent("mixed.txt")
            let mixed = Data([0xEF, 0xBB, 0xBF]) + Data("abc\r\n汉字\n".utf8)
            try mixed.write(to: plain)
            controller.open(urls: [plain])
            check(controller.activeHex == nil, "UTF-8 opens as text")
            controller.toggleHex(nil)
            check(controller.activeHex?.buffer.data == mixed, "mixed line endings and BOM retained")
            controller.activeHex?.buffer.move(to: 3)
            controller.activeHex?.buffer.write(Data([88]))
            controller.toggleHex(nil)
            check(controller.activeDocument.lineText(0) == "Xbc" && controller.activeDocument.isDirty, "unsaved hex to text")
            controller.toggleHex(nil)
            var changed = mixed
            changed[3] = 88
            check(controller.activeHex?.buffer.data == changed, "hex to text to hex is lossless")
            controller.toggleHex(nil)
            controller.activeDocument.insertPastedText("new")
            controller.open(urls: [plain], asHex: true)
            check(controller.activeHex?.buffer.data.starts(with: [0xEF, 0xBB, 0xBF, 110, 101, 119]) == true,
                  "open existing tab in hex includes unsaved text")
            let session = directory.appendingPathComponent("session.json")
            controller.newDocument()
            controller.previousTab(nil)
            let expectedDraft = controller.activeHex?.buffer.data
            try controller.saveSession(to: session)
            let restored = MainWindowController(pasteboard: clipboard)
            try restored.restoreSession(from: session)
            check(restored.activeDocument.url == plain && restored.activeHex?.buffer.data == expectedDraft &&
                  restored.activeDocument.isDirty, "session restores unsaved edits in explicit hex mode")
            check(restored.tabs.count == 2, "session omits empty unmodified buffers")
            let legacy: [String: Any] = ["files": [plain.path], "active": 0]
            try JSONSerialization.data(withJSONObject: legacy).write(to: session)
            let oldSession = MainWindowController(pasteboard: clipboard)
            try oldSession.restoreSession(from: session)
            check(oldSession.activeDocument.url == plain && oldSession.activeHex == nil,
                  "old session format loads normally")
            let raw = directory.appendingPathComponent("data.unknown")
            for sample in [Data([0, 65]), Data([0xFF, 0xFE, 1]), Data([0xEF, 0xBB, 0xBF, 255])] {
                try sample.write(to: raw)
                check(try Document.load(url: raw).binary?.data == sample, "NUL or malformed BOM detection")
            }
            let pattern = BinaryBuffer(data: Data("ABABxAB".utf8))
            let needle = Data("AB".utf8)
            check(pattern.find(needle, backwards: true) && pattern.offset == 5, "previous wraps")
            check(pattern.find(needle) && pattern.offset == 0, "next wraps")
            check(pattern.replaceMatches(needle, with: Data([0]), all: true) == 3, "replace all count")
            check(pattern.data == Data([0, 0, 120, 0]), "shrinking replace all")
            pattern.undo()
            check(pattern.data == Data("ABABxAB".utf8) && !pattern.isDirty, "replace all atomic undo")
            check(BinaryBuffer.parse("123", ascii: false) == nil, "odd digit rejected")
            check(BinaryBuffer.parse("hello", ascii: true) == Data("hello".utf8), "ASCII query")
            check(BinaryBuffer.parse("汉", ascii: true) == nil, "non-ASCII rejected")

            // Apply every possible pair of hex digits and walk the complete
            // undo/redo history, including unchanged high or low nibbles.
            let sequence = BinaryBuffer(data: Data(repeating: 0xA5, count: 256))
            for value in UInt8.min...UInt8.max {
                sequence.typeHex(value >> 4)
                sequence.typeHex(value & 15)
            }
            check(sequence.data == original, "type all 256 byte values")
            for _ in 0..<255 { sequence.undo() }
            check(sequence.data == Data(repeating: 0xA5, count: 256) && !sequence.isDirty, "undo all byte values")
            for _ in 0..<255 { sequence.redo() }
            check(sequence.data == original, "redo all byte values")

            let large = directory.appendingPathComponent("large.bin")
            let size = 2 * 1024 * 1024
            try Data(repeating: 0xCD, count: size).write(to: large)
            let previous = controller.activeDocument
            controller.open(urls: [large])
            check(controller.isOpeningFiles && controller.activeDocument === previous, "open asynchronously")
            let deadline = Date().addingTimeInterval(10)
            while controller.isOpeningFiles && Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.005))
            }
            guard controller.activeDocument.url == large, let largeGrid = controller.activeHex,
                  largeGrid.buffer.data.count == size else {
                print("hex FAIL did not load the 2 MiB file")
                return 1
            }
            largeGrid.buffer.move(to: size - 1)
            largeGrid.buffer.write(Data([0xFE]))
            largeGrid.changed()
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            check(largeGrid.visibleRect.contains(largeGrid.pointForByte(size, ascii: false)), "scroll to EOF at 2 MiB")
            controller.saveDocument(nil)
            let saved = try Data(contentsOf: large)
            check(saved.count == size && saved.last == 0xFE && saved.dropLast().allSatisfy { $0 == 0xCD },
                  "large file only changes last byte")
        } catch {
            print("hex FAIL \(error)")
            return 1
        }
        print("hex: \(checks - failures)/\(checks) passed")
        return failures == 0 ? 0 : 1
    }
}
