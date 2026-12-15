import AppKit

/// Renders the editor offscreen and verifies that the minimap strip really
/// paints the document: a blank strip is a silent regression that no other
/// test catches, because every interaction test stops at scroll positions.
enum MinimapTest {
    private static var failures = 0
    private static var checks = 0

    private static func check(_ name: String, _ condition: Bool, _ detail: @autoclosure () -> String = "") {
        checks += 1
        if condition {
            print("minimap PASS \(name)")
        } else {
            failures += 1
            let extra = detail()
            print("minimap FAIL \(name)\(extra.isEmpty ? "" : " — \(extra)")")
        }
    }

    private static func sampleSource(lines: Int) -> String {
        (1...lines).map { index -> String in
            index % 4 == 0
                ? "// comment line \(index) with a few words"
                : "let value\(index): Int = compute\(index)(\(index) * 3, name: \"text \(index)\")"
        }.joined(separator: "\n")
    }

    private static func makeEditor(_ text: String, syntax: String?) -> (window: NSWindow, editor: EditorView, document: Document) {
        let document = Document(string: text)
        if let syntax { document.syntax = SyntaxRegistry.syntax(named: syntax) }
        let editor = EditorView(document: document)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 920, height: 620),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = editor
        editor.frame = NSRect(x: 0, y: 0, width: 920, height: 620)
        window.layoutIfNeeded()
        return (window, editor, document)
    }

    private static func render(_ editor: EditorView) -> NSBitmapImageRep? {
        editor.needsDisplay = true
        editor.displayIfNeeded()
        guard let rep = editor.bitmapImageRepForCachingDisplay(in: editor.bounds) else { return nil }
        editor.cacheDisplay(in: editor.bounds, to: rep)
        return rep
    }

    /// Distinct quantized colors in the minimap body and the share of sampled
    /// pixels that are neither background nor the viewport overlay.
    private static func analyze(_ rep: NSBitmapImageRep, editor: EditorView,
                                band: Range<CGFloat>? = nil) -> (colors: Int, ink: Int, samples: Int) {
        let bounds = editor.bounds
        let scaleX = CGFloat(rep.pixelsWide) / bounds.width
        let scaleY = CGFloat(rep.pixelsHigh) / bounds.height
        var histogram: [Int: Int] = [:]
        var samples = 0
        var y = band?.lowerBound ?? 31
        while y < (band?.upperBound ?? bounds.height - 14) {
            var x = bounds.width - 74
            while x < bounds.width - 13 {
                if let color = rep.colorAt(x: Int(x * scaleX), y: Int(y * scaleY)) {
                    let key = (Int(color.redComponent * 15) << 8) | (Int(color.greenComponent * 15) << 4) | Int(color.blueComponent * 15)
                    histogram[key, default: 0] += 1
                    samples += 1
                }
                x += 1
            }
            y += 1
        }
        let dominant = histogram.values.sorted(by: >).prefix(2).reduce(0, +)
        return (histogram.count, samples - dominant, samples)
    }

    private static func dump(_ rep: NSBitmapImageRep, _ path: String?) {
        guard let path, let data = rep.representation(using: .png, properties: [:]) else { return }
        try? data.write(to: URL(fileURLWithPath: path))
    }

    static func run() -> Int32 {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        SyntaxRegistry.register(DefaultSyntaxes.all)
        let original = SettingsStore.shared.settings
        defer { SettingsStore.shared.mutate { $0 = original } }
        SettingsStore.shared.mutate {
            $0.showMinimap = true
            $0.wordWrap = false
        }

        var pngPath: String?
        if let index = CommandLine.arguments.firstIndex(of: "--minimap-png"), index + 1 < CommandLine.arguments.count {
            pngPath = CommandLine.arguments[index + 1]
        }

        // A divider almost identical to the editor background can be invisible.
        for scheme in ["Light", "Monokai"] {
            SettingsStore.shared.mutate { $0.colorScheme = scheme }
            let empty = makeEditor("", syntax: nil)
            defer { empty.window.orderOut(nil) }
            guard let rep = render(empty.editor) else { return 1 }
            let size = empty.editor.bounds.size
            func brightness(_ x: CGFloat, _ y: CGFloat) -> CGFloat {
                rep.colorAt(x: Int(x * CGFloat(rep.pixelsWide) / size.width),
                            y: Int(y * CGFloat(rep.pixelsHigh) / size.height))?.brightnessComponent ?? 0
            }
            let background = brightness(size.width - 45, 12)
            let edges = [brightness(size.width - 78, 12), brightness(size.width - 12, 12),
                         brightness(size.width - 45, 2), brightness(size.width - 45, size.height - 3)]
            check("visible minimap outline in " + scheme, edges.allSatisfy { abs($0 - background) > 0.10 })
        }

        // Long document: the minimap scrolls with the viewport.
        let long = makeEditor(sampleSource(lines: 720), syntax: "Swift")
        func checkCoverage(_ rep: NSBitmapImageRep, at position: String) {
            for band in [CGFloat(32)..<112, (long.editor.bounds.height - 96)..<(long.editor.bounds.height - 16)] {
                let stats = analyze(rep, editor: long.editor, band: band)
                check("minimap fills \(band) at \(position)", stats.ink > stats.samples / 200)
            }
        }
        check("sample document tokenizes", !long.document.tokens(forLine: 1).tokens.isEmpty)
        guard let longRep = render(long.editor) else {
            check("offscreen render", false)
            return 1
        }
        dump(longRep, pngPath)
        checkCoverage(longRep, at: "start")
        let longStats = analyze(longRep, editor: long.editor)
        check("minimap paints syntax markup for a long document",
              longStats.colors >= 5 && longStats.ink > longStats.samples / 200,
              "colors=\(longStats.colors) ink=\(longStats.ink)/\(longStats.samples)")

        // Scrolling through the minimap keeps content visible.
        let point = NSPoint(x: long.editor.bounds.width - 40, y: 158) // Row 50, above the midpoint.
        if let event = NSEvent.mouseEvent(with: .leftMouseDown, location: long.editor.convert(point, to: nil),
            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: long.window.windowNumber,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
            long.editor.mouseDown(with: event)
        }
        let targetY = 50 * long.editor.lineHeightForPreview
        check("clicking the upper minimap reveals row 50",
              long.editor.scrollY > 0 && abs(long.editor.scrollY + long.editor.bounds.midY - targetY) < long.editor.bounds.height / 4)
        long.editor.setScroll(y: 340 * long.editor.lineHeightForPreview)
        if let scrolledRep = render(long.editor) {
            checkCoverage(scrolledRep, at: "middle")
            let scrolled = analyze(scrolledRep, editor: long.editor)
            check("minimap still paints markup after scrolling",
                  scrolled.colors >= 5 && scrolled.ink > scrolled.samples / 200,
                  "colors=\(scrolled.colors) ink=\(scrolled.ink)/\(scrolled.samples)")
        } else {
            check("offscreen render after scrolling", false)
        }
        long.editor.setScroll(y: .greatestFiniteMagnitude)
        if let bottomRep = render(long.editor) {
            checkCoverage(bottomRep, at: "end")
        } else {
            check("offscreen render at end", false)
        }
        long.window.orderOut(nil)

        // Short document: the whole file fits inside the strip.
        let short = makeEditor(sampleSource(lines: 12), syntax: "Swift")
        if let shortRep = render(short.editor) {
            let stats = analyze(shortRep, editor: short.editor)
            check("minimap paints markup when the document fits the strip",
                  stats.colors >= 5 && stats.ink > 20, "colors=\(stats.colors) ink=\(stats.ink)/\(stats.samples)")
        } else {
            check("offscreen render for short document", false)
        }
        short.window.orderOut(nil)

        // Plain text and untitled documents have no tokens at all; the strip
        // must still show where the lines are.
        let plain = makeEditor(sampleSource(lines: 240), syntax: nil)
        check("plain text has no tokens", plain.document.tokens(forLine: 1).tokens.isEmpty)
        if let plainRep = render(plain.editor) {
            dump(plainRep, pngPath.map { $0.replacingOccurrences(of: ".png", with: "-plain.png") })
            let stats = analyze(plainRep, editor: plain.editor)
            check("minimap paints lines for a plain text document",
                  stats.ink > stats.samples / 50, "colors=\(stats.colors) ink=\(stats.ink)/\(stats.samples)")
        } else {
            check("offscreen render for plain text", false)
        }
        plain.window.orderOut(nil)

        let shortPlain = makeEditor(sampleSource(lines: 12), syntax: nil)
        if let shortPlainRep = render(shortPlain.editor) {
            let stats = analyze(shortPlainRep, editor: shortPlain.editor)
            check("minimap paints plain text when the document fits the strip",
                  stats.ink > 100, "colors=\(stats.colors) ink=\(stats.ink)/\(stats.samples)")
        } else {
            check("offscreen render for short plain text", false)
        }
        shortPlain.window.orderOut(nil)

        // Wrapped document: rows come from the wrap map.
        SettingsStore.shared.mutate { $0.wordWrap = true }
        let wrapped = makeEditor(Array(repeating: String(repeating: "let value = 42; ", count: 18),
                                      count: 120).joined(separator: "\n"), syntax: "Swift")
        if let wrappedRep = render(wrapped.editor) {
            let top = analyze(wrappedRep, editor: wrapped.editor, band: 32..<112)
            check("wrapped rows overflow the strip and start at the top",
                  wrapped.editor.rowCount > 240 && top.ink > top.samples / 200)
            let stats = analyze(wrappedRep, editor: wrapped.editor)
            check("minimap paints markup for a wrapped document",
                  stats.colors >= 5 && stats.ink > stats.samples / 200,
                  "colors=\(stats.colors) ink=\(stats.ink)/\(stats.samples)")
        } else {
            check("offscreen render for wrapped document", false)
        }
        let wrappedPlain = makeEditor(sampleSource(lines: 240), syntax: nil)
        if let wrappedPlainRep = render(wrappedPlain.editor) {
            let stats = analyze(wrappedPlainRep, editor: wrappedPlain.editor)
            check("minimap paints plain text rows for a wrapped document",
                  stats.ink > stats.samples / 50, "colors=\(stats.colors) ink=\(stats.ink)/\(stats.samples)")
        } else {
            check("offscreen render for wrapped plain text", false)
        }
        wrapped.window.orderOut(nil)
        wrappedPlain.window.orderOut(nil)
        SettingsStore.shared.mutate { $0.wordWrap = false }

        // The real window hierarchy, typing into an untitled document.
        let controller = MainWindowController()
        controller.showWindow(nil)
        if let window = controller.window {
            window.setContentSize(NSSize(width: 1000, height: 640))
            window.contentView?.layoutSubtreeIfNeeded()
            controller.newDocument()
            controller.activeDocument.insertPastedText(sampleSource(lines: 240))
            window.contentView?.layoutSubtreeIfNeeded()
            let editor = controller.activeEditorForPreview
            if let rep = render(editor) {
                let stats = analyze(rep, editor: editor)
                check("minimap paints an untitled document in the real window",
                      stats.ink > stats.samples / 50, "colors=\(stats.colors) ink=\(stats.ink)/\(stats.samples)")
            } else {
                check("offscreen render in the real window", false)
            }
            window.orderOut(nil)
        } else {
            check("main window", false)
        }

        print("minimap: \(checks - failures)/\(checks) passed")
        return failures == 0 ? 0 : 1
    }
}
