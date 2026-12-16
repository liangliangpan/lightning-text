import AppKit

enum ToolTest {
    static func run() -> Int32 {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        SyntaxRegistry.register(DefaultSyntaxes.all)
        app.mainMenu = MainMenu.build(appName: "LightningText")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let c = MainWindowController(pasteboard: board)
        c.libraryRoot = dir
        c.showWindow(nil)
        c.enableRecovery(at: dir.appendingPathComponent("session.json"))
        var checks = 0, failures = 0
        func check(_ condition: Bool, _ name: String) {
            checks += 1
            if !condition { failures += 1; print("tools FAIL", name) }
        }
        func wait(_ condition: () -> Bool) -> Bool {
            let deadline = Date().addingTimeInterval(5)
            while !condition() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
            return condition()
        }
        func screenshot(_ inspector: DataWindow, _ name: String) {
            guard let path = ProcessInfo.processInfo.environment["LT_TOOLS_PREVIEW"], let window = inspector.window else { return }
            RunLoop.main.run(until: Date().addingTimeInterval(0.18))
            Preview.snapshot(window: window, to: path, suffix: name)
        }
        func add(_ text: String) -> Document {
            let doc = Document(string: "")
            doc.perform([.init(range: 0..<0, units: Array(text.utf16))])
            c.addTab(document: doc)
            return doc
        }
        func text(_ doc: Document) -> String { doc.string(in: 0..<doc.length) }
        func transform(_ tool: DataTool, _ input: String) throws -> String { try tool.transform(input, indent: "  ") }
        func flatten(_ menu: NSMenu) -> [NSMenuItem] { menu.items.flatMap { [$0] + ($0.submenu.map(flatten) ?? []) } }
        let menu = flatten(app.mainMenu!)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            for tool in DataTool.allCases {
                check(menu.contains { $0.representedObject as? String == tool.rawValue && $0.action == #selector(MainWindowController.performTool(_:)) }, "menu \(tool)")
                check(CommandCatalog.all.contains { $0.id == tool.id }, "command \(tool)")
            }
            let input = #"{"list":[{"id":1,"name":"red"},{"id":2,"name":"蓝色"}],"n":1234567890123456789012345,"a.b":"a\nb","id":3}"#
            let node = try JSONNode.parse(input)
            check(try node.query("$.list[-1].name").first?.value == "蓝色", "negative index")
            check(try node.query("$..id").map(\.raw) == ["1","2","3"], "recursive path")
            check(try node.query("$.list[0:1].id").map(\.raw) == ["1"], "slice")
            check(try node.query("$['a.b']").first?.value == "a\nb", "quoted key")
            check(try node.query("$.list[*].id").map(\.path) == ["$.list[0].id","$.list[1].id"], "wildcard and path copy")
            check(try node.query("$.list[?(@.id >= 2)].name").map(\.value) == ["蓝色"], "numeric predicate")
            check(try node.query("$.list[?(@.name == 'red')].id").map(\.raw) == ["1"], "string predicate")
            check(try node.query("$.missing").isEmpty, "absent key")
            check((try? node.query("$.[broken")) == nil, "invalid path")
            for bad in ["", "[,]", "{\"x\":}", "1.2e+", "true false", "[1,]", "\"unterminated"] {
                check((try? JSONNode.parse(bad)) == nil, "reject malformed JSON")
            }
            check(try JSONNode.parse(#"{"x":1,"x":2}"#).query("$.x").count == 2, "duplicate members")
            let source = add(input)
            CommandCatalog.perform(id: DataTool.tree.id, on: c)
            guard let tree = c.dataWindows.values.first as? TreeWindow else { print("tools FAIL tree window"); return 1 }
            check(tree.outline.numberOfRows == 5, "tree lazy expansion")
            tree.outline.expandItem(tree.root.children[0], expandChildren: true)
            screenshot(tree,"tree")
            tree.path.stringValue = "$.list[1].name"
            tree.runQuery()
            check(wait { tree.selected?.value == "蓝色" }, "window JSONPath")
            tree.copyPath()
            check(board.string(forType: .string) == "$.list[1].name", "path on system pasteboard")
            tree.copyJSON()
            check(board.string(forType: .string) == "\"蓝色\"", "copy JSON")
            tree.copyValue()
            check(board.string(forType: .string) == "蓝色", "copy value")
            tree.window?.close()
            c.performTabAction(.diffSource)
            let reordered = #"{"id":3,"a.b":"a\nb","n":1234567890123456789012345,"list":[{"name":"red","id":1},{"name":"蓝色","id":2}]}"#
            let target = add(reordered)
            c.performTabAction(.jsonTarget)
            guard let comparison = c.diffWindows.values.first else { print("tools FAIL diff window"); return 1 }
            check(wait { !comparison.comparing } && comparison.model?.changes.isEmpty == true, "unordered JSON objects")
            check(text(source) == input && text(target) == reordered, "diff preserved both originals")
            target.perform([.init(range: 0..<target.length, units: Array("[3,2,1]".utf16))])
            comparison.reload()
            check(wait { !comparison.comparing } && comparison.model?.changes.isEmpty == false, "structural refresh")
            check(try JSONNode.parse("[1,2]").canonical() != JSONNode.parse("[2,1]").canonical(), "ordered arrays")
            comparison.window?.close()

            let special = "中文 / + % \" \\.\n😀"
            for pair in [(DataTool.escape, DataTool.unescape), (.encode64,.decode64), (.encodeURL,.decodeURL)] {
                check(try transform(pair.1, transform(pair.0, special)) == special, "round trip \(pair.0)")
            }
            check(try transform(.compact, #" { "a": "a b", "a": 12345678909876543210 } "#) == #"{"a":"a b","a":12345678909876543210}"#, "compact keeps keys and precision")
            check(try transform(.timestamp,"1700000000000") == "2023-11-14T22:13:20Z", "milliseconds UTC")
            check(try transform(.epoch, "2023-11-14T22:13:20Z") == "1700000000", "ISO to seconds")
            check((try? transform(.decode64,"!!!")) == nil && (try? transform(.decodeURL,"%FG")) == nil, "invalid conversions")
            let multi = add("hi · 文")
            multi.selections = SelectionSet([Selection(0,2),Selection(5,6)])
            c.runTool(.encode64)
            check(text(multi) == "aGk= · 5paH", "multi-selection")
            c.undo(nil)
            check(text(multi) == "hi · 文", "one undo")
            let sql = "select f(a,b), 'a, from -- x', \"where\" from t left join s on t.id=s.id where x between 1 and 2 and y=3 order by x;"
            let pretty = try transform(.sql,sql)
            check(pretty.contains("\nfrom t\nleft join s") && pretty.contains("f(a,b)") == false &&
                  pretty.contains("'a, from -- x'") && pretty.contains("between 1 and 2"), "SQL functions, strings, BETWEEN and JOIN")
            check(try transform(.sql,pretty) == pretty, "SQL stable")
            let tricky = try transform(.sql, "select $$x; and y$$, 'O''Neil',a /* end */ from (select * from t) s; -- test\nselect 2;")
            check(tricky.contains("$$x; and y$$") && tricky.contains("'O''Neil'") && tricky.contains("/* end */") && tricky.contains("-- test\n"), "SQL quoted and commented")
            check((try? transform(.sql,"SELECT (1")) == nil, "SQL incomplete")
            let query = add("A " + sql + " B")
            query.selections = SelectionSet([Selection(2,query.length-2)])
            let command = menu.first { $0.representedObject as? String == DataTool.sql.rawValue }!
            app.sendAction(command.action!, to: c, from: command)
            check(text(query).hasPrefix("A select") && text(query).hasSuffix("; B") && text(query).contains("\nfrom"), "SQL selected region")
            c.undo(nil)
            check(text(query) == "A " + sql + " B", "undo SQL")

            func editorMenu(column: Int) -> NSMenu? {
                let view = c.activeEditorForPreview
                let point = view.convert(view.pointFor(line: 0, column: column), to: nil)
                guard let window = c.window, let click = NSEvent.mouseEvent(with: .rightMouseDown,
                    location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { return nil }
                return view.menu(for: click)
            }
            func contextSQL(column: Int) -> NSMenuItem? {
                guard let context = editorMenu(column: column),
                      let item = context.item(withTitle: L("Format SQL")) else { return nil }
                let index = context.index(of: item)
                check(index >= 2 && context.item(at: index - 2)?.title == L("Format JSON") &&
                      context.item(at: index - 1)?.title == L("Format XML"), "context format group")
                check(item.action == command.action && item.keyEquivalent.isEmpty, "context SQL shares Edit action")
                if c.validateMenuItem(item) { context.performActionForItem(at: index) }
                return item
            }
            query.selections.setPrimary(Selection(2, query.length - 2))
            check(contextSQL(column: 4) != nil && text(query).hasPrefix("A select") &&
                  text(query).contains("\nfrom t") && text(query).hasSuffix("; B"), "context SQL formats selection")
            c.undo(nil)
            check(text(query) == "A " + sql + " B", "context SQL undo")
            let rawSQL = "select id from users where id=1"
            let fullQuery = add(rawSQL)
            guard let formats = editorMenu(column: 1), let json = formats.item(withTitle: L("Format JSON")) else { return 1 }
            check(json.action == #selector(MainWindowController.formatJSON(_:)), "context JSON uses the JSON formatter")
            json.target = c
            formats.performActionForItem(at: formats.index(of: json))
            check(text(fullQuery) == rawSQL && fullQuery.syntax.name == "Plain Text", "failed JSON format preserves SQL text and syntax")
            check(contextSQL(column: 1) != nil && text(fullQuery).contains("\nfrom users\nwhere"), "context SQL formats document")
            check(fullQuery.syntax.name == "SQL", "formatted query has SQL syntax")
            c.selectAll(nil)
            c.copy(nil)
            c.newDocument()
            c.paste(nil)
            let pasted = c.activeDocument
            let pastedRevision = pasted.generation
            check(pasted !== fullQuery && text(pasted) == text(fullQuery) && pasted.syntax.name == "Plain Text" &&
                  pasted.tokens(forLine: 0).tokens.isEmpty, "copy formatted SQL into a new plain text tab")
            check(contextSQL(column: 1) != nil && pasted.syntax.name == "SQL" &&
                  c.statusBarForTesting.syntaxName == "SQL", "unchanged SQL updates syntax and status")
            check(pasted.tokens(forLine: 0).tokens.contains { $0.role == .keyword && $0.start == 0 && $0.end == 6 },
                  "highlight SELECT even when formatting produces no edits")
            check(pasted.generation == pastedRevision && text(pasted) == text(fullQuery), "highlighting does not rewrite pasted SQL")
            c.undo(nil)
            check(pasted.length == 0 && !pasted.isDirty, "one undo removes the paste")
            let clean = Document(string: String(repeating: "select 1;\n", count: 7000))
            c.addTab(document: clean)
            c.runTool(.sql)
            check(c.toolBusy && wait { !c.toolBusy } && clean.syntax.name == "SQL" &&
                  !clean.isDirty && !clean.canUndoContent, "background SQL highlighting leaves clean text and history intact")
            let other = add(text(fullQuery))
            other.syntax = SyntaxRegistry.syntax(named: "Markdown")
            c.runTool(.sql)
            check(other.syntax.name == "Markdown", "SQL formatting preserves an existing syntax")
            other.selectSyntax(named: "Plain Text")
            c.runTool(.sql)
            check(other.syntax.name == "Plain Text", "respect a manual choice to turn highlighting off")
            let language = SettingsStore.shared.settings.language
            SettingsStore.shared.mutate { $0.language = "zh-Hans" }
            _ = add("")
            let emptySQL = contextSQL(column: 0)
            check(emptySQL?.title == "格式化 SQL" && emptySQL.map { !c.validateMenuItem($0) } == true,
                  "localized context SQL disabled in empty documents")
            SettingsStore.shared.mutate { $0.language = language }

            let csv = "id,name,note\n1,张三,\"line1\nline2\"\n2,\"Joe, Jr.\",\"He said \"\"Hi\"\"\"\n3,,\n"
            var matrix = try CSVTable(csv)
            check(matrix.rowCount == 4 && matrix.columnCount == 3 && matrix[2,2] == "He said \"Hi\"" && matrix.serialize() == csv, "quoted CSV round trip")
            matrix[1,2] = "a,b"
            check(try CSVTable(matrix.serialize())[1,2] == "a,b", "quote edited comma")
            check((try? CSVTable("a,\"unclosed")) == nil, "invalid quote")
            let data = add(csv)
            c.runTool(.csv)
            guard let table = c.dataWindows.values.first as? CSVWindow else { print("tools FAIL CSV window"); return 1 }
            check(table.tableView(table.table, heightOfRow: 1) > table.table.rowHeight, "multiline cell height")
            screenshot(table,"csv")
            if let field = table.table.view(atColumn: 2, row: 1, makeIfNecessary: true) as? NSTextField {
                field.stringValue = "陈,丽"
                table.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification, object: field))
            }
            table.addRow()
            table.addColumn()
            table.commit()
            check(try text(data).contains("\"陈,丽\"") && CSVTable(text(data)).columnCount == 4, "table commit")
            c.undo(nil)
            check(text(data) == csv, "CSV undo")
            c.runTool(.csv)
            guard let stale = c.dataWindows.values.first as? CSVWindow else { return 1 }
            data.perform([.init(range: 0..<0, units: [65])])
            check(stale.apply?("bad") == false && text(data).hasPrefix("Aid,"), "stale write rejected")
            stale.copyTable()
            check(board.string(forType: .string) == csv, "recover table after conflict")
            stale.window?.close()

            let left = dir.appendingPathComponent("A"), right = dir.appendingPathComponent("B")
            for folder in [left,right] {
                try FileManager.default.createDirectory(at: folder.appendingPathComponent("nested"), withIntermediateDirectories: true)
                try Data("same".utf8).write(to: folder.appendingPathComponent("file"))
                var data = Data(repeating: 97, count: 300000)
                data.append(folder == left ? 65 : 66)
                try data.write(to: folder.appendingPathComponent("nested/change"))
            }
            try Data().write(to: left.appendingPathComponent(".DS_Store"))
            try Data().write(to: left.appendingPathComponent("single"))
            try FileManager.default.createDirectory(at: right.appendingPathComponent("empty"), withIntermediateDirectories: false)
            try FileManager.default.createSymbolicLink(at: left.appendingPathComponent("link"), withDestinationURL: left)
            let entries = try FolderComparison.scan(left, right)
            check(entries.map(\.state) == [.right, .same, .skipped, .changed, .left], "recursive byte comparison, empty dir and symlink")
            c.compareFolders(nil)
            guard let panel = c.dataWindows.values.first as? FolderWindow else { return 1 }
            panel.setFolder(left, at: 0)
            panel.setFolder(right, at: 1)
            check(wait { panel.visible.count == 4 }, "folder differences by default")
            if let i = panel.visible.firstIndex(where: { $0.state == .changed }) {
                panel.inspect(i)
                check(wait { c.diffWindows.values.first?.model?.changes.count == 1 }, "double click opens diff")
                c.diffWindows.values.first?.close()
            }
            panel.scope.selectedSegment = 2
            panel.refine()
            check(panel.visible.map(\.path) == ["single"], "folder left only scope")
            panel.swapSides()
            check(wait { panel.visible.map(\.path) == ["empty/"] }, "swap folder operands")
            panel.close()
            let url = dir.appendingPathComponent("local.log")
            try Data("info connected\nWARN slow\nerror 💡 failed\n".utf8).write(to: url)
            c.open(urls: [url])
            c.runTool(.log)
            guard let log = c.dataWindows.values.first as? LogWindow else { print("tools FAIL log"); return 1 }
            log.filter.stringValue = "warn|error"
            log.regex.state = .on
            log.rebuild()
            check(wait { log.rows.count == 2 } && log.rows.first?.number == 2, "regex lines")
            screenshot(log,"log")
            log.invert.state = .on
            log.rebuild()
            check(wait { log.rows.count == 1 } && log.rows[0].number == 1, "inverse filter")
            log.invert.state = .off
            log.follow.state = .on
            log.rebuild()
            check(wait { log.rows.count == 2 }, "follow initial")
            let handle = try FileHandle(forWritingTo: url)
            try handle.seekToEnd()
            let part = Data("WARN 新".utf8)
            try handle.write(contentsOf: part.dropLast())
            check(wait { log.rows.count == 3 }, "partial append")
            try handle.write(contentsOf: part.suffix(1) + Data("\nERROR two\n".utf8))
            try handle.close()
            check(wait { log.rows.count == 4 } && log.rows[2].text == "WARN 新", "complete UTF-8 scalar")
            try Data("WARN rotated\n".utf8).write(to: url, options: .atomic)
            check(wait { log.rows.count == 1 && log.rows[0].text == "WARN rotated" }, "rotation")
            log.copyLines()
            check(board.string(forType: .string) == "WARN rotated", "copy matches")
            log.window?.close()

            let monitorItem = NSMenuItem(title: "", action: #selector(MainWindowController.toggleLogMonitor(_:)), keyEquivalent: "")
            check(c.validateMenuItem(monitorItem) && monitorItem.state == .off, "monitor defaults off")
            c.toggleLogMonitor(nil)
            guard let monitor = c.activeLogMonitor else { return 1 }
            check(wait { monitor.rows.count == 1 } && c.validateMenuItem(monitorItem) && monitorItem.state == .on, "live monitor checked")
            screenshot(monitor,"monitor")
            if ProcessInfo.processInfo.environment["LT_STRESS_LOG"] == "1" {
                let writer = try FileHandle(forWritingTo: url)
                try writer.seekToEnd()
                let chunk = Data(String(repeating: "INFO " + String(repeating: "x", count: 122) + "\n", count: 8192).utf8)
                for step in 1...8 {
                    for _ in 0..<16 { try writer.write(contentsOf: chunk) }
                    let last = 1 + step * 131_072
                    check(wait { monitor.rows.last?.number == last } && monitor.rows.count == 50_000 &&
                          monitor.bytes == 6_350_000, "live append plateau \(step)")
                    var usage = rusage()
                    getrusage(RUSAGE_SELF, &usage)
                    print("monitor \(step*16) MiB · \(monitor.rows.count) retained · \(monitor.bytes) bytes · peak \(usage.ru_maxrss)")
                }
                try writer.close()
                try Data("WARN rotated\n".utf8).write(to: url, options: .atomic)
                check(wait { monitor.rows.count == 1 }, "follow reset after load")
            }
            monitor.filter.stringValue = "warn"
            monitor.rebuild()
            check(wait { monitor.rows.count == 1 }, "monitor case insensitive")
            monitor.sensitive.state = .on
            monitor.rebuild()
            monitor.accept(LogChunk(from: 2, total: 3, rows: [.init(number: 2, text: "warn 2"), .init(number: 3, text: "INFO")]), live: true)
            check(wait { monitor.rows.map(\.number) == [2] }, "case sensitive filter includes incoming rows")
            monitor.regex.state = .on
            monitor.filter.stringValue = "WARN|INFO"
            monitor.invert.state = .on
            monitor.rebuild()
            check(wait { monitor.rows.map(\.number) == [2] }, "regex exclude retained and incoming")
            monitor.filter.stringValue = "["
            monitor.rebuild()
            check(monitor.monitoring && monitor.rows.count == 1, "invalid filter keeps monitor active")
            monitor.filter.stringValue = ""
            monitor.rebuild()
            check(monitor.rows.count == 3 && monitor.rows.last?.text == "INFO", "clear filter without disk reread")
            check(monitor.rowField.isHiddenOrHasHiddenAncestor && monitor.limitButton.title.contains("16 MiB"), "collapsed retention summary")
            monitor.limitButton.performClick(nil)
            check(!monitor.rowField.isHiddenOrHasHiddenAncestor, "edit retention limits")
            monitor.autoScroll.performClick(nil)
            let batch = (2...50_005).map { LogChunk.Row(number: $0, text: "row") }
            monitor.accept(LogChunk(from: 2, total: 50_005, rows: batch), live: true)
            check(monitor.rows.count == 50_000 && monitor.rows.first?.number == 6 && monitor.evicted == 5 &&
                  monitor.autoScroll.state == .off, "rolling row limit and scroll pause")
            check(monitor.unread == 50_002, "count new rows while paused")
            monitor.latest()
            check(monitor.unread == 0 && monitor.autoScroll.state == .on, "latest resumes auto-scroll")
            let long = String(repeating: "a", count: 128 * 1024)
            monitor.accept(LogChunk(from: 1, total: 132, rows: (1...132).map { .init(number: $0, text: long) }), live: true)
            check(monitor.bytes == 16 * 1024 * 1024 && monitor.rows.count == 128 && monitor.evicted == 4, "byte limit")
            check(monitor.rowField.integerValue == 50_000 && monitor.sizeField.integerValue == 16, "visible defaults")
            monitor.rowField.stringValue = "4"
            monitor.sizeField.stringValue = "1"
            monitor.applyLimits()
            check(monitor.rows.count == 4 && monitor.rows.first?.number == 129, "lower row limit trims immediately")
            monitor.rowField.stringValue = "100"
            monitor.applyLimits()
            monitor.accept(LogChunk(from: 133, total: 155, rows: (133...155).map { .init(number: $0, text: long) }), live: true)
            check(monitor.rows.count == 8 && monitor.bytes == 1048576, "edited byte limit enforced")
            monitor.sizeField.stringValue = "-1"
            monitor.applyLimits()
            check(monitor.sizeField.integerValue == 1, "reject invalid limit")
            monitor.resetLimits()
            check(monitor.rowField.integerValue == 50000 && monitor.sizeField.integerValue == 16, "reset limits")
            monitor.clearRows()
            check(monitor.rows.isEmpty && monitor.monitoring && monitor.bytes == 0, "clear leaves monitor running")
            var reader = LogReader(filter: try LineFilter("", regex: false, invert: false))
            reader.live = true
            let block = Data(repeating: 65, count: 524288)
            for _ in 0..<5 { _ = reader.append(block, reset: false) }
            check(reader.append(Data("\nnext\n".utf8), reset: false).rows.map(\.text).last == "next", "bounded unterminated line")
            c.toggleLogMonitor(nil)
            check(c.activeLogMonitor == nil, "uncheck stops and closes")
            let help = app.mainMenu?.items.last?.submenu
            var external: [URL] = []
            c.openExternalLink = { external.append($0) }
            for item in help?.items ?? [] where item.action == #selector(MainWindowController.openProjectPage(_:)) {
                c.openProjectPage(item)
            }
            check(external.count == 4 && external.allSatisfy { $0.host == "github.com" } &&
                  external.filter { $0.path.hasSuffix("/issues/new") }.count == 2 &&
                  !external.contains { $0.absoluteString.contains("local.log") }, "GitHub issue forms omit local data")
            let samples = help?.item(withTitle: "Try Sample Files")?.submenu?.items ?? []
            for item in samples { c.openSample(item) }
            check(samples.count == 4 && c.activeDocument.syntax.name == "Markdown" && c.activeDocument.url == nil,
                  "offline scratch samples")
            let draft = add("project alpha\nunique-context-1234")
            c.runTool(.drafts)
            c.overlayDidChangeQuery("unique-context-1234")
            check(wait { c.overlayItems.count == 1 && c.overlayItems.first?.payload as? Document === draft }, "search draft body")
            c.overlayDidCancel()
            let name = try c.archiveTemporary()
            try c.archives.rename(name, to: "saved note")
            try c.reopenArchive("saved note")
            check(c.activeDocument !== draft && text(c.activeDocument) == text(draft) && c.activeDocument.isDirty, "restore independent archived tab")
            try c.archives.remove("saved note")
            check(try c.archives.items().isEmpty, "history deletion")
            check((try? c.workspaces.file("../outside")) == nil, "safe workspace name")
            try c.saveWorkspace(as: "Alpha")
            try c.saveWorkspace(as: "Beta")
            _ = add("Beta changes")
            try c.switchWorkspace(to: "Alpha")
            check(c.workspaceName == "Alpha" && text(c.activeDocument) == text(draft), "restore workspace")
            try c.switchWorkspace(to: "Beta")
            check(text(c.activeDocument) == "Beta changes" && c.workspaceName == "Beta", "automatic outgoing save")
            let broken = try c.workspaces.file("bad")
            try Data("{".utf8).write(to: broken)
            do { try c.switchWorkspace(to: "bad"); check(false, "reject broken workspace") } catch {}
            check(text(c.activeDocument) == "Beta changes", "failed switch preserves current buffer")
            try c.saveSession()
            check(try EditorSession.read(from: dir.appendingPathComponent("session.json")).workspace == "Beta", "workspace persisted")
            check(c.dataWindows.isEmpty, "closed tool windows released")
        } catch { print("tools FAIL", error); return 1 }
        print("tools", checks, "checks,", failures, "failures")
        return failures == 0 ? 0 : 1
    }
}
