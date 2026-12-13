import AppKit

enum SplitTest {
    static func run() -> Int32 {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let main = MainMenu.build(appName: "LightningText")
        app.mainMenu = main
        SyntaxRegistry.register(DefaultSyntaxes.all)
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: dir) }
        let controller = MainWindowController()
        controller.showWindow(nil)
        let bar = controller.tabBarForPreview
        guard let window = controller.window else { return 1 }
        var checks = 0, failures = 0
        func check(_ ok: Bool, _ message: String) {
            checks += 1
            if !ok { failures += 1; print("split FAIL \(message)") }
        }
        func event(_ type: NSEvent.EventType, _ location: NSPoint, clicks: Int = 1) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!
        }
        func click(_ tab: EditorTab) {
            let point = tab.surface.convert(NSPoint(x: 80, y: 15), to: nil)
            // Accessory test windows need not be key. Dispatch to the actual
            // hit-tested view, just like the editor and chrome mouse tests.
            let hit = window.contentView?.hitTest(point)
            check(hit === tab.focus, "pane receives mouse events")
            hit?.mouseDown(with: event(.leftMouseDown, point))
            hit?.mouseUp(with: event(.leftMouseUp, point))
        }
        func edit(_ text: String) {
            controller.activeDocument.selections.setPrimary(.caret(0))
            controller.activeDocument.insertPastedText(text)
            controller.activeEditorForPreview.afterEdit()
        }
        func shortcut() {
            let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: "\\", charactersIgnoringModifiers: "\\",
                isARepeat: false, keyCode: 42)!
            let view = main.items.compactMap(\.submenu).first { $0.title == "View" }
            view?.items.first { $0.action == #selector(MainWindowController.toggleSplit(_:)) }?.target = controller
            check(main.performKeyEquivalent(with: key), "split keyboard shortcut")
        }
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let files = ["left.swift", "right.json", "third.txt"].map { dir.appendingPathComponent($0) }
            for file in files {
                try String(repeating: "value\n", count: 200).write(to: file, atomically: true, encoding: .utf8)
            }
            controller.open(urls: files)
            let left = controller.tabs[0], right = controller.tabs[1], third = controller.tabs[2]
            controller.selectTab(at: 0)
            guard let area = left.surface.superview else { return 1 }
            let line = left.editor.lineHeightForPreview
            let sample = left.editor.convert(NSRect(x: 0, y: line, width: 120, height: line), to: area)
            let beforeSplit = Preview.renderedRegion(sample, in: area)
            let location = bar.convert(bar.tabFrameForTesting(at: 1).center, to: nil)
            guard let menu = bar.menu(for: event(.rightMouseDown, location)),
                  let item = menu.item(withTitle: "Open on Right"), item.isEnabled else { return 1 }
            menu.performActionForItem(at: menu.index(of: item))
            guard let divider = controller.split?.divider else { return 1 }
            check(left.surface.frame.maxX == divider.frame.minX && right.surface.frame.minX == divider.frame.maxX &&
                  abs(left.surface.frame.width - right.surface.frame.width) < 2, "side-by-side frames")
            check(beforeSplit != nil && Preview.renderedRegion(sample, in: area) == beforeSplit,
                  "opening the right pane preserves text and line numbers on the left")
            check(controller.activeDocument === right.document && window.firstResponder === right.focus &&
                  bar.tabs[0].rightPane == false && bar.tabs[1].rightPane == true, "right tab starts focused")
            edit("R")
            click(left)
            check(controller.activeDocument === left.document && window.firstResponder === left.focus, "click switches editor")
            edit("L")
            let session = dir.appendingPathComponent("session.json")
            try controller.saveSession(to: session)
            let restored = MainWindowController()
            try restored.restoreSession(from: session)
            check(restored.tabs.count == 3 && restored.activeDocument.url == files[0] &&
                  restored.tabs[0].document.string(in: 0..<1) == "L" && restored.tabs[1].document.string(in: 0..<1) == "R",
                  "recovery preserves both edited buffers and the focused tab")
            controller.undo(nil)
            check(!left.document.isDirty && right.document.isDirty, "independent undo")
            controller.redo(nil)
            controller.saveDocument(nil)
            check(!left.document.isDirty && right.document.isDirty &&
                  (try? String(contentsOf: files[0], encoding: .utf8).hasPrefix("L")) == true, "save follows focus")
            left.editor.setScroll(y: 230)
            click(right)
            check(controller.activeDocument === right.document && left.editor.scrollY == 230, "focus leaves peer scroll intact")
            controller.saveDocument(nil)
            controller.showFind(nil)
            controller.findPanel?.searchField.stringValue = "value"
            controller.findPanelDidChangeQuery("value", caseSensitive: false, regex: false, wholeWord: false)
            check(!right.editor.findMatches.isEmpty && left.editor.findMatches.isEmpty, "find in right")
            window.makeFirstResponder(left.focus)
            check(right.editor.findMatches.isEmpty && !left.editor.findMatches.isEmpty, "find follows focus")
            controller.hideFindPanel()
            let origin = divider.convert(divider.bounds.center, to: nil)
            let width = left.surface.frame.width
            divider.mouseDown(with: event(.leftMouseDown, origin))
            divider.mouseDragged(with: event(.leftMouseDragged, NSPoint(x: origin.x + 110, y: origin.y)))
            check(left.surface.frame.width == width + 110, "resize with divider")
            divider.mouseDragged(with: event(.leftMouseDragged, NSPoint(x: 0, y: origin.y)))
            check(left.surface.frame.width == 180 && !left.surface.isHidden && !right.surface.isHidden,
                  "two documents keep the minimum pane width at the left edge")
            divider.mouseDown(with: event(.leftMouseDown, divider.convert(divider.bounds.center, to: nil), clicks: 2))
            check(left.surface.frame.width == width, "double click restores equal widths")
            controller.selectTab(at: 2)
            check(left.surface.superview == nil && right.surface.window === window &&
                  third.surface.frame.minX == 0 && right.surface.frame.minX > 0, "new selection replaces focused pane")
            controller.tabBar(moveFrom: 2, to: 0)
            controller.selectTab(at: 2)
            check(controller.activeDocument === right.document && controller.split?.other === third &&
                  controller.split?.activeOnRight == true, "reordering and selecting a visible tab keep pane identities")
            controller.toggleHex(nil)
            check(controller.activeHex != nil && third.surface.window === window, "hex mode in one pane")
            click(third)
            check(controller.activeDocument === third.document && controller.split?.other?.hexEditor != nil, "hex peer survives focus change")
            shortcut()
            check(controller.split == nil && controller.tabs.count == 3 && third.surface.frame.width == controller.editorAreaFrameForPreview.width,
                  "merge expands focused tab without closing documents")
            let picker = controller.splitMenu()
            guard let target = picker.items.first(where: { $0.representedObject as? EditorTab === left }) else { return 1 }
            picker.performActionForItem(at: picker.index(of: target))
            check(controller.activeDocument === left.document && controller.split?.other === third && left.editor.scrollY == 230,
                  "picker targets the selected tab and restores its scroll position")
            controller.closeTab()
            check(controller.split == nil && controller.activeDocument === third.document, "closing the active pane focuses the remaining one")
            controller.closeTab(index: 1)
            bar.splitButton.performClick(nil)
            check(controller.tabs.count == 2 && controller.split?.other === third && controller.activeDocument.url == nil, "single file opens a blank right pane")
            edit("draft")
            controller.closeTab(index: 0)
            check(controller.split == nil && controller.tabs.count == 1 && controller.activeDocument.isDirty,
                  "closing peer preserves unsaved work")
            check(NSClassFromString("LTDocumentPreview") == nil, "native split does not load the preview plug-in")
        } catch { print("split FAIL \(error)"); return 1 }
        print("split \(checks) checks, \(failures) failures")
        return failures == 0 ? 0 : 1
    }
}
