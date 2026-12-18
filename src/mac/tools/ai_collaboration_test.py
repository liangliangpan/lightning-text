"""Offline integration tests. Only generated executables in a private profile handle prompts."""
from pathlib import Path
import json
import os
import shlex
import sqlite3
from contextlib import closing
import subprocess
import sys
import tempfile
import time
from ai_service_test import Service, desktop_dsh


def fixture(root, name):
    cli = desktop_dsh(root) if name == 'dsh' else root / name
    cli.write_text('#!/bin/sh\nexec ' + shlex.join([sys.executable, '-B', str(Path(__file__).resolve()), '--actor', name]) + ' "$@"\n')
    cli.chmod(0o700)


def register(call, name='审查', provider='codex', **extra):
    return call('agentSave', **dict(dict(name=name, description='Review changes', prompt='Reviewer policy',
                                         access='read-only', provider=provider, enabled=True), **extra))['id']


def registry(binary, root):
    fixture(root, 'codex')
    with Service(binary, root) as client:
        call = client.call
        assert call('agentList')['agents'] == []
        key = register(call)
        call('agentSave', name='审查', description='duplicate', prompt='', enabled=True, provider='codex', error='AI_AGENT_EXISTS')
        register(call, 'Review', id=key, enabled=False)
        call('agentLimits', parallel=2, perTurn=7, timeout=600, **{'global': 4})
        call('agentLimits', error='AI_INVALID_REQUEST', parallel=0)
    with Service(binary, root) as client:
        call = client.call
        settings = call('agentList')
        assert settings['limits']['parallel'] == 2 and settings['agents'][0]['enabled'] is False
        assert settings['agents'][0]['name'] == 'Review'
        call('agentSave', id=key, name='Review', description='', prompt='', enabled=False, provider='codex')
        assert call('agentList')['agents'][0]['access']=='read-only'
        sid = call('create', provider='codex', cwd=call('state', project=str(root))['project'])['id']
        call('team', id=sid, agents=[key], error='AI_PROVIDER_UNAVAILABLE')
        register(call, id=key)
        call('team', id=sid, agents=[key])
        assert call('history', id=sid)['session']['team'] == key
        call('agentDelete', id=key)
        assert not call('history', id=sid)['session']['team']
    print('Agent registry, limits, migration and selection passed')


def actor():
    is_codex = sys.argv[2] == 'codex'
    def emit(**data):
        print(json.dumps(data), flush=True)
    def complete(value):
        emit(method='item/agentMessage/delta', params=dict(threadId='native',turnId='T',delta=value))
        emit(method='turn/completed', params=dict(threadId='native',turn=dict(id='T',status='completed')))
    for line in sys.stdin:
        r = json.loads(line)
        if 'id' not in r:
            continue
        key = r['id']
        op = r.get('method')
        p = r.get('params', {})
        result = {}
        if op == 'initialize':
            result = dict(protocolVersion=1, agentCapabilities={})
        elif op == 'model/list':
            result = dict(data=[dict(model='fixture',isDefault=True,supportedReasoningEfforts=[dict(reasoningEffort='high')])])
        elif op in ('thread/start', 'thread/resume'):
            result = dict(thread=dict(id='native'))
            resumed = op == 'thread/resume'
            if resumed:
                assert p['threadId']=='native'
            if 'AIHUB_GRANT' in os.environ and op == 'thread/start':
                assert p['dynamicTools'][0]['name'] == 'aihub'
                guide = p['developerInstructions']
                assert 'Reviewer policy' not in guide
                schema = p['dynamicTools'][0]['inputSchema']['properties']
                assert ('agent' in schema) == ('aihub run NAME' in guide)
                assert ('temp' in schema) == ('--temp' in guide)
            if 'AI Hub sub-agent' in p['developerInstructions']:
                unrestricted = p['sandbox'] == 'danger-full-access'
                assert p['approvalPolicy'] == ('never' if unrestricted else 'on-request')
        elif op == 'session/new':
            result = dict(sessionId='native')
        elif op in ('turn/start','session/prompt'):
            context, user = p['input' if is_codex else 'prompt']
            value = user['text']
            if 'AIHUB_GRANT' in os.environ:
                assert 'AI Hub collaboration' in context['text']
                emit(id=key,result=dict(turn=dict(id='T')))
                if value.startswith('follow '):
                    _,session,expected = value.split()
                    assert '--resume-session-id' in context['text']
                    args = dict(op='run',resumeSessionId=session,query='second turn',title='Fix review')
                    emit(id='resume',method='item/tool/call',params=dict(threadId='native',turnId='T',tool='aihub',arguments=args))
                    continue
                if value in ('temporary','mixed'):
                    text = context['text']
                    assert ('aihub run NAME' in text) == (value == 'mixed')
                    assert ('Review changes' in text) == (value == 'mixed')
                    assert 'aihub run --temp' in text and 'aihub run --harness' in text
                    assert 'fixture' in text and 'high' in text
                    args = dict(op='run',temp='t1',query='temporary-child',title='Parallel review')
                    emit(id='dynamic-temp', method='item/tool/call', params=dict(
                        threadId='native',turnId='T',tool='aihub',arguments=args))
                    continue
                assert '--temp' not in context['text']
                emit(id='dynamic', method='item/tool/call', params=dict(threadId='native',turnId='T',tool='aihub',
                      arguments=dict(op='run',agent='审查',query='child')))
                continue
            if value in ('temporary-child','limited','second turn'):
                assert resumed == (value=='second turn')
                assert 'Reviewer policy' not in context['text']
                assert unrestricted == (value!='limited')
                assert p['sandboxPolicy']['type'] == ('dangerFullAccess' if unrestricted else 'readOnly')
                assert p['approvalPolicy'] == ('never' if unrestricted else 'on-request')
                assert p['model']=='fixture' and p['effort']=='high'
            elif value not in ('unsupported','foreground'):
                assert 'Reviewer policy' in context['text']
            if value=='barrier':
                assert unrestricted
                root=Path.home()
                (root/f'worker-{os.getpid()}').touch()
                until=time.monotonic()+12
                while not (root/'release').exists() and time.monotonic()<until: time.sleep(.02)
                assert (root/'release').exists()
            assert 'AI Hub collaboration' not in context['text']
            if value.startswith('slow'):
                time.sleep(4)
            if value == 'read':
                try:
                    Path('do-not-create').write_text('blocked')
                    raise AssertionError('project write allowed')
                except PermissionError:
                    pass
            if value == 'write':
                Path('writable').write_text('allowed')
            if is_codex:
                emit(id=key,result=dict(turn=dict(id='T')))
                complete('result '+value)
                continue
            emit(method='session/update',params=dict(sessionId='native',update=dict(sessionUpdate='agent_message_chunk',
                 content=dict(type='text',text='result '+value))))
            result = dict(stopReason='end_turn')
        elif key=='resume':
            reply = json.loads(r['result']['contentItems'][0]['text'])
            if expected=='ok':
                assert reply['text']=='result second turn' and reply['sessionId']==session
                assert reply['taskId'] != session
            else:
                assert reply.get('error') == expected
            complete('followed')
            continue
        elif key in ('dynamic','dynamic-temp'):
            assert r['result']['success']
            task = json.loads(r['result']['contentItems'][0]['text'])
            assert task['text'] == ('result child' if key=='dynamic' else 'result temporary-child')
            complete('collected')
            continue
        emit(id=key,result=result)


def exercise(binary, root):
    for name in ['codex','dsh','qodercli','agy']:
        fixture(root,name)
    project = root / 'project'
    project.mkdir()
    with Service(binary, root) as client:
        call = client.call
        members = [register(call,name,provider) for name,provider in zip(
            ['审查','A','B','C'],['codex','dsh','qoder','antigravity'])]
        sid = call('create', provider='codex', cwd=call('state', project=str(project))['project'],agents=members)['id']
        def tasks():
            return call('taskList',id=sid)['tasks']
        def submit(text,ids,**opts):
            return call('agentRun',id=sid,agents=ids,query=text,**opts)['ids']
        def done(n=1):
            return [client.event('done') for _ in range(n)]
        def last(i):
            return call('history',id=i)['messages'][-1]['text']
        call('send', id=sid, text='delegate')
        assert all(e['status']=='idle' for e in done(2)), tasks()
        assert last(sid)=='collected' and len(tasks())==1
        ids = submit('read', members)
        assert all(e['status']=='idle' for e in done(4)),tasks()
        assert all(last(i)=='result read' for i in ids)
        assert not (project/'do-not-create').exists()
        assert len(call('state')['sessions'])==1
        call('send',id=ids[0],text='recursive',error='AI_COLLAB_DENIED')
        call('agentRun',id=ids[1],agents=members[:1],query='nested',error='AI_BUSY')
        alt = register(call,'Writer','dsh',access='workspace-write')
        submit('write',[alt])
        assert done()[0]['status']=='idle' and (project/'writable').exists()
        call('agentLimits',parallel=1,perTurn=3,timeout=60,**{'global':2})
        call('agentRun',id=sid,agents=members,query='excess',error='AI_LIMIT')
        running, queued = submit('slow',members[:2])
        assert [r['status'] for r in tasks()[:2]]==['queued','running']
        assert tasks()[0]['queueReason']=='parallel'
        call('delete',id=sid,error='AI_BUSY')
        call('cancel',id=queued)
        assert done()[0]['id']==queued
        call('cancel',id=sid)
        assert done()[0]['status']=='interrupted'
        submit('slow',members[1:2],timeout=1)
        done()
        assert tasks()[0]['status']=='timeout'
        call('agentDelete',id=members[0])
        assert tasks()[-1]['name']=='审查'
        call('promoteTask',id=ids[0])
        assert len(call('state')['sessions'])==2
        submit('slow',members[1:2])
    with Service(binary,root) as client:
        assert client.call('taskList',id=sid)['tasks'][0]['status']=='interrupted'
        client.call('delete',id=sid)
        client.call('taskList',id=sid,error='AI_NOT_FOUND')
    print('Agent queue, native delegation, four providers, access, stop, timeout and recovery passed')



def temporary(binary, root):
    fixture(root,'codex')
    fixture(root,'dsh')
    combo = dict(provider='codex',model='fixture',effort='high')
    with Service(binary,root) as client:
        cwd = client.call('state', project=str(root))['project']
    with closing(sqlite3.connect(root/'data/workspace.sqlite3')) as db, db:
        db.execute('INSERT OR REPLACE INTO capabilities VALUES(?,?)', ('codex',json.dumps(dict(
            models=['fixture'],modelEfforts=dict(fixture=['high'])))))
    with Service(binary,root) as client:
        call = client.call
        for config, error in [
            (dict(temporary=[combo,dict(combo,effort='')]),'AI_INVALID_REQUEST'),
            (dict(temporary=[dict(combo,model='gone')]),'AI_PROVIDER_UNAVAILABLE'),
            (dict(temporary=[dict(combo,effort='low')]),'AI_PROVIDER_UNAVAILABLE'),
            (dict(temporary=[dict(provider='missing')],access='full-access'),'AI_PROVIDER_UNAVAILABLE')]:
            call('create',provider='codex',cwd=cwd,agents=[],error=error,**config)
        assert not call('state')['sessions']
        sid = call('create',provider='codex',cwd=cwd,agents=[],temporary=[combo,dict(provider='dsh')])['id']
        assert call('agentList')['agents']==[]
        assert call('taskList',id=sid)['team']=='t1,t2'
        for value in ('temporary','mixed'):
            if value=='mixed':
                key=register(call)
                call('team',id=sid,agents=[key],temporary=[combo])
            call('send',id=sid,text=value)
            for _ in range(2):
                assert client.event('done')['status']=='idle', call('history',id=sid)['messages'][-1]
            task = call('taskList',id=sid)['tasks'][0]
            assert task['access']=='full-access' and task['name']=='Parallel review' and task['agentId']=='t1' and task['model']=='fixture'
        assert call('team',id=sid,agents=[],temporary=[combo],access='read-only')['team']=='t3'
        call('agentRun',id=sid,agents=['t1'],query='old',error='AI_PROVIDER_UNAVAILABLE')
        child=call('agentRun',id=sid,agents=['t3'],query='limited')['ids'][0]
        assert client.event('done')['status']=='idle'
        call('promoteTask',id=child)
        assert call('history',id=child)['session']['mode']=='read-only'
        call('team',id=sid,agents=[])
        assert not call('taskList',id=sid)['team']
        assert call('team',id=sid,agents=[],temporary=[combo])['team']=='t1'
    with Service(binary,root) as client:
        call=client.call
        assert call('agentList')['recent']['temporary']==[combo]
        first = next(t for t in call('taskList',id=sid)['tasks'] if t['agentId']=='t1')
        session = first['sessionId']
        def resume(parent, expected, conversation=session):
            call('send',id=parent,text=f'follow {conversation} {expected}')
            for _ in range(2 if expected=='ok' else 1):
                assert client.event('done')['status']=='idle'
            assert call('history',id=parent)['messages'][-1]['text']=='followed'
        other = call('create',provider='codex',cwd=cwd,agents=[],temporary=[combo])['id']
        resume(other,'AI_COLLAB_DENIED')
        call('team',id=sid,agents=[],temporary=[dict(provider='dsh')])
        resume(sid,'AI_COLLAB_DENIED')
        task = call('agentRun',id=sid,agents=['t2'],query='unsupported')['ids'][0]
        client.event('done')
        unavailable = call('taskList',id=sid)['tasks'][0]
        assert unavailable['id']==task and not unavailable['resumable']
        resume(sid,'AI_RESUME_UNAVAILABLE',unavailable['sessionId'])
        call('team',id=sid,agents=[],temporary=[combo])
        resume(sid,'ok')
        resume(sid,'ok')
        chain = [j for j in call('taskList',id=sid)['tasks'] if j['sessionId']==session]
        assert len(chain)==3 and len({j['taskId'] for j in chain})==3
        assert [j['continued'] for j in chain]==[0,1,1]
        assert chain[0]['name']=='Fix review' and chain[-1]['name']=='Parallel review'
        call('promoteTask',id=first['taskId'],error='AI_RESUME_UNAVAILABLE')
        call('promoteTask',id=chain[0]['id'])
        assert call('history',id=chain[0]['id'])['session']['mode']==''
        resume(sid,'AI_COLLAB_DENIED')
        assert call('taskList',id=sid)['team']=='t1'
        assert call('create',provider='codex',cwd=cwd)['team']==''
    with closing(sqlite3.connect(root/'data/workspace.sqlite3')) as db, db:
        db.execute("UPDATE capabilities SET payload='{}' WHERE provider='codex'")
    with Service(binary,root) as client:
        assert not client.call('taskList',id=sid)['temporary'][0]['available']
        client.call('agentRun',id=sid,agents=['t1'],query='gone',error='AI_PROVIDER_UNAVAILABLE')
    print('Temporary agents, mixed prompts, exact capabilities, stable IDs, full access and restart passed')


def concurrency(binary,root):
    fixture(root,'codex')
    with Service(binary,root) as client:
        call=client.call
        assert call('agentList')['limits']==dict(parallel=6,perTurn=16,timeout=900,**{'global':8})
        members=[register(call,'Worker'+str(i),access='full-access') for i in range(7)]
        limited=register(call,'Writer',access='workspace-write')
        def chat(name):
            folder=root/name
            folder.mkdir(parents=True,exist_ok=True)
            return call('create',provider='codex',cwd=call('addDirectory',path=str(folder))['path'])['id']
        def launch(parent,ids,query='barrier'):
            call('agentRun',id=parent,agents=ids,query=query)
        def tasks(parent):
            return call('taskList',id=parent)['tasks']
        a,b,c,fg=[chat(name) for name in ('work','work/sub','other','chat')]
        launch(a,members)
        assert [j['status'] for j in tasks(a)]==['queued']+['running']*6
        assert tasks(a)[0]['queueReason']=='parallel'
        launch(b,[members[0]])
        assert tasks(b)[0]['queueReason']=='workspace'
        launch(c,members[:3])
        assert tasks(c)[0]['queueReason']=='global'
        # Eight real children reach the barrier. A foreground turn still fits.
        until=time.monotonic()+6
        while len(list(root.glob('worker-*')))<8 and time.monotonic()<until: time.sleep(.02)
        assert len(list(root.glob('worker-*')))==8
        call('send',id=fg,text='foreground')
        assert client.event('done')['id']==fg
        (root/'release').touch()
        assert all(client.event('done')['status']=='idle' for _ in range(11))
        assert all('queueReason' not in j for parent in (a,b,c) for j in tasks(parent))
        launch(a,[limited,members[0]],'slow')
        assert tasks(a)[0]['queueReason']=='workspace'
        call('cancel',id=a)
        for _ in range(2): client.event('done')
        call('agentLimits',parallel=8,perTurn=32,timeout=900,**{'global':12})
        call('agentLimits',parallel=9,perTurn=32,timeout=900,**{'global':12},error='AI_INVALID_REQUEST')
    with Service(binary,root) as client:
        assert client.call('agentList')['limits']==dict(parallel=8,perTurn=32,timeout=900,**{'global':12})
    print('Six Full Access siblings, eight workers plus foreground chat, queue reasons, drainage and saved limits passed')


def check(binary):
    with tempfile.TemporaryDirectory() as path:
        concurrency(binary,Path(path).resolve())
    with tempfile.TemporaryDirectory() as path:
        temporary(binary, Path(path).resolve())
    with tempfile.TemporaryDirectory() as path:
        registry(binary, Path(path).resolve())
    with tempfile.TemporaryDirectory() as path:
        exercise(binary,Path(path).resolve())


if __name__ == '__main__':
    if sys.argv[1] == '--actor':
        actor()
    else:
        check(Path(sys.argv[1]).resolve())
