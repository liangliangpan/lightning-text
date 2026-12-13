import AppKit

enum PostmanTest {
    static func run() -> Int32 {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.mainMenu = MainMenu.build(appName: "LightningText")
        SyntaxRegistry.register(DefaultSyntaxes.all)
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let lib = PluginLibrary(directory: root)
        PluginLibrary.shared = lib
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); try? fm.removeItem(at: root) }
        let controller = MainWindowController(pasteboard: board)
        controller.showWindow(nil)
        let bar = controller.tabBarForPreview, id = PluginLibrary.postmanID
        var checks = 0, failures = 0
        func check(_ ok: Bool, _ label: String) {
            checks += 1
            if !ok { failures += 1; print("postman FAIL", label); fflush(stdout) }
        }
        func spin(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
        func wait(_ condition: () -> Bool) -> Bool {
            let end = Date().addingTimeInterval(6)
            while !condition() && Date() < end { spin(0.025) }
            return condition()
        }
        @discardableResult func js(_ code: String) -> String {
            guard let view = controller.activeWebEditor?.webView else { return "no page" }
            var answer: String?
            let block: @convention(block) (AnyObject?, NSError?) -> Void = { value,error in
                answer = value as? String ?? error?.localizedDescription ?? "nil"
            }
            _ = view.perform(NSSelectorFromString("evaluateJavaScript:completionHandler:"), with: code, with: block)
            _ = wait { answer != nil }
            return answer ?? "timeout"
        }
        func test(_ code: String, _ label: String) {
            let value = js("String(\(code))")
            check(value == "true", label + " · " + value)
        }
        func ready() -> Bool {
            wait { controller.activeWebEditor?.ready == true } && js("String(document.getElementById('method')?.options.length)") == "7"
        }
        func completed() -> Bool { wait { js("String(!busy && !!result)") == "true" } }
        func saved() -> Bool { wait { js("String(!$('dialog').open && !saving)") == "true" } }
        func visible() -> Bool { bar.creationButtons.contains { $0.identifier?.rawValue == id } }
        do {
            guard let plugin = lib.enabled(id) else { print("postman FAIL missing registration"); return 1 }
            check(plugin.isPostman && plugin.manifest.isTool && !plugin.pinned && !visible() && !plugin.networkAllowed,
                  "default enabled, unpinned, no network grant")
            check(NSClassFromString("LTDiagramEditor") == nil, "no WebKit on launch")
            try lib.update(id) { $0.pinned = true }
            check(visible() && PluginLibrary(directory: root).enabled(id)?.pinned == true, "persist pin override")
            try lib.update(id) { $0.pinned = false }
            controller.newPlugin(id)
            controller.newPlugin(id)
            guard ready() else { print("postman FAIL loading",js("document.body.innerText.slice(0,150)")); return 1 }
            check(controller.tabs.count == 2 && !visible() && bar.previewButton == nil, "single tool tab without pinned button")
            test("!document.body.hidden && $('url').clientWidth > 100 && !$('send').disabled","request editor visible")
            js("window.denied='';LT.http.get('http://localhost:1/').catch(e=>denied=e.message);'test'")
            check(wait { js("window.denied") == "PERMISSION_DENIED" }, "permission denied before consent")
            let server = Process(), pipe = Pipe()
            server.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            server.arguments = ["-u", "-c", #"""
            import json,time
            from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
            class Echo(BaseHTTPRequestHandler):
                def do_GET(self):
                    if self.path == '/slow': time.sleep(3)
                    self.send_response(422 if self.path == '/error' else 200)
                    self.send_header('Content-Type','application/json')
                    self.end_headers()
                    body = self.rfile.read(int(self.headers.get('Content-Length',0))).decode()
                    self.wfile.write(json.dumps(dict(path=self.path, body=body, items=[dict(id=7)],
                        auth=self.headers.get('Authorization'),custom=self.headers.get('X-Client'),
                        markup='<img src=x onerror=alert(1)>')).encode())
                do_POST = do_PUT = do_PATCH = do_OPTIONS = do_DELETE = do_GET
            server = ThreadingHTTPServer(('127.0.0.1',0), Echo)
            print(server.server_port)
            server.serve_forever()
            """#]
            server.standardOutput = pipe
            server.standardError = FileHandle.nullDevice
            try server.run()
            defer { if server.isRunning { server.terminate(); server.waitUntilExit() } }
            let port = String(decoding: pipe.fileHandleForReading.availableData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            guard Int(port) != nil else { return 1 }
            let url = "http://127.0.0.1:" + port
            for grant in [false, true] {
                var reviewed = false
                let timer = Timer(timeInterval: 0.08, repeats: true) { _ in
                    guard let panel = NSApp.modalWindow as? PluginOptionsPanel, panel.plugin.id == id else { return }
                    reviewed = panel.grants.isEmpty
                    if grant { panel.boxes["network"]?.state = .on }
                    NSApp.stopModal(withCode: grant ? .OK : .cancel)
                }
                RunLoop.main.add(timer, forMode: .modalPanel)
                js("window.access=''; workspace('authorize').then(v=>access=String(v));'review'")
                let answered = wait { js("window.access") == String(grant) }
                timer.invalidate()
                check(reviewed && answered && lib.enabled(id)?.networkAllowed == grant, "native network consent")
            }
            js("""
            window.enter=(i,v)=>{i.value=v;i.dispatchEvent(new Event('input'))}
            $('manage').click()
            enter($('fields').querySelector('input'),'Local')
            window.cells=()=>[...document.querySelectorAll('#fields .envRow:not(.head)')]
            enter(cells()[0].children[1],'\(url)')
            enter(cells()[1].children[0],'token')
            enter(cells()[1].children[1],'local-sample')
            cells()[1].children[3].click()
            enter(cells()[2].children[0],'secret')
            enter(cells()[2].children[1],'session-only')
            document.querySelector('footer .primary').click()
            """)
            guard saved() else { print("postman FAIL environment", js("$('fields').innerText")); return 1 }
            test("environment().name==='Local' && environment().vars[1].remember", "select saved environment")
            js("""
            enter($('name'),'Create order')
            enter($('url'),'{{baseUrl}}/orders?tag=one&tag=two')
            $('method').value='POST';$('method').onchange()
            enter($('body'),'{"title":"订单","id":1234567890123456789}')
            document.querySelector('[data-tab=auth]').click()
            window.authMenu=$('editor').querySelector('select')
            authMenu.value='bearer';authMenu.onchange()
            enter($('editor').querySelector('input'),'{{token}}')
            document.querySelector('[data-tab=headers]').click()
            enter($('editor').querySelector('.line:not(.head)').children[1],'X-Client')
            enter($('editor').querySelector('.line:not(.head)').children[2],'LightningText')
            r.checks=[{...row('','200'),type:'status'},{...row('$.items[0].id','7'),type:'equals'}, {...row('$.missing'),type:'exists'}]
            document.querySelector('[data-tab=body]').click()
            $('save').click()
            document.querySelector('footer .primary').click()
            """)
            guard saved() else { print("postman FAIL save",js("$('fields').innerText")); return 1 }
            let file = root.appendingPathComponent(".postman.json")
            let text = try String(contentsOf: file, encoding: .utf8)
            check(text.contains("local-sample") && !text.contains("session-only"), "persist only opted-in secret")
            let mode = try fm.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber
            check(mode?.intValue == 0o600, "private local file")
            js("$('send').click()")
            guard completed() else { print("postman FAIL no response"); return 1 }
            test("result.status===200 && result.data.path==='/orders?tag=one&tag=two' && result.data.custom==='LightningText'", "URL, duplicate query and header")
            test("result.data.auth==='Bearer local-sample' && result.data.body.includes('订单') && result.data.body.includes('1234567890123456789')", "environment and JSON precision")
            test("result.tests.map(i=>i.pass).join()==='true,true,false' && !$('output').querySelector('img')", "checks and inert response")
            test("!exportCollection(library.requests).includes('local-sample') && !JSON.stringify(historyItems).includes('local-sample')", "redaction")
            js("$('search').click(); enter($('find'),'items')")
            test("found.length===1 && $('output').querySelector('mark')!==null", "response search")
            js("$('endFind').click();document.querySelector('[data-result=raw]').click();$('copy').click()")
            check(wait { board.string(forType: .string)?.contains("items") == true }, "copy response to test pasteboard")
            test("fromCurl(toCurl(buildRequest(r,environment().vars))).body===r.body", "cURL round trip")
            test("importCollection(exportCollection(library.requests))[0].params.length===2", "Postman collection round trip")
            test("formatJSON('{\"id\":1234567890123456789}').includes('1234567890123456789')", "lossless number formatting")
            test("buildRequest({...r,auth:{type:'basic',user:'test',value:'123'}},environment().vars).headers.authorization==='Basic dGVzdDoxMjM='", "basic auth")
            test("buildRequest({...r,auth:{type:'key',location:'query',key:'api_key',value:'a&b'}},environment().vars).url.endsWith('api_key=a%26b')", "query API key")
            test("buildRequest({...r,mode:'form',form:[row('a','a b'),row('a','&')]},environment().vars).body==='a=a+b&a=%26'", "URL encoded form")
            js("r.body='{';$('send').click()")
            test("result.error.includes('JSON')","malformed JSON")
            js("r=newRequest(); r.url='\(url)/error';$('send').click()")
            check(completed() && js("String(result.status)") == "422", "HTTP error response")
            js("r.url='\(url)/slow';$('send').click()")
            spin(0.12)
            js("$('send').click()")
            check(completed() && js("String(!!result.error)") == "true", "cancel in flight")
            js("r.name='draft';changed()")
            let web = controller.activeWebEditor
            SettingsStore.shared.mutate { $0.diagramKeepAliveSeconds = 0 }
            controller.selectTab(at: 0)
            check(wait { web?.webView == nil }, "release hidden tool")
            controller.selectTab(at: 1)
            guard ready() else { print("postman FAIL reload"); return 1 }
            test("r.name==='draft' && historyItems.length===2 && environment().vars[2].value==='session-only'", "session draft survives eviction")
            controller.closeTab()
            SettingsStore.shared.mutate { $0.language = "zh-Hans"; $0.colorScheme = "Light" }
            controller.newPlugin(id)
            guard ready() else { print("postman FAIL reopen"); return 1 }
            test("!historyItems.length && library.requests.length===1 && library.environments[0].vars[2].value==='' && $('send').innerText.includes('发送')", "reopen in Chinese, no private history")
            js("""
            $('list').querySelector('.item').click()
            $('send').click()
            """)
            check(completed() && js("result.data?.auth") == "Bearer local-sample" && js("environment().name") == "Local",
                  "reopen saved request with associated environment and resend")
            controller.window?.setContentSize(NSSize(width: 600, height: 500))
            check(wait { js("String(narrow.matches && document.body.classList.contains('collapsed'))") == "true" },
                  "narrow window automatically collapses the sidebar")
            js("$('manage').click();document.querySelectorAll('#fields .envRow')[2].children[3].click();document.querySelector('footer .primary').click()")
            let forgotten = saved() ? try String(contentsOf: file, encoding: .utf8) : text
            check(!forgotten.contains("local-sample"), "forget saved secret")
            js("""
            document.querySelector('[data-tab=auth]').click()
            window.token=$('editor').querySelector('input[type=password]')
            token.value='request-sample';token.oninput()
            $('editor').querySelector('input[type=checkbox]').click()
            $('save').click();document.querySelector('footer .primary').click()
            """)
            check(saved() && js("library.requests[0].auth.value") == "request-sample", "remember request credential")
            js("$('code').click()")
            test("!$('fields').querySelector('textarea').value.includes('request-sample') && !exportCollection(library.requests).includes('request-sample')", "omit stored token in both exports")
            js("closeDialog()")
            controller.closeTab()
            controller.newPlugin(id)
            guard ready() else { return 1 }
            js("$('list').querySelector('.item').click();$('send').click()")
            check(completed() && js("result.data?.auth") == "Bearer request-sample", "repeat with stored credential after reopening")
            js("""
            document.querySelector('[data-tab=auth]').click()
            $('editor').querySelector('input[type=checkbox]').click()
            $('save').click();document.querySelector('footer .primary').click()
            """)
            let cleared = saved() ? try String(contentsOf: file, encoding: .utf8) : text
            check(!cleared.contains("request-sample") && !cleared.contains("local-sample"), "forget direct credential")
            js("""
            window.conflict=''
            workspace('save',{revision:'stale',text:'{}'}).catch(e=>conflict=e.message)
            """)
            check(wait { js("window.conflict") == "CONFLICT" }, "reject stale library overwrite")
            controller.closeTab()
        } catch { print("postman FAIL", error); return 1 }
        print("postman \(checks) checks, \(failures) failures")
        return failures == 0 ? 0 : 1
    }
}
