import AppKit

enum PluginV2Test {
    static func run() -> Int32 {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.mainMenu = MainMenu.build(appName: "LightningText")
        SyntaxRegistry.register(DefaultSyntaxes.all)
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: temp) }
        let root = temp.appendingPathComponent("plugins")
        let lib = PluginLibrary(directory: root)
        PluginLibrary.shared = lib
        let controller = MainWindowController(pasteboard: .withUniqueName())
        controller.showWindow(nil)
        var failures = 0, checks = 0
        func check(_ value: Bool, _ name: String) {
            checks += 1
            if !value { failures += 1; print("V2 FAIL", name); fflush(stdout) }
        }
        func wait(_ condition: () -> Bool) -> Bool {
            let deadline = Date().addingTimeInterval(6)
            while !condition() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
            return condition()
        }
        func capture(_ panel: NSWindow?, _ suffix: String) {
            if let panel, let path = ProcessInfo.processInfo.environment["LT_PLUGIN_PREVIEW"] {
                panel.orderFront(nil)
                RunLoop.main.run(until: Date().addingTimeInterval(0.2))
                Preview.snapshot(window: panel, to: path, suffix: suffix)
            }
        }
        func process(_ program: String, _ args: [String], at url: URL) throws {
            let child = Process()
            child.executableURL = URL(fileURLWithPath: program)
            child.currentDirectoryURL = url
            child.arguments = args
            try child.run()
            child.waitUntilExit()
            guard child.terminationStatus == 0 else { throw PluginError.archive }
        }
        do {
            let id = "org.example.dashboard"
            let fixture = temp.appendingPathComponent("fixture")
            try fm.createDirectory(at: fixture, withIntermediateDirectories: true)
            let manifest = #"""
            {
              "apiVersion":2, "kind":"tool", "id":"org.example.dashboard", "version":"1.0.0",
              "entry":"index.html", "name":{"en":"Dashboard","zh-Hans":"数据看板"},
              "permissions":["network","commands","aihub.compose"],
              "commands":[
                {"id":"count","name":"Count lines","executable":"wc","arguments":["-l"]},
                {"id":"first","name":"First lines","executable":"head","arguments":["-n","${lines}"],
                 "parameters":{"lines":{"type":"integer","min":1,"max":10}}},
                {"id":"status","name":"Project changes","executable":"git","arguments":["status","--short"],"workingDirectory":"workspace"},
                {"id":"blocked","name":"Unsupported","executable":"sh","arguments":[]},
                {"executable":"git","description":"Read commit history"},
                {"executable":"printf"},
                {"executable":"sleep"},
                {"executable":"bash"},
                {"executable":"example-tool-not-installed"}
              ],
              "settings":[
                {"key":"title","type":"string","label":"Report title","required":true},
                {"key":"count","type":"integer","min":1,"max":50,"default":10},
                {"key":"mode","type":"enum","options":["first","last"],"default":"last","required":true},
                {"key":"details","type":"boolean","default":false,"required":true},
                {"key":"scale","type":"number","default":1.5}
              ]
            }
            """#
            let js = #"""
            LT.register({open({settings,environment,tabId}){
              window.events = []
              window.updates = []
              LT.on('languageChanged', (now, old) => updates.push([old,now,LT.theme.name].join('/')))
              window.stopTheme = LT.on('themeChanged', (now, old) =>
                updates.push([old.name,now.name,now.dark,LT.locale,Object.isFrozen(now.colors)].join('/')))
              window.firstProject = environment.project
              LT.on('projectChanged', (value, old) => events.push('project:' + old?.name + ':' + value?.name))
              window.initial = [settings.title,settings.count,settings.mode,settings.details,settings.scale,
                 environment.tabs.length,environment.activeTab.id === tabId].join('/')
              for(const name of ['settingsChanged','tabsChanged','activeTabChanged','activeTabTitleChanged'])
                LT.on(name, (value, previous) => events.push(name + ':' + (value.title || value.length || '')))
              window.stopListening = LT.on('activeTabTitleChanged', () => window.changes = (window.changes||0)+1)
            }})
            """#
            func package(_ definition: String) throws -> PluginLibrary.Package {
                try Data(definition.utf8).write(to: fixture.appendingPathComponent("manifest.json"))
                try Data(#"<script src="app.js"></script>"#.utf8).write(to: fixture.appendingPathComponent("index.html"))
                try Data(js.utf8).write(to: fixture.appendingPathComponent("app.js"))
                let zip = fixture.appendingPathComponent("plugin.zip")
                try? fm.removeItem(at: zip)
                try process("/usr/bin/zip", ["-q","plugin.zip","manifest.json","index.html","app.js"], at: fixture)
                return try PluginLibrary.Package(url: zip)
            }
            let bundle = try package(manifest)
            let plugin = InstalledPlugin(manifest: bundle.manifest)
            check(!plugin.configured && plugin.manifest.needsApproval, "required field gates launch")
            for bad in [manifest.replacingOccurrences(of: #""apiVersion":2"#, with: #""apiVersion":1"#),
                        manifest.replacingOccurrences(of: #""default":10"#, with: #""default":-1"#),
                        manifest.replacingOccurrences(of: #""printf""#, with: #""/usr/bin/printf""#),
                        manifest.replacingOccurrences(of: #""printf""#, with: #""printf","arguments":[]"#),
                        manifest.replacingOccurrences(of: #""printf""#, with: #""status""#),
                        manifest.replacingOccurrences(of: #""network""#, with: #""filesystem""#),
                        manifest.replacingOccurrences(of: #""key":"count""#, with: #""key":"title""#)] {
                check((try? package(bad)) == nil, "invalid declaration refused")
            }
            var required = InstalledPlugin(manifest: try package(manifest.replacingOccurrences(
                of: #""executable":"printf""#, with: #""executable":"printf","required":true"#)).manifest)
            let form = PluginOptionsPanel(plugin: plugin, installing: true)
            check(form.boxes["aihub.compose"]?.state == .off, "AI draft permission is opt-in")
            check(form.boxes.count == 11 && form.grants.isEmpty && form.boxes["command:blocked"]?.isEnabled == false, "permissions default off")
            check(form.boxes["cli:bash"]?.isEnabled == false && form.boxes["cli:example-tool-not-installed"]?.isEnabled == false,
                  "unavailable programs disabled")
            capture(form, "-approval")
            if let bottom = form.controls["scale"] {
                form.contentView?.layoutSubtreeIfNeeded()
                bottom.scrollToVisible(bottom.bounds)
                capture(form, "-fields")
                check(!bottom.visibleRect.isEmpty, "scroll to last field")
            }
            form.orderOut(nil)
            form.controls["title"]?.stringValue = "    "
            check(!form.validateFields(), "required whitespace refused")
            form.controls["title"]?.stringValue = "Alpha"
            form.controls["count"]?.stringValue = "1.5"
            check(!form.validateFields(), "integer rejects fractions")
            form.controls["count"]?.stringValue = "12"
            check(form.validateFields() && form.values["mode"] == nil, "typed form")
            let values = form.values
            var httpOnly = bundle.manifest
            httpOnly.commands = nil
            httpOnly.permissions = ["network"]
            let networkPanel = PluginOptionsPanel(plugin: InstalledPlugin(manifest: httpOnly), installing: true)
            check(networkPanel.boxes.count == 1 && networkPanel.boxes["network"] != nil, "one global HTTP toggle")
            var cliOnly = bundle.manifest
            cliOnly.commands = cliOnly.tools.filter { $0.isHostCLI && ["git","printf","sleep"].contains($0.executable) }
            cliOnly.permissions = ["commands"]
            cliOnly.settings = nil
            let approval = PluginOptionsPanel(plugin: InstalledPlugin(manifest: cliOnly), installing: true)
            check(approval.grants.isEmpty && approval.boxes.count == 3, "one unchecked grant per program")
            let sample = temp.appendingPathComponent("printf")
            try fm.createSymbolicLink(at: sample, withDestinationURL: URL(fileURLWithPath: "/usr/bin/printf"))
            let executables = ["printf": sample.path, "git": "/usr/bin/git", "sleep": "/bin/sleep"]
            for (name, path) in executables {
                approval.showProgram(name, CLIProgram(name: name, url: URL(fileURLWithPath: path)))
                approval.boxes["cli:" + name]?.state = .on
            }
            capture(approval, "-trusted")
            let timeout = Timer(timeInterval: 5, repeats: false) { _ in NSApp.stopModal(withCode: .cancel) }
            RunLoop.main.add(timeout, forMode: .modalPanel)
            let click = Timer(timeInterval: 0.1, repeats: false) { _ in
                let install = approval.contentView?.subviews.compactMap { $0 as? NSButton }
                    .first { $0.action == #selector(PluginOptionsPanel.submit) }
                install?.performClick(nil)
            }
            RunLoop.main.add(click, forMode: .modalPanel)
            let submitted = approval.review()
            timeout.invalidate()
            check(submitted && approval.cliApprovals.count == 3, "modal approval binds selected programs")
            required.values = values
            check(!required.configured, "required program gates launch")
            required.grants = approval.grants
            required.cliApprovals = approval.cliApprovals
            check(required.configured, "selected program satisfies requirement")
            let freshDir = temp.appendingPathComponent("alternate")
            let isolated = PluginLibrary(directory: freshDir)
            try isolated.install(bundle, grants: approval.grants.union(["network"]), values: values, cliApprovals: approval.cliApprovals)
            check(PluginLibrary(directory: freshDir).enabled(id)?.cliApprovals == approval.cliApprovals, "persist bindings")
            let update = try package(manifest.replacingOccurrences(of: "1.0.0", with: "1.0.1"))
            try isolated.install(update)
            check(isolated.enabled(id)?.cliApprovals == nil && isolated.enabled(id)?.networkAllowed == false && isolated.enabled(id)?.effectiveValues == values.merging(
                ["details":.flag(false), "mode":.text("last"), "scale":.number(1.5)]) { current, _ in current },
                "updates retain compatible settings but not approvals")
            try isolated.uninstall(id)
            check(PluginLibrary(directory: freshDir).enabled(id) == nil, "uninstall user package")
            check((try? lib.install(bundle, grants: ["command:blocked"], values: values)) == nil, "blocked commands cannot be granted")
            check((try? lib.install(bundle, grants: ["cli:git"], values: values)) == nil, "grant requires a binding")
            check(controller.pluginEnvironment().json["project"] is NSNull, "no folder is null")
            try lib.install(bundle, values: values)
            let folder = temp.appendingPathComponent("work")
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try process("/usr/bin/git", ["init","-q"], at: folder)
            let note = folder.appendingPathComponent("note.txt")
            try Data("abc".utf8).write(to: note)
            controller.open(urls: [note])
            controller.newPlugin(id)
            guard let web = controller.activeWebEditor, wait({ web.ready }) else { print("V2 FAIL load"); return 1 }
            func eval(_ script: String) -> String {
                var result: String?
                let block: @convention(block) (AnyObject?, NSError?) -> Void = { value, error in
                    result = (value as? String) ?? error?.localizedDescription ?? "nil"
                }
                guard let view = web.webView else { return "evicted" }
                _ = view.perform(NSSelectorFromString("evaluateJavaScript:completionHandler:"), with: script, with: block)
                _ = wait { result != nil }
                return result ?? "timeout"
            }
            func promise(_ expression: String) -> String {
                _ = eval("window.answer=null; (\(expression)).then(v=>window.answer=String(v),e=>window.answer=String(e.message));'started'")
                var answer = ""
                _ = wait { answer = eval("window.answer ?? 'waiting'"); return answer != "waiting" }
                return answer
            }
            check(eval("firstProject.name") == "work" && eval("firstProject.path") == folder.path &&
                  eval("String(Object.isFrozen(LT.environment.project))") == "true", "project on open")
            let logFile = lib.logs.file(for: plugin)
            check(logFile.path == temp.appendingPathComponent("logs/plugins/" + id + "/plugin.log").path &&
                  !fm.fileExists(atPath: temp.appendingPathComponent("logs").path), "no log directory before first message")
            let messages = promise(#"Promise.all([LT.log.debug('调试\n一行', {items:[1,true]}), LT.log.info('ready'), LT.log.warn('slow'), LT.log.error('bad')]).then(a=>a.every(Boolean))"#)
            check(messages == "true", "logging from the WebView before granting HTTP and CLI")
            let entries = try String(contentsOf: logFile, encoding: .utf8).split(separator: "\n").map {
                try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] ?? [:]
            }
            check(entries.compactMap { $0["level"] as? String } == ["debug","info","warn","error"] &&
                  entries[0]["message"] as? String == "调试\n一行" && entries[0]["version"] as? String == "1.0.0" &&
                  entries[0]["time"] is String && (entries[0]["context"] as? [String: Any])?["items"] is [Any],
                  "one JSON line per message and structured context")
            let logBytes = try Data(contentsOf: logFile)
            check(promise("LT.log.debug('界'.repeat(6000))") == "false" &&
                  promise("(()=>{const value={};value.self=value;return LT.log.error('cycle',value)})()") == "false" &&
                  promise("LT.log.info('')") == "false", "oversize, cyclic and empty logs do not throw")
            let afterRejected = try Data(contentsOf: logFile)
            check(afterRejected == logBytes, "invalid messages do not reach disk")
            let interrupted = temp.appendingPathComponent("outside")
            try Data("unchanged".utf8).write(to: interrupted)
            let logDirectory = logFile.deletingLastPathComponent()
            let firstBackup = logDirectory.appendingPathComponent("plugin.1.log")
            let secondBackup = logDirectory.appendingPathComponent("plugin.2.log")
            for i in 1...3 {
                let fill = Data(repeating: UInt8(i), count: PluginLogs.fileLimit - 1)
                try fill.write(to: logFile)
                check(promise("LT.log.info('rotation \(i)')") == "true", "rotation accepts triggering entry")
                let previous = try Data(contentsOf: firstBackup)
                check(previous == fill, "rotation preserves previous file")
            }
            let oldest = try Data(contentsOf: secondBackup)
            let logNames = try fm.contentsOfDirectory(atPath: logDirectory.path)
            check(oldest.first == 2 && logNames.count == 3, "rotation keeps two backups")
            let current = try String(contentsOf: logFile, encoding: .utf8)
            check(current.contains("rotation 3") && current.utf8.count < PluginLogs.lineLimit, "current log starts with unsplit entry")
            try fm.removeItem(at: logFile)
            try fm.createSymbolicLink(at: logFile, withDestinationURL: interrupted)
            check(promise("LT.log.warn('blocked')") == "false", "log file symlink refused")
            let safe = try Data(contentsOf: interrupted)
            check(safe == Data("unchanged".utf8), "symlink target is untouched")
            try fm.removeItem(at: logFile)
            guard let map = lib.enabled(PluginLibrary.mapID) else { print("V2 FAIL missing map"); return 1 }
            var separate: Bool?
            let testMessage = ["message":"separate", "level":"info", "context":"", "path":interrupted.path, "plugin": id]
            lib.logs.record(testMessage, from: map) { separate = $0 }
            check(wait { separate != nil } && separate == true && fm.fileExists(atPath: lib.logs.file(for: map).path) &&
                  !fm.fileExists(atPath: logFile.path), "host selects per-plugin path and identity")
            let limited = PluginLogs(root: temp.appendingPathComponent("rate"))
            var results: [Bool] = []
            for _ in 1...105 { limited.record(testMessage, from: plugin) { results.append($0) } }
            check(wait { results.count == 105 } && results.filter({ $0 }).count == 100, "bounded log rate")
            let initial = eval("initial")
            check(initial == "Alpha/12/last/false/1.5/2/true", "open settings and environment: " + initial)
            check(eval("LT.locale + '/' + LT.theme.name + '/' + updates.length") == "en/Monokai/0", "initial interface")
            let initialSettings = SettingsStore.shared.settings
            SettingsStore.shared.mutate { $0.language = "zh-Hans"; $0.colorScheme = "Light" }
            SettingsStore.shared.mutate { $0.lineNumbers.toggle() }
            SettingsStore.shared.mutate {
                $0.customThemes["Paper"] = CustomTheme(base: "Light", colors: ["background":"#fafafa"])
                $0.colorScheme = "Paper"
            }
            check(wait { eval("updates.join(',')") == "en/zh-Hans/Light,Monokai/Light/false/zh-Hans/true,Light/Paper/false/zh-Hans/true" },
                  "atomic interface events including a same-base theme, without unrelated updates")
            _ = eval("stopTheme()")
            SettingsStore.shared.mutate { $0 = initialSettings }
            check(wait { eval("updates.length + '/' + LT.locale + '/' + LT.theme.name") == "4/en/Monokai" },
                  "unsubscribed listener and current interface")
            check(eval("typeof LT.ai") == "undefined" &&
                  promise("window.webkit.messageHandlers.pluginAPI.postMessage({op:'ai',action:'state',options:{}})").contains("PERMISSION_DENIED"),
                  "ZIP cannot access AI conversations or harnesses")
            let browser = PluginWebLink.openInBrowser
            var opened = [URL]()
            PluginWebLink.openInBrowser = { url, done in opened.append(url); done(url.scheme == "https") }
            defer { PluginWebLink.openInBrowser = browser }
            for value in ["'file:///tmp/a'", "'javascript:alert(1)'", "'https://name:pass@example.org'",
                          "'https://example.org/'+'界'.repeat(3000)", "'https://bad host/'", "null", "42"] {
                check(promise("LT.openWebLink(\(value))").contains("PERMISSION_DENIED"), "reject unsafe web link \(value)")
            }
            func review(_ url: String, _ allow: Bool, _ expected: String) {
                _ = eval("window.linkResult=''; LT.openWebLink('\(url)').then(r=>window.linkResult=String(r.opened),e=>window.linkResult=e.message);'started'")
                guard wait({ controller.window?.attachedSheet != nil }), let sheet = controller.window?.attachedSheet
                else { check(false, "missing external link review"); return }
                controller.window?.endSheet(sheet, returnCode: allow ? .alertFirstButtonReturn : .alertSecondButtonReturn)
                check(wait { eval("window.linkResult") == expected && controller.window?.attachedSheet == nil },
                      "external link result \(expected)")
            }
            let destination = "https://example.org/path?x=a%20b#start"
            review(destination, false, "CANCELLED")
            check(opened.isEmpty, "cancelled links stay local")
            review(destination, true, "true")
            check(opened.map(\.absoluteString) == [destination] && eval("location.protocol") == "slplugin:",
                  "ZIP opens only the confirmed destination without HTTP permission or navigation")
            review("http://example.org/", true, "OPEN_FAILED")
            let compose = "LT.aiHub.compose({title:'Report',text:'draft'})"
            check(eval("String(Object.isFrozen(LT.aiHub))") == "true" &&
                  promise(compose).contains("PERMISSION_DENIED"), "AI draft requires explicit consent")
            try lib.update(id) { $0.grants = ["aihub.compose"] }
            check(PluginLibrary(directory: root).enabled(id)?.aiComposeAllowed == true, "draft grant persisted")
            let malformed = ["{}", "{text:1}", "{text:'  '}", "{text:'x',title:1}",
                             "{text:'x',title:'a\\nb'}", "{text:'x',sessionId:'existing'}",
                             "{text:'x',send:true}", "{text:'x',mode:'full-access'}",
                             "{text:'x',host:'remote'}", "{text:'x',cwd:'../x'}", "{text:'x',cwd:'/tmp/../x'}",
                             "{text:'x',cwd:'//example.org'}", "{text:'x',model:5}", "{text:'x',model:'\\n'}",
                             "{text:'x',harness:'codex --foo'}", "{text:'x',harness:null}"]
            for value in malformed {
                check(promise("LT.aiHub.compose(\(value))").contains("INVALID_REQUEST"), "reject untrusted draft fields " + value)
            }
            for field in ["model:'字'.repeat(86)", "harness:'a'.repeat(65)", "cwd:'/'+'x'.repeat(1024)"] {
                check(promise("LT.aiHub.compose({text:'x',\(field)})").contains("REQUEST_TOO_LARGE"), "draft option bounds")
            }
            check(promise("LT.aiHub.compose({title:'字'.repeat(171),text:'x'})").contains("REQUEST_TOO_LARGE") &&
                  promise("LT.aiHub.compose({text:'字'.repeat(174763)})").contains("REQUEST_TOO_LARGE"), "UTF-8 draft bounds")
            check(promise("window.webkit.messageHandlers.pluginAPI.postMessage({op:'ai',action:'send',options:{}})").contains("PERMISSION_DENIED"),
                  "draft grant does not grant private bridge access")
            try lib.update(PluginLibrary.aiID) { $0.enabled = false }
            check(promise(compose).contains("AI_HUB_UNAVAILABLE") && controller.aiPending == nil &&
                  controller.activeWebEditor === web, "do not enable a disabled hub")
            try lib.update(PluginLibrary.aiID) { $0.enabled = true }
            controller.aiPending = ["text":"older"]
            check(promise(compose).contains("AI_BUSY") && controller.aiPending?["text"] as? String == "older",
                  "preserve a pending request")
            controller.aiPending = nil
            try lib.update(id) { $0.grants = [] }
            check(promise(compose).contains("PERMISSION_DENIED"), "draft access revoked immediately")
            let wc = #"LT.commands.run('count',{}, {stdin:'a\nb\n'}).then(v=>v.stdout.trim())"#
            check(promise(wc).contains("PERMISSION_DENIED"), "CLI requires consent")
            check(promise("LT.http.get('http://localhost:1')").contains("PERMISSION_DENIED"), "HTTP requires consent")
            check(promise("window.webkit.messageHandlers.pluginAPI.postMessage({op:'postman',action:'load'})").contains("PERMISSION_DENIED"),
                  "ZIP cannot read the built-in HTTP client's saved requests")
            check(promise("window.webkit.messageHandlers.pluginAPI.postMessage({op:'copyResult',text:'test'})").contains("PERMISSION_DENIED"),
                  "ZIP cannot use the built-in converter clipboard operation")
            let grants: Set<String> = ["network","command:count","command:first","command:status"]
            try lib.update(id) { $0.grants = grants; $0.values?["title"] = .text("Beta") }
            check(wait { eval("LT.settings.title") == "Beta" && eval("events.join(',')").contains("settingsChanged:Beta") },
                  "live settings")
            let restored = PluginLibrary(directory: root).enabled(id)
            check(restored?.grants == grants && restored?.effectiveValues["title"] == .text("Beta"), "durable decisions")
            let lines = promise(wc)
            check(lines == "2", "sandboxed stdin: " + lines)
            let first = promise(#"LT.commands.run('first',{lines:1},{stdin:'one\ntwo\n'}).then(v=>v.stdout.trim())"#)
            check(first == "one", "declared CLI parameter: " + first)
            check(promise("LT.commands.run('first',{lines:12})").contains("INVALID_PARAMETER"), "range")
            check(promise("LT.commands.run('count',{extra:1})").contains("INVALID_PARAMETER"), "extra parameter")
            check(promise("LT.commands.run('blocked')").contains("PERMISSION_DENIED"), "runtime block")
            let git = promise("LT.commands.run('status').then(v=>v.stdout+v.stderr)")
            check(git.contains("note.txt"), "project Git: " + git.prefix(120))
            let history = "LT.commands.run('git',['log','-1','--format=%s']).then(v=>v.stdout.trim())"
            check(promise(history).contains("PERMISSION_DENIED"), "fixed action does not grant program access")
            try process("/usr/bin/git", ["-c","user.name=Test","-c","user.email=test@example.com","-c","commit.gpgSign=false",
                                        "-c","core.hooksPath=/dev/null","commit","-q","--allow-empty","-m","History 测试"], at: folder)
            try lib.update(id) { $0.grants = approval.grants; $0.cliApprovals = approval.cliApprovals }
            check(promise(history) == "History 测试", "trusted Git runs in the open folder")
            check(promise("LT.http.get('http://localhost:1')").contains("PERMISSION_DENIED"), "HTTP remains separate")
            let literal = promise("LT.commands.run('printf',['%s','literal $HOME * 你好']).then(v=>v.stdout || v.stderr || v.exitCode)")
            check(literal == "literal $HOME * 你好", "argv passed literally: " + literal)
            check(promise("LT.commands.run('printf',[2])").contains("INVALID_PARAMETER") &&
                  promise(#"LT.commands.run('printf',['bad\0arg'])"#).contains("INVALID_PARAMETER"), "invalid argv")
            check(promise("LT.commands.run('bash',[])").contains("PERMISSION_DENIED"), "blocked host program")
            try fm.removeItem(at: sample)
            try fm.createSymbolicLink(at: sample, withDestinationURL: URL(fileURLWithPath: "/usr/bin/true"))
            check(promise("LT.commands.run('printf',['hi'])").contains("CLI_CHANGED"), "replaced executable rejected")
            let review = PluginOptionsPanel(plugin: lib.enabled(id)!)
            check(!review.grants.contains("cli:printf") && review.grants.contains("cli:git"), "replacement requires opt-in")
            _ = eval("window.stopped='';LT.commands.run('sleep',['4']).catch(e=>window.stopped=e.message);'sent'")
            RunLoop.main.run(until: Date().addingTimeInterval(0.12))
            try lib.update(id) { $0.grants = grants; $0.cliApprovals = nil }
            check(wait { eval("window.stopped").contains("CANCELLED") } && promise(history).contains("PERMISSION_DENIED"),
                  "revocation cancels running host program and denies subsequent requests")
            check(promise("LT.http.get('file:///tmp/')").contains("INVALID_REQUEST"), "protocol boundary")

            let server = Process(), pipe = Pipe()
            server.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            server.arguments = ["-u", "-c", #"""
            from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
            import json, time
            class Handler(BaseHTTPRequestHandler):
                def do_GET(self):
                    if self.path == '/slow': time.sleep(2)
                    if self.path == '/redirect':
                        self.send_response(302)
                        self.send_header('Location','/test')
                        self.end_headers()
                        return
                    self.send_response(200)
                    self.end_headers()
                    self.wfile.write(json.dumps(dict(path=self.path, value=self.headers.get('X-Test'))).encode())
                def do_POST(self):
                    self.send_response(201)
                    self.end_headers()
                    self.wfile.write(self.rfile.read(int(self.headers.get('Content-Length',0))))
            server = ThreadingHTTPServer(('127.0.0.1',0),Handler)
            print(server.server_port)
            server.serve_forever()
            """#]
            server.standardOutput = pipe
            server.standardError = FileHandle.nullDevice
            try server.run()
            defer { if server.isRunning { server.terminate(); server.waitUntilExit() } }
            let port = String(decoding: pipe.fileHandleForReading.availableData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            guard Int(port) != nil else { print("V2 FAIL fixture"); return 1 }
            let base = "http://127.0.0.1:" + port
            let get = promise("LT.http.get('\(base)/view',{params:{page:2},headers:{'X-Test':'header'}}).then(r=>r.data.path+' '+r.data.value)")
            check(get == "/view?page=2 header", "GET without CORS: " + get)
            let post = promise("LT.http.post('\(base)/api',{title:'你好'}).then(r=>r.status+r.data.title)")
            check(post == "201你好", "POST: " + post)
            check(promise("LT.http.get('\(base)/redirect').then(r=>r.status)") == "302", "no implicit redirect")
            _ = eval("window.cancel='';LT.http.get('\(base)/slow').catch(e=>window.cancel=e.message);'sent'")
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            try lib.update(id) { $0.grants = [] }
            check(wait { eval("window.cancel").contains("CANCELLED") }, "revoke in-flight HTTP")
            check(promise(wc).contains("PERMISSION_DENIED"), "revoke CLI")

            controller.newDocument()
            check(wait { eval("LT.environment.activeTab.title") == controller.activeDocument.tabTitle }, "active tab changed")
            check(promise("LT.openWebLink('https://example.org/hidden')").contains("PERMISSION_DENIED") &&
                  controller.window?.attachedSheet == nil, "inactive plug-in cannot prompt to open a link")
            controller.activeDocument.insertPastedText("复杂标题")
            controller.documentDidChangeText(controller.activeDocument)
            check(wait { eval("events.join(',')").contains("activeTabTitleChanged:复杂标题") }, "live untitled title")
            let prior = eval("stopListening();String(changes)")
            try controller.activeDocument.save(to: folder.appendingPathComponent("renamed.txt"))
            controller.refreshChromeForTesting()
            check(wait { eval("LT.environment.activeTab.title") == "renamed.txt" } && eval("String(changes)") == prior,
                  "save as updates title, unsubscription honored")
            check(!eval("JSON.stringify(LT.environment.tabs)").contains(folder.path) && eval("events.join(',')").contains("tabsChanged:3"),
                  "metadata only")
            controller.closeTab()
            check(wait { eval("String(LT.environment.tabs.length)") == "2" }, "closed tab removed")
            let other = temp.appendingPathComponent("另一个 project", isDirectory: true)
            try fm.createDirectory(at: other, withIntermediateDirectories: true)
            controller.open(urls: [other])
            check(wait { eval("LT.environment.project.path") == other.path &&
                eval("events.join(',')").contains("project:work:另一个 project") }, "switch folder without switching tabs")
            try process("/usr/bin/git", ["init","-q"], at: other)
            try lib.update(id) { plugin in
                plugin.grants = ["cli:git"]
                plugin.cliApprovals = approval.cliApprovals.filter { $0.key == "git" }
            }
            let directory = promise("LT.commands.run('git',['rev-parse','--show-toplevel']).then(v=>v.stdout.trim())")
            check(directory.hasPrefix("/") && URL(fileURLWithPath: directory).resolvingSymlinksInPath().path ==
                  other.resolvingSymlinksInPath().path, "command follows project switch")
            check(promise("LT.commands.run('sleep',['0'])").contains("PERMISSION_DENIED"), "independent program grants")
            let action = #selector(MainWindowController.openPluginProtocol(_:))
            check(app.mainMenu?.items.compactMap(\.submenu).flatMap(\.items).contains(where: { $0.action == action }) == true,
                  "protocol help menu")
            SettingsStore.shared.mutate { $0.language = "en" }
            controller.openPluginProtocol(nil)
            check(controller.preview != nil && controller.activeDocument.url == HelpPage.protocolEnglish.url, "English protocol preview")
            controller.closeTab()
            SettingsStore.shared.mutate { $0.language = "zh-Hans" }
            controller.openPluginProtocol(nil)
            check(controller.preview != nil && controller.activeDocument.url?.lastPathComponent == "Plugin-Protocol.md", "help preview")
            let count = controller.tabs.count
            controller.openPluginProtocol(nil)
            check(controller.preview != nil && controller.tabs.count == count, "reuse protocol tab")
            capture(controller.window, "-protocol")
            controller.tabBarDidTogglePreview()
            controller.tabBar(didSelect: 0)
            controller.openPreferences(nil)
            guard let dialog = controller.settingsWindow, let pages = dialog.controlsForTesting["pages"] as? NSSegmentedControl,
                  let link = dialog.controlsForTesting["plugin.protocol"] as? NSButton else { print("V2 FAIL settings link"); return 1 }
            pages.selectedSegment = 3
            pages.sendAction(pages.action, to: pages.target)
            check(link.attributedTitle.string == "查看插件协议", "localized link")
            capture(dialog.window, "-manager")
            link.performClick(nil)
            check(dialog.window?.isVisible == false && controller.preview != nil &&
                  controller.activeDocument.url?.lastPathComponent == "Plugin-Protocol.md" && controller.tabs.count == count,
                  "settings link reopens protocol in preview")
        } catch { print("V2 FAIL", error); return 1 }
        print("plugin v2 \(checks) checks, \(failures) failures")
        return failures == 0 ? 0 : 1
    }
}
