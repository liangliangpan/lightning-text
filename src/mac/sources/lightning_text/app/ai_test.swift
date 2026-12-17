#if DEBUG || LIGHTNINGTEXT_TESTS
import AppKit

enum AIWorkspaceTest {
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
            let desktopCLI = home.appendingPathComponent("Applications/DeepSeek Harness.app/Contents/Resources/runtime/cli/bin/dsh")
            try fm.createDirectory(at: desktopCLI.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.createSymbolicLink(at: desktopCLI, withDestinationURL: fake)
            setenv("CFFIXED_USER_HOME", home.path, 1)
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
                    if user['text']=='temporary-lead':
                        import subprocess
                        assert 'aihub run NAME' not in context['text'] and 'aihub run --temp' in context['text']
                        def invoke(*args,text=None,success=True):
                            p=subprocess.run(['aihub',*args,'--json'],input=text,text=True,capture_output=True,timeout=6)
                            assert (p.returncode==0)==success,(args,p.stderr,p.stdout)
                            return json.loads(p.stdout)
                        roster=invoke('agents')['agents']
                        assert len(roster)==2 and all('name' not in x for x in roster)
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
                    elif user['text'] in ('审核','temp-first','temp-follow'):
                        assert ('child-role' in context['text'])==(user['text']=='审核') and 'AIHUB_GRANT' not in os.environ
                        assert resumed==(user['text']=='temp-follow')
                        time.sleep(.75 if resumed else .15)
                        answer={'stopReason':'end_turn'}
                        update={'sessionUpdate':'agent_message_chunk','content':{'type':'text','text':'child answer'}}
                        print(json.dumps(dict(method='session/update',params=dict(sessionId='demo',update=update))),flush=True)
                        print(json.dumps(dict(id=r['id'],result=answer)),flush=True)
                        continue
                    elif user['text']=='追加指令':
                        assert r['params']['sessionId']=='demo' and 'Continue in this session' in context['text']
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
                            push('tool_call_update',toolCallId='01',status='completed')
                            push('tool_call',toolCallId='02',title='Check dependencies')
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
            expect("providers.length===4 && providers.every(p=>!p.discovering && (p.id==='antigravity' ? p.signedIn===false && !p.checkingLogin : p.models?.length)) && !sessions.length", "discover signed-out Antigravity and other catalogs without a prompt")
            check(!fm.fileExists(atPath: home.appendingPathComponent("agy.signed").path) && !fm.fileExists(atPath: home.appendingPathComponent("requested-login").path), "discovery never signs in")
            expect("fontOf('#prompt')===17.5 && fontOf('#newSession')===16.75 && LT.ai.fonts.editor===17.5","initial editor and interface font sizes")
            SettingsStore.shared.mutate { $0.fontSize = 14; $0.uiFontSize = 13 }
            expect("fontOf('#prompt')===14 && fontOf('#newSession')===13", "live font settings before first turn")
            expect("elById('prompt').value.includes('selected text') && !elById('prompt').value.includes('suffix') && !elById('provider').disabled", "draft without sending")
            expect("elById('cwd').value.endsWith('/Documents/aihub') && elById('cwd').options[0].text==='default' && elById('cwd').previousElementSibling.textContent==='default' && elById('cwd').lastElementChild.value==='+'", "default directory and add directory")
            js("elById('modelChoice').click()")
            expect("!elById('picker').hidden && document.querySelectorAll('#harnesses button').length===4 && document.querySelectorAll('#choiceList button').length>1 && [...document.querySelectorAll('#controls select')].every(o=>!o.offsetWidth)", "combined model picker with four harnesses and no native popups")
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
            expect("providers.every(p=>p.chatModes.filter(m=>m==='full-access').length===1)","full access on all four main harnesses")
            for harness in ["codex", "dsh", "qoder", "antigravity"] {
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
            expect("!elById('sessions').children.length","empty pinned area has no header or placeholder")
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
            js("window.metric('codex').dispatchEvent(new MouseEvent('mouseleave'))")
            expect("elById('metricInfo').hidden", "hover ends on mouse leave")
            js("window.metric('dsh').focus()")
            expect("!elById('metricInfo').hidden && elById('metricInfo').textContent.includes('No quota data reported') && !elById('metricInfo').querySelector('.balance')", "focus shows unavailable quota without inventing a percentage")
            js("window.metric('dsh').dispatchEvent(new KeyboardEvent('keydown',{key:'Escape',bubbles:true}))")
            expect("elById('metricInfo').hidden","escape dismisses usage info")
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
                guard let open = panel as? NSOpenPanel else { return nil }
                if action == "pickAttachments" {
                    return open.canChooseFiles && open.allowsMultipleSelection && !chosen.isEmpty ? chosen.removeFirst() : nil
                }
                if action == "pick" { return open.canChooseFiles && !open.canChooseDirectories ? md : nil }
                return open.canChooseDirectories && !open.canChooseFiles ? other : nil
            }
            expect("elById('cwd').value.endsWith('/Documents/aihub')","new chat resets directory to default")
            js("elById('cwd').value='+';elById('cwd').dispatchEvent(new Event('change'))")
            expect("elById('cwd').value.endsWith('other project')", "add folder through native picker")
            js("LT.ai.request('state').then(r=>window.known=r.directories.includes(elById('cwd').value));void 0")
            expect("window.known","persist directory")
            js("elById('cwd').value=window.projectPath;elById('cwd').dispatchEvent(new Event('change'))")
            expect("elById('cwd').value===window.projectPath", "switch back to known directory")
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
            js("elById('newSession').click()")
            expect("document.querySelector('#sessions .row .unread') && !document.querySelector('#sessions .spinner')", "unread completion outside active session")
            js("window.searchButton=elById('toggleSearch');window.searchInput=elById('search')")
            expect("elById('addGroup').nextElementSibling===searchButton && searchButton.getAttribute('aria-expanded')==='false' && !searchInput.getClientRects().length", "conversation search collapsed after new group by default")
            js("searchButton.click()")
            expect("document.activeElement===searchInput && searchInput.getClientRects().length && searchButton.getAttribute('aria-expanded')==='true' && getComputedStyle(searchButton).color!==getComputedStyle(elById('addGroup')).color", "search opens with focus and highlights its icon")
            js("searchInput.value='no-session-has-this-name';searchInput.dispatchEvent(new Event('input'))")
            expect("!sessions.length && document.querySelector('#sessions .note')", "filter the conversation list")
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
            js("document.querySelector('#sessions .row button').click()")
            expect("document.querySelector('#messages .link') && elById('provider').disabled && elById('cwd').disabled", "stream and lock")
            expect("!attachments.length && elById('messages').textContent.includes('tiny.png') && !elById('messages').textContent.includes('iVBOR')","history keeps image reference without payload")
            js("elById('modelChoice').click()")
            expect("!elById('picker').hidden && elById('harnesses').hidden && document.querySelectorAll('#choiceList button').length>1 && [...elById('choiceList').children].every(b=>b.querySelector('svg[data-harness=dsh]'))", "bound chat only offers models from the original harness")
            js("picker.close()")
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
            let openInBrowser = AIWorkspace.shared.openInBrowser
            var browserDocuments = [URL]()
            AIWorkspace.shared.openInBrowser = { url,done in browserDocuments.append(url); done(true) }
            defer { AIWorkspace.shared.openInBrowser = openInBrowser }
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
            js("elById('toggleSearch').click();window.fontChat=current.id;window.priorAnswer=document.querySelector('#messages .answer');elById('prompt').value='font draft';elById('prompt').focus()")
            SettingsStore.shared.mutate { $0.fontSize = 21.5; $0.uiFontSize = 16 }
            expect("fontOf('#prompt')===21.5 && fontOf('#messages article.assistant')===21.5 && fontOf('#messages article.user')===21.5 && fontOf('#previewBody')===21.5 && fontOf('#messages pre')>19 && fontOf('#sessions .row button')===19.25 && fontOf('#search')===18.75 && fontOf('#hubSettings')===18.75 && fontOf('.metrics b')===18.75 && fontOf('#sessions .heading')===17.75 && fontOf('#panelTabs button')===18.75", "live text, code, sidebar and preview sizes")
            screenshot("-fonts")
            js("window.zoomKey=k=>elById('prompt').dispatchEvent(new KeyboardEvent('keydown',{key:k,metaKey:true,bubbles:true,cancelable:true}));zoomKey('+')")
            expect("fontOf('#prompt')===22.5 && LT.ai.fonts.editor===22.5 && fontOf('#sessions .row button')===19.75 && fontOf('#search')===19.25 && fontOf('.quota')===18.25", "Command-plus in composer updates global font once")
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
            check(controller.pasteboard.string(forType: .string) == "selected text", "copy")
            SettingsStore.shared.mutate { $0.language = "zh-Hans"; $0.colorScheme = "Light" }
            expect("document.documentElement.lang==='zh-Hans' && !LT.theme.dark", "live language and theme")
            expect("document.querySelector('#sessions .pinned')?.getAttribute('aria-label')==='置顶' && !elById('sessions').innerText.includes('置顶') && !elById('sessions').innerText.includes('Pinned\\n')","accessible pinned label stays visually hidden after locale change")
            screenshot("-light")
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
            expect("q('teamDialog').open && q('namedLabel').hidden && q('tempAccess').value==='read-only'","empty registry picker")
            js("q('teamDefaults').click()")
            expect("!document.querySelector('[data-provider=dsh] input:checked') && document.querySelector('#temporaryRows input:checked')","defaults exclude lead")
            js("q('teamClear').click();q('teamSearch').value='alpha';q('teamSearch').dispatchEvent(new Event('input'))")
            expect("q('temporaryRows').querySelectorAll('.tempRow').length===1","search by cached model")
            js("q('temporaryRows').querySelector('input').click();window.eff=()=>q('temporaryRows').querySelector('select');eff().value='high';eff().dispatchEvent(new Event('change'));q('teamSearch').value='';q('teamSearch').dispatchEvent(new Event('input'))")
            js("document.querySelector('#temporaryRows [data-provider=dsh] input').click()")
            expect("q('temporaryRows').querySelectorAll('input:checked').length===2 && q('tempAccess').lastChild.disabled","multi-model selection and unsupported access")
            screenshot("-temporary")
            js("q('teamOK').click()")
            expect("!q('teamDialog').open && q('useTeam').checked && q('teamPick').innerText.includes('2')","confirmed temporary team")
            js("q('prompt').value='temporary-lead';q('prompt').dispatchEvent(new Event('input'));q('send').click()")
            guard wait({ fm.fileExists(atPath: home.appendingPathComponent("temp-returned").path) }) else {
                print("AI FAIL temporary CLI",js("document.body.innerText.slice(-680)"))
                return 1
            }
            expect("!busy(current) && document.querySelectorAll('.jobCard .jobRow.idle').length===3","temporary CLI and follow-up")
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
            js("document.querySelector('#settingsContent .primary').click()")
            expect("q('agentName') && q('agentPrompt').value==='' && q('agentAccess').value==='read-only'","new role defaults")
            js("q('agentName').value='Review';q('agentDesc').value='Review the patch';q('agentPrompt').value='child-role';q('agentProvider').value='dsh';q('agentProvider').dispatchEvent(new Event('change'))")
            screenshot("-edit-agent")
            js("document.querySelector('#settingsContent .primary').click()")
            expect("document.querySelector('.agentInfo')?.innerText.includes('Review')","agent registered")
            js("q('exitSettings').click();q('useTeam').click()")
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
            js("window.q=id=>document.getElementById(id)")
            js("q('newSession').click();q('provider').value='codex';q('provider').dispatchEvent(new Event('change'));q('prompt').value='请问我两个问题';q('prompt').dispatchEvent(new Event('input'));q('send').click()")
            expect("current?.status==='waiting' && q('permission').querySelectorAll('fieldset').length===2 && q('permission').textContent.includes('Mint') && q('permission').querySelector('.submitAnswer').disabled","Codex questions with no implicit selection")
            expect("getComputedStyle(q('modelChoice').querySelector('svg[data-harness=codex]')).fill==='rgb(0, 0, 0)'", "light Codex model trigger uses the black mark")
            js("window.askChat=current.id; q('newSession').click()")
            expect("!current && q('permission').hidden && q('sessions').querySelector('.needsAnswer')","other chats remain usable during a question")
            js("void openSession(askChat)")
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
            expect("['.userMeta time','.replyMeta time'].every(sel=>/^\\d{2}:\\d{2}:\\d{2}$/.test(q('messages').querySelector(sel)?.textContent)) && q('messages').querySelector('.replyActions .fork ~ .replyMeta:last-child span') && duration(3675)==='1h 1m 15s'", "second precision and turn duration follow reply actions")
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
            _ = beginHold("hold-steer-stop")
            js("q('prompt').value='unsent'; q('prompt').dispatchEvent(new Event('input')); q('stopTurn').click()")
            expect("current.status==='interrupted' && q('prompt').value==='unsent' && document.querySelectorAll('#messages article.user').length===1",
                   "explicit stop keeps the unsent draft")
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
            screenshot("-stream")
            controller.closeTab()
            RunLoop.main.run(until: Date().addingTimeInterval(0.85))
            check(kill(agent, 0) == 0 && kill(manager, 0) == 0 && AIWorkspace.activity != nil, "running turn survives closing last hub")
            controller.newPlugin(ai)
            controller.newPlugin(ai)
            expect("document.getElementById('title').textContent==='hold-reconnect' && document.querySelector('.spinner') && document.getElementById('messages').textContent.includes('In progress')", "reattach to running turn")
            check(controller.tabs.count == before && AIWorkspace.shared.pidForTest == manager && kill(agent, 0) == 0, "same manager and CLI")
            expect("document.getElementById('sidebar').offsetWidth===202 && paneWidths.sidebar===202", "restore sidebar width after reopening AI Hub")
            js("document.querySelector('#sidebar>.splitter').dispatchEvent(new MouseEvent('dblclick'))")
            try Data().write(to: home.appendingPathComponent("hold-reconnect"))
            expect("!document.querySelector('.spinner') && document.querySelector('#messages .link') && document.querySelectorAll('article.user').length===1", "finish without replay")
            expect("!document.querySelector('#messages .answer.plain') && document.querySelectorAll('#messages .tool').length===1 && document.querySelectorAll('#messages .answer').length===2 && document.getElementById('progress').hidden","replayed steps and final Markdown exactly once")
            expect("document.querySelectorAll('#messages .answer a').length===2 && document.querySelector('.answer a')?.href==='https://example.org/help'", "restored history retains both external links without duplication")
            expect("document.querySelectorAll('#messages .fork').length===1 && document.querySelector('#messages .fork').getAttribute('aria-label')==='从此处分支对话'","one localized fork for the completed answer")
            js("""
              window.originID=current.id
              document.getElementById('prompt').value='source draft'
              document.getElementById('prompt').dispatchEvent(new Event('input'))
              document.querySelector('#messages .fork').click()
            """)
            expect("current?.forkSource===originID && current.id!==originID && !selected.mode && !loading && !document.getElementById('prompt').value && document.querySelector('.branchOrigin button')?.textContent.includes('hold-reconnect')","open independent branch with a return link")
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
            let finishing = beginHold("hold-unseen")
            js("void change(current,{pinned:true})")
            expect("document.querySelectorAll('#sessions .active .spinner').length===2", "both pinned and workspace rows show progress")
            let finalManager = AIWorkspace.shared.pidForTest
            guard finishing > 0, finalManager > 0 else { print("AI FAIL missing background CLI"); return 1 }
            controller.closeTab()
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
