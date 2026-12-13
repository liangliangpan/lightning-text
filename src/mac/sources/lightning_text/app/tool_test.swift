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
