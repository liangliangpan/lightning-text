import AppKit

enum TabTest {
    static func run() -> Int32 {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let menu = MainMenu.build(appName: "LightningText")
        app.mainMenu = menu
        SyntaxRegistry.register(DefaultSyntaxes.all)
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let board = NSPasteboard.withUniqueName()
        defer {
            board.releaseGlobally()
            try? fm.removeItem(at: dir)
        }
        var checks = 0, failures = 0
        func check(_ condition: Bool, _ label: String) {
            checks += 1
            if !condition { failures += 1; print("tabs FAIL \(label)") }
        }
        let controller = MainWindowController(pasteboard: board)
        controller.showWindow(nil)
        guard let window = controller.window,
              let file = menu.items.compactMap(\.submenu).first(where: { $0.title == "File" }),
              let recent = file.item(withTitle: "Open Recent")?.submenu,
              let numbers = app.windowsMenu?.item(withTitle: "Select Tab")?.submenu else {
            print("tabs FAIL missing window or menus")
            return 1
        }
        let bar = controller.tabBarForPreview
        let session = dir.appendingPathComponent("session.json")
        func mouse(_ type: NSEvent.EventType, _ point: NSPoint) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: bar.convert(point, to: nil), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        func point(_ index: Int, _ fraction: CGFloat = 0.3) -> NSPoint {
            let rect = bar.tabFrameForTesting(at: index)
            return NSPoint(x: rect.minX + fraction * rect.width, y: rect.midY)
        }
        func drag(_ from: Int, _ to: NSPoint) {
            window.sendEvent(mouse(.leftMouseDown, point(from)))
            window.sendEvent(mouse(.leftMouseDragged, to))
            window.sendEvent(mouse(.leftMouseUp, to))
        }
        func choose(_ title: String, in menu: NSMenu?) {
            guard let menu, let item = menu.item(withTitle: title), item.isEnabled else {
                check(false, "unavailable menu item \(title)")
                return
            }
            menu.performActionForItem(at: menu.index(of: item))
        }
        func context(_ index: Int) -> NSMenu? { bar.menu(for: mouse(.rightMouseDown, point(index))) }
        func answer(_ responses: [NSApplication.ModalResponse], _ action: () -> Void) {
            var pending = responses
            let timer = Timer(timeInterval: 0.05, repeats: true) { _ in
                guard NSApp.modalWindow != nil else { return }
                NSApp.stopModal(withCode: pending.isEmpty ? .abort : pending.removeFirst())
            }
            RunLoop.main.add(timer, forMode: .modalPanel)
            action()
            timer.invalidate()
            check(pending.isEmpty, "expected \(responses.count) modal prompts")
        }
        func key(_ chars: String, _ code: UInt16, _ modifiers: NSEvent.ModifierFlags = .command) {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)!
            check(menu.performKeyEquivalent(with: event), "menu dispatch \(chars)")
        }
        // Accessory processes can have no key window. Bind the real menu to
        // the same controller that the responder chain targets in the app.
        func bind(_ menu: NSMenu) {
            for item in menu.items {
                if let sub = item.submenu { bind(sub) }
                else if let action = item.action, item.target == nil, controller.responds(to: action) {
                    item.target = controller
                }
            }
        }
        bind(menu)
        do {
            let files = ["A/note.txt", "B/note.txt", "C.swift", "bytes.bin"].map { dir.appendingPathComponent($0) }
            for url in files {
                try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data("alpha\n\n中文😀\nlast".utf8).write(to: url)
            }
            controller.open(urls: files)
            window.contentView?.layoutSubtreeIfNeeded()
            check(controller.tabs.count == 4 && controller.activeHex != nil, "replace startup placeholder")
            file.update()
            check(recent.delegate === controller && file.item(withTitle: "Open Recent")?.isEnabled == true, "recent menu available")
            let dismiss = Timer(timeInterval: 0.12, repeats: false) { _ in recent.cancelTracking() }
            RunLoop.main.add(dismiss, forMode: .common)
            recent.popUp(positioning: nil, at: point(0), in: bar)
            dismiss.invalidate()
            check(recent.items.filter { $0.title.contains("note.txt") }.count == 2 &&
                  Set(recent.items.map(\.title)).count == recent.items.count, "same names disambiguated")
            choose("Copy File Path", in: context(1))
            check(board.string(forType: .string) == files[1].path && controller.activeDocument.url == files[3],
                  "right-click targets inactive file without switching")
            check(context(0)?.item(withTitle: TabAction.left.rawValue)?.isEnabled == false &&
                  context(3)?.item(withTitle: TabAction.right.rawValue)?.isEnabled == false, "disable empty ranges")
            let original = controller.tabs[0]
            original.document.insertPastedText("abc")
            drag(0, point(2, 0.8))
            check(controller.tabs[2] === original && window.firstResponder === original.focus, "drag right with focus")
            controller.undo(nil)
            check(!original.document.isDirty && original.document.lineText(0) == "alpha", "drag retains undo")
            drag(2, point(0))
            check(controller.tabs[0] === original && controller.activeDocument === original.document, "drag left")
            let neighbor = controller.tabs[1]
            window.sendEvent(mouse(.leftMouseDown, point(0)))
            window.sendEvent(mouse(.leftMouseDragged, point(1, 0.18)))
            check(bar.tabs.indices.map { bar.displayedIndex(at: $0) } == [1, 0, 2, 3] &&
                  controller.tabs[0] === original, "preview adjacent right drop before committing")
            window.sendEvent(mouse(.leftMouseUp, point(1, 0.18)))
            check(controller.tabs[1] === original && controller.tabs[0] === neighbor, "right onto near half")
            drag(1, point(0, 0.86))
            check(controller.tabs[0] === original && controller.tabs[1] === neighbor, "left onto near half")
            window.sendEvent(mouse(.leftMouseDown, point(0)))
            window.sendEvent(mouse(.leftMouseUp, point(2, 0.2)))
            check(controller.tabs[2] === original && controller.activeDocument === original.document,
                  "coalesced drag across multiple tabs")
            drag(2, point(0, 0.5))
            check(controller.tabs[0] === original, "drop on center moving left")
            let upperEdge = NSPoint(x: point(0).x, y: bar.tabFrameForTesting(at: 0).minY - 3)
            let aboveWindow = NSPoint(x: point(1).x, y: -16)
            window.sendEvent(mouse(.leftMouseDown, upperEdge))
            window.sendEvent(mouse(.leftMouseDragged, aboveWindow))
            check(bar.displayedIndex(at: 1) == 0, "reorder preview starts in the gap above a tab")
            window.sendEvent(mouse(.leftMouseUp, aboveWindow))
            check(controller.tabs[1] === original, "small upward drift still commits the drop")
            drag(1, point(0))
            drag(0, NSPoint(x: point(2).x, y: bar.bounds.maxY + 80))
            check(controller.tabs[0] === original && bar.displayedIndex(at: 0) == 0, "dropping outside cancels preview")
            key("9", 25)
            check(controller.activeDocument.url == files[3], "Command 9 goes to last tab")
            key("1", 18)
            check(controller.activeDocument.url == files[0] && numbers.items.count == 9, "number shortcuts")
            key("}", 30, [.shift, .command])
            check(controller.activeDocument.url == files[1], "next tab with shifted bracket")
            key("{", 33, [.shift, .command])
            check(controller.activeDocument.url == files[0], "previous tab with shifted bracket")

            let doc = original.document
            key("P", 35, [.shift, .command])
            check(controller.overlayItems.contains { $0.title == "File: Save All" }, "Command Palette lists Save All")
            controller.overlayDidCancel()
            doc.selections.setPrimary(.caret(0))
            key("D", 2, [.shift, .command])
            check(doc.lineText(1) == "alpha", "duplicate shortcut keeps shift")
            if doc.isDirty { controller.undo(nil) }
            key("Z", 6, [.shift, .command])
            check(doc.lineText(1) == "alpha", "redo shortcut keeps shift")
            if doc.isDirty { controller.undo(nil) }
            key("]", 30)
            check(doc.lineText(0) != "alpha", "unshifted bracket still indents")
            key("[", 33)
            check(doc.lineText(0) == "alpha", "unshifted bracket still outdents")
            controller.undo(nil)
            controller.undo(nil)
            doc.selections.setPrimary(Selection(2, 12))
            key("L", 37, [.shift, .command])
            check(doc.selections.items == [Selection(2, 5), .caret(6), Selection(7, 11)], "split with emoji and empty line")
            key("u", 32)
            check(doc.selections.primary == Selection(2, 12) && !doc.isDirty, "undo just the selection")
            doc.selections.setPrimary(.caret(2))
            key("l", 37)
            check(doc.selections.primary == Selection(0, 6), "select line with newline")
            key("l", 37)
            check(doc.selections.primary == Selection(0, 7), "repeat Command L adds next line")
            doc.selections.setPrimary(Selection(12, 2))
            controller.splitIntoLines(nil)
            check(doc.selections.items == [Selection(5, 2), .caret(6), Selection(11, 7)] &&
                  doc.selections.primaryIndex == 0, "split backwards across an empty line")
            doc.selections.setPrimary(Selection(0, 5))
            let chord = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: "k", charactersIgnoringModifiers: "k", isARepeat: false, keyCode: 40)!
            original.editor.keyDown(with: chord)
            key("u", 32)
            check(doc.lineText(0) == "ALPHA", "menu shortcut preserves case chord")
            controller.undo(nil)
            doc.selections.setPrimary(.caret(1))
            doc.insertPastedText("!")
            let afterEdit = doc.selections.primary
            controller.undoSelection(nil)
            check(doc.selections.primary == afterEdit, "selection undo stays within revision")
            controller.undo(nil)

            controller.tabs[3].document.binary?.select(Selection(1, 4))
            controller.tabs[2].document.selections.setPrimary(Selection(2, 5))
            choose("Close Tabs to the Right", in: context(1))
            check(controller.tabs.count == 2 && controller.activeDocument === doc, "close right from inactive tab")
            try Data("updated".utf8).write(to: files[2])
            key("T", 17, [.command, .shift])
            check(controller.activeDocument.url == files[2] && controller.activeDocument.lineText(0) == "updated" &&
                  controller.activeDocument.selections.primary == Selection(2, 5), "reopen disk contents and selection")
            controller.reopenClosedTab(nil)
            check(controller.tabs.compactMap { $0.document.url } == files &&
                  controller.activeHex?.buffer.selection == Selection(1, 4), "reopen restores order and byte range")
            controller.closeTab(index: 1)
            recent.delegate?.menuNeedsUpdate?(recent)
            if let choice = recent.items.first(where: { $0.toolTip == files[1].path }) {
                choose(choice.title, in: recent)
            } else { check(false, "recent item exists") }
            check(controller.activeDocument.url == files[1] && controller.history.closed.isEmpty,
                  "recent open removes stale closed entry")
            controller.open(urls: [files[1]])
            check(controller.history.recent.count == 4 && controller.tabs.count == 4 &&
                  controller.history.recent.first?.path == files[1].path, "recent deduplicated")

            // A failed save stops the batch before any later file is touched.
            let second = controller.tabs[1].document
            let bytes = controller.tabs[2].document.binary
            doc.selections.setPrimary(.caret(0))
            doc.insertPastedText("first ")
            second.insertPastedText("second ")
            bytes?.replace(0..<1, with: Data([0xFF]))
            try Data("external".utf8).write(to: files[2])
            answer([.alertFirstButtonReturn]) { controller.saveAllDocuments(nil) }
            check(!doc.isDirty && second.isDirty && bytes?.isDirty == true && controller.activeDocument === second,
                  "cancel conflict stops save all and focuses conflict")
            check(try String(contentsOf: files[2], encoding: .utf8) == "external", "cancel preserves external file")
            check(try Data(contentsOf: files[3]).first == 0x61, "later file untouched")
            answer([.alertThirdButtonReturn]) { key("s", 1, [.command, .option]) }
            check(!controller.hasUnsavedChanges && controller.activeDocument === second, "save all with explicit overwrite")
            check(try Data(contentsOf: files[3]).first == 0xFF, "binary saved")
            check(try String(contentsOf: files[0], encoding: .utf8).hasPrefix("first "), "text saved")
            doc.insertPastedText("discard-this-draft")
            second.insertPastedText("pending")
            answer([.alertThirdButtonReturn, .alertSecondButtonReturn]) {
                CommandCatalog.perform(id: "tab.all", on: controller)
            }
            check(controller.tabs.count == 4 && doc.isDirty && second.isDirty, "cancel second prompt keeps all tabs")
            choose("Close Unmodified Tabs", in: context(1))
            check(controller.tabs.count == 2 && controller.tabs[0].document === doc &&
                  controller.tabs[1].document === second, "close only unmodified tabs")
            answer([.alertThirdButtonReturn]) { choose("Close Other Tabs", in: context(1)) }
            check(controller.tabs.count == 1 && controller.activeDocument === second, "close others")
            answer([.alertThirdButtonReturn]) { controller.closeTab() }
            check(controller.tabs.count == 1 && controller.activeDocument.url == nil &&
                  !controller.hasUnsavedChanges, "closing last file leaves placeholder")
            try controller.saveSession(to: session)
            let data = try Data(contentsOf: session)
            check(!String(decoding: data, as: UTF8.self).contains("discard-this-draft") &&
                  controller.history.closed.allSatisfy { $0.entry.draft == nil }, "history contains no draft")
            let restored = MainWindowController(pasteboard: board)
            try restored.restoreSession(from: session)
            check(restored.history.recent.count == 4 && restored.history.closed.count == 4,
                  "history survives restart with no open files")
            try fm.removeItem(at: files[2])
            restored.reopenClosedTab(nil)
            check(restored.tabs.count == 1 && restored.activeDocument.url == files[0] &&
                  restored.activeDocument.lineText(0) == "first alpha", "skip missing files and never restore discarded text")
            recent.delegate?.menuNeedsUpdate?(recent)
            check(recent.items.first(where: { $0.toolTip == files[2].path })?.isEnabled == false, "missing recent disabled")
            restored.enableRecovery(at: session)
            choose("Clear Recent and Closed Files", in: recent)
            let cleared = try EditorSession.read(from: session)
            check(cleared.history?.recent.isEmpty == true && cleared.history?.closed.isEmpty == true &&
                  cleared.entries.count == 1, "clear history immediately without closing files")

            let md = dir.appendingPathComponent("images.md")
            let source = dir.appendingPathComponent("large.txt")
            try Data("notes".utf8).write(to: md)
            try Data(String(repeating: "123456789\n", count: 1500).utf8).write(to: source)
            restored.open(urls: [md])
            let pixel = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: 0, bitsPerPixel: 0)!
            let png = pixel.representation(using: .png, properties: [:])!
            board.clearContents()
            board.setData(png, forType: .png)
            restored.paste(nil)
            restored.activeRich?.setSelectedRange(NSRange(location: 1, length: 3))
            restored.open(urls: [source], encoding: .isoLatin1)
            restored.activeDocument.insertPastedText("new")
            restored.saveAllDocuments(nil)
            let markdown = try String(contentsOf: md, encoding: .utf8)
            let asset = "assets/" + MarkdownAssets.pngName(for: png)
            check(!restored.hasUnsavedChanges && markdown.contains(asset) &&
                  (try? Data(contentsOf: dir.appendingPathComponent(asset))) == png, "save all writes Markdown and original image")
            restored.closeTab(index: 1)
            restored.reopenClosedTab(nil)
            check(restored.activeRich?.selectedRange() == NSRange(location: 1, length: 3), "Markdown image selection restored")
            restored.selectTab(at: 2)
            restored.activeEditorForPreview.setScroll(y: 560)
            restored.closeTab()
            restored.reopenClosedTab(nil)
            check(restored.activeDocument.explicitEncoding == .isoLatin1 &&
                  restored.activeEditorForPreview.scrollY == 560, "explicit encoding and text scroll position")
            restored.toggleHex(nil)
            restored.activeHex?.buffer.move(to: 13000)
            restored.activeHex?.changed()
            restored.closeTab()
            restored.reopenClosedTab(nil)
            check(restored.activeDocument.url == source && restored.activeHex?.buffer.offset == 13000,
                  "hex reopen after explicit text encoding")
            check((restored.activeHex?.visibleRect.minY ?? 0) > 0, "hex view scrolls to reopened position")

            restored.performTabAction(.left)
            check(restored.tabs.count == 1 && restored.activeDocument.url == source, "close tabs to the left")
            restored.newDocument()
            restored.activeDocument.insertPastedText("untitled discarded draft")
            let beforeDiscard = restored.history.closed.count
            answer([.alertThirdButtonReturn]) { restored.closeTab() }
            check(restored.history.closed.count == beforeDiscard, "discarded untitled draft has no history entry")
            restored.closeTab()
            recent.delegate?.menuNeedsUpdate?(recent)
            choose("large.txt", in: recent)
            check(restored.activeHex != nil, "recent file remembers mode after switching to hex")

            window.setContentSize(NSSize(width: 520, height: 350))
            let many = (0..<24).map { dir.appendingPathComponent("file-\($0).txt") }
            for url in many { try Data("scroll".utf8).write(to: url) }
            controller.open(urls: many)
            controller.selectTab(at: 0)
            window.contentView?.layoutSubtreeIfNeeded()
            let edge = NSPoint(x: bar.windowDragView.frame.minX - 8, y: point(0).y)
            let firstX = bar.tabFrameForTesting(at: 0).minX
            bar.mouseDown(with: mouse(.leftMouseDown, point(0)))
            bar.mouseDragged(with: mouse(.leftMouseDragged, edge))
            RunLoop.main.run(until: Date().addingTimeInterval(0.36))
            check(bar.tabFrameForTesting(at: 0).minX < firstX - 60, "drag at right edge auto-scrolls")
            if let path = ProcessInfo.processInfo.environment["LT_DRAG_PREVIEW"] {
                window.displayIfNeeded()
                Preview.snapshot(window: window, to: path, suffix: "")
            }
            bar.mouseUp(with: mouse(.leftMouseUp, edge))
            check(controller.activeDocument.url == many[0] && controller.tabs[0].document.url == many[1],
                  "drag beyond originally visible tabs")
            try controller.saveSession(to: session)
            let moved = try EditorSession.read(from: session)
            check(moved.entries.map(\.path) == controller.tabs.map { $0.document.url?.path } &&
                  moved.entries[moved.active].path == many[0].path, "drag order and focus persisted")
            controller.performTabAction(.all)
            check(controller.history.recent.count == 20 && controller.history.closed.count == 20,
                  "history bounded")
            controller.newDocument()
            let userBlank = controller.activeDocument
            controller.reopenClosedTab(nil)
            check(controller.tabs.contains { $0.document === userBlank }, "preserve deliberate empty tab")
        } catch {
            check(false, error.localizedDescription)
        }
        print("tabs: \(checks - failures)/\(checks) passed")
        return failures == 0 ? 0 : 1
    }
}
