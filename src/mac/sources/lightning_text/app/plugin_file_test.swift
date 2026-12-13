import AppKit

/// Real packaged WebKit bridge and native file events, with private fixtures.
enum PluginFileTest {
    static func run() -> Int32 {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.mainMenu = MainMenu.build(appName: "LightningText")
        SyntaxRegistry.register(DefaultSyntaxes.all)
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: temp) }
        let library = PluginLibrary(directory: temp.appendingPathComponent("plugins"))
        PluginLibrary.shared = library
        let controller = MainWindowController(pasteboard: .withUniqueName())
        controller.showWindow(nil)
        var checks = 0, failures = 0
        func check(_ value: Bool, _ name: String) {
            checks += 1
            if !value { failures += 1; print("fs FAIL", name); fflush(stdout) }
        }
        func spin(_ duration: Double) { RunLoop.main.run(until: Date().addingTimeInterval(duration)) }
        func wait(_ condition: () -> Bool) -> Bool {
            let deadline = Date().addingTimeInterval(5)
            repeat { if condition() { return true }; spin(0.02) } while Date() < deadline
            return false
        }
        func write(_ value: String, _ url: URL) throws { try Data(value.utf8).write(to: url, options: .atomic) }
        do {
            let project = temp.appendingPathComponent("项目", isDirectory: true)
            let external = temp.appendingPathComponent("another", isDirectory: true)
            let folder = project.appendingPathComponent("data", isDirectory: true)
            let nested = folder.appendingPathComponent("子目录", isDirectory: true)
            let fixture = temp.appendingPathComponent("fixture", isDirectory: true)
            for url in [fixture, nested, external] { try fm.createDirectory(at: url, withIntermediateDirectories: true) }
            let item = folder.appendingPathComponent("a.json")
            let second = nested.appendingPathComponent("b.JSON")
            try write(#"{"value":12}"#, item)
            try write("\u{FEFF}" + #"{"value":30}"#, second)
            try write("正文 🌱", folder.appendingPathComponent("a b.txt"))
            try write("hidden", folder.appendingPathComponent(".hidden"))
            try write("other", external.appendingPathComponent("outside.txt"))
            try Data([0, 127, 128, 255]).write(to: folder.appendingPathComponent("bytes.bin"))
            try fm.createSymbolicLink(at: project.appendingPathComponent("escape"), withDestinationURL: external)
            try fm.createSymbolicLink(at: folder.appendingPathComponent("link"), withDestinationURL: item)
            guard mkfifo(folder.appendingPathComponent("pipe").path, 0o600) == 0 else { throw PluginError.unsafe }
            let id = "org.example.files"
            let definition = """
            {"id":"\(id)","apiVersion":2,"version":"1.0.0","kind":"tool","entry":"index.html",
             "name":{"en":"File chart"},"permissions":["filesystem.read"]}
            """
            try write(definition, fixture.appendingPathComponent("manifest.json"))
            try write(#"<script src="app.js"></script>"#, fixture.appendingPathComponent("index.html"))
            try write("""
                window.changes = []
                LT.register({ async open() {
                  try { await LT.fs.list() } catch (e) { window.onOpen = e.message }
                }})
                """, fixture.appendingPathComponent("app.js"))
            let zip = Process()
            zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
            zip.currentDirectoryURL = fixture
            zip.arguments = ["-q", "plugin.zip", "manifest.json", "index.html", "app.js"]
            try zip.run()
            zip.waitUntilExit()
            let package = try PluginLibrary.Package(url: fixture.appendingPathComponent("plugin.zip"))
            var manifest = package.manifest
            check(manifest.needsApproval && manifest.usesFiles, "read permission requests consent")
            manifest.permissions = ["filesystem.write"]
            check((try? manifest.validate()) == nil, "no write permission")
            manifest.permissions = ["filesystem.read","filesystem.read"]
            check((try? manifest.validate()) == nil, "no duplicate permission")
            manifest.permissions = ["filesystem.read"]
            manifest.apiVersion = 1
            check((try? manifest.validate()) == nil, "v1 cannot opt in")
            let panel = PluginOptionsPanel(plugin: InstalledPlugin(manifest: package.manifest), installing: true)
            check(panel.boxes.count == 1 && panel.grants.isEmpty, "read access defaults off")
            panel.boxes["filesystem.read"]?.state = .on
            check(panel.grants == ["filesystem.read"], "separate file grant")
            try library.install(package)
            controller.newPlugin(id)
            guard let web = controller.activeWebEditor, wait({ web.ready }) else { print("fs FAIL open"); return 1 }
            func eval(_ script: String) -> String {
                guard let view = web.webView else { return "evicted" }
                var result: String?
                let block: @convention(block) (AnyObject?, NSError?) -> Void = { value, error in
                    result = value as? String ?? error?.localizedDescription ?? "nil"
                }
                _ = view.perform(NSSelectorFromString("evaluateJavaScript:completionHandler:"), with: script, with: block)
                _ = wait { result != nil }
                return result ?? "timeout"
            }
            func ask(_ expression: String) -> String {
                _ = eval("window.answer=null; (async()=>{\(expression)})().then(v=>answer=String(v),e=>answer=String(e.message));'ok'")
                var result = ""
                _ = wait { result = eval("window.answer ?? 'waiting'"); return result != "waiting" }
                return result
            }
            func expect(_ js: String, _ expected: String, _ label: String) {
                let actual = ask("return " + js)
                check(actual == expected, label + " got " + String(actual.prefix(120)))
            }
            check(eval("window.onOpen") == "PERMISSION_DENIED", "permission denied during open")
            expect("LT.fs.pickDirectory()", "PERMISSION_DENIED", "no prompt before authorization")
            try library.update(id) { $0.grants = panel.grants }
            check(PluginLibrary(directory: library.directory).enabled(id)?.filesAllowed == true, "grant persisted")
            expect("LT.fs.stat()", "NO_PROJECT", "no fallback to home or tmp")
            _ = eval("""
                window.picked='waiting'
                window.pickerSignal=new AbortController()
                LT.fs.pickDirectory({signal: pickerSignal.signal}).then(()=>picked='success', e=>picked=e.message)
                'started'
                """)
            check(wait { controller.window?.attachedSheet != nil }, "native folder sheet appears")
            _ = eval("pickerSignal.abort();'ok'")
            check(wait { controller.window?.attachedSheet == nil && eval("picked") == "CANCELLED" },
                  "aborting a real picker dismisses the sheet and grants nothing")
            controller.open(urls: [project])
            check(wait { eval("LT.environment.project?.name") == "项目" }, "current folder")
            expect("Object.isFrozen(LT.fs) && !LT.fs.write && !LT.fs.remove", "true", "read-only SDK")
            expect("LT.fs.readText('data/a b.txt')", "正文 🌱", "UTF-8 and spaces")
            expect("(await LT.fs.readJSON('data/子目录/b.JSON')).value", "30", "JSON with BOM")
            expect("LT.fs.readJSON('data/a b.txt')", "INVALID_JSON", "JSON parse error")
            expect("LT.fs.readText('data/bytes.bin')", "INVALID_UTF8", "invalid UTF-8")
            expect("Array.from(await LT.fs.readBytes('data/bytes.bin'))", "0,127,128,255", "typed bytes")
            expect("Array.from(await LT.fs.readBytes('data/bytes.bin',{offset:1,length:2}))", "127,128", "range")
            expect("(await LT.fs.readBytes('data/bytes.bin',{offset:12})).length", "0", "past EOF")
            expect("LT.fs.readText('data/a.json',{offset:2,length:5})", "value", "text byte slice")
            expect("LT.fs.readBytes('data/bytes.bin',{length:-1})", "INVALID_PARAMETER", "invalid length")
            expect("LT.fs.readBytes('data/bytes.bin',{offset:true})", "INVALID_PARAMETER", "boolean offset")
            expect("LT.fs.readText('data')", "NOT_FILE", "directory rejected")
            expect("LT.fs.readText('missing')", "NOT_FOUND", "missing file")
            expect("LT.fs.readBytes('data/pipe')", "NOT_FILE", "FIFO cannot hang reader")
            expect("(await LT.fs.stat()).type", "directory", "root metadata")
            expect("(await LT.fs.stat('data/a.json')).size", "12", "file size")
            expect("(await LT.fs.stat('data/a.json')).modifiedAt > 0", "true", "mtime")
            for path in ["/etc/hosts", "../another/outside.txt", "data/../a", "data//a", "data/./a", "data\\0x"] {
                expect("LT.fs.stat('\(path)')", "INVALID_PARAMETER", "path boundary")
            }
            expect("LT.fs.readText('escape/outside.txt')", "PERMISSION_DENIED", "no intermediate symlink")
            expect("LT.fs.readText('data/link')", "PERMISSION_DENIED", "no final symlink")
            expect("LT.fs.watch('escape',()=>{})", "PERMISSION_DENIED", "no link watches")
            expect("LT.fs.list('.',{root:'fake'})", "PERMISSION_DENIED", "opaque root cannot be forged")
            expect("LT.fs.list('data',{limit:1001})", "INVALID_PARAMETER", "page limit")
            expect("(await LT.fs.list('data')).map(f=>f.name).sort()", "a b.txt,a.json,bytes.bin,子目录", "shallow metadata")
            expect("(await LT.fs.list('data',{includeHidden:true})).some(f=>f.name==='.hidden')", "true", "hidden opt-in")
            let paged = ask("""
                const names = []
                let cursor
                do {
                  const page = await LT.fs.list('data', {recursive:true, extensions:['json'], limit:1, cursor})
                  if (!cursor) window.firstCursor = page.nextCursor
                  for (const file of page) names.push((await LT.fs.readJSON(file.path)).value)
                  cursor = page.nextCursor
                } while(cursor)
                return names.sort().join(',')
                """)
            check(paged == "12,30", "recursive pages and readJSON " + paged)
            expect("LT.fs.list('data',{cursor:firstCursor})", "INVALID_CURSOR", "cursor single use")
            expect("LT.fs.list('data',{signal:AbortSignal.abort()})", "CANCELLED", "already aborted")
            let big = project.appendingPathComponent("large.bin")
            try Data().write(to: big)
            let writer = try FileHandle(forWritingTo: big)
            try writer.truncate(atOffset: 128 * 1024 * 1024)
            try writer.close()
            expect("LT.fs.readBytes('large.bin')", "FILE_TOO_LARGE", "reject large allocation")
            expect("(await LT.fs.readBytes('large.bin',{offset:134217720,length:20})).length", "8", "sparse file tail")
            expect("LT.http.get('http://localhost:1')", "PERMISSION_DENIED", "file access does not grant network")
            expect("LT.commands.run('git')", "PERMISSION_DENIED", "file access does not grant command")

            let many = project.appendingPathComponent("many", isDirectory: true)
            try fm.createDirectory(at: many, withIntermediateDirectories: true)
            for i in 0..<8192 {
                let fd = open(many.appendingPathComponent("record\(i).txt").path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
                guard fd >= 0 else { throw PluginError.unsafe }
                close(fd)
            }
            let timing = ask("""
                const start=performance.now(), names=new Set()
                let cursor, first, pages=0
                do {
                  const rows=await LT.fs.list('many',{limit:500,cursor})
                  if (!pages) first=performance.now()-start
                  if (rows.length>500) throw Error('unbounded')
                  for (const row of rows) names.add(row.path)
                  cursor=rows.nextCursor
                  pages++
                } while(cursor)
                return [names.size,pages,first,performance.now()-start].join(',')
                """)
            check(timing.hasPrefix("8192,17,"), "bounded traversal " + timing)
            print("files,pages,first_ms,total_ms", timing)
            expect("(await LT.fs.list('many',{extensions:['none']})).nextCursor !== null", "true", "sparse filter work limit")
            expect("LT.fs.list('many',{limit:0})", "INVALID_PARAMETER", "zero page size")
            let cancellation = ask("""
                const c=new AbortController()
                const result=LT.fs.list('many',{limit:1000,signal:c.signal})
                c.abort()
                return await result
                """)
            check(cancellation == "CANCELLED", "cancel in-flight scan " + String(cancellation.prefix(50)))
            let start = ask("window.w=await LT.fs.watch('data', e=>changes.push(e));return typeof w")
            check(start == "string", "watch directory " + start)
            spin(0.25)
            try write("new", nested.appendingPathComponent("added.txt"))
            check(wait { eval("String(changes.some(e=>e.path==='data/子目录/added.txt'))") == "true" }, "nested event " + eval("JSON.stringify(changes)"))
            try fm.removeItem(at: second)
            check(wait { eval("String(changes.some(e=>e.path==='data/子目录/b.JSON' && e.type==='removed'))") == "true" }, "removed")
            expect("LT.fs.unwatch(w)", "true", "unwatch")
            expect("LT.fs.unwatch(w)", "false", "unwatch idempotent")
            _ = ask("changes.length=0;window.w=await LT.fs.watch('data/a.json',e=>changes.push(e));return w")
            try write("other", folder.appendingPathComponent("sibling"))
            spin(0.45)
            check(eval("String(changes.length)") == "0", "file watch filters siblings")
            try write("updated", item)
            check(wait { eval("String(changes.some(e=>e.path==='data/a.json'))") == "true" }, "atomic replacement")
            guard let home = controller.tabs.firstIndex(where: { $0.webEditor === web }) else { return 1 }
            _ = eval("changes.length=0;'ok'")
            controller.newDocument()
            try write("background", item)
            spin(0.5)
            check(eval("String(changes.length)") == "0", "no hidden watch delivery")
            controller.selectTab(at: home)
            check(wait { eval("String(changes.some(e=>e.type==='rescan'))") == "true" }, "resume rescan")
            _ = eval("changes.length=0;'ok'")
            try write("visible", item)
            check(wait { eval("String(changes.some(e=>e.path==='data/a.json'))") == "true" }, "rearmed watcher")
            let again = ask("for(let i=0;i<12;i++){const k=await LT.fs.watch('data',()=>{});await LT.fs.unwatch(k)};return true")
            check(again == "true", "watch slots released on unwatch")
            try library.update(id) { $0.grants = [] }
            expect("LT.fs.list()", "PERMISSION_DENIED", "immediate revoke")
            _ = eval("changes.length=0;'ok'")
            try write("revoked", item)
            spin(0.45)
            check(eval("String(changes.length)") == "0", "no events after revocation")
            try library.update(id) { $0.grants = panel.grants }
            _ = ask("window.previous=(await LT.fs.list('data',{limit:1})).nextCursor;window.w=await LT.fs.watch('data', e=>changes.push(e));return w")
            controller.open(urls: [external])
            check(wait { eval("LT.environment.project?.name") == "another" }, "switch project")
            expect("LT.fs.list('data',{cursor:previous})", "INVALID_CURSOR", "old project cursor invalidated")
            expect("LT.fs.readText('outside.txt')", "other", "new project scope")
            expect("LT.fs.readText('data/a.json')", "NOT_FOUND", "old project unavailable")
            expect("LT.fs.unwatch(w)", "false", "old project subscription removed")
            check(try String(contentsOf: item) == "revoked", "source untouched")
            try testSelection(project, external, check, wait)
        } catch { print("fs FAIL", error); return 1 }
        print("plugin files \(checks) checks, \(failures) failures")
        return failures == 0 ? 0 : 1
    }

    // Supply the same native URL that a successful NSOpenPanel would return.
    private static func testSelection(_ project: URL, _ external: URL, _ check: (Bool, String) -> Void,
                                      _ wait: (() -> Bool) -> Bool) throws {
        let session = PluginFiles(project: project, active: true) { _, _ in }
        defer { session.invalidate() }
        func invoke(_ args: [String: Any], _ selected: URL? = nil) -> (Any?, String?) {
            var result: (Any?, String?)?
            session.perform(args, selected: selected, cancellation: Progress(totalUnitCount: 1)) { response, error in
                DispatchQueue.main.async { result = (response, error) }
            }
            _ = wait { result != nil }
            return result ?? (nil, "timeout")
        }
        check(invoke(["method":"pickDirectory"]).1 == "CANCELLED", "cancel picker")
        let chosen = invoke(["method":"pickDirectory"], external)
        guard let token = (chosen.0 as? [String: String])?["id"] else { throw PluginError.unsafe }
        check(invoke(["method":"readText","root":token,"path":"outside.txt"]).0 as? String == "other", "picked root")
        check(invoke(["method":"readText","root":token,"path":"../data/a.json"]).1 == "INVALID_PARAMETER", "picked root boundary")
        check(invoke(["method":"write","path":"outside.txt"]).1 == "INVALID_PARAMETER", "untrusted write operation rejected")
        let moved = external.deletingLastPathComponent().appendingPathComponent("moved")
        try FileManager.default.moveItem(at: external, to: moved)
        try FileManager.default.createSymbolicLink(at: external, withDestinationURL: project)
        check(invoke(["method":"readText","root":token,"path":"data/a.json"]).1 == "PERMISSION_DENIED",
              "replacement cannot redirect a picked root")
    }
}
