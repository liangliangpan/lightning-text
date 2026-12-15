import AppKit

enum FindTest {
    static func run() -> Int32 {
        NSApplication.shared.setActivationPolicy(.accessory)
        NSApp.mainMenu = MainMenu.build(appName: "LightningText")
        SyntaxRegistry.register(DefaultSyntaxes.all)
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent("findtest-" + UUID().uuidString)
        defer { try? fm.removeItem(at: directory) }
        var total = 0, failed = 0
        func check(_ value: Bool, _ message: String) {
            total += 1
            if !value { failed += 1; print("find FAIL \(message)") }
        }
        func wait(_ ready: () -> Bool) -> Bool {
            let limit = Date().addingTimeInterval(10)
            while !ready() && Date() < limit { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
            return ready()
        }
        let controller = MainWindowController()
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
        func buffer(_ text: String) -> Document {
            let doc = Document(string: text)
            controller.addTab(document: doc)
            controller.showFind(nil)
            controller.findPanel?.options = SearchOptions()
            controller.findPanel?.searchField.stringValue = ""
            return doc
        }
        func query(_ pattern: String, options: SearchOptions = SearchOptions()) {
            let panel = controller.findPanel!
            panel.options = options
            panel.searchField.stringValue = pattern
            panel.notify()
        }
        func event(_ key: String, _ code: UInt16, _ modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                            timestamp: 0, windowNumber: controller.window!.windowNumber,
                            context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code)!
        }
        do {
            let regex = SearchOptions(regex: true)
            let engine = try TextSearch("^cat", options: regex)
            check(engine.matches(in: "cat\ncat\n").count == 2, "line anchors agree with project search")
            let zero = try TextSearch("(?=cat)|\\z", options: regex)
            check(zero.matches(in: "cat cat").map(\.range.location) == [0, 4, 7], "zero width including EOF")
            let groups = try TextSearch("(?<name>cat)(s)?", options: regex)
            let text = "cat", match = groups.matches(in: text)[0]
            let expanded = try groups.replacement(#"$1|\1|${1}|\{1}|$+{name}|\n\t|\U$1\E|\u$1|$2|\$|\\|\x{1F600}"#, match: match, text: text)
            check(expanded == "cat|cat|cat|cat|cat|\n\t|CAT|Cat||$|\\|😀", "replacement groups escapes unicode and case conversion: \(String(reflecting: expanded))")
            do { _ = try groups.replacement("$9", match: match, text: text); check(false, "invalid group fails") }
            catch { check(true, "invalid group fails") }
            let preserve = try TextSearch("cat", options: SearchOptions(preserveCase: true))
            let cases = "CAT Cat cat cAt"
            check(try preserve.matches(in: cases).map { try preserve.replacement("dog", match: $0, text: cases) } ==
                  ["DOG", "Dog", "dog", "dog"], "preserve original case")
            let literal = try TextSearch("cat", options: SearchOptions())
            check(try literal.replacement(#"\n$1"#, match: literal.matches(in: "cat")[0], text: "cat") == #"\n$1"#, "literal replacement is literal")
            let scoped = try TextSearch("^cat|(?<=x)cat", options: regex)
            check(scoped.matches(in: "xcat", scopes: [NSRange(location: 1, length: 3)]).count == 1, "selection keeps lookbehind context")
            check(engine.matches(in: "xcat", scopes: [NSRange(location: 1, length: 3)]).isEmpty, "selection is not invented line start")

            let doc = buffer("cat\ncat\n")
            query("^cat", options: regex)
            check(controller.activeEditorForPreview.findMatches.count == 2, "panel uses shared line anchors")
            let editor = controller.activeEditorForPreview
            let down = controller.findPanel!.subviews.compactMap { $0 as? NSButton }.first { $0.title == "↓" }
            down?.performClick(nil)
            check(doc.selections.primary == Selection(0, 3), "first match includes caret")
            check(controller.window?.firstResponder === controller.findPanel?.searchField.textView &&
                  hitColors(editor, line: 0, current: true) && hitColors(editor, line: 1, current: false),
                  "visible Monokai ink and distinct current hit while search has focus")
            down?.performClick(nil)
            check(hitColors(editor, line: 0, current: false) && hitColors(editor, line: 1, current: true),
                  "clicking Next moves the current highlight")
            let original = SettingsStore.shared.settings
            SettingsStore.shared.mutate { $0.colorScheme = "Light" }
            check(hitColors(editor, line: 0, current: false) && hitColors(editor, line: 1, current: true),
                  "light theme repaints both highlight styles")
            SettingsStore.shared.mutate { $0.colors = ["findHighlight": "#102030", "selectionForeground": "#FF0000"] }
            check(Theme.shared.color("findHighlightForeground") == .white &&
                  hitColors(editor, line: 0, current: false) && hitColors(editor, line: 1, current: true),
                  "dark custom highlight gets white text and overrides selection ink")
            SettingsStore.shared.mutate { $0 = original }
            controller.findPreviousAction(nil)
            controller.hideFindPanel()
            check(editor.findMatches.isEmpty && !hitColors(editor, line: 0, current: true), "close removes search colors")
            controller.findNextAction(nil)
            check(doc.selections.primary == Selection(4, 7) && controller.findPanel!.isHidden, "hidden find next advances without reopening")
            controller.findPreviousAction(nil)
            check(doc.selections.primary == Selection(0, 3), "hidden previous")
            controller.showFind(nil)
            query("[", options: regex)
            check(controller.findPanel!.statusText.contains("Invalid"), "invalid regex visible")
            check(controller.activeEditorForPreview.findMatches.isEmpty, "invalid regex clears old highlights")

            let z = buffer("aa")
            query("(?=a)|\\z", options: SearchOptions(regex: true, wrap: false))
            for expected in [0, 1, 2] {
                controller.findNextAction(nil)
                check(z.selections.primary == .caret(expected), "zero width advances to \(expected)")
            }
            controller.findNextAction(nil)
            check(z.selections.primary == .caret(2) && controller.findPanel!.statusText.contains("End"), "no wrap at EOF")
            controller.findPreviousAction(nil)
            check(z.selections.primary == .caret(1), "zero width backward")
            query("(?=a)", options: regex)
            controller.findPanelReplace(with: ">", all: true)
            check(z.lineText(0) == ">a>a", "zero width replace all terminates")
            controller.hideFindPanel()
            controller.undo(nil)
            check(z.lineText(0) == "aa", "replace all single undo: \(String(reflecting: z.lineText(0)))")

            let zeroOnce = buffer("a")
            query("(?=a)", options: SearchOptions(regex: true, wrap: false))
            controller.findPanelReplace(with: ">", all: false)
            controller.findPanelReplace(with: ">", all: false)
            check(zeroOnce.lineText(0) == ">a", "no-wrap replace advances beyond a zero-width insertion")
            let malformed = buffer("cat cat")
            query("(cat)", options: regex)
            controller.findPanelReplace(with: "$9", all: true)
            check(malformed.lineText(0) == "cat cat" && controller.findPanel!.statusText.contains("group"), "invalid replacement is atomic")

            let richDoc = Document(string: "cat cat")
            richDoc.enterRichText()
            controller.addTab(document: richDoc)
            controller.showReplacePanel(nil)
            query("(cat)", options: regex)
            controller.findNextAction(nil)
            let layout = controller.activeRich?.layoutManager
            check(layout?.temporaryAttribute(.foregroundColor, atCharacterIndex: 4, effectiveRange: nil) as? NSColor ==
                  Theme.shared.color("findHighlightForeground"), "rich matches use temporary contrasting text")
            controller.findPanelReplace(with: #"\U$1"#, all: true)
            check(controller.activeRich?.string == "CAT CAT", "rich text uses the same regex replacement engine")
            controller.hideFindPanel()
            check(layout?.temporaryAttribute(.foregroundColor, atCharacterIndex: 4, effectiveRange: nil) == nil,
                  "closing rich search clears temporary colors")
            controller.undo(nil)
            check(controller.activeRich?.string == "cat cat", "rich replacement single undo")

            let scopedDoc = buffer("aa xx aa")
            scopedDoc.selections = SelectionSet([Selection(0, 2)])
            controller.findPanelSetSelectionScope(true)
            query("a")
            controller.findPanelReplace(with: "bb", all: true)
            check(scopedDoc.lineText(0) == "bbbb xx aa", "replace only captured scope")
            query("b")
            check(controller.activeEditorForPreview.findMatches.count == 4, "scope grows with replacements")
            controller.findAllAction(nil)
            check(scopedDoc.selections.count == 4, "Find All preserves adjacent selections")
            controller.undo(nil)
            controller.showFind(nil)
            query("a")
            check(controller.activeEditorForPreview.findMatches.count == 2, "scope tracks undo")
            let separated = buffer("a cat a")
            separated.selections = SelectionSet([Selection(0, 1), Selection(6, 7)])
            controller.findPanelSetSelectionScope(true)
            query("a")
            controller.findPanelReplace(with: "bb", all: true)
            check(separated.lineText(0) == "bb cat bb", "multiple captured scopes")
            controller.window?.makeFirstResponder(controller.activeEditorForPreview)
            controller.undo(nil)
            query("a")
            controller.findPanelReplace(with: "x", all: true)
            check(separated.lineText(0) == "x cat x", "undo never includes unselected gap")
            controller.undo(nil)
            controller.redo(nil)
            query("x")
            check(controller.activeEditorForPreview.findMatches.count == 2, "scope follows compound redo")
            let shifted = buffer("xxcat")
            shifted.selections = SelectionSet([Selection(2, 5)])
            controller.findPanelSetSelectionScope(true)
            shifted.perform([.init(range: 0..<2, units: Array("prefix".utf16))])
            controller.activeEditorForPreview.afterEdit()
            query(".", options: regex)
            controller.findPanelReplace(with: "!", all: true)
            check(shifted.lineText(0) == "prefix!!!", "edit ending at scope start stays outside scope")
            let empty = buffer("cat cat")
            controller.findPanelSetSelectionScope(true)
            query("cat")
            controller.findPanelReplace(with: "dog", all: true)
            check(empty.lineText(0) == "cat cat", "empty selection never replaces whole document")

            let keyboard = buffer("cat cat")
            query("cat")
            controller.showReplacePanel(nil)
            let panel = controller.findPanel!
            panel.replaceField.stringValue = "dog"
            check(panel.handleKey(event("\r", 36)), "Return is handled")
            check(keyboard.lineText(0) == "cat cat", "Return finds instead of replacing")
            check(panel.handleKey(event("e", 14, [.command, .option])), "replace-next shortcut")
            check(keyboard.lineText(0) == "dog cat", "replace-next edits current match")
            let oldWrap = SettingsStore.shared.settings.wordWrap
            panel.searchField.focus()
            check(panel.searchField.textView.performKeyEquivalent(with: event("w", 13, [.command, .option])) && panel.wholeWord, "whole-word keyboard toggle")
            check(SettingsStore.shared.settings.wordWrap == oldWrap, "find shortcut leaves editor wrapping unchanged")
            check(controller.window!.performKeyEquivalent(with: event("w", 13, [.command, .option])) &&
                  !panel.wholeWord && SettingsStore.shared.settings.wordWrap == oldWrap, "window routes search shortcut before main menu")
            keyboard.selections.setPrimary(.caret(0))
            controller.showIncrementalFind(nil)
            query("cat")
            let incrementalRange = keyboard.selections.primary
            _ = panel.handleKey(event("\r", 36))
            check(panel.isHidden && keyboard.selections.primary == incrementalRange, "incremental Enter accepts current match")
            panel.searchField.stringValue = "one"
            panel.searchField.textView.setSelectedRange(NSRange(location: 3, length: 0))
            check(panel.searchField.handle(event("\r", 36, .control)), "multiline input shortcut")
            check(panel.query == "one\n", "input contains real newline")
            SearchPreferences.shared.remember(query: "historical\nquery", replacement: "")
            panel.searchField.stringValue = "pending"
            panel.searchField.recall(previous: true)
            check(panel.query == "historical\nquery", "query history preserves newlines")
            panel.searchField.recall(previous: false)
            check(panel.query == "pending", "history restores unfinished query")

            let multiline = buffer("词语甲词语乙")
            controller.showReplacePanel(nil)
            query("词语")
            panel.replaceField.stringValue = "词语"
            panel.replaceField.focus()
            panel.replaceField.textView.setSelectedRange(NSRange(location: 2, length: 0))
            let previousSelection = multiline.selections.primary
            check(controller.window!.performKeyEquivalent(with: event("\r", 36, .shift)) &&
                  panel.replacement == "词语\n" && multiline.selections.primary == previousSelection,
                  "Shift-Return adds a line break after a word without navigating")
            check(controller.window!.performKeyEquivalent(with: event("\r", 36, [.control, .option])) &&
                  multiline.string(in: 0..<multiline.length) == "词语\n甲词语\n乙", "literal multiline Replace All")
            multiline.undoLast()
            check(multiline.lineText(0) == "词语甲词语乙", "multiline replacement undo")
            panel.replaceField.stringValue = "甲🌱乙"
            panel.replaceField.focus()
            panel.replaceField.textView.setSelectedRange(NSRange(location: 1, length: 2))
            panel.replaceField.textView.keyDown(with: event("\r", 76, [.shift, .numericPad]))
            check(panel.replacement == "甲\n乙", "Shift-keypad Enter replaces the selected characters")
            panel.replaceField.textView.keyDown(with: event("\r", 36, .control))
            check(panel.replacement == "甲\n\n乙", "Control-Return still inserts a newline")
            panel.searchField.focus()
            multiline.selections.setPrimary(.caret(multiline.length))
            panel.searchField.textView.keyDown(with: event("\r", 36, .shift))
            check(panel.query == "词语" && multiline.selections.primary == Selection(3, 5), "Shift-Return in Find still navigates back")

            let adjacent = buffer("aaa")
            query("a")
            controller.findAllAction(nil)
            controller.activeEditorForPreview.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0))
            check(adjacent.lineText(0) == "xxx", "Find All selections edit independently")

            try fm.createDirectory(at: directory.appendingPathComponent("nested"), withIntermediateDirectories: true)
            let first = directory.appendingPathComponent("one.txt")
            let second = directory.appendingPathComponent("nested/two.txt")
            let swift = directory.appendingPathComponent("three.swift")
            try Data("cat\r\ncat".utf8).write(to: first)
            try "cat".data(using: .utf16LittleEndian)!.write(to: second)
            // BOM ensures that the file is decoded deterministically.
            var bytes = Data([0xff, 0xfe]); bytes.append("cat".data(using: .utf16LittleEndian)!)
            try bytes.write(to: second)
            try Data("cat".utf8).write(to: swift)
            let quotedDirectory = directory.appendingPathComponent("comma,folder")
            try fm.createDirectory(at: quotedDirectory, withIntermediateDirectories: true)
            let quotedFile = quotedDirectory.appendingPathComponent("quoted.swift")
            try Data("cat".utf8).write(to: quotedFile)
            let quoted = try SearchScope("\"comma,folder\", *.swift", root: directory)
            check(quoted.diskFiles(cancelled: { false }).count == 1, "quoted comma path")
            let dedup = try SearchScope("<open folders>, nested, nested/two.txt", root: directory)
            check(dedup.diskFiles(cancelled: { false }).filter { $0.url == second }.count == 1, "overlapping roots deduplicate files")
            let onlyNested = try SearchScope("//nested/*.txt", root: directory)
            check(onlyNested.diskFiles(cancelled: { false }).map(\.name) == ["two.txt"], "project relative pattern")
            let filter = try SearchScope("<open folders>, *.txt, -nested/", root: directory)
            check(filter.diskFiles(cancelled: { false }).map(\.name) == ["one.txt"], "include and exclude patterns")
            let multiple = try SearchScope("one.txt, nested", root: directory)
            check(multiple.diskFiles(cancelled: { false }).count == 2, "multiple file and directory scopes")
            let openScope = try SearchScope("<open files>, *.txt", root: directory)
            check(openScope.contains(first, title: "one.txt", isOpen: true, isCurrent: false) &&
                  !openScope.contains(first, title: "one.txt", isOpen: false, isCurrent: false), "open files scope")
            let currentScope = try SearchScope("<current file>", root: directory)
            check(currentScope.contains(nil, title: "draft", isOpen: true, isCurrent: true) &&
                  !currentScope.contains(nil, title: "other", isOpen: true, isCurrent: false), "current unsaved file scope")
            controller.showProjectSearch(root: directory)
            let project = controller.projectSearch!
            project.query.stringValue = "cat"
            project.regexButton.state = .off; project.wordButton.state = .off
            project.whereField.stringValue = "*.txt"
            project.startSearch()
            check(wait { !project.searching } && project.result.hits.count == 3, "filtered asynchronous search")
            project.toggleReplacement()
            project.replacement.stringValue = "dog"
            project.replaceAll()
            check(project.status.stringValue.contains("3 replacements in 2"), "project replaces entire result set")
            let changed = controller.tabs.filter { $0.document.url == first || $0.document.url == second }
            check(changed.count == 2 && changed.allSatisfy { $0.document.isDirty }, "closed files become modified tabs")
            check(try String(contentsOf: first, encoding: .utf8) == "cat\r\ncat", "replace does not silently write disk")
            for tab in changed { try tab.document.save() }
            check(try Data(contentsOf: second).starts(with: [0xff, 0xfe]), "UTF16 BOM preserved")
            check(try String(contentsOf: first, encoding: .utf8) == "dog\r\ndog", "CRLF preserved on save")
            changed.first?.document.undoLast()
            check(changed.first?.document.isDirty == true, "project edit undo available after save")

            // A stale file in a multi-file result must prevent every replacement.
            project.query.stringValue = "cat"; project.whereField.stringValue = "*.swift"
            project.startSearch()
            check(wait { !project.searching }, "search before stale check")
            try Data("external".utf8).write(to: swift)
            project.replaceAll()
            check(project.status.stringValue.contains("changed"), "stale disk result refuses replacement")
            check(!controller.tabs.contains { $0.document.url == swift || $0.document.url == quotedFile }, "failed preflight opens no modified tab")
            check(try String(contentsOf: quotedFile, encoding: .utf8) == "cat", "one stale file leaves other files unchanged")
            let draft = buffer("unsaved cat")
            controller.showProjectSearch(root: directory)
            project.query.stringValue = "cat"; project.whereField.stringValue = "<current file>"
            project.startSearch()
            check(wait { !project.searching } && project.result.hits.count == 1 &&
                  project.result.hits[0].source.url == nil, "search current unsaved tab only")
            project.replaceAll()
            check(draft.lineText(0) == "unsaved dog", "replace uses unsaved current content")
            controller.window?.makeFirstResponder(controller.activeEditorForPreview)
            controller.undo(nil)
            check(draft.lineText(0) == "unsaved cat", "project replacement undo in an existing tab")
            let lines = directory.appendingPathComponent("line-breaks", isDirectory: true)
            try fm.createDirectory(at: lines, withIntermediateDirectories: true)
            let lf = lines.appendingPathComponent("first.txt")
            let crlf = lines.appendingPathComponent("second.txt")
            try Data("catA\ncatB".utf8).write(to: lf)
            try Data("cat1\r\ncat2".utf8).write(to: crlf)
            controller.showProjectSearch(root: lines)
            project.query.stringValue = "cat"
            project.regexButton.isOn = false
            project.startSearch()
            check(wait { !project.searching } && project.result.hits.count == 4, "find multiline test files")
            project.replacement.stringValue = "cat"
            project.replacement.focus()
            project.replacement.textView.setSelectedRange(NSRange(location: 3, length: 0))
            check(controller.window!.performKeyEquivalent(with: event("\r", 36, .shift)) &&
                  project.replacement.stringValue == "cat\n" && project.results.currentHit == nil &&
                  project.result.hits.count == 4 && project.replaceButton.isEnabled,
                  "sidebar Shift-Return adds a newline and keeps results")
            project.query.focus()
            project.query.textView.keyDown(with: event("\r", 36, .shift))
            check(project.results.currentHit == 3 && project.query.stringValue == "cat", "sidebar Find navigates back")
            project.replacement.focus()
            project.replacement.textView.keyDown(with: event("\r", 36, [.control, .option]))
            let modified = controller.tabs.filter { $0.document.url == lf || $0.document.url == crlf }
            check(modified.count == 2 && modified.allSatisfy { $0.document.isDirty }, "multiline file replacements stay in tabs")
            for tab in modified { try tab.document.save() }
            check(try Data(contentsOf: lf) == Data("cat\nA\ncat\nB".utf8), "sidebar literal newlines saved as LF")
            check(try Data(contentsOf: crlf) == Data("cat\r\n1\r\ncat\r\n2".utf8), "sidebar literal newlines saved as CRLF")
            controller.showProjectSearch(root: directory)
            let huge = directory.appendingPathComponent("huge.txt")
            try Data(String(repeating: "cat ", count: 10_001).utf8).write(to: huge)
            project.whereField.stringValue = huge.path
            project.startSearch()
            check(wait { !project.searching } && project.result.limited && project.result.hits.count == 10_000, "result limit is explicit")
            project.replaceAll()
            check(!controller.tabs.contains { $0.document.url == huge } && !project.replaceButton.isEnabled, "limited results cannot perform partial replacement")
            project.startSearch(); project.cancelSearch()
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            check(!project.searching && project.status.stringValue.contains("cancelled"), "cancel discards delayed completion")
            project.query.stringValue = "different"
            project.replaceAll()
            check(project.status.stringValue.contains("Run Find"), "changed query cannot replace old results")
            if let path = ProcessInfo.processInfo.environment["LT_FIND_PREVIEW"], let window = controller.window {
                project.query.stringValue = "cat"
                project.whereField.stringValue = "*.swift"
                project.startSearch()
                _ = wait { !project.searching }
                project.window?.makeKeyAndOrderFront(nil)
                project.window?.displayIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.2))
                controller.window?.makeKeyAndOrderFront(nil)
                _ = buffer("cat\ncat\n中文 cat")
                controller.showReplacePanel(nil)
                query("^cat", options: regex)
                controller.findPanel?.replaceField.stringValue = #">\0\n"#
                window.contentView?.layoutSubtreeIfNeeded()
                Preview.snapshot(window: window, to: path, suffix: "-find")
                window.setContentSize(NSSize(width: 620, height: 420))
                controller.findPanel?.searchField.stringValue = "cat\ncat"
                controller.findPanel?.notify()
                window.contentView?.layoutSubtreeIfNeeded()
                Preview.snapshot(window: window, to: path, suffix: "-narrow")
                project.window?.contentView?.layoutSubtreeIfNeeded()
                Preview.snapshot(window: project.window!, to: path, suffix: "-files")
            }
            project.close()
            _ = buffer("one\ntwo\nthree\nfour")
            checkPanelLayout(controller, check)
        } catch { check(false, "unexpected error: \(error)") }
        print("find: \(total - failed)/\(total) passed")
        return failed == 0 ? 0 : 1
    }

    /// Sample only the glyph area, excluding the caret and current-match underline.
    private static func hitColors(_ editor: EditorView, line: Int, current: Bool) -> Bool {
        let a = editor.pointFor(line: line, column: 0)
        let b = editor.pointFor(line: line, column: 3)
        let area = NSRect(x: a.x + 1, y: a.y - 6, width: b.x - a.x - 2, height: 12).integral
        guard let bitmap = editor.bitmapImageRepForCachingDisplay(in: area) else { return false }
        editor.cacheDisplay(in: area, to: bitmap)
        let theme = Theme.shared
        let fill = theme.color(current ? "findCurrentBackground" : "findMatchBackground")
        let ink = theme.color(current ? "findCurrentForeground" : "findHighlightForeground")
        // colorAt returns the bitmap's channel values tagged as calibrated RGB.
        // Compare them directly with the expected color in the bitmap's profile.
        func near(_ sample: NSColor, _ target: NSColor) -> Bool {
            guard let rgb = target.usingColorSpace(bitmap.colorSpace) else { return false }
            return abs(sample.redComponent - rgb.redComponent) < 0.15 &&
                   abs(sample.greenComponent - rgb.greenComponent) < 0.15 &&
                   abs(sample.blueComponent - rgb.blueComponent) < 0.15
        }
        var text = 0, background = 0
        for x in 0..<bitmap.pixelsWide {
            for y in 0..<bitmap.pixelsHigh {
                guard let sample = bitmap.colorAt(x: x, y: y) else { continue }
                if near(sample, ink) { text += 1 }
                if near(sample, fill) { background += 1 }
            }
        }
        return text >= 3 && background > 20
    }

    private static func checkPanelLayout(_ controller: MainWindowController, _ check: (Bool, String) -> Void) {
        guard let window = controller.window, let panel = controller.findPanel else { return }
        let original = SettingsStore.shared.settings
        let size = window.contentView!.bounds.size
        defer {
            SettingsStore.shared.mutate { $0 = original }
            window.setContentSize(size)
            controller.layoutChrome()
        }
        controller.showReplacePanel(nil)
        panel.searchField.stringValue = "one\ntwo\nthree\nfour"
        panel.replaceField.stringValue = "二\n三\n四"
        for (language, fontSize) in [("en", 18), ("zh-Hans", 18), ("zh-Hans", 11), ("en", 13)] {
            SettingsStore.shared.mutate {
                $0.uiFontSize = CGFloat(fontSize)
                $0.language = language
                $0.showSidebar = true
            }
            for width in [480, 640, 820, 1220] {
                window.setContentSize(NSSize(width: width, height: width == 480 ? 320 : 560))
                controller.layoutChrome()
                window.contentView?.layoutSubtreeIfNeeded()
                let controls = panel.subviews.filter { !$0.isHidden }
                let fits = controls.allSatisfy { view in
                    panel.bounds.contains(view.frame) && !controls.contains { $0 !== view && view.frame.intersects($0.frame) }
                }
                check(fits && panel.frame.minY > 0 && panel.searchField.bounds.width >= 70 &&
                      panel.replaceField.bounds.width == panel.searchField.bounds.width,
                      "find controls fit \(language) \(fontSize) pt at \(width) with sidebar")
                if let path = ProcessInfo.processInfo.environment["LT_FIND_PREVIEW"], fontSize == 18 && width == 480 {
                    Preview.snapshot(window: window, to: path, suffix: "-compact-" + language)
                }
            }
        }
    }
}
