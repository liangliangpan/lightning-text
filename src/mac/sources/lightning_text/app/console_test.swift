import AppKit

enum ConsoleTest {
    @MainActor static func run() -> Int32 {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.mainMenu = MainMenu.build(appName: "LightningText")
        SyntaxRegistry.register(DefaultSyntaxes.all)
        setenv("SHELL","/bin/sh",1)
        setenv("ENV","/dev/null",1)
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let board = NSPasteboard.withUniqueName()
        let editor = MainWindowController(pasteboard: board)
        editor.showWindow(nil)
        defer { editor.console?.stop(); board.releaseGlobally(); try? fm.removeItem(at: root) }
        var passed = 0
        func check(_ value: Bool, _ message: String) throws {
            guard value else { throw FileActionError(message) }
            passed += 1
        }
        func wait(_ test: () -> Bool) -> Bool {
            let end = Date().addingTimeInterval(6)
            while !test() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
            return test()
        }
        do {
            let screen = ConsoleScreen()
            screen.resize(cols: 40, rows: 8)
            for byte in "中文\u{1b}[31mred\u{1b}[m\r\n22%\r99%\u{1b}[K".utf8 { screen.feed(Data([byte])) }
            try check(screen.lines[0].map(\.text).joined() == "中文red" && screen.lines[0].last?.ink.fg == 1, "split UTF8 and ANSI")
            try check(screen.lines[1].map(\.text).joined() == "99%" && screen.lines[1][0].ink.fg == -1, "progress")
            screen.feed(Data("\u{1b}[?1049hhello\u{1b}[?1049l\u{1b}[?2004h".utf8))
            try check(screen.lines.count == 2 && screen.bracketedPaste, "alternate screen and paste mode")
            screen.feed(Data(String(repeating: "foo\r\n", count: 10_000).utf8))
            try check(screen.lines.count <= 1508, "bounded scrollback")
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            setenv("ZDOTDIR", root.path, 1)
            setenv("PS1", "%1~ %# ", 1)
            editor.open(urls: [root])
            editor.window?.setContentSize(NSSize(width: 950, height: 660))
            editor.layoutChrome()
            func joined(_ panel: ConsolePanel) -> String { panel.terminal.string.replacingOccurrences(of: "\n", with: "") }
            let status = editor.statusBarForTesting
            let view = app.mainMenu?.items.compactMap(\.submenu).first { $0.title == "View" }
            guard let menu = view?.item(withTitle: "Show Console") else { return 1 }
            try check(editor.console == nil && !status.consoleButton.showing, "lazy")
            let initial = editor.editorAreaFrameForPreview
            status.consoleButton.performClick(nil)
            guard let panel = editor.console, let pid = panel.job?.pid else { return 1 }
            try check(editor.validateMenuItem(menu) && menu.state == .on && status.consoleButton.showing &&
                      status.consoleButton.state == .on && !panel.isHidden, "checked")
            try check(panel.frame.minX == initial.minX && panel.frame.minY == editor.editorAreaFrameForPreview.maxY &&
                      panel.frame.width == initial.width && panel.frame.maxY == initial.maxY, "below editor")
            panel.terminal.insertText("pwd; printf 'LT_%s\\n' OK\r", replacementRange: .init(location: 0,length: 0))
            try check(wait { panel.terminal.string.contains("LT_OK") && joined(panel).contains(root.lastPathComponent) }, "PTY input and cwd")
            let trace = ConsoleDiagnostic.links(in: #"  File "my dir/脚本.py", line 42, in run"#)
            try check(trace.first?.path == "my dir/脚本.py" && trace.first?.location.line == 42 &&
                      ConsoleDiagnostic.links(in: "a.ts(4,8) b.swift:3:1").map(\.location.column) == [8,1] &&
                      ConsoleDiagnostic.links(in: "https://example.org/test.js:42 127.0.0.1:8090").isEmpty, "diagnostic formats")
            let nested = root.appendingPathComponent("nested", isDirectory: true)
            try fm.createDirectory(at: nested, withIntermediateDirectories: true)
            let file = nested.appendingPathComponent("Test.swift")
            try "one\nlet value = 1\n".write(to: file, atomically: true, encoding: .utf8)
            panel.send("cd nested; printf '\\033[31mTest.%s:2:5\\033[0m: error\\n' swift\r")
            let terminal = panel.terminal
            try check(wait { terminal.string.contains("Test.swift:2:5") }, "diagnostic output")
            let pos = (terminal.string as NSString).range(of: "Test.swift:2:5").location + 3
            guard let layout = terminal.layoutManager, let container = terminal.textContainer else { return 1 }
            let rect = layout.boundingRect(forGlyphRange: NSRange(location: layout.glyphIndexForCharacter(at: pos), length: 1), in: container)
            let point = terminal.convert(NSPoint(x: rect.midX + terminal.textContainerOrigin.x,
                                                 y: rect.midY + terminal.textContainerOrigin.y), to: nil)
            func click(_ type: NSEvent.EventType) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: editor.window!.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 1)!
            }
            terminal.mouseMoved(with: click(.mouseMoved))
            try check(layout.temporaryAttribute(.underlineStyle, atCharacterIndex: pos, effectiveRange: nil) != nil,
                      "underline only on hover")
            app.postEvent(click(.leftMouseUp), atStart: true)
            terminal.mouseDown(with: click(.leftMouseDown))
            try check(editor.activeDocument.url?.resolvingSymlinksInPath() == file.resolvingSymlinksInPath() &&
                      editor.activeDocument.selections.primary == .caret(8), "click a local diagnostic after cd")
            panel.send("cd ..; printf '%*s%s:2:5\\n' \(panel.screen.columns-6) '' nested/Test.swift\r")
            try check(wait {
                let second = (terminal.string as NSString).range(of: "/Test.swift:2:5")
                return second.location != NSNotFound && panel.diagnostic(at: second.location + 1)?.path == "nested/Test.swift"
            }, "diagnostic across a soft wrap")
            panel.send("print -r -- $SHELL:$ZSH_VERSION\r")
            try check(wait { joined(panel).contains("/bin/zsh:") && !joined(panel).contains("/bin/zsh:$ZSH_VERSION") }, "local zsh despite inherited SHELL")
            let before = panel.frame.height
            guard let window = editor.window else { return 1 }
            window.contentView?.layoutSubtreeIfNeeded()
            func gripPoint(_ height: CGFloat) -> NSPoint {
                var p = panel.convert(NSPoint(x: 40, y: 3), to: nil)
                p.y += height - panel.frame.height
                return p
            }
            func mouse(_ kind: NSEvent.EventType, at height: CGFloat, clicks: Int = 1) {
                window.sendEvent(NSEvent.mouseEvent(with: kind, location: gripPoint(height), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: clicks, pressure: 1)!)
                window.contentView?.layoutSubtreeIfNeeded()
            }
            guard let grip = window.contentView?.hitTest(gripPoint(before)) else { return 1 }
            let resize: NSCursor
            if #available(macOS 15, *) { resize = .rowResize } else { resize = .resizeUpDown }
            func exitGrip(_ y: CGFloat) {
                let p = grip.convert(NSPoint(x: 40, y: y), to: nil)
                grip.mouseExited(with: NSEvent.enterExitEvent(with: .mouseExited, location: p, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, trackingNumber: 1, userData: nil)!)
            }
            for y in [CGFloat(-5), 12] {
                DividerHoverTest.enter(grip)
                try check(NSCursor.current == resize, "hover before leaving the console divider")
                exitGrip(y)
                try check(NSCursor.current == .arrow, "leaving the console divider without clicking clears its cursor")
            }
            try check(grip.accessibilityRole() == .splitter && grip.frame.height == 7, "only the console edge is a splitter")
            DividerHoverTest.enter(grip)
            try check(NSCursor.current == resize, "hover selects vertical resize")
            NSCursor.iBeam.set()
            exitGrip(20)
            try check(NSCursor.current == .iBeam, "late exit keeps text cursor")
            mouse(.leftMouseDown, at: before)
            exitGrip(-12)
            try check(NSCursor.current == resize, "remain in resize mode while pressed")
            for height: CGFloat in [1000, 2, 400, 115, before+30] {
                NSCursor.iBeam.set()
                mouse(.leftMouseDragged, at: height)
                try check(NSCursor.current == resize && panel.frame.height == min(initial.height-96, max(110, height)),
                          "resize across limits and rapid reversals")
            }
            mouse(.leftMouseUp, at: before+65)
            try check(panel.frame.height == before+65 && NSCursor.current == resize && window.areCursorRectsEnabled,
                      "resize finishes at the release position")
            exitGrip(10)
            try check(NSCursor.current == .arrow, "leave the divider after dragging")
            mouse(.leftMouseDown, at: before+65, clicks: 2)
            mouse(.leftMouseUp, at: before+65, clicks: 2)
            try check(panel.frame.height == before && NSCursor.current == .arrow, "double-click restores height")
            mouse(.leftMouseDown, at: before)
            mouse(.leftMouseDragged, at: before+65)
            editor.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: window))
            mouse(.leftMouseDragged, at: before+100)
            mouse(.leftMouseUp, at: before+130)
            try check(window.areCursorRectsEnabled && NSCursor.current == .arrow && panel.frame.height == before+65,
                      "losing focus cancels console tracking")
            mouse(.leftMouseDown, at: before+65)
            editor.toggleConsole(nil)
            try check(panel.isHidden && window.areCursorRectsEnabled && NSCursor.current == .arrow, "hiding cancels tracking")
            editor.toggleConsole(nil)
            mouse(.leftMouseUp, at: before+100)
            try check(panel.frame.height == before+65 && panel.job?.pid == pid, "hiding keeps the session and ignores late mouse-up")
            panel.send("stty size\r")
            try check(wait { panel.terminal.string.contains("\(panel.screen.height) \(panel.screen.columns)") }, "PTY resize")
            panel.send("sleep .3; printf 'BACKGROUND_%s\\n' OK\r")
            panel.newButton.performClick(nil)
            guard let next = panel.job?.pid else { return 1 }
            try check(next != pid && panel.sessions.count == 2, "new tab has its own PTY")
            panel.send("printf 'SECOND_%s\\n' OK\r")
            try check(wait { joined(panel).contains("SECOND_OK") && !joined(panel).contains("LT_OK") }, "isolated output")
            panel.sessions[0].button.performClick(nil)
            try check(wait { panel.job?.pid == pid && joined(panel).contains("BACKGROUND_OK") &&
                              !joined(panel).contains("SECOND_OK") }, "background output retained")
            panel.sessions[1].button.performClick(nil)
            try check(panel.job?.pid == next && joined(panel).contains("SECOND_OK"), "tab restored")
            if let dest = ProcessInfo.processInfo.environment["LT_TEST_PANEL"], let root = editor.window?.contentView,
               let image = root.bitmapImageRepForCachingDisplay(in: root.bounds) {
                root.cacheDisplay(in: root.bounds, to: image)
                try image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dest))
            }
            for _ in 0..<5 { panel.newButton.performClick(nil) }
            editor.window?.setContentSize(NSSize(width: 480, height: 660))
            editor.layoutChrome()
            panel.layoutSubtreeIfNeeded()
            try check(!panel.moreButton.isHidden && !panel.sessions[6].button.isHidden &&
                      panel.newButton.frame.maxX < panel.closeButton.frame.minX, "narrow console keeps selected tab and overflow")
            for _ in 0..<5 { panel.closeTabButton.performClick(nil) }
            editor.window?.setContentSize(NSSize(width: 950, height: 660))
            editor.layoutChrome()
            panel.layoutSubtreeIfNeeded()
            let cols = panel.screen.columns
            let original = SettingsStore.shared.settings
            SettingsStore.shared.mutate { $0.consoleFontFace = "Monaco"; $0.consoleFontSize = 20 }
            try check(wait {
                guard let storage = panel.terminal.textStorage, storage.length > 0,
                      let font = storage.attribute(.font, at: 0, effectiveRange: nil) as? NSFont else { return false }
                return font.fontName == "Monaco" && font.pointSize == 20 &&
                    panel.sessions.allSatisfy { $0.screen.columns < cols }
            }, "live console font and PTY resize across tabs")
            try check(panel.sessions.compactMap { $0.job?.pid } == [pid,next] && joined(panel).contains("SECOND_OK"),
                      "typography preserves sessions")
            SettingsStore.shared.mutate { $0 = original }
            panel.layoutSubtreeIfNeeded()
            panel.closeButton.performClick(nil)
            try check(!status.consoleButton.showing && status.consoleButton.state == .off && panel.isHidden &&
                      editor.editorAreaFrameForPreview == initial, "close and uncheck")
            editor.toggleConsole(nil)
            try check(panel.job?.pid == next && panel.frame.height == before+65 && joined(panel).contains("SECOND_OK"), "preserved")
            func child(_ name: String) -> pid_t {
                let text = try? String(contentsOf: root.appendingPathComponent(name), encoding: .utf8)
                return Int32(text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "") ?? -1
            }
            // One job ignores both normal shutdown signals. Closing must also
            // terminate that job, without interrupting the other tab.
            panel.send("sh -c 'trap \"\" HUP TERM; echo $$ > bg; exec sleep 15' &\r")
            panel.send("sh -c 'echo $$ > fg; exec sleep 15'\r")
            try check(wait { child("fg") > 1 && child("bg") > 1 }, "jobs started")
            let fg = child("fg"), bg = child("bg")
            panel.closeTabButton.performClick(nil)
            try check(panel.sessions.count == 1 && panel.job?.pid == pid && joined(panel).contains("LT_OK"), "close selects neighbor")
            try check(wait { [next,fg,bg].allSatisfy { kill($0,0) == -1 && errno == ESRCH } }, "shell and jobs terminated")
            panel.send("printf 'SURVIVED_%s\\n' OK\r")
            try check(wait { joined(panel).contains("SURVIVED_OK") }, "other tab still interactive")
            panel.closeTabButton.performClick(nil)
            try check(wait { panel.isHidden && !status.consoleButton.showing && panel.job == nil && kill(pid,0) == -1 }, "close last tab")
            editor.toggleConsole(nil)
            try check(panel.job != nil && !joined(panel).contains("LT_OK"), "fresh console after last close")
            panel.newButton.performClick(nil)
            let oldPIDs = panel.sessions.compactMap { $0.job?.pid }
            panel.send("sleep 15\r")
            try check(wait { panel.job?.hasJobs == true }, "running job detection")
            editor.sidebarAction(.closeFolder, at: root)
            try check(editor.projectRoot == nil && panel.sessions.count == oldPIDs.count &&
                      panel.job?.pid == oldPIDs.last && panel.job?.hasJobs == true, "close folder leaves the active shell and job alone")
            let second = root.appendingPathComponent("next folder", isDirectory: true)
            try fm.createDirectory(at: second, withIntermediateDirectories: true)
            editor.open(urls: [second])
            panel.send("pwd\r")
            try check(wait { joined(panel).contains("next folder") && panel.job?.pid != pid }, "workspace follows folder")
            try check(panel.sessions.count == 3 && oldPIDs.allSatisfy { kill($0,0) == 0 }, "switch protects jobs")
            let secondPID = panel.job?.pid
            editor.toggleConsole(nil)
            editor.open(urls: [root])
            editor.toggleConsole(nil)
            try check(panel.sessions.count == 3 && panel.job?.pid == oldPIDs.last && panel.job?.hasJobs == true,
                      "hidden switch reuses previous root and job")
            panel.send("\u{03}")
            try check(wait { panel.job?.hasJobs == false }, "interrupt foreground task")
            panel.sessions[2].button.performClick(nil)
            panel.closeButton.performClick(nil)
            editor.toggleConsole(nil)
            try check(panel.job?.pid == secondPID, "toggle preserves manually selected tab")
            let target = ConsoleTarget.remote(try SSHProfile("test-console"), "/space 'q'")
            try check(target.command.first == "/usr/bin/ssh" && target.command.last?.contains("'\\''") == true, "quoted SSH cwd")
            if let path = ProcessInfo.processInfo.environment["LT_TEST_CONSOLE_CONFIG"] {
                let cwd = URL(fileURLWithPath: path).deletingLastPathComponent().resolvingSymlinksInPath()
                    .appendingPathComponent("console '测试'").path
                let remote = ConsoleTarget.remote(try SSHProfile("test-console"),cwd)
                var args = remote.command
                args.insert(contentsOf: ["-F",path], at: 1)
                panel.show(remote,command:args)
                panel.send("pwd; printf 'SSH_%s\\n' OK\r")
                try check(wait { panel.terminal.string.contains("SSH_OK") && joined(panel).contains("console '测试'") }, "remote PTY cwd")
            }
            panel.send("exit\r")
            try check(wait { panel.job == nil }, "shell exits")
            print("console \(passed) checks, 0 failures")
            return 0
        } catch {
            print("console FAIL", passed, error, editor.console?.terminal.string.suffix(280) ?? "")
            return 1
        }
    }
}
