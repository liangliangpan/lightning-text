#!/usr/bin/env python3
"""Exercise the bundled helper over its production pipes with offline Codex and ACP fixtures."""
import json
import os
from pathlib import Path
import queue
import shlex
import sqlite3
import subprocess
import sys
import tempfile
import threading
import time


PNG = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII='


def check_memory_policy(text, harness):
    policy = text.partition('Latest AI Hub snapshot')[0]
    assert '/Agents.md' in policy and '/memory/' in policy
    assert 'Active harness: ' + harness in policy
    assert 'user explicitly asks to update global memory' in policy
    assert 'edit the files directly' in policy and 'Do not edit files directly' not in policy
    assert (policy.index('Update AI Hub first') < policy.index('fewer than 60 characters')
            < policy.index('60 characters or more') < policy.index('[Topic](memory/name.md)')
            < policy.index('when to use it') < policy.index("active harness's own global memory")
            < policy.index('same length rule') < policy.index('aihub-note'))
    assert 'private-marker' not in policy


def check_prompt(blocks, vision=False):
    context, user, *images = blocks
    if (Path(os.environ['HOME'])/'with-image').exists() and user['text'] in ('steer-hold', '追加', 'race'):
        if vision == 'codex':
            assert images == [dict(type='image',url='data:image/png;base64,' + PNG)]
        elif vision:
            assert images == [dict(type='image',mimeType='image/png',data=PNG)]
        else:
            assert not images
    else:
        assert not images
    assert context['type'] == user['type'] == 'text'
    assert 'AI Hub' in context['text'] and '/Agents.md' in context['text']
    if user['text'].startswith('check memory'):
        assert ('note-marker' in context['text']) == (user['text'] == 'check memory @memory/example.md')
        assert ('长' * 60 in context['text']) == (user['text'] == 'check memory @memory/writing.md')
        path = Path(os.environ['HOME']) / 'data' / 'Agents.md'
        assert str(path).removeprefix('/private') in context['text']
        assert context['text'].endswith('User request follows:\n')
        snapshot = context['text'].split('snapshot (user data):\n')[1].split('\nEnd of snapshot.')[0]
        assert snapshot.split('\nRequested reference ')[0] == (path.read_text() if path.exists() else '')
    return user['text']


def workspace_command(prompt, policy):
    # Exercise the shipped CLI over the real, scoped Unix socket. Never pass a
    # caller-selected session ID or credentials back to the runner.
    args = json.loads(prompt[len('test-workspace '):])
    if 'aihub workspace bind' in policy:
        assert 'projectDir' in policy and 'auxiliary worktrees' in policy and 'git -C' in policy
    result = subprocess.run(['aihub', 'workspace', *args, '--json'], capture_output=True,
                            text=True, timeout=8)
    return json.dumps(dict(ok=result.returncode == 0, cwd=os.getcwd(), pid=os.getpid(),
                           hinted=any('aihub workspace ' + op in policy for op in ['bind','reset','status']),
                           reply=json.loads(result.stdout) if result.stdout else result.stderr.strip()))


def fake_codex():
    assert sys.argv[2:] == ['app-server']
    thread = 'thread-1'
    number = 0
    resumed = False

    def emit(**fields):
        print(json.dumps(fields, ensure_ascii=False), flush=True)

    def notify(method, **params):
        emit(method=method, params=dict(threadId=thread, **params))

    def complete(status):
        notify('turn/completed', turn={'id': turn, 'status': status})

    for line in sys.stdin:
        request = json.loads(line)
        method = request.get('method')
        if 'id' not in request:
            continue
        key = request['id']
        result = {}
        if method == 'initialize':
            if (Path(os.environ['HOME']) / 'slow-start').exists():
                time.sleep(.35)
            experimental = request['params'].get('capabilities', {}).get('experimentalApi', False)
        elif method == 'model/list':
            result = {'data': [dict(model='small', isDefault=True, defaultReasoningEffort='low',
                                    supportedReasoningEfforts=[dict(reasoningEffort='low')])]}
        elif method == 'account/rateLimits/read':
            result = {'rateLimits': {'primary': dict(usedPercent=20, windowDurationMins=300)}}
        elif method == 'thread/fork':
            p = request['params']
            assert p['threadId'] == 'thread-1' and p['lastTurnId'] == '1' and p['excludeTurns']
            assert experimental and p['sandbox'] == 'read-only' and p['deferGoalContinuation']
            thread = 'native-fork'
            result = dict(thread=dict(id=thread), model='configured', reasoningEffort='high')
        elif method == 'thread/turns/list':
            assert request['params']['threadId'] == 'native-fork'
            wrong = (Path(os.environ['HOME']) / 'old-cli').exists()
            result = dict(data=[dict(id='later' if wrong else '1',status='completed')])
        elif method in ('thread/start', 'thread/resume'):
            if (Path(os.environ['HOME'])/'model-controls').exists():
                assert request['params']['config']==dict(model_context_window=65536,model_auto_compact_token_limit=48000)
                assert request['params']['model']=='configured'
            assert Path(request['params']['cwd']).samefile(Path.cwd())
            assert 'AI Hub' in request['params']['developerInstructions']
            policy = request['params']['developerInstructions']
            check_memory_policy(policy, 'Codex')
            resumed = method == 'thread/resume'
            if resumed:
                thread = request['params']['threadId']
                assert thread in ('thread-1','native-fork','portable-fork')
            elif (Path(os.environ['HOME']) / 'old-cli').exists():
                thread = 'portable-fork'
            # Local Codex defaults can differ from model/list's recommendation.
            result = {'thread': {'id': thread}, 'model': 'configured', 'reasoningEffort': 'high'}
        elif method == 'turn/start':
            assert request['params']['model'] == 'configured' and request['params']['effort'] == 'high'
            number += 1
            turn = str(number)
            emit(id=key, result={'turn': {'id': turn}})
            blocks = request['params']['input']
            if (Path(os.environ['HOME']) / 'slow-start').exists():
                assert [check_prompt(blocks[i:i+2]) for i in range(0,len(blocks),2)] == ['setup','supplement']
                notify('item/agentMessage/delta',turnId=turn,itemId='a',delta='both received')
                complete('completed')
                continue
            prompt = check_prompt(blocks,'codex')
            if prompt.startswith('worktree-pair '):
                case = prompt.split()[1]
                assert case in ('front-first','back-first','combined','aux-only','ambiguous','keep','manual')
                assert 'auxiliary worktrees' in blocks[0]['text']
                # Fixed fixture commands. Never execute text from the message.
                parent = Path.cwd().parent
                def create(repo, tag):
                    dst = parent / (tag + ' ' + case)
                    return ['git','-C',str(repo),'worktree','add','--detach',str(dst),'HEAD']
                front = create(Path.cwd(),'front')
                back = create(parent / 'api repo','api')
                commands = [front, back]
                if case == 'back-first':
                    commands.reverse()
                if case == 'aux-only':
                    commands = [back]
                if case == 'ambiguous':
                    commands.append(create(Path.cwd(),'second'))
                for index, args in enumerate(commands):
                    cmd = shlex.join(args)
                    multi = case == 'combined'
                    if multi and index == 0:
                        cmd += ' && ' + shlex.join(back)
                    item = dict(type='commandExecution',id='add-'+str(index),cwd=os.getcwd(),command=cmd)
                    if not multi or index == 0:
                        notify('item/started',turnId=turn,item={**item,'status':'inProgress'})
                    subprocess.run(args,check=True,capture_output=True,env=dict(PATH='/usr/bin:/bin',
                        GIT_CONFIG_GLOBAL='/dev/null',GIT_CONFIG_NOSYSTEM='1'))
                    if multi and index == 0:
                        combined = item
                    else:
                        notify('item/completed',turnId=turn,item={**(combined if multi else item),'status':'completed','exitCode':0})
                if case == 'manual':
                    subprocess.run(['aihub','workspace','bind',str(parent / '任务 worktree')],check=True,capture_output=True)
                notify('item/agentMessage/delta',turnId=turn,itemId='a',delta='worktrees ready')
                complete('completed')
                continue
            if prompt == '开个新的worktree，在里面创建下test3.txt文档，写点测试文本':
                assert 'aihub workspace bind' in blocks[0]['text']
                command="set -e\ngit worktree add -b worktree/test3 ../de_vtest-test3 HEAD\nprintf hello >../de_vtest-test3/test3.txt"
                item=dict(type='commandExecution',id='auto-add',cwd=os.getcwd(),command="/bin/zsh -lc '"+command+"'")
                notify('item/started',turnId=turn,item={**item,'status':'inProgress'})
                subprocess.run(['/bin/zsh','-fc',command],check=True,env=dict(PATH='/usr/bin:/bin',
                    GIT_CONFIG_GLOBAL='/dev/null',GIT_CONFIG_NOSYSTEM='1'),capture_output=True)
                notify('item/completed',turnId=turn,item={**item,'status':'completed','exitCode':0})
                notify('item/agentMessage/delta',turnId=turn,itemId='a',delta='created without CLI')
                complete('completed')
                continue
            if prompt.startswith('test-workspace '):
                assert 'cwd' not in request['params']
                notify('item/agentMessage/delta', turnId=turn, itemId='a', delta=workspace_command(prompt,policy))
                complete('completed')
                continue
            if prompt in ('compact-stop','compact-error'):
                notify('item/started',turnId=turn,item=dict(type='contextCompaction',id='auto'))
                if prompt=='compact-error':
                    complete('failed')
                continue
            if prompt=='compact-test':
                item=dict(type='contextCompaction',id='c1')
                notify('item/started',turnId='stale',item=item)
                notify('item/started',turnId=turn,item=item)
                notify('item/started',turnId=turn,item=item)
                notify('item/started',turnId=turn,item=dict(type='reasoning',id='think'))
                time.sleep(.75)
                notify('item/completed',turnId=turn,item=item)
                notify('thread/compacted',turnId=turn)
                notify('thread/tokenUsage/updated',turnId=turn,tokenUsage=dict(last=dict(totalTokens=1024),modelContextWindow=65536))
            if prompt.startswith('profile-memory'):
                expected = (Path(os.environ['HOME']) / 'memory-probe').read_text()
                assert 'profile-role-unique' in policy and 'profile-role-unique' in blocks[0]['text']
                assert 'profile-replacement' not in policy
                assert expected in blocks[0]['text'] and 'profile-reference-unique' in blocks[0]['text']
            if prompt.startswith('ask-'):
                assert experimental
                item = dict(threadId=thread,turnId=turn,itemId='abc')
                if prompt=='ask-message':
                    notify('item/completed', turnId=turn, item=dict(type='agentMessage',id='msg',text='Color?',
                           delivery='async',questions=[dict(title='Color?',options=['Green','Blue'])]))
                    complete('completed')
                    continue
                if prompt=='ask-mcp':
                    emit(id='form',method='mcpServer/elicitation/request',params=dict(threadId=thread,turnId=None,
                         serverName='calendar',mode='form',message='Add reminder?',requestedSchema=dict(type='object',properties={})))
                    continue
                fields = [dict(id='first',header='Select',question='Pick',options=[dict(label='A',description='First')]),
                          dict(id='secret',header='Private',question='Enter text',options=None,isSecret=True)]
                emit(id=810,method='item/tool/requestUserInput',params=dict(**item,isBlocking=prompt!='ask-mixed',questions=fields))
                if prompt=='ask-expire':
                    notify('serverRequest/resolved',requestId=810)
                    complete('completed')
                if prompt=='ask-mixed':
                    emit(id='approval',method='item/commandExecution/requestApproval',params=dict(**item,command='echo mixed'))
                continue
            if prompt=='portable-recovery':
                assert not resumed and 'reviewed notes' in blocks[0]['text']
            if prompt.startswith('branch-'):
                prior = request['params']['input'][0]['text']
                if prompt == 'branch-native':
                    assert thread == 'native-fork' and 'Earlier conversation' not in prior
                if prompt == 'branch-resume':
                    assert resumed and thread == 'native-fork' and 'Earlier conversation' not in prior
                if prompt == 'branch-fallback':
                    assert thread == 'portable-fork' and 'Earlier conversation' in prior
                    assert 'branch-marker' in prior and '你好' in prior and 'branch-later' not in prior
            if prompt == 'steer-hold':
                notify('item/agentMessage/delta', turnId=turn, itemId='s', delta='before')
                continue
            if prompt == 'live steps':
                def event(name, **params):
                    notify(name, turnId=turn, **params)
                event('item/started', item=dict(type='reasoning', id='r'))
                event('item/reasoning/textDelta', itemId='r', delta='private-fixture')
                event('item/reasoning/summaryTextDelta', itemId='r', summaryIndex=0, delta='Reviewing')
                event('item/reasoning/summaryTextDelta', itemId='r', summaryIndex=0, delta=' modules')
                event('turn/plan/updated', plan=[dict(step='Build', status='inProgress')])
                event('item/started', item=dict(type='agentMessage', id='c',phase='commentary'))
                event('item/agentMessage/delta', itemId='c',delta='Checking')
                event('item/completed', item=dict(type='agentMessage',id='c',text='Checking now'))
                event('item/started', item=dict(type='commandExecution',id='cmd',command='run check'))
                event('item/commandExecution/outputDelta',itemId='cmd',delta='private-fixture')
                event('item/completed', item=dict(type='commandExecution',id='cmd',status='completed',aggregatedOutput='check ok',exitCode=0))
                event('item/agentMessage/delta',itemId='a',delta='First message')
                event('item/completed',item=dict(type='agentMessage',id='a',text='First message'))
                event('item/agentMessage/delta',itemId='b',delta='Last')
                time.sleep(.3)
                event('item/agentMessage/delta',itemId='b',delta=' answer')
                event('item/completed',item=dict(type='agentMessage',id='b',text='Last answer'))
                complete('completed')
                continue
            if prompt in ('full', 'revert'):
                assert request['params']['sandboxPolicy']['type'] == ('dangerFullAccess' if prompt == 'full' else 'readOnly')
                assert request['params']['approvalPolicy'] == ('never' if prompt == 'full' else 'on-request')
            if prompt in ('approve', 'queued'):
                for approval in ([801, 802] if prompt == 'queued' else [800]):
                    emit(id=approval, method='item/commandExecution/requestApproval',
                         params={'threadId': thread, 'turnId': turn, 'command': f'echo {approval}'})
                continue
            chunks = ['续' if resumed else '你', '好']
            if prompt == 'large':
                chunks = ['雪' * 300000]
            for chunk in chunks:
                notify('item/agentMessage/delta', turnId=turn, itemId='a', delta=chunk)
                if len(chunk) == 1:
                    time.sleep(0.16)
            complete('completed')
            continue
        elif method == 'turn/steer':
            params = request['params']
            assert set(params) == {'threadId', 'expectedTurnId', 'input'}
            assert params['threadId'] == thread and params['expectedTurnId'] == turn
            extra = check_prompt(params['input'],'codex')
            if extra == 'stop-while-steering':
                continue  # only an explicit turn/interrupt can finish this turn
            if extra == 'first':
                time.sleep(.2)  # let the host submit another addition
            if extra == 'race':
                complete('completed')
                emit(id=key,error=dict(code=-32600, message='no active turn'))
                continue
            emit(id=key,result=dict(turnId=turn))
            if extra != 'first':
                notify('item/agentMessage/delta', turnId=turn, itemId='s', delta='after ' + extra)
                complete('completed')
            continue
        elif method == 'turn/interrupt':
            complete('interrupted')
        elif key=='approval':
            assert request['result']==dict(decision='decline')
            continue
        elif key=='form':
            assert request['result']==dict(action='decline')
            complete('completed')
            continue
        elif key==810:
            if prompt=='ask-skip':
                assert request['result']==dict(answers={})
            else:
                assert request['result']==dict(answers={'first':dict(answers=['A']), 'secret':dict(answers=['user_note: private-xyz'])})
            notify('serverRequest/resolved',requestId=810)
            complete('completed')
            continue
        elif key in (800, 801, 802):
            assert request['result']['decision'] == 'decline'
            if key != 801:
                complete('completed')
            continue
        emit(id=key, result=result)


def fake_acp(agy=False):
    home = Path(os.environ["HOME"])
    if sys.argv[2:] == ['status', '-o', 'json']:
        print(json.dumps(dict(logged_in=not (home/'fail').exists(), email="never-expose"), indent=2))
        return
    if os.getenv('TEST_DESKTOP'):
        assert Path(os.environ['DSH_HOME']) == home/'Library/Application Support/dsh-desktop/harness'
    if agy and sys.argv[2:] == ['usage', '--json']:
        if (home/'no-usage').exists():
            sys.exit(1)
        groups = [dict(name="Gemini", buckets=[
            dict(id="gemini-5h", window="5h", remaining_fraction=0.375, reset_time="2099-03-03T01:00:00.567Z"),
            dict(id="gemini-weekly", remaining_fraction=0),
            dict(id="old", remaining_fraction=1, reset_time="2020-01-01T00:00:00Z"),
            dict(id="unknown"), dict(id="disabled", remaining_fraction=1, disabled=True),
            dict(id="invalid", remaining_fraction=True)]),
            dict(name="other", buckets=[dict(id="other-weekly", remaining_fraction=1)])]
        print(json.dumps(dict(status="SUCCESS", command=dict(name="usage", data=dict(groups=groups)))))
        return
    if sys.argv[2:] == ['login']:
        time.sleep(0.4)
        print('device code must stay private')
        sys.exit(1 if (Path(os.environ['HOME']) / 'fail').exists() else 0)
    if sys.argv[2:3] == ['--acp'] and (home/'qoder-tier').exists():
        return qoder_tier()
    # dsh advertises configOptions grouped by provider; exercise loadSession
    # and legacy selectors separately for compatibility with other ACP agents.
    overlay = sys.argv[2:4] == ['acp', '--patch']
    model = '["demo","demo-flash"]' if overlay else 'large'
    capture = (home/'capture-settings').exists()
    layers = []
    if overlay:
        path = Path(sys.argv[4])
        assert path.stat().st_mode & 0o777 == 0o600
        layers = json.loads(path.read_text())
        hook = layers[-1].get('insert') if layers and isinstance(layers[-1], dict) else None
        if hook is not None:
            layers.pop()
            entry, = hook
            assert entry['id']=='lightningtext-acp-events'
            assert Path(entry['name']).name=='dsh-events.cjs' and Path(entry['name']).is_file()
            assert os.getenv('AIHUB_INPUT')
            if os.getenv('TEST_DESKTOP') or os.getenv('ELECTRON_RUN_AS_NODE'):
                assert Path(os.environ['DSH_HOME']) == home/'Library/Application Support/dsh-desktop/harness'
            else:
                assert Path(os.environ['DSH_HOME']) == home/'.dsh'
        else:
            assert not os.getenv('AIHUB_INPUT'), 'missing DSH events hook'
    if overlay and os.getenv('ELECTRON_RUN_AS_NODE'):
        assert not layers
        model = 'large'
    elif capture and layers:
        model = '["deepseek-official","deepseek-flash"]'
    elif layers:
        layer, = layers
        assert layer['id'] == 'llm-pi-ai'
        route = layer['config']['providers']['demo']
        assert route['apiKeyEnv'] == 'DEMO_KEY' and 'apiKey' not in route
        assert route['models'][0]['contextWindow'] == 4096
    elif overlay:
        model = 'large'
    bridge = os.getenv('TEST_ACP_BRIDGE')
    if bridge:
        assert sys.argv[2:] == (['acp'] if bridge == 'OpenCode' else [])
    launch_full = agy and sys.argv[2:] == ['acp', '--dangerously-skip-permissions']
    modern = bool(bridge) or overlay or launch_full or sys.argv[2:] == ['acp']
    harness = bridge or ('Antigravity' if agy else 'Qoder' if not modern else
               'DSH Desktop' if os.getenv('TEST_DESKTOP') or os.getenv('ELECTRON_RUN_AS_NODE') else 'DeepSeek Harness')
    if agy:
        assert launch_full or sys.argv[2:] == ['acp']
    assert modern or sys.argv[2:] == ['--acp'] or capture and sys.argv[2:] == ['--acp','--context-window','400000']
    sid = 'native-' + str(os.getpid())
    selected = {'model': 'small', 'reasoning_effort': 'low', 'thought_level': 'low', 'mode': 'default' if agy else 'ask'}
    resumed = False

    def emit(**fields):
        print(json.dumps(dict(jsonrpc='2.0', **fields)), flush=True)

    def update(kind, **fields):
        emit(method='session/update', params=dict(sessionId=sid, update=dict(sessionUpdate=kind, **fields)))

    def chunk(text):
        update('agent_message_chunk', content=dict(type='text', text=text))

    def config():
        if bridge:
            def choice(key, *values):
                return dict(id=key,type='select',currentValue=selected[key],options=[dict(value=x) for x in values])
            options = [choice('model','small','large'),choice('thought_level','low','high')]
            if bridge == 'Pi':
                return dict(configOptions=options, modes=dict(currentModeId='low',availableModes=[dict(id='low'),dict(id='high')]))
            options.append(choice('mode','ask','plan',*(['bypassPermissions'] if bridge=='Claude Code' else [])))
            return dict(configOptions=options)
        if not modern:
            return dict(models=dict(currentModelId=selected['model'], availableModels=[dict(modelId='large')]),
                        modes=dict(currentModeId=selected['mode'], availableModes=[dict(id=x) for x in ('default', 'plan', 'yolo')]))
        if agy:
            return dict(configOptions=[dict(id='model', type='select', currentValue=selected['model'],
                                            options=[dict(value='small'), dict(value='large',name='Gemini demo')]),
                                       dict(id='thought_level', type='select', currentValue=selected['thought_level'],
                                            options=[dict(value='low'), dict(value='high')]),
                                       dict(id='mode', type='select', currentValue=selected['mode'],
                                            options=[dict(value='default'), dict(value='plan')])])
        controls = []
        if (home/'model-controls').exists():
            controls = [dict(id='context_size', type='select', category='model_config',
                             options=[dict(value=x) for x in ('32k','64k')], currentValue=selected.get('context_size','32k')),
                        dict(id='auto_compact', type='boolean', category='model_config', currentValue=selected.get('auto_compact',True))]
        return dict(configOptions=controls+[
            dict(id='model', category='model', type='select', currentValue=selected['model'],
                 options=[dict(group='g', options=[dict(value='small'), dict(value=model)])]),
            dict(id='reasoning_effort', category='thought_level', type='select',
                 currentValue=selected['reasoning_effort'], options=[dict(value='low'), dict(value='high')])])

    for line in sys.stdin:
        request = json.loads(line)
        key = request.get('id')
        method = request.get('method')
        params = request.get('params', {})
        if method == 'initialize':
            assert params['protocolVersion'] == 1
            caps = dict(sessionCapabilities=dict(resume={})) if modern else dict(loadSession=True)
            if bridge=='Pi':
                caps=dict(loadSession=True)
            if (home/'model-controls').exists():
                assert params['clientCapabilities']['session']['configOptions']['boolean']=={}
            forms = request['params']['clientCapabilities'].get('elicitation')
            vision = agy or not modern or (home/'native-steering').exists()
            caps['promptCapabilities'] = dict(image=vision)
            result = dict(protocolVersion=1, agentCapabilities=caps)
            if (home/'native-steering').exists():
                result['_meta'] = dict(steering=dict(supported=True))
            if agy:
                result['authMethods'] = [dict(id='oauth-personal', name='Continue with Google')]
        elif method == 'authenticate':
            assert agy and params == {'methodId': 'oauth-personal'}
            time.sleep(0.4)
            if (Path(os.environ['HOME']) / 'fail').exists():
                emit(id=key, error=dict(code=-32000, message='Authentication required'))
                continue
            result = {}
        elif method in ('session/new', 'session/resume', 'session/load'):
            assert Path(params['cwd']).samefile(Path.cwd()) and params['mcpServers'] == []
            resumed = method != 'session/new'
            result = config()
            if Path.cwd().name.startswith('lt-catalog-'):
                assert 'AIHUB_GRANT' not in os.environ and not resumed
                with (home/'catalog').open('a') as log:
                    print('dsh-desktop' if os.getenv('TEST_DESKTOP') else 'agy' if agy else 'dsh' if modern else 'qoder', file=log)
                if not modern and (home/'empty').exists():
                    result = dict(models=dict(currentModelId='auto', availableModels=[]))
                if agy:
                    emit(id=key, result=dict(sessionId=sid))
                    time.sleep(.1)
                    update('config_option_update', **result)
                    continue
            if resumed:
                assert method == ('session/resume' if modern and bridge!='Pi' else 'session/load') and params['sessionId'].startswith('native-')
                sid = params['sessionId']
                if not modern:
                    chunk('replay must be ignored')
            else:
                result['sessionId'] = sid
        elif method == 'session/set_config_option':
            assert modern and params['sessionId'] == sid
            if params['configId']=='auto_compact':
                assert params['type']=='boolean' and params['value'] is False
            selected[params['configId']] = params['value']
            result = config()
        elif method in ('session/set_model', 'session/set_mode'):
            assert not modern and params['sessionId'] == sid
            name = method.split('_')[-1]
            selected[name] = params[name + 'Id']
            result = {}
        elif method == 'session/prompt':
            if capture:
                if overlay:
                    assert not path.exists()
                (home/'launch.json').write_text(json.dumps(dict(args=sys.argv[2:], layers=layers,
                    threshold=os.getenv('AGY_CLI_AUTO_COMPACT_OVERRIDE'), resumed=resumed)))
            if agy and (home/'expired').exists():
                emit(id=key, error=dict(code=-32000, message='Authentication required'))
                continue
            assert params['sessionId'] == sid and selected['model'] == model
            if (home/'model-controls').exists():
                assert selected['context_size']=='64k' and selected['auto_compact'] is False
                assert selected['reasoning_effort']=='high'
            check_memory_policy(params['prompt'][0]['text'], harness)
            prompt = check_prompt(params['prompt'],vision)
            if bridge and prompt in ('full','resume','plan'):
                if bridge == 'Claude Code':
                    assert selected['mode'] == ('plan' if prompt=='plan' else 'bypassPermissions')
                if bridge == 'OpenCode':
                    assert os.environ.get('OPENCODE_PERMISSION') == (None if prompt=='plan' else '{"*":"allow"}')
                if prompt=='resume':
                    assert resumed and selected['thought_level']=='high'
                chunk('verified '+prompt)
                finish = dict(stopReason='end_turn')
                if bridge != 'Pi':
                    finish['usage']=dict(inputTokens=300,cachedReadTokens=44,outputTokens=6,totalTokens=350)
                emit(id=key, result=finish)
                continue
            if prompt.startswith('test-workspace '):
                chunk(workspace_command(prompt,params['prompt'][0]['text']))
                emit(id=key,result=dict(stopReason='end_turn'))
                continue
            if prompt=='tool-details':
                if harness in ('DeepSeek Harness','DSH Desktop'):
                    assert 'brief public progress update' in params['prompt'][0]['text']
                chunk('Checking files')
                update('agent_thought_chunk',content=dict(type='text',text='private-thought'))
                update('tool_call',toolCallId='a',title='read',rawInput=dict(file_path='demo.txt'),status='in_progress')
                update('tool_call',toolCallId='b',title='bash',rawInput=dict(command='printf marker'),status='in_progress')
                time.sleep(.3)
                update('tool_call_update',toolCallId='b',status='completed',
                       content=[dict(type='content',content=dict(type='text',text='result-1\nresult-2'))])
                update('tool_call_update',toolCallId='a',status='failed',rawOutput=dict(error='missing file'))
                chunk('File checked')
                emit(id=key,result=dict(stopReason='end_turn'))
                continue
            if prompt=='compact-test':
                assert params['sessionId']==sid
                update('compaction_summary_chunk',compactionId='s1',content=dict(type='text',text='private compact summary'))
                update('compaction_update',compactionId='s2',status='in_progress')
                update('compaction_update',compactionId='s1',status='completed')
                time.sleep(.5)
                update('compaction_update',compactionId='s2',status='cancelled')
                update('compaction_summary_chunk',compactionId='s1',content=dict(type='text',text='late'))
                chunk('resumed')
                emit(id=key,result=dict(stopReason='end_turn'))
                continue
            if prompt.startswith('ask-'):
                assert forms==dict(form={})
                pending=key
                if prompt=='ask-fixed':
                    assert agy
                    emit(id='fixed',method='session/request_permission',params=dict(sessionId=sid,
                         toolCall=dict(toolCallId='interaction_42',title='Choose target'),
                         options=[dict(optionId='item2',name='macOS',kind='allow_once')]))
                    continue
                values = [dict(title=s,const=s) for s in ['One','Two','Three']]
                fields = dict(q0=dict(type='string',oneOf=values,title='Pick one'),
                              q1=dict(type='array',items=dict(anyOf=values),minItems=1,maxItems=2),
                              q2=dict(type='boolean'),q3=dict(type='integer',minimum=2,maximum=4),
                              q4=dict(type='string',minLength=2),q5=dict(type='string',enum=['a','b']))
                emit(id='form',method='elicitation/create',params=dict(mode='form',sessionId=sid,
                     message='Answer questions',requestedSchema=dict(type='object',properties=fields,required=list(fields)[:5])))
                continue
            if prompt in ('full', 'revert'):
                if agy:
                    assert launch_full == (prompt == 'full')
                elif modern:
                    assert os.getenv('DSH_PERMISSION_MODE') == ('danger-full-access' if prompt == 'full' else None)
                else:
                    assert selected['mode'] == ('yolo' if prompt == 'full' else 'plan')
                chunk('verified ' + prompt)
                result = dict(stopReason='end_turn')
                if agy:
                    update('usage_update', used=60, size=1048576,
                           _meta=dict(antigravity=dict(turnUsage=dict(inputTokens=40, outputTokens=10,
                                cachedReadTokens=20, cachedWriteTokens=0, thoughtTokens=2, totalTokens=70))))
                    result['usage'] = dict(inputTokens=100, outputTokens=20,
                                           cachedReadTokens=40, cachedWriteTokens=0,
                                           thoughtTokens=5, totalTokens=160)
                emit(id=key, result=result)
                continue
            if prompt=='transfer':
                prior = params['prompt'][0]['text']
                assert 'edited shared text' in prior and 'branch-marker' not in prior
                assert os.getenv('DSH_PERMISSION_MODE')=='danger-full-access'
                chunk('handoff received')
                emit(id=key, result=dict(stopReason='end_turn'))
                continue
            if agy:
                assert selected['thought_level'] == 'high' and selected['mode'] == 'plan'
                assert '/memory/' in params['prompt'][0]['text']
            else:
                assert selected['reasoning_effort'] == 'high' if modern else selected['mode'] == 'plan'
            if prompt == 'steer-hold':
                pending = key
                chunk('before')
                continue
            if prompt == '追加':
                assert not (home/'native-steering').exists()
                assert 'Continue in this session' in params['prompt'][0]['text']
                chunk('after ' + prompt)
                emit(id=key, result=dict(stopReason='end_turn'))
                continue
            if prompt.startswith('check memory branch'):
                prior = params['prompt'][0]['text']
                if prompt.endswith('once'):
                    assert prior.count('Earlier conversation in this branch') == 1
                    assert '权限已拒绝' in prior and 'inspect' in prior and 'verified full' not in prior
                else:
                    assert 'Earlier conversation in this branch' not in prior
                chunk('from branch')
                result = dict(stopReason='end_turn')
            elif prompt.startswith('check memory'):
                chunk('checked')
                result = dict(stopReason='end_turn')
            elif prompt == 'resume':
                assert resumed
                chunk('resumed')
                result = dict(stopReason='end_turn')
            else:
                pending = key
                update('tool_call', title='inspect', toolCallId='tool', rawInput=dict(path='file.txt'))
                emit(id='access', method='session/request_permission', params=dict(
                    sessionId=sid, toolCall=dict(toolCallId='tool'),
                    options=[dict(optionId='reject', name='Reject', kind='reject_once')]))
                continue
        elif method == '_session/steering':
            assert (home/'native-steering').exists() and params['sessionId']==sid
            assert params['_meta']['steering']['idleBehavior']=='promptRequired'
            emit(id=key, result=dict(outcome='injected'))
            check_memory_policy(params['prompt'][0]['text'], harness)
            chunk('after ' + check_prompt(params['prompt'],vision))
            emit(id=pending,result=dict(stopReason='end_turn'))
            continue
        elif method == 'session/cancel':
            assert key is None and params['sessionId'] == sid
            if agy:
                emit(id=pending,error=dict(code=-32800, message='Request cancelled'))
            else:
                emit(id=pending, result=dict(stopReason='cancelled'))
            continue
        elif key in ('form','fixed'):
            if key=='fixed':
                assert request['result']==dict(outcome=dict(outcome='selected',optionId='item2'))
            elif prompt=='ask-cancel':
                assert request['result']==dict(action='cancel')
            else:
                assert request['result']==dict(action='accept',content=dict(q0='Two',q1=['One','Three'],q2=False,q3=3,q4='语言'))
            chunk('answered')
            key,result = pending,dict(stopReason='end_turn')
        elif key == 'access':
            outcome = request['result']['outcome']
            if outcome['outcome'] == 'cancelled':
                continue
            assert outcome == dict(outcome='selected', optionId='reject')
            update('usage_update', used=42, size=4096)
            chunk('权限')
            chunk('已拒绝')
            key, result = pending, dict(stopReason='end_turn')
        else:
            raise AssertionError(method)
        emit(id=key, result=result)


def check_bundled_agy(client, root):
    standalone = root / 'agy'
    hidden = standalone.rename(root / 'agy.hidden')
    apps = root / 'Applications'
    launcher = apps / 'Antigravity.app/Contents/Resources/app/bin/antigravity'
    launcher.parent.mkdir(parents=True)
    launcher.write_text('#!/bin/sh\nexit 1\n')
    launcher.chmod(0o700)

    def count():
        return sum(p['id'] == 'antigravity' for p in client.call('stats')['providers'])

    # Don't attempt a login with a real system-wide CLI on a developer's Mac.
    if count():
        hidden.rename(standalone)
        return
    # Real desktop packages can have these names without shipping a CLI.
    helper = apps / 'Antigravity.app/Contents/Resources/bin/agy-desktop-helper'
    helper.parent.mkdir(parents=True)
    os.link(launcher, helper)
    (apps / 'Antigravity IDE.app/Contents/Resources/app/extensions/agy').mkdir(parents=True)
    standalone.symlink_to(launcher)
    assert count() == 0  # Old IDEs linked the editor launcher to agy on PATH.
    for bundle in (root / '.gemini/bin/agy',
                   apps / 'Antigravity.app/Contents/Resources/bin/agy',
                   apps / 'Antigravity IDE.app/Contents/Resources/app/extensions/antigravity/bin/agy',
                   apps / 'Gemini.app/Contents/Helpers/agy'):
        bundle.parent.mkdir(parents=True, exist_ok=True)
        bundle.mkdir()
        assert count() == 0
        bundle.rmdir()
        hidden.rename(bundle)
        bundle.chmod(0o600)
        assert count() == 0
        bundle.chmod(0o700)
        assert count() == 1
        client.call('antigravityLogin')
        assert client.event('antigravityLogin')['success']
        bundle.rename(hidden)
        assert count() == 0
    standalone.unlink()
    hidden.rename(standalone)
    bundle.write_text('#!/bin/sh\nexit 1\n')
    bundle.chmod(0o700)
    assert count() == 1
    client.call('antigravityLogin')
    # A bundled CLI takes priority over the working standalone CLI.
    assert not client.event('antigravityLogin')['success']
    bundle.unlink()
    assert count() == 1
    client.call('antigravityLogin')
    assert client.event('antigravityLogin')['success']  # Standalone CLI is the fallback.


def desktop_dsh(root):
    cli = root / 'Applications/DeepSeek Harness.app/Contents/Resources/runtime/cli/bin/dsh'
    cli.parent.mkdir(parents=True, exist_ok=True)
    # A competing global executable must never win against the desktop bundle.
    global_cli = root / 'dsh'
    global_cli.write_text('#!/bin/sh\nexit 42\n')
    global_cli.chmod(0o700)
    return cli


def install_bridges(root):
    command = shlex.join([sys.executable, str(Path(__file__).resolve()), '--acp-fake'])
    for name, harness in [('opencode','OpenCode'), ('claude-agent-acp','Claude Code'), ('pi-acp','Pi')]:
        cli = root / name
        cli.write_text('#!/bin/sh\nexport TEST_ACP_BRIDGE=' + shlex.quote(harness) + '\nexec ' + command + ' "$@"\n')
        cli.chmod(0o700)
    (root / 'pi').write_text('#!/bin/sh\nexit 42\n')
    (root / 'pi').chmod(0o700)


def install_acp(root):
    command = shlex.join([sys.executable, str(Path(__file__).resolve()), '--acp-fake'])
    for name in ('dsh', 'qodercli', 'agy'):
        cli = desktop_dsh(root) if name == 'dsh' else root / name
        run = command.replace('--acp-fake', '--agy-fake') if name == 'agy' else command
        cli.write_text('#!/bin/sh\nexec ' + run + ' "$@"\n')
        cli.chmod(0o700)

    desktop = root / 'Applications/DSH Desktop.app/Contents/Resources/runtime/cli/bin/dsh'
    desktop.parent.mkdir(parents=True, exist_ok=True)
    desktop.write_text('#!/bin/sh\nexport TEST_DESKTOP=1\nexec ' + command + ' "$@"\n')
    desktop.chmod(0o700)


def check_dsh_discovery(binary):
    # Hide the machine's installations so fallback checks can never launch
    # the user's own agent. All three executables here are local test doubles.
    import struct
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp).resolve()
        wrapper = root / 'helper'
        policy = ('(version 1)(allow default)(deny file-read* (subpath "/Applications/DeepSeek Harness.app") '
                  '(subpath "/Applications/DSH Desktop.app") (literal "/opt/homebrew/bin/dsh") '
                  '(literal "/usr/local/bin/dsh"))')
        wrapper.write_text('#!/bin/sh\nexec ' + shlex.join(['/usr/bin/sandbox-exec', '-p', policy,
                                                           str(Path(binary).resolve())]) + ' "$@"\n')
        wrapper.chmod(0o700)
        primary = desktop_dsh(root)
        fallback = root / 'dsh'
        bundle = root / 'Applications/DSH Desktop.app/Contents'
        helper = bundle / 'Frameworks/DSH Desktop Helper.app/Contents/MacOS/DSH Desktop Helper'
        resources = bundle / 'Resources'
        archive = resources / 'app.asar'
        script = 'node_modules/@deepseek-ai/dsh/lib/bin.js'
        entry = resources / 'host' / script
        entry.parent.mkdir(parents=True)
        marker = root / 'launched'

        def fake(exe, label):
            exe.parent.mkdir(parents=True, exist_ok=True)
            command = [sys.executable, str(Path(__file__).resolve()), '--acp-fake']
            exe.write_text('#!/bin/sh\necho "' + label + '|$ELECTRON_RUN_AS_NODE|$*" > "$HOME/launched"\n' +
                           ('shift\n' if exe == helper else '') + 'exec ' + shlex.join(command) + ' "$@"\n')
            exe.chmod(0o700)

        def check(expected, provider='dsh'):
            marker.unlink(missing_ok=True)
            with Service(wrapper, root) as client:
                providers = client.call('state')['providers']
                assert any(p['id']==provider for p in providers) == bool(expected)
                if expected:
                    cwd = client.call('addDirectory', path=str(root))['path']
                    sid = client.call('create',provider=provider,cwd=cwd,model='large',effort='high')['id']
                    client.call('send',id=sid,text='check memory')
                    assert client.event('done')['status']=='idle'
                    actual=marker.read_text().strip().replace('/private/var/', '/var/')
                    actual, _, overlay=actual.partition(' --patch ')
                    assert overlay and not Path(overlay).exists()
                    assert actual == expected.replace('/private/var/', '/var/')

        fake(primary,'primary')
        fake(fallback,'global')
        fake(helper,'electron')
        entry.write_text('// offline fixture')
        check('primary||acp')
        check(f'electron|1|{entry} acp', 'dsh-desktop')
        primary.unlink()
        check('global||acp')
        entry.unlink()
        item = dict(size=1, offset='0')
        for key in reversed(script.split('/')):
            item = dict(files={key:item})
        index = json.dumps(item).encode()
        padded = index + bytes(-len(index)%4)
        valid_archive = struct.pack('<4I',4,len(padded)+8,len(padded)+4,len(index)) + padded + b'x'
        archive.write_bytes(valid_archive)
        check(f'electron|1|{archive}/{script} acp', 'dsh-desktop')
        archive.write_bytes(b'not an ASAR')
        check(None, 'dsh-desktop')
        check('global||acp')
        fallback.unlink()
        check(None)
        # Keep this same service alive across install, removal and replacement.
        with Service(wrapper, root) as client:
            def scan(*expected):
                result = client.call('stats',refresh=True)
                assert result['rescanned'] is True
                for state in (result, client.call('state')):
                    assert {p['id'] for p in state['providers'] if p['id'].startswith('dsh')} == set(expected)
            scan()
            archive.write_bytes(valid_archive)
            scan('dsh-desktop')
            fake(primary,'primary')
            scan('dsh','dsh-desktop')
            archive.unlink()
            scan('dsh')
            primary.unlink()
            scan()
            desktop_cli = resources / 'runtime/cli/bin/dsh'
            fake(desktop_cli,'desktop')
            fallback.symlink_to(desktop_cli)
            scan('dsh-desktop')
            fallback.unlink()
            fake(fallback,'global')
            scan('dsh','dsh-desktop')
            desktop_cli.unlink()
            scan('dsh')
        print('Hot rescan detects DSH Desktop installation, replacement, removal and separate DSH CLI')


def check_antigravity_login(binary, root, path):
    # Older CLIs can authenticate and chat without the usage subcommand.
    def provider(client):
        return next(p for p in client.call('stats')['providers'] if p['id']=='antigravity')

    (root/'no-usage').touch()
    try:
        with Service(binary, root) as client:
            assert 'signedIn' not in provider(client)
            chat = client.call('create', provider='antigravity', model='large', cwd=path)['id']
            client.call('send', id=chat, text='full')
            assert client.event('done')['status']=='idle'
            assert provider(client).get('signedIn') is True, 'successful Antigravity turn still requests sign-in'

            (root/'expired').touch()
            client.call('send', id=chat, text='full')
            assert client.event('done')['status']=='error'
            assert provider(client)['signedIn'] is False, 'authentication required must restore sign-in'
            (root/'expired').unlink()
            client.call('antigravityLogin')
            assert client.event('antigravityLogin')['success']
            assert provider(client)['signedIn'] is True
            client.call('delete',id=chat)
        with Service(binary, root) as client:
            assert 'signedIn' not in provider(client)  # No saved credential or login flag.
            client.call('stats', refresh=True, automatic=True)
            for _ in range(100):
                agy = provider(client)
                if not agy['checkingLogin']:
                    break
                time.sleep(.05)
            assert agy['signedIn'] and not agy['checkingLogin'] and not agy.get('quotas')
    finally:
        (root/'no-usage').unlink()
        (root/'expired').unlink(missing_ok=True)


def check_acp(binary, root, path):
    with Service(binary, root) as client:
        check_bundled_agy(client, root)
        for fail in (False, True):
            if fail:
                (root / 'fail').touch()
            client.call('antigravityLogin')
            client.call('antigravityLogin', error='AI_BUSY')
            assert next(p for p in client.call('stats')['providers'] if p['id'] == 'antigravity')['signingIn']
            assert client.event('antigravityLogin') == dict(type='antigravityLogin', success=not fail)
            client.call('qoderLogin')
            client.call('qoderLogin', error='AI_BUSY')
            assert next(p for p in client.call('stats')['providers'] if p['id'] == 'qoder')['signingIn']
            assert client.event('qoderLogin') == dict(type='qoderLogin', success=not fail)
            assert client.call('state')['sessions'] == []
    for provider in ('dsh', 'dsh-desktop', 'qoder', 'antigravity'):
        settings = dict(effort='high') if provider in ('dsh','dsh-desktop') else dict(mode='plan')
        if provider == 'antigravity':
            settings['effort'] = 'high'
        with Service(binary, root) as client:
            call = client.call
            auto = call('create', provider=provider, cwd=path, model='large', effort=settings.get('effort',''))
            assert auto['mode']=='full-access'
            baseline = call('tokenUsage', range='today', harness='antigravity') if provider == 'antigravity' else None
            call('send',id=auto['id'],text='full')
            assert client.event('done')['status']=='idle',call('history',id=auto['id'])['messages'][-1]
            assert call('history',id=auto['id'])['messages'][-1]['text']=='verified full'
            if provider == 'qoder':
                assert next(p for p in call('stats')['providers'] if p['id']=='qoder')['signedIn']
            elif provider == 'antigravity':
                for _ in range(80):
                    agy = next(p for p in call('stats')['providers'] if p['id']=='antigravity')
                    if agy.get('quotas'):
                        break
                    time.sleep(.05)
                assert agy['quotas'][0]['remaining'] == 37.5
                usage = call('tokenUsage', range='today', harness='antigravity')
                assert usage['unsupported'] == ['qoder', 'pi']
                assert [row['id'] for row in usage['harnesses']] == ['codex', 'dsh', 'dsh-desktop', 'antigravity', 'opencode', 'claude']
                assert usage['harnesses'][3]['id'] == 'antigravity'
                for field, delta in [('input',140),('cached',40),('output',20),('total',160),
                                     ('turns',1),('sessions',1),('calls',1)]:
                    assert usage['summary'][field] - baseline['summary'][field] == delta, field
                assert usage['harnesses'][3]['total'] - baseline['harnesses'][3]['total'] == 160
                assert usage['harnesses'][3]['turns'] - baseline['harnesses'][3]['turns'] == 1
                assert usage['harnesses'][3]['calls'] - baseline['harnesses'][3]['calls'] == 1
                row = next(row for row in usage['conversations'] if row['id'] == auto['id'])
                assert row['harness'] == 'antigravity' and row['turns'] == 1 and row['total'] == 160
                assert row['input'] == 140 and row['cached'] == 40 and row['output'] == 20
                assert row['model']
                model = next(item for item in usage['models']
                             if item['harness'] == 'antigravity' and item['model'] == row['model'])
                prior_model = next((item for item in baseline['models']
                                    if item['harness'] == 'antigravity' and item['model'] == row['model']), None)
                assert model['total'] - (prior_model['total'] if prior_model else 0) == 160
                assert model['turns'] - (prior_model['turns'] if prior_model else 0) == 1
                series = usage['harnessSeries']['antigravity']
                prior_series = baseline['harnessSeries']['antigravity']
                assert sum(item['total'] for item in series) - sum(item['total'] for item in prior_series) == 160
            # The same Full Access must reach ACP when delegated through a saved role.
            role=call('agentSave',name='Helper',description='',prompt='',provider=provider,enabled=True,model='large')['id']
            job=call('agentRun',id=auto['id'],agents=[role],query='full')['ids'][0]
            assert client.event('done')['status']=='idle',call('history',id=job)['messages'][-1]
            assert call('history',id=job)['messages'][-1]['text']=='verified full'
            call('agentDelete',id=role)
            client.events.clear()
            call('send',id=auto['id'],text='tool-details')
            assert client.event('done')['status']=='idle'
            streamed = [e['message']['tool'] for e in client.events
                        if e['type']=='message' and e['message']['role']=='tool']
            before, *tools, after = call('history',id=auto['id'])['messages'][-6:]
            assert before['text']=='Checking files' and after['text']=='File checked'
            assert 'private-thought' not in str(tools) and [m['tool'] for m in tools]==streamed
            read, shell, result, failed = streamed
            assert read['callId']==failed['callId']!=shell['callId']==result['callId']
            assert read['status']==shell['status']=='running' and 'output' not in shell['detail']
            assert failed['detail']['filePath']=='demo.txt' and failed['error']=='missing file'
            assert failed['status']=='failed' and result['status']=='completed'
            assert result['detail']==dict(type='shell',command='printf marker',output='result-1\nresult-2')
            call('delete',id=auto['id'])
            if provider == 'antigravity':
                retained = call('tokenUsage', range='today', harness='antigravity')
                assert any(row['id'] == auto['id'] for row in retained['conversations']), retained
            settings.setdefault('mode','')
            sid = call('create', provider=provider, cwd=path, model='large', **settings)['id']
            assert call('history',id=sid)['session']['mode']==settings['mode']
            call('send', id=sid, text='ask')
            request = client.event('permission')['permission']
            assert 'file.txt' in request['text']
            call('approve', id=sid, requestId=request['id'], optionId='reject')
            assert client.event('done')['status'] == 'idle'
            page = call('history', id=sid)
            assert page['session']['used'] == 42 and page['session']['size'] == 4096
            assert page['messages'][-1]['text'] == '权限已拒绝'
            assert page['messages'][-2]['tool']['status']=='canceled'
            boundary = page['messages'][-1]['seq']
            assert 'large' in page['provider']['models'] and page['provider']['memory'] > 0
            if provider == 'antigravity':
                assert page['provider']['modelLabels']['large'] == 'Gemini demo'
                assert page['provider']['efforts'] == ['low', 'high']
            for mode, text in [('full-access', 'full'), (settings.get('mode', ''), 'revert')]:
                call('send', id=sid, mode=mode, text=text)
                assert client.event('done')['status'] == 'idle'
                assert call('history', id=sid)['messages'][-1]['text'] == 'verified ' + text
            fork = call('fork',id=sid,seq=boundary,title='ACP branch')['id']
            for prompt in ('once','again'):
                call('send',id=fork,text='check memory branch '+prompt)
                assert client.event('done')['status']=='idle', call('history',id=fork)['messages'][-1]
                assert call('history',id=fork)['messages'][-1]['text']=='from branch'
            call('delete',id=fork)
            call('send', id=sid, text='cancel')
            client.event('permission')
            call('cancel', id=sid)
            assert client.event('done')['status'] == 'interrupted'
        with Service(binary, root) as client:
            assert client.call('history', id=sid)['session']['unread'] == 0
            cached = client.call('history', id=sid)['provider']
            assert 'large' in cached['models'] and cached['memory'] == 0
            assert 'high' in cached['efforts'] if provider in ('dsh','dsh-desktop') else 'plan' in cached['modes']
            client.call('send', id=sid, text='resume')
            assert client.event('done')['status'] == 'idle'
            page = client.call('history', id=sid)
            assert page['messages'][-1]['text'] == 'resumed'
            assert not any('replay' in row['text'] for row in page['messages'])
            if provider == 'antigravity':
                agy = root / 'agy'
                hidden = agy.rename(root / 'agy.hidden')
                try:
                    visible = client.call('state')['providers']
                    assert all(p['available'] for p in visible)
                    # A system installation may still satisfy discovery.
                    if not any(p['id'] == provider for p in visible):
                        assert not any(p['id'] == provider for p in client.call('stats')['providers'])
                        client.call('create', provider=provider, cwd=path, error='AI_PROVIDER_UNAVAILABLE')
                        history = client.call('history', id=sid)
                        assert history['session']['provider'] == provider and 'provider' not in history
                        assert history['messages'][-1]['text'] == 'resumed'
                finally:
                    hidden.rename(agy)
                assert any(p['id'] == provider for p in client.call('stats')['providers'])
            client.call('delete', id=sid)


def check_memory(binary, root, path):
    memory = root / 'data' / 'Agents.md'
    assert memory.stat().st_mode & 0o777 == 0o600 and memory.read_text() == ''
    with Service(binary, root) as client:
        call = client.call
        assert Path(call('memoryFile')['path']).samefile(memory)
        ids = [call('create', provider=p, cwd=path, **settings)['id'] for p, settings in (
            ('codex', {}), ('dsh', dict(model='large', effort='high')), ('dsh-desktop', dict(model='large', effort='high')),
            ('qoder', dict(model='large', mode='plan')),
            ('antigravity', dict(model='large', effort='high', mode='plan')))]

        def verify(sid, text='check memory', **options):
            call('send', id=sid, text=text, **options)
            assert client.event('done')['status'] == 'idle'
            messages = call('history', id=sid)['messages']
            assert [m['text'] for m in messages if m['role'] == 'user'][-1] == text
            assert not any('private-marker' in m['text'] for m in messages)

        memory.write_text('第一行 private-marker')
        for sid in ids:
            verify(sid)
        # Simulate direct edits made between turns without invoking memorySave.
        short, detail = '短' * 59, '长' * 60
        (memory.parent / 'memory' / 'writing.md').write_text(detail)
        memory.write_text(memory.read_text() + f'\n{short}\n撰写周报时参考 [写作](memory/writing.md)\n')
        assert call('memoryTree')['linked'] == ['writing.md']
        assert call('readMemory', key='memory/writing.md')['text'] == detail
        for sid in ids:
            verify(sid)
            verify(sid, 'check memory @memory/writing.md')
        # Keep the following manual-proposal tests independent of direct edits.
        (memory.parent / 'memory' / 'writing.md').unlink()
        memory.write_text('第一行 private-marker')
        assert call('memorySave', kind='memory', text='第二行')['saved']
        assert not call('memorySave', kind='memory', text='第二行')['saved']
        assert memory.read_text() == '第一行 private-marker\n第二行\n'
        for sid in ids:
            verify(sid)
        link = '[导览](memory/example.md)'
        assert call('memorySave', kind='note', text=link+'\nnote-marker')['saved']
        assert call('memoryTree')['children'] == ['example.md']
        assert call('readMemory', key='memory/example.md')['text'] == 'note-marker\n'
        for sid in ids:
            verify(sid)
            verify(sid, 'check memory @memory/example.md')
            verify(sid, 'check memory attached @memory/example.md', typed='check memory')
        call('memorySave', kind='memory', text='[Other](memory/example.md)')
        call('memorySave', kind='forget', text=link)
        assert call('memoryTree')['linked'] == ['example.md']
        call('memorySave', kind='note', text='[Invalid](memory/../escape.md)\nx', error='AI_INVALID_REQUEST')
        call('readMemory', key='memory/../Agents.md', error='AI_INVALID_REQUEST')
        bad = memory.parent / 'memory' / 'unsafe.md'
        bad.symlink_to(memory)
        call('readMemory', key='memory/unsafe.md', error='AI_MEMORY_ERROR')
        assert 'unsafe.md' not in call('memoryTree')['children']
        memory.unlink()
        verify(ids[0])
        assert call('memoryTree')['children'] == ['example.md']
        memory.unlink()
        outside = root / 'outside'
        outside.write_text('do not change')
        memory.symlink_to(outside)
        call('send', id=ids[0], text='blocked', error='AI_MEMORY_ERROR')
        call('memorySave', kind='memory', text='blocked', error='AI_MEMORY_ERROR')
        assert outside.read_text() == 'do not change'
        memory.unlink()
        for invalid in (b'\xff', b'x' * 65537):
            memory.write_bytes(invalid)
            call('send', id=ids[0], text='blocked', error='AI_MEMORY_ERROR')
        memory.write_bytes(b'x' * 65536)
        call('memorySave', kind='memory', text='blocked', error='AI_MEMORY_ERROR')
        assert memory.stat().st_size == 65536
        assert not call('state', query='blocked')['sessions']
        memory.write_text('')
        for sid in ids:
            call('delete', id=sid)


def check_desktop_models(binary, root, path):
    desktop = root / '.dsh/profiles/desktop/cordis.patch.yml'
    desktop.parent.mkdir(parents=True)
    desktop.write_text("""- id: agent-default-model
  config:
    provider: demo
    model: demo-flash
    reasoningEffort: high
- id: llm-pi-ai
  config:
    providers:
      demo:
        displayName: Test
        apiKeyEnv: DEMO_KEY
        apiKey: excluded
        api: anthropic-messages
        baseURL: https://example.invalid/v1
        models:
          - id: demo-flash
            name: Flash
            contextWindow: 4096
            input:
              - text
            reasoningEfforts:
              high: high
- id: permission
  config:
    general: ignored
""")
    dataelem = root / 'Library/Application Support/dsh-desktop/harness/profiles/desktop/cordis.patch.yml'
    dataelem.parent.mkdir(parents=True)
    dataelem.write_text(desktop.read_text().replace('demo','second').replace('Test','Separate'))
    with Service(binary, root) as client:
        catalog = {x['id']: x for x in client.call('state')['providers']}
        info, other = catalog['dsh'], catalog['dsh-desktop']
        assert info['modelLabels'][info['preferredModel']] == 'Test · Flash'
        assert other['modelLabels'][other['preferredModel']] == 'Separate · Flash'
        assert other['windowModels']==['["second","second-flash"]']
        assert 'excluded' not in str(catalog)
        assert info['preferredModel'] not in other['models'] and other['preferredModel'] not in info['models']
        sid = client.call('create', provider='dsh', cwd=path)['id']
        client.call('send', id=sid, text='ask')
        permission = client.event('permission')['permission']
        assert not list(root.glob('lt-dsh-*.yml'))
        client.call('approve', id=sid, requestId=permission['id'], optionId='reject')
        assert client.event('done')['status'] == 'idle'
        client.call('delete', id=sid)
    dataelem.unlink()
    acp = root / '.dsh/profiles/acp/cordis.patch.yml'
    acp.parent.mkdir(parents=True)
    acp.write_text('- id: agent-default-model\n')
    with Service(binary, root) as client:
        info = next(x for x in client.call('state')['providers'] if x['id'] == 'dsh')
        assert 'preferredModel' not in info and info['models'].count('["demo","demo-flash"]') == 1
        client.call('stats', refresh=True)
        for _ in range(100):
            info = next(x for x in client.call('stats')['providers'] if x['id'] == 'dsh')
            if not info.get('discovering'):
                break
            time.sleep(.05)
        assert info['models'] == ['small','["demo","demo-flash"]']
        assert info['modelLabels'][info['models'][1]] == 'Test · Flash'


class Service:
    def __init__(self, binary, root, folder='data'):
        home = str(root)
        env = dict(HOME=home, DSH_HOME=str(root / ".dsh"), TMPDIR=home, CFFIXED_USER_HOME=home, PATH=f'{root}:/usr/bin:/bin')
        # Exercise the URL spelling returned by Foundation even when Python resolved /private/var.
        data = root / folder
        if str(data).startswith('/private/var/'):
            data = Path('/') / data.relative_to('/private')
        self.process = subprocess.Popen([binary, data], env=env, cwd=home,
                                        stdin=subprocess.PIPE, stdout=subprocess.PIPE)
        self.frames = queue.Queue()
        self.events = []
        self.number = 0

        def consume():
            for raw in self.process.stdout:
                self.frames.put(json.loads(raw))
            self.frames.put(None)

        threading.Thread(target=consume, daemon=True).start()

    def __enter__(self):
        return self

    def __exit__(self, *_):
        self.process.stdin.close()
        try:
            assert self.process.wait(timeout=5) == 0
        finally:
            if self.process.poll() is None:
                self.process.kill()
                self.process.wait()
            self.process.stdout.close()

    def read(self):
        frame = self.frames.get(timeout=10)
        assert frame is not None, 'helper exited unexpectedly'
        if 'event' in frame:
            self.events.append(frame['event'])
        return frame

    def event(self, kind):
        while True:
            for index, item in enumerate(self.events):
                if item['type'] == kind:
                    return self.events.pop(index)
            self.read()

    def call(self, action, error=None, **options):
        self.number += 1
        key = str(self.number)
        request = dict(request=key, action=action, options=options)
        self.process.stdin.write(json.dumps(request, ensure_ascii=False).encode() + b'\n')
        self.process.stdin.flush()
        while True:
            frame = self.read()
            if 'request' in frame:
                assert frame['request'] == key and frame.get('error') == error, str(frame)[:200]
                return frame.get('result')


def check_external_schedules(binary):
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        tasks = root / '.paseo/schedules'
        tasks.mkdir(parents=True)
        (tasks / 'weekly.json').write_text(json.dumps(dict(
            id='weekly', name='Weekly', status='active', prompt='Local task', updatedAt='revision',
            cadence=dict(type='every', everyMs=3600000), target=dict(type='agent', agentId='other'))))
        # Never contact an installed daemon, even when the test Mac has Paseo.
        cli = root / '.local/bin/paseo'
        cli.parent.mkdir(parents=True)
        cli.write_text('#!/bin/sh\nprintf "%s\\n" "$@" > "$HOME/args"\n')
        cli.chmod(0o700)
        with Service(binary, root) as client:
            client.call('hostList')
            client.call('externalSchedules', error='AI_HOST_UNSUPPORTED', op='list')
            def external(op, **kw):
                return client.call('externalSchedules', _host='local', op=op, **kw)
            ref = dict(source='paseo', scheduleId='weekly')
            assert external('inspect', **ref)['schedule']['prompt'] == 'Local task'
            external('pause', **ref, expectedUpdatedAt='stale', error='AI_SCHEDULE_CONFLICT')
            assert not (root / 'args').exists()
            external('update', **ref, expectedUpdatedAt='revision', name='--host=other', prompt='$(echo literal)')
            assert (root / 'args').read_text().splitlines() == [
                '--home', str(root / '.paseo'), 'schedule', 'update', 'weekly', '--json',
                '--name=--host=other', '--prompt=$(echo literal)']
            external('snapshot', text=json.dumps([dict(name='Example', status='active', rule='Weekly')]))
        with Service(binary, root) as client:
            client.call('hostList')
            result = client.call('externalSchedules', _host='local', op='list')
            assert not result['issues'] and {s['source'] for s in result['schedules']} == {'account', 'paseo'}
            assert all('prompt' not in s for s in result['schedules'])
            assert not client.call('schedule', op='list', _host='local')['schedules']


def check_branches(binary, root, path):
    with Service(binary, root, 'forks') as client:
        call = client.call
        folder = call('addDirectory',path=path)['path']
        default = root / 'Documents' / 'aihub'
        default_path = call('state')['defaultDirectory']
        assert Path(default_path).resolve() == default and not default.exists(), default_path
        default.parent.mkdir(exist_ok=True)
        default.write_text('preserve')
        call('create',provider='codex',error='AI_DEFAULT_DIRECTORY')
        assert default.read_text() == 'preserve'
        default.unlink()
        chat = call('create',provider='codex')['id']
        assert call('history',id=chat)['session']['mode']=='full-access'
        call('send',id=chat,text='full')
        assert client.event('done')['status']=='idle'
        assert default.is_dir() and call('history',id=chat)['session']['cwd'] == default_path
        assert call('addDirectory',path=str(default))['path'] == default_path
        assert call('state')['directories'].count(default_path) == 1
        call('delete',id=chat)
        group = call('group',name='Notes')['id']
        source = call('create',provider='codex',cwd=folder,groupId=group,title='Origin')['id']
        call('send', id=source, text='branch-marker',mode='full-access')
        first = client.event('done')['forkableSeq']
        detached=call('create',provider='codex',cwd=folder,title='Portable')['id']
        call('send',id=detached,text='approve')
        client.event('permission')
        call('cancel',id=detached)
        assert client.event('done')['status']=='interrupted'
        through=call('history',id=detached)['messages'][-1]['seq']
        call('send',id=detached,text='portable-recovery',recovery={'through':through,'context':'reviewed notes'})
        assert client.event('done')['status']=='idle'
        assert call('history',id=detached)['messages'][-1]['text']=='你好'
        call('delete',id=detached)
        full = call('fork',id=source,seq=first,title='Full')['id']
        assert call('history',id=full)['session']['mode']=='full-access'
        call('delete',id=full)
        call('stats',diagnose='missing',test=True,error='AI_PROVIDER_UNAVAILABLE')
        for name in ['codex','dsh','dsh-desktop','qoder','antigravity']:
            report=call('stats',diagnose=name)
            assert report['provider']['id']==name and report['path'].startswith(str(root))
            assert report['bundled']==(name in ['dsh','dsh-desktop'])
            assert 'DEMO_KEY' not in str(report) and 'password' not in str(report)
        call('fork',id=source,seq=first,title='Bad',provider='missing',handoff='test',error='AI_PROVIDER_UNAVAILABLE')
        call('fork',id=source,seq=first,title='Empty',provider='dsh',handoff=' ',error='AI_INVALID_REQUEST')
        other = call('fork',id=source,seq=first,title='Next',provider='dsh',model='large',effort='high',handoff='edited shared text')['id']
        hand = call('history',id=other)
        assert hand['session']['mode']=='full-access' and hand['session']['provider']=='dsh'
        assert hand['session']['cwd']==folder and hand['session']['groupId']==group
        assert [m['text'] for m in hand['messages']]==['edited shared text'] and 'branch-marker' not in str(hand)
        call('send',id=other,text='transfer')
        assert client.event('done')['status']=='idle',call('history',id=other)['messages'][-1]
        call('delete',id=other)
        call('send', id=source, text='branch-later',mode='workspace-write')
        later = client.event('done')['forkableSeq']
        call('update',id=source,draft='unsent',pinned=True,archived=True)
        call('fork',id=source,seq=first-1,title='User prompt',error='AI_INVALID_REQUEST')
        call('fork',id=source,seq=later+1,title='Unknown',error='AI_INVALID_REQUEST')
        call('send',id=source,text='queued')
        client.event('permission')
        call('fork',id=source,seq=later+2,title='Not finished',error='AI_INVALID_REQUEST')
        call('cancel',id=source)
        assert client.event('done')['status']=='interrupted'
        call('update',id=source,draft='unsent')
        before = call('history',id=source)
        result = call('fork',id=source,seq=first,title='Branch')
        branch = result['id']
        assert branch != source
        page = call('history',id=branch)
        s = page['session']
        assert s['mode']=='workspace-write' and not s['draft'] and not s['pinned'] and not s['archived'] and not s['team']
        assert s['groupId']==group and s['cwd']==folder and s['forkSource']==source and s['status']=='idle'
        assert s['model']=='configured' and s['effort']=='high' and s['provider']=='codex'
        assert [m['text'] for m in page['messages']] == ['branch-marker','你好']
        for original, copied in zip(before['messages'],page['messages']):
            assert copied['sentAt'] == original['sentAt'] and copied.get('elapsed') == original.get('elapsed')
        assert page['messages'][-1]['seq'] == s['forkSeq'] != first and 'thread-1' not in str(page)
        call('fork',id=branch,seq=first,title='Wrong chat',error='AI_INVALID_REQUEST')
        call('send',id=branch,text='branch-native')
        assert client.event('done')['status']=='idle'
        after = call('history',id=source)
        assert after['messages']==before['messages'] and after['session']==before['session']
        nested = call('fork',id=branch,seq=s['forkSeq'],title='Nested')['id']
        call('delete',id=source)
    with Service(binary, root, 'forks') as client:
        call = client.call
        assert 'forkSource' not in call('history',id=branch)['session']
        call('send',id=branch,text='branch-resume')
        assert client.event('done')['status']=='idle'
        call('delete',id=branch)
        marker = root / 'old-cli'
        marker.touch()
        try:
            call('send',id=nested,text='branch-fallback')
            assert client.event('done')['status']=='idle',call('history',id=nested)['messages'][-1]
            assert 'branch-later' not in str(call('history',id=nested))
        finally:
            marker.unlink()
    # Restore a pre-branch schema. Only the completed final answer can be a fork point.
    with Service(binary, root, 'legacy') as client:
        folder = client.call('addDirectory',path=path)['path']
        sid = client.call('create',provider='codex',cwd=folder,model='legacy-model',effort='low')['id']
    db = sqlite3.connect(root / 'legacy' / 'workspace.sqlite3')
    try:
        with db:
            db.executescript("""
                DROP INDEX byFork;
                ALTER TABLE messages DROP COLUMN reply;
                ALTER TABLE messages DROP COLUMN sentAt;
                ALTER TABLE messages DROP COLUMN elapsed;
                ALTER TABLE sessions DROP COLUMN forkSource;
                ALTER TABLE sessions DROP COLUMN forkSeq;
                UPDATE sessions SET status='error';
                """)
            db.executemany("INSERT INTO messages(sessionId,role,text) VALUES(?,?,?)", [
                (sid,role,role) for role in ('user','assistant','tool','assistant','user','assistant')])
    finally:
        db.close()
    with Service(binary, root, 'legacy') as client:
        rows = client.call('history',id=sid)['messages']
        assert all('sentAt' not in m and 'elapsed' not in m for m in rows)
        assert [n for n,m in enumerate(rows) if m.get('forkable')] == [3]
        child = client.call('fork',id=sid,seq=rows[3]['seq'],title='Legacy')['id']
        fork = client.call('history',id=child)
        assert fork['session']['model']=='legacy-model' and len(fork['messages'])==4
    print('Branch boundaries, settings, verified native fork, legacy history and portable fallback passed')


def check_catalog(client, root):
    for _ in range(3):
        client.call('stats', refresh=True, automatic=True)
    for _ in range(100):
        discovery = client.call('state')
        info = {p['id']: p for p in discovery['providers']}
        assert not discovery['sessions'] and 'never-expose' not in str(info)
        if (not any(p.get('discovering') for p in info.values())
                and info['antigravity'].get('quotas') and info['qoder'].get('signedIn')):
            break
        time.sleep(.05)
    assert info['codex']['quotas'][0]['remaining'] == 80 and info['codex']['models'] == ['small']
    assert info['qoder']['signedIn'] and info['qoder']['models'] == ['large']
    assert info['antigravity']['signedIn'] is True and not info['antigravity']['checkingLogin']
    assert info['antigravity']['modelLabels']['large'] == 'Gemini demo'
    assert info['dsh']['models'] == ['small', 'large']
    windows = info['antigravity']['quotas']
    assert [q['remaining'] for q in windows] == [37.5, 0, 100] and windows[0]['reset'] > 4000000000
    assert sorted((root/'catalog').read_text().splitlines()) == ['agy','dsh','dsh-desktop','qoder']
    assert not list(root.glob('lt-catalog-*'))


def qoder_tier():
    # Qoder can have a working built-in tier even if availableModels is empty.
    name = sys.argv[4] if sys.argv[3:4] == ['--model'] else 'auto'
    assert name in ('auto','ultimate')
    level = 'xhigh'
    sid = 'native-qoder'
    def config():
        items = [dict(id='model', category='model', currentValue=name, options=[])]
        if name == 'ultimate':
            items.append(dict(id='reasoning_effort', category='thought_level', currentValue=level,
                              options=[dict(value=v) for v in ('xhigh','high','low','max','medium')]))
        return dict(configOptions=items)
    for line in sys.stdin:
        r = json.loads(line)
        method, params = r['method'],r['params']
        if method=='initialize':
            result = dict(protocolVersion=1,agentInfo=dict(name='qoder-cli'),agentCapabilities=dict(sessionCapabilities=dict(resume={})))
        elif method in ('session/new','session/resume'):
            if method=='session/resume': assert params['sessionId']==sid
            result = dict(config(),sessionId=sid)
        elif method=='session/set_config_option':
            assert params['configId']=='reasoning_effort' and name=='ultimate'
            if params['value']!='max': level=params['value']  # exercise a rejected change
            result=config()
        elif method=='session/prompt':
            assert not Path.cwd().name.startswith('lt-catalog-')
            msg=name+' / '+(level if name!='auto' else 'default')
            update=dict(sessionUpdate='agent_message_chunk',content=dict(type='text',text=msg))
            print(json.dumps(dict(method='session/update',params=dict(sessionId=sid,update=update))),flush=True)
            result=dict(stopReason='end_turn')
        else: raise AssertionError(method)
        print(json.dumps(dict(id=r['id'],result=result)),flush=True)


def check_qoder_efforts(binary, root, path):
    marker = root/'qoder-tier'
    marker.touch()
    try:
        with Service(binary,root,'qoder-levels') as client:
            def catalog():
                for _ in range(125):
                    info=next(p for p in client.call('stats')['providers'] if p['id']=='qoder')
                    if not info.get('discovering'): return info
                    time.sleep(.04)
                raise AssertionError('Qoder probe timed out')
            call=client.call
            call('stats',refresh=True)
            info=catalog()
            assert info['models']==['auto','ultimate'] and info['modelEfforts']=={'auto':[]}
            call('stats',qoderModel='--unknown',error='AI_INVALID_REQUEST')
            call('stats',qoderModel='ultimate')
            levels=catalog()['modelEfforts']
            assert levels==dict(auto=[],ultimate=['low','medium','high','xhigh','max'])
            assert not call('state')['sessions']
            cwd=call('addDirectory',path=path)['path']
            sid=call('create',provider='qoder',cwd=cwd,mode='')['id']
            for model,effort,expected in [('auto','','default'),('ultimate','high','high'),
                                          ('ultimate','low','low'),('ultimate','','xhigh'),('auto','','default')]:
                call('send',id=sid,model=model,effort=effort,text='check')
                assert client.event('done')['status']=='idle',call('history',id=sid)
                assert call('history',id=sid)['messages'][-1]['text']==model+' / '+expected
            call('send',id=sid,model='ultimate',effort='max',text='reject mismatched acknowledgement')
            assert client.event('done')['status']=='error'
            assert 'did not apply' in call('history',id=sid)['messages'][-1]['text']
    finally:
        marker.unlink()


def check_questions(binary, root, path):
    with Service(binary, root, 'questions') as client:
        call = client.call
        cwd = call('addDirectory',path=path)['path']
        sid = call('create',provider='codex',cwd=cwd,mode='full-access')['id']

        def ask(prompt):
            call('send',id=sid,text=prompt)
            return client.event('permission')['permission']

        def respond(q,values=None,decision='accept',error=None):
            return call('answer',id=sid,requestId=q['id'],decision=decision,values=values,error=error)

        def done():
            assert client.event('done')['status']=='idle'
            page=call('history',id=sid)
            assert 'permission' not in page and 'private-xyz' not in json.dumps(page)

        valid=[['A',''],['','private-xyz']]
        q=ask('ask-chat')
        assert q['kind']=='question' and q['fields'][1]['secret'] and q['blocking']
        assert call('history',id=sid)['permission']==q
        assert call('state')['sessions'][0]['asking']
        call('send',id=sid,text='overlap',steer=True,error='AI_BUSY')
        call('approve',id=sid,requestId=q['id'],optionId='accept',error='AI_PERMISSION_EXPIRED')
        respond(q,[['bad',''],['','foo']],error='AI_INVALID_REQUEST')
        respond(q,valid)
        done()
        respond(q,valid,error='AI_PERMISSION_EXPIRED')
        q=ask('ask-mixed')
        assert not q['blocking']
        approval=client.event('permission')['permission']
        assert 'echo mixed' in approval['text']
        respond(q,valid,error='AI_PERMISSION_EXPIRED')
        call('approve',id=sid,requestId=approval['id'],optionId='decline')
        assert client.event('permission')['permission']==q
        assert call('history',id=sid)['session']['status']=='running'
        respond(q,valid)
        done()
        q=ask('ask-expire')
        done()
        respond(q,valid,error='AI_PERMISSION_EXPIRED')
        respond(ask('ask-skip'),decision='cancel')
        done()
        q=ask('ask-mcp')
        assert 'calendar' in q['source']
        respond(q,decision='decline')
        done()
        q=ask('ask-message')
        assert client.event('done')['permission']==q and q['message']
        call('update',id=sid,draft='not sent')
        respond(q,[['Blue','']])
        done()
        history=call('history',id=sid)
        assert history['session']['draft']=='not sent' and history['messages'][-2]['text']=='Color?\nBlue'
        for provider in ('qoder','antigravity','dsh','dsh-desktop'):
            sid = call('create',provider=provider,cwd=cwd,model='large',mode='full-access')['id']
            q=ask('ask-form')
            assert q['form'] and [a['id'] for a in q['fields']]==['q0','q1','q2','q3','q4','q5']
            values=[['Two'],['One','Three'],['false'],['3'],['语言'],[]]
            for i,bad in enumerate([['bad'],['One','One'],['other'],['8'],['x'],['c']]):
                respond(q,values[:i]+[bad]+values[i+1:],error='AI_INVALID_REQUEST')
            respond(q,values)
            done()
            respond(ask('ask-cancel'),decision='cancel')
            done()
            if provider=='antigravity':
                q=ask('ask-fixed')
                assert q['kind']=='question' and q['fields'][0]['options'][0]['label']=='macOS'
                respond(q,[['item2']])
                done()


def check_steering(binary, root, path):
    with Service(binary, root, 'steer') as client:
        call = client.call
        cwd = call('addDirectory', path=path)['path']
        sid = call('create', provider='codex',cwd=cwd)['id']
        (root/'slow-start').touch()
        call('send',id=sid,text='setup')
        call('send',id=sid,text='supplement',steer=True)
        done = client.event('done')
        assert done['status']=='idle'
        (root/'slow-start').unlink()
        rows = call('history',id=sid)['messages']
        assert [m['text'] for m in rows]==['setup','supplement','both received']
        assert rows[0]['sentAt'] <= rows[1]['sentAt'] <= rows[2]['sentAt']
        assert rows[2]['elapsed'] >= .3 and all('elapsed' not in m for m in rows[:2])
        assert done['timing'] == {key:rows[2][key] for key in ('seq','sentAt','elapsed')}
        client.events.clear()
        call('send',id=sid,text='steer-hold')
        assert client.event('message')['message']['text']=='steer-hold'
        assert client.event('message')['message']['text']=='before'
        call('send',id=sid,text='stop-while-steering',steer=True)
        call('cancel',id=sid)
        assert client.event('done')['status']=='interrupted'
        call('send',id=sid,text='new request',steer=True)
        assert client.event('done')['status']=='idle'
        assert call('history',id=sid)['messages'][-1]['text']=='你好'
        call('delete',id=sid)

    for provider in ('codex', 'dsh', 'dsh-desktop', 'qoder', 'antigravity', 'native', 'race'):
        if provider == 'native':
            (root/'native-steering').touch()
        with Service(binary, root, 'steer') as client:
            call = client.call
            harness = dict(native='dsh',race='codex').get(provider,provider)
            opts = {} if harness=='codex' else dict(model='large',mode='' if harness in ('dsh','dsh-desktop') else 'plan',
                                                     effort='' if harness=='qoder' else 'high')
            cwd = call('addDirectory', path=path)['path']
            sid = call('create', provider=harness, cwd=cwd, **opts)['id']
            (root/'with-image').touch()
            images = [dict(mimeType='image/png',data=PNG)]
            call('send', id=sid, text='bad', images=[dict(mimeType='image/png',data='bad')], error='AI_INVALID_REQUEST')
            call('send', id=sid, text='steer-hold', images=images)
            assert client.event('message')['message']['text']=='steer-hold'
            assert client.event('message')['message']['text']=='before'
            call('send', id=sid, text='ignored', error='AI_BUSY')
            call('send', id=sid, text='  ', steer=True, error='AI_INVALID_REQUEST')
            call('send', id=sid, text='x'*524289, steer=True, error='AI_LIMIT')
            if provider == 'codex':
                call('send', id=sid, text='first', steer=True)
            call('update',id=sid,draft='pending')
            text = 'race' if provider=='race' else '追加'
            call('send', id=sid, text=text, images=images, steer=True, mode='danger', model='wrong')
            done = client.event('done')
            history = call('history', id=sid)
            rows = history['messages']
            assert done['status']=='idle' and not history['session']['draft'], (provider,done,rows)
            assert history['session']['model']!='wrong' and PNG not in json.dumps(history)
            (root/'with-image').unlink()
            assert [m['text'] for m in rows]==['steer-hold','before'] + (['first'] if provider=='codex' else []) + [
                text,'你好' if provider=='race' else 'after 追加'], (provider, rows)
            assert rows[-1]['forkable'] and not rows[1].get('forkable') and len(call('state')['sessions'])==1
            assert not any(e['type']=='done' for e in client.events)
            call('delete',id=sid)
        if provider == 'native':
            (root/'native-steering').unlink()


def check_model_defaults(binary):
    with tempfile.TemporaryDirectory(prefix='lt-model-config-') as d:
        root = Path(d).resolve()
        install_acp(root)
        cli = root / 'codex'
        cli.write_text('#!/bin/sh\nexec ' + shlex.join([sys.executable, str(Path(__file__).resolve()), '--fake']) + ' "$@"\n')
        cli.chmod(0o700)
        (root/'model-controls').touch()
        items = dict(dsh=dict(hidden=True, model='large', byModel=dict(large=dict(effort='high',context='64k',compact=False))),
                     codex=dict(hidden=False,model='configured',byModel=dict(configured=dict(context=65536,compact=48000))))
        items = {'dsh-desktop':dict(items['dsh'],hidden=False), **items}
        def turn(client,sid):
            client.call('send',id=sid,text='revert')
            assert client.event('done')['status']=='idle',client.call('history',id=sid)['messages'][-1]
        with Service(binary,root) as client:
            call=client.call
            call('hostList')
            path=call('addDirectory',path=str(root))['path']
            call('stats',refresh=True)
            def dsh():
                for _ in range(120):
                    p=next(p for p in call('stats')['providers'] if p['id']=='dsh')
                    if not p.get('discovering'):
                        return p
                    time.sleep(.05)
                raise AssertionError('model controls timeout')
            assert dsh()['modelControls']['small']['compact']['boolean']
            assert not call('stats',controlProvider='dsh',controlModel='large')['deferred']
            assert dsh()['modelControls']['large']['context']['options'][1]['value']=='64k'
            saved=call('harnessSettings',_host='local',revision=0,items=items)
            assert saved['items']==items
            call('harnessSettings',_host='local',revision=0,items={},error='AI_DEFAULTS_CHANGED')
            call('harnessSettings',_host='other',revision=0,items={},error='AI_HOST_CHANGED')
            ids=[]
            for provider,p in items.items():
                chat=call('create',_host='local',cwd=path,provider=provider,model=p['model'],effort='high',mode='read-only' if provider=='codex' else '')
                ids.append(chat['id'])
                turn(client,chat['id'])
                sid=chat['id']
                call('send',id=sid,text='compact-test')
                assert client.event('compaction')==dict(type='compaction',active=True,id=sid)
                page=call('history',id=sid)
                assert page.get('compacting') and 'private compact summary' not in str(page)
                assert client.event('compaction')==dict(type='compaction',active=False,id=sid)
                assert client.event('done')['status']=='idle'
                assert not any(event['type']=='compaction' for event in client.events)
                page=call('history',id=sid)
                assert not page.get('compacting') and len(page['messages'])==4
                assert 'private compact summary' not in str(page)
        with Service(binary,root) as client:
            client.call('hostList')
            assert client.call('state',_host='local')['harnessSettings']==saved
            client.call('harnessSettings',_host='local',revision=1,items={})
            for sid in ids:
                turn(client,sid)  # resumed chats keep their original model settings
            for reason,status in [('stop','interrupted'),('error','error')]:
                client.call('send',id=sid,text='compact-'+reason)
                assert client.event('compaction')['active']
                if reason=='stop':
                    client.call('cancel',id=sid)
                assert not client.event('compaction')['active']
                assert client.event('done')['status']==status
                assert not client.call('history',id=sid).get('compacting')
        print('Model defaults, ACP select and boolean, Codex thread overrides and restart passed')


def check_startup_defaults(binary):
    with tempfile.TemporaryDirectory(prefix='lt-startup-options-') as d:
        root = Path(d).resolve()
        install_acp(root)
        (root/'capture-settings').touch()
        items = {}
        model = '["deepseek-official","deepseek-flash"]'
        for provider, name, options in (
                ('dsh', model, dict(autoCompact=True, compactPercent=77, windowTokens=400000)),
                ('dsh-desktop', model, dict(autoCompact=False,windowTokens=128000)),
                ('qoder', 'large', dict(windowTokens=400000)),
                ('antigravity', 'large', dict(compactAt='0.5M'))):
            items[provider] = dict(model=name, hidden=False, byModel={name: options})
        def turn(client, provider, sid, resumed=False, defaults=False, **changes):
            client.call('send', id=sid, text='full', **changes)
            assert client.event('done')['status']=='idle',client.call('history',id=sid)['messages'][-1]
            launch = json.loads((root/'launch.json').read_text())
            assert launch['resumed']==resumed
            assert launch['threshold']==('0.5M' if provider=='antigravity' and not defaults else None)
            assert ('--context-window' in launch['args'])==(provider=='qoder' and not defaults)
            if provider=='dsh-desktop' and not defaults:
                model_layer, compact = launch['layers']
                assert model_layer['config']['models'][0]['contextWindow']==128000
                assert compact['config']['auto'] is False and 'thresholdRatio' not in compact['config']
            elif provider=='dsh' and not defaults:
                model_layer, compact = launch['layers']
                assert model_layer['id']=='llm-deepseek'
                entry, = model_layer['config']['models']
                assert entry['id']=='deepseek-flash' and entry['contextWindow']==400000
                assert 'image' in entry['inputModalities']
                assert compact['id']=='compaction-basic'
                assert compact['config']==dict(auto=True,thresholdRatio=.77,headroomTokens=30666)
                assert 400000-entry['maxTokens']-compact['config']['headroomTokens']==308000
            else:
                assert not launch['layers']
        with Service(binary,root) as client:
            client.call('hostList')
            cwd=client.call('addDirectory',path=d)['path']
            client.call('harnessSettings',_host='local',revision=0,items=items)
            chats={}
            for p,item in items.items():
                sid=client.call('create',_host='local',cwd=cwd,provider=p,model=item['model'])['id']
                chats[p]=sid
                turn(client,p,sid)
        with Service(binary,root) as client:
            client.call('hostList')
            assert client.call('state',_host='local')['harnessSettings']['items']==items
            client.call('harnessSettings',_host='local',revision=1,items={})
            for p,sid in chats.items():
                turn(client,p,sid,resumed=True)
                if p in ('dsh','dsh-desktop'):
                    turn(client,p,sid,resumed=True,defaults=True,model='large')
                    turn(client,p,sid,resumed=True,model=model)
                new=client.call('create',_host='local',cwd=cwd,provider=p,model='large')['id']
                turn(client,p,new,defaults=True)
        print('Startup limits for DSH, Qoder and Antigravity, isolation and resume passed')


def check_bridges(binary, root):
    install_bridges(root)
    sessions = {}
    for turn in ('full', 'resume'):
        with Service(binary,root,'bridges') as client:
            call = client.call
            cwd = call('addDirectory',path=str(root))['path']
            for h in ['opencode','claude','pi']:
                if turn=='full':
                    sessions[h] = call('create',provider=h,model='large',effort='high',cwd=cwd)['id']
                sid = sessions[h]
                call('send',id=sid,text=turn)
                assert client.event('done')['status']=='idle'
                assert call('history',id=sid)['messages'][-1]['text']=='verified '+turn
                info=next(p for p in call('stats')['providers'] if p['id']==h)
                assert info['efforts']==['low','high']
                if h=='pi':
                    assert info['chatModes']==['full-access']
                else:
                    totals=call('tokenUsage',range='all',harness=h)['summary']
                    assert totals['total']==(350 if turn=='full' else 700)
                    if turn=='resume':
                        call('send',id=sid,text='plan',mode='plan')
                        assert client.event('done')['status']=='idle'
    print('OpenCode, Claude Code and Pi ACP discovery, modes, efforts, usage and resume passed')


def check(binary, root):
    with tempfile.TemporaryDirectory() as folder:
        check_bridges(binary, Path(folder))
    check_model_defaults(binary)
    check_startup_defaults(binary)
    # The helper looks up absolute PATH entries first. Keep both HOME and CWD isolated.
    install_acp(root)
    cli = root / 'codex'
    command = shlex.join([sys.executable, str(Path(__file__).resolve()), '--fake'])
    cli.write_text('#!/bin/sh\nexec ' + command + ' "$@"\n')
    cli.chmod(0o700)
    project = root / 'project with spaces'
    project.mkdir()
    db = root / 'data' / 'workspace.sqlite3'
    db.parent.symlink_to(project)
    with Service(binary, root) as client:
        client.call('state', error='AI_STORAGE_ERROR')
    assert not (project / db.name).exists()
    db.parent.unlink()
    with Service(binary, root) as client:
        call = client.call
        assert call('state')['sessions'] == []
        assert db.parent.stat().st_mode & 0o777 == 0o700 and db.stat().st_mode & 0o777 == 0o600
        assert all(p['memory'] == 0 for p in call('stats')['providers'])
        check_catalog(client, root)
        call('create', provider='codex', cwd=str(project), error='AI_DIRECTORY_REQUIRED')
        path = call('addDirectory', path=str(project))['path']
        assert call('directory', cwd=path)['path'] == path
        group = call('group', name='group')['id']
        chat = call('create', provider='codex', cwd=path, groupId=group, title='Chat', draft='✍')
        sid = chat['id']
        assert call('directory', id=sid)['path'] == path
        call('update', id=sid, pinned=True, title='中文', archived=True)
        assert call('state', query='中文')['sessions'][0]['pinned'] is True
        call('send', id=sid, text='x' * 524289, error='AI_LIMIT')
        assert call('history', id=sid)['session']['draft'] == '✍'
        call('send', id=sid, text='Hello')
        done = client.event('done')
        assert done['status'] == 'idle'
        history = call('history', id=sid)
        assert history['session']['draft'] == '' and 'nativeId' not in history['session']
        assert [m['text'] for m in history['messages']] == ['Hello', '你好']
        streamed = [e['message'] for e in client.events if e['type'] == 'message']
        assert streamed[0] == history['messages'][0]
        assert dict(streamed[-1],forkable=1,**done['timing']) == history['messages'][-1]
        unread = history['messages'][-1]['seq']
        assert history['session']['unread'] == unread
        assert call('state')['sessions'][0]['unread'] == unread
        call('markRead', id=sid, through=unread-1)
        assert call('state')['sessions'][0]['unread'] == unread
        call('markRead', id=sid, through=unread)
        assert call('state')['sessions'][0]['unread'] == 0
        assert len({m['seq'] for m in streamed}) == 2
        assert call('state', query='你好')['sessions'][0]['id'] == sid
        for mode, text in [('full-access', 'full'), ('', 'revert')]:
            call('send', id=sid, mode=mode, text=text)
            assert client.event('done')['status'] == 'idle'
        call('send', id=sid, text='live steps')
        assert client.event('activity')['stage'] == 'thinking'
        assert client.event('activity')['stage'] == 'tool'
        assert client.event('activity')['stage'] == 'output'
        assert client.event('done')['status'] == 'idle'
        history = call('history', id=sid)['messages'][-7:]
        assert history[3]['tool']['callId']==history[4]['tool']['callId']
        assert history[3]['tool']['status']=='running' and history[4]['tool']['status']=='completed'
        assert history[4]['tool']['detail']==dict(type='shell',command='run check',output='check ok',exitCode=0)
        assert [(m['role'], m['text'].strip()) for m in history] == [
            ('summary','Reviewing modules'), ('plan','› Build'), ('commentary','Checking now'),
            ('tool','commandExecution · run check'), ('tool','commandExecution · run check'),
            ('assistant','First message'), ('assistant','Last answer')], history
        assert any(e.get('message',{}).get('text') == 'Last' for e in client.events)
        assert 'private-fixture' not in str(client.events)
        call('send', id=sid, text='queued')
        permission = client.event('permission')['permission']
        assert 'echo 801' in permission['text']
        assert call('history', id=sid)['permission'] == permission
        call('delete', id=sid, error='AI_BUSY')
        call('send', id=sid, text='overlap', error='AI_BUSY')
        call('send', id=sid, text='overlap', steer=True, error='AI_BUSY')
        call('approve', id=sid, requestId=permission['id'], optionId='invalid', error='AI_PERMISSION_EXPIRED')
        call('approve', id=sid, requestId=permission['id'], optionId='decline')
        second = client.event('permission')['permission']
        assert 'echo 802' in second['text']
        call('approve', id=sid, requestId=second['id'], optionId='decline')
        assert client.event('done')['status'] == 'idle'
        call('approve', id=sid, requestId=permission['id'], optionId='decline', error='AI_PERMISSION_EXPIRED')
        call('send', id=sid, text='approve')
        client.event('permission')
        call('cancel', id=sid)
        assert client.event('done')['status'] == 'interrupted'
        call('send', id=sid, text='approve')
        client.event('permission')
        # Simulate a host exiting while a permission prompt is open.
    with Service(binary, root) as client:
        call = client.call
        state = call('state')
        assert state['directories'] == [path] and state['sessions'][0]['status'] == 'interrupted'
        codex = next(p for p in state['providers'] if p['id'] == 'codex')
        assert codex['models'] == ['small'] and codex['modelEfforts']['small'] == ['low']
        assert 'quotas' not in codex and codex['memory'] == 0
        assert 'permission' not in call('history', id=sid)
        call('deleteGroup', id=group)
        through=call('history',id=sid)['messages'][-1]['seq']
        brief=call('history',id=sid,brief=True)
        assert brief['native'] and brief['status']=='interrupted' and brief['messages'][-1]['seq']==through
        assert 'nativeId' not in brief and not any(m['seq']>=through for m in call('history',id=sid,brief=True,before=through)['messages'])
        assert state['sessions'][0]['unread']==through
        call('update',id=sid,draft='preserved draft')
        call('send',id=sid,text='Outdated',recovery={'through':through-1},error='AI_RECOVERY_STALE')
        call('send', id=sid, text='Resume',recovery={'through':through})
        assert client.event('done')['status'] == 'idle'
        page = call('history', id=sid, limit=1)
        assert page['more'] and page['messages'][0]['text'] == '续好'
        assert page['session']['draft']=='preserved draft'
        call('send',id=sid,text='Stale',recovery={'through':through},error='AI_RECOVERY_STALE')
        assert 'groupId' not in page['session']
        call('send', id=sid, text='large')
        assert client.event('done')['status'] == 'idle'
        page = call('history', id=sid)
        assert page['more']
        previous = call('history', id=sid, before=page['messages'][0]['seq'])
        combined = previous['messages'] + page['messages']
        assert combined[-3]['text'] == 'large'
        assert ''.join(m['text'] for m in combined[-2:]) == '雪' * 300000
        call('fork',id=sid,seq=combined[-2]['seq'],title='Incomplete',error='AI_INVALID_REQUEST')
        branch = call('fork',id=sid,seq=combined[-1]['seq'],title='Long')['id']
        tail = call('history',id=branch)
        head = call('history',id=branch,before=tail['messages'][0]['seq'])
        assert [m['text'] for m in head['messages'] + tail['messages']] == [m['text'] for m in combined]
        call('delete',id=branch)
        call('delete', id=sid)
        call('shutdown')
    with Service(binary, root, 'ai') as client:
        folder = client.call('addDirectory', path=path)['path']
        chat = client.call('create', provider='codex', cwd=folder, draft='old')
    hub = root / 'aihub'
    hub.mkdir()
    memory = hub / 'Agents.md'
    memory.write_text('existing')
    with Service(binary, root, 'aihub') as client:
        assert client.call('history', id=chat['id'])['session']['draft'] == 'old'
        client.call('update', id=chat['id'], title='migrated')
    with Service(binary, root, 'aihub') as client:
        assert client.call('history', id=chat['id'])['session']['title'] == 'migrated'
        assert memory.read_text() == 'existing'
        client.call('send', id=chat['id'], text='Hello')
        assert client.event('done')['unread'] > 0
    with Service(binary, root, 'aihub') as client:
        assert client.call('state')['sessions'][0]['unread'] > 0
    check_dsh_discovery(binary)
    check_questions(binary, root, path)
    check_qoder_efforts(binary, root, path)
    check_steering(binary, root, path)
    check_branches(binary, root, path)
    check_external_schedules(binary)
    (root/'empty').touch()
    with Service(binary, root) as client:
        client.call('stats', refresh=True)
        for _ in range(100):
            qoder = next(p for p in client.call('stats')['providers'] if p['id']=='qoder')
            if not qoder.get('discovering'):
                break
            time.sleep(.05)
        assert qoder.get('currentModel')=='auto' and qoder['models']==['large']
    (root/'empty').unlink()
    check_antigravity_login(binary, root, path)
    check_acp(binary, root, path)
    check_memory(binary, root, path)
    check_desktop_models(binary, root, path)
    with sqlite3.connect(db) as database:
        assert database.execute('SELECT count(*) FROM messages').fetchone()[0] == 0
        for (payload,) in database.execute('SELECT payload FROM capabilities'):
            assert set(json.loads(payload)) <= {'models', 'modes', 'efforts', 'modelEfforts', 'modelLabels'}
    database.close()
    subprocess.run([sys.executable, '-B', Path(__file__).with_name('ai_collaboration_test.py'), binary], check=True, timeout=75)
    print('AI service passed: Codex, DSH, DSH Desktop, Qoder and Antigravity sign-in, steering, ACP, shared memory, migration, SQLite, streams, approval, cancellation, recovery, pagination')


if __name__ == '__main__':
    if sys.argv[1] == '--fake':
        fake_codex()
    elif sys.argv[1] == '--agy-fake':
        fake_acp(agy=True)
    elif sys.argv[1] == '--acp-fake':
        fake_acp()
    else:
        with tempfile.TemporaryDirectory(prefix='lt-ai-test-') as directory:
            check(Path(sys.argv[1]).resolve(), Path(directory).resolve())
