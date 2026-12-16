"""Offline integration tests. Only generated executables in a private profile handle prompts."""
from pathlib import Path
import json
import os
import shlex
import subprocess
import sys
import tempfile
import time
from ai_service_test import Service


def fixture(root, name):
    cli = root / name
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
        elif op in ('thread/start', 'thread/resume'):
            result = dict(thread=dict(id='native'))
            if 'AIHUB_GRANT' in os.environ and op == 'thread/start':
                assert p['dynamicTools'][0]['name'] == 'aihub'
                assert 'Reviewer policy' not in p['developerInstructions']
        elif op == 'session/new':
            result = dict(sessionId='native')
        elif op in ('turn/start','session/prompt'):
            context, user = p['input' if is_codex else 'prompt']
            value = user['text']
            if 'AIHUB_GRANT' in os.environ:
                assert 'AI Hub collaboration' in context['text']
                emit(id=key,result=dict(turn=dict(id='T')))
                emit(id='dynamic', method='item/tool/call', params=dict(threadId='native',turnId='T',tool='aihub',
                      arguments=dict(op='run',agent='审查',query='child')))
                continue
            assert 'Reviewer policy' in context['text']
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
        elif key == 'dynamic':
            assert r['result']['success']
            task = json.loads(r['result']['contentItems'][0]['text'])
            assert task['text'] == 'result child'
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



def check(binary):
    with tempfile.TemporaryDirectory() as path:
        registry(binary, Path(path).resolve())
    with tempfile.TemporaryDirectory() as path:
        exercise(binary,Path(path).resolve())


if __name__ == '__main__':
    if sys.argv[1] == '--actor':
        actor()
    else:
        check(Path(sys.argv[1]).resolve())
