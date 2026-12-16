import AppKit

/// Offscreen rendering used for visual self-checks: builds the real window,
/// lets AppKit lay it out, then snapshots the content view to a PNG.
enum Preview {
    static func run(outputPath: String) {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        NSApp.mainMenu = MainMenu.build(appName: "LightningText")
        SyntaxRegistry.register(DefaultSyntaxes.all)

        if let language = ProcessInfo.processInfo.environment["LT_PREVIEW_LANGUAGE"] {
            SettingsStore.shared.mutate { $0.language = language }
        }
        if ProcessInfo.processInfo.environment["LT_PREVIEW_WRAP"] == "1" {
            SettingsStore.shared.mutate { $0.wordWrap = true }
        }
        let controller = MainWindowController()
        controller.showWindow(nil)
        guard let window = controller.window else { return }
        window.setFrame(NSRect(x: 80, y: 80, width: 1240, height: 780), display: true)

        if let file = ProcessInfo.processInfo.environment["LT_PREVIEW_GIT_FILE"] {
            let url = URL(fileURLWithPath: file)
            controller.open(urls: [url.deletingLastPathComponent(), url])
            controller.sidebarForPreview.gitButton.performClick(nil)
            RunLoop.main.run(until: Date().addingTimeInterval(1.2))
            if let text = ProcessInfo.processInfo.environment["LT_PREVIEW_GIT_MESSAGE"] {
                func fill(_ view: NSView) {
                    if view.identifier?.rawValue == "git.message", let message = view as? NSTextView {
                        message.string = text
                        message.didChangeText()
                    } else { view.subviews.forEach(fill) }
                }
                fill(controller.sidebarForPreview)
            }
            controller.focusEditor()
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
            snapshot(window: window, to: outputPath, suffix: "")
            return
        }
        let sample = makeSampleFile()
        let secondary = makeSecondaryFile()
        controller.open(urls: [sample, secondary].compactMap { $0 })
        controller.selectFirstTab()
        if ProcessInfo.processInfo.environment["LT_PREVIEW_SIDEBAR"] == "1" {
            controller.toggleSidebar()
        }
        controller.focusEditor()
        controller.applyPreviewSelection()
        if ProcessInfo.processInfo.environment["LT_PREVIEW_HEX"] == "1" {
            controller.toggleHex(nil)
            controller.activeHex?.buffer.select(Selection(32, 44))
            controller.activeHex?.changed()
        }

        // Let layout, font loading and the first draw happen.
        controller.activeEditorForPreview.caretAlwaysVisible = true
        RunLoop.main.run(until: Date().addingTimeInterval(0.9))
        snapshot(window: window, to: outputPath, suffix: "")

        controller.showFindPanelForPreview()
        controller.findPanel?.searchField.stringValue = "documents"
        controller.findPanelNext()
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        snapshot(window: window, to: outputPath, suffix: "-find")

        if let replacement = ProcessInfo.processInfo.environment["LT_PREVIEW_REPLACE"] {
            controller.showReplacePanel(nil)
            controller.findPanel?.replaceField.stringValue = replacement
            controller.findPanelNext()
            RunLoop.main.run(until: Date().addingTimeInterval(0.15))
            snapshot(window: window, to: outputPath, suffix: "-replace")
            let settings = SettingsStore.shared.settings
            SettingsStore.shared.mutate { $0.colorScheme = "Light"; $0.uiFontSize = 18 }
            RunLoop.main.run(until: Date().addingTimeInterval(0.15))
            snapshot(window: window, to: outputPath, suffix: "-light")
            SettingsStore.shared.mutate { $0 = settings }
        }
        controller.escapePressed()
        controller.showCommandPalette(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        snapshot(window: window, to: outputPath, suffix: "-palette")
    }

    private static func render(_ view: NSView) -> NSBitmapImageRep? {
        let bounds = view.bounds
        guard let rep = view.bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
        view.cacheDisplay(in: bounds, to: rep)
        return rep
    }

    // Render the entire parent before sampling. Drawing just the sample would
    // skip siblings whose drawing might extend into it.
    static func renderedRegion(_ rect: NSRect, in view: NSView) -> Data? {
        guard let image = render(view)?.cgImage else { return nil }
        let scale = CGFloat(image.width) / view.bounds.width
        let y = view.isFlipped ? rect.minY - view.bounds.minY : view.bounds.maxY - rect.maxY
        let pixels = CGRect(x: (rect.minX - view.bounds.minX) * scale, y: y * scale,
                            width: rect.width * scale, height: rect.height * scale)
        guard let region = image.cropping(to: pixels) else { return nil }
        return NSBitmapImageRep(cgImage: region).representation(using: .png, properties: [:])
    }

    static func snapshot(window: NSWindow, to path: String, suffix: String) {
        guard let view = window.contentView else { return }
        var data: Data?
        window.effectiveAppearance.performAsCurrentDrawingAppearance {
            guard let rep = render(view), let context = NSGraphicsContext(bitmapImageRep: rep) else { return }
            // Window backgrounds are outside the content view in AppKit.
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            NSColor.windowBackgroundColor.setFill()
            NSRect(x: 0, y: 0, width: rep.pixelsWide, height: rep.pixelsHigh).fill(using: .destinationOver)
            NSGraphicsContext.restoreGraphicsState()
            data = rep.representation(using: .png, properties: [:])
        }
        guard let data else { return }
        let url = URL(fileURLWithPath: path + suffix + ".png")
        try? data.write(to: url)
        print("preview: \(url.path)")
    }

    /// Everything the preview writes lives in one folder so the project
    /// sidebar screenshot shows a small, tidy tree instead of /tmp.
    private static func previewDirectory() -> URL {
        let manager = FileManager.default
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("lightning-text-preview")
        let sources = directory.appendingPathComponent("Sources")
        try? manager.createDirectory(at: sources, withIntermediateDirectories: true)
        let readme = directory.appendingPathComponent("README.md")
        if !manager.fileExists(atPath: readme.path) {
            try? "# LightningText preview project\n\nSample files for the screenshots.\n"
                .write(to: readme, atomically: true, encoding: .utf8)
        }
        let store = sources.appendingPathComponent("Store.swift")
        if !manager.fileExists(atPath: store.path) {
            try? "struct Store {\n    var items: [String] = []\n}\n"
                .write(to: store, atomically: true, encoding: .utf8)
        }
        return directory
    }

    private static func makeSampleFile() -> URL {
        let environment = ProcessInfo.processInfo.environment
        let wantsLongLine = environment["LT_PREVIEW_WRAP"] == "1" || environment["LT_PREVIEW_LONG"] == "1"
        let wrapSample = wantsLongLine
            ? "\n        // The store keeps the most recently loaded documents in memory and evicts the "
              + "oldest ones once the capacity is exceeded, so a single long line like this one wraps "
              + "onto several rows while the gutter only numbers the first of them."
            : ""
        let filler = (1...26)
            .map { "// TODO(\($0)): keep the cache warm, prune stale files and log the hit rate for sample \($0 * 7)." }
            .joined(separator: "\n")
        let source = """
        import Foundation

        /// Keep recently opened documents in memory for quick access.
        final class DocumentStore {
            private var documents: [String: Document] = [:]\(wrapSample)
            let capacity: Int = 512

            func load(_ url: URL, completion: @escaping (Result<Document, Error>) -> Void) {
                guard FileManager.default.fileExists(atPath: url.path) else {
                    completion(.failure(NSError(domain: "store", code: 404)))
                    return
                }
                do {
                    let document = try Document.load(url: url)
                    documents[url.lastPathComponent] = document
                    completion(.success(document))
                } catch {
                    completion(.failure(error))
                }
            }

            func evict(keeping count: Int) -> Int {
                let overflow = max(0, documents.count - min(count, capacity))
                guard overflow > 0 else { return 0 }
                for key in documents.keys.prefix(overflow) {
                    documents.removeValue(forKey: key)
                }
                return overflow
            }
        }

        // Numbers, operators and a string with escapes.
        let ratio = 0.75 * 3.5e-2 + 42 - 0x1F
        let greeting = "hello, \\"world\\""
        """
        let url = previewDirectory().appendingPathComponent("DocumentStore.swift")
        try? (source + "\n" + filler + "\n").write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private static func makeSecondaryFile() -> URL? {
        let source = """
        {
            "name": "lightning-text",
            "version": 1,
            "keywords": ["fast", "native", "appkit"],
            "enabled": true,
            "threshold": null
        }
        """
        let url = previewDirectory().appendingPathComponent("settings.json")
        try? source.write(to: url, atomically: true, encoding: .utf8)
        return url
    }
}

extension MainWindowController {
    func selectFirstTab() {
        selectTab(at: 0)
    }

    func focusEditor() {
        window?.makeFirstResponder(activeEditorForPreview)
    }

    /// Optional `LT_PREVIEW_SELECTION=start,length` for screenshots that show a
    /// selection.
    func applyPreviewSelection() {
        // Select the first occurrence of some text: used to screenshot a
        // selection that spans a soft-wrap boundary.
        if let needle = ProcessInfo.processInfo.environment["LT_PREVIEW_SELECT_MATCH"], !needle.isEmpty {
            let document = activeDocument
            let text = document.buffer.substring(0..<document.length)
            if let range = text.range(of: needle) {
                let start = text.utf16.distance(from: text.utf16.startIndex, to: range.lowerBound)
                let end = start + needle.utf16.count
                document.selections.setPrimary(Selection(start, min(end, document.length)))
                activeEditorForPreview.needsDisplay = true
                return
            }
        }
        guard let spec = ProcessInfo.processInfo.environment["LT_PREVIEW_SELECTION"],
              let start = Int(spec.split(separator: ",").first ?? ""),
              let length = Int(spec.split(separator: ",").last ?? "") else { return }
        let document = activeDocument
        let lower = max(0, min(start, document.length))
        let upper = max(lower, min(start + length, document.length))
        document.selections.setPrimary(Selection(lower, upper))
        activeEditorForPreview.needsDisplay = true
    }

    func showFindPanelForPreview() {
        showFind(nil)
    }
}

/// Headless-ish performance harness: `LightningText --bench <file>`.
enum Bench {
    static func run(path: String) {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        SyntaxRegistry.register(DefaultSyntaxes.all)

        let start = ProcessInfo.processInfo.systemUptime
        if ProcessInfo.processInfo.environment["LT_BENCH_WRAP"] == "1" {
            SettingsStore.shared.mutate { $0.wordWrap = true }
        }
        let controller = MainWindowController()
        controller.showWindow(nil)
        controller.window?.setFrame(NSRect(x: 0, y: 0, width: 1240, height: 780), display: true)
        let ready = ProcessInfo.processInfo.systemUptime

        let loadStart = ProcessInfo.processInfo.systemUptime
        let input = URL(fileURLWithPath: path).standardizedFileURL
        controller.open(urls: [input])
        let deadline = Date().addingTimeInterval(120)
        while controller.isOpeningFiles && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.001))
        }
        guard controller.activeDocument.url?.standardizedFileURL == input else {
            print("bench: could not open the requested file")
            exit(1)
        }
        let loaded = ProcessInfo.processInfo.systemUptime

        controller.window?.contentView?.layoutSubtreeIfNeeded()
        let laidOut = ProcessInfo.processInfo.systemUptime

        let editor = controller.activeEditorForPreview
        editor.forceTokenizeAll()
        let tokenized = ProcessInfo.processInfo.systemUptime

        let document = controller.activeDocument
        let typingStart = ProcessInfo.processInfo.systemUptime
        var offset = 0
        for index in 0..<200 {
            offset = min(document.buffer.count, offset + 37 + index)
            document.selections.setPrimary(Selection.caret(offset))
            document.insertText("x")
            editor.layoutForBench()
        }
        let typed = ProcessInfo.processInfo.systemUptime

        let size = document.buffer.count
        let lines = document.lineIndex.lineCount
        print(String(format: "bench: %.1f MB, %d lines", Double(size) / 1_048_576.0, lines))
        print(String(format: "bench: window ready %.0f ms", (ready - start) * 1000))
        print(String(format: "bench: open file   %.0f ms", (loaded - loadStart) * 1000))
        print(String(format: "bench: first layout %.0f ms", (laidOut - loaded) * 1000))
        print(String(format: "bench: tokenize all %.0f ms", (tokenized - laidOut) * 1000))
        print(String(format: "bench: 200 edits   %.2f ms/keystroke", (typed - typingStart) * 1000 / 200))
        if ProcessInfo.processInfo.environment["LT_BENCH_VERIFY"] == "1" {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt")
            defer { try? FileManager.default.removeItem(at: file) }
            do {
                try document.save(to: file)
                let copy = try Document.load(url: file)
                guard copy.buffer.units == document.buffer.units,
                      controller.gitHistory.makeSidebar(host: controller) != nil,
                      PluginLibrary.shared.enabled(PluginLibrary.drawIOID) != nil else { exit(1) }
                print("bench: roundtrip and plug-ins verified")
            } catch { print(error); exit(1) }
        }
        _ = controller
    }
}

/// Verifies every menu item can find a target in the responder chain.
enum MenuTest {
    static func run() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let menu = MainMenu.build(appName: "LightningText")
        NSApp.mainMenu = menu
        SyntaxRegistry.register(DefaultSyntaxes.all)

        let controller = MainWindowController()
        controller.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        controller.window?.makeKeyAndOrderFront(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        let window = controller.window
        print("menutest: window=\(window != nil) firstResponder=\(String(describing: window?.firstResponder))")
        var walker: NSResponder? = window?.firstResponder ?? window
        var dump: [String] = []
        var guardCount = 0
        while let current = walker, guardCount < 12 {
            dump.append(String(describing: type(of: current)))
            walker = current.nextResponder
            guardCount += 1
        }
        print("menutest chain: " + dump.joined(separator: " -> "))

        func chainTarget(_ action: Selector) -> NSResponder? {
            var responder: NSResponder? = window?.firstResponder ?? window
            while let current = responder {
                if current.responds(to: action) { return current }
                responder = current.nextResponder
            }
            return nil
        }

        guard let viewMenu = menu.items.compactMap(\.submenu).first(where: { $0.title == L("View") }),
              let syntax = viewMenu.item(withTitle: L("Syntax Highlighting"))?.submenu else {
            preconditionFailure("Missing View → Syntax Highlighting")
        }
        syntax.delegate?.menuNeedsUpdate?(syntax)
        // A command-line test window can stay in the background. In that
        // case resolve the same action through its first responder.
        if window?.isKeyWindow != true {
            for item in syntax.items {
                if let action = item.action { item.target = chainTarget(action) }
            }
        }
        syntax.update()
        guard let sql = syntax.item(withTitle: "SQL"), let plain = syntax.item(withTitle: L("Plain Text")) else {
            preconditionFailure("Missing syntax choices")
        }
        precondition(plain.state == .on && sql.isEnabled)
        syntax.performActionForItem(at: syntax.index(of: sql))
        syntax.update()
        precondition(controller.activeDocument.syntax.name == "SQL" && sql.state == .on && plain.state == .off,
                     "View changes syntax through the editor's responder chain")
        syntax.performActionForItem(at: syntax.index(of: plain))

        var missing: [String] = []
        var checked = 0
        func walk(_ menu: NSMenu, path: String) {
            for item in menu.items {
                if let submenu = item.submenu {
                    walk(submenu, path: path + item.title + " > ")
                    continue
                }
                guard let action = item.action else { continue }
                // App- and window-level items are resolved by AppKit itself.
                if item.target === NSApp || NSApp.responds(to: action) { continue }
                if window?.responds(to: action) == true { continue }
                checked += 1
                if chainTarget(action) == nil {
                    missing.append(path + item.title + "  [\(action)]")
                }
            }
        }
        for item in menu.items {
            if let submenu = item.submenu { walk(submenu, path: item.title + " > ") }
        }
        print("menutest: \(checked) actions checked, \(missing.count) without target")
        for line in missing { print("  MISSING \(line)") }

        precondition(missing.isEmpty, "Every action needs a target")
        guard let help = menu.items.compactMap(\.submenu).first(where: { $0.title == L("Help") }),
              let spotlight = app.helpMenu else { preconditionFailure("Missing Help menu") }
        help.update()
        precondition(spotlight !== help && spotlight.supermenu == nil &&
                     help.items.first?.action == #selector(MainWindowController.gettingStarted(_:)) &&
                     help.items.allSatisfy { $0.view == nil }, "Help starts with Getting Started, without Spotlight")
        precondition(help.items.contains { $0.action == #selector(MainWindowController.openShortcutSettings(_:)) } &&
                     help.items.contains { $0.action == #selector(MainWindowController.openReadme(_:)) } &&
                     help.items.filter { $0.action == #selector(MainWindowController.openProjectPage(_:)) }.count == 4,
                     "Help retains documentation, shortcuts and GitHub links")
        precondition(!viewMenu.items.contains { $0.title.contains("Transparency") },
                     "Transparency is managed exclusively in Settings")
        controller.openPreferences(nil)
        precondition(controller.settingsWindow?.controlsForTesting["opacity"] != nil,
                     "Settings includes transparency")
        controller.settingsWindow?.close()
    }
}

/// End-to-end typing check: synthesizes key events and asserts the document
/// text, so the NSTextInputClient path is exercised without a human.
enum TypeTest {
    static func run() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        NSApp.mainMenu = MainMenu.build(appName: "LightningText")
        SyntaxRegistry.register(DefaultSyntaxes.all)

        let controller = MainWindowController()
        controller.showWindow(nil)
        guard let window = controller.window else { return }
        window.makeKeyAndOrderFront(nil)
        let editor = controller.activeEditorForPreview
        window.makeFirstResponder(editor)
        let document = controller.activeDocument

        func press(_ characters: String, code: UInt16, flags: NSEvent.ModifierFlags = []) {
            guard let event = NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                characters: characters,
                charactersIgnoringModifiers: characters,
                isARepeat: false,
                keyCode: code
            ) else { return }
            NSApp.sendEvent(event)
        }

        press("h", code: 4)
        press("i", code: 34)
        press("\r", code: 36)
        press("x", code: 7)
        let typed = document.buffer.substring(0..<document.buffer.count)
        print("typetest: after typing -> \(typed.debugDescription)")
        precondition(typed == "hi\nx", "typing failed")

        press("\u{7F}", code: 51)          // backspace removes "x"
        print("typetest: after backspace -> \(document.buffer.substring(0..<document.buffer.count).debugDescription)")
        precondition(document.buffer.substring(0..<document.buffer.count) == "hi\n", "backspace failed")

        // A standalone harness can have no key window. Give the real menu
        // item the same target it resolves via the live responder chain.
        let undoItem = NSApp.mainMenu?.items.compactMap { $0.submenu?.item(withTitle: "Undo") }.first
        if NSApp.keyWindow == nil { undoItem?.target = controller }
        press("z", code: 6, flags: .command)
        print("typetest: after undo -> \(document.buffer.substring(0..<document.buffer.count).debugDescription)")

        precondition(document.lineText(1) == "x", "⌘Z should undo backspace")
        press("\t", code: 48)              // tab inserts indentation
        print("typetest: after tab -> \(document.buffer.substring(0..<document.buffer.count).debugDescription)")

        press("/", code: 44, flags: .command)   // toggle comment
        print("typetest: after comment -> \(document.buffer.substring(0..<document.buffer.count).debugDescription)")

        // Keyboard selection: shift+arrow extends, typing replaces, ⌘A selects all.
        controller.selectAll(nil)
        var state = document.selections.primary
        print("typetest:   after cmd+A -> \(state.start)..<\(state.end) len=\(document.buffer.count)")
        editor.insertText("hello world", replacementRange: NSRange(location: NSNotFound, length: 0))
        state = document.selections.primary
        print("typetest:   after insert -> \(state.start)..<\(state.end) len=\(document.buffer.count)")
        press("\u{F771}", code: 119)            // ⌘→  end of document
        state = document.selections.primary
        print("typetest:   after cmd+right -> \(state.start)..<\(state.end)")
        press("\u{F702}", code: 123, flags: .shift)  // ⇧←
        press("\u{F702}", code: 123, flags: .shift)
        press("\u{F702}", code: 123, flags: .shift)
        press("\u{F702}", code: 123, flags: .shift)
        press("\u{F702}", code: 123, flags: .shift)
        var selection = document.selections.primary
        print("typetest: shift+left -> \(selection.start)..<\(selection.end) [\(document.buffer.substring(selection.start..<selection.end))]")
        precondition(selection.start == 6 && selection.end == 11, "shift+arrow selection")

        press("X", code: 7)
        print("typetest: type over selection -> \(document.buffer.substring(0..<document.buffer.count).debugDescription)")
        precondition(document.buffer.substring(0..<document.buffer.count) == "hello X", "typing replaces selection")

        controller.selectAll(nil)
        selection = document.selections.primary
        let total = document.buffer.count
        print("typetest: cmd+A -> \(selection.start)..<\(selection.end) of \(total)")
        precondition(selection.start == 0 && selection.end == total, "select all")

        print("typetest: ok")
    }
}

/// Simulates real mouse gestures against the editor and reports the resulting
/// selections, so click/drag behaviour is verifiable without a human.
enum MouseTest {
    static func run() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        SyntaxRegistry.register(DefaultSyntaxes.all)

        let path = NSTemporaryDirectory() + "mousetest.txt"
        let content = "alpha beta gamma\nsecond line here\nthird\nshort\nlast line\n"
        try? content.write(toFile: path, atomically: true, encoding: .utf8)

        let controller = MainWindowController()
        controller.showWindow(nil)
        guard let window = controller.window else { return }
        window.setFrame(NSRect(x: 0, y: 0, width: 1240, height: 780), display: true)
        window.makeKeyAndOrderFront(nil)
        controller.open(urls: [URL(fileURLWithPath: path)])
        window.contentView?.layoutSubtreeIfNeeded()

        let editor = controller.activeEditorForPreview
        let document = controller.activeDocument
        print("mousetest: length=\(document.length) lines=\(document.lineCount)")

        func mouse(_ type: NSEvent.EventType, line: Int, column: Int, clicks: Int = 1, flags: NSEvent.ModifierFlags = []) {
            let point = editor.pointFor(line: line, column: column)
            let inWindow = editor.convert(point, to: nil)
            guard let event = NSEvent.mouseEvent(
                with: type, location: inWindow, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: clicks, pressure: 1
            ) else { return }
            switch type {
            case .leftMouseDown: editor.mouseDown(with: event)
            case .leftMouseDragged: editor.mouseDragged(with: event)
            case .leftMouseUp: editor.mouseUp(with: event)
            default: break
            }
        }

        func describe(_ label: String, expect: (Int, Int)) {
            let primary = document.selections.primary
            let got = (primary.start, primary.end)
            let text = document.string(in: primary.start..<primary.end)
            let ok = got == expect ? "PASS" : "FAIL"
            print("mousetest: \(ok) \(label): range=\(got.0)..<\(got.1) expected=\(expect.0)..<\(expect.1) [\(text.replacingOccurrences(of: "\n", with: "\\n"))]")
        }

        let l0 = document.lineStart(0)
        let l1 = document.lineStart(1)
        let l2 = document.lineStart(2)
        let l3 = document.lineStart(3)
        let l4 = document.lineStart(4)

        // A. plain click
        mouse(.leftMouseDown, line: 2, column: 3)
        mouse(.leftMouseUp, line: 2, column: 3)
        describe("click line2 col3", expect: (l2 + 3, l2 + 3))

        // B. drag downwards
        mouse(.leftMouseDown, line: 0, column: 2)
        mouse(.leftMouseDragged, line: 1, column: 4)
        mouse(.leftMouseUp, line: 1, column: 4)
        describe("drag down 0:2 -> 1:4", expect: (l0 + 2, l1 + 4))

        // C. drag upwards
        mouse(.leftMouseDown, line: 2, column: 4)
        mouse(.leftMouseDragged, line: 0, column: 1)
        mouse(.leftMouseUp, line: 0, column: 1)
        describe("drag up 2:4 -> 0:1", expect: (l0 + 1, l2 + 4))

        // D. shift-click keeps the existing anchor
        mouse(.leftMouseDown, line: 0, column: 2)
        mouse(.leftMouseDragged, line: 1, column: 4)
        mouse(.leftMouseUp, line: 1, column: 4)
        mouse(.leftMouseDown, line: 1, column: 9, flags: .shift)
        mouse(.leftMouseUp, line: 1, column: 9, flags: .shift)
        describe("shift-click extends", expect: (l0 + 2, l1 + 9))

        // E. double-click selects the word under the pointer
        mouse(.leftMouseDown, line: 0, column: 7, clicks: 2)
        mouse(.leftMouseUp, line: 0, column: 7, clicks: 2)
        describe("double-click word", expect: (l0 + 6, l0 + 10))

        // F. triple-click selects the line
        mouse(.leftMouseDown, line: 3, column: 1, clicks: 3)
        mouse(.leftMouseUp, line: 3, column: 1, clicks: 3)
        describe("triple-click line", expect: (l3, l4))

        // F2. dragging after a double-click extends the word selection
        mouse(.leftMouseDown, line: 0, column: 7, clicks: 2)
        mouse(.leftMouseDragged, line: 0, column: 11)
        mouse(.leftMouseUp, line: 0, column: 11)
        describe("drag after double-click", expect: (l0 + 6, l0 + 11))

        // G. click past the end of a short line
        let pastEOL = editor.convert(NSPoint(x: editor.xForColumn(line: 3, column: 5) + 240,
                                             y: editor.pointFor(line: 3, column: 0).y), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            if let event = NSEvent.mouseEvent(with: type, location: pastEOL, modifierFlags: [], timestamp: 0,
                                              windowNumber: window.windowNumber, context: nil,
                                              eventNumber: 0, clickCount: 1, pressure: 1) {
                type == .leftMouseDown ? editor.mouseDown(with: event) : editor.mouseUp(with: event)
            }
        }
        describe("click past EOL", expect: (l3 + 5, l3 + 5))

        // H. click in the gutter
        let gutter = editor.convert(NSPoint(x: 6, y: editor.pointFor(line: 1, column: 0).y), to: nil)
        if let event = NSEvent.mouseEvent(with: .leftMouseDown, location: gutter, modifierFlags: [],
                                          timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                          eventNumber: 0, clickCount: 1, pressure: 1) {
            editor.mouseDown(with: event)
        }
        describe("gutter click", expect: (l1, l1))

        // I. right-click inside a selection keeps it and offers a menu
        mouse(.leftMouseDown, line: 0, column: 0)
        mouse(.leftMouseDragged, line: 0, column: 5)
        mouse(.leftMouseUp, line: 0, column: 5)
        let insidePoint = editor.convert(editor.pointFor(line: 0, column: 2), to: nil)
        if let event = NSEvent.mouseEvent(with: .rightMouseDown, location: insidePoint, modifierFlags: [],
                                          timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                          eventNumber: 0, clickCount: 1, pressure: 1) {
            let contextMenu = editor.menu(for: event)
            let items = (contextMenu?.items.count ?? 0)
            let titles = contextMenu?.items.map(\.title).filter { !$0.isEmpty }.joined(separator: "|") ?? ""
            print("mousetest: \(items > 8 ? "PASS" : "FAIL") right-click menu: \(items) items [\(titles)]")
        }
        describe("right-click keeps selection", expect: (l0, l0 + 5))

        // J. right-click outside the selection moves the caret
        let outsidePoint = editor.convert(editor.pointFor(line: 2, column: 1), to: nil)
        if let event = NSEvent.mouseEvent(with: .rightMouseDown, location: outsidePoint, modifierFlags: [],
                                          timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                          eventNumber: 0, clickCount: 1, pressure: 1) {
            _ = editor.menu(for: event)
        }
        describe("right-click outside moves caret", expect: (l2 + 1, l2 + 1))

        // K. Both flexible and reserved title bar space support window zoom.
        window.setContentSize(NSSize(width: 780, height: 420))
        window.center()
        window.contentView?.layoutSubtreeIfNeeded()
        let unzoomed = window.frame
        let before = controller.tabs.count
        let bar = controller.tabBarForPreview
        func doubleClickTitle(at point: NSPoint) {
            let location = bar.convert(point, to: nil)
            let event = NSEvent.mouseEvent(with: .leftMouseDown, location: location, modifierFlags: [],
                                           timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                           context: nil, eventNumber: 0, clickCount: 2, pressure: 1)!
            // Like the editor gestures above, dispatch to the actual view even
            // when the test window cannot become key.
            bar.hitTest(bar.convert(point, to: bar.superview))?.mouseDown(with: event)
            RunLoop.main.run(until: Date().addingTimeInterval(0.4))
            window.contentView?.layoutSubtreeIfNeeded()
        }
        doubleClickTitle(at: NSPoint(x: bar.windowDragView.frame.minX - 30, y: bar.bounds.height - 15))
        let zoomed = window.frame
        let grew = zoomed.height > unzoomed.height && zoomed.width >= unzoomed.width
        doubleClickTitle(at: bar.windowDragView.frame.center)
        let restored = window.frame.equalTo(unzoomed)
        let ok = grew && restored && controller.tabs.count == before && controller.activeDocument === document
        print("mousetest: \(ok ? "PASS" : "FAIL") title bar zoom/restore \(unzoomed) -> \(zoomed) -> \(window.frame), \(controller.tabs.count) tabs")
        if !ok { exit(1) }
    }
}

/// Exercises the NSTextInputClient contract the way an IME (Sogou, Pinyin)
/// drives it: mark text, update the mark, then commit.
enum IMETest {
    static func run() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        SyntaxRegistry.register(DefaultSyntaxes.all)

        let controller = MainWindowController()
        controller.showWindow(nil)
        guard let window = controller.window else { return }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        let editor = controller.activeEditorForPreview
        window.makeFirstResponder(editor)
        let document = controller.activeDocument

        func text() -> String { document.buffer.substring(0..<document.buffer.count) }

        editor.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        print("ime: marked hasMarkedText=\(editor.hasMarkedText()) doc=\(text().debugDescription)")
        precondition(text().isEmpty, "marked text must not enter the document")

        editor.setMarkedText("nihao", selectedRange: NSRange(location: 5, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        precondition(text().isEmpty, "updating the mark must not enter the document")

        editor.insertText("你好", replacementRange: NSRange(location: NSNotFound, length: 0))
        print("ime: committed doc=\(text().debugDescription) hasMarkedText=\(editor.hasMarkedText())")
        precondition(text() == "你好", "commit should insert the characters exactly once")

        // A second composition right after a commit.
        editor.setMarkedText("shijie", selectedRange: NSRange(location: 6, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        editor.insertText("世界", replacementRange: NSRange(location: NSNotFound, length: 0))
        print("ime: after second commit doc=\(text().debugDescription)")
        precondition(text() == "你好世界", "second commit should append without pinyin")

        // Backspace during a composition belongs to the input method, never to
        // the document.
        editor.insertText("tail", replacementRange: NSRange(location: NSNotFound, length: 0))
        let beforeBackspace = text()
        editor.setMarkedText("nihao", selectedRange: NSRange(location: 5, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        if let backspace = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                            timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                            characters: "\u{7F}", charactersIgnoringModifiers: "\u{7F}",
                                            isARepeat: false, keyCode: 51) {
            editor.keyDown(with: backspace)
        }
        print("ime: backspace while composing doc=\(text().debugDescription) marked=\(editor.hasMarkedText())")
        precondition(text() == beforeBackspace, "backspace during composition must not delete document text")
        editor.setMarkedText("", selectedRange: NSRange(location: 0, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))

        // An IME that clears the composition with an empty mark must not leave
        // the client in a stuck "composing" state.
        let beforeClear = text()
        editor.setMarkedText("abc", selectedRange: NSRange(location: 3, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        editor.setMarkedText("", selectedRange: NSRange(location: 0, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        precondition(!editor.hasMarkedText(), "empty mark clears the composition")
        precondition(text() == beforeClear, "clearing a mark must not touch the document")

        // Cancel discards the composition; unmark accepts pending input.
        editor.setMarkedText("abc", selectedRange: NSRange(location: 3, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        precondition(text() == beforeClear, "discarding a mark must not touch the document")
        precondition(!editor.hasMarkedText(), "mark cleared")

        // The candidate panel anchors on firstRect; it must track the caret and
        // ignore whatever document range the IME claims.
        func anchor(_ line: Int, _ column: Int) -> NSRect {
            let offset = document.offset(line: line, column: column)
            document.selections.setPrimary(Selection.caret(offset))
            return editor.firstRect(forCharacterRange: NSRange(location: NSNotFound, length: 0), actualRange: nil)
        }
        controller.selectAll(nil)
        editor.insertText("aaa\nbbb\nccc\nddd\neee", replacementRange: NSRange(location: NSNotFound, length: 0))
        let top = anchor(0, 0)
        let lower = anchor(4, 2)
        let lineHeight = editor.lineHeightForPreview
        print("imetest: anchor line0=\(top) line4=\(lower)")
        // Screen coordinates grow upwards, so moving down the file decreases y.
        precondition(abs((top.origin.y - lower.origin.y) - 4 * lineHeight) < 1.5,
               "candidate panel must move down with the caret")
        precondition(lower.origin.x > top.origin.x + 10, "anchor must track the column")
        precondition(top.width >= 1 && top.height > 0, "anchor rect must have a usable size")

        print("imetest: ok")
    }
}

/// Use a private pasteboard to keep test data off the system clipboard.
enum PasteTest {
    static func run() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        NSApp.mainMenu = MainMenu.build(appName: "LightningText")
        SyntaxRegistry.register(DefaultSyntaxes.all)

        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let controller = MainWindowController(pasteboard: pasteboard)
        controller.showWindow(nil)
        guard let window = controller.window else { return }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        let editor = controller.activeEditorForPreview
        window.makeFirstResponder(editor)
        let document = controller.activeDocument

        func text() -> String { document.buffer.substring(0..<document.buffer.count) }
        func selectAll() { controller.selectAll(nil) }

        // A. copy then paste the same text back
        selectAll()
        editor.insertText("hello world", replacementRange: NSRange(location: NSNotFound, length: 0))
        document.selections.setPrimary(Selection(0, 5))
        controller.copy(nil)
        print("paste: clipboard=\((pasteboard.string(forType: .string) ?? "nil").debugDescription)")
        document.selections.setPrimary(Selection.caret(11))
        controller.paste(nil)
        print("paste: after paste -> \(text().debugDescription)")
        precondition(text() == "hello worldhello", "paste should insert the clipboard text")

        // B. single line paste over a selection replaces it
        selectAll()
        controller.paste(nil)
        print("paste: replace selection -> \(text().debugDescription)")
        precondition(text() == "hello", "paste should replace the selection")

        // C. multi-line paste keeps every line
        pasteboard.clearContents()
        pasteboard.setString("one\ntwo\nthree", forType: .string)
        selectAll()
        controller.paste(nil)
        print("paste: multiline -> \(text().debugDescription)")
        precondition(text() == "one\ntwo\nthree", "multi-line paste must keep all lines")

        // D. empty caret paste in the middle of a line
        selectAll()
        editor.insertText("ab", replacementRange: NSRange(location: NSNotFound, length: 0))
        document.selections.setPrimary(Selection.caret(1))
        controller.paste(nil)
        print("paste: mid-line -> \(text().debugDescription)")
        precondition(text() == "aone\ntwo\nthreeb", "mid-line paste inserts verbatim")

        // E. the menu enablement path: Edit ▸ Paste must resolve through the
        // responder chain to the controller (a nil target disables the item).
        selectAll()
        editor.insertText("menu", replacementRange: NSRange(location: NSNotFound, length: 0))
        document.selections.setPrimary(Selection.caret(4))
        pasteboard.clearContents()
        pasteboard.setString("XYZ", forType: .string)
        var responder: NSResponder? = window.firstResponder
        var pasteTarget: NSResponder?
        while let current = responder {
            if current.responds(to: #selector(MainWindowController.paste(_:))) {
                pasteTarget = current
                break
            }
            responder = current.nextResponder
        }
        print("paste: chain target=\(pasteTarget.map { String(describing: type(of: $0)) } ?? "nil")")
        precondition(pasteTarget is MainWindowController, "Edit ▸ Paste must find the controller")
        (pasteTarget as? MainWindowController)?.paste(nil)
        print("paste: menu paste -> \(text().debugDescription)")
        precondition(text() == "menuXYZ", "menu paste must insert the clipboard text")
        document.selections.setPrimary(Selection(2, 7))
        controller.cut(nil)
        precondition(text() == "me" && document.selections.primary == .caret(2))
        controller.paste(nil)
        precondition(text() == "menuXYZ")

        print("pastetest: ok")
    }
}
