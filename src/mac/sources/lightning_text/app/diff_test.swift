import AppKit

enum DiffTest {
    static func run() -> Int32 {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.mainMenu = MainMenu.build(appName: "LightningText")
        SyntaxRegistry.register(DefaultSyntaxes.all)
        var checks = 0, failures = 0
        func check(_ ok: Bool, _ label: String) {
            checks += 1
            if !ok { failures += 1; print("diff FAIL \(label)") }
        }
        func wait(_ ready: () -> Bool) -> Bool {
            let deadline = Date().addingTimeInterval(15)
            while !ready() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
            return ready()
        }
        func verify(_ a: String, _ b: String) -> TabDiff {
            let diff = TabDiff.compare(a, b)!
            check(diff.rows.compactMap(\.left) == Array(diff.left.indices) &&
                  diff.rows.compactMap(\.right) == Array(diff.right.indices), "aligned rows reconstruct both inputs")
            check(diff.rows.allSatisfy { row in
                if row.kind == .equal { return row.left != nil && row.right != nil && diff.left[row.left!] == diff.right[row.right!] }
                return row.left != nil || row.right != nil
            }, "equal rows match")
            return diff
        }
        check(verify("", "").changes.isEmpty, "empty files identical")
        check(verify("a\nb\n", "a\nb\n").changes.isEmpty, "identical multiline")
        let insertion = verify("a\nb\n", "a\nnew\nb\n")
        check(insertion.changes.count == 1 && insertion.rows[1].kind == .added &&
              insertion.rows[1].left == nil && insertion.rows[1].right == 1, "insert aligns following lines")
        check(verify("a\nold\nb", "a\nb").rows[1].kind == .removed, "deletion")
        check(verify("same\nold\nend", "same\nnew\nend").rows[1].kind == .changed, "replacement")
        check(!verify("end", "end\n").changes.isEmpty, "final newline difference")
        check(!verify("a b", "a  b").changes.isEmpty, "whitespace significant")
        let unicode = TabDiff.changedRanges("a😀中文", "a😎中文")
        check(unicode.0 == NSRange(location: 1, length: 2) && unicode.1 == unicode.0, "emoji inline range")
        let combining = TabDiff.changedRanges("cafe\u{301}", "cafe")
        check(combining.0 == NSRange(location: 3, length: 2), "combining characters kept whole")
        var seed: UInt64 = 42
        func random(_ limit: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1
            return Int((seed >> 33) % UInt64(limit))
        }
        for _ in 0..<150 {
            let a = (0..<random(25)).map { _ in String(random(5)) }.joined(separator: "\n")
            let b = (0..<random(25)).map { _ in String(random(5)) }.joined(separator: "\n")
            _ = verify(a, b)
        }
        let common = (0..<15000).map { "line \($0)" }
        var changed = common
        changed.insert("inserted", at: 300)
        changed[12000] = "modified"
        let large = verify(common.joined(separator: "\n"), changed.joined(separator: "\n"))
        check(large.changes.count == 2 && !large.coarse, "large mostly identical input")
        let unrelated = verify(String(repeating: "old\n", count: 2000), String(repeating: "new\n", count: 2000))
        check(unrelated.coarse && unrelated.changes.count == 1, "bounded highly different input")
        check(TabDiff.compare("a", "b", cancelled: { true }) == nil, "cancel")
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let controller = MainWindowController(pasteboard: board)
        controller.showWindow(nil)
        let source = Document(string: "alpha\nkeep\nvalue = 1\nremoved\nanchor\nend\n")
        let target = Document(string: "alpha\ninserted\nkeep\nvalue = 2\nanchor\nend\n")
        controller.addTab(document: source)
        controller.addTab(document: target)
        func choose(_ title: String, tab: Int) {
            guard let menu = controller.tabBar(menuFor: tab), let item = menu.item(withTitle: title) else {
                check(false, "missing menu item \(title)"); return
            }
            menu.performActionForItem(at: menu.index(of: item))
        }
        check(controller.tabBar(menuFor: 2)?.item(withTitle: "Diff Target")?.isEnabled == false, "target disabled without source")
        choose("Diff Source", tab: 1)
        check(controller.diffSource === source && controller.activeDocument === target, "source selection targets inactive tab")
        check(controller.tabBar(menuFor: 1)?.item(withTitle: "Diff Source")?.state == .on, "source checkmark")
        check(controller.tabBar(menuFor: 1)?.item(withTitle: "Diff Target")?.isEnabled == false, "cannot compare same tab")
        controller.tabBar(moveFrom: 1, to: 0)
        check(controller.diffSource === source, "source survives reorder")
        source.selections.setPrimary(.caret(source.length))
        source.insertPastedText("unsaved")
        choose("Diff Target", tab: 2)
        guard let diff = controller.diffWindows.values.first, let window = diff.window else { return 1 }
        check(wait { !diff.comparing } && diff.model != nil, "background comparison completes")
        check(diff.model?.left.last == "unsaved", "latest unsaved source included")
        check(source.isDirty && !target.isDirty, "diff never saves or changes originals")
        check(!diff.leftPane.text.isEditable && !diff.rightPane.text.isEditable, "both sides read only")
        check(diff.leftPane.text.lineIndices.contains(nil), "insert alignment gap")
        check(diff.selectedChange == 0 && diff.next.isEnabled, "first change selected")
        diff.nextChange()
        check(diff.selectedChange == 1, "next change")
        diff.previousChange()
        check(diff.selectedChange == 0, "previous change")
        diff.previousChange()
        check(diff.selectedChange == (diff.model?.changes.count ?? 0) - 1, "change navigation wraps")
        window.contentView?.layoutSubtreeIfNeeded()
        check(abs(diff.leftPane.container.frame.width - diff.rightPane.container.frame.width) < 2, "initial panes evenly split")
        diff.leftPane.text.selectAll(nil)
        check(diff.leftPane.text.selectedOriginalText() == diff.model?.left.joined(separator: "\n"),
              "copy excludes inserted alignment gaps")
        diff.rightPane.text.selectAll(nil)
        check(diff.rightPane.text.selectedOriginalText() == diff.model?.right.joined(separator: "\n"),
              "copy excludes deleted alignment gaps")
        diff.leftPane.text.setSelectedRange(NSRange(location: 0, length: 0))
        diff.rightPane.text.setSelectedRange(NSRange(location: 0, length: 0))
        diff.leftPane.text.layoutManager?.ensureLayout(for: diff.leftPane.text.textContainer!)
        if let manager = diff.leftPane.text.layoutManager {
            let glyph = manager.glyphIndexForCharacter(at: diff.leftPane.text.rowOffsets[3])
            let rect = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            check(abs(rect.minY - 3 * diff.leftPane.text.rowHeight) < 1, "fixed row heights align gutter and highlights")
        }
        if let path = ProcessInfo.processInfo.environment["LT_DIFF_PREVIEW"] {
            window.displayIfNeeded()
            Preview.snapshot(window: window, to: path, suffix: "")
            window.setContentSize(NSSize(width: 740, height: 400))
            window.contentView?.layoutSubtreeIfNeeded()
            check(abs(diff.leftPane.container.frame.width - diff.rightPane.container.frame.width) < 2, "resize keeps pane ratio")
            window.displayIfNeeded()
            Preview.snapshot(window: window, to: path, suffix: "-narrow")
        }
        window.setContentSize(NSSize(width: 740, height: 400))
        window.contentView?.layoutSubtreeIfNeeded()
        check(abs(diff.leftPane.container.frame.width - diff.rightPane.container.frame.width) < 2, "resize retains equal panes without preview")
        let separatorModel = TabDiff.compare("first\u{2028}second", "first\u{2028}changed")!
        let separatorPane = DiffPane(source: true)
        separatorPane.show(DiffSnapshot(title: "separator", detail: "", text: "first\u{2028}second", mode: "Text"), model: separatorModel, source: true)
        check(separatorPane.text.string.contains("↵") && separatorPane.text.lineIndices.count == 1, "Unicode separator displayed within its source line")
        separatorPane.text.selectAll(nil)
        check(separatorPane.text.selectedOriginalText() == "first\u{2028}second", "copy restores original separator")
        target.insertPastedText("later")
        check(diff.model?.right.first == "alpha", "existing snapshot remains stable")
        diff.reload()
        check(wait { !diff.comparing } && diff.model?.right.first == "lateralpha", "refresh reads edited target")
        source.selectAll()
        source.insertPastedText(common.joined(separator: "\n"))
        target.selectAll()
        target.insertPastedText(changed.joined(separator: "\n"))
        diff.reload()
        check(wait { !diff.comparing }, "refresh large comparison")
        diff.leftPane.scroll.contentView.scroll(to: NSPoint(x: 0, y: 900))
        diff.leftPane.scroll.reflectScrolledClipView(diff.leftPane.scroll.contentView)
        check(abs(diff.rightPane.scroll.contentView.bounds.minY - 900) < 1, "scroll synchronizes left to right")
        diff.rightPane.scroll.contentView.scroll(to: NSPoint(x: 10, y: 1500))
        diff.rightPane.scroll.reflectScrolledClipView(diff.rightPane.scroll.contentView)
        check(abs(diff.leftPane.scroll.contentView.bounds.minY - 1500) < 1 &&
              diff.leftPane.scroll.contentView.bounds.minX == 0, "vertical sync preserves independent horizontal scroll")
        let pane = diff.leftPane
        let header = Preview.renderedRegion(pane.title.frame, in: pane.container)
        pane.scroll.isHidden = true
        check(header != nil && Preview.renderedRegion(pane.title.frame, in: pane.container) == header,
              "scrolled line numbers and ruler border stay out of the diff header")
        pane.scroll.isHidden = false
        do {
            let binary = Document(string: "abc")
            try binary.enterHex()
            binary.binary?.replace(1..<2, with: Data([0x00]))
            let snapshot = try DiffSnapshot.capture(binary, tabNumber: 1, asHex: true)
            check(snapshot.text.contains("61 00 63") && snapshot.mode.contains("Hex"), "current binary bytes")
            let plainHex = try DiffSnapshot.capture(Document(string: "abc"), tabNumber: 2, asHex: true)
            check(!TabDiff.compare(snapshot.text, plainHex.text)!.changes.isEmpty, "mixed mode uses bytes on both sides")
            let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8,
                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            let rich = Document(string: "")
            controller.addTab(document: rich)
            board.clearContents()
            board.setData(bitmap.representation(using: .png, properties: [:]), forType: .png)
            controller.paste(nil)
            let imageSnapshot = try DiffSnapshot.capture(rich, tabNumber: 4, asHex: false)
            check(imageSnapshot.text.contains("SHA256") && imageSnapshot.text.contains("![image]"), "images compared by content fingerprints")
        } catch { check(false, error.localizedDescription) }
        source.undoLast()
        target.undoLast()
        // Close a clean source to exercise stale-source handling without dialogs.
        source.undoLast()
        check(!source.isDirty, "undo original source edits")
        controller.closeTab(index: 0)
        check(!controller.canDiff(with: target), "closed source cannot start another comparison")
        diff.reload()
        check(!diff.comparing && !diff.refresh.isEnabled && diff.model != nil, "closed tabs leave existing snapshot available")
        diff.close()
        check(controller.diffWindows.isEmpty, "closing comparison releases controller")
        print("diff: \(checks - failures)/\(checks) passed")
        return failures == 0 ? 0 : 1
    }
}
