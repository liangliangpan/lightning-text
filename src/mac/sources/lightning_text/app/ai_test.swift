#if DEBUG || LIGHTNINGTEXT_TESTS
import AppKit

enum AIWorkspaceTest {
    static func run() -> Int32 {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.mainMenu = MainMenu.build(appName: "LightningText")
        SyntaxRegistry.register(DefaultSyntaxes.all)
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let paths = AppPaths(home: home)
        let folder = home.appendingPathComponent("notes 练习", isDirectory: true)
        let library = PluginLibrary(directory: paths.plugins)
        PluginLibrary.shared = library
        let controller = MainWindowController(pasteboard: .withUniqueName())
        controller.showWindow(nil)
        controller.window?.setContentSize(NSSize(width: 1300, height: 735))
        var failures = 0, checks = 0
        func check(_ passed: Bool, _ name: String) {
            checks += 1
            if !passed { failures += 1; print("AI FAIL \(name)"); fflush(stdout) }
        }
        @discardableResult func wait(_ condition: () -> Bool) -> Bool {
            let deadline = Date().addingTimeInterval(6)
            repeat {
                if condition() { return true }
                RunLoop.main.run(until: Date().addingTimeInterval(0.015))
            } while Date() < deadline
            return condition()
        }
        @discardableResult func js(_ script: String) -> String {
            var result: String?
            let block: @convention(block) (AnyObject?, NSError?) -> Void = { value, error in
                result = (value as? String) ?? error?.localizedDescription ?? "nil"
            }
            guard let web = controller.activeWebEditor?.webView else { return "no view" }
            _ = web.perform(NSSelectorFromString("evaluateJavaScript:completionHandler:"), with: script, with: block)
            wait { result != nil }
            return result ?? "timeout"
        }
        func expect(_ test: String, _ name: String) {
            let ok = wait { js("String(!!(\(test)))") == "true" }
            if !ok { print("AI UI \(js("document.body.innerText.slice(-450)+document.getElementById('notice')?.textContent"))") }
            check(ok, name)
        }
        func screenshot(_ name: String) {
            guard let prefix = ProcessInfo.processInfo.environment["LT_AI_PREVIEW"],
                  let web = controller.activeWebEditor?.webView else { return }
            var done = false
            let block: @convention(block) (NSImage?, NSError?) -> Void = { image, _ in
                defer { done = true }
                guard let data = image?.tiffRepresentation,
                      let bytes = NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:]) else { return }
                try? bytes.write(to: URL(fileURLWithPath: prefix + name + ".png"))
            }
            _ = web.perform(NSSelectorFromString("takeSnapshotWithConfiguration:completionHandler:"), with: nil, with: block)
            wait { done }
        }
        defer {
            AIWorkspace.shared.chooseForTest = nil
            AIWorkspace.shared.stop()
            RunLoop.main.run(until: Date().addingTimeInterval(0.15))
            try? fm.removeItem(at: home)
        }
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let md = folder.appendingPathComponent("Read me.md")
            try "# Local note\n\n**Hello**\n\n<script>alert(1)</script>".write(to: md, atomically: true, encoding: .utf8)
            let outside = home.appendingPathComponent("private.md")
            try "outside".write(to: outside, atomically: true, encoding: .utf8)
            try fm.createSymbolicLink(at: folder.appendingPathComponent("link.md"), withDestinationURL: outside)
            let other = home.appendingPathComponent("other project", isDirectory: true)
            try fm.createDirectory(at: other, withIntermediateDirectories: true)
            let export = home.appendingPathComponent("export.md")
            let fake = home.appendingPathComponent("dsh")
            try #"""
            #!/usr/bin/python3
            import sys, json
            for line in sys.stdin:
                r=json.loads(line)
                if 'id' not in r: continue
                m=r.get('method')
                answer={}
                if m=='initialize': answer={'protocolVersion':1,'agentCapabilities':{'sessionCapabilities':{'resume':{}}}}
                if m=='session/new': answer={'sessionId':'demo'}
                if m=='session/prompt':
                    update={'sessionUpdate':'agent_message_chunk','content':{'type':'text','text':'[Local note](Read%20me.md)'}}
                    print(json.dumps(dict(method='session/update',params=dict(sessionId='demo',update=update))),flush=True)
                    answer={'stopReason':'end_turn'}
                print(json.dumps(dict(id=r['id'],result=answer)),flush=True)
            """#.write(to: fake, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fake.path)
            setenv("DSH_HOME", home.path + "/.dsh", 1)
            setenv("PATH", home.path + ":/usr/bin:/bin", 1)
            let ai = PluginLibrary.aiID
            let data = paths.root.appendingPathComponent("ai/workspace.sqlite3")
            check(library.enabled(ai) == nil && library.plugins.contains(where: { $0.isAI }), "opt-in")
            controller.newPlugin(ai)
            check(controller.activeWebEditor == nil && !fm.fileExists(atPath: data.path), "no disabled work")
            try library.update(ai) { $0.enabled = true }
            check(!fm.fileExists(atPath: data.path), "enabling does not launch helper")
            controller.open(urls: [folder])
            let source = Document(string: "selected text and private suffix")
            source.selections.setPrimary(Selection(0,13))
            controller.addTab(document: source)
            let menu = NSMenu()
            controller.appendAIMenu(to: menu)
            guard let send = menu.items.first?.submenu?.items.first else { print("AI FAIL menu"); return 1 }
            controller.composeAI(send)
            guard wait({ controller.activeWebEditor?.ready == true }) else {
                print("AI FAIL load", js("document.body.innerText.slice(-300)"))
                return 1
            }
            check(fm.fileExists(atPath: data.path), "service started on demand")
            js("window.elById = id => document.getElementById(id)")
            expect("elById('prompt').value.includes('selected text') && !elById('prompt').value.includes('suffix') && !elById('provider').disabled", "draft without sending")
            expect("elById('cwd').value.endsWith('练习') && elById('cwd').lastElementChild.value==='+'", "project and add directory")
            expect("elById('provider').options.length===3", "three harness options")
            AIWorkspace.shared.chooseForTest = { action, panel in
                if action == "export" { return export }
                guard let open = panel as? NSOpenPanel else { return nil }
                if action == "pick" { return open.canChooseFiles && !open.canChooseDirectories ? md : nil }
                return open.canChooseDirectories && !open.canChooseFiles ? other : nil
            }
            js("window.projectPath=elById('cwd').value;elById('cwd').value='+';elById('cwd').dispatchEvent(new Event('change'))")
            expect("elById('cwd').value.endsWith('other project')", "add folder through native picker")
            js("LT.ai.request('state').then(r=>window.known=r.directories.includes(elById('cwd').value));void 0")
            expect("window.known","persist directory")
            js("elById('cwd').value=window.projectPath;elById('cwd').dispatchEvent(new Event('change'))")
            expect("elById('cwd').value===window.projectPath", "switch back to known directory")
            js("LT.ai.request('context',{source:'pick'}).then(r=>window.picked=r.text);void 0")
            expect("window.picked?.includes('Local note')", "native context file picker")
            screenshot("-start")
            js("elById('provider').value='dsh';elById('provider').dispatchEvent(new Event('change'))")
            expect("!elById('send').disabled && elById('provider').value==='dsh'", "choose provider")
            js("elById('send').click()")
            expect("document.querySelector('#messages .link') && elById('provider').disabled && elById('cwd').disabled", "stream and lock")
            js("document.querySelector('#messages .link')?.click()")
            expect("document.querySelector('#previewBody h1')?.textContent==='Local note' && !document.querySelector('#previewBody script')", "safe Markdown")
            screenshot("-preview")
            js("elById('export').click()")
            check(wait { (try? String(contentsOf: export, encoding: .utf8))?.contains("Read%20me.md") == true },
                  "export to Markdown")
            js("elById('togglePreview').click()")
            expect("elById('preview').hidden", "collapse preview")
            js("""
            window.testDone='';(async () => {
              const request = LT.ai.request, state=await request('state'), id=state.sessions[0].id
              let denied=0
              for (const path of ['../private.md','link.md','https://example.com/']) {
                try { await request('preview',{id,path}) } catch { denied++ }
              }
              try { await request('addDirectory',{path:'/'}) } catch { denied++ }
              let group=await request('group',{name:'Projects'})
              await request('update',{id,groupId:group.id,pinned:true,title:'Pinned note'})
              const selection=await request('context',{source:'selection'})
              const tabs=await request('context',{source:'tabs'})
              await request('copy',{text:selection.text})
              await request('diff',{text:'suggestion'})
              window.testDone = denied + (tabs.text.includes('suffix')?'yes':'no')
            })().catch(e=>window.testDone=String(e))
            """)
            expect("window.testDone==='4yes' && elById('sessions').innerText.includes('Pinned note')", "root containment, grouping and pinning")
            check(controller.pasteboard.string(forType: .string) == "selected text", "copy")
            check(controller.diffWindows.count == 1, "native comparison")
            controller.diffWindows.values.first?.close()
            SettingsStore.shared.mutate { $0.language = "zh-Hans"; $0.colorScheme = "Light" }
            expect("document.documentElement.lang==='zh-Hans' && !LT.theme.dark", "live language and theme")
            screenshot("-light")
            js("elById('prompt').value='草稿';elById('prompt').dispatchEvent(new Event('input'))")
            let tabCount = controller.tabs.count
            controller.selectTab(at: tabCount - 2)
            RunLoop.main.run(until: Date().addingTimeInterval(0.25))
            controller.newPlugin(ai)
            expect("elById('prompt').value==='草稿' && elById('title').textContent==='Pinned note'", "draft after tab switch")
            check(controller.tabs.count == tabCount, "reuse workspace")
            controller.selectTab(at: tabCount - 2)
            let oldPage = controller.tabs.last?.webEditor
            oldPage?.releaseIfHidden()
            wait { oldPage?.webView == nil }
            controller.newPlugin(ai)
            check(wait { controller.activeWebEditor?.ready == true }, "reload after eviction")
            expect("document.getElementById('prompt').value==='草稿' && document.getElementById('title').textContent==='Pinned note'",
                   "SQLite and draft restoration after eviction")
            let repo = other.appendingPathComponent("note")
            try "first".write(to: repo, atomically: true, encoding: .utf8)
            for args in [["init", "-q"], ["add", "note"], ["commit", "-qm", "test"]] {
                let git = Process()
                git.executableURL = URL(fileURLWithPath: "/usr/bin/git")
                git.arguments = ["-C", other.path, "-c", "user.name=Test", "-c", "user.email=test@example.invalid",
                                 "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null"] + args
                try git.run()
                git.waitUntilExit()
                check(git.terminationStatus == 0, "fixture " + args[0])
            }
            try "second".write(to: repo, atomically: true, encoding: .utf8)
            js("LT.ai.request('state').then(r=>LT.ai.request('context',{source:'git',cwd:r.directories.find(d=>d.endsWith('other project'))})).then(r=>window.delta=r.text);void 0")
            expect("window.delta?.includes('+second')", "working tree diff")
            js("LT.ai.request('insert',{text:'# New note'});void 0")
            check(wait { controller.isTextEditor && controller.activeDocument.length == 10 }, "insert in new tab")
            check(source.string(in: 0..<source.length).hasSuffix("suffix"), "no mutation of source")
            try library.update(ai) { $0.enabled = false }
            check(AIWorkspace.activity == nil && oldPage?.webView == nil, "deactivation")
        } catch { print("AI FAIL \(error)"); return 1 }
        print("AI workspace \(checks) checks, \(failures) failures")
        return failures == 0 ? 0 : 1
    }
}
#endif
