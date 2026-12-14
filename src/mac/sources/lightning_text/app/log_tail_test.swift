import AppKit

enum LogTailTest {
    static func run() -> Int32 {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.mainMenu = MainMenu.build(appName: "LightningText")
        SyntaxRegistry.register(DefaultSyntaxes.all)
        let board = NSPasteboard.withUniqueName()
        let controller = MainWindowController(pasteboard: board)
        controller.showWindow(nil)
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { board.releaseGlobally(); try? fm.removeItem(at: dir) }
        var checks = 0, failures = 0
        func check(_ valid: Bool, _ name: String) {
            checks += 1
            if !valid { failures += 1; print("tail FAIL", name) }
        }
        func wait(_ condition: () -> Bool) -> Bool {
            let deadline = Date().addingTimeInterval(6)
            while !condition() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
            return condition()
        }
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            if let path = ProcessInfo.processInfo.environment["LT_TAIL_TEST_LOG"] {
                // Optional, read-only workload with fixed-width UTF-8 records.
                let url = URL(fileURLWithPath: path)
                let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size >= 10_000_000_000 else { return 1 }
                let tab = controller.activeDocument
                var prompted = false
                controller.chooseLargeLog = { _, _ in prompted = true; return .tail }
                guard LargeLogOpen.shouldOffer(url, size: size) else { return 1 }
                let start = ProcessInfo.processInfo.systemUptime
                controller.open(urls: [url])
                guard let monitor = controller.dataWindows.values.first as? LogWindow,
                      wait({ monitor.rows.last?.offset == UInt64(size-128) }) else { return 1 }
                monitor.window?.displayIfNeeded()
                let elapsed = (ProcessInfo.processInfo.systemUptime-start) * 1000
                check(prompted && !controller.isOpeningFiles && controller.activeDocument === tab &&
                      monitor.rows.count == 50000 && monitor.rows.first?.offset == UInt64(size-6_400_000) &&
                      monitor.initialRead <= 6_400_000 + 262144, "10 GB tail with 128-byte records")
                check(monitor.table.visibleRect.intersects(monitor.table.rect(ofRow: monitor.rows.count-1)),
                      "latest row visible")
                print("tail measurement", size, monitor.initialRead, monitor.rows.count, monitor.bytes, elapsed)
                monitor.close()
            }
            for query in ["error", "[job] 01", "中文", String(repeating: "a", count: 65)] {
                for sensitive in [true, false] {
                    let rule = try LineFilter(query, regex: false, invert: false, sensitive: sensitive)
                    let samples = ["", "ERROR", "one ERROR", "error", "[job] 01", "a[job] 01x",
                                   "中文 Error", "中文", String(repeating: "a", count: 132)]
                    check(samples.allSatisfy {
                        rule.accepts($0) == ($0.range(of: query, options: sensitive ? [] : .caseInsensitive) != nil)
                    }, "literal filter parity")
                }
            }
            let file = dir.appendingPathComponent("events.log")
            func suffix(_ text: String, rows: Int, bytes: Int = 1048576) throws -> String {
                try Data(text.utf8).write(to: file)
                let reader = try FileHandle(forReadingFrom: file)
                defer { try? reader.close() }
                var tail = try LogTail(reader, end: reader.seekToEnd(), limits: .init(rows: rows, bytes: bytes), cancelled: { false })
                var out = Data()
                while let part = tail.next() { out.append(part) }
                check(tail.start + UInt64(out.count) == text.utf8.count, "byte position")
                return String(decoding: out, as: UTF8.self)
            }
            check(try suffix("a\nb\n", rows: 1) == "b\n", "final LF")
            check(try suffix("a\nb\n\n", rows: 2) == "b\n\n", "empty line")
            check(try suffix("a\nb\nc", rows: 2) == "b\nc", "incomplete line")
            check(try suffix("a\n中文\r\nb\n", rows: 2, bytes: 10) == "中文\r\nb\n", "exact CRLF budget")
            check(try suffix("a\n中文\r\nb\n", rows: 2, bytes: 9) == "b\n", "no partial first line")
            check(try suffix("start\n中abc", rows: 2, bytes: 5) == "abc", "UTF-8 boundary in long line")
            let block = String(repeating: "z", count: 262144)
            check(try suffix("older\n" + block, rows: 1) == block, "delimiter at block edge")
            check(try suffix("1\n2\n" + block + "\nend", rows: 2) == block + "\nend", "reverse block order")

            let threshold = 512 * 1024 * 1024
            let big = dir.appendingPathComponent("server.LOG.2")
            check(!LargeLogOpen.shouldOffer(file, size: threshold) && LargeLogOpen.shouldOffer(file, size: threshold + 1) &&
                  LargeLogOpen.shouldOffer(big, size: threshold + 1) &&
                  !LargeLogOpen.shouldOffer(file.appendingPathExtension("gz"), size: threshold + 1) &&
                  !LargeLogOpen.shouldOffer(file.deletingPathExtension().appendingPathExtension("txt"), size: threshold + 1),
                  "only logs strictly above threshold")
            // Only the size gate is under test here. A sparse fixture avoids a
            // half-gigabyte allocation in routine regressions.
            try Data().write(to: big)
            let gate = try FileHandle(forWritingTo: big)
            try gate.truncate(atOffset: UInt64(threshold + 1))
            var prompts = 0
            let before = controller.tabs.count
            controller.chooseLargeLog = { url, size in
                prompts += 1
                check(url == big && size == threshold + 1, "prompt identifies correct file")
                if prompts == 3 { try? gate.truncate(atOffset: 0); return .normal }
                return prompts == 1 ? .cancel : .tail
            }
            controller.open(urls: [big])
            check(prompts == 1 && controller.tabs.count == before && !controller.isOpeningFiles &&
                  controller.dataWindows.isEmpty, "cancel before load")
            controller.open(urls: [big])
            let standalone = controller.dataWindows.values.first as? LogWindow
            check(prompts == 2 && standalone?.tailURL == big && controller.tabs.count == before &&
                  !controller.isOpeningFiles, "tail before load")
            standalone?.close()
            controller.open(urls: [big])
            check(prompts == 3 && wait { !controller.isOpeningFiles && controller.activeDocument.url == big },
                  "open normally still uses the editor")
            try gate.close()
            let commands = app.mainMenu?.items.first { $0.identifier == TextCommandMenu.toolsID }?.submenu
            let opener = commands?.item(withTitle: "Monitor File from End…")
            check(opener?.action == #selector(MainWindowController.monitorFileFromEnd(_:)), "standalone menu entry")
            let tab = controller.activeDocument, count = controller.tabs.count
            let line = String(repeating: "a", count: 99) + "\n"
            let input = Data((String(repeating: line, count: 60_000) + "WARN 😀").utf8)
            try input.write(to: file)
            let view = controller.monitorTail(file)
            check(wait { view.rows.count == 50_000 && view.rows.last?.text == "WARN 😀" }, "window reads last 50,000")
            check(view.initialRead < input.count && view.rows.first?.offset == 1_000_100 &&
                  view.rows.last?.offset == 6_000_000 && view.fileSize == input.count, "bounded read and absolute offsets")
            check(controller.activeDocument === tab && controller.tabs.count == count && !controller.isOpeningFiles &&
                  controller.activeLogMonitor == nil && controller.monitorTail(file) === view, "no editor document or duplicate monitor")
            let writer = try FileHandle(forWritingTo: file)
            try writer.seekToEnd()
            try writer.write(contentsOf: Data(" ok\r\nlast\n".utf8))
            try writer.close()
            check(wait { view.rows.last?.text == "last" } && view.rows.count == 50_000 &&
                  view.rows.suffix(2).first?.text == "WARN 😀 ok" && view.rows.last?.offset == 6_000_014,
                  "append completes partial line and preserves UTF-8 offsets")
            guard let stamp = view.stamp, let warn = view.rows.suffix(2).first else { return 1 }
            let snippet = try LogTail.context(at: file, stamp: stamp, row: warn)
            check((snippet.text as NSString).substring(with: snippet.highlight) == "WARN 😀 ok" &&
                  snippet.text.contains("last") && snippet.bytesRead < 132_000, "bounded CRLF and Unicode context")
            view.inspect(view.rows.count-2)
            check(wait { view.contextPopover?.isShown == true } && view.autoScroll.state == .off &&
                  controller.activeDocument === tab && !controller.isOpeningFiles, "context opens without editor reload")
            view.contextPopover?.close()
            view.latest()
            view.filter.stringValue = "warn"
            view.rebuild()
            check(wait { view.rows.count == 1 && view.rows.first?.offset == warn.offset }, "filter preserves file offsets")
            view.follow.performClick(nil)
            check(!view.monitoring && view.rows.count <= 1, "pause collection")
            view.filter.stringValue = "last"
            view.rebuild()
            check(wait { view.rows.count == 1 && view.rows.first?.text == "last" }, "filter while paused")
            try Data("new\nfile\n".utf8).write(to: file, options: .atomic)
            check((try? LogTail.context(at: file, stamp: stamp, row: warn)) == nil, "reject stale offset")
            view.filter.stringValue = ""
            view.rebuild()
            view.follow.performClick(nil)
            check(wait { view.rows.count == 2 && view.rows.last?.offset == 4 }, "resume from current tail")
            let second = dir.appendingPathComponent("other.log")
            try Data("first\n".utf8).write(to: second)
            let other = controller.monitorTail(second)
            check(wait { other.rows.count == 1 } && controller.dataWindows.count == 2 && view.monitoring,
                  "independent monitors")
            view.rowField.stringValue = "1"
            view.applyLimits()
            check(view.rows.count == 1 && view.rows[0].text == "file", "edited limit trims immediately")
            try Data("one\ntwo\nthree\n".utf8).write(to: file, options: .atomic)
            check(wait { view.rows.first?.text == "three" } && view.rows.first?.offset == 8 &&
                  other.rows.first?.text == "first", "rotation follows new limit without disturbing second monitor")
            other.close()
            view.resetLimits()
            try Data("new\nfile\n".utf8).write(to: file, options: .atomic)
            check(wait { view.rows.count == 2 && view.rows.last?.offset == 4 }, "rotation")
            let truncating = try FileHandle(forWritingTo: file)
            try truncating.truncate(atOffset: 0)
            try truncating.close()
            check(wait { view.rows.isEmpty && view.fileSize == 0 }, "truncate to empty")
            let sameEnd = String(repeating: "x", count: 180) + "\n"
            try Data(("old\n" + sameEnd).utf8).write(to: file)
            check(wait { view.rows.first?.text == "old" }, "write after truncate")
            let rewriting = try FileHandle(forWritingTo: file)
            try rewriting.write(contentsOf: Data("new".utf8))
            try rewriting.close()
            check(wait { view.rows.first?.text == "new" && view.rows.count == 2 },
                  "equal size rewrite with unchanged suffix")
            try fm.removeItem(at: file)
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            try Data("recreated\n".utf8).write(to: file)
            check(wait { view.rows.last?.text == "recreated" && view.rows.last?.offset == 0 }, "follow recreated file")
            view.close()
            check(!view.monitoring && controller.dataWindows.isEmpty, "close stops follow")
        } catch { print("tail FAIL", error); return 1 }
        print("tail \(checks) checks, \(failures) failures")
        return failures == 0 ? 0 : 1
    }
}
