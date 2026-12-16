import AppKit

enum StatusTest {
    static func run() -> Int32 {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.mainMenu = MainMenu.build(appName: "LightningText")
        SyntaxRegistry.register(DefaultSyntaxes.all)
        var checks = 0, failures = 0
        func check(_ ok: Bool, _ label: String) {
            checks += 1
            if !ok { failures += 1; print("status FAIL \(label)") }
        }
        func countMatches(_ doc: Document) {
            check(doc.characterCount == doc.string(in: 0..<doc.length).count, "cached total matches grapheme count")
        }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let controller = MainWindowController(pasteboard: board)
        controller.showWindow(nil)
        let status = controller.statusBarForTesting
        check(status.leftText.contains("0 chars") && status.leftText.contains("1 lines"), "empty buffer")
        let button = status.syntaxButton
        func layout() {
            controller.window?.contentView?.layoutSubtreeIfNeeded()
        }
        func viewSyntaxMenu() -> NSMenu? {
            app.mainMenu?.items.compactMap(\.submenu).first { $0.title == L("View") }?
                .items.first { $0.identifier?.rawValue == "Syntax Highlighting" }?.submenu
        }
        guard let viewMenu = viewSyntaxMenu(), let action = button.action else {
            print("status FAIL missing syntax controls")
            return 1
        }
        layout()
        let popup = controller.syntaxMenu
        let dismiss = Timer(timeInterval: 0.15, repeats: true) { _ in popup.cancelTracking() }
        RunLoop.main.add(dismiss, forMode: .common)
        let clicked = app.sendAction(action, to: button.target, from: button)
        dismiss.invalidate()
        check(clicked && !popup.items.isEmpty && !button.isHidden, "click status language to open the native menu")
        viewMenu.delegate?.menuNeedsUpdate?(viewMenu)
        // Accessory test processes may not have a key window.
        for item in viewMenu.items where !item.isSeparatorItem { item.target = controller }
        func checked(_ menu: NSMenu) -> [String] {
            menu.update()
            return menu.items.filter { $0.state == .on }.compactMap { $0.representedObject as? String }
        }
        func choose(_ name: String, in menu: NSMenu) {
            menu.update()
            guard let index = menu.items.firstIndex(where: { $0.representedObject as? String == name }) else {
                check(false, "missing syntax \(name)")
                return
            }
            menu.performActionForItem(at: index)
            layout()
        }
        for menu in [popup, viewMenu] {
            let names = menu.items.compactMap { $0.representedObject as? String }
            check(names.first == "Plain Text" && Set(names) == Set(SyntaxRegistry.names) &&
                  names.count == SyntaxRegistry.names.count, "all registered syntaxes available once")
            check(checked(menu) == ["Plain Text"], "plain text initially checked")
        }
        let sample = Document(string: "select id, 'blue' from users\nwhere score > 40;")
        controller.addTab(document: sample)
        sample.selections.setPrimary(Selection(7, 9))
        let revision = sample.generation
        check(sample.tokens(forLine: 0).tokens.isEmpty, "plain text starts uncolored")
        choose("SQL", in: popup)
        check(button.title == "SQL" && checked(viewMenu) == ["SQL"] &&
              sample.tokens(forLine: 0).tokens.first?.role == .keyword, "status changes syntax and View checkmark")
        check(sample.generation == revision && !sample.isDirty && !sample.canUndoContent &&
              sample.selections.primary == Selection(7, 9), "language switch preserves text, selection and history")
        if let path = ProcessInfo.processInfo.environment["LT_STATUS_PREVIEW"], let window = controller.window {
            window.setContentSize(NSSize(width: 640, height: 360))
            layout()
            Preview.snapshot(window: window, to: path, suffix: "-sql")
        }
        choose("Python", in: viewMenu)
        check(button.title == "Python" && checked(popup) == ["Python"], "View changes status and popup checkmark")
        choose("Plain Text", in: popup)
        check(sample.tokens(forLine: 0).tokens.isEmpty && checked(viewMenu) == ["Plain Text"], "clear syntax coloring")
        choose("SQL", in: viewMenu)
        controller.selectTab(at: 0)
        layout()
        check(button.title == "Plain Text" && checked(viewMenu) == ["Plain Text"], "switching tabs restores per-tab syntax")
        controller.selectTab(at: 1)
        check(checked(popup) == ["SQL"], "return to manual syntax")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt")
        defer { try? FileManager.default.removeItem(at: file) }
        do {
            try sample.save(to: file)
            let restored = try controller.snapshot().entries.first { $0.path == file.path }?.restore()
            check(sample.syntax.name == "SQL" && restored?.syntax.name == "SQL" && restored?.isDirty == false,
                  "manual syntax survives save and session restore")
            check(try Document.load(url: file).syntax.name == "Plain Text", "manual syntax does not change file associations")
        } catch { check(false, "save and restore syntax \(error)") }
        let originalLanguage = SettingsStore.shared.settings.language
        SettingsStore.shared.mutate { $0.language = "zh-Hans" }
        popup.delegate?.menuNeedsUpdate?(popup)
        check(viewSyntaxMenu()?.title == "语法高亮" && popup.items.first?.title == "纯文本" &&
              checked(popup) == ["SQL"], "localized menus retain the same checked language")
        SettingsStore.shared.mutate { $0.language = originalLanguage }
        controller.closeTabAction(nil)
        let doc = Document(string: "你😀 e\u{301}\nabc")
        controller.addTab(document: doc)
        check(doc.characterCount == 8 && doc.length == 10, "Unicode graphemes and line break")
        check(status.leftText.contains("8 chars") && status.leftText.contains("2 lines"), "total characters and lines shown")
        doc.selections.setMany([Selection(0, 3), Selection(7, 9)])
        controller.documentDidChangeSelection(doc)
        check(doc.selectedCharacterCount == 4 && status.leftText.contains("4 selected") &&
              status.leftText.contains("2 selections"), "all selected ranges included")
        doc.selections.setMany([.caret(0), .caret(7)])
        controller.documentDidChangeSelection(doc)
        check(status.leftText.contains("2 selections") && !status.leftText.contains("selected"), "multiple carets")
        doc.selectAll()
        controller.documentDidChangeSelection(doc)
        check(status.leftText.contains("8 selected"), "select all uses grapheme total")
        doc.selections.setPrimary(.caret(doc.length))
        doc.insertPastedText("\nmore")
        countMatches(doc)
        doc.undoLast()
        countMatches(doc)
        check(doc.characterCount == 8, "undo restores count")
        doc.redoLast()
        countMatches(doc)
        doc.selectAll()
        doc.insertPastedText("")
        countMatches(doc)
        doc.undoLast()
        countMatches(doc)

        let incremental = Document(string: "e\n\u{301}\n123\n")
        countMatches(incremental)
        incremental.selections.setPrimary(Selection(1, 2))
        incremental.insertPastedText("")
        countMatches(incremental)
        check(incremental.characterCount == incremental.string(in: 0..<incremental.length).count, "joining combining sequence across removed newline")
        incremental.undoLast()
        countMatches(incremental)
        for i in 0..<100 {
            incremental.selections.setPrimary(.caret(i % (incremental.length + 1)))
            incremental.insertPastedText(i % 2 == 0 ? "\n中文" : "abc")
            countMatches(incremental)
            if i % 3 == 0 {
                incremental.undoLast()
                countMatches(incremental)
            }
        }
        let large = Document(string: String(repeating: "中文 😀 hello\n", count: 30000))
        countMatches(large)
        large.selections.setPrimary(.caret(large.lineStart(15000)))
        large.insertPastedText("!")
        countMatches(large)
        large.selections.setMany([Selection(0, 2), Selection(large.length - 6, large.length - 1)])
        large.insertPastedText("X")
        countMatches(large)
        large.undoLast()
        countMatches(large)
        // Multiple edits before the next status read require a full refresh.
        large.insertPastedText("a")
        large.insertPastedText("\nb")
        countMatches(large)

        let richDoc = Document(string: "你😀 e\u{301}\nabc")
        controller.addTab(document: richDoc)
        richDoc.selections.setPrimary(.caret(richDoc.length))
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        board.setData(bitmap.representation(using: .png, properties: [:]), forType: .png)
        controller.paste(nil)
        guard let rich = controller.activeRich, let buffer = richDoc.richText else {
            check(false, "image paste opens Markdown editor")
            return 1
        }
        layout()
        check(button.isHidden && checked(popup).isEmpty, "rich editor has no syntax control")
        check(buffer.count().characters == 8 && buffer.count().images == 1, "images excluded from total characters")
        check(status.leftText.contains("8 chars") && status.leftText.contains("1 images"), "Markdown total shown")
        rich.setSelectedRange(NSRange(location: 1, length: 2))
        controller.documentDidChangeSelection(richDoc)
        check(status.leftText.contains("1 selected"), "Markdown emoji counts once")
        rich.setSelectedRange(NSRange(location: 10, length: 1))
        controller.documentDidChangeSelection(richDoc)
        check(status.leftText.contains("0 selected") && status.leftText.contains("1 images selected"), "selected image counted separately")
        rich.setSelectedRange(NSRange(location: 11, length: 0))
        rich.insertContent(NSAttributedString(string: "added", attributes: RichTextBuffer.textAttributes))
        check(buffer.count().characters == 13 && status.leftText.contains("13 chars"), "rich count cache invalidates on edits")
        controller.undo(nil)
        check(buffer.count().characters == 8, "rich undo restores character count")
        let textOnly = RichTextBuffer(content: NSAttributedString(string: "\u{fffc}"))
        check(textOnly.count().characters == 1 && textOnly.count().images == 0, "literal object marker is still a character")

        controller.selectTab(at: 1)
        doc.selectAll()
        controller.documentDidChangeSelection(doc)
        for width: CGFloat in [480, 640, 1200] {
            controller.window?.setContentSize(NSSize(width: width, height: 360))
            controller.window?.contentView?.layoutSubtreeIfNeeded()
            let layout = status.contentLayout()
            check(layout.text.contains("chars") && layout.text.contains("selected"), "counts remain visible when resizing")
            check(layout.right.allSatisfy { $0.rect.minX >= layout.left.maxX && $0.rect.maxX <= button.frame.minX },
                  "status metadata never overlaps counts or language")
            check(!button.isHidden && button.frame.maxX < status.consoleButton.frame.minX &&
                  layout.left.maxX <= button.frame.minX, "syntax button stays between metadata and console")
        }
        if let path = ProcessInfo.processInfo.environment["LT_STATUS_PREVIEW"], let window = controller.window {
            window.setContentSize(NSSize(width: 480, height: 360))
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            Preview.snapshot(window: window, to: path, suffix: "")
        }
        status.showUpload("uploading")
        layout()
        check(button.isHidden, "upload progress replaces the syntax control")
        status.showUpload(nil)
        layout()
        check(!button.isHidden, "restore syntax control after upload")
        let bytes = Document(string: "abcdef")
        controller.addTab(document: bytes)
        controller.toggleHex(nil)
        bytes.binary?.select(Selection(1, 4))
        controller.documentDidChangeSelection(bytes)
        layout()
        check(button.isHidden && checked(popup).isEmpty && popup.items.allSatisfy { !$0.isEnabled },
              "hex mode disables syntax selection")
        check(status.compactText == "6 bytes    3 bytes selected", "hex keeps byte units")
        print("status: \(checks - failures)/\(checks) passed")
        return failures == 0 ? 0 : 1
    }
}
