#if DEBUG || LIGHTNINGTEXT_TESTS
import AppKit

enum AIWorkspaceTest {
    static let diagramExample = #"""
    ## 发布流程

    ```mermaid
    flowchart LR
      A[提交代码] --> B{测试通过}
      B -->|是| C[发布版本]
      B -->|否| D[修复问题]
      D --> B
    ```

    ```svg
    <svg width="360" height="76" viewBox="0 0 360 76">
      <rect x="6" y="9" width="348" height="58" rx="14" fill="#ecf8f2"/>
      <circle cx="40" cy="38" r="15" fill="#15835d"/>
      <path d="M33 38l5 5 10-11" fill="none" stroke="white" stroke-width="3"/>
      <text x="70" y="45" font-size="18" fill="#11563e">所有检查通过，可以发布</text>
    </svg>
    ```

    """#
    // Launch two copies of the real host binary. They deliberately use the
    // same request IDs on separate connections and start behind one barrier.
    private static func peer(_ marker: URL) -> Int32 {
        do {
            let directory = marker.deletingLastPathComponent().appendingPathComponent("shared", isDirectory: true)
            let client = AIConnection(directory: directory)
            guard FileHandle.standardInput.readData(ofLength: 1).count == 1 else { return 1 }
            let stream = try client.connect()
            defer { client.disconnect() }
            for step in 1...2 {
                let frame = try JSONSerialization.data(withJSONObject: ["request": "peer", "action": "state"])
                try stream.write(contentsOf: frame + [10])
                let data = stream.availableData
                guard let reply = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                      reply["request"] as? String == "peer", reply["result"] != nil else { return 1 }
                if step == 1 {
                    try String(client.pid).write(to: marker, atomically: true, encoding: .utf8)
                    guard FileHandle.standardInput.readData(ofLength: 1).count == 1 else { return 1 }
                }
            }
            return 0
        } catch { print("AI peer error", error); return 1 }
    }

    private static func installComposer(in library: PluginLibrary, at folder: URL) throws -> String {
        let id = "org.example.composer"
        let manifest = #"{"apiVersion":2,"kind":"tool","id":"org.example.composer","version":"1.0.0","entry":"index.html","name":{"en":"Draft sender"},"permissions":["aihub.compose"]}"#
        try manifest.write(to: folder.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
        try #"<script src="app.js"></script>"#.write(to: folder.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
        try "LT.register({open(){}})".write(to: folder.appendingPathComponent("app.js"), atomically: true, encoding: .utf8)
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.currentDirectoryURL = folder
        zip.arguments = ["-q", "composer.zip", "manifest.json", "index.html", "app.js"]
        try zip.run()
        zip.waitUntilExit()
        try library.install(PluginLibrary.Package(url: folder.appendingPathComponent("composer.zip")), grants: ["aihub.compose"])
        return id
    }

    static func run() -> Int32 {
        if CommandLine.arguments.count == 4, CommandLine.arguments[2] == "--peer" {
            return peer(URL(fileURLWithPath: CommandLine.arguments[3]))
        }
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
        @discardableResult func js(_ script: String, in view: NSView? = nil) -> String {
            var result: String?
            let block: @convention(block) (AnyObject?, NSError?) -> Void = { value, error in
                result = (value as? String) ?? error?.localizedDescription ?? "nil"
            }
            guard let web = view ?? controller.activeWebEditor?.webView else { return "no view" }
            _ = web.perform(NSSelectorFromString("evaluateJavaScript:completionHandler:"), with: script, with: block)
            wait { result != nil }
            return result ?? "timeout"
        }
        func expect(_ test: String, _ name: String) {
            let ok = wait { js("String(!!(\(test)))") == "true" }
            if !ok { print("AI UI \(js("document.body.innerText.slice(-450)+document.getElementById('notice')?.textContent"))") }
            check(ok, name)
        }
        // Background WebViews may not own the system pointer. Exercise the
        // shipping hover selectors and mouse handlers without moving it.
        func hover(_ selector: String, enter: Bool = true) {
            let result = js("""
                (() => {
                  for (const sheet of document.styleSheets) for (const rule of sheet.cssRules) {
                    if (rule.selectorText?.includes(':hover') && !rule.selectorText.includes('.testHover') &&
                        /[.]row|article[.]user/.test(rule.selectorText)) {
                      rule.selectorText=rule.selectorText.replaceAll(':hover',':is(:hover,.testHover)')
                    }
                  }
                  const target=document.querySelector('\(selector)')
                  target.classList.toggle('testHover',\(enter))
                  target.dispatchEvent(new MouseEvent(\(enter)?'mouseenter':'mouseleave'))
                  return 'ok'
                })()
                """)
            check(result == "ok","hover \(selector) \(result)")
        }
        func screenshot(_ name: String, sidebar: Bool = false) {
            guard let prefix = ProcessInfo.processInfo.environment["LT_AI_PREVIEW"],
                  let web = controller.activeWebEditor?.webView else { return }
            var done = false
            let block: @convention(block) (NSImage?, NSError?) -> Void = { image, _ in
                defer { done = true }
                guard let data = image?.tiffRepresentation,
                      let bytes = NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:]) else { return }
                try? bytes.write(to: URL(fileURLWithPath: prefix + name + ".png"))
            }
            let config = sidebar ? (NSClassFromString("WKSnapshotConfiguration") as? NSObject.Type)?.init() : nil
            config?.setValue(NSValue(rect: NSRect(x:0, y:0, width:300, height:385)), forKey:"rect")
            config?.setValue(600, forKey:"snapshotWidth")
            _ = web.perform(NSSelectorFromString("takeSnapshotWithConfiguration:completionHandler:"), with: config, with: block)
            wait { done }
        }
        defer {
            AIWorkspace.shared.chooseForTest = nil
            AIWorkspace.shared.revealForTest = nil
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
            for product in ["DeepSeek Harness", "DSH Desktop"] {
                let desktopCLI = home.appendingPathComponent("Applications/\(product).app/Contents/Resources/runtime/cli/bin/dsh")
                try fm.createDirectory(at: desktopCLI.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.createSymbolicLink(at: desktopCLI, withDestinationURL: fake)
            }
            setenv("CFFIXED_USER_HOME", home.path, 1)
            setenv("CODEX_HOME", home.path + "/.codex", 1)
            setenv("PASEO_HOME", home.path + "/.paseo", 1)
            try #"""
            #!/usr/bin/python3
            import sys, json
            resumed=False
            for line in sys.stdin:
                r=json.loads(line)
                if r.get('method')=='session/cancel':
                    print(json.dumps(dict(id=held,result=dict(stopReason='cancelled'))),flush=True)
                    continue
                if 'id' not in r: continue
                m=r.get('method')
                answer={}
                if m=='initialize': answer={'protocolVersion':1,'agentCapabilities':{'sessionCapabilities':{'resume':{}},'promptCapabilities':{'image':True}}}
                if m=='initialize' and '--acp' in sys.argv: answer['agentInfo']={'name':'qoder-cli'}
                if m in ('session/new','session/resume'):
                    resumed=m=='session/resume'
                    if resumed: assert r['params']['sessionId']=='demo'
                    models=('q-one','q-two') if '--acp' in sys.argv else ('alpha','beta')
                    answer=dict(sessionId='demo',configOptions=[
                      dict(id='model',category='model',currentValue=models[0],options=[dict(value=x,name=x) for x in models]),
                      dict(id='effort',category='thought_level',currentValue='low',options=[dict(value=x,name=x) for x in ('low','high')])])
                    if '--acp' not in sys.argv:
                        answer['configOptions'].extend([
                          dict(id='context_size',category='model_config',type='select',currentValue='64k',options=[dict(value=x) for x in ('64k','128k')]),
                          dict(id='auto_compact',category='model_config',type='boolean',currentValue=True)])
                    if '--acp' in sys.argv:
                        if '--model' in sys.argv:
                            answer['configOptions'][0]['currentValue']=sys.argv[sys.argv.index('--model')+1]
                        if answer['configOptions'][0]['currentValue']=='q-one':
                            answer['configOptions'].pop()
                if m=='session/prompt':
                    context, user, *images = r['params']['prompt']
                    if '[Local image]' in user['text']:
                        assert len(images)==1 and images[0]['type']=='image' and images[0]['mimeType']=='image/png'
                        assert images[0]['data'].startswith('iVBOR') and 'Local note' in user['text']
                    else:
                        assert not images
                    import time, os, pathlib
                    if user['text'] in ('bind-test','reset-test'):
                        import subprocess
                        root=pathlib.Path.cwd()
                        assert root.name=='other project'
                        assert ('aihub workspace bind' in context['text']) == (user['text']=='bind-test')
                        checkout=root.parent/'worktree-ui'
                        if user['text']=='bind-test':
                            def git(*args):
                                subprocess.run(['/usr/bin/git','-c','user.name=Fixture','-c','user.email=test@example.invalid',
                                    '-c','core.hooksPath=/dev/null',*args],check=True,env={'PATH':'/usr/bin:/bin',
                                    'GIT_CONFIG_GLOBAL':'/dev/null','GIT_CONFIG_NOSYSTEM':'1'})
                            git('worktree','add','-qb','feature',str(checkout))
                            (checkout/'only-here.md').write_text('# Worktree test')
                            args=['bind',str(checkout)]
                        else:
                            args=['reset']
                        result=json.loads(subprocess.check_output(['aihub','workspace',*args]))
                        assert result['harnessCwd']==str(root) and result['bound']==(args[0]=='bind')
                    elif user['text']=='temporary-lead':
                        import subprocess
                        assert 'aihub run NAME' not in context['text'] and 'aihub run --temp' in context['text']
                        def invoke(*args,text=None,success=True):
                            p=subprocess.run(['aihub',*args,'--json'],input=text,text=True,capture_output=True,timeout=6)
                            assert (p.returncode==0)==success,(args,p.stderr,p.stdout)
                            return json.loads(p.stdout)
                        roster=invoke('agents')['agents']
                        assert len(roster)==2 and all('name' not in x and x['access']=='full-access' for x in roster)
                        assert invoke('run','--temp','t8','unknown',success=False)['error']=='AI_COLLAB_DENIED'
                        assert invoke('run','t1','unknown',success=False)['error']=='AI_COLLAB_DENIED'
                        assert invoke('run','--harness','dsh','--model','alpha','--effort','low','no',success=False)['error']=='AI_COLLAB_DENIED'
                        assert invoke('run','--harness','dsh','--model','alpha','no',success=False)['error']=='AI_COLLAB_DENIED'
                        for args in [('--temp','t1','--model','alpha'),('--temp','t1','--temp','t2'),('--temp','t1','--access','full-access')]:
                            invoke('run',*args,'no',success=False)
                        first=invoke('run','--harness','dsh','--model','alpha','--effort','high','--title','First review','--stdin',text='temp-first')
                        session=first['sessionId']
                        assert first['text']=='child answer' and session!=first['taskId']
                        assert invoke('status',first['taskId'])['sessionId']==session
                        task=invoke('run','--resume-session-id',session,'temp-follow','--title','Revise','--async')
                        assert task['sessionId']==session and task['taskId']!=first['taskId']
                        assert invoke('run','--resume-session-id',session,'busy',success=False)['error']=='AI_BUSY'
                        invoke('run','--resume-session-id',session,'--temp','t1','ambiguous',success=False)
                        assert invoke('wait',task['taskId'])['sessionId']==session
                        nextjob=invoke('run','--temp','t1','temp-first')
                        assert nextjob['sessionId']!=session and len(invoke('tasks')['tasks'])==3
                        batch=[invoke('run','--temp','t1','parallel-'+str(i),'--async') for i in range(3)]
                        assert all(job['status']=='running' for job in batch)
                        assert all(invoke('wait',job['taskId'])['text']=='child answer' for job in batch)
                        (pathlib.Path(__file__).resolve().parent/'temp-returned').touch()
                    elif user['text']=='lead-task':
                        import subprocess
                        assert 'AI Hub collaboration' in context['text'] and 'child-role' not in context['text']
                        def invoke(*args,text=None,success=True,env=None):
                            p=subprocess.run(['aihub',*args,'--json'],input=text,text=True,capture_output=True,timeout=6,env=env)
                            assert (p.returncode==0)==success,(args,p.stderr,p.stdout)
                            return json.loads(p.stdout)
                        assert invoke('agents')['agents'][0]['name']=='Review'
                        tool=dict(jsonrpc='2.0',id=1,method='tools/call',params=dict(name='aihub',arguments=dict(op='agents')))
                        bridge=subprocess.run(['aihub','--codex-tools'],input=json.dumps(tool)+'\n',text=True,capture_output=True,timeout=4)
                        assert 'Review' in json.loads(bridge.stdout)['result']['content'][0]['text']
                        assert invoke('agents',env=dict(os.environ,AIHUB_GRANT='invalid'),success=False)['error']=='AI_COLLAB_DENIED'
                        assert invoke('run','Unknown','query',success=False)['error']=='AI_COLLAB_DENIED'
                        assert invoke('run','Review','query','--cwd','/',success=False)['error']=='AI_COLLAB_DENIED'
                        assert 'child answer' in invoke('run','Review','--stdin',text='审核')['text']
                        job=invoke('run','Review','审核','--async')['taskId']
                        assert invoke('status',job)['id']==job
                        assert len(invoke('tasks')['tasks'])==2
                        assert 'child answer' in invoke('wait',job)['text']
                        assert invoke('result',job)['status']=='idle'
                        cancel=invoke('run','Review','hold-cancel','--async')['taskId']
                        invoke('cancel',cancel)
                        assert invoke('wait',cancel,success=False)['status']=='cancelled'
                        mark=pathlib.Path(__file__).resolve().parent / 'agent-returned'
                        mark.touch()
                    elif user['text']=='revoke-task':
                        import subprocess
                        marker=pathlib.Path(__file__).resolve().parent / 'revoke'
                        marker.with_suffix('.ready').touch()
                        until=time.monotonic()+8
                        while not marker.exists() and time.monotonic()<until: time.sleep(.03)
                        p=subprocess.run(['aihub','agents','--json'],capture_output=True,text=True,timeout=3)
                        assert p.returncode==1 and json.loads(p.stdout)['error']=='AI_COLLAB_DENIED'
                        marker.with_suffix('.denied').touch()
                    elif user['text']=='批复':
                        import subprocess
                        assert 'aihub ask' in context['text'] and 'AIHUB_GRANT' not in os.environ
                        invalid = dict(os.environ,AIHUB_INPUT='not-a-valid-token')
                        assert subprocess.run(['aihub','ask','test'],env=invalid,capture_output=True).returncode!=0
                        local = subprocess.run(['aihub','ask','Which layout?','Compact','Wide','--json'],
                                               text=True,capture_output=True,timeout=10)
                        assert local.returncode==0 and json.loads(local.stdout)==dict(text='Compact')
                        fields=dict(q0=dict(type='array',title='Features',description='Choose components',minItems=1,maxItems=2,
                                         items=dict(anyOf=[dict(const='a',title='Alpha'),dict(const='b',title='Beta')])))
                        form=dict(mode='form',sessionId='demo',message='Which parts?',requestedSchema=dict(type='object',properties=fields,required=['q0']))
                        print(json.dumps(dict(id='parts',method='elicitation/create',params=form)),flush=True)
                        response=json.loads(next(sys.stdin))
                        assert response['id']=='parts' and response['result']==dict(action='accept',content=dict(q0=['a','b']))
                        perm=dict(sessionId='demo',toolCall=dict(title='Approve child',toolCallId='x'),options=[dict(optionId='reject',name='Reject',kind='reject_once')])
                        print(json.dumps(dict(id=999,method='session/request_permission',params=perm)),flush=True)
                        decision=json.loads(next(sys.stdin))
                        assert decision['result']['outcome']['optionId']=='reject'
                        print(json.dumps(dict(id=r['id'],result=dict(stopReason='end_turn'))),flush=True)
                        continue
                    elif user['text'] in ('审核','temp-first','temp-follow') or user['text'].startswith('parallel-'):
                        if user['text'].startswith('parallel-'):
                            folder=pathlib.Path(__file__).resolve().parent
                            (folder/user['text']).touch()
                            until=time.monotonic()+4
                            while len(list(folder.glob('parallel-*')))<3 and time.monotonic()<until: time.sleep(.02)
                            assert len(list(folder.glob('parallel-*')))==3
                        assert ('child-role' in context['text'])==(user['text']=='审核') and 'AIHUB_GRANT' not in os.environ
                        assert os.environ.get('DSH_PERMISSION_MODE')=='danger-full-access'
                        assert resumed==(user['text']=='temp-follow')
                        time.sleep(.75 if resumed else .15)
                        answer={'stopReason':'end_turn'}
                        update={'sessionUpdate':'agent_message_chunk','content':{'type':'text','text':'child answer'}}
                        print(json.dumps(dict(method='session/update',params=dict(sessionId='demo',update=update))),flush=True)
                        print(json.dumps(dict(id=r['id'],result=answer)),flush=True)
                        continue
                    elif user['text']=='追加指令':
                        assert r['params']['sessionId']=='demo' and 'Continue in this session' in context['text']
                    elif user['text']=='profile-lead':
                        assert 'child-role' in context['text'] and 'AI Hub collaboration' not in context['text']
                    elif user['text']=='plugin-body edited':
                        (pathlib.Path(__file__).resolve().parent / 'plugin-sent').touch()
                    elif user['text']=='group message':
                        assert pathlib.Path.cwd().name=='notes 练习'
                    elif user['text'].startswith('hold-'):
                        key = pathlib.Path(__file__).resolve().parent / user['text']
                        key.with_suffix('.pid').write_text(str(os.getpid()))
                        if user['text']=='hold-reconnect':
                            def push(kind,**fields):
                                event=dict(sessionUpdate=kind,**fields)
                                print(json.dumps(dict(method='session/update',params=dict(sessionId='demo',update=event))),flush=True)
                            push('agent_thought_chunk',content=dict(type='text',text='private-fixture'))
                            push('agent_message_chunk',content=dict(type='text',text='I will review the **project**.'))
                            push('plan',entries=[dict(status='in_progress',content='Check files')])
                            push('plan',entries=[dict(status='completed',content='Check files'),dict(status='in_progress',content='Verify build')])
                            push('tool_call',toolCallId='01',title='Read project files')
                            push('tool_call',toolCallId='02',title='Check dependencies')
                            push('tool_call_update',toolCallId='01',status='completed',rawOutput='checked files')
                            push('tool_call_update',toolCallId='02',status='completed')
                            push('agent_message_chunk',content=dict(type='text',text='In progress [Reference](https://exam'))
                            time.sleep(.3)
                        partial={'sessionUpdate':'agent_message_chunk','content':{'type':'text','text':'In progress '}}
                        if user['text']=='hold-reconnect': partial['content']['text']='ple.org/help) '
                        print(json.dumps(dict(method='session/update',params=dict(sessionId='demo',update=partial))),flush=True)
                        if user['text'].startswith('hold-steer'):
                            held=r['id']
                            continue
                        until = time.monotonic()+20
                        while not key.exists() and time.monotonic()<until: time.sleep(.03)
                    else:
                        assert 'secret-test-marker' in context['text'] and 'selected text' in user['text']
                        time.sleep(1.0)
                    update={'sessionUpdate':'agent_message_chunk','content':{'type':'text','text':'[Local note](Read%20me.md)\n\n[《编译 Skill 后的 19.5% 提速》](https://example.org/notes?a=one%20two&b=2#results)\n\n```aihub-memory\nSave this preference\n```'}}
                    print(json.dumps(dict(method='session/update',params=dict(sessionId='demo',update=update))),flush=True)
                    answer={'stopReason':'end_turn'}
                print(json.dumps(dict(id=r['id'],result=answer)),flush=True)
            """#.write(to: fake, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fake.path)
            let qoder = home.appendingPathComponent("qodercli")
            try #"""
            #!/bin/sh
            if [ "$1" = --acp ]; then exec "$(dirname "$0")/dsh" "$@"; fi
            if [ "$1" = status ]; then
                if test -e "$(dirname "$0")/requested-login"; then echo '{"logged_in":true}'; else echo '{"logged_in":false}'; fi
                exit 0
            fi
            test "$1" = login || exit 1
            touch "$(dirname "$0")/requested-login"
            sleep 0.5
            """#.write(to: qoder, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: qoder.path)
            let agy = home.appendingPathComponent("agy")
            try #"""
            #!/usr/bin/python3
            import sys, json, pathlib, time
            signed = pathlib.Path(__file__).with_suffix('.signed')
            if sys.argv[1:] == ['usage','--json']:
                if not signed.exists(): sys.exit(1)
                print(json.dumps(dict(status="SUCCESS",command=dict(name="usage",data=dict(groups=[
                    dict(name="Gemini",buckets=[dict(id="gemini-5h",window="5h",remaining_fraction=.63,reset_time="2099-02-02T13:00:00Z")])])))))
                sys.exit(0)
            assert sys.argv[1:] == ['acp']
            for line in sys.stdin:
                r=json.loads(line)
                if r['method']=='initialize': result={'protocolVersion':1,'authMethods':[{'id':'oauth-personal'}]}
                elif r['method']=='session/new':
                    if not signed.exists():
                        print(json.dumps(dict(id=r['id'],error=dict(code=-32000,message='Authentication required'))),flush=True)
                        continue
                    result=dict(sessionId='test',models=dict(currentModelId='neon',availableModels=[dict(modelId='neon',name='Neon')]))
                else:
                    assert r['method']=='authenticate' and r['params']=={'methodId':'oauth-personal'}
                    signed.touch()
                    time.sleep(0.4)
                    result={}
                print(json.dumps(dict(jsonrpc='2.0',id=r['id'],result=result)),flush=True)
            """#.write(to: agy, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: agy.path)
            let codex = home.appendingPathComponent("codex")
            try #"""
            #!/usr/bin/python3
            import json, sys
            for line in sys.stdin:
                r=json.loads(line)
                if 'id' not in r: continue
                if r['id']=='ask-1':
                    assert r['result']==dict(answers=dict(color=dict(answers=['Green','user_note: 明亮']),city=dict(answers=['user_note: 苏州'])))
                    print(json.dumps(dict(method='serverRequest/resolved',params=dict(threadId='test',requestId='ask-1'))),flush=True)
                    print(json.dumps(dict(method='item/agentMessage/delta',params=dict(threadId='test',turnId='1',itemId='msg',delta='Answer received'))),flush=True)
                    print(json.dumps(dict(method='turn/completed',params=dict(threadId='test',turn=dict(id='1',status='completed')))),flush=True)
                    continue
                result=dict(data=[dict(model='test-codex')]) if r['method']=='model/list' else {}
                if r['method']=='thread/start': result=dict(thread=dict(id='test'))
                if r['method']=='turn/start':
                    print(json.dumps(dict(id=r['id'],result=dict(turn=dict(id='1')))),flush=True)
                    import pathlib,time
                    item=dict(type='contextCompaction',id='compact-1')
                    def compact(method):
                        print(json.dumps(dict(method=method,params=dict(threadId='test',turnId='1',item=item))),flush=True)
                    compact('item/started')
                    until=time.monotonic()+12
                    while not pathlib.Path(__file__).with_name('compact-release').exists() and time.monotonic()<until: time.sleep(.03)
                    compact('item/completed')
                    options=[dict(label='Blue',description='Deep blue'),dict(label='Green',description='Mint')]
                    params=dict(threadId='test',turnId='1',itemId='input',isBlocking=True,questions=[
                      dict(id='color',header='配色',question='请选择主题色',options=options,isOther=True),
                      dict(id='city',header='城市',question='请填写城市名称',options=None)])
                    print(json.dumps(dict(id='ask-1',method='item/tool/requestUserInput',params=params)),flush=True)
                    continue
                print(json.dumps(dict(id=r['id'],result=result)),flush=True)
            """#.write(to: codex, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: codex.path)
            setenv("DSH_HOME", home.path + "/.dsh", 1)
            setenv("PATH", home.path + ":/usr/bin:/bin", 1)
            let ai = PluginLibrary.aiID
            let data = paths.root.appendingPathComponent("aihub/workspace.sqlite3")
            check(library.enabled(ai)?.pinned == true && controller.tabBarForPreview.creationButtons.contains {
                $0.identifier?.rawValue == ai
            }, "AI Hub starts enabled with its icon")
            check(controller.activeWebEditor == nil && !fm.fileExists(atPath: data.path), "default remains lazy")
            try library.update(ai) { $0.enabled = false }
            check(PluginLibrary(directory: paths.plugins).enabled(ai) == nil, "explicit disable survives relaunch")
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
            SettingsStore.shared.mutate { $0.fontSize = 17.5; $0.uiFontSize = 15 }
            controller.composeAI(send)
            guard wait({ controller.activeWebEditor?.ready == true }) else {
                print("AI FAIL load", js("document.body.innerText.slice(-300)"))
                return 1
            }
            check(fm.fileExists(atPath: data.path), "service started on demand")
            check(controller.activeDocument.tabTitle == "AI Hub", "AI Hub tab title")
            let memory = data.deletingLastPathComponent().appendingPathComponent("Agents.md")
            check(fm.fileExists(atPath: memory.path), "private memory exists")
            try "secret-test-marker".write(to: memory, atomically: true, encoding: .utf8)
            js("window.elById = id => document.getElementById(id);window.fontOf = s=>parseFloat(getComputedStyle(document.querySelector(s)).fontSize)")
            expect("providers.length===5 && providers.every(p=>!p.discovering && (p.id==='antigravity' ? p.signedIn===false && !p.checkingLogin : p.models?.length)) && !sessions.length", "discover signed-out Antigravity and other catalogs without a prompt")
            expect("""
                (()=>{
                  const before=providers, draft=selected
                  const ids=['opencode','claude','pi']
                  try {
                    providers=before.concat(ids.map(id=>({id,name:id,available:true,models:['sample'],
                      chatModes:['full-access'],defaultChatMode:'full-access',efforts:['low','high']})))
                    selected={cwd:draft.cwd,provider:'pi'}
                    controls()
                    return ids.every(id=>harnessIcon(id,true).firstChild.getAttribute('href')==='#harness-'+id &&
                      Array.from(elById('provider').options).some(o=>o.value===id)) &&
                      elById('mode').disabled && elById('mode').value==='full-access' &&
                      elById('effort').querySelector('option[value=high]')!==null
                  } finally { providers=before; selected=draft; controls() }
                })()
                """, "OpenCode, Claude Code and Pi icons, picker, Pi thinking and Full Access only")
            check(!fm.fileExists(atPath: home.appendingPathComponent("agy.signed").path) && !fm.fileExists(atPath: home.appendingPathComponent("requested-login").path), "discovery never signs in")
            expect("fontOf('#prompt')===17.5 && fontOf('#newSession')===16.75 && LT.ai.fonts.editor===17.5","initial editor and interface font sizes")
            SettingsStore.shared.mutate { $0.fontSize = 14; $0.uiFontSize = 13 }
            expect("fontOf('#prompt')===14 && fontOf('#newSession')===13", "live font settings before first turn")
            let graphics = String(decoding: try JSONEncoder().encode(diagramExample), as: UTF8.self)
            js("""
                window.graphMessage={seq:700,role:'assistant',text:\(graphics)}
                window.graphNode=messageNode(graphMessage,true)
                elById('welcome').hidden=true
                elById('messages').append(graphNode)
            """)
            expect("graphNode.querySelector('.plain') && !graphNode.querySelector('img')","unfinished streamed graphics are text")
            js("graphNode.remove();graphNode=messageNode(graphMessage,false);elById('messages').append(graphNode)")
            expect("graphNode.querySelector('.lt-mermaid img')?.naturalWidth>0 && graphNode.querySelector('.lt-svg img')?.naturalWidth===360 && !globalThis.mermaid","complete replies render Mermaid and SVG in isolation")
            screenshot("-graphics")
            js("window.darkChart=graphNode.querySelector('.lt-mermaid img');theme({dark:false,colors:{}})")
            expect("!darkChart.isConnected && graphNode.querySelector('.lt-mermaid img')?.naturalWidth>0", "theme change redraws the visible chart")
            screenshot("-graphics-light")
            js("theme(LT.theme);delete window.darkChart")
            js("graphNode.querySelector('.lt-mermaid button')?.click()")
            expect("graphNode.querySelector('.lt-mermaid pre:not([hidden])')?.textContent.includes('flowchart') && graphNode.querySelectorAll('.code>.tools').length===2","show graphical source and keep code actions")
            js(#"""
                graphNode.replaceChildren(rich('<svg width="63" height="22" onload="window.bad=true">\n<rect width="63" height="22"/>\n</svg>\n\nInline <svg width="8" height="8"></svg> end\n\n~~~mermaid\nnot-a-chart\n~~~'))
            """#)
            expect("graphNode.querySelector('.lt-svg img')?.naturalWidth===63 && graphNode.querySelector('img.lt-inline-svg')?.naturalWidth===8 && !graphNode.querySelector('[onload]') && !window.bad && graphNode.querySelector('.lt-mermaid.lt-source pre')?.textContent==='not-a-chart'","raw and inline SVG use image contexts, invalid charts keep source")
            js(#"""
                graphNode.replaceChildren(rich('~~~xml\n<svg width="43" height="25"/>\n~~~\n\n~~~xml\n<note>text</note>\n~~~\n\n~~~mermaid\nflowchart LR\nA --> B'))
            """#)
            expect("graphNode.querySelector('.lt-svg img')?.naturalWidth===43 && graphNode.querySelectorAll('.lt-graphic').length===1 && graphNode.querySelectorAll('.code>pre').length===2","XML SVG renders, ordinary XML and unclosed fences stay editable")
            js(#"""
                graphNode.style.marginTop='3200px'
                graphNode.replaceChildren(rich('~~~mermaid\npie\n  "Yes" : 70\n  "No" : 30\n~~~'))
            """#)
            expect("!graphNode.querySelector('img') && graphNode.getBoundingClientRect().top>innerHeight","offscreen charts wait for visibility")
            js("graphNode.style.marginTop='';elById('feed').scrollTop=0")
            expect("graphNode.querySelector('.lt-mermaid img')?.naturalWidth>0","pie chart renders when scrolled into view")
            js("graphNode.remove();elById('welcome').hidden=false;delete window.graphNode;delete window.graphMessage")
            expect("elById('prompt').value.includes('selected text') && !elById('prompt').value.includes('suffix') && !elById('provider').disabled", "draft without sending")
            expect("elById('cwd').value.endsWith('/Documents/aihub') && elById('cwd').options[0].text==='default' && elById('cwd').previousElementSibling.textContent==='default' && elById('cwd').lastElementChild.value==='+'", "default directory and add directory")
            js("""
                window.hField=(p,k)=>document.querySelector('#harnessList [data-provider='+p+'] [data-key='+k+']')
                window.hPick=(node,v)=>{node.value=v;node.dispatchEvent(new Event(node.tagName==='SELECT'?'change':'input',{bubbles:true}))}
                window.hToggle=p=>document.querySelector('#harnessList [data-provider='+p+'] [role=switch]')
                elById('harnessConfig').click()
                """)
            expect("elById('harnessDialog').open && elById('harnessList').children.length===5 && hToggle('dsh').checked && elById('refresh').nextElementSibling.id==='harnessConfig'", "harness controls beside usage refresh")
            expect("""
                ['dsh','dsh-desktop','qoder'].every(id=>['#harnessList','#stats'].every(scope=>{
                  const use=document.querySelector(scope+' svg[data-harness='+id+'] use')
                  return use?.getAttribute('href')==='#harness-'+(id==='dsh-desktop'?'dsh':id) && use.getBBox().width>19
                }))
                ""","settings and expanded quota reuse both harness marks")
            js("""
              window.dataelem=providers.find(p=>p.id==='dsh-desktop')
              window.dataelemControls=dataelem.modelControls
              dataelem.modelControls=null
              dataelem.windowModels=['alpha']
              hPick(hField('dsh-desktop','model'),'alpha')
              hPick(hField('dsh-desktop','windowTokens'),'256000')
              hPick(hField('dsh-desktop','compactPercent'),'82')
              window.demoDSH=providers.find(p=>p.id==='dsh')
              window.originalControls=demoDSH.modelControls
              demoDSH.modelControls=null
              demoDSH.windowModels=['alpha']
              hPick(hField('dsh','model'),'alpha')
              hPick(hField('dsh','windowTokens'),'128000')
              hPick(hField('dsh','compactPercent'),'78')
              hPick(hField('dsh','autoCompact'),'false')
            """)
            expect("hField('dsh','compactPercent').disabled && !hField('dsh','compactPercent').value","DSH clears an inactive threshold")
            js("hPick(hField('dsh','autoCompact'),'true');hPick(hField('dsh','compactPercent'),'16')")
            expect("!hField('dsh','compactPercent').checkValidity()","DSH reserved retention must fit")
            js("hPick(hField('dsh','compactPercent'),'78');hPick(hField('qoder','model'),'q-one');hPick(hField('qoder','windowTokens'),'400000')")
            expect("hField('qoder','windowTokens').options.length===4 && !hField('qoder','autoCompact') && !hField('qoder','compactPercent')","Qoder only offers startup window sizes")
            js("elById('harnessSave').click()")
            expect("!elById('harnessDialog').open","save native settings")
            js("elById('harnessConfig').click()")
            expect("hField('dsh-desktop','compactPercent')?.value==='82' && hField('dsh-desktop','windowTokens').value==='256000' && hField('dsh','compactPercent')?.value==='78' && hField('dsh','windowTokens').value==='128000' && hField('qoder','windowTokens').value==='400000'","startup preferences round trip")
            screenshot("-startup-settings")
            js("dataelem.modelControls=dataelemControls;dataelem.windowModels=[];demoDSH.modelControls=originalControls;demoDSH.windowModels=[];elById('harnessRestore').click()")
            js("hToggle('qoder').click(); hPick(hField('dsh','model'),'alpha'); hPick(hField('dsh','effort'),'low')")
            expect("hField('dsh','context') && hField('dsh','compact') && !hField('qoder','compact')", "only advertise known model controls")
            js("hPick(hField('dsh','context'),'128k');hPick(hField('dsh','compact'),'false');hField('dsh','context').closest('details').open=true")
            screenshot("-harnesses")
            js("document.querySelector('#harnessList [data-provider=codex] .diagnose').click()")
            expect("elById('diagnostics')?.open && elById('diagnostics').textContent.includes('/codex') && elById('diagnostics').textContent.includes('Steer') && !elById('diagnostics').querySelector('.primary').disabled","on-demand local diagnostics report the CLI and handshake capabilities")
            js("elById('diagnostics').querySelector('.primary').click()")
            expect("!elById('diagnostics').querySelector('.primary').disabled && elById('diagnostics').textContent.includes('Connected')","fresh model probe succeeds without a prompt")
            js("elById('diagnostics').close()")
            expect("!hToggle('qoder').checked && hField('dsh','context').value==='128k'","diagnostics preserve unsaved defaults")
            js("hPick(hField('dsh','model'),'beta');hPick(hField('dsh','effort'),'high');hPick(hField('codex','model'),'test-codex')")
            expect("hField('codex','context')?.type==='number' && hField('codex','compact')?.type==='number'", "Codex token limits")
            js("hPick(hField('codex','context'),'64000');hPick(hField('codex','compact'),'80000');elById('harnessSave').click()")
            expect("!elById('harnessError').hidden && elById('harnessDialog').open", "reject threshold above window")
            js("hPick(hField('codex','compact'),'48000');elById('harnessSave').click()")
            expect("!elById('harnessDialog').open && !elById('stats').innerText.includes('Qoder') && !elById('provider').querySelector('option[value=qoder]') && providers.length===5", "hide the harness without losing its catalog")
            js("elById('modelChoice').click();hPick(elById('filterChoices'),'q-two')")
            expect("!elById('picker').hidden && elById('harnesses').children.length===4 && !document.querySelector('#harnesses [data-provider=qoder],#choiceList button')","hidden harness and models excluded from navigation and search")
            js("elById('filterChoices').dispatchEvent(new KeyboardEvent('keydown',{key:'Enter',bubbles:true}));picker.close()")
            expect("selected.provider!=='qoder'","keyboard cannot select a hidden model")
            js("hPick(elById('provider'),'dsh')")
            expect("selected.model==='beta' && selected.effort==='high' && elById('effort').value==='high'", "new chat picks harness defaults")
            js("elById('modelChoice').click(); document.querySelector('#choiceList').children[1].click()")
            expect("selected.model==='alpha' && selected.effort==='low'", "picker applies each model's own reasoning level")
            js("hPick(elById('effort'),'high');controls();refreshSoon()")
            expect("selected.effort==='high' && selected.autoEffort===false","manual effort survives capability changes")
            js("window.hDraft=elById('prompt').value;newSession();elById('prompt').value=hDraft;resizePrompt()")
            expect("selected.model==='beta' && selected.effort==='high' && elById('prompt').value.includes('selected text')","new chat resets manual overrides")
            js("elById('harnessConfig').click();hPick(hField('dsh','model'),'alpha')")
            expect("hField('dsh','context').value==='128k' && hField('dsh','compact').value==='false' && hField('dsh','effort').value==='low'","remember multiple models and explicit boolean false")
            js("elById('harnessRestore').click();elById('harnessCancel').click();elById('harnessConfig').click()")
            expect("hField('dsh','model').value==='beta' && !hToggle('qoder').checked","cancel restores saved values")
            js("hToggle('dsh').click();elById('harnessSave').click()")
            expect("""
              !elById('harnessDialog').open && selected.provider==='codex' && selected.model==='test-codex' &&
              !selected.effort && elById('prompt').value===hDraft && elById('provider').options.length===3
            ""","hiding the draft harness selects the first visible default and keeps the draft")
            js("elById('harnessConfig').click()")
            js("elById('harnessRestore').click();elById('harnessSave').click()")
            expect("!elById('harnessDialog').open && elById('stats').innerText.includes('Qoder') && elById('provider').options.length===5 && !selected.model && !selected.effort","restore all harness defaults")
            js("""
              elById('modelChoice').click()
              window.staleTab=document.querySelector('#harnesses [data-provider=qoder]')
              staleTab.click()
              window.staleModel=elById('choiceList').children[1]
              window.hideElsewhere=async id=>{
                const {items,revision}=(await api('state')).harnessSettings
                items[id]={hidden:true,model:'',byModel:{}}
                await api('harnessSettings',{items,revision})
              }
              void hideElsewhere('qoder')
            """)
            expect("""
              !elById('picker').hidden && !document.querySelector('#harnesses [data-provider=qoder]') &&
              document.querySelector('#harnesses [data-provider=codex][aria-pressed=true]') &&
              document.querySelector('#choiceList button svg[data-harness=codex]')
            ""","a settings update from another window rebuilds the open picker")
            js("staleModel.click();delete window.staleModel;delete window.staleTab")
            expect("selected.provider==='codex'","ignore stale picker actions after hiding a harness")
            js("elById('harnessConfig').click();hToggle('qoder').click();elById('harnessSave').click()")
            expect("!elById('harnessDialog').open && elById('provider').options.length===5","re-enable one harness")
            js("elById('harnessConfig').click(); document.querySelectorAll('#harnessList [role=switch]').forEach(b=>b.click());elById('harnessSave').click()")
            expect("""
              !elById('harnessDialog').open && !elById('stats').querySelector('.metrics') && elById('harnessConfig').offsetWidth>0 &&
              !selected.provider && elById('provider').disabled && !elById('provider').value &&
              elById('modelChoice').getAttribute('aria-disabled')==='true' && elById('send').disabled &&
              elById('prompt').value===hDraft && elById('hint').innerText.includes('Harness')
            """, "all harnesses hidden, preserve draft and direct the user to settings")
            js("elById('harnessConfig').click();elById('harnessRestore').click();elById('harnessSave').click()")
            expect("!elById('harnessDialog').open && elById('stats').querySelectorAll('.metrics').length===5 && selected.provider==='codex' && !elById('send').disabled","restore all hidden rows and resume the draft")
            js("""
              elById('harnessConfig').click()
              providers=providers.filter(p=>p.id!=='dsh-desktop')
              renderStats()
              hToggle('dsh').click()
              hPick(hField('dsh','model'),'alpha')
              elById('harnessRefresh').click()
            """)
            expect("""
              elById('harnessDialog').open && elById('harnessRefresh').title &&
              !elById('harnessRefresh').disabled && elById('harnessStatus').innerText.includes('DSH Desktop') &&
              hToggle('dsh-desktop')?.checked && !hToggle('dsh').checked && hField('dsh','model').value==='alpha' &&
              elById('provider').querySelector('option[value="dsh-desktop"]')
            """, "rescan the live catalog without losing harness preference edits")
            screenshot("-rescan")
            js("elById('harnessCancel').click()")
            js("hPick(elById('provider'),'codex')")
            // A refused loopback connection exercises the real host registry without a running Paseo server.
            expect("""
                ['hubSettings','hubHosts','hubSchedules'].every(id=>{
                  const b=elById(id)
                  return b.offsetWidth && b.querySelector('svg') && !b.innerText.trim() && b.getAttribute('aria-label') &&
                    b.title && b.offsetTop===elById('hubSettings').offsetTop
                }) && elById('activeHost').innerText.trim() && elById('activeHost').classList.contains('connected')
                """, "settings and host toolbar with the active host")
            js("elById('hubHosts').click()")
            expect("""
                elById('hostDialog').open && elById('hostList').children.length===1 &&
                document.querySelector('.hostRow.connected[data-id=local][aria-current=true] .hostLatency')?.textContent==='0 ms' &&
                !document.querySelector('.hostRow .hostRename,.hostRow .hostDelete')
                """, "the built-in host is local, selected and read-only")
            js("elById('hostAdd').click()")
            screenshot("-new-host")
            expect("!elById('hostForm').hidden && !elById('hostPairing').hidden && elById('hostPassword').type==='password'", "add a Paseo host")
            js("""
                elById('hostName').value='Office Mac'
                elById('hostAddress').value='ws://localhost:1'
                elById('hostPassword').value='host-test-secret'
                elById('hostReveal').click()
                """)
            expect("elById('hostPassword').type==='text' && elById('hostPassword').value==='host-test-secret'", "check entered password before pairing")
            js("window.dispatchEvent(new Event('blur'))")
            expect("elById('hostPassword').type==='password' && elById('hostPassword').value==='host-test-secret'", "losing focus hides the password without changing it")
            js("elById('hostReveal').click();elById('hostSave').click()")
            expect("""
                elById('hostForm').hidden && elById('hostPassword').type==='password' && !elById('hostPassword').value && !elById('hostAddress').value &&
                elById('hostList').children.length===2 && !elById('hostList').innerText.includes('host-test-secret') &&
                document.querySelector('.hostRow:not(.connected) .hostReconnect:not([hidden])') &&
                document.querySelector('.hostRow:not(.connected) .hostDefault[hidden]') &&
                !hosts.remote()
                """, "offline host supports retry without exposing credentials or changing the default")
            js("document.querySelector('.hostRename').focus()")
            screenshot("-hosts")
            js("document.querySelector('.hostRename').click()")
            expect("!elById('hostForm').hidden && elById('hostPairing').hidden && elById('hostName').value==='Office Mac'", "rename without re-entering credentials")
            js("elById('hostName').value='Office Mini';elById('hostSave').click()")
            expect("elById('hostForm').hidden && elById('hostList').innerText.includes('Office Mini')", "rename a saved host")
            js("elById('hostClose').click()")
            expect("!elById('hostDialog').open", "close hosts")
            js("elById('activeHost').click()")
            expect("""
                !elById('hostDialog').open && !elById('hostMenu').hidden && elById('activeHost').getAttribute('aria-expanded')==='true' &&
                elById('hostChoices').childElementCount===1 && document.activeElement.matches('#hostChoices [data-id=local][aria-checked=true]') &&
                !elById('hostMenu').innerText.includes('Office Mini')
                ""","offline hosts are unavailable in the quick menu")
            js("document.activeElement.dispatchEvent(new KeyboardEvent('keydown',{key:'Escape',bubbles:true}))")
            expect("elById('hostMenu').hidden && document.activeElement===elById('activeHost')","Escape returns focus to the host name")
            js("elById('hubHosts').click()")
            expect("elById('hostDialog').open && elById('hostList').innerText.includes('Office Mini')", "manage offline hosts from the server icon")
            js("document.querySelector('.hostDelete').click()")
            expect("!elById('hostRemove').hidden && elById('hostRemove').innerText.includes('Office Mini')", "confirm which host to remove")
            js("elById('hostSave').click()")
            expect("elById('hostForm').hidden && elById('hostList').children.length===1 && hosts.active()==='local'", "remove the host and keep local selected")
            // Isolate UI transitions from the live relay test in ai_paseo_test.mjs.
            js("""
                window.savedHostAPI=api
                window.mockHosts={active:'local',hosts:[hosts.current(),{id:'office',name:'Office Mac',status:'connected',latencyMs:24,connected:true}]}
                window.remoteChat=()=>({id:'same',provider:'codex',title:pageHost+' conversation',cwd:'/remote',groupId:'remote',
                  updated:Date.now()/1000,model:'remote-only',status:'idle'})
                window.remoteProviders=()=>[{id:'codex',name:'Codex',available:true,models:['remote-only'],
                  quotas:[{label:'5h',remaining:pageHost==='office'?67:41,reset:Math.floor(Date.now()/1000)+3600}],
                  quotaAt:Math.floor(Date.now()/1000),
                  ...(pageHost==='office'?{modes:['review'],defaultChatMode:'review'}:{modes:['auto','full-access'],fullAccessMode:'full-access',defaultChatMode:'full-access'})}]
                window.switchHost=id=>{elById('activeHost').click();document.querySelector('#hostChoices [data-id="'+id+'"]').click()}
                api=async (action,o={})=>{
                  if(action==='hostList') return mockHosts
                  if(action==='hostTasks') return {sessions:o.id==='studio' ? [{...remoteChat(),title:'Other machine',status:'running'}] : []}
                  if(action==='hostSwitch') {
                    if(window.failSwitch) throw Error('AI_HOST_OFFLINE')
                    mockHosts.active=o.id
                    return mockHosts
                  }
                  if(!isRemoteHost()) return savedHostAPI(action,o)
                  if(action==='stats') return {providers:remoteProviders()}
                  if(action==='fileList' && o.cwd==='/remote') return {directory:{entries:[{path:'note.md',kind:'file'}]}}
                  if(action==='fileRead' && o.cwd==='/remote' && o.path==='note.md')
                    return {file:{size:13,encoding:'utf-8',content:'# Remote note',revision:'1'}}
                  if(action==='fileRead' && o.cwd==='/remote' && o.path==='photo.png')
                    return {file:{size:68,encoding:'base64',mimeType:'image/png',content:'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',revision:'1'}}
                  if(action==='fileWatch') return {subscriptionId:o.subscriptionId,initial:{status:'ready',revision:'1'}}
                  if(action==='fileUnwatch') return {}
                  if(action==='tokenUsage') {
                    window.reportHost=pageHost
                    if(window.testTrend) {
                      const buckets=[0,800000,1600000,500000,2300000,2050000,5512463].map((total,i)=>({
                        key:'2024-04-'+(10+i),total,input:total*.8,output:total*.2,cached:0,turns:i
                      }))
                      const summary={total:12762463,input:10209970,output:2552493,turns:21,calls:24,sessions:2}
                      return {range:o.range,hostDay:'2024-04-16',summary,buckets,harnesses:[{...summary,id:'codex'}]}
                    }
                    return {range:o.range,hostDay:'2024-04-16',summary:{total:0},conversations:[],models:[],buckets:[]}
                  }
                  if(action==='state') return {tokenUsage:!!window.hasTokenUsage,sessions:window.deleted ? [] : [remoteChat()],providers:remoteProviders(),
                    groups:[{id:'remote',name:pageHost==='office'?'Remote workspace':'Studio workspace',cwd:'/remote'}],directories:['/remote'],defaultDirectory:'/remote',agentProfiles:true}
                  if(action==='history') {
                    if(o.before) {
                      window.olderRequest=o
                      return {messages:[{seq:1,role:'user',text:'Earlier'}],more:false}
                    }
                    const result={session:remoteChat(),messages:[{seq:2,role:'assistant',text:pageHost+' answer'}],more:true}
                    if(window.delayHistory) await new Promise(resolve=>window.releaseHistory=resolve)
                    return result
                  }
                  if(action==='update') return {}
                  if(action==='agentList') return {agents:[],limits:{}}
                  if(action==='schedule' && o.op==='list') return {schedules:[{id:'remote-task',name:'Remote daily',status:'paused',
                    prompt:'check',target:{type:'new-agent',config:{provider:'codex',cwd:'/remote'}},cadence:{type:'every',everyMs:86400000}}]}
                  return savedHostAPI(action,o)
                }
                hosts.event(mockHosts)
                document.querySelector('[data-id=office] .hostDefault').focus()
                """)
            expect("document.querySelector('[data-id=office] .hostLatency').textContent==='24 ms' && !document.querySelector('[data-id=office] .hostDefault').hidden", "connected host latency and default action")
            js("""
                for(const sheet of document.styleSheets) for(const rule of sheet.cssRules) {
                  if(!rule.media) continue
                  for(const sub of rule.cssRules) if(sub.selectorText?.includes('.hostRow:not(:hover')) {
                    sub.selectorText=sub.selectorText.replace(':hover',':is(:hover,.testHover)')
                  }
                }
                document.querySelector('[data-id=office]').classList.add('testHover')
                """)
            expect("getComputedStyle(document.querySelector('[data-id=office] .hostDefault')).opacity==='1'", "hover exposes the set-default action")
            screenshot("-connected")
            js("document.querySelector('[data-id=office] .hostDefault').click()")
            expect("""
                pageHost==='office' && !elById('hostDialog').open && elById('activeHost').innerText.includes('Office Mac') &&
                elById('sessions').innerText.includes('Remote workspace') && document.querySelectorAll('#sessions > .heading').length===1 &&
                document.querySelectorAll('#sessions > .recent .heading').length===1 &&
                selected.cwd==='/remote' && providers.length===1 && !elById('prompt').value &&
                !elById('attachFiles').offsetWidth && !elById('openMemory').offsetWidth
                ""","host switch replaces projects and keeps the local draft private")
            expect("providers[0]?.quotas?.[0]?.label==='5h' && providers[0].quotas[0].remaining===67 && elById('stats').innerText.includes('67%')","remote host quota data is fetched and shown")
            expect("selected.mode==='review' && !elById('mode').querySelector('option[value=full-access]')","a restricted host never invents full access")
            js("""
                window.blockedRemotePath=false
                savedHostAPI('openDocument',{path:'/tmp/example.md'}).catch(e=>window.blockedRemotePath=String(e).includes('AI_HOST_UNSUPPORTED'))
                """)
            expect("blockedRemotePath", "remote paths are rejected by the native bridge")
            expect("$('tokenStats').hidden", "old Paseo servers do not show local usage")
            js("window.hasTokenUsage=true;void refresh()")
            expect("!$('tokenStats').hidden && !$('tokenStats').disabled", "remote token capability enables report")
            js("$('tokenStats').click()")
            expect("window.reportHost==='office' && !$('statsView').hidden && document.querySelector('.tsHostChip span').textContent==='Office Mac' && !$('tsEmpty').hidden", "remote report shows its own Host")
            js("window.testTrend=true; $('statsRefresh').click()")
            expect("$('tsHeroTotal').textContent==='12.76' && $('tsHeroTotal').title==='12,762,463 tokens' && $('tsHeroTotal').nextElementSibling.textContent==='M Tokens'", "million tokens with exact hover total")
            js("$('tsHeroTotal').click()")
            expect("$('tsHarnessDialog').open && $('tsTrend').querySelector('svg path:last-child').getAttribute('d').split('L').length===7 && $('tsTrend').innerText.includes('5,512,463')", "daily selected metric at the host date")
            screenshot("-token-trend")
            js("$('tsHarnessTabs').querySelector('[data-metric=turns]').click(); $('tsTrend').querySelector('[role=slider]').dispatchEvent(new KeyboardEvent('keydown',{key:'ArrowLeft'}))")
            expect("$('tsTrend').querySelector('[role=slider]').getAttribute('aria-valuenow')==='5' && $('tsTrend').querySelector('.tsTrendHead span').textContent.includes('5')", "metric switch and keyboard navigation")
            js("$('tsHarnessClose').click(); $('tsMetricCached').click()")
            expect("$('tsHarnessDialog').open && $('tsTrend').innerText.includes('0 tokens') && !$('tsTrend').innerHTML.includes('NaN')", "empty cached trend displays zero")
            js("$('tsHarnessClose').click(); delete window.testTrend")
            js("$('statsBack').click(); $('togglePreview').click()")
            expect("!$('fileTree').hidden && $('fileRows').querySelector('button')?.dataset.path==='note.md' && !$('memoryTab').offsetWidth", "remote tree and private memory boundary")
            js("""
               window.pathMenuAt=node=>node.dispatchEvent(new MouseEvent('contextmenu',{bubbles:true,cancelable:true,clientX:innerWidth-45,clientY:188}))
               pathMenuAt($('fileRows').querySelector('button span'))
            """)
            expect("!$('menu').hidden && $('menu').children.length===1 && $('menu').textContent===word('copyPath')","remote tree offers only copy path")
            js("$('menu').firstElementChild.click()")
            check(wait { controller.pasteboard.string(forType:.string)=="/remote/note.md" }, "copy remote absolute file path")
            js("rich('![](/remote/photo.png)').querySelector('.link').click()")
            expect("$('previewBody').querySelector('img')?.naturalWidth===1 && file?.workspace && file.path==='photo.png' && $('filesTab').getAttribute('aria-pressed')==='true'", "display remote image via host fileRead")
            js("pathMenuAt($('previewBody').querySelector('img'))")
            expect("!$('menu').hidden && $('menu').children.length===1 && $('menu').textContent===word('copyPath')","remote image never targets local Finder")
            js("$('menu').firstElementChild.click()")
            check(wait { controller.pasteboard.string(forType:.string)=="/remote/photo.png" }, "copy remote image path")
            js("void openFile('/remote/note.md')")
            expect("$('previewBody').querySelector('h1')?.textContent==='Remote note' && !$('fileContext').hidden && !$('fileSave').hidden", "remote assistant absolute file link")
            js("$('fileContext').click()")
            expect("promptText().includes('# Remote note') && !current && attachments.length===1", "remote file is an unsent context")
            js("attachments=[];renderContexts();$('closePreview').click();window.hasTokenUsage=false")
            controller.aiPending = ["title":"Offline check", "text":"Remote draft", "newChat":true,
                                    "cwd":"/remote", "harness":"codex"]
            controller.activeWebEditor?.aiEvent(["type":"compose"])
            expect("!current && $('title').textContent==='Offline check' && $('prompt').value==='Remote draft' && selected.mode==='review' && selected.cwd==='/remote' && selected.groupId==='remote' && selected.provider==='codex' && $('draftReview').hidden && sessions.length===1", "compose on restricted host stays in the local UI")
            js("""
                mockHosts.hosts[1].connected=false
                hosts.event(mockHosts)
                """)
            expect("pageHost==='office' && !elById('startupError').hidden && elById('prompt').disabled && !elById('sessions').children.length","disconnect blocks sending and opening local paths")
            js("mockHosts.hosts[1].connected=true;hosts.event(mockHosts)")
            expect("elById('startupError').hidden && elById('prompt').value==='Remote draft' && $('title').textContent==='Offline check' && selected.cwd==='/remote'","reconnection restores only the remote draft")
            js("""
                window.studio={id:'studio',name:'Studio Mac',connected:true,latencyMs:9}
                mockHosts.hosts.push(studio,{id:'disabled',name:'Disabled',enabled:false,connected:true})
                hosts.event(mockHosts)
                document.querySelector('#sessions .row>button').click()
                """)
            expect("current?.id==='same' && $('messages').innerText.includes('office answer') && !loading","select office conversation")
            js("$('more').click()")
            expect("window.olderRequest?.limit===200 && olderRequest.before===2 && $('more').hidden && [...messages.keys()].join(',')==='1,2'",
                   "load earlier messages requests 200 before the oldest message and prepends the last page")
            expect("document.querySelector('#sessions .active .sessionBadge svg[data-harness=codex] use')?.getBBox().width>0","remote chat draws the Codex logo")
            js("$('prompt').value='office only';$('activeHost').click()")
            expect("""
                !$('hostMenu').hidden && $('hostChoices').childElementCount===3 && !document.querySelector('#hostChoices [data-id=disabled]') &&
                document.activeElement.matches('#hostChoices [data-id=office][aria-checked=true]') &&
                $('hostChoices').innerText.includes('24 ms') && $('hostMenu').getBoundingClientRect().bottom <= $('activeHost').getBoundingClientRect().top
                ""","quick menu shows connected hosts, latency and checked default above its trigger")
            screenshot("-host-menu")
            js("""
                document.activeElement.dispatchEvent(new KeyboardEvent('keydown',{key:'ArrowDown',bubbles:true}))
                studio.latencyMs=13;hosts.event(mockHosts)
                """)
            expect("document.activeElement.dataset.id==='studio' && document.activeElement.innerText.includes('13 ms')","latency updates preserve keyboard focus")
            js("studio.connected=false;hosts.event(mockHosts)")
            expect("!document.querySelector('#hostChoices [data-id=studio]') && document.activeElement.dataset.id==='office'","drop disconnected hosts while open")
            js("studio.connected=true;hosts.event(mockHosts);window.failSwitch=true;document.querySelector('#hostChoices [data-id=studio]').click()")
            expect("!$('notice').hidden && pageHost==='office' && mockHosts.active==='office' && current?.id==='same' && $('prompt').value==='office only'","failed switch keeps the default, transcript and draft")
            js("window.failSwitch=false;switchHost('studio')")
            expect("""
                !loading && mockHosts.active==='studio' && pageHost==='studio' && $('hostMenu').hidden && $('sessions').innerText.includes('Studio workspace') &&
                !current && !document.querySelector('#sessions .active') && !$('messages').childElementCount && !$('prompt').value
                ""","unvisited host starts blank even if another host has the same session ID")
            expect("providers[0]?.quotas?.[0]?.remaining===41 && elById('stats').innerText.includes('41%')","remote quota data follows the selected host")
            expect("selected.mode==='full-access' && edited().mode==='full-access' && elById('mode').parentElement.classList.contains('elevated')","new remote draft shows and submits full access")
            js("hPick(elById('mode'),'auto');controls()")
            expect("edited().mode==='auto' && !elById('mode').parentElement.classList.contains('elevated')","remote manual mode beats defaults after redraw")
            js("newSession('/remote','remote')")
            expect("edited().mode==='full-access'","a workspace chat gets the remote full access default again")
            js("document.querySelector('#sessions .row>button').click()")
            expect("!loading && $('messages').innerText.includes('studio answer')","open distinct history on second host")
            expect("!selected.mode && !modelOptions().mode","opening a prior remote chat without a mode never escalates it")
            js("void api('recall').then(r=>window.rememberedHosts=r.lastChats);switchHost('office')")
            expect("""
                window.rememberedHosts?.office==='same' && window.rememberedHosts.studio==='same' &&
                !loading && pageHost==='office' && document.querySelector('#sessions .row.active[data-id=same]') &&
                $('messages').innerText.includes('office answer') && !$('messages').innerText.includes('studio answer') && $('prompt').value==='office only'
                ""","switch restores both panes and the correct host draft, persisting only IDs")
            js("window.delayHistory=true;switchHost('studio')")
            expect("pageHost==='studio' && loading && !!window.releaseHistory","delayed remote history in flight")
            js("window.delayHistory=false;switchHost('office')")
            expect("pageHost==='office' && !loading && $('messages').innerText.includes('office answer')","rapid switch returns to office")
            js("releaseHistory()")
            expect("current?.title==='office conversation' && $('messages').innerText.includes('office answer')","ignore obsolete remote history")
            js("document.querySelector('[data-bucket=running]').click()")
            expect("document.querySelector('#taskMenu [data-host=studio]')?.innerText.includes('Studio Mac') && !document.querySelector('#taskMenu [data-host=disabled]')","online host summary keeps colliding ids separate")
            js("document.querySelector('.taskScope').click()")
            expect("!document.querySelector('#taskMenu [data-host=studio]')","scope to this host only")
            js("document.querySelector('.taskScope').click()")
            expect("!!document.querySelector('#taskMenu [data-host=studio]')","restore all hosts")
            js("document.querySelector('#taskMenu [data-host=studio]').click()")
            expect("pageHost==='studio' && !loading && current?.id==='same' && $('messages').innerText.includes('studio answer')","jump to the session on its own host")
            js("switchHost('office')")
            expect("pageHost==='office' && !loading && $('prompt').value==='office only'","task jump preserves draft")
            js("""
                window.baseRemoteAPI=api
                const target={id:'dsh',name:'DSH',available:true,models:['remote'],fullAccessMode:'yolo',modes:['yolo']}
                const allowSource=p=>Object.assign(p,{fullAccessMode:'full-access',modes:['review','full-access']})
                api=async(action,o={})=>{
                  if(action==='state'){
                    const data=await baseRemoteAPI(action,o)
                    allowSource(data.providers[0])
                    data.providers.push(target)
                    data.sessions[0].mode='full-access'
                    if(window.createdBranch) data.sessions.push({...remoteChat(),...createdBranch,id:'transfer'})
                    return data
                  }
                  if(action==='create'){window.createdBranch=o;return {id:'transfer',mode:o.mode}}
                  if(action==='history' && o.id==='transfer') return {session:{...remoteChat(),...createdBranch,id:'transfer'},messages:[]}
                  return baseRemoteAPI(action,o)
                }
                providers.push(target)
                allowSource(selectedProvider())
                current.mode=selected.mode='full-access'
                decorate()
                document.querySelector('#messages .fork').click()
                """)
            expect("!!document.querySelector('#menu [data-harness=dsh]')","remote handoff offers target host harnesses")
            js("document.querySelector('#menu [data-harness=dsh]').closest('button').click()")
            expect("document.querySelector('.reviewSheet textarea')?.value.includes('office answer')","remote history preview uses only projected messages")
            js("document.querySelector('.reviewSheet .primary').click()")
            expect("!loading && current?.id==='transfer' && createdBranch.mode==='yolo' && createdBranch.cwd==='/remote' && $('prompt').value.includes('office answer') && !messages.size","remote transfer uses the native Full Access id and editable unsent context")
            js("api=baseRemoteAPI;void openSession('same')")
            expect("current?.id==='same' && !loading","return from remote transfer")
            js("window.deleted=true;switchHost('studio')")
            expect("pageHost==='studio' && !loading && !current && !$('messages').childElementCount && !$('prompt').value","missing chat clears the old transcript and draft")
            js("window.deleted=false;switchHost('office')")
            expect("pageHost==='office' && !loading && current?.id==='same'","office selection survives deletion on other host")
            js("$('newSession').click();switchHost('studio')")
            expect("pageHost==='studio' && !loading && !current && $('sessions').querySelector('.row')","removed selection stays blank")
            js("switchHost('office')")
            expect("pageHost==='office' && !loading && !current && !$('messages').childElementCount && !document.querySelector('#sessions .active')","an explicit new conversation remains unselected")
            js("void api('recall').then(r=>window.emptySelection=r.lastChats.office==='' && r.lastChats.studio==='')")
            expect("window.emptySelection","persist empty and deleted chat selections independently")
            js("elById('hubSchedules').click()")
            expect("schedules.isOpen() && elById('scheduleSources').hidden && document.querySelector('.scheduleRow[data-id=remote-task]')?.innerText.includes('Remote daily')","schedules are loaded from the selected host")
            js("elById('hubHosts').click()")
            expect("document.querySelector('[data-id=office][aria-current=true]') && !document.querySelector('[data-id=local] .hostDefault').hidden","checkmark follows selected host")
            js("document.querySelector('[data-id=local] .hostDefault').click()")
            expect("pageHost==='local' && elById('prompt').value.includes('selected text') && providers.length===5 && !elById('sessions').innerText.includes('Remote workspace')","restore the local project and draft")
            expect("schedules.isOpen() && !document.querySelector('.scheduleRow') && !elById('scheduleAdd').disabled","host switch replaces schedules even when the task page is open")
            js("api=savedHostAPI;void hosts.refresh()")
            expect("schedules.isOpen() && !document.querySelector('main').offsetWidth && !elById('scheduleAdd').disabled && !elById('scheduleList').children.length","schedules replace the chat and start empty")
            js("elById('scheduleAdd').click()")
            expect("elById('scheduleDialog').open && elById('scheduleTarget').value==='new-agent' && elById('scheduleMode').value!=='full-access'","new schedule defaults to ordinary permissions")
            js("""
                elById('scheduleName').value='Daily review'
                elById('schedulePrompt').value='Review recent changes'
                elById('scheduleEvery').value='0'
                elById('scheduleSave').click()
                """)
            expect("elById('scheduleDialog').open && !elById('scheduleError').hidden","invalid frequency does not create a job")
            js("elById('scheduleEvery').value='1440';elById('scheduleSave').click()")
            expect("!elById('scheduleDialog').open && document.querySelector('.scheduleRow[data-status=active]')?.innerText.includes('Daily review')","create a future task on this host")
            js("document.querySelector('.scheduleRow').click()")
            expect("elById('scheduleDialog').open && elById('scheduleTarget').disabled && elById('schedulePrompt').value==='Review recent changes'","inspect schedule and lock target kind")
            js("""
                elById('scheduleName').value='Morning review'
                elById('scheduleCadence').value='cron'
                elById('scheduleCadence').dispatchEvent(new Event('change'))
                elById('scheduleCron').value='0 8 15 8 *'
                elById('scheduleTimezone').value='Asia/Shanghai'
                elById('scheduleMaxRuns').value='3'
                elById('scheduleSave').click()
                """)
            expect("!elById('scheduleDialog').open && document.querySelector('.scheduleRow')?.innerText.includes('Morning review')","save cron expression and name")
            screenshot("-schedules")
            js("document.querySelector('.scheduleRow').click()")
            expect("elById('scheduleDialog').open && elById('scheduleTimezone').value==='Asia/Shanghai' && elById('scheduleMaxRuns').value==='3'","restore timezone and run limit")
            screenshot("-schedule-edit")
            js("elById('scheduleToggle').click()")
            expect("!elById('scheduleDialog').open && document.querySelector('.scheduleRow[data-status=paused]')","pause task")
            js("elById('scheduleStatus').value='active';elById('scheduleStatus').dispatchEvent(new Event('change'))")
            expect("!document.querySelector('.scheduleRow')","filter by status")
            js("elById('scheduleStatus').value='';elById('scheduleStatus').dispatchEvent(new Event('change'));document.querySelector('.scheduleRow').click()")
            expect("elById('scheduleDialog').open","inspect paused task")
            js("elById('scheduleToggle').click()")
            expect("!elById('scheduleDialog').open && document.querySelector('.scheduleRow[data-status=active]')","resume task")
            js("document.querySelector('.scheduleRow').click()")
            expect("elById('scheduleDialog').open","inspect resumed task")
            js("elById('scheduleDelete').click()")
            expect("!elById('scheduleConfirm').hidden && elById('scheduleRemove').innerText.includes('Morning review')","delete requires explicit confirmation")
            js("elById('scheduleCancel').click()")
            expect("elById('scheduleDialog').open && elById('scheduleConfirm').hidden","cancel delete without closing details")
            js("elById('scheduleDelete').click();elById('scheduleConfirm').click()")
            expect("!elById('scheduleDialog').open && !document.querySelector('.scheduleRow')","delete schedule")
            // Both external schedulers can use Codex, and IDs can collide.
            let codexJob = home.appendingPathComponent(".codex/automations/same/automation.toml")
            let paseoJob = home.appendingPathComponent(".paseo/schedules/same.json")
            for file in [codexJob, paseoJob] {
                try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            }
            try """
            id = "same"
            name = "Daily review"
            status = "ACTIVE"
            rrule = "FREQ=DAILY;BYHOUR=9"
            """.write(to: codexJob, atomically: true, encoding: .utf8)
            try #"""
            {"id":"same","name":"Daily review","prompt":"External test","status":"active",
            "cadence":{"type":"cron","expression":"0 9 * * *","timezone":"Asia/Shanghai"},
            "target":{"type":"new-agent","config":{"provider":"codex","cwd":"/tmp"}},
            "updatedAt":"2026-01-01T10:00:00Z","nextRunAt":"2027-03-02T01:00:00Z"}
            """#.write(to: paseoJob, atomically: true, encoding: .utf8)
            js("elById('scheduleRefresh').click()")
            expect("document.querySelectorAll('.scheduleRow[data-id=same]').length===2 && !elById('scheduleSources').hidden","independent schedules with matching names and IDs")
            js("document.querySelector('[data-origin=paseo]').click();document.querySelector('.scheduleRow').click()")
            expect("elById('scheduleDialog').open && elById('schedulePrompt').value==='External test' && elById('scheduleMode').disabled && elById('scheduleExpires').disabled","Paseo schedule uses external details and locks the execution target")
            js("elById('scheduleCancel').click();elById('scheduleAccount').click()")
            expect("elById('scheduleImport').open","account snapshot controls")
            screenshot("-schedule-account")
            js("elById('scheduleJSON').value='[{}]';elById('scheduleImportSave').click()")
            expect("!elById('scheduleImportError').hidden","reject incomplete snapshots")
            js("elById('scheduleJSON').value=JSON.stringify([{name:'Weekly digest',rule:'Monday 09:00 Asia/Shanghai',status:'active'}]);elById('scheduleImportSave').click()")
            expect("!elById('scheduleImport').open && document.querySelectorAll('.scheduleRow').length===2 && document.querySelector('.scheduleRow[data-source=account]')","Codex filter includes account and native tasks only")
            js("document.querySelector('.scheduleRow[data-source=account]').click()")
            expect("elById('scheduleDialog').open && elById('scheduleFields').hidden && elById('scheduleToggle').hidden && !elById('scheduleOfficial').hidden && elById('scheduleDelete').hidden","account task is read-only")
            js("elById('scheduleCancel').click();document.querySelector('.scheduleRow[data-source=codex]').click()")
            expect("elById('scheduleDialog').open && elById('scheduleOfficial').hidden && elById('scheduleSave').hidden","file-only automation is read-only")
            js("elById('scheduleCancel').click();elById('scheduleOrigins').firstChild.click()")
            expect("document.querySelectorAll('.scheduleRow').length===3","all scheduler sources")
            screenshot("-schedule-sources")
            js("elById('scheduleAccount').click();elById('scheduleJSON').value='[]';elById('scheduleImportSave').click()")
            expect("!elById('scheduleImport').open && document.querySelectorAll('.scheduleRow').length===1 && document.querySelector('.scheduleRow[data-source=codex]')","clearing the snapshot keeps Codex tasks")
            try fm.removeItem(at: codexJob)
            try fm.removeItem(at: paseoJob)
            js("elById('scheduleClose').click()")
            expect("!schedules.isOpen() && document.querySelector('main').offsetWidth && elById('prompt').value.includes('selected text')","back to original draft without an automatic run")
            js("elById('modelChoice').click()")
            expect("!elById('picker').hidden && document.querySelectorAll('#harnesses button').length===5 && document.querySelectorAll('#choiceList button').length>1 && [...document.querySelectorAll('#controls select')].every(o=>!o.offsetWidth)", "combined model picker with five harnesses and no native popups")
            js("document.querySelector('#harnesses [data-provider=codex]').click()")
            expect("""
                ['#harnesses','#choiceList'].every(s=>{
                  const svg=document.querySelector(s+' svg[data-harness=codex]')
                  return svg?.viewBox.baseVal.width===716 && getComputedStyle(svg).stroke==='none' &&
                    getComputedStyle(svg).fill==='rgb(255, 255, 255)' && svg.firstChild.getBoundingClientRect().width>=15
                })
                ""","dark Codex picker uses the white OpenAI mark in both columns")
            screenshot("-codex")
            js("document.querySelector('#harnesses [data-provider=qoder]').click()")
            expect("""
                ['dsh','dsh-desktop','qoder'].every(id=>{
                  const svg=document.querySelector('#harnesses svg[data-harness='+id+']')
                  const css=getComputedStyle(svg)
                  return svg.firstChild.getAttribute('href')==='#harness-'+(id==='dsh-desktop'?'dsh':id) &&
                    (id!=='qoder' ? css.fill!=='none' && css.stroke==='none' : css.fill==='none' && css.stroke!=='none')
                })
                ""","dark picker renders the filled whale and interlocking Qoder outline")
            expect("[...elById('choiceList').children].every(b=>b.querySelector('svg[data-harness=qoder]') && b.textContent.startsWith('(Qoder) '))", "each model row includes its harness icon and prefix")
            screenshot("-picker")
            js("elById('filterChoices').value='q-two';elById('filterChoices').dispatchEvent(new Event('input'));elById('filterChoices').dispatchEvent(new KeyboardEvent('keydown',{key:'Enter',bubbles:true}))")
            expect("elById('picker').hidden && selected.provider==='qoder' && selected.model==='q-two' && document.querySelector('#modelChoice>svg[data-harness=qoder]') && document.querySelector('#modelChoice>span').textContent.includes('(Qoder)')", "select harness and model together by keyboard")
            expect("!elById('effort').disabled && [...elById('effort').options].map(o=>o.value).join()===',low,high'", "Qoder loads per-model levels before sending")
            js("elById('effort').parentElement.click()")
            expect("!elById('picker').hidden && elById('choiceList').lastChild.textContent.includes('high')","Qoder reasoning picker opens")
            screenshot("-effort")
            js("elById('choiceList').lastChild.click()")
            expect("selected.effort==='high' && modelOptions().effort==='high'", "send the selected Qoder effort")
            js("elById('modelChoice').click();document.querySelector('#harnesses [data-provider=qoder]').click();elById('choiceList').children[1].click()")
            expect("selected.model==='q-one' && !selected.effort && elById('effort').disabled", "Qoder model without levels clears the old choice")
            js("elById('cwd').parentElement.click()")
            expect("!elById('picker').hidden && elById('harnesses').hidden && document.querySelector('#choiceList button[aria-selected=true] svg')", "custom folder list shows selected entry")
            js("picker.close()")
            js("window.projectPath=Array.from(elById('cwd').options).find(o=>o.value.endsWith('练习')).value;elById('cwd').value=window.projectPath;elById('cwd').dispatchEvent(new Event('change'))")
            expect("elById('cwd').value.endsWith('练习')", "editor project still available")
            expect("elById('provider').querySelector('option[value=antigravity]') && elById('stats').innerText.includes('Antigravity')", "discover agy")
            js("elById('provider').value='antigravity';elById('provider').dispatchEvent(new Event('change'))")
            expect("!elById('signIn').hidden && elById('signIn').innerText.includes('Antigravity')", "Antigravity sign-in button")
            js("elById('signIn').click()")
            check(wait { fm.fileExists(atPath: home.appendingPathComponent("agy.signed").path) }, "ACP Google sign-in")
            expect("selectedProvider().signedIn===true && elById('signIn').hidden && !elById('signIn').disabled && !elById('messages').children.length", "hide Antigravity sign-in after authentication without sending")
            expect("elById('model').querySelector('option[value=neon]') && document.querySelector('#stats [data-provider=antigravity] .quota')?.textContent.includes('63%')", "Antigravity models and remaining quota before first chat")
            screenshot("-antigravity")
            js("elById('harnessConfig').click();hPick(hField('antigravity','model'),'neon');hPick(hField('antigravity','compactAt'),'110%');elById('harnessSave').click()")
            expect("!elById('harnessError').hidden && elById('harnessDialog').open && !hField('antigravity','windowTokens')","Antigravity checks percentages and keeps its own window")
            js("hPick(hField('antigravity','compactAt'),'0.5m');elById('harnessSave').click()")
            expect("!elById('harnessDialog').open","Antigravity accepts fractional millions")
            js("elById('harnessConfig').click()")
            expect("hField('antigravity','compactAt').value==='0.5M'","normalized Antigravity threshold survives reopening")
            js("elById('harnessRestore').click();elById('harnessSave').click()")
            expect("!elById('harnessDialog').open","clear startup settings")
            let moved = home.appendingPathComponent("agy.hidden")
            try fm.moveItem(at: agy, to: moved)
            js("elById('refresh').click()")
            expect("!elById('refresh').disabled", "refresh after CLI removal")
            js("LT.ai.request('state').then(s=>window.available=s.providers.map(p=>p.id)); void 0")
            expect("window.available && Array.from(elById('provider').options).map(o=>o.value).join()===window.available.join() && elById('stats').querySelectorAll('.metrics').length===window.available.length", "only installed harnesses in selector and usage")
            if js("String(window.available.includes('antigravity'))") == "false" {
                expect("!elById('stats').innerText.includes('Antigravity') && elById('signIn').hidden", "hide absent harness and login")
            }
            try fm.moveItem(at: moved, to: agy)
            js("elById('refresh').click()")
            expect("elById('provider').querySelector('option[value=antigravity]') && elById('stats').innerText.includes('Antigravity')", "rediscover installed CLI without restarting")
            expect("providers.every(p=>p.chatModes.filter(m=>m==='full-access').length===1)","full access on all five main harnesses")
            for harness in ["codex", "dsh", "dsh-desktop", "qoder", "antigravity"] {
                js("elById('provider').value='\(harness)';elById('provider').dispatchEvent(new Event('change'))")
                expect("selected.provider==='\(harness)' && modelOptions().mode==='full-access' && elById('mode').value==='full-access' && elById('mode').parentElement.classList.contains('elevated')", "default main mode for \(harness)")
            }
            expect("selected.provider==='antigravity' && elById('signIn').hidden", "keep Antigravity sign-in hidden after switching providers")
            expect("""
                (() => {
                  const p = selectedProvider(), {signedIn,checkingLogin} = p
                  try {
                    delete p.signedIn
                    p.checkingLogin = true
                    controls()
                    if (!elById('signIn').hidden) return false
                    p.checkingLogin = false
                    controls()
                    return !elById('signIn').hidden
                  } finally {
                    Object.assign(p,{signedIn,checkingLogin})
                    controls()
                  }
                })()
                """, "defer the login button during a check and allow sign-in if status remains unknown")
            js("elById('mode').value='';elById('mode').dispatchEvent(new Event('change'))")
            expect("selected.mode==='' && !elById('mode').parentElement.classList.contains('elevated')","explicit lower mode before first message")
            js("window.pickFull=()=>{elById('mode').value='full-access';elById('mode').dispatchEvent(new Event('change'))};pickFull()")
            expect("elById('dialog').open && elById('mode').value==='' && elById('question').textContent.length>10","explicit full access warning")
            js("elById('dismiss').click()")
            expect("!elById('dialog').open && !selected.mode","cancel keeps ordinary permissions")
            js("pickFull()")
            expect("elById('dialog').open","confirm request can be reopened")
            js("elById('accept').click()")
            expect("modelOptions().mode==='full-access' && elById('mode').parentElement.classList.contains('elevated')","full access visibly selected")
            js("window.sampleDraft=elById('prompt').value;newSession();elById('prompt').value=window.sampleDraft;resizePrompt()")
            expect("modelOptions().mode==='full-access' && elById('mode').value==='full-access'","new chat selects Full Access")
            expect("!elById('sessions').querySelector('.pinned') && !Array.from(elById('sessions').querySelectorAll('.heading')).some(h=>h.textContent.includes('Pinned')) && !!elById('sessions').querySelector('.heading .addChat')","empty projects are visible without an empty pinned area")
            js("""
                window.metric=id=>document.querySelector('#stats .metricGroup[data-provider='+id+']')
                window.showQuota=()=>{
                  const p=providers.find(p=>p.id==='codex')
                  delete p.reason; p.cpu=121.3; p.memory=147*1048576
                  p.quotas=[{label:'5h',remaining:80,reset:Math.floor(Date.now()/1000)+3600},
                            {label:'7d',remaining:0},{label:'expired',remaining:90,reset:1}]
                  renderStats()
                  window.metric('codex').dispatchEvent(new MouseEvent('mouseenter'))
                }
                window.showQuota()
            """)
            expect("!elById('metricInfo').hidden && elById('metricInfo').textContent.includes('80% remaining · 20% used') && elById('metricInfo').textContent.includes('0% remaining · 100% used') && elById('metricInfo').textContent.includes('Resets') && !elById('metricInfo').textContent.includes('expired') && window.metric('codex').querySelectorAll('.quota').length===2", "hover reports both quota windows, reset and expiration")
            expect("elById('metricInfo').textContent.includes('121.3%') && elById('metricInfo').textContent.includes('147 MiB') && elById('metricInfo').getBoundingClientRect().bottom<=innerHeight", "local CPU and memory units, bounded tooltip")
            expect("""
                (() => {
                  window.showQuota()
                  const row=metric('codex'), name=row.querySelector('.metrics b').getBoundingClientRect()
                  const bars=[...row.querySelectorAll('.metrics .quota')]
                  return row.children.length===1 && bars.length===2 &&
                    !/121.3%|MiB/.test(row.textContent) && bars.map(b=>b.textContent).join()==='5h80%,7d0%' &&
                    bars.map(b=>b.querySelector('.track div').style.width).join()==='80%,0%' &&
                    bars.every(b=>{
                      const box=b.getBoundingClientRect()
                      return box.left>name.right && box.top<name.bottom && box.bottom>name.top &&
                        b.querySelector('.track').offsetWidth>0
                    })
                })()
                ""","expanded row places both quota bars beside the name and keeps CPU and memory in the tooltip")
            expect("metric('dsh').querySelector('.metrics .quotaWindows')?.textContent==='—' && !metric('dsh').querySelector('.track')","missing quota is distinct from an empty bar")
            screenshot("-quota-inline")
            js("window.metric('codex').dispatchEvent(new MouseEvent('mouseleave'))")
            expect("elById('metricInfo').hidden", "hover ends on mouse leave")
            js("window.metric('dsh').focus()")
            expect("!elById('metricInfo').hidden && elById('metricInfo').textContent.includes('No quota data reported') && !elById('metricInfo').querySelector('.balance')", "focus shows unavailable quota without inventing a percentage")
            js("window.metric('dsh').dispatchEvent(new KeyboardEvent('keydown',{key:'Escape',bubbles:true}))")
            expect("elById('metricInfo').hidden","escape dismisses usage info")
            js("""
                window.showQuota()
                window.quotaTip=elById('metricInfo').innerText
                window.expandedHeight=elById('monitor').offsetHeight
                elById('toggleMonitor').querySelector('span').click()
                window.showQuota()
                LT.ai.request('recall').then(r=>window.compactSaved=r.usageCollapsed);void 0
                """)
            expect("window.compactSaved && elById('toggleMonitor').getAttribute('aria-expanded')==='false' && elById('stats').classList.contains('compact') && elById('monitor').offsetHeight<expandedHeight","heading collapses usage and persists layout")
            expect("metric('codex').textContent==='0%' && metric('codex').querySelector('svg[data-harness=codex]') && metric('dsh').textContent==='—' && metric('antigravity').textContent==='63%' && !elById('stats').querySelector('.metrics')","compact usage shows lowest remaining, never CPU, with unknown values distinct from zero")
            expect("!elById('metricInfo').hidden && elById('metricInfo').innerText===quotaTip && elById('metricInfo').getBoundingClientRect().left>=elById('sidebar').getBoundingClientRect().right && elById('metricInfo').getBoundingClientRect().right<=innerWidth","compact and expanded usage tooltips agree")
            screenshot("-quota-compact")
            js("""
                metric('codex').dispatchEvent(new MouseEvent('mouseleave'))
                elById('toggleMonitor').focus()
                providers.find(p=>p.id==='codex').quotas=[{label:'now',remaining:3,reset:Date.now()/1000+.85},{label:'7d',remaining:100}]
                renderStats()
                metric('dsh').focus()
                """)
            expect("!elById('metricInfo').hidden && elById('metricInfo').textContent.includes('No quota data reported') && metric('codex').textContent==='3%'","compact quota keyboard and expiring window")
            expect("metric('codex').textContent==='100%' && Array.from(elById('stats').children).every(g=>g.scrollWidth<=g.clientWidth+1)","summary drops expired windows without polling")
            js("elById('toggleMonitor').querySelector('svg').dispatchEvent(new MouseEvent('click',{bubbles:true}));window.showQuota();metric('codex').dispatchEvent(new MouseEvent('mouseleave'))")
            expect("elById('toggleMonitor').getAttribute('aria-expanded')==='true' && metric('codex').querySelectorAll('.quota').length===2 && elById('metricInfo').hidden","arrow restores detailed usage")
            // Exercise an empty machine even when the test Mac has system-wide installations.
            expect("""
                (() => {
                  const installed = providers, prior = selected
                  try {
                    providers = []
                    renderStats()
                    controls()
                    return !elById('provider').value && elById('provider').disabled &&
                      elById('signIn').hidden && elById('send').disabled &&
                      !elById('stats').querySelector('.metrics') && !!elById('stats').textContent
                  } finally {
                    providers = installed
                    selected = prior
                    renderStats()
                    controls()
                  }
                })()
                """, "empty harness list and disabled send")
            let picture = home.appendingPathComponent("tiny.png")
            try Data(base64Encoded:"iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")?.write(to: picture)
            let binary = home.appendingPathComponent("bytes.bin")
            try Data([0,255,0]).write(to: binary)
            var chosen = [binary, picture, md, picture, md]
            AIWorkspace.shared.chooseForTest = { action, panel in
                if action == "export" { return export }
                guard !panel.isSave else { return nil }
                if action == "padPick" && panel.allowsMultipleSelection { return picture }
                if action == "pickAttachments" {
                    return panel.canChooseFiles && panel.allowsMultipleSelection && !chosen.isEmpty ? chosen.removeFirst() : nil
                }
                if action == "pick" { return panel.canChooseFiles && !panel.canChooseDirectories ? md : nil }
                return panel.canChooseDirectories && !panel.canChooseFiles ? other : nil
            }
            expect("elById('cwd').value.endsWith('/Documents/aihub')","new chat resets directory to default")
            js("elById('cwd').value='+';elById('cwd').dispatchEvent(new Event('change'))")
            expect("elById('cwd').value.endsWith('other project')", "add folder through native picker")
            js("LT.ai.request('state').then(r=>window.known=r.directories.includes(elById('cwd').value));void 0")
            expect("window.known","persist directory")
            js("elById('cwd').value=window.projectPath;elById('cwd').dispatchEvent(new Event('change'))")
            expect("elById('cwd').value===window.projectPath", "switch back to known directory")
            js("$('treeTab').click()")
            expect("!$('fileTree').hidden && [...$('fileRows').querySelectorAll('button')].some(b=>b.dataset.path==='Read me.md')", "lazy project file listing")
            var revealed = [URL]()
            AIWorkspace.shared.revealForTest = { revealed.append($0) }
            js("$('rootActions').click()")
            expect("!$('menu').hidden && $('menu').children.length===2 && $('menu').children[0].textContent===word('reveal')", "folder actions from toolbar")
            js("$('menu').firstElementChild.click()")
            check(wait { revealed.last?.resolvingSymlinksInPath().path == folder.resolvingSymlinksInPath().path }, "reveal project root")
            js("$('fileQuery').value='Read me';$('fileQuery').dispatchEvent(new Event('input'))")
            expect("$('fileRows').querySelectorAll('button').length===1 && $('fileRows').querySelector('button').dataset.path==='Read me.md'", "workspace file search")
            js("pathMenuAt($('fileRows').querySelector('button span'))")
            expect("!$('menu').hidden && $('menu').children.length===2 && $('menu').lastElementChild.textContent===word('copyPath') && $('menu').getBoundingClientRect().right<=innerWidth", "file search result action menu fits panel edge")
            js("$('menu').lastElementChild.click()")
            check(wait { controller.pasteboard.string(forType:.string)?.hasSuffix("/notes 练习/Read me.md")==true }, "copy local file path including spaces")
            js("$('fileRows').querySelector('button').dispatchEvent(new KeyboardEvent('keydown',{key:'F10',shiftKey:true,bubbles:true}))")
            expect("!$('menu').hidden && $('menu').firstElementChild===document.activeElement","keyboard file actions")
            js("$('menu').firstElementChild.click()")
            check(wait { revealed.last?.resolvingSymlinksInPath().path == md.resolvingSymlinksInPath().path }, "reveal search result in Finder")
            js("$('fileRows').querySelector('button').click()")
            expect("$('previewBody').querySelector('h1')?.textContent==='Local note' && !$('fileSave').hidden && !$('previewBody').querySelector('script')", "workspace Markdown preview")
            js("""
              const selectedHeading=$('previewBody').querySelector('h1')
              getSelection().selectAllChildren(selectedHeading)
              window.nativeCopy=pathMenuAt(selectedHeading)
              getSelection().removeAllRanges()
            """)
            expect("window.nativeCopy && $('menu').hidden","preserve native text selection menu")
            js("pathMenuAt($('previewBody').querySelector('h1'))")
            expect("!$('menu').hidden && $('menu').children.length===2","preview body file actions")
            screenshot("-preview-actions")
            js("$('menu').firstElementChild.click()")
            check(wait { revealed.count==3 && revealed.last?.resolvingSymlinksInPath().path == md.resolvingSymlinksInPath().path }, "reveal preview file")
            js("$('fileSave').click()")
            check(wait { (try? Data(contentsOf: export)) == (try? Data(contentsOf: md)) }, "save a byte-identical preview copy")
            let original = try Data(contentsOf: md)
            try "# Changed note".write(to: md, atomically: true, encoding: .utf8)
            expect("$('previewBody').querySelector('h1')?.textContent==='Changed note'", "preview follows atomic saves")
            try original.write(to: md, options: .atomic)
            expect("$('previewBody').querySelector('h1')?.textContent==='Local note'", "preview follows second save")
            js("explorer.reset()")
            js("$('hubPad').click()")
            expect("!$('padView').hidden && !$('padText').disabled && $('padStatus').textContent.includes('v0') && !document.querySelector('main').offsetWidth && !$('preview').offsetWidth && !$('padTab') && $('hubSchedules').nextElementSibling===$('hubPad')", "shared note opens in the main area from toolbar")
            js("$('hubPad').click()")
            expect("$('padView').hidden && $('hubPad').getAttribute('aria-pressed')==='false'", "toggle note off")
            js("$('hubSchedules').click()")
            expect("!$('scheduleView').hidden","switch from chat to schedules")
            js("$('hubPad').click()")
            expect("$('scheduleView').hidden && !$('padView').hidden && $('hubPad').getAttribute('aria-pressed')==='true'","shared note replaces schedules")
            js("$('padClose').click()")
            expect("$('padView').hidden && document.querySelector('main').offsetWidth>0","return to conversation")
            js("$('hubPad').click()")
            js("$('padText').value='Initial';$('padText').dispatchEvent(new Event('input'));$('padSave').click()")
            expect("$('padStatus').textContent.includes('v1')", "manual note sync")
            js("void scratchpad.append('Second')")
            expect("$('padStatus').textContent.includes('v2') && $('padText').value==='Initial\\n\\nSecond'", "append preserves the existing note")
            js("$('padHistory').click()")
            expect("!!$('padVersions').querySelector('small')", "note version history")
            js("$('padVersions').querySelector('button').click()")
            expect("$('padVersions').querySelector('pre')?.textContent==='Initial'", "note snapshot")
            js("$('padVersions').querySelectorAll('button')[1].click()")
            expect("$('padStatus').textContent.includes('v3') && $('padText').value==='Initial'", "restoring creates another version")
            js("$('padText').setSelectionRange(7,7);$('padAttach').click()")
            expect("$('padStatus').textContent.includes('v4') && $('padRich').querySelector('img')?.naturalWidth>0", "picker inserts verified photo and loads thumbnail")
            js("$('padRich').querySelector('.padCard div button:last-child').click()")
            expect("!$('menu').hidden && $('menu').children.length===4", "attachment actions")
            js("$('menu').firstElementChild.click()")
            check(wait { (try? Data(contentsOf: export)) == (try? Data(contentsOf: picture)) }, "pad download verifies original bytes")
            js("const dt=new DataTransfer();dt.items.add(new File(['# Pad file'], 'Example.md'));dt.items.add(new File(['zip'], 'archive.zip'));$('padRich').dispatchEvent(new DragEvent('drop',{bubbles:true,dataTransfer:dt}));void 0")
            expect("$('padJobs').hidden && $('padRich').querySelectorAll('.padCard').length===3", "multiple dropped files retain order")
            js("$('padRich').querySelectorAll('.padCard')[1].querySelector('div button').click()")
            expect("document.querySelector('.padDocument h1')?.textContent==='Pad file'", "attachment Markdown uses safe renderer")
            js("document.querySelector('.padDocument').close();$('padRich').querySelector('.padCard div button:last-child').click()")
            expect("!$('menu').hidden", "show attachment removal action")
            js("$('menu').lastElementChild.click()")
            expect("$('dialog').open", "removing an attachment requires confirmation")
            js("$('accept').click()")
            expect("$('padRich').querySelectorAll('.padCard').length===2 && !$('padRich').querySelector('img')", "only selected reference removed")
            js("""
               (() => {
                 const paste=new Event('paste',{bubbles:true,cancelable:true})
                 const data=new Uint8Array(300000)
                 data[299999]=42
                 Object.defineProperty(paste,'clipboardData',{value:{files:[new File([data],'pasted.bin')]}})
                 $('padRich').dispatchEvent(paste)
               })()
               """)
            expect("$('padJobs').hidden && $('padRich').textContent.includes('pasted.bin')", "paste a multi-chunk binary file")
            js("$('padRich').querySelectorAll('.padCard')[2].querySelector('div button').click()")
            var pasted = Data(count: 300000)
            pasted[299999] = 42
            check(wait { (try? Data(contentsOf: export)) == pasted }, "chunked binary round trip")
            js("$('padRich').querySelector('.padCard div button:last-child').click()")
            expect("!$('menu').hidden", "draft action visible on local Host")
            js("$('menu').children[2].click()")
            expect("$('padView').hidden && attachments.length===1 && attachments[0].name==='Example.md'", "verified attachment added to draft")
            js("document.querySelector('#contexts .chip button:last-child').click()")
            expect("attachments.length===0", "remove local file from draft without sending")
            js("$('hubPad').click()")
            expect("!$('padView').hidden && !$('padRich').hidden","note preview survives navigation")
            screenshot("-shared-note")
            js("$('padRender').click();$('padText').setSelectionRange(0,4);$('padContext').click()")
            expect("attachments.length===1 && attachments[0].text==='Init'", "only selected text added to the draft")
            js("document.querySelector('#contexts .chip button:last-child').click()")
            expect("attachments.length===0 && $('padView').hidden", "leave note and remove excerpt")
            js("LT.ai.request('context',{source:'pick'}).then(r=>window.picked=r.text);void 0")
            expect("window.picked?.includes('Local note')", "native context file picker")
            js("elById('provider').value='qoder';elById('provider').dispatchEvent(new Event('change'))")
            expect("elById('model').querySelector('option[value=q-two]') && !elById('signIn').hidden && !elById('signIn').disabled", "Qoder models before first chat and manual sign-in")
            js("elById('attachFiles').click()")
            expect("attachments[0]?.kind==='path' && document.querySelector('#contexts small').textContent==='Path only'","binary attachment is visibly path-only")
            js("document.querySelector('#contexts .chip button:last-child').click();elById('attachFiles').click()")
            expect("attachments.length===1 && document.querySelector('#contexts img')?.naturalWidth===1 && !promptText().includes('iVBOR')", "image thumbnail and text-only draft")
            js("document.querySelector('#contexts img').click()")
            expect("elById('photo').open && document.querySelector('#photo img').naturalWidth===1", "preview the selected image")
            js("document.querySelector('#photo button').click();elById('attachFiles').click()")
            expect("attachments.length===2 && promptText().includes('Local note') && !elById('photo').open && !elById('messages').children.length", "mixed attachments do not auto-send")
            expect("elById('notice').hidden || elById('notice').getBoundingClientRect().bottom<elById('controls').getBoundingClientRect().top", "notices leave the composer accessible")
            screenshot("-attachments")
            js("document.querySelector('#contexts .clear').click()")
            expect("!attachments.length && !elById('contexts').children.length && !promptText().includes('Local note')", "remove all before sending")
            screenshot("-start")
            js("elById('signIn').click()")
            check(wait { fm.fileExists(atPath: home.appendingPathComponent("requested-login").path) }, "Qoder login command")
            expect("elById('signIn').hidden && !elById('signIn').disabled && !elById('provider').disabled && !elById('messages').children.length", "no automatic send")
            js("elById('provider').value='dsh';elById('provider').dispatchEvent(new Event('change'))")
            expect("!elById('send').disabled && elById('provider').value==='dsh'", "choose provider")
            js("elById('attachFiles').click()")
            expect("attachments.length===1 && document.querySelector('#contexts small').textContent==='Image'", "native image capability after discovery")
            js("elById('attachFiles').click()")
            expect("attachments.length===2 && attachments[1].kind==='text'", "text and image ready for first turn")
            js("elById('send').click()")
            expect("current?.mode==='full-access'","first chat carries full access to the helper")
            expect("document.querySelector('#sessions .row .spinner') && !elById('newSession').disabled", "running session spinner")
            expect("document.querySelector('[data-bucket=running] b').textContent==='1'", "running count does not duplicate recent chat")
            expect("document.querySelector('#sessions .spinner ~ .sessionBadge:last-child [data-harness=dsh]')","running status precedes the trailing harness")
            js("elById('newSession').click()")
            expect("document.querySelector('#sessions .row .unread') && !document.querySelector('#sessions .spinner')", "unread completion outside active session")
            js("window.searchButton=elById('toggleSearch');window.searchInput=elById('search')")
            expect("elById('addGroup').nextElementSibling===searchButton && searchButton.getAttribute('aria-expanded')==='false' && !searchInput.getClientRects().length", "conversation search collapsed after new group by default")
            js("searchButton.click()")
            expect("document.activeElement===searchInput && searchInput.getClientRects().length && searchButton.getAttribute('aria-expanded')==='true' && getComputedStyle(searchButton).color!==getComputedStyle(elById('addGroup')).color", "search opens with focus and highlights its icon")
            js("searchInput.value='no-session-has-this-name';searchInput.dispatchEvent(new Event('input'))")
            expect("!sessions.length && document.querySelector('#sessions .note')", "filter the conversation list")
            expect("document.querySelector('[data-bucket=review] b').textContent==='1'", "search preserves global unread count")
            js("document.querySelector('[data-bucket=review]').click()")
            expect("!elById('taskMenu').hidden && elById('taskMenu').querySelectorAll('button').length===1","review menu includes unread outside search")
            js("elById('taskMenu').dispatchEvent(new KeyboardEvent('keydown',{key:'Escape',bubbles:true}))")
            expect("elById('taskMenu').hidden && document.activeElement.dataset.bucket==='review'","Escape closes task menu and restores focus")
            js("searchButton.click()")
            expect("searchButton.getAttribute('aria-expanded')==='false' && !searchInput.value && !searchInput.getClientRects().length && document.querySelector('#sessions .row .unread')", "closing search restores all conversations and unread state")
            js("document.dispatchEvent(new KeyboardEvent('keydown',{key:'f',metaKey:true}))")
            expect("document.activeElement===searchInput && searchButton.getAttribute('aria-expanded')==='true'", "Command-F opens hidden search")
            js("searchInput.dispatchEvent(new KeyboardEvent('keydown',{key:'Escape',bubbles:true}))")
            expect("document.activeElement===searchButton && elById('searchBox').hidden", "Escape closes search and restores focus")
            js("window.projectAdd=()=>document.querySelector('#sessions .heading .addChat');projectAdd()?.focus()")
            expect("projectAdd()?.getAttribute('aria-label').includes('练习') && (projectAdd().focus(),document.activeElement===projectAdd()) && !document.querySelector('#sessions .pinned .addChat')", "workspace add icon on keyboard focus")
            js("document.querySelector('#sessions .heading button').click()")
            expect("document.querySelector('#sessions .heading button').getAttribute('aria-expanded')==='false'","collapse folder before creating a chat")
            js("projectAdd().click()")
            expect("!current && elById('cwd').value===projectPath && !elById('cwd').disabled && document.activeElement===elById('prompt') && document.querySelector('#sessions .heading button').getAttribute('aria-expanded')==='true' && sessions.length===1","workspace shortcut opens a draft in that folder without sending")
            js("document.querySelector('[data-bucket=review]').click();elById('taskMenu').querySelector('button').click()")
            expect("document.querySelector('#messages .link') && elById('provider').disabled && elById('cwd').disabled", "stream and lock")
            expect("elById('taskMenu').hidden && document.querySelector('[data-bucket=review] b').textContent==='0'","review opens the matching chat and clears its count")
            expect("!attachments.length && elById('messages').textContent.includes('tiny.png') && !elById('messages').textContent.includes('iVBOR')","history keeps image reference without payload")
            js("elById('modelChoice').click()")
            expect("!elById('picker').hidden && elById('harnesses').hidden && document.querySelectorAll('#choiceList button').length>1 && [...elById('choiceList').children].every(b=>b.querySelector('svg[data-harness=dsh]'))", "bound chat only offers models from the original harness")
            js("picker.close()")
            js("window.boundOptions=JSON.stringify(edited());void hideElsewhere('dsh')")
            expect("""
              current?.provider==='dsh' && selectedProvider()?.id==='dsh' && JSON.stringify(edited())===boundOptions &&
              elById('modelChoice').getAttribute('aria-disabled')==='true' && !elById('provider').querySelector('option[value=dsh]')
            ""","hiding a bound harness preserves the chat and prevents selecting hidden models")
            js("elById('modelChoice').click();elById('harnessConfig').click();hToggle('dsh').click();elById('harnessSave').click()")
            expect("!elById('harnessDialog').open && elById('picker').hidden && elById('modelChoice').getAttribute('aria-disabled')==='false' && JSON.stringify(edited())===boundOptions","show the original models again without rebinding")
            expect("!document.querySelector('#sessions .row .unread')", "opening completed session marks it read")
            expect("!document.body.innerText.includes('secret-test-marker') && !!document.querySelector('.remember')", "offer memory without exposing context")
            for save in [false, true] {
                js("document.querySelector('.remember').click()")
                guard wait({ controller.window?.attachedSheet != nil }), let sheet = controller.window?.attachedSheet
                else { print("AI FAIL native approval"); return 1 }
                controller.window?.endSheet(sheet, returnCode: save ? .alertFirstButtonReturn : .alertSecondButtonReturn)
                wait { controller.window?.attachedSheet == nil }
                let expected = save ? "secret-test-marker\nSave this preference\n" : "secret-test-marker"
                check(wait { (try? String(contentsOf: memory, encoding: .utf8)) == expected }, save ? "confirmed append" : "cancel memory")
            }
            let linkOwner = AppDelegate()
            linkOwner.primarySession = home.appendingPathComponent("link-restore.json")
            controller.editorOwner = linkOwner
            let html = home.appendingPathComponent("Report 练习.HTML")
            let externalText = home.appendingPathComponent("other.txt")
            try "<h1>Fixture</h1>".write(to:html,atomically:true,encoding:.utf8)
            try "external".write(to:externalText,atomically:true,encoding:.utf8)
            let openInBrowser = PluginWebLink.openInBrowser
            var browserDocuments = [URL]()
            PluginWebLink.openInBrowser = { url,done in browserDocuments.append(url); done(true) }
            defer { PluginWebLink.openInBrowser = openInBrowser }
            let beforeLinks = controller.tabs.count
            let destination = "https://example.org/notes?a=one%20two&b=2#results"
            js("window.webNote=document.querySelector('#messages .answer a.link')")
            expect("webNote?.textContent==='《编译 Skill 后的 19.5% 提速》' && webNote.href===webNote.title && webNote.href==='\(destination)' && webNote.tabIndex===0", "Markdown web link in conversation history keeps the title, query and fragment")
            screenshot("-links")
            js("webNote?.click()")
            check(wait { browserDocuments.first?.absoluteString == destination }, "clicking a reply opens the exact URL in the default browser")
            expect("!elById('messages').hidden && elById('preview').hidden && webNote.isConnected && location.protocol==='slplugin:'", "a web link does not replace the chat or open the file pane")
            js(#"""
                window.webChecks=''
                ;(async()=>{
                  const invalid=['javascript:alert(1)','data:text/plain,hi','//remote.invalid/notes',
                    'https://','https://name:pass@example.org/','https://bad host','ftp://example.org']
                  let denied=0
                  for(const url of invalid) {
                    if (rich('[bad]('+url+')').querySelector('.link')) return
                    try { await api('openWebLink',{url}) } catch { denied++ }
                  }
                  for(const url of ['file:///tmp/note','/tmp/note','../note.md']) {
                    try { await api('openWebLink',{url}) } catch { denied++ }
                  }
                  window.webChecks=String(denied)
                })()
            """#)
            expect("webChecks==='10'", "reject unsafe web targets in Markdown and in the native bridge")
            expect(#"""
                (() => {
                  const example='[Sample](https://example.org/path)'
                  const noLink=s=>!rich(s).querySelector('a')
                  const doc=rich('**[Help](http://example.org/wiki/Help_(intro))** and '+example)
                  const a=doc.querySelector('strong a')
                  return a?.href==='http://example.org/wiki/Help_(intro)' && doc.querySelectorAll('a').length===2 &&
                    noLink('!'+example) && noLink('`'+example+'`') && noLink('```txt\n'+example+'\n```') &&
                    noLink('[cut](https://example.org/path(') && !rich('[<b>title</b>](https://example.org)').querySelector('b')
                })()
                """#, "balanced URLs, emphasis and multiple links, with inert code, HTML and images")
            check(browserDocuments.count==1 && controller.tabs.count==beforeLinks, "no browser handoff while rendering or rejecting links")
            js("document.querySelector('#messages .answer .link')?.click()")
            check(wait { linkOwner.editors.contains { $0.activeDocument.url?.path == md.resolvingSymlinksInPath().path && $0.preview != nil } }, "project Markdown opens in a separate preview window")
            js("window.clickLink=path=>rich('[Report]('+path+')').querySelector('.link')?.click();clickLink('../private.md#heading')")
            check(wait { linkOwner.editors.contains { $0.activeDocument.url?.path == outside.resolvingSymlinksInPath().path && $0.preview != nil } }, "cross-project Markdown opens in native preview")
            js("clickLink('../Report%20%E7%BB%83%E4%B9%A0.HTML')")
            check(wait { browserDocuments.last?.lastPathComponent == html.lastPathComponent }, "HTML handed to default browser route")
            js("clickLink('../other.txt')")
            check(wait { linkOwner.editors.contains { $0.activeDocument.url?.lastPathComponent == externalText.lastPathComponent && $0.preview == nil } }, "external text opens in the native editor")
            js("""
              window.boundary='';(async()=>{
                const r=await api('openDocument',{id:current.id,path:'../private.md'})
                let denied=0
                for(const path of ['https://example.com','//host/share','..','../missing.md','javascript:alert(1)']){
                  try{await api('openDocument',{id:current.id,path})}catch{denied++}
                }
                window.boundary=Object.keys(r).join()+denied
              })()
            """)
            expect("window.boundary==='opened5' && elById('preview').hidden","no external file data in hub and no scheme or directory handling")
            check(linkOwner.editors.count==3 && controller.tabs.count==beforeLinks, "reopen reuses external window and leaves AI Hub intact")
            for window in linkOwner.editors { window.window?.close() }
            controller.editorOwner = nil
            controller.window?.makeKeyAndOrderFront(nil)
            js("document.querySelector('#messages .answer .link')?.dispatchEvent(new MouseEvent('click',{altKey:true}))")
            expect("document.querySelector('#previewBody h1')?.textContent==='Local note' && !document.querySelector('#previewBody script')", "safe Markdown")
            screenshot("-preview")
            let imagePath = folder.appendingPathComponent("图片 (1).PNG")
            try fm.copyItem(at: picture, to: imagePath)
            let jpg = folder.appendingPathComponent("photo.jpg")
            let bitmap = NSBitmapImageRep(bitmapDataPlanes:nil, pixelsWide:12, pixelsHigh:8, bitsPerSample:8,
                                          samplesPerPixel:3, hasAlpha:false, isPlanar:false, colorSpaceName:.deviceRGB,
                                          bytesPerRow:0, bitsPerPixel:0)!
            bitmap.bitmapData?.initialize(repeating:120, count:bitmap.bytesPerRow*8)
            try bitmap.representation(using:.jpeg, properties:[:])!.write(to:jpg)
            expect("rich('File:/tmp/图.png').querySelector('.link')?.title==='/tmp/图.png' && !rich('https://example.org/pic.jpg').querySelector('.link') && rich('![](photo.jpg)').querySelector('.link')?.textContent==='photo.jpg'", "bare paths, web URLs and empty image labels")
            js("rich('![查看](<图片%20(1).PNG>)').querySelector('.link').click()")
            expect("$('previewBody').querySelector('img')?.naturalWidth===1 && file.path==='图片 (1).PNG' && file.workspace && $('source').hidden","project image link with spaces, non-ASCII and parentheses")
            js("clickLink('file://'+encodeURI(window.projectPath)+'/photo.jpg')")
            expect("$('previewBody').querySelector('img')?.naturalWidth===12 && file.path==='photo.jpg'", "file URL opens JPEG in preview")
            js("clickLink('../tiny.png')")
            expect("$('previewBody').querySelector('img')?.naturalWidth===1 && file.path.endsWith('/tiny.png') && !file.workspace && $('fileContext').hidden && $('fileSave').hidden","external image gets preview only")
            js("$('fileActions').click();$('menu').lastElementChild.click()")
            check(wait { controller.pasteboard.string(forType:.string)?.hasSuffix("/tiny.png")==true }, "external preview copies its own absolute path")
            js("pathMenuAt($('filename'));$('menu').firstElementChild.click()")
            check(wait { revealed.last?.resolvingSymlinksInPath().path == picture.resolvingSymlinksInPath().path }, "reveal external image")
            js("""
              window.badReveal=[]
              for (const opts of [{path:'https://example.com'},{path:'../tiny.png'},{_host:'office',path:'/remote/photo.png'}])
                LT.ai.request('revealFile',opts).catch(e=>window.badReveal.push(e.message))
            """)
            expect("window.badReveal.length===3 && window.badReveal.includes('AI_HOST_UNSUPPORTED')","reject remote, relative and URL inputs in native Finder bridge")
            js("$('back').click()")
            expect("file?.path==='photo.jpg' && $('previewBody').querySelector('img')?.naturalWidth===12","back to project JPEG")
            js("$('back').click()")
            expect("file?.path==='图片 (1).PNG' && $('previewBody').querySelector('img')?.naturalWidth===1","back to project PNG")
            js("$('back').click()")
            expect("$('previewBody').querySelector('h1')?.textContent==='Local note' && !$('source').hidden","back to Markdown after images")
            js("elById('toggleSearch').click();window.fontChat=current.id;window.priorAnswer=document.querySelector('#messages .answer');elById('prompt').value='font draft';elById('prompt').focus()")
            SettingsStore.shared.mutate { $0.fontSize = 21.5; $0.uiFontSize = 16 }
            expect("fontOf('#prompt')===21.5 && fontOf('#messages article.assistant')===21.5 && fontOf('#messages article.user')===21.5 && fontOf('#previewBody')===21.5 && fontOf('#messages pre')>19 && fontOf('#sessions .row button')===19.25 && fontOf('#search')===18.75 && fontOf('#hubSettings')===18.75 && fontOf('.metrics b')===18.75 && fontOf('#sessions .heading')===17.75 && fontOf('#panelTabs button')===18.75", "live text, code, sidebar and preview sizes")
            screenshot("-fonts")
            js("window.zoomKey=k=>elById('prompt').dispatchEvent(new KeyboardEvent('keydown',{key:k,metaKey:true,bubbles:true,cancelable:true}));zoomKey('+')")
            expect("fontOf('#prompt')===22.5 && LT.ai.fonts.editor===22.5 && fontOf('#sessions .row button')===19.75 && fontOf('#search')===19.25 && fontOf('.quota')===18.25", "Command-plus in composer updates global font once")
            expect("""
                (() => {
                  const stats=elById('stats'), before=stats.style.width
                  stats.style.width='175px'
                  try {
                    return [...stats.querySelectorAll('.metrics')].every(row=>
                      row.scrollWidth<=row.clientWidth+1 && row.querySelector('b').getBoundingClientRect().right <
                        row.querySelector('.quotaWindows').getBoundingClientRect().left) &&
                      [...stats.querySelectorAll('.quota')].every(q=>q.scrollWidth<=q.clientWidth+1 &&
                        q.querySelector('.track').offsetWidth>0)
                  } finally { stats.style.width=before }
                })()
                ""","large fonts and narrow sidebar keep each remaining percentage within the row")
            js("zoomKey('-')")
            expect("fontOf('#prompt')===21.5 && fontOf('#hubSettings')===18.75 && fontOf('#newSession')===19.75", "Command-minus in composer")
            js("zoomKey('=')")
            expect("fontOf('#prompt')===22.5", "unshifted Command-equals in composer")
            js("zoomKey('0')")
            expect("fontOf('#prompt')===14 && fontOf('#newSession')===16 && fontOf('.metrics b')===15 && current.id===fontChat && elById('prompt').value==='font draft' && priorAnswer===document.querySelector('#messages .answer')", "Command-zero resets without losing draft or reloading the page")
            check(SettingsStore.shared.settings.fontSize == 14, "the app receives the font commands")
            js("elById('toggleSearch').click();elById('prompt').value=''")
            SettingsStore.shared.mutate { $0.uiFontSize = 13 }
            expect("fontOf('#newSession')===13","restore control size")
            js("""
                window.grip = pane => elById(pane).querySelector('.splitter')
                window.widthOf = pane => elById(pane).offsetWidth
                window.restoreWidths = () => document.querySelectorAll('.splitter').forEach(
                    h=>h.dispatchEvent(new MouseEvent('dblclick',{bubbles:true})))
                window.restoreWidths()
                window.initialWidths = [widthOf('sidebar'),widthOf('preview')]
            """)
            expect("['sidebar','preview'].every(p=>{const g=grip(p), r=g.getBoundingClientRect();return g.getAttribute('aria-label') && document.elementFromPoint(r.left+r.width/2,r.top+r.height/2)===g})", "both separator hit targets")
            func dragPane(_ key: String, by dx: CGFloat) {
                guard let web = controller.activeWebEditor?.webView, let window = web.window,
                      let x = Double(js("String(grip('\(key)').getBoundingClientRect().left+4.5)")) else {
                    check(false,"separator geometry"); return
                }
                // The accessory test window can be inactive. Deliver AppKit mouse
                // events directly to WebKit and let it hit-test and capture the pointer.
                let origin = web.convert(NSPoint(x:x,y:web.bounds.midY),to:nil)
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseDragged, .leftMouseUp] {
                    let point = NSPoint(x:origin.x + (type == .leftMouseDown ? 0 : dx),y:origin.y)
                    if let event = NSEvent.mouseEvent(with:type,location:point,modifierFlags:[],
                            timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,
                            context:nil,eventNumber:1,clickCount:1,pressure:type == .leftMouseUp ? 0 : 1) {
                        if type == .leftMouseDown { web.mouseDown(with:event) }
                        else if type == .leftMouseDragged { web.mouseDragged(with:event) }
                        else { web.mouseUp(with:event) }
                        RunLoop.main.run(until:Date().addingTimeInterval(0.05))
                    }
                }
            }
            dragPane("sidebar", by:-16)
            expect("widthOf('sidebar')===initialWidths[0]-16 && widthOf('preview')===initialWidths[1]", "native drag changes only the left pane")
            dragPane("preview", by:16)
            expect("widthOf('preview')===initialWidths[1]-16 && widthOf('sidebar')===initialWidths[0]-16", "native drag changes only the right pane")
            js("void LT.ai.request('recall').then(s=>window.savedWidths=s.paneWidths)")
            expect("savedWidths?.sidebar===widthOf('sidebar') && savedWidths?.preview===widthOf('preview')", "save both widths on pointer release")
            js("toggleSidebar(false);toggleSidebar(true);togglePreview(false);togglePreview(true)")
            expect("widthOf('sidebar')===savedWidths.sidebar && widthOf('preview')===savedWidths.preview", "restore pane widths after collapse")
            controller.window?.setContentSize(NSSize(width:850,height:735))
            expect("innerWidth<=940 && getComputedStyle(elById('preview')).position==='fixed' && widthOf('preview')<=innerWidth-24", "narrow window uses a bounded overlay")
            controller.window?.setContentSize(NSSize(width:1300,height:735))
            expect("innerWidth>940 && widthOf('sidebar')===savedWidths.sidebar && widthOf('preview')===savedWidths.preview", "window resize preserves preferred widths")
            js("grip('preview').dispatchEvent(new KeyboardEvent('keydown',{key:'End'}))")
            expect("document.querySelector('main').offsetWidth>=380 && widthOf('preview')>=300", "constrain panel to leave space for chat")
            js("window.restoreWidths()")
            expect("widthOf('sidebar')===initialWidths[0] && widthOf('preview')===initialWidths[1]", "double-click resets both pane widths")
            let note = memory.deletingLastPathComponent().appendingPathComponent("memory/projects.md")
            try "# Project conventions\n\nUse small changes.".write(to: note, atomically: true, encoding: .utf8)
            try "Save this preference\n\n[Project conventions](memory/projects.md)".write(to: memory, atomically: true, encoding: .utf8)
            js("elById('memoryTab').click()")
            expect("elById('memoryList').querySelector('.child') && elById('previewBody').querySelector('.link')", "memory file tree")
            js("document.querySelector('#memoryList .folder').click()")
            expect("!elById('memoryList').querySelector('.child')", "collapse note tree")
            js("document.querySelector('#previewBody .link').click()")
            expect("elById('filename').textContent==='projects.md' && elById('previewBody').querySelector('h1') && !elById('referenceMemory').hidden", "follow shared reference")
            screenshot("-memory")
            js("elById('referenceMemory').click()")
            expect("elById('prompt').value.includes('@memory/projects.md')", "reference selected note")
            js("elById('prompt').value='';elById('prompt').dispatchEvent(new Event('input'));elById('filesTab').click()")
            expect("document.querySelector('#previewBody h1')?.textContent==='Local note'", "restore file preview")
            js("elById('export').click()")
            check(wait { (try? String(contentsOf: export, encoding: .utf8))?.contains("Read%20me.md") == true },
                  "export to Markdown")
            check((try String(contentsOf: export, encoding: .utf8)).contains("secret-test-marker") == false, "exclude snapshot from export")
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
            expect("document.querySelector('#sessions > .pinned:first-child > .row')?.innerText.includes('Pinned note') && !document.querySelector('#sessions .pinned :is(.heading,[aria-expanded])')", "pinned chats come first without a toggle")
            js("document.querySelector('#sessions .heading button').click()")
            expect("document.querySelector('#sessions .heading button')?.getAttribute('aria-expanded')==='false' && document.querySelector('#sessions .pinned .row')?.offsetHeight>0","pinned chat stays visible when its group collapses")
            js("document.querySelector('#sessions .heading button').click()")
            expect("Array.from(document.querySelectorAll('#sessions .active')).filter(r=>r.dataset.id===current.id && r.innerText.includes('Pinned note')).length===2", "pinned chat remains selected in the expanded custom group")
            check(controller.diffWindows.count == 1, "native comparison")
            controller.diffWindows.values.first?.close()
            controller.window?.makeKeyAndOrderFront(nil)
            js("""
              window.pinRow=(selector='#sessions .active')=>{
                const row=document.querySelector(selector)
                if (!row) return
                row.dispatchEvent(new MouseEvent('mouseenter'))
                return row.querySelector('.pinChat')
              }
            """)
            expect("pinRow()?.offsetWidth>=22 && getComputedStyle(pinRow()).opacity==='1' && pinRow().getAttribute('aria-label')==='Unpin'", "reveal quick pin on hover")
            expect("Array.from(document.querySelectorAll('#sessions .active')).every(row=>row.querySelector('.age')?.textContent) && [120,36000,259200,20736000].map(n=>relativeTime(0,n)).join()==='2m,10h,3d,8mo'", "abbreviated ages on every copy")
            hover("#sessions .active")
            expect("!document.querySelector('#sessions .active .age').offsetWidth && document.querySelector('#sessions .active .pinChat')?.offsetWidth>0 && getComputedStyle(document.querySelector('#sessions .active .menu')).opacity==='1' && document.querySelector('#sessions .active .pinChat').getBoundingClientRect().right<=document.querySelector('#sessions .active .menu').getBoundingClientRect().left", "actions replace age on hover")
            screenshot("-pin")
            hover("#sessions .active", enter:false)
            expect("!document.querySelector('#sessions .active .pinChat') && document.querySelector('#sessions .active .age').offsetWidth>0", "restore age on exit")
            js("window.pinID=current.id;pinRow().click()")
            expect("!document.querySelector('#sessions .pinned') && current.id===pinID && pinRow()?.getAttribute('aria-pressed')==='false'", "unpin without navigating")
            js("pinRow().click()")
            expect("['.pinned .active','#sessions > .active'].every(s=>pinRow(s)?.getAttribute('aria-pressed')==='true') && current.id===pinID", "pin from group and sync both copies")
            js("""
              window.pinOrder=(selector='.pinned > .row')=>[...document.querySelectorAll('#sessions > '+selector)].map(r=>r.dataset.id)
              window.dragPin=(from,to,stop=false)=>{
                const rows=document.querySelectorAll('#sessions .pinned .row')
                const fire=(type,index)=>{
                  const title=rows[index].querySelector('button'), box=title.getBoundingClientRect()
                  title.dispatchEvent(new PointerEvent(type,{bubbles:true,pointerId:77,button:0,
                    clientX:box.left+9,clientY:box.top+box.height/2,buttons:type==='pointerup'?0:1}))
                }
                fire('pointerdown',from)
                fire('pointermove',to)
                window.pinCue=rows[to].classList.contains(from<to?'pinAfter':'pinBefore')
                renderSessions()
                if(stop) window.dispatchEvent(new KeyboardEvent('keydown',{key:'Escape'}))
                else fire('pointerup',to)
              }
              window.pinFixtures=[]
              void (async()=>{
                const groupId=sessions.find(s=>s.id===pinID).groupId
                for(const title of ['Earlier','Latest']) {
                  const {id}=await api('create',{provider:'codex',cwd:current.cwd,groupId})
                  await api('update',{id,title,pinned:true})
                  pinFixtures.unshift(id)
                }
                await refresh()
              })()
              """)
            expect("pinFixtures.length===2 && pinOrder().join()===[...pinFixtures,pinID].join() && pinOrder('.row').slice(0,3).join()===pinOrder().join()", "new pins lead and custom group starts newest first")
            js("dragPin(0,2)")
            expect("pinCue && sessions.find(s=>s.id===pinFixtures[0])?.pinRank===2 && pinOrder().join()===[pinFixtures[1],pinID,pinFixtures[0]].join() && current.id===pinID","drag pin down while refreshing without opening it")
            expect("pinOrder('.row').slice(0,3).join()===[...pinFixtures,pinID].join()", "manual pin order does not reorder the group")
            js("dragPin(2,0,true)")
            expect("pinCue && !document.querySelector('.pinBefore,.movingPin,.sorting') && pinOrder()[2]===pinFixtures[0]", "Escape cancels a pin drag")
            js("dragPin(2,0)")
            expect("pinCue && sessions.find(s=>s.id===pinFixtures[0])?.pinRank===0 && pinOrder().join()===[...pinFixtures,pinID].join() && current.id===pinID","drag pin up and restore order after refresh")
            js("void (async()=>{for(const id of pinFixtures) await api('delete',{id});await refresh()})()")
            expect("pinOrder().join()===pinID && current.id===pinID","removing test pins preserves active chat")
            check(controller.pasteboard.string(forType: .string) == "selected text", "copy")
            SettingsStore.shared.mutate { $0.language = "zh-Hans"; $0.colorScheme = "Light" }
            expect("document.documentElement.lang==='zh-Hans' && !LT.theme.dark", "live language and theme")
            expect("document.querySelector('#sessions .pinned')?.getAttribute('aria-label')==='置顶' && !elById('sessions').innerText.includes('置顶') && !elById('sessions').innerText.includes('Pinned\\n')","accessible pinned label stays visually hidden after locale change")
            screenshot("-light")
            js("""
              window.originalSidebar={sessions,groups,directories,defaultDirectory,width:paneWidths.sidebar}
              paneWidths.sidebar=300;layoutPanes()
              groups=[{id:'design',name:'LightningText',cwd:'/demo/LightningText'}]
              directories=[];defaultDirectory=''
              sessions=['优化编辑器的启动速度','调整侧栏的交互细节','检查 Markdown 表格布局','整理本周发布说明','检查模型上下文配置','排查窗口恢复问题','撰写插件开发指南','对比内存占用','归档的对话'].map((title,i)=>({
                id:'overview-'+i,groupId:'design',title,cwd:'/demo/LightningText',provider:['codex','dsh','qoder','codex'][i%4],
                status:i===0?'waiting':i<3?'running':'idle',asking:i===0,archived:i===8,pinned:i===1,teamed:i===4,unread:i>=3?5:0,updated:Date.now()/1000-80-i*700}))
              sessions[5].provider='antigravity'
              renderSessions()
            """)
            expect("Array.from(document.querySelectorAll('#taskSummary b')).map(b=>b.innerText).join()==='1,2,5' && elById('newSession').querySelector('svg')","localized task totals exclude archives and duplicates")
            expect("""
                ['codex','dsh','qoder','antigravity'].every(id=>document.querySelector('#sessions .sessionBadge [data-harness='+id+'] use')?.getBBox().width>0) &&
                document.querySelectorAll('#sessions .row[data-id=overview-1] [data-harness=dsh]').length===2 &&
                document.querySelector('#sessions .row[data-id=overview-4] .unread ~ .sessionBadge .teamGlyph') &&
                !document.querySelector('#sessions .row[data-id=overview-4] [data-harness]')
                ""","brand marks on duplicate rows, team icon and unread badge on collaborative chats")
            expect("""
                Array.from(document.querySelectorAll('#sessions .row')).every(row=>{
                  const rect=s=>row.querySelector(s).getBoundingClientRect()
                  const end=rect('.age + .sessionBadge:last-child')
                  const status=row.querySelector('.spinner,.needsAnswer,.unread')
                  return Math.abs(end.right-row.getBoundingClientRect().right+6)<1 &&
                    rect('span').right<end.left && (!status || status.getBoundingClientRect().right<rect('span').left)
                })
                ""","status at left and right-aligned icon after time on pinned and workspace rows")
            screenshot("-overview",sidebar:true)
            hover("#sessions .row[data-id=overview-2]")
            expect("""
                (() => {
                  const row=document.querySelector('#sessions .row[data-id=overview-2]')
                  const rect=s=>row.querySelector(s).getBoundingClientRect()
                  return !rect('.age').width && rect('.menu').right<=rect('.sessionBadge').left &&
                    Math.abs(rect('.sessionBadge').right-row.getBoundingClientRect().right+6)<1
                })()
                ""","pin and more replace time without shifting the trailing icon")
            screenshot("-overview-hover",sidebar:true)
            hover("#sessions .row[data-id=overview-2]",enter:false)
            js("document.querySelector('[data-bucket=running]').click()")
            expect("elById('taskMenu').querySelectorAll('button').length===2 && elById('taskMenu').innerText.includes('调整侧栏')","running menu entries")
            screenshot("-overview-open",sidebar:true)
            js("taskSummary.close();paneWidths.sidebar=202;layoutPanes();sessions[3].provider='other-agent';renderSessions()")
            expect("document.querySelector('[data-id=overview-3] .harnessInitial')?.innerText==='O' && elById('sessions').scrollWidth===elById('sessions').clientWidth","fallback harness at minimum sidebar width")
            js("paneWidths.sidebar=300;layoutPanes();document.querySelector('[data-bucket=running]').click()")
            js("""
              sessions[1].status='waiting';sessions[2].asking=true;renderSessions()
            """)
            expect("document.querySelector('[data-bucket=waiting] b').innerText==='2' && document.querySelector('[data-bucket=running] b').innerText==='0' && document.querySelector('[data-bucket=blocked]').innerText.includes('待授权')","live menu distinguishes questions from approvals")
            js("sessions[3].status='queued';sessions[5].status='interrupted';sessions[6].status='error';renderSessions();document.querySelector('[data-bucket=blocked]').click()")
            expect("elById('taskMenu').innerText.includes('待授权') && elById('taskMenu').innerText.includes('排队中') && document.querySelector('[data-bucket=running] b').innerText==='0'","queued and approval tasks have distinct labels outside running")
            js("document.querySelector('[data-bucket=review]').click()")
            expect("elById('taskMenu').innerText.includes('已中断') && elById('taskMenu').innerText.includes('失败')","interruption and failure labels distinguish unread outcomes")
            js("""
              taskSummary.close();({sessions,groups,directories,defaultDirectory}=originalSidebar)
              paneWidths.sidebar=originalSidebar.width;layoutPanes();renderSessions()
            """)
            js("window.showQuota();renderStats()")
            expect("!elById('metricInfo').hidden && elById('metricInfo').textContent.includes('剩余 80% · 已用 20%') && elById('metricInfo').textContent.includes('CPU 使用率')", "localized usage info survives live refresh")
            screenshot("-quota")
            js("window.metric('codex').dispatchEvent(new MouseEvent('mouseleave'));void refresh()")
            js("elById('prompt').value='草稿';elById('prompt').dispatchEvent(new Event('input'))")
            let tabCount = controller.tabs.count
            controller.selectTab(at: tabCount - 2)
            RunLoop.main.run(until: Date().addingTimeInterval(0.25))
            controller.newPlugin(ai)
            expect("elById('prompt').value==='草稿' && elById('title').textContent==='Pinned note'", "draft after tab switch")
            check(controller.tabs.count == tabCount, "reuse workspace")
            // Exercise the same recovery file used by Cmd+Q without touching the user's windows.
            let hubSave = home.appendingPathComponent("hub-session.json")
            let hubTab = controller.tabs[tabCount - 1]
            let hubOnly = try EditorSession(tabs: [hubTab], activeIndex: 0, root: nil)
            try RecoveryStore(url: hubSave).flush(hubOnly)
            let encodedHub = try String(contentsOf: hubSave, encoding: .utf8)
            check(!encodedHub.contains("草稿") && !encodedHub.contains("secret-test-marker") &&
                  !encodedHub.contains("Pinned note"), "editor recovery omits conversation data")
            let chatID = js("current.id")
            check(hubOnly.entries.count == 1 && hubOnly.entries.first?.aiChatID == chatID, "sole AI Hub captured")
            let reopened = MainWindowController(pasteboard: .withUniqueName())
            try reopened.restoreSession(from: hubSave)
            reopened.showWindow(nil)
            check(wait { reopened.activeWebEditor?.ready == true } && reopened.tabs.count == 1 &&
                  reopened.activeDocument.webDocument?.plugin.isAI == true, "restore sole hub on launch")
            func restoredTitle() -> String? {
                guard let view = reopened.activeWebEditor?.webView else { return nil }
                var title: String?
                let block: @convention(block) (AnyObject?, NSError?) -> Void = { value, _ in title = value as? String ?? "" }
                _ = view.perform(NSSelectorFromString("evaluateJavaScript:completionHandler:"),
                                 with: "document.getElementById('title')?.textContent", with: block)
                wait { title != nil }
                return title
            }
            check(wait { restoredTitle() == "Pinned note" }, "restore the previously selected idle conversation")
            let textTab = EditorTab(document: Document(string: "draft"), host: controller)
            textTab.document.insertPastedText("other")
            let mixed = try EditorSession(tabs: [textTab, hubTab, hubTab], activeIndex: 2, root: nil)
            try reopened.installSession(mixed, switching: true)
            check(reopened.tabs.count == 2 && reopened.tabs.last?.document === reopened.activeDocument &&
                  reopened.activeDocument.webDocument?.plugin.isAI == true, "restore active hub only once")
            var background = mixed
            background.active = 0
            try reopened.installSession(background, switching: true)
            check(reopened.isTextEditor && reopened.tabs.count == 2 && reopened.tabs.last?.webEditor?.webView == nil &&
                  reopened.tabs.last?.webEditor?.chatForRecovery == chatID, "background hub stays unloaded")
            reopened.window?.close()
            controller.showWindow(nil)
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
            let beforeReply = controller.tabs.count
            js("""
                window.openReplyPart=selector=>[...document.querySelectorAll('#messages article.assistant '+selector+' button')]
                  .find(b=>b.title===word('insert'))?.click()
                openReplyPart('> .tools')
                """)
            check(wait { controller.tabs.count == beforeReply + 1 && controller.preview != nil &&
                controller.tabs.last?.previewMode == .full && controller.activeDocument.url == nil &&
                controller.activeDocument.syntax.name == "Markdown" }, "reply toolbar opens a new Markdown preview")
            check(wait {
                guard let view = controller.preview?.view else { return false }
                return js("String(!!document.querySelector('a[href*=example]') && document.querySelector('pre')?.textContent.includes('Save this preference'))", in: view) == "true"
            }, "render the complete reply with its link and fenced sample")
            if controller.preview != nil { controller.tabBarDidTogglePreview() }
            let replyDoc = controller.activeDocument
            check(controller.isTextEditor && replyDoc.isDirty &&
                  replyDoc.string(in: 0..<replyDoc.length).contains("[Local note](Read%20me.md)"), "reply source stays editable")
            controller.newPlugin(ai)
            expect("current.id==='\(chatID)' && document.getElementById('prompt').value==='草稿'", "opening a reply preserves the chat and draft")
            js("openReplyPart('.code .tools')")
            check(wait { controller.isTextEditor && controller.preview == nil &&
                  controller.activeDocument.string(in: 0..<controller.activeDocument.length) == "Save this preference" },
                  "a code block still opens directly in the editor")
            controller.newPlugin(ai)
            js(#"""
                Array.from(rich("~~~Mermaid\nflowchart LR\n  A --> B\n~~~").querySelectorAll('.code .tools button'))
                  .find(b=>b.title===word('insert'))?.click()
                """#)
            check(wait {
                guard let view = controller.preview?.view, controller.activeDocument.syntax.name == "Mermaid" else { return false }
                return js("String(document.querySelector('body > .lt-mermaid img')?.naturalWidth > 0)", in: view) == "true"
            }, "open a Mermaid block in a new standalone preview")
            controller.escapePressed()
            let chart = controller.activeDocument
            check(controller.isTextEditor && chart.url == nil && chart.isDirty &&
                  chart.string(in: 0..<chart.length) == "flowchart LR\n  A --> B",
                  "Escape edits the original diagram without Markdown fences")
            controller.newPlugin(ai)
            js("LT.ai.request('insert',{text:'# New note'});void 0")
            check(wait { controller.isTextEditor && controller.activeDocument.length == 10 }, "insert in new tab")
            check(source.string(in: 0..<source.length).hasSuffix("suffix"), "no mutation of source")
            controller.newPlugin(ai)
            js("document.getElementById('openMemory').click()")
            expect("document.querySelector('#memoryList .root')", "open memory from toolbar")
            js("document.querySelector('#memoryList .root').click()")
            expect("document.getElementById('filename').textContent==='Agents.md'", "select index")
            js("document.getElementById('editMemory').click()")
            check(wait { controller.activeDocument.url?.path == memory.path && controller.isTextEditor }, "open global memory for editing")
            controller.newPlugin(ai)
            let before = controller.tabs.count
            if let plugin = library.enabled(ai) {
                controller.addTab(document: Document(webDocument: WebDocumentBuffer(content: "", plugin: plugin, isNew: true)))
            }
            check(controller.tabs.count == before && controller.activeDocument.tabTitle == "AI Hub", "one hub even through direct insertion")
            func beginHold(_ label: String) -> pid_t {
                js("document.getElementById('newSession').click()")
                expect("!document.getElementById('provider').disabled", "start background session")
                js("""
                { const e=id=>document.getElementById(id)
                  e('provider').value='dsh'; e('provider').dispatchEvent(new Event('change'))
                  e('prompt').value='\(label)'; e('prompt').dispatchEvent(new Event('input')); e('send').click() }
                """)
                expect("document.getElementById('messages').textContent.includes('In progress')", "partial background response")
                let path = home.appendingPathComponent(label + ".pid")
                return (try? String(contentsOf: path, encoding: .utf8)).flatMap(Int32.init) ?? 0
            }
            js("window.q=id=>document.getElementById(id);q('newSession').click()")
            expect("!q('provider').disabled && !q('useTeam').checked","collaboration defaults off")
            js("q('provider').value='dsh';q('provider').dispatchEvent(new Event('change'));q('teamPick').click()")
            expect("q('teamDialog').open && q('namedLabel').hidden && q('tempAccess').value==='full-access'","empty registry picker")
            js("q('teamDefaults').click()")
            expect("!document.querySelector('[data-provider=dsh] input:checked') && document.querySelector('#temporaryRows input:checked')","defaults exclude lead")
            js("q('teamClear').click();q('teamSearch').value='alpha';q('teamSearch').dispatchEvent(new Event('input'))")
            expect("q('temporaryRows').querySelectorAll('.tempRow').length===2 && ['dsh','dsh-desktop'].every(id=>q('temporaryRows').querySelector('[data-provider='+id+'] input'))","search both DSH catalogs by cached model")
            js("q('temporaryRows').querySelector('input').click();window.eff=()=>q('temporaryRows').querySelector('select');eff().value='high';eff().dispatchEvent(new Event('change'));q('teamSearch').value='';q('teamSearch').dispatchEvent(new Event('input'))")
            js("document.querySelector('#temporaryRows [data-provider=dsh] input').click()")
            expect("q('temporaryRows').querySelectorAll('input:checked').length===2 && !q('tempAccess').lastChild.disabled && q('teamWarning').classList.contains('danger') && !q('teamOK').disabled","multi-model selection supports full access via launch options")
            screenshot("-temporary")
            js("q('teamOK').click()")
            expect("!q('teamDialog').open && q('useTeam').checked && q('teamPick').innerText.includes('2')","confirmed temporary team")
            js("q('prompt').value='temporary-lead';q('prompt').dispatchEvent(new Event('input'));q('send').click()")
            guard wait({ fm.fileExists(atPath: home.appendingPathComponent("temp-returned").path) }) else {
                print("AI FAIL temporary CLI",js("document.body.innerText.slice(-680)"))
                return 1
            }
            expect("!busy(current) && document.querySelectorAll('.jobCard .jobRow.idle').length===6","temporary CLI follow-up and three concurrent Full Access workers")
            js("document.querySelector('.jobCard').open=true")
            expect("q('messages').innerText.includes('Revise') && q('messages').innerText.includes('high')","expanded follow-up title and model")
            js("document.querySelector('.jobCard .jobRow').click()")
            expect("document.querySelector('.childId')?.innerText.includes('sessionId')","child conversation ID visible")
            js("document.querySelector('.childTurns button:last-child').click()")
            expect("q('taskBody').innerText.includes('temp-follow') && q('taskHead').innerText.includes('2 / 2')","navigate related tasks")
            screenshot("-resumed")
            js("q('newSession').click()")
            expect("!q('provider').disabled && !q('useTeam').checked","next chat remains opt-in")
            js("q('teamPick').click()")
            expect("q('teamDialog').open && q('temporaryRows').querySelectorAll('input:checked').length===2 && Array.from(q('temporaryRows').querySelectorAll('select')).some(s=>s.value==='high')","remember confirmed combinations")
            js("q('teamClear').click();q('teamCancel').click();q('provider').value='dsh';q('provider').dispatchEvent(new Event('change'));q('hubSettings').click()")
            expect("q('agentSettings').open && document.querySelector('#settingsContent .primary')","agent settings")
            js("q('manageLimits').click()")
            expect("q('limitparallel').value==='6' && q('limitglobal').value==='8' && q('limitperTurn').value==='16' && q('limittimeout').value==='900' && q('limitparallel').max==='8' && q('limitglobal').max==='12'", "collaboration limits and separate worker capacity")
            js("q('manageRemote').click();api('remoteStatus',{publicOnly:true}).then(r=>window.pairingState=r.status)")
            expect("""
                window.pairingState==='off' && q('remoteIndicator').hidden &&
                q('manageRemote').getAttribute('aria-pressed')==='true' && !q('remoteFolder') &&
                q('remoteFull').checked && q('remoteRemember').checked && q('agentSettings').innerText.includes('~/.lightning-text/aihub/') && !q('remoteForget').disabled && !q('remoteAction').disabled && !q('pairCode')
                ""","phone sharing stays off and defaults to Full Access after explicit activation")
            js("q('remoteFull').click()")
            expect("!q('remoteFull').checked && !q('remoteAction').disabled && !q('pairCode')","project list does not depend on Full Access")
            js("q('remoteRemember').click();window.forgetLabel=q('remoteForget').textContent;q('remoteForget').click()")
            expect("!q('remoteRemember').checked && !q('remoteForget').disabled && q('remoteForget').textContent!==window.forgetLabel","remember is optional and forgetting requires confirmation")
            js("q('remoteFull').click()")
            expect("q('remoteForget').textContent===window.forgetLabel && !q('pairCode')","changing scope cancels forget and does not start sharing")
            js("""
              window.savedPairAPI=api
              window.samplePhones=[{name:'测试手机',appKind:'mobile',clientType:'mobile',osName:'iOS',osVersion:'18.1',appVersion:'0.21.5',scratchpad:'catalog',
                authMethod:'password',access:'full-access',connectedAt:1700000000},{deviceModel:'<img onerror=bad>',clientType:'cli',
                authMethod:'password',access:'restricted',connectedAt:1700000123}]
              window.copiedParts=[]
              api=async (key,args)=>key==='copy' ? copiedParts.push(args.text) : key==='remoteStatus' ? {status:samplePhones.length?'connected':'ready',
                connections:samplePhones.length,devices:samplePhones,fullAccess:true,
                ...(!args?.publicOnly ? {qr:['1'],offer:'sample-link',password:'sample-password'} : {})} : savedPairAPI(key,args)
              q('manageRemote').click()
              """)
            expect("""
              q('connectedDevices')?.tBodies[0]?.rows.length===2 && q('connectedDevices').querySelectorAll('th').length===5 && q('connectedDevices').rows[1].cells[4].title &&
              ['测试手机','Paseo Mobile','iOS 18.1','0.21.5','<img onerror=bad>','CLI'].every(v=>q('connectedDevices').innerText.includes(v)) &&
              /Plugin list sent|已发送插件列表/.test(q('connectedDevices').rows[1].cells[1].innerText) &&
              q('connectedDevices').querySelectorAll('.full').length===1 && !q('connectedDevices').querySelector('img') && !q('pairCode') &&
              q('connectedDevices').parentElement.scrollWidth<=q('connectedDevices').parentElement.clientWidth+1
              ""","authenticated device metadata renders as text without exposing the pairing code")
            js("samplePhones[1].deviceModel='MacBook Pro';samplePhones[1].appKind='LightningText';q('manageRemote').click()")
            expect("q('connectedDevices')?.innerText.includes('MacBook Pro')","same-size device list refreshes")
            screenshot("-paired-devices")
            js("q('pairReveal').click()")
            expect("q('pairCode')?.querySelector('canvas') && q('pairCopy') && !q('pairCode').innerText.includes('sample-password') && !copiedParts.length","showing QR keeps the password hidden and clipboard untouched")
            js("q('pairCopy').click()")
            expect("copiedParts.join(',')==='sample-link'","only the link is copied on the QR screen")
            js("q('pairNext').click()")
            expect("!q('pairCode')?.querySelector('canvas') && q('pairCode')?.querySelector('code')?.innerText==='sample-password' && copiedParts.length===1","password is shown separately")
            js("q('pairCopy').click()")
            expect("copiedParts.join(',')==='sample-link,sample-password'","only the password is copied on the password screen")
            js("q('pairCode').querySelector('button:last-child').click()")
            expect("!q('pairCode') && !q('pairCopy') && !q('agentSettings').innerText.includes('sample-password')","hiding credentials removes the copy control")
            js("samplePhones.splice(0);q('manageRemote').click()")
            expect("!q('connectedDevices') && q('remoteAction') && !q('pairCode')","last disconnect clears device rows")
            js("api=savedPairAPI;delete window.samplePhones;delete window.savedPairAPI;delete window.copiedParts;q('manageRemote').click()")
            expect("q('remoteFull') && !q('connectedDevices')","restore real local pairing status")
            js("q('manageArchives').click()")
            expect("q('manageArchives').getAttribute('aria-pressed')==='true' && q('archiveList')?.dataset.loaded==='true' && !q('archiveList').querySelector('button')", "workspace archive opens while sharing is off")
            js("""
              window.realHubAPI=api; window.receivedAction=''
              api=async (key,data) => {
                if (key==='workspaceArchives') return {workspaces:[{workspaceId:'wks_test',archivedAt:'2026-01-01T12:00:00Z',name:'Sample',projectName:'Example'}]}
                if (key==='deleteWorkspace' || key==='restoreWorkspace') {
                  window.receivedAction=key+'/'+data.workspaceId
                  return {workspaces:[]}
                }
                return window.realHubAPI(key,data)
              }
              q('manageArchives').click()
            """)
            expect("q('archiveList')?.innerText.includes('Sample')","archived workspace title")
            js("q('archiveList').querySelector('button.error').click()")
            expect("q('dialog').open && q('question').innerText.includes('Sample') && !window.receivedAction","workspace delete requires explicit confirmation")
            js("q('dismiss').click();q('archiveList').querySelector('button:not(.error)').click()")
            expect("window.receivedAction==='restoreWorkspace/wks_test' && !q('archiveList').querySelector('button')","restore archived workspace")
            js("q('manageArchives').click()")
            expect("q('archiveList')?.innerText.includes('Sample')","archive reload")
            js("q('archiveList').querySelector('button.error').click()")
            expect("q('dialog').open","workspace removal prompt")
            js("q('accept').click()")
            expect("window.receivedAction==='deleteWorkspace/wks_test' && !q('archiveList').querySelector('button')","confirmed workspace deletion")
            js("api=window.realHubAPI;q('manageAgents').click()")
            js("document.querySelector('#settingsContent .primary').click()")
            expect("q('agentName') && q('agentPrompt').value==='' && q('agentAccess').value==='full-access'","new role defaults")
            js("q('agentName').value='Review';q('agentDesc').value='Review the patch';q('agentPrompt').value='child-role';q('agentProvider').value='dsh';q('agentProvider').dispatchEvent(new Event('change'))")
            screenshot("-edit-agent")
            js("document.querySelector('#settingsContent .primary').click()")
            expect("document.querySelector('.agentInfo')?.innerText.includes('Review')","agent registered")
            js("document.querySelector('.startAgent').click()")
            expect("!current && selected.leadAgent && selected.provider==='dsh' && q('leadAgent').innerText.includes('Review')","start a chat from an agent profile")
            js("q('prompt').value='profile-lead';q('prompt').dispatchEvent(new Event('input'));q('send').click()")
            expect("current?.profileName==='Review' && current.status==='idle' && q('messages').querySelector('.assistant') && q('leadAgent').disabled","profile chat prompt and role snapshot")
            js("q('newSession').click();q('leadAgent').click()")
            expect("q('menu').innerText.includes('Review')","choose a lead agent in the composer")
            js("q('menu').children[1].click()")
            expect("selected.leadAgent && q('leadAgent').innerText.includes('Review')","profile preset selection")
            js("q('leadAgent').click();q('menu').firstElementChild.click()")
            expect("!selected.leadAgent && !q('useTeam').checked","clear lead agent independently of team")
            js("q('useTeam').click()")
            expect("q('teamDialog').open && document.querySelector('#teamRows input')","opt in to collaboration")
            js("q('teamClear').click();q('teamRows').querySelector('input').click()")
            js("q('teamOK').click()")
            expect("q('useTeam').checked","per-session team enabled")
            js("q('prompt').value='lead-task';q('prompt').dispatchEvent(new Event('input'));q('send').click()")
            guard wait({ fm.fileExists(atPath: home.appendingPathComponent("agent-returned").path) }) else {
                print("AI FAIL shared CLI",js("document.body.innerText.slice(-650)"))
                return 1
            }
            expect("!busy(current) && document.querySelectorAll('.jobCard .jobRow.idle').length===2","CLI sync and async results in one card")
            js("document.querySelector('.jobCard .jobRow').click()")
            expect("!q('tasksView').hidden && q('taskBody').innerText.includes('child answer')","child output panel")
            screenshot("-agent-tasks")
            js("q('prompt').value='revoke-task';q('prompt').dispatchEvent(new Event('input'));q('send').click()")
            guard wait({ fm.fileExists(atPath:home.appendingPathComponent("revoke.ready").path) }) else { print("AI FAIL revoke fixture"); return 1 }
            js("q('useTeam').click()")
            expect("!q('useTeam').checked && !(current.team||'').length","disable during active turn")
            try Data().write(to:home.appendingPathComponent("revoke"))
            check(wait { fm.fileExists(atPath:home.appendingPathComponent("revoke.denied").path) },"live CLI grant revoked")
            expect("!busy(current) && !q('useTeam').checked","disable collaboration")
            js("q('prompt').value='/';q('prompt').dispatchEvent(new Event('input'))")
            expect("!q('menu').hidden && q('menu').innerText.includes('/Review')","slash agent picker")
            js("q('menu').firstChild.click()")
            expect("q('prompt').value==='/Review '","slash picker inserts name")
            js("q('prompt').value='/Review 审核';q('prompt').dispatchEvent(new Event('input'));q('send').click()")
            expect("q('teamDialog').open && q('teamQuery').innerText.includes('审核')","confirm manual delegation")
            js("q('teamOK').click()")
            expect("document.querySelectorAll('.jobCard .jobRow.idle').length===3 && !q('useTeam').checked","manual task does not enable automatic delegation")
            js("q('prompt').value='/all 批复';q('prompt').dispatchEvent(new Event('input'));q('send').click()")
            expect("q('teamDialog').open && q('teamRows').children.length===1","confirm /all scope")
            js("q('teamOK').click()")
            expect("q('taskApproval').textContent.includes('Which layout?') && q('taskApproval').querySelectorAll('input[type=radio]').length===2", "DSH fallback prompts the owning child without delegation access")
            js("q('taskApproval').querySelector('input').click();q('taskApproval').querySelector('.submitAnswer').click()")
            expect("q('taskApproval').querySelectorAll('input[type=checkbox]').length===2 && q('taskApproval').querySelector('.submitAnswer').disabled","child form shown separately from approvals")
            js("q('taskApproval').querySelectorAll('input[type=checkbox]').forEach(b=>b.click());q('taskApproval').querySelector('.submitAnswer').click()")
            expect("!q('taskApproval').hidden && !q('taskApproval').classList.contains('asking') && q('taskApproval').querySelector('button')","child approval shown in task panel")
            js("q('taskApproval').querySelector('button')?.click()")
            expect("q('taskApproval').hidden && document.querySelectorAll('.jobCard .jobRow.idle').length===4","child approval routed to owning task")
            js("q('prompt').value='/Review hold-child';q('prompt').dispatchEvent(new Event('input'));q('send').click()")
            expect("q('teamDialog').open","start independent task")
            js("q('teamOK').click()")
            expect("q('taskBody').innerText.includes('In progress')","live output isolated in child panel")
            let childManager = AIWorkspace.shared.pidForTest
            controller.closeTab()
            RunLoop.main.run(until: Date().addingTimeInterval(0.65))
            check(childManager > 0 && kill(childManager,0) == 0,"child alone keeps helper alive")
            controller.newPlugin(ai)
            expect("document.querySelector('.jobCard .running') && document.getElementById('title').textContent==='lead-task'","reattach to child without a running lead")
            try Data().write(to:home.appendingPathComponent("hold-child"))
            expect("document.querySelectorAll('.jobCard .jobRow.idle').length===5 && !document.querySelector('.spinner')","reattached child completes once")
            js("document.querySelector('#sidebar>.splitter').dispatchEvent(new KeyboardEvent('keydown',{key:'Home'}))")
            expect("document.getElementById('sidebar').offsetWidth===202", "keyboard resizes sidebar")
            expect("document.getElementById('hubToolbar').scrollWidth<=document.getElementById('hubToolbar').clientWidth && document.getElementById('hubSettings').offsetTop===document.getElementById('hubPad').offsetTop","single row of icons on the narrowest sidebar")
            js("window.q=id=>document.getElementById(id)")
            js("q('newSession').click();q('provider').value='codex';q('provider').dispatchEvent(new Event('change'));q('prompt').value='请问我两个问题';q('prompt').dispatchEvent(new Event('input'));q('send').click()")
            expect("current?.compacting && !q('progress').hidden && q('progress').innerText.includes(t('Compacting context','正在压缩上下文')) && q('usage').classList.contains('compacting')","Codex compaction changes both progress and the context ring")
            screenshot("-compacting")
            js("window.compactChat=current.id;q('newSession').click()")
            expect("!current && q('progress').hidden && !q('usage').classList.contains('compacting')","no cross-session compaction status")
            js("void openSession(compactChat)")
            expect("!loading && current?.id===compactChat && current.compacting && q('progress').classList.contains('compacting')","reattach to a compacting session")
            try Data().write(to:home.appendingPathComponent("compact-release"))
            expect("!current?.compacting && !q('progress').classList.contains('compacting') && !q('usage').classList.contains('compacting')","finished compaction clears its UI")
            expect("current?.status==='waiting' && q('permission').querySelectorAll('fieldset').length===2 && q('permission').textContent.includes('Mint') && q('permission').querySelector('.submitAnswer').disabled","Codex questions with no implicit selection")
            expect("getComputedStyle(q('modelChoice').querySelector('svg[data-harness=codex]')).fill==='rgb(0, 0, 0)'", "light Codex model trigger uses the black mark")
            js("window.askChat=current.id; q('newSession').click()")
            expect("!current && q('permission').hidden && q('sessions').querySelector('.needsAnswer')","other chats remain usable during a question")
            js("document.querySelector('[data-bucket=waiting]').click()")
            expect("Array.from(q('taskMenu').querySelectorAll('button')).some(b=>b.dataset.id===askChat)", "blocking question listed in waiting menu")
            js("Array.from(q('taskMenu').querySelectorAll('button')).find(b=>b.dataset.id===askChat).click()")
            expect("!loading && current?.id===askChat && q('permission').querySelectorAll('input[type=radio]').length===2","recover prompt when opening chat again")
            js("""
               q('prompt').value='保留草稿';q('prompt').dispatchEvent(new Event('input'))
               q('permission').querySelectorAll('input[type=radio]')[1].click()
               q('permission').querySelectorAll('textarea').forEach((t,i)=>{t.value=i?'苏州':'明亮';t.dispatchEvent(new Event('input',{bubbles:true}))})
               """)
            expect("!q('permission').querySelector('.submitAnswer').disabled && q('send').disabled && q('permission').querySelector('input:checked').value==='Green'","answer readiness independent from chat composer")
            screenshot("-questions")
            js("q('permission').querySelector('.submitAnswer').click()")
            expect("current.status==='idle' && q('permission').hidden && q('messages').textContent.includes('Answer received') && q('prompt').value==='保留草稿'", "Codex answer round trip preserves draft")
            expect("document.querySelector('[data-bucket=waiting] b').textContent==='0'","answer removes the task from waiting")
            expect("['.userMeta time','.replyMeta time'].every(sel=>/^\\d{2}:\\d{2}:\\d{2}$/.test(q('messages').querySelector(sel)?.textContent)) && q('messages').querySelector('.replyActions .fork ~ .replyMeta:last-child span') && duration(3675)==='1h 1m 15s'", "today shows only the clock and keeps the turn duration")
            expect("messageTime(new Date(2024,1,29,0,3,5).getTime()/1000).textContent==='2024-02-29 00:03:05'", "message date uses the same local calendar as the clock")
            expect("q('messages').querySelector('.userMeta button + .retry') && !q('messages').querySelector('.assistant .retry')", "send again sits beside user copy, never under a reply")
            js("window.userHeight=q('messages').offsetHeight")
            hover("#messages article.user")
            expect("getComputedStyle(q('messages').querySelector('.userMeta')).opacity==='1' && q('messages').offsetHeight===userHeight", "reveal message actions without a layout jump")
            screenshot("-time")
            hover("#messages article.user", enter:false)
            expect("getComputedStyle(q('messages').querySelector('.userMeta')).opacity==='0' && q('messages').offsetHeight===userHeight","hide metadata on exit")
            hover("#messages article.user")
            js("q('messages').querySelector('.userMeta button').click()")
            check(wait { controller.pasteboard.string(forType:.string) == "请问我两个问题" }, "copy only the original user text")
            js("q('newSession').click();q('provider').value='dsh';q('provider').dispatchEvent(new Event('change'))")
            _ = beginHold("hold-steer")
            expect("busy(current) && !q('stopTurn').hidden && q('send').hidden", "a running session keeps its stop action")
            js("""
                window.steeredID=current.id
                window.pressEnter=(opts={})=>q('prompt').dispatchEvent(new KeyboardEvent('keydown',{key:'Enter',bubbles:true,cancelable:true,...opts}))
                q('prompt').value='追加指令'; q('prompt').dispatchEvent(new Event('input'))
                pressEnter({shiftKey:true}); pressEnter({isComposing:true})
            """)
            expect("busy(current) && q('prompt').value==='追加指令' && !q('stopTurn').hidden && !q('send').hidden && !q('send').disabled",
                   "keep Shift+Enter and composing text separate from steering")
            js("pressEnter()")
            expect("current?.id===steeredID && current.status==='idle' && !q('prompt').value && q('stopTurn').hidden && document.querySelectorAll('#messages article.user').length===2 && q('messages').textContent.includes('In progress') && q('messages').textContent.includes('追加指令') && q('messages').querySelector('.fork')",
                   "Enter steers a live session without replacing partial output")
            expect("q('messages').querySelectorAll('.replyMeta').length===1 && q('messages').querySelectorAll('.userMeta time').length===2","one duration across steers")
            expect("q('messages').querySelectorAll('.retry').length===1 && q('messages').querySelector('.userMeta .retry').closest('article').querySelector('.userBubble').textContent==='追加指令'", "only the latest steering input offers send again")
            _ = beginHold("hold-steer-stop")
            js("q('prompt').value='unsent'; q('prompt').dispatchEvent(new Event('input')); q('stopTurn').click()")
            expect("current.status==='interrupted' && q('prompt').value==='unsent' && document.querySelectorAll('#messages article.user').length===1",
                   "explicit stop keeps the unsent draft")
            js("q('recovery').querySelector('button').click()")
            expect("document.querySelector('.nativeResume input')?.checked && document.querySelector('.reviewSheet textarea').value.includes('hold-steer-stop') && q('prompt').value==='unsent'","review interrupted session before resuming and retain unsent text")
            js("document.querySelector('.nativeResume input').click()")
            expect("!document.querySelector('.reviewSheet textarea').readOnly && document.querySelector('.reviewSheet p').innerText.includes('摘要')","explicit editable portable fallback")
            js("document.querySelector('.reviewSheet').close()")
            expect("current.status==='interrupted' && document.querySelectorAll('#messages article.user').length===1 && q('prompt').value==='unsent'","cancel recovery without reissuing a request")
            let agent = beginHold("hold-reconnect")
            js("void change(current,{pinned:true})")
            expect("document.querySelectorAll('#sessions .active .spinner').length===2 && document.querySelector('#sessions .pinned .active')?.dataset.id===current.id", "pin running chat without removing its workspace row")
            expect("Array.from(document.querySelectorAll('#sessions .heading span')).some(n=>n.textContent==='default') && document.getElementById('cwd').value.endsWith('/Documents/aihub') && Array.from(document.getElementById('cwd').options).filter(o=>o.text==='default').length===1", "default workspace label and deduplicated menu")
            let manager = AIWorkspace.shared.pidForTest
            guard agent > 0, manager > 0 else { print("AI FAIL missing child"); return 1 }
            expect("document.querySelector('#messages .answer strong') && document.querySelector('#messages .answer.plain')?.innerText.includes('In progress') && !document.getElementById('progress').hidden && document.querySelector('#progress time').textContent", "live reply with earlier formatted message and elapsed time")
            expect("document.querySelector('.answer.plain a')?.href==='https://example.org/help' && document.querySelector('.answer.plain a').textContent==='Reference'", "a web link split across streaming chunks becomes clickable before completion")
            expect("document.querySelectorAll('#messages .plan').length===1 && document.querySelector('#messages .plan summary')?.innerText.includes('1/2') && document.querySelector('#messages .tool summary')?.innerText.includes('Check dependencies')", "live plan and latest grouped action")
            js("document.querySelector('#messages .tool summary')?.click()")
            expect("document.querySelector('#messages .tool details[open]')?.innerText.includes('Read project files') && !document.getElementById('messages').textContent.includes('private-fixture')","expand progress without raw thoughts")
            expect("!document.querySelector('#messages .fork')", "no fork for streaming or intermediate text")
            expect("""
                (()=>{const node=messageNode({role:'tool',seq:0,text:'✕ commandExecution · failed'},false)
                $('messages').append(node)
                const title=node.querySelector('strong')
                const ok=title.textContent.includes('失败') && getComputedStyle(title).color===getComputedStyle(node).color
                node.remove()
                return ok})()
                ""","failed tool uses ordinary step color and keeps the failure label")
            expect("""
                (()=>{
                  const line=(id,type,value)=>'↳ #'+id+' '+type+' '+JSON.stringify(value)
                  const data=['#1 read',line(1,'Input','{"file_path":"sample.md"}')]
                  const start=messageNode({role:'tool',seq:0,text:data.join('\\n')},false)
                  if (!start.querySelector('summary').textContent.includes('sample.md') ||
                      start.querySelector('.trace section')) return false
                  start.querySelector('details').open=true
                  for (let i=2;i<=93;i++) data.push('#'+i+' bash',line(i,'Input','{"command":"echo '+i+'"}'))
                  for (let i=93;i>1;i--) data.push(line(i,'Output','out '+i))
                  data.push(line(1,'Output','first\\n<img src=x>\\n✕ #3'),'✕ #2')
                  const next=messageNode({role:'tool',seq:0,text:data.join('\\n')},false,start)
                  const rows=next.querySelectorAll('details[open] .trace section')
                  return rows.length===93 && !next.querySelector('img') &&
                    next.querySelector('summary').textContent.includes('93 项操作') &&
                    next.querySelector('summary').textContent.includes('bash · echo 93') &&
                    rows[0].innerText.includes('first\\n<img src=x>') && rows[1].textContent.includes('失败') &&
                    !rows[2].textContent.includes('失败') &&
                    Array.from(rows).slice(1).every((row,i)=>row.querySelector('pre:last-child') &&
                      row.querySelectorAll('pre')[1].textContent==='out '+(i+2))
                })()
                ""","DSH trace groups interleaved results, preserves open state and treats output as plain text")
            expect("""
                (() => {
                  const add=toolRuns()
                  const update=(i,status,output)=>add({seq:i,tool:{type:'tool_call',callId:'id-'+i,
                    name:'bash',status,error:null,detail:{type:'shell',command:'echo '+i,output}}})
                  const run=update(1,'running')
                  const msg={seq:1,role:'tool',text:'bash',run}
                  for (let i=2;i<=93;i++) if (update(i,'running')!==run) return false
                  const first=messageNode(msg,false)
                  if (first.querySelector('.trace section')) return false
                  first.querySelector('details').open=true
                  add({seq:100,role:'assistant',text:'progress'})
                  for (let i=93;i>=1;i--) {
                    if (update(i,i===2?'canceled':'completed','ok '+i+' <img src=x>')!==run) return false
                  }
                  const next=messageNode(msg,false,first)
                  const rows=next.querySelectorAll('details[open] .trace section')
                  return rows.length===93 && !next.querySelector('img') &&
                    rows[1].textContent.includes('已取消') &&
                    next.querySelector('summary').textContent.includes('93 项操作') &&
                    Array.from(rows).every((row,i)=>row.querySelectorAll('pre')[1].textContent==='ok '+(i+1)+' <img src=x>')
                })()
                ""","structured calls retain order, text safety, cancellation and expansion across interleaved updates")
            screenshot("-stream")
            js("document.getElementById('toggleMonitor').click()")
            check(wait { UserDefaults.standard.bool(forKey: "aihub.usageCollapsed") }, "persist collapsed quota layout")
            controller.closeTab()
            RunLoop.main.run(until: Date().addingTimeInterval(0.85))
            check(kill(agent, 0) == 0 && kill(manager, 0) == 0 && AIWorkspace.activity != nil, "running turn survives closing last hub")
            controller.newPlugin(ai)
            controller.newPlugin(ai)
            expect("document.getElementById('title').textContent==='hold-reconnect' && document.querySelector('.spinner') && document.getElementById('messages').textContent.includes('In progress')", "reattach to running turn")
            check(controller.tabs.count == before && AIWorkspace.shared.pidForTest == manager && kill(agent, 0) == 0, "same manager and CLI")
            expect("document.getElementById('sidebar').offsetWidth===202 && paneWidths.sidebar===202", "restore sidebar width after reopening AI Hub")
            expect("document.querySelector('#toggleMonitor[aria-expanded=false]') && document.querySelector('#stats.compact [data-harness]')", "reopening a running hub restores collapsed usage")
            js("document.getElementById('toggleMonitor').click()")
            check(wait { UserDefaults.standard.object(forKey: "aihub.usageCollapsed") as? Bool == false }, "persist expanded quota layout")
            js("document.querySelector('#sidebar>.splitter').dispatchEvent(new MouseEvent('dblclick'))")
            try Data().write(to: home.appendingPathComponent("hold-reconnect"))
            expect("!document.querySelector('.spinner') && document.querySelector('#messages .link') && document.querySelectorAll('article.user').length===1", "finish without replay")
            expect("!document.querySelector('#messages .answer.plain') && document.querySelectorAll('#messages .tool').length===1 && document.querySelectorAll('#messages .answer').length===2 && document.getElementById('progress').hidden","replayed steps and final Markdown exactly once")
            expect("document.querySelectorAll('#messages .answer a').length===2 && document.querySelector('.answer a')?.href==='https://example.org/help'", "restored history retains both external links without duplication")
            expect("document.querySelectorAll('#messages .fork').length===1 && document.querySelector('#messages .fork').getAttribute('aria-label')==='从此处分支对话'","one localized fork for the completed answer")
            js("""
              window.originID=current.id
              window.elById=$;window.originAccess=selected.mode
              document.getElementById('prompt').value='source draft'
              document.getElementById('prompt').dispatchEvent(new Event('input'))
              document.querySelector('#messages .fork').click()
            """)
            expect("!elById('menu').hidden && elById('menu').querySelector('svg[data-harness=codex]')","fork picker offers alternate installed harnesses")
            js("elById('menu').querySelector('svg[data-harness=codex]').closest('button').click()")
            expect("document.querySelector('.reviewSheet textarea')?.value.includes('hold-reconnect') && !document.querySelector('.reviewSheet textarea').value.includes('source draft')","review history without exposing draft")
            js("document.querySelector('.transferChoices button').click()")
            expect("document.querySelector('.reviewSheet textarea').value.includes('目标与最近要求')","local transfer summary includes the task goal")
            js("document.querySelector('.reviewSheet textarea').value='approved context';document.querySelector('.reviewSheet .primary').click()")
            expect("current?.provider==='codex' && current.forkSource===originID && selected.mode===originAccess && !loading && messages.size===1 && elById('messages').textContent.includes('approved context') && !elById('messages').textContent.includes('In progress')","cross-harness branch carries only approved context and source access")
            js("document.querySelector('.branchOrigin button').click()")
            expect("current?.id===originID && !loading && elById('prompt').value==='source draft'","handoff preserves source and unsent draft")
            js("document.querySelector('#messages .fork').click()")
            expect("!elById('menu').hidden","open branch picker again")
            js("elById('menu').firstElementChild.click()")
            expect("current?.forkSource===originID && current.id!==originID && selected.mode===originAccess && !loading && !document.getElementById('prompt').value && document.querySelector('.branchOrigin button')?.textContent.includes('hold-reconnect')","open independent branch with a return link")
            expect("document.getElementById('model').value==='alpha' && document.getElementById('effort').value==='low' && document.querySelectorAll('article.user').length===1 && document.querySelectorAll('#messages .tool').length===1 && !document.querySelector('#messages .retry')","inherit settings and visible history without replay")
            expect("document.querySelector('#sessions .active')?.innerText.includes('分支') && document.activeElement===document.getElementById('prompt')","select branch and focus composer")
            expect("document.getElementById('cwd').previousElementSibling.textContent==='default' && !document.querySelector('#sessions .pinned .active')", "branch keeps default directory without inheriting pin")
            screenshot("-branch")
            js("document.querySelector('.branchOrigin button')?.click()")
            expect("current?.id===originID && !loading && document.getElementById('prompt').value==='source draft' && !document.querySelector('.branchOrigin')","return to original chat and recover unsent draft")
            let second = MainWindowController(pasteboard: .withUniqueName())
            second.showWindow(nil)
            second.newPlugin(ai)
            second.newPlugin(ai)
            check(wait { second.activeWebEditor?.ready == true } && second.tabs.filter({ $0.document.webDocument?.plugin.isAI == true }).count == 1, "one hub per window")
            controller.closeTab()
            RunLoop.main.run(until: Date().addingTimeInterval(0.8))
            check(kill(manager, 0) == 0 && AIWorkspace.shared.pidForTest == manager, "another window retains helper")
            second.closeTab()
            second.window?.close()
            check(wait { kill(manager, 0) != 0 && kill(agent, 0) != 0 }, "last idle tab releases helper and CLI")
            controller.newPlugin(ai)
            expect("document.getElementById('newSession') && !document.getElementById('newSession').disabled && document.querySelector('#sessions .row')", "reopen idle hub")
            expect("document.querySelector('#toggleMonitor[aria-expanded=true]') && document.querySelector('#stats:not(.compact) .metrics .quotaWindows')", "reopening after helper restart restores expanded usage")
            js("document.getElementById('hubSettings').click();document.getElementById('manageService').click()")
            check(AINotifications.kind(["type":"permission", "permission":["kind":"question"]]) == "question" &&
                  AINotifications.kind(["type":"permission"]) == "approval" &&
                  AINotifications.kind(["type":"done", "status":"idle"]) == "finished" &&
                  AINotifications.kind(["type":"done", "status":"error"]) == "failed" &&
                  AINotifications.kind(["type":"done", "status":"interrupted"]) == nil &&
                  AINotifications.kind(["type":"message"]) == nil, "notify for actionable events, never for deltas or a manual stop")
            expect("$('taskNotifications')?.disabled===false && !$('taskNotifications').checked","native alerts are opt-in without a permission prompt")
            expect("document.getElementById('keepAlive')?.disabled===false && !document.getElementById('keepAlive').checked","service is opt-in")
            expect("document.querySelectorAll('.sleepPolicy input[type=radio]').length===4 && document.querySelector('.sleepPolicy input:checked')?.value==='off' && $('acOnly').checked && $('acOnly').disabled","automatic sleep prevention defaults off, AC only")
            js("document.querySelector('.sleepPolicy input[value=tasks]').click()")
            expect("!document.querySelector('.sleepPolicy').disabled && !$('acOnly').disabled && $('sleepStatus').dataset.state==='idle'","task-only policy waits for work")
            js("$('acOnly').click()")
            expect("!document.querySelector('.sleepPolicy').disabled && !$('acOnly').checked","allow battery use explicitly")
            js("document.querySelector('.sleepPolicy input[value=always]').click()")
            expect("!document.querySelector('.sleepPolicy').disabled && $('sleepStatus').dataset.state==='active' && !$('keepAlive').checked","idle sleep assertion is independent of service lifetime")
            expect("$('startPaseo')?.disabled===false && !$('stopPaseo') && $('remoteIndicator').hidden", "Paseo is independent and initially off")
            screenshot("-service")
            js("$('startPaseo').click()")
            expect("$('remoteRemember')?.checked && $('remoteFull')?.checked && !$('pairCode')", "first start requests explicit phone permissions")
            js("$('manageService').click();void api('remoteStart',{scope:'allProjects',relay:'127.0.0.1:1',remember:true,fullAccess:false,publicOnly:true})")
            expect("$('stopPaseo')?.disabled===false && !$('remoteIndicator').hidden && !$('keepAlive').checked && !$('pairCode')","stop available while reconnecting without keep-alive")
            screenshot("-paseo-service")
            js("document.getElementById('keepAlive').click()")
            expect("!document.getElementById('keepAlive').disabled && document.getElementById('keepAlive').checked","enable background service")
            let persistent = AIWorkspace.shared.pidForTest
            controller.closeTab()
            check(wait { AIWorkspace.shared.pidForTest == 0 }, "idle editor disconnects from persistent helper")
            let until = Date().addingTimeInterval(1)
            _ = wait { Date() > until }
            check(persistent > 0 && kill(persistent, 0) == 0, "background service survives last idle tab")
            controller.newPlugin(ai)
            expect("document.getElementById('newSession') && !document.getElementById('newSession').disabled && document.querySelector('#sessions .row')", "reconnect to background service")
            check(AIWorkspace.shared.pidForTest == persistent, "keep-alive reuses same process")
            js("document.getElementById('hubSettings').click();document.getElementById('manageService').click()")
            expect("document.getElementById('keepAlive')?.checked && !document.getElementById('keepAlive').disabled","service preference survived closing the page")
            expect("document.querySelector('.sleepPolicy input:checked')?.value==='always' && !$('acOnly').checked && $('sleepStatus').dataset.state==='active'","reconnect to same sleep policy")
            expect("$('stopPaseo')?.disabled===false && !$('startPaseo')","Paseo survives the last editor disconnect")
            js("$('stopPaseo').click()")
            expect("$('startPaseo')?.disabled===false && $('remoteIndicator').hidden && $('keepAlive').checked","stopping Paseo leaves the background service running")
            js("$('startPaseo').click()")
            expect("$('stopPaseo')?.disabled===false && !$('remoteIndicator').hidden && $('keepAlive').checked && !$('pairCode')","one click starts saved server without exposing credentials")
            js("void api('remoteStatus',{publicOnly:true}).then(r=>window.restoredGrant=r.reused && r.autoResume && !r.fullAccess && !r.qr && !r.password)")
            expect("window.restoredGrant","restart keeps the original restricted grant")
            js("$('stopPaseo').click()")
            expect("$('startPaseo')?.disabled===false && $('remoteIndicator').hidden","stop saved server")
            js("document.querySelector('.sleepPolicy input[value=off]').click()")
            expect("!document.querySelector('.sleepPolicy').disabled && $('acOnly').disabled && $('sleepStatus').dataset.state==='idle' && $('keepAlive').checked","release sleep assertion without stopping service")
            js("document.getElementById('keepAlive').click()")
            expect("!document.getElementById('keepAlive').disabled && !document.getElementById('keepAlive').checked","restore idle shutdown")
            js("$('startPaseo').click()")
            expect("$('stopPaseo')?.disabled===false && !$('keepAlive').checked","Paseo alone can keep a helper running")
            let serverPID = AIWorkspace.shared.pidForTest
            controller.closeTab()
            check(wait { AIWorkspace.shared.pidForTest == 0 }, "detach before simulating helper restart")
            RunLoop.main.run(until: Date().addingTimeInterval(0.7))
            guard serverPID > 0, serverPID == persistent, kill(serverPID, SIGTERM) == 0,
                  wait({ kill(serverPID, 0) != 0 }) else { print("AI FAIL isolated Paseo process did not survive or exit"); return 1 }
            AIWorkspace.resumeIfRequested()
            var resumedPID: pid_t = 0
            check(wait {
                resumedPID = AIWorkspace.shared.pidForTest
                return resumedPID > 0 && resumedPID != serverPID
            }, "launch hint restarts Paseo without an AI Hub tab")
            check(wait { AIWorkspace.shared.pidForTest == 0 }, "startup check releases the idle editor connection")
            controller.newPlugin(ai)
            expect("$('newSession') && !$('newSession').disabled && !$('remoteIndicator').hidden && document.querySelector('#sessions .row')", "restore phone sharing before opening settings")
            check(resumedPID > 0 && AIWorkspace.shared.pidForTest == resumedPID, "reattach to automatically started server")
            js("$('prompt').value='Unsaved after interruption';editedDraft()")
            check(resumedPID > 0 && kill(resumedPID, SIGKILL) == 0, "simulate resident service crash")
            expect("!hostOnline && !$('startupError').hidden && !$('reconnect').disabled", "offer manual recovery after service exit")
            js("void api('taskList',{id:current.id}).catch(e=>window.lateTaskError=e.message)")
            expect("window.lateTaskError==='SERVICE_CLOSED'", "late task refresh cannot restart the service")
            RunLoop.main.run(until: Date().addingTimeInterval(1.2))
            check(AIWorkspace.shared.pidForTest == 0, "wait for user action before restarting AI Hub")
            js("$('reconnect').click()")
            check(wait { AIWorkspace.shared.pidForTest > 0 && AIWorkspace.shared.pidForTest != resumedPID },
                  "manual retry starts a new service")
            expect("hostOnline && $('startupError').hidden && $('prompt').value==='Unsaved after interruption' && !$('remoteIndicator').hidden", "restore page and draft without replay")
            js("$('prompt').value='';editedDraft()")
            js("$('hubSettings').click();$('manageService').click()")
            expect("$('stopPaseo')?.disabled===false && !$('keepAlive').checked","restarted Paseo does not enable keep-alive")
            js("$('stopPaseo').click()")
            expect("$('startPaseo')?.disabled===false && $('remoteIndicator').hidden","stop automatically started server")
            js("document.getElementById('exitSettings').click()")
            let finishing = beginHold("hold-unseen")
            js("void change(current,{pinned:true})")
            expect("document.querySelectorAll('#sessions .active .spinner').length===2", "both pinned and workspace rows show progress")
            let finalManager = AIWorkspace.shared.pidForTest
            guard finishing > 0, finalManager > 0 else { print("AI FAIL missing background CLI"); return 1 }
            controller.closeTab()
            check(kill(finalManager, SIGTERM) == 0, "request shutdown during a live turn")
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            check(kill(finalManager, 0) == 0 && kill(finishing, 0) == 0, "defer shutdown until the turn completes")
            try Data().write(to: home.appendingPathComponent("hold-unseen"))
            check(wait { kill(finalManager, 0) != 0 && kill(finishing, 0) != 0 }, "last background task releases helper")
            controller.newPlugin(ai)
            expect("Array.from(document.querySelectorAll('#sessions .row')).some(n=>n.innerText.includes('hold-unseen') && n.querySelector('.unread'))", "background reply survives process exit")
            expect("Array.from(document.querySelectorAll('#sessions .row')).filter(n=>n.innerText.includes('hold-unseen') && n.querySelector('.unread')).length===2", "pinned and workspace rows share unread status")
            js("Array.from(document.querySelectorAll('#sessions > .row')).find(r=>r.innerText.includes('hold-unseen')).firstElementChild.click()")
            expect("document.querySelectorAll('#sessions .active').length===2 && !document.querySelector('#sessions .active .unread') && !loading", "opening the workspace row clears unread in both places")
            js("void change(current,{pinned:false})")
            expect("document.querySelectorAll('#sessions .active').length===1 && !document.querySelector('#sessions .pinned .active')", "unpin keeps the original workspace row")
            js("""
              window.addHere=name=>Array.from(document.querySelectorAll('#sessions .heading')).find(n=>n.innerText.includes(name)).querySelector('.addChat').click()
              window.addHere('default')
            """)
            expect("!current && !selected.groupId && selected.cwd===defaultDirectory && document.activeElement===document.getElementById('prompt')","new default workspace draft")
            js("addHere('Projects')")
            expect("!current && selected.groupId && selected.cwd.endsWith('练习') && document.getElementById('title').textContent.includes('Projects')","new chat in named group with one working directory")
            js("document.getElementById('prompt').value='group message';document.getElementById('prompt').dispatchEvent(new Event('input'));document.getElementById('send').click()")
            expect("current?.groupId===selected.groupId && current?.title==='group message' && !busy(current) && document.querySelector('#messages .fork')","first message created in the selected group")
            js("document.getElementById('newSession').click()")
            expect("!current && !selected.groupId && selected.cwd===defaultDirectory","top button resets group and folder")
            js("""
                window.recentToggle = ()=>document.querySelector('#sessions .recent .heading button')
                window.recentIDs = ()=>Array.from(document.querySelectorAll('#sessions .recent .row'),r=>r.dataset.id)
                ;(async()=>{
                  const ids=[]
                  for(let i=0;i<9;i++){
                    const chat=await LT.ai.request('create',{provider:'dsh',cwd:defaultDirectory,title:'Recent '+i})
                    ids.unshift(chat.id)
                  }
                  await LT.ai.request('update',{id:ids[1],archived:true})
                  await LT.ai.request('update',{id:ids[2],pinned:true})
                  ids.splice(1,1)
                  await refresh()
                  window.latestChats=ids.slice(0,7)
                })()
            """)
            expect("window.latestChats && recentToggle()?.getAttribute('aria-expanded')==='false' && recentIDs().length===0 && !document.querySelector('.recent .addChat') && !document.querySelector('#sessions .recent ~ .heading .addChat')", "recent follows workspaces and starts collapsed")
            js("recentToggle().click()")
            expect("recentToggle().getAttribute('aria-expanded')==='true' && recentIDs().join()===latestChats.join()", "seven latest chats, newest first, excluding archived and without duplicate pins")
            js("""
                window.beforePin=current?.id
                const recentRow=document.querySelector('.recent .row')
                recentRow.dispatchEvent(new MouseEvent('mouseenter'))
                recentRow.querySelector('.pinChat').click()
            """)
            expect("Array.from(document.querySelectorAll('.pinned .row')).some(r=>r.dataset.id===latestChats[0]) && current?.id===beforePin", "pin from Recent does not switch chats")
            js("document.querySelector('.recent .row button').click()")
            expect("current?.id===latestChats[0] && !loading && document.querySelector('.recent .active')?.dataset.id===current.id", "open existing chat from recent")
            js("recentToggle().click()")
            expect("recentIDs().length===0 && current?.id===latestChats[0] && document.querySelector('#sessions > .active')?.dataset.id===current.id", "collapse recent without disturbing workspace or current chat")
            // Use a real installed v2 tool and the shipping WebKit reply channel.
            let composer = try installComposer(in: library, at: home)
            let sentMarker = home.appendingPathComponent("plugin-sent")
            // Switching between two plug-ins may evict the destination WebView.
            let previousChat = js("current.id")
            let previousCount = js("String(sessions.length)")
            js("$('prompt').value='original draft';save()")
            let hubPage = controller.activeWebEditor
            controller.newPlugin(composer)
            guard let sender = controller.activeWebEditor, wait({ sender.ready }),
                  let sourceIndex = controller.tabs.firstIndex(where: { $0.webEditor === sender })
            else { print("AI FAIL open sender"); return 1 }
            let draftFolder = String(decoding: try JSONEncoder().encode(other.path), as: UTF8.self)
            js("LT.aiHub.compose({title:'  报告 <b>📝  ',text:'plugin-body',cwd:\(draftFolder)+'/',harness:'dsh',model:'alpha'}).then(ok=>window.ok=String(ok));void 0")
            check(wait { controller.activeWebEditor === hubPage && hubPage?.ready == true && js("String(draftTitle)") == "报告 <b>📝" }, "wait for sender handoff")
            expect("!current && !loading && $('title').textContent==='报告 <b>📝' && !$('title').children.length && $('prompt').value==='plugin-body' && sessions.length===\(previousCount) && document.activeElement===$('prompt')", "compose fills a clean named draft in the existing AI tab")
            expect("selected.cwd===directories.find(dir=>dir.endsWith('/other project')) && $('cwd').value===selected.cwd && selected.provider==='dsh' && $('model').value==='alpha' && !selected.autoModel && $('draftReview').hidden && !$('send').disabled", "plugin preselects known directory, harness and model")
            screenshot("-compose-target")
            check(controller.activeWebEditor === hubPage && controller.aiPending == nil &&
                  controller.tabs.filter({$0.document.webDocument?.plugin.isAI == true}).count == 1 &&
                  !fm.fileExists(atPath: sentMarker.path), "one hub, no automatic request")
            if let web = sender.webView {
                check(wait { js("String(window.ok)", in: web) == "true" }, "compose acknowledgement")
                js("LT.aiHub.compose({text:'hidden'}).catch(e=>window.denied=e.message);void 0", in: web)
                check(wait { js("String(window.denied)", in: web).contains("PERMISSION_DENIED") }, "hidden sender denied")
            } else { check(false, "warm sender") }
            js("""
              api('history',{id:'\(previousChat)'}).then(s=>window.oldDraft=s.session.draft)
              api('recall').then(s=>window.savedDraft=s)
              void 0
            """)
            expect("window.oldDraft==='original draft' && window.savedDraft?.draftTitle==='报告 <b>📝' && savedDraft.draft==='plugin-body' && !savedDraft.id", "preserve prior session and remember unsent title")
            controller.selectTab(at: sourceIndex)
            check(wait { sender.ready && controller.activeWebEditor === sender }, "second sender ready")
            js("LT.aiHub.compose({title:'other',text:'replace'});void 0")
            expect("$('dialog').open && $('prompt').value==='plugin-body'", "a second request cannot overwrite unsubmitted text silently")
            js("$('dismiss').click()")
            expect("!$('dialog').open && draftTitle==='报告 <b>📝' && $('prompt').value==='plugin-body'", "cancel replacement")
            controller.selectTab(at: sourceIndex)
            hubPage?.releaseIfHidden()
            check(wait { hubPage?.webView == nil }, "evict unsent draft page")
            controller.newPlugin(ai)
            expect("initialized && !loading && !current && $('title').textContent==='报告 <b>📝' && $('prompt').value==='plugin-body'", "restore draft and title together after eviction")
            expect("selected.cwd===directories.find(dir=>dir.endsWith('/other project')) && selected.provider==='dsh' && selected.model==='alpha' && draftTarget?.model==='alpha' && $('draftReview').hidden", "restore requested settings after eviction")
            js("""
               $('model').value='beta';$('model').dispatchEvent(new Event('change'))
               $('prompt').value+=' edited';$('prompt').dispatchEvent(new Event('input'))
               window.originalAPI=api
               api=async(a,o)=>{if(a==='create') {window.triedTitle=o.title;throw Error('AI_BUSY')} return originalAPI(a,o)}
               $('send').click()
            """)
            expect("!submitting && !current && window.triedTitle===draftTitle && draftTitle==='报告 <b>📝' && $('prompt').value==='plugin-body edited'", "failed creation preserves title and edited message")
            js("api=originalAPI;$('send').click()")
            expect("current?.title==='报告 <b>📝' && !busy(current) && !draftTitle && !submitting && document.querySelector('#messages .fork')", "explicit send creates titled chat")
            check(fm.fileExists(atPath: sentMarker.path), "explicit send reaches harness with edited body only")
            expect("current?.cwd===directories.find(dir=>dir.endsWith('/other project')) && current?.provider==='dsh' && current?.model==='beta' && !draftTarget", "send uses user override and plugin directory")
            js("$('newSession').click()")
            expect("!draftTitle && $('title').textContent===word('start') && !$('prompt').value", "new chat clears submitted title")
            controller.closeTab()
            check(wait { sender.ready && controller.activeWebEditor === sender }, "return to sender")
            js("LT.aiHub.compose({title:'cold',text:'unsent',model:'test-codex'});void 0")
            expect("initialized && !loading && !current && $('title').textContent==='cold' && $('prompt').value==='unsent' && !sessions.some(s=>s.title==='cold')", "deliver through pending on cold tab launch")
            expect("selected.provider==='codex' && selected.model==='test-codex' && $('draftReview').hidden", "model alone chooses a unique visible harness on cold launch")
            controller.aiPending = ["text":"No title", "newChat":true]
            controller.activeWebEditor?.aiEvent(["type":"compose"])
            expect("$('dialog').open && $('prompt').value==='unsent'", "ask before replacing a new chat")
            js("$('accept').click()")
            expect("!$('dialog').open && !current && !draftTitle && $('title').textContent===word('start') && $('prompt').value==='No title'", "explicit replacement resets prior title without appending")
            js("""
              reset();composeNewDraft({text:'missing',cwd:'/unknown-test-project',harness:'absent',model:'not-installed'})
              send()
            """)
            expect("!current && !$('draftReview').hidden && $('draftReview').dataset.field==='cwd' && $('send').disabled && !directories.includes('/unknown-test-project')", "unregistered path needs confirmation before sending")
            js("$('draftReview').click()")
            expect("selected.cwd===directories.find(dir=>dir.endsWith('/other project')) && $('draftReview').dataset.field==='model' && !$('draftReview').hidden && $('send').disabled", "native chooser overrides unregistered suggestion, unavailable harness still blocks")
            js("""
              $('draftReview').click()
            """)
            expect("!$('picker').hidden","unavailable suggestion opens model picker")
            js("""
              picker.close()
              reset();composeNewDraft({text:'ambiguous',model:'alpha'})
            """)
            expect("!$('draftReview').hidden && $('send').disabled","duplicate model requires explicit user choice")
            js("""
              $('provider').value='dsh';$('provider').dispatchEvent(new Event('change'))
            """)
            expect("$('draftReview').hidden && !$('send').disabled && selected.provider==='dsh'", "explicit user selection resolves ambiguity")
            js("""
              reset();composeNewDraft({text:'late',harness:'dsh',model:'late-model'})
              window.lateBlocked=$('send').disabled && !$('draftReview').hidden
              selectedProvider().models.push('late-model')
              controls()
              window.lateMatched=selected.model==='late-model' && !$('send').disabled && $('draftReview').hidden
              selectedProvider().models.pop()
              controls()
              window.lateRetired=$('send').disabled && !$('draftReview').hidden
              reset()
            """)
            expect("window.lateBlocked && window.lateMatched && window.lateRetired", "late model discovery and retirement never silently send a fallback")
            js("""
              window.wtFolder=directories.find(dir=>dir.endsWith('/other project'))
              collapsed.delete(wtFolder)
              collapsed.delete('recent')
              api('create',{provider:'dsh',cwd:wtFolder,mode:'full-access',title:'Worktree test'})
                .then(async s=>{window.wtID=s.id;await api('update',{id:s.id,pinned:true});await openSession(s.id);explorer.show()}).catch(report)
              void 0
            """)
            expect("window.wtID && current?.id===wtID && !$('fileTree').hidden && !loading","open project file tree for worktree test")
            js("api('send',{id:wtID,text:'bind-test'}).catch(report);void 0")
            expect("""
              current?.cwd===wtFolder && current.workingDir.endsWith('/worktree-ui') &&
              !busy(current) && $('cwd').value===current.workingDir && $('cwd').parentElement.dataset.icon==='git' &&
              ['#sessions > .active','#sessions .pinned .active','#sessions .recent .active'].every(s=>{
                const row=document.querySelector(s)
                return row?.querySelector('.worktree')?.getBoundingClientRect().width>0 &&
                  row.querySelector('.sessionBadge') && row.querySelector('button').title.includes(current.workingDir)
              }) && !$('fileTree').hidden && $('fileRows').querySelector('[data-path="only-here.md"]') &&
              !directories.includes(current.workingDir)
            ""","bind via ACP CLI and refresh file tree, project and pinned worktree icons")
            screenshot("-worktree")
            js("api('send',{id:wtID,text:'reset-test'}).catch(report);void 0")
            expect("""
              current?.workingDir===wtFolder && !busy(current) && $('cwd').value===wtFolder &&
              !document.querySelector('#sessions .worktree') && $('cwd').parentElement.dataset.icon==='folder' &&
              !$('fileRows').querySelector('[data-path="only-here.md"]')
            ""","reset checkout restores folder, file tree and all badges")
            try library.update(ai) { $0.enabled = false }
            check(AIWorkspace.activity == nil && oldPage?.webView == nil, "deactivation")
            let disabled = MainWindowController(pasteboard: .withUniqueName())
            try disabled.restoreSession(from: hubSave)
            check(disabled.tabs.count == 1 && disabled.isTextEditor, "disabled hub cannot be restored")
            disabled.window?.close()

            let pipes = [Pipe(), Pipe()]
            let clients = [Process(), Process()]
            let markers = [home.appendingPathComponent("peer1"), home.appendingPathComponent("peer2")]
            defer {
                for pipe in pipes { try? pipe.fileHandleForWriting.close() }
                for process in clients where process.isRunning { process.terminate() }
            }
            for i in clients.indices {
                clients[i].executableURL = Bundle.main.executableURL
                clients[i].arguments = ["--aitest", "--peer", markers[i].path]
                clients[i].standardInput = pipes[i]
                try clients[i].run()
            }
            for pipe in pipes { try pipe.fileHandleForWriting.write(contentsOf: [1]) }
            guard wait({ markers.allSatisfy { fm.fileExists(atPath: $0.path) } }) else { print("AI FAIL concurrent connect"); return 1 }
            let managers = try markers.compactMap { Int32(try String(contentsOf: $0, encoding: .utf8)) }
            guard managers.count == 2, managers[0] > 0, managers[0] == managers[1] else { print("AI FAIL duplicate managers"); return 1 }
            check(kill(managers[0], 0) == 0, "independent processes share one manager")
            for i in clients.indices {
                try pipes[i].fileHandleForWriting.write(contentsOf: [1])
                check(wait { !clients[i].isRunning } && clients[i].terminationStatus == 0, "peer completes on same connection")
                if i == 0 {
                    RunLoop.main.run(until: Date().addingTimeInterval(0.65))
                    check(kill(managers[0], 0) == 0, "survives first process exit")
                }
            }
            check(wait { kill(managers[0], 0) != 0 }, "last process disconnect releases manager")
        } catch { print("AI FAIL \(error)"); return 1 }
        print("AI Hub \(checks) checks, \(failures) failures")
        return failures == 0 ? 0 : 1
    }
}
#endif
