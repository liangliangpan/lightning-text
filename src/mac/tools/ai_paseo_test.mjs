// Offline interoperability test with the actual Paseo SDK. See ../aihub/README.md.
import { parseConnectionOfferFromUrl } from '@getpaseo/protocol/connection-offer';
import { DaemonClient } from '@getpaseo/client/internal/daemon-client';
import { WebSocketServer } from 'ws';
import { spawn, execFileSync } from 'node:child_process';
import { mkdtempSync, mkdirSync, statSync, symlinkSync, renameSync, readFileSync, readdirSync, writeFileSync, rmSync } from 'node:fs';
import { join, resolve } from 'node:path';
import { tmpdir } from 'node:os';
import { once } from 'node:events';
import { createInterface } from 'node:readline';
import { setTimeout as delay } from 'node:timers/promises';
import assert from 'node:assert/strict';

const [binary, fixture] = process.argv.slice(2).map(arg => resolve(arg));
const root = mkdtempSync(join(tmpdir(), 'lt-paseo-'));
const timeout = 3500;
async function until(predicate) {
    const end = Date.now() + timeout;
    while (!(await predicate())) {
        assert(Date.now() < end, 'Condition timed out: ' + predicate);
        await delay(25);
    }
}
const relay = new WebSocketServer({ host: '127.0.0.1', port: 0 });
await once(relay, 'listening');
let control;
const pending = new Map();
const frames = [];
relay.on('connection', (socket, request) => {
    const query = new URL(request.url, 'ws://localhost').searchParams;
    const key = query.get('connectionId');
    assert(!request.headers.authorization);
    assert.equal(query.get('v'), '2');
    socket.on('error', () => {});
    if (!key && query.get('role') === 'server') {
        control = socket;
        socket.send(JSON.stringify({ type: 'sync', connectionIds: [] }));
        return;
    }
    assert(key);
    if (query.get('role') === 'client') {
        const pair = { client: socket, queue: [] };
        pending.set(key, pair);
        socket.on('message', (data, binary) => {
            frames.push(data);
            if (pair.server) pair.server.send(data, {binary});
            else pair.queue.push([data, binary]);
        });
        socket.on('close', () => {
            pair.server?.close();
            pending.delete(key);
            control.send(JSON.stringify({type: 'disconnected', connectionId: key}));
        });
        control.send(JSON.stringify({type: 'connected', connectionId: key}));
    } else {
        const pair = pending.get(key);
        pair.server = socket;
        socket.on('message', (data, binary) => {
            frames.push(data);
            pair.client.send(data, {binary});
        });
        socket.on('close', () => pair.client.close());
        for (const [data, binary] of pair.queue) socket.send(data, {binary});
    }
});
writeFileSync(join(root, 'codex'), '#!/bin/sh\nexec /usr/bin/python3 -B "$FIXTURE" --fake "$@"\n', {mode: 0o700});
execFileSync('/usr/bin/python3', ['-B', '-c',
    'import runpy,sys,pathlib;runpy.run_path(sys.argv[1])["install_acp"](pathlib.Path(sys.argv[2]))', fixture, root]);
function launch(home = root, events) {
    const helper = spawn(binary, [join(home, 'data')], {
        cwd: home, stdio: ['pipe','pipe','inherit'],
        env: { HOME: home, CFFIXED_USER_HOME: home, TMPDIR: home, DSH_HOME: join(home, '.dsh'),
               FIXTURE: fixture, PATH: root + ':/usr/bin:/bin' }
    });
    createInterface({input: helper.stdout}).on('line', line => {
        const frame = JSON.parse(line);
        if (events && frame.event) events.push(frame.event);
        waiting.get(frame.request)?.(frame);
        waiting.delete(frame.request);
    });
    return helper;
}
const waiting = new Map();
let helper = launch();
function call(action, options = {}, process = helper) {
    return new Promise((ok, fail) => {
        const request = crypto.randomUUID();
        const timer = setTimeout(() => fail(new Error(action + ' timed out')), timeout);
        waiting.set(request, frame => {
            clearTimeout(timer);
            if (frame.error) fail(new Error(frame.error));
            else ok(frame.result);
        });
        process.stdin.write(JSON.stringify({action, request, options}) + '\n');
    });
}
const clients = [];
try {
    assert.equal((await call('remoteStatus')).status, 'off');
    const service = options => call('serviceSettings', options);
    const sleep = async (status, options) => assert.equal((await service(options)).sleepStatus,status);
    assert.deepEqual(await service(),{keepAlive:false,sleepMode:'off',acOnly:true,sleepStatus:'idle'});
    await assert.rejects(service({sleepMode:'invalid'}),/INVALID_REQUEST/);
    await assert.rejects(service({sleepMode:'always',acOnly:1}),/INVALID_REQUEST/);
    assert.equal((await service()).sleepMode,'off');
    await sleep('idle',{sleepMode:'sharing',acOnly:false});
    const cwd = (await call('addDirectory', {path:root})).path;
    mkdirSync(join(root,'other'));
    const other = (await call('addDirectory', {path:join(root,'other')})).path;
    const create = (cwd, mode) => call('create', {provider:'codex', cwd, mode});
    const {id} = await create(cwd, 'read-only');
    const blocked = await create(cwd, 'full-access');
    const sibling = await create(other, 'read-only');
    const endpoint = '127.0.0.1:' + relay.address().port;
    const scope='allProjects';
    await assert.rejects(call('remoteStart', {cwd, relay:endpoint}));
    await assert.rejects(call('remoteStart', {scope, relay:'example.org:80'}));
    const share = await call('remoteStart', {scope, relay:endpoint});
    await until(async () => (await call('remoteStatus')).status === 'ready');
    await sleep('active'); // Waiting for a phone is part of sharing.
    await sleep('idle',{sleepMode:'tasks'});
    const visible = await call('remoteStatus', {publicOnly:true});
    assert(!visible.offer && !visible.qr && !visible.password);
    let offer = parseConnectionOfferFromUrl(share.offer);
    assert.equal(offer.v, 2);
    assert.equal(offer.relay.endpoint, endpoint);
    assert(!share.offer.includes(share.password));
    assert(share.qr.length > 20);
    const open = (password, metadata={}) => {
        const url = 'ws://' + endpoint + '/ws?serverId=' + offer.serverId +
                    '&role=client&v=2&connectionId=' + crypto.randomUUID();
        const client = new DaemonClient({
            url, clientId:crypto.randomUUID(), clientType:'mobile', password,...metadata,
            e2ee:{ enabled:true, daemonPublicKeyB64:offer.daemonPublicKeyB64, minimumMode:'protected' },
            reconnect:{enabled:false}, connectTimeout:timeout,
        });
        clients.push(client);
        return client;
    };
    await assert.rejects(open().connect(), /Password required/i);
    await assert.rejects(open('wrong-password').connect(), /Incorrect password/i);
    assert.deepEqual((await call('remoteStatus',{publicOnly:true})).devices,[]);
    const client = open(share.password,{appVersion:'0.21.5',clientInfo:{
        name:'  Test\nPhone\u202e  ',appKind:'Paseo',osName:'iOS',deviceModel:'Phone 1',platform:'ios',
        osVersion:'18.1',password:'ignored',access:'full-access'}});

    const events = [];
    client.subscribeRawMessages(msg => events.push(msg));
    await client.connect();
    assert.equal(client.getLastServerInfoMessage().serverId, offer.serverId);
    const phone = await call('remoteStatus',{publicOnly:true});
    assert.equal(phone.connections, 1);
    assert.equal(phone.devices.length,1);
    const {connectedAt,...identity}=phone.devices[0];
    assert(connectedAt>0 && connectedAt<=Date.now()/1000+1);
    assert.deepEqual(identity,{name:'TestPhone',appKind:'Paseo',appVersion:'0.21.5',osName:'iOS',deviceModel:'Phone 1',
        osVersion:'18.1',platform:'ios',clientType:'mobile',authMethod:'password',access:'restricted'});
    assert(!JSON.stringify(phone).includes(share.password));
    console.log('Relay v2, protected Noise transport and password verification passed');
    await client.ping({timeoutMs:timeout});
    async function sameProjects(phone) {
        const state=await call('state');
        const desktop=[...new Set([state.defaultDirectory,...state.directories])];
        const list=(await phone.listProjects()).projects;
        assert.deepEqual(list.map(p=>p.projectRootPath), desktop);
        return list;
    }
    assert.equal((await sameProjects(client)).length,3);
    assert(!client.getLastServerInfoMessage().features.agentProfiles);
    assert(!client.getLastServerInfoMessage().features.schedules);
    assert.match((await client.scheduleList()).error,/disabled/);
    assert.equal((await client.getDaemonConfig()).config.agentProfiles,undefined);
    await assert.rejects(client.patchDaemonConfig({agentProfiles:[]}),/disabled/);
    assert.equal((await client.getDaemonStatus({timeout})).serverId, offer.serverId);
    assert((await client.listProviderModes('codex')).modes.every(m => m.id !== 'full-access'));
    await client.listAvailableProviders({timeout});
    const subscribed = await client.fetchAgents({timeout, subscribe:{}});
    assert(subscribed.subscriptionId);
    assert.equal((await client.fetchWorkspaces({timeout})).entries.length, 3);
    assert.deepEqual((await client.fetchAgents({timeout})).entries.map(r => r.agent.id).sort(), [id,sibling.id].sort());
    assert.equal((await client.fetchAgent(id,{timeout})).agent.cwd, cwd);
    await assert.rejects(client.fetchAgent(blocked.id, {timeout}), /disabled/);
    assert((await client.getProvidersSnapshot({timeout})).entries.some(p => p.provider === 'codex'));
    console.log('Workspace, restricted session list and provider snapshot passed');
    const messageId = crypto.randomUUID();
    await client.sendAgentMessage(id, 'mobile-test-message', {timeout, messageId});
    await until(async () => (await call('history',{id})).messages.some(m => m.text === '你好'));
    const timeline = await client.fetchAgentTimeline(id, {timeout});
    assert.deepEqual(timeline.entries.map(e => e.item.text), ['mobile-test-message','你好']);
    const chunks = events.filter(m => m.type === 'agent_stream' && m.payload.event.type === 'timeline').map(m => m.payload);
    assert.equal(chunks.map(p => p.event.item.text).join(''), 'mobile-test-message你好');
    assert.deepEqual(chunks.map(p => p.seq), chunks.map((_,i) => i+1));
    assert.equal(timeline.endCursor.seq, chunks.length);
    const previous = await client.fetchAgentTimeline(id, {timeout, direction:'before',cursor:{epoch:timeline.epoch,seq:2}});
    assert.deepEqual(previous.entries.map(e => e.item.text), ['mobile-test-message']);
    const nextPage = await client.fetchAgentTimeline(id, {timeout,direction:'after',cursor:previous.endCursor});
    assert.deepEqual(nextPage.entries.map(e => e.item.text), ['你好']);
    assert(frames.every(frame => !frame.includes('mobile-test-message') && !frame.includes(share.password)));
    console.log('Offline Codex round trip and timeline passed');
    const done = async id => until(async () => !(await call('state')).sessions.some(s => s.id === id && s.status === 'running'));
    await done(id);
    assert(events.some(m => m.type === 'agent_stream' && m.payload.event.type === 'turn_completed'));
    const second = open(share.password);
    await second.connect();
    const both = await call('remoteStatus',{publicOnly:true});
    assert.equal(both.connections,2);
    assert.equal(both.devices.length,2);
    assert.equal(both.devices[1].name,undefined);
    assert.equal(both.devices[1].clientType,'mobile');
    await second.sendAgentMessage(id, 'mobile-test-message', {timeout, messageId});
    const recovered = await second.fetchAgentTimeline(id, {timeout, direction:'after',cursor:timeline.endCursor});
    assert(recovered.reset);
    assert.equal(recovered.entries.length,2);
    await second.close();
    await until(async () => (await call('remoteStatus',{publicOnly:true})).connections===1);
    assert.deepEqual((await call('remoteStatus',{publicOnly:true})).devices,phone.devices);
    console.log('Authenticated devices, optional metadata, restricted grant and disconnect cleanup passed');
    const config = {provider:'codex',cwd,title:'Phone',modeId:'read-only',idempotencyKey:crypto.randomUUID()};
    const created = await client.createAgent(config);
    assert.equal((await client.createAgent(config)).id, created.id);
    assert.equal(created.title, 'Phone');
    await client.updateAgent(created.id,{name:'Mobile'});
    assert.equal((await client.fetchAgentHistory({timeout, search:'mobile'})).entries.length, 1);
    await client.setAgentMode(created.id,'workspace-write');
    await assert.rejects(client.setAgentMode(created.id,'full-access'), /disabled/);
    await assert.rejects(client.setAgentModel(created.id,'missing'), /disabled/);
    await assert.rejects(client.createAgent({provider:'codex',cwd:tmpdir()}), /disabled/);
    console.log('Creating and configuring sessions passed');
    async function permission(prompt, response) {
        events.length = 0;
        await client.sendAgentMessage(created.id, prompt, {timeout});
        const card = () => events.find(m => m.type === 'agent_permission_request')?.payload?.request;
        await until(card);
        const result = await client.respondToPermissionAndWait(created.id, card().id, response, timeout);
        assert.equal(result.resolution.behavior, response.behavior);
        await done(created.id);
        return card();
    }
    await permission('approve', {behavior:'deny',message:'Decline'});
    const question = await permission('ask-mobile', {behavior:'allow',updatedInput:{answers:{first:'A',secret:'private-xyz'}}});
    assert.equal(question.input.questions[0].question,'Pick');
    await client.sendAgentMessage(created.id, 'steer-hold', {timeout});
    await until(async () => (await call('history',{id:created.id})).messages.some(m => m.text === 'before'));
    await sleep('active');
    await client.sendAgentMessage(sibling.id, 'steer-hold', {timeout});
    await until(async () => (await call('history',{id:sibling.id})).messages.some(m=>m.text==='before'));
    await client.sendAgentMessage(created.id, 'now', {activeTurnBehavior:'steer', timeout});
    await until(async () => (await call('history',{id:created.id})).messages.some(m => m.text.includes('after now')));
    await done(created.id);
    await sleep('active'); // A different session still has a running turn.
    await client.cancelAgent(sibling.id);
    await done(sibling.id);
    await sleep('idle');
    await client.sendAgentMessage(created.id, 'steer-hold', {timeout});
    await until(async () => (await call('history',{id:created.id})).messages.filter(m => m.text === 'before').length === 2);
    await assert.rejects(client.archiveAgent(created.id),/BUSY/);
    await assert.rejects(client.deleteAgent(created.id),/BUSY/);
    await client.cancelAgent(created.id);
    await done(created.id);
    await sleep('idle');
    await sleep('active',{sleepMode:'sharing'});
    const stamp=await client.archiveAgent(created.id);
    assert(client.getLastServerInfoMessage().features.archivedAgentsFilter);
    assert.equal((await client.archiveAgent(created.id)).archivedAt, stamp.archivedAt);
    const archived=await client.fetchAgent(created.id,{timeout});
    assert.equal(archived.agent.archivedAt,stamp.archivedAt);
    const oldChats=async (phone,workspaceId,search)=>phone.fetchAgentHistory({timeout,search,
        filter:{workspaceId,archivedOnly:true,excludeSubagents:true},sort:[{key:'archived_at',direction:'desc'}],page:{limit:50}});
    assert.deepEqual((await oldChats(client,archived.agent.workspaceId,'mobile')).entries.map(e=>e.agent.id),[created.id]);
    assert(!(await client.fetchAgents({timeout})).entries.some(e=>e.agent.id===created.id));
    assert((await client.fetchAgentTimeline(created.id,{timeout})).entries.length>0);
    await assert.rejects(client.archiveAgent(blocked.id),/disabled/);
    await assert.rejects(client.deleteAgent(blocked.id),/disabled/);
    assert.match((await client.archiveWorkspace(archived.agent.workspaceId)).error,/disabled/);
    assert(!(await call('state')).sessions.find(s=>s.id===id).archived);
    await client.refreshAgent(created.id);
    assert(!(await client.fetchAgent(created.id,{timeout})).agent.archivedAt);
    await assert.rejects(client.closeItems({agentIds:[created.id,blocked.id]}),/disabled/);
    assert(!(await client.fetchAgent(created.id,{timeout})).agent.archivedAt);
    const bulk=await client.closeItems({agentIds:[created.id,created.id]});
    assert.equal(bulk.agents.length,1);
    assert((await call('state')).sessions.find(s=>s.id===created.id).archived);
    await client.deleteAgent(created.id);
    await assert.rejects(client.fetchAgent(created.id,{timeout}),/disabled/);
    assert(!(await call('state')).sessions.some(s=>s.id===created.id));
    const activeDelete=await client.createAgent({...config,idempotencyKey:crypto.randomUUID()});
    await client.deleteAgent(activeDelete.id);
    assert(!(await call('state')).sessions.some(s=>s.id===activeDelete.id));
    assert((await client.fetchAgent(id,{timeout})).agent.id===id);
    console.log('Archive, read history, refresh, batch close, delete active and archived chats, restricted and busy guards passed');
    console.log('Approval, structured user question, steer, cancellation and archiving passed');
    await call('stats', {refresh:true});
    for (const provider of ['dsh','dsh-desktop','antigravity','qoder']) {
        await until(async () => (await call('stats')).providers.find(p => p.id === provider)?.models?.includes('large'));
        const options = {provider,cwd,model:'large'};
        if (!['dsh','dsh-desktop'].includes(provider)) options.modeId = 'plan';
        if (provider !== 'qoder') options.thinkingOptionId = 'high';
        const chat = await client.createAgent(options);
        await client.sendAgentMessage(chat.id,'revert',{timeout});
        await until(async () => (await call('history',{id:chat.id})).messages.some(m => m.text === 'verified revert'));
        console.log(provider, 'ACP model selection and non-elevated turn passed');
    }
    await call('remoteStop');
    await until(() => !pending.size);
    await sleep('idle');
    console.log('Task, cancellation, concurrent sessions and idle phone sharing power policies passed');
    const renewed = await call('remoteStart', {scope, relay:endpoint, fullAccess:true});
    assert(renewed.offer !== share.offer && renewed.password !== share.password);
    await until(async () => (await call('remoteStatus')).status === 'ready');
    offer = parseConnectionOfferFromUrl(renewed.offer);
    await assert.rejects(open(share.password).connect(), /Incorrect password/i);
    const trusted = open(renewed.password);
    await trusted.connect();
    assert.equal((await call('remoteStatus',{publicOnly:true})).devices[0].access,'full-access');
    const entries = (await trusted.getProvidersSnapshot({timeout})).entries;
    assert.equal(entries.length, 5);
    for (const p of entries) {
        assert.equal(p.defaultModeId,'full-access');
        assert.equal(p.modes[0].label,'Full Access');
        assert.equal((await trusted.listProviderModes(p.provider)).modes[0].id,'full-access');
        const model = p.provider === 'codex' ? {} : {model:'large'};
        const started = await trusted.createAgent({provider:p.provider, cwd, ...model});
        assert.equal(started.currentModeId,'full-access');
        await trusted.sendAgentMessage(started.id, 'full', {timeout});
        const expected = p.provider === 'codex' ? '你好' : 'verified full';
        await until(async () => (await call('history',{id:started.id})).messages.some(m => m.text === expected));
    }
    assert.equal((await trusted.fetchAgent(id,{timeout})).agent.currentModeId,'read-only');
    await trusted.setAgentMode(id,'full-access');
    assert.equal((await trusted.fetchAgent(id,{timeout})).agent.currentModeId,'full-access');
    await trusted.setAgentMode(id,'read-only');
    console.log('Full Access default and explicit overrides passed for all four providers');
    const flags = trusted.getLastServerInfoMessage().features;
    assert(flags.agentProfiles && flags.agentConfigApply);
    const profiles=async phone=>(await phone.getDaemonConfig()).config.agentProfiles;
    const profileEvents=[];
    trusted.subscribeRawMessages(m=>{
        if(m.type==='status' && m.payload.status==='daemon_config_changed') profileEvents.push(m.payload.config.agentProfiles);
    });
    const mobileRole={id:'mobile-reviewer',name:'Mobile Review',provider:'codex',modeId:'read-only',
        notes:'Draft plans',systemPrompt:'profile-role-unique',color:'green',icon:'book'};
    const patchProfiles=async agentProfiles=>(await trusted.patchDaemonConfig({agentProfiles})).config.agentProfiles;
    assert.deepEqual(await profiles(trusted),[]);
    assert.deepEqual(await patchProfiles([mobileRole]),[mobileRole]);
    const desktopRoles=async ()=>(await call('agentList')).agents;
    const localRole=(await desktopRoles())[0];
    assert(localRole.enabled && localRole.name===mobileRole.name && localRole.prompt===mobileRole.systemPrompt);
    assert.equal(localRole.access,'read-only');
    assert.equal(localRole.profileMode,'read-only');
    await assert.rejects(patchProfiles([{...mobileRole,name:'mutated'},{...mobileRole,id:'second',name:'mutated'}]));
    assert.deepEqual(await profiles(trusted),[mobileRole]);
    await assert.rejects(trusted.patchDaemonConfig({appendSystemPrompt:'not supported'}));
    const otherRole=await call('agentSave',{name:'MacRole',provider:'dsh',model:'large',effort:'high',enabled:true,
        description:'From Mac',prompt:'mac-role-unique',profileMode:'full-access',access:'workspace-write'});
    await until(()=>profileEvents.some(a=>a.some(p=>p.id===otherRole.id && p.systemPrompt==='mac-role-unique')));
    const macProfile=(await profiles(trusted)).find(a=>a.id===otherRole.id);
    assert(macProfile.model==='large' && macProfile.thinkingOptionId==='high' && macProfile.modeId==='full-access');
    await patchProfiles([mobileRole,{...macProfile,name:'Changed on mobile',notes:'New notes'}]);
    const edited=(await desktopRoles()).find(a=>a.id===otherRole.id);
    assert(edited.description==='New notes' && edited.name==='Changed on mobile' && edited.access==='workspace-write');
    await call('agentSave',{...edited,enabled:false});
    assert.deepEqual(await profiles(trusted),[mobileRole]);
    await call('memorySave',{kind:'memory',text:'profile-index-1'});
    await call('memorySave',{kind:'note',text:'[Mobile](memory/mobile.md)\nprofile-reference-unique'});
    writeFileSync(join(root,'memory-probe'),'profile-index-1');
    const probe='profile-memory @memory/mobile.md';
    const phoneChat=await trusted.createAgent({provider:mobileRole.provider,cwd,modeId:mobileRole.modeId,
        systemPrompt:mobileRole.systemPrompt,initialPrompt:probe,clientMessageId:crypto.randomUUID()});
    const transcript=async id=>(await call('history',{id}));
    const replyCount=async (id,count)=>until(async ()=>{
        const page=await transcript(id);
        return page.session.status==='idle' && page.messages.filter(m=>m.role==='assistant').length===count;
    });
    await replyCount(phoneChat.id,1);
    const page=await transcript(phoneChat.id);
    assert.equal(page.session.profileName,mobileRole.name);
    assert(!JSON.stringify(page).includes('profile-role-unique'));
    const macChat=await call('create',{provider:'codex',leadAgent:localRole.id,cwd,title:'From desktop'});
    assert.equal(macChat.profileName,mobileRole.name);
    assert.equal(macChat.mode,'read-only');
    await call('send',{id:macChat.id,text:probe});
    await replyCount(macChat.id,1);
    assert.equal((await trusted.fetchAgentTimeline(macChat.id,{timeout})).entries.at(-1).item.text,'你好');
    await call('agentSave',{...localRole,name:'Renamed',prompt:'profile-replacement'});
    assert.deepEqual(await profiles(trusted),[{...mobileRole,name:'Renamed',systemPrompt:'profile-replacement'}]);
    await patchProfiles([]);
    assert.equal((await desktopRoles()).length,1); // disabled role preserved
    await call('agentDelete',{id:otherRole.id});
    await call('memorySave',{kind:'memory',text:'profile-index-2'});
    writeFileSync(join(root,'memory-probe'),'profile-index-2');
    await trusted.sendAgentMessage(macChat.id,probe,{timeout});
    await replyCount(macChat.id,2);
    await call('send',{id:phoneChat.id,text:probe});
    await replyCount(phoneChat.id,2);
    assert.equal((await trusted.fetchAgentTimeline(phoneChat.id,{timeout})).entries.length,4);
    await trusted.applyAgentConfig(phoneChat.id,{modeId:'full-access',modelId:'small',thinkingOptionId:'low'});
    const changed=(await transcript(phoneChat.id)).session;
    assert(changed.mode==='full-access' && changed.model==='small' && changed.effort==='low');
    await assert.rejects(trusted.applyAgentConfig(phoneChat.id,{modeId:'read-only',modelId:'missing'}));
    assert.equal((await transcript(phoneChat.id)).session.mode,'full-access');
    await call('update',{id:phoneChat.id,mode:'read-only',model:'',effort:''});
    const actual=(await trusted.fetchAgent(phoneChat.id,{timeout})).agent;
    assert(actual.currentModeId==='read-only' && !actual.model && !actual.thinkingOptionId);
    console.log('Bidirectional profile sync, chat configuration, role isolation and fresh global memory with linked note passed');
    assert(flags.workspaceMultiplicity && flags.stableProjectIdentity && flags.projectList &&
        flags.projectAdd && flags.projectCreateDirectory);
    const project = (await sameProjects(trusted)).find(p=>p.projectRootPath===cwd);
    assert.equal((await trusted.addProject('~')).project.projectId,project.projectId);
    const projectEvents=[];
    trusted.subscribeRawMessages(m=>{if (m.type==='workspace_update'||m.type==='project.update') projectEvents.push(m)});
    const workspaces = await trusted.fetchWorkspaces({timeout,subscribe:{}});
    const homeWorkspace=workspaces.entries.find(w=>w.projectId===project.projectId);
    assert(homeWorkspace);
    assert.equal((await trusted.setWorkspaceTitle(homeWorkspace.id,'  目录里的对话  ')).title,'目录里的对话');
    const renamed=await trusted.fetchWorkspace(homeWorkspace.id,{timeout});
    assert.equal(renamed.name,'目录里的对话');
    assert.equal(renamed.title,'目录里的对话');
    await until(()=>projectEvents.some(m=>m.payload.workspace?.id===homeWorkspace.id &&
        m.payload.workspace.title==='目录里的对话'));
    await trusted.setWorkspaceTitle(homeWorkspace.id,null);
    assert.equal((await trusted.fetchWorkspace(homeWorkspace.id,{timeout})).name,homeWorkspace.name);
    await assert.rejects(trusted.setWorkspaceTitle('wks_unknown','test'),/not found/i);
    await assert.rejects(trusted.setWorkspaceTitle(homeWorkspace.id,'invalid\ntitle'),/Invalid workspace/);
    mkdirSync(join(root,'deep','from-mac'),{recursive:true});
    const fromMac = (await call('addDirectory',{path:join(root,'deep','from-mac')})).path;
    await until(()=>projectEvents.some(m=>m.type==='project.update'&&m.payload.project?.projectRootPath===fromMac));
    assert((await sameProjects(trusted)).some(p=>p.projectRootPath===fromMac));
    symlinkSync(tmpdir(), join(root,'escape'));
    for (const path of ['~/escape','~/.private','~/../tmp','relative']) {
        assert.equal((await trusted.addProject(path)).project, null);
    }
    const suggestions = await trusted.getDirectorySuggestions({query:'~/'});
    assert(suggestions.directories.includes(other) && !suggestions.directories.includes(join(cwd,'escape')));
    const added = (await trusted.addProject('~/other')).project;
    assert.equal(added.projectRootPath,other);
    const folder = {parentPath:'~/deep',name:'手机测试 notes'};
    const made = await trusted.createProjectDirectory(folder);
    assert.equal(made.error, null);
    assert.equal((await trusted.createProjectDirectory(folder)).errorCode,'directory_exists');
    assert.equal((await trusted.createProjectDirectory({...folder,name:'../escape'})).errorCode,'invalid_name');
    assert.equal((await trusted.createProjectDirectory({...folder,parentPath:'~/missing-dir'})).errorCode,'parent_directory_not_found');
    assert.equal((await sameProjects(trusted)).length,5);
    const peer=open(renewed.password);
    await peer.connect();
    await sameProjects(peer);
    const onPhone=(await trusted.addProject('~/deep')).project;
    assert.equal(onPhone.projectRootPath,join(cwd,'deep'));
    await sameProjects(peer);
    await peer.close();
    await until(()=>pending.size===1);
    let retained;
    for (const [target,actual] of [[project,cwd],[added,other],[made.project,join(cwd,'deep',folder.name)]]) {
        const source={kind:'directory',path:target.projectRootPath,projectId:target.projectId};
        const idempotencyKey=crypto.randomUUID();
        const result=await trusted.createWorkspace({source,idempotencyKey,agent:{
            config:{provider:'codex',cwd:source.path},initialPrompt:'full',clientMessageId:crypto.randomUUID()
        }});
        assert.equal(result.error, null);
        const {workspace,agent}=result;
        assert.equal(workspace.workspaceDirectory,actual);
        assert.equal(agent.cwd,actual);
        if (target===project) retained={agent:agent.id,workspace:workspace.id};
        assert.equal(agent.workspaceId,workspace.id);
        assert.equal(agent.currentModeId,'full-access');
        assert.equal((await trusted.fetchWorkspace(workspace.id,{timeout})).id,workspace.id);
        assert.equal((await trusted.createWorkspace({source,idempotencyKey})).workspace.id,workspace.id);
        const filtered = await trusted.fetchAgents({timeout,filter:{workspaceId:workspace.id}});
        assert.deepEqual(filtered.entries.map(e=>e.agent.id),[agent.id]);
        await until(async () => (await call('history',{id:agent.id})).messages.some(m=>m.text==='你好'));
        await done(agent.id);
        assert.equal((await trusted.fetchAgentTimeline(agent.id,{timeout})).entries.at(-1).item.text,'你好');
    }
    await trusted.setWorkspaceTitle(retained.workspace,'手机侧栏工作区');
    await trusted.updateAgent(retained.agent,{name:'手机会话名'});
    assert.equal((await call('state')).sessions.find(s=>s.id===retained.agent).title,'手机会话名');
    assert.equal((await trusted.fetchWorkspace(retained.workspace,{timeout})).name,'手机侧栏工作区');
    console.log('Workspace rename, sidebar updates, reset and independent agent name passed');
    console.log('Mobile project selection, creation, scoped workspaces, first turn and retries passed');
    assert(flags.workspaceArchiveUndo && flags.workspaceRecovery && flags.workspaceArchiveList);
    const stateOf=async key=>(await call('state')).sessions.find(s=>s.id===key);
    const source={kind:'directory',path:cwd,projectId:project.projectId};
    const addSpace=async title=>(await trusted.createWorkspace({source,title,idempotencyKey:crypto.randomUUID()})).workspace;
    const spaceIDs=async ()=>(await trusted.fetchWorkspaces({timeout})).entries.map(w=>w.id).sort();
    const existingSpaces=await spaceIDs();
    const fromDesktop=await create(cwd,'full-access');
    assert.equal((await trusted.fetchAgent(fromDesktop.id,{timeout})).agent.workspaceId,homeWorkspace.id);
    assert.notEqual(homeWorkspace.id,retained.workspace);
    const independent=await trusted.createAgent({provider:'codex',cwd,workspaceId:retained.workspace,title:'archive earlier'});
    assert.notEqual(independent.id,retained.agent);
    const chats=await trusted.fetchAgents({timeout,filter:{workspaceId:retained.workspace}});
    assert.deepEqual(chats.entries.map(e=>e.agent.id).sort(),[independent.id,retained.agent].sort());
    assert.equal((await call('history',{id:independent.id})).messages.length,0);
    assert((await call('history',{id:retained.agent})).messages.length>0);
    assert.equal((await stateOf(independent.id)).cwd,cwd);
    assert.deepEqual(await spaceIDs(),existingSpaces);
    console.log('Desktop creates in the directory workspace, mobile adds independent chats to an explicit workspace');
    await trusted.archiveAgent(independent.id);
    const tied=await trusted.createAgent({provider:'codex',cwd,workspaceId:retained.workspace,title:'undo with workspace'});
    const observer=open(renewed.password);
    await observer.connect();
    const notices=[];
    observer.subscribeRawMessages(msg=>notices.push(msg));
    await observer.fetchWorkspaces({timeout,subscribe:{}});
    await observer.fetchAgents({timeout,subscribe:{}});
    const archiveResult=await trusted.archiveWorkspace(retained.workspace);
    assert(!archiveResult.error && archiveResult.archivedAt && archiveResult.removedDirectory===false);
    assert.equal((await trusted.archiveWorkspace(retained.workspace)).archivedAt,archiveResult.archivedAt);
    assert((await trusted.archiveWorkspace('wks_unknown')).error);
    await until(()=>notices.some(m=>m.type==='workspace_update'&&m.payload.kind==='remove'&&m.payload.id===retained.workspace));
    await until(()=>notices.some(m=>m.type==='agent_update'&&m.payload.kind==='remove'&&m.payload.agentId===tied.id));
    assert.equal(await trusted.fetchWorkspace(retained.workspace,{timeout}),null);
    assert((await stateOf(retained.agent)).archived && (await stateOf(tied.id)).archived);
    assert(!(await stateOf(id)).archived);
    assert((await trusted.fetchWorkspace(homeWorkspace.id,{timeout})).id===homeWorkspace.id);
    await assert.rejects(trusted.createAgent({provider:'codex',cwd,workspaceId:retained.workspace}),/archived/);
    assert.equal((await trusted.inspectWorkspaceRecovery(retained.workspace)).kind,'recoverable');
    const lookupArchive=async (phone,key)=>(await phone.listArchivedWorkspaces({limit:5,workspaceId:key})).workspaces;
    assert.equal((await lookupArchive(trusted,retained.workspace))[0].name,'手机侧栏工作区');
    assert((await trusted.listArchivedWorkspaces({limit:5,query:'手机会话名'})).workspaces[0].agents.some(a=>a.id===retained.agent));
    await trusted.undoWorkspaceArchive(retained.workspace);
    await until(()=>notices.some(m=>m.type==='workspace_update'&&m.payload.workspace?.id===retained.workspace));
    assert(!(await stateOf(tied.id)).archived && !(await stateOf(retained.agent)).archived);
    assert((await stateOf(independent.id)).archived);
    await observer.close();
    await until(()=>pending.size===1);
    const testSpace=await addSpace('临时工作区');
    const archivedChat=await trusted.createAgent({provider:'codex',cwd,workspaceId:testSpace.id});
    await trusted.sendAgentMessage(archivedChat.id,'steer-hold',{timeout});
    await until(async()=>(await call('history',{id:archivedChat.id})).messages.some(m=>m.text==='before'));
    assert.match((await trusted.archiveWorkspace(testSpace.id,undefined,{force:true})).error,/BUSY/);
    await trusted.cancelAgent(archivedChat.id);
    await done(archivedChat.id);
    const sentinel=join(cwd,'untouched.txt');
    writeFileSync(sentinel,'keep');
    const testArchive=await trusted.archiveWorkspace(testSpace.id);
    await call('restoreWorkspace',testArchive);
    assert(!(await stateOf(archivedChat.id)).archived);
    await trusted.archiveWorkspace(testSpace.id);
    await assert.rejects(call('deleteWorkspace',testArchive),/STALE/);
    const again=(await call('workspaceArchives')).workspaces.find(w=>w.workspaceId===testSpace.id);
    await call('deleteWorkspace',again);
    assert.equal((await lookupArchive(trusted,testSpace.id)).length,0);
    await assert.rejects(trusted.restoreWorkspace(testSpace.id),/not found/);
    assert((await stateOf(archivedChat.id)).archived);
    assert.equal(readFileSync(sentinel,'utf8'),'keep');
    const homeResult=await trusted.archiveWorkspace(homeWorkspace.id);
    assert(!homeResult.error && (await stateOf(id)).archived && !(await stateOf(retained.agent)).archived);
    await trusted.restoreWorkspace(homeWorkspace.id);
    assert(!(await stateOf(id)).archived);
    const empty=await addSpace('跨重启测试');
    assert(!(await trusted.archiveWorkspace(empty.id)).error);
    const withHistory=await addSpace('保留归档和独立历史');
    const kept=await trusted.createAgent({provider:'codex',cwd,workspaceId:withHistory.id});
    const own=await trusted.createAgent({provider:'codex',cwd,workspaceId:withHistory.id});
    await trusted.archiveAgent(own.id);
    assert(!(await trusted.archiveWorkspace(withHistory.id)).error);
    const pageOne=await trusted.listArchivedWorkspaces({limit:1});
    assert(pageOne.hasMore && pageOne.workspaces.length===1);
    const {workspaceId,archivedAt}=pageOne.workspaces[0];
    const pageTwo=await trusted.listArchivedWorkspaces({limit:1,before:{workspaceId,archivedAt}});
    assert.equal(pageTwo.workspaces.length,1);
    assert.notEqual(pageTwo.workspaces[0].workspaceId,workspaceId);
    console.log('Workspace archive, undo, restore, member isolation, idle guards, cross-client sync and safe removal passed');
    const extraWorkspace = (await trusted.fetchWorkspaces({timeout})).entries.find(w=>w.projectId===made.project.projectId);
    assert(extraWorkspace);
    await assert.rejects(trusted.createAgent({provider:'codex',cwd,workspaceId:extraWorkspace.id}),/disabled/);
    const another=await trusted.createAgent({provider:'codex',cwd:extraWorkspace.workspaceDirectory,workspaceId:extraWorkspace.id});
    assert.equal(another.workspaceId,extraWorkspace.id);
    renameSync(extraWorkspace.workspaceDirectory,extraWorkspace.workspaceDirectory+' moved');
    symlinkSync(tmpdir(),extraWorkspace.workspaceDirectory);
    await sameProjects(trusted);
    await assert.rejects(trusted.fetchAgent(another.id,{timeout}),/disabled/);
    assert.equal((await trusted.addProject(made.project.projectRootPath)).project,null);
    await until(async()=>!(await call('state')).sessions.some(s=>s.cwd===extraWorkspace.workspaceDirectory&&['running','waiting','queued'].includes(s.status)));
    const removed=await trusted.removeProject(made.project.projectId);
    assert(removed.removedWorkspaceIds.includes(extraWorkspace.id));
    assert(!(await sameProjects(trusted)).some(p=>p.projectId===made.project.projectId));
    await until(()=>projectEvents.some(m=>m.type==='workspace_update' && m.payload.kind==='remove' &&
        m.payload.subscriptionId===workspaces.subscriptionId && m.payload.id===extraWorkspace.id));
    await until(()=>projectEvents.some(m=>m.type==='project.update' && m.payload.kind==='remove' &&
        m.payload.projectId===made.project.projectId));
    console.log('Cross-project binding and replaced directory checks passed');
    const privateChat = await trusted.fetchAgent(blocked.id, {timeout});
    assert.equal(privateChat.agent.currentModeId,'full-access');
    const updates = [];
    await trusted.subscribeAgentTimeline(blocked.id, msg => updates.push(msg.payload)).ready;
    await trusted.sendAgentMessage(blocked.id, 'full', {timeout});
    await until(() => updates.some(msg => msg.event?.type === 'turn_completed'));
    const history = await trusted.fetchAgentTimeline(blocked.id, {timeout});
    assert.equal(history.entries.at(-1).item.text, '你好');
    // A second, isolated desktop connects through the same encrypted relay as
    // the phone. No local session, profile or credential is imported by it.
    const laptop = join(root,'laptop');
    mkdirSync(laptop);
    const hostEvents=[];
    let viewer=launch(laptop,hostEvents);
    const hub=(action,opts)=>call(action,opts,viewer);
    const list=()=>hub('hostList');
    const stopViewer=async()=>{
        const stopped=once(viewer,'exit');
        viewer.stdin.end();
        await stopped;
    };
    try {
        assert.equal((await list()).active,'local');
        await assert.rejects(hub('hostRename',{id:'local',name:'Bad'}));
        await assert.rejects(hub('hostAdd',{name:'Invalid',address:'ws://example.com:6767'}));
        const address=renewed.offer;
        const password=renewed.password;
        const added=await hub('hostAdd',{name:'Work',address});
        const host=added.hosts[1].id;
        const onServer=(action,opts={})=>hub(action,{...opts,_host:host});
        await until(async()=>(await list()).hosts[1].error==='AI_HOST_PASSWORD_REQUIRED');
        assert.equal((await list()).hosts[1].status,'auth');
        await hub('hostEdit',{id:host,name:'Work',address,password:'incorrect'});
        await until(async()=>(await list()).hosts[1].error==='AI_HOST_AUTH');
        assert.equal((await list()).hosts[1].status,'auth');
        await assert.rejects(hub('hostSwitch',{id:host}),/OFFLINE/);
        await hub('hostEdit',{id:host,name:'Work',address,password});
        await until(async()=>(await list()).hosts[1].connected);
        assert((await list()).hosts[1].latencyMs>=1);
        await hub('hostRename',{id:host,name:'测试 Mac'});
        const file=join(laptop,'data','hosts.json');
        assert.equal(statSync(file).mode&0o777,0o600);
        assert.equal((await list()).active,'local');
        await assert.rejects(onServer('state'),/HOST_CHANGED/);
        await hub('hostSwitch',{id:host});
        await assert.rejects(hub('hostDelete',{id:host}),/ACTIVE/);
        await assert.rejects(hub('state',{_host:'local'}),/HOST_CHANGED/);
        const remote=await onServer('state');
        assert(remote.groups.some(g=>g.cwd===cwd));
        assert(remote.providers.some(p=>p.id==='codex'));
        assert(remote.sessions.some(s=>s.id===blocked.id));
        const sharedTeam = await call('create',{cwd,provider:'codex',agents:[],temporary:[{provider:'dsh',model:'large'}]});
        const sharedSnapshot = (await trusted.fetchAgent(sharedTeam.id,{timeout})).agent;
        assert.deepEqual(sharedSnapshot.labels,{'lightningtext.team':'true'});
        await until(async () => (await onServer('state')).sessions.some(s=>s.id===sharedTeam.id && s.teamed));
        assert(!remote.sessions.find(s=>s.id===blocked.id).teamed);
        console.log('Remote team icon flag without team roster passed');
        for (const provider of ['codex','dsh','dsh-desktop','qoder','antigravity']) {
            const p=remote.providers.find(p=>p.id===provider);
            assert.equal(p.defaultChatMode,'full-access');
            const created=await onServer('create',{cwd,provider,title:'Remote defaults'});
            assert.equal(created.mode,'full-access');
            assert.equal((await trusted.fetchAgent(created.id,{timeout})).agent.currentModeId,'full-access');
        }
        const limited=await onServer('create',{cwd,provider:'codex',mode:'read-only'});
        assert.equal((await trusted.fetchAgent(limited.id,{timeout})).agent.currentModeId,'read-only');
        console.log('Remote desktop Full Access defaults and explicit read-only override passed');
        const prefs={codex:{model:'small',hidden:true,byModel:{small:{effort:'low'}}}};
        const savedPrefs=await onServer('harnessSettings',{items:prefs,revision:remote.harnessSettings.revision});
        assert.deepEqual((await onServer('state')).harnessSettings.items,prefs);
        await assert.rejects(onServer('harnessSettings',{items:{},revision:0}),/DEFAULTS_CHANGED/);
        await patchProfiles([mobileRole]);
        const role=(await onServer('agentList')).agents.find(a=>a.id===mobileRole.id);
        assert.equal(role.name,mobileRole.name);
        await onServer('agentSave',{...role,name:'Remote review'});
        assert.equal((await profiles(trusted))[0].name,'Remote review');
        const chat=await onServer('create',{cwd,provider:'codex',leadAgent:role.id,title:'Started on laptop'});
        assert.equal(chat.profileName,'Remote review');
        await onServer('send',{id:chat.id,text:probe});
        await replyCount(chat.id,1);
        await until(()=>hostEvents.some(e=>e._host===host && e.type==='done' && e.id===chat.id));
        const read=()=>onServer('history',{id:chat.id});
        assert.equal((await read()).messages.at(-1).text,'你好');
        await onServer('update',{id:chat.id,mode:'full-access',model:'small',effort:'low'});
        const saved=(await trusted.fetchAgent(chat.id,{timeout})).agent;
        assert(saved.currentModeId==='full-access' && saved.model==='small');
        await onServer('update',{id:chat.id,mode:'read-only',model:'',effort:''});
        await trusted.sendAgentMessage(chat.id,probe,{timeout});
        await replyCount(chat.id,2);
        assert.equal((await read()).messages.length,4);
        // Host-scoped schedule management using the official mobile client,
        // a second desktop and the local helper. Only fake providers can run.
        const plan=(op,opts={})=>onServer('schedule',{op,...opts});
        const cadence={type:'every',everyMs:3600000};
        const job=await plan('create',{name:'Hourly',target:{type:'agent',agentId:chat.id},prompt:probe,cadence});
        const scheduleId=job.schedule.id;
        const args={id:scheduleId};
        const listed=async()=>(await trusted.scheduleList()).schedules.find(j=>j.id===scheduleId);
        assert.equal((await listed()).status,'active');
        assert.deepEqual((await plan('logs',{scheduleId})).runs,[]);
        assert.equal((await trusted.schedulePause(args)).schedule.status,'paused');
        await assert.rejects(plan('update',{scheduleId,name:'Stale',expectedUpdatedAt:job.schedule.updatedAt}),/CONFLICT/);
        const changed=await plan('update',{scheduleId,name:'New name',maxRuns:1,
            cadence:{type:'cron',expression:'0 3 1 7 *',timezone:'Asia/Shanghai'}});
        assert.equal(changed.schedule.cadence.timezone,'Asia/Shanghai');
        assert.equal((await trusted.scheduleInspect(args)).schedule.name,'New name');
        await plan('resume',{scheduleId});
        assert.equal((await listed()).status,'active');
        await call('update',{id:chat.id,draft:'do not erase this user draft'});
        assert.equal((await trusted.scheduleRunOnce(args)).error,null);
        await replyCount(chat.id,3);
        const finalJob=(await plan('inspect',{scheduleId})).schedule;
        assert.equal(finalJob.status,'completed');
        assert.equal(finalJob.runs[0].output,'你好');
        assert.equal((await transcript(chat.id)).session.draft,'do not erase this user draft');
        await plan('delete',{scheduleId});
        assert.equal(await listed(),undefined);
        const created=await trusted.scheduleCreate({name:'A new chat',cadence,target:{type:'new-agent',
            config:{cwd,provider:'codex',modeId:'read-only',archiveOnFinish:true}},prompt:'revert',runOnCreate:false,maxRuns:1});
        assert(!created.error && created.schedule);
        const fresh={id:created.schedule.id};
        await trusted.scheduleRunOnce(fresh);
        await until(async()=>(await trusted.scheduleInspect(fresh)).schedule.status==='completed');
        const last=(await trusted.scheduleLogs(fresh)).runs[0];
        assert.equal(last.status,'succeeded');
        assert.equal((await transcript(last.agentId)).session.archived,true);
        assert.equal((await trusted.scheduleDelete(fresh)).scheduleId,fresh.id);
        assert.deepEqual((await plan('list')).schedules,[]);
        assert(hostEvents.some(e=>e.type==='schedules' && e._host===host));
        console.log('Paseo schedules, conflict handling, global memory, new chats, draft preservation and run logs passed');
        const mobileUsage=[];
        trusted.subscribeRawMessages(({type,payload})=>{
            if(payload?.agentId!==chat.id) return;
            if(type==='agent_status' && payload.info.lastUsage) mobileUsage.push(payload.info.lastUsage);
            if(type==='agent_stream' && payload.event.type==='turn_completed') mobileUsage.push(payload.event.usage);
        });
        await trusted.sendAgentMessage(chat.id,'compact-test',{timeout});
        const compactEvents=()=>hostEvents.filter(e=>e.type==='compaction' && e._host===host && e.id===chat.id);
        await until(()=>compactEvents().length>0);
        assert((await read()).compacting);
        await until(()=>compactEvents().length===2);
        assert.deepEqual(compactEvents().map(e=>e.active),[true,false]);
        await replyCount(chat.id,4);
        await until(()=>hostEvents.some(e=>e._host===host && e.id===chat.id && e.type==='usage' && e.used===1024 && e.size===65536));
        await until(()=>mobileUsage.length===2);
        const tokens={contextWindowUsedTokens:1024,contextWindowMaxTokens:65536};
        assert.deepEqual(mobileUsage,[tokens,tokens]);
        assert.deepEqual((await trusted.fetchAgent(chat.id,{timeout})).agent.lastUsage,tokens);
        const afterCompact=await read();
        assert.equal(afterCompact.session.used,1024);
        assert.equal(afterCompact.session.size,65536);
        assert(!afterCompact.compacting && afterCompact.messages.every(m=>m.text!=='compaction'));
        console.log('Paseo streamed compaction start, reattach and completion passed');
        await onServer('update',{id:chat.id,archived:true});
        await until(async()=>(await onServer('state')).sessions.find(s=>s.id===chat.id)?.archived);
        await onServer('update',{id:chat.id,archived:false});
        assert(!(await transcript(chat.id)).session.archived);
        await onServer('agentDelete',{id:role.id});
        assert.deepEqual(await profiles(trusted),[]);
        const remotePins=async()=>{
            const rows=(await onServer('state')).sessions;
            assert(rows.every((s,i)=>!i || rows[i-1].updated>=s.updated));
            return rows.filter(s=>s.pinned).sort((a,b)=>a.pinRank-b.pinRank).map(s=>s.id);
        };
        await onServer('update',{id:chat.id,pinned:true});
        await onServer('update',{id:blocked.id,pinned:true});
        assert.deepEqual(await remotePins(),[blocked.id,chat.id]);
        await onServer('movePin',{id:chat.id,target:blocked.id,after:false});
        assert.deepEqual(await remotePins(),[chat.id,blocked.id]);
        await stopViewer();
        viewer=launch(laptop,hostEvents);
        assert.equal((await list()).active,host);
        await until(async()=>(await list()).hosts[1].connected);
        assert.equal((await list()).hosts[1].name,'测试 Mac');
        assert((await onServer('state')).sessions.some(s=>s.id===chat.id));
        assert.deepEqual((await onServer('state')).harnessSettings,savedPrefs);
        assert.deepEqual(await remotePins(),[chat.id,blocked.id]);
        await onServer('update',{id:blocked.id,pinned:false});
        await onServer('delete',{id:chat.id});
        assert.deepEqual(await remotePins(),[]);
        console.log('Host pin order, restart, removal and recent activity order passed');
        await hub('hostSwitch',{id:'local'});
        assert.deepEqual((await hub('state',{_host:'local'})).sessions,[]);
        assert.deepEqual((await hub('state',{_host:'local'})).harnessSettings.items,{});
        assert.deepEqual((await hub('agentList',{_host:'local'})).agents,[]);
        await assert.rejects(onServer('send',{id:chat.id,text:'stale'}),/HOST_CHANGED/);
        assert.equal((await hub('hostDelete',{id:host})).hosts.length,1);
        assert(!JSON.stringify(hostEvents).includes(password) && !JSON.stringify(hostEvents).includes(address));
        assert(!readFileSync(file,'utf8').includes(password));
        console.log('Paseo Host client pairing, routing, agent and chat sync, restart and isolation passed');
    } finally { await stopViewer(); }
    await call('remoteStop');
    await until(() => !pending.size);
    const offline = (await call('workspaceArchives')).workspaces;
    assert(offline.some(w=>w.workspaceId===withHistory.id) && offline.some(w=>w.workspaceId===empty.id));
    assert.equal((await call('remoteStatus')).status,'off');
    console.log('Credential rotation, explicit Full Access, subscription and revocation passed');
    {
        // Use a disposable profile and loopback endpoint for every restart.
        const data=join(root,'data');
        const credentials=()=>readdirSync(data).filter(f=>/^paseo-.*\.bin$/.test(f));
        assert.deepEqual(credentials(),[]);
        const grant = {scope,relay:endpoint,remember:true,fullAccess:true};
        const restart=async (crash=false)=>{
            if(crash)helper.kill('SIGKILL');
            else helper.stdin.end();
            await once(helper,'exit');
            helper=launch();
            await until(async()=>!(await call('remoteStatus',{publicOnly:true})).restoring);
        };
        const ready=async()=>until(async()=>(await call('remoteStatus',{publicOnly:true})).status==='ready');
        try {
            const saved = await call('remoteStart',grant);
            assert(saved.remembered && !saved.reused);
            assert.equal(credentials().length,1);
            const credential=join(data,credentials()[0]);
            const savedFile=readFileSync(credential);
            assert.equal(statSync(data).mode&0o777,0o700);
            assert.equal(statSync(credential).mode&0o777,0o600);
            assert.equal(statSync(credential).nlink,1);
            await assert.rejects(call('remoteForget',grant), /AI_BUSY/);
            const marker=join(data,'paseo-server.enabled');
            assert.equal(statSync(marker).size,0);
            const stopped=await call('remoteStop');
            assert(stopped.savedFullAccess && !stopped.autoResume && !stopped.restoring);
            assert(!readdirSync(data).includes('paseo-server.enabled'));
            await call('serviceSettings',{keepAlive:true});
            await restart();
            const stillOff=await call('remoteStatus',{publicOnly:true});
            assert(stillOff.status==='off' && !stillOff.autoResume && stillOff.savedFullAccess);
            await assert.rejects(call('remoteStart',{scope,resumeSaved:true,fullAccess:false}),/AI_INVALID_REQUEST/);
            await call('serviceSettings',{keepAlive:false});
            const boot=await call('remoteStart',{scope,resumeSaved:true,fullAccess:true,publicOnly:true});
            assert(boot.autoResume && boot.reused && !boot.offer && !boot.qr && !boot.password);
            await restart();
            await ready();
            assert.equal((await call('remoteStatus')).password,saved.password);
            assert(readFileSync(credential).equals(savedFile));
            assert.equal((await call('serviceSettings')).keepAlive,false);
            await call('remoteStop');
            console.log('Persistent server, independent startup, explicit stop and same-grant restart passed');
            const onceOnly = await call('remoteStart',{...grant,remember:false});
            assert(!onceOnly.remembered && !onceOnly.reused && onceOnly.offer!==saved.offer && onceOnly.password!==saved.password);
            await restart();
            assert.equal((await call('remoteStatus')).status,'off');
            const resumed = await call('remoteStart',grant);
            assert(resumed.reused && !resumed.qr && !resumed.password);
            await until(async () => (await call('remoteStatus',{publicOnly:true})).status === 'ready');
            for (const file of readdirSync(join(root,'data'),{withFileTypes:true})) {
                if(!file.isFile() || join(data,file.name)===credential) continue;
                const contents=readFileSync(join(root,'data',file.name));
                assert(!contents.includes(saved.password)&&!contents.includes(saved.offer));
            }
            assert(readFileSync(credential).equals(savedFile));
            assert.equal(credentials().length,1);
            console.log('Private local credential, no SQLite secrets, unchecked pairing stays temporary');
            assert.equal((await call('serviceSettings')).keepAlive,false);
            assert((await call('serviceSettings',{keepAlive:true})).keepAlive);
            const persistedArchive=await call('workspaceArchives');
            assert(persistedArchive.workspaces.some(w=>w.workspaceId===empty.id));
            await restart(true);
            await ready();
            assert.deepEqual(await service(),{keepAlive:true,sleepMode:'sharing',acOnly:false,sleepStatus:'active'});
            assert((await call('serviceSettings')).keepAlive);
            const visibleAgain=await call('remoteStatus',{publicOnly:true});
            assert(visibleAgain.reused&&visibleAgain.fullAccess&&visibleAgain.remembered&&!visibleAgain.password&&!visibleAgain.qr);
            assert.equal((await call('serviceSettings',{keepAlive:false})).keepAlive,false);
            const current = await call('remoteStatus');
            assert(current.offer===saved.offer && current.password===saved.password);
            offer=parseConnectionOfferFromUrl(saved.offer);
            const reconnected=open(saved.password);
            await reconnected.connect();
            await reconnected.ping({timeoutMs:timeout});
            assert((await stateOf(kept.id)).archived);
            assert((await stateOf(own.id)).archived);
            await reconnected.restoreWorkspace(withHistory.id);
            assert(!(await stateOf(kept.id)).archived);
            assert((await stateOf(own.id)).archived);
            await reconnected.archiveWorkspace(withHistory.id);
            await reconnected.deleteAgent(kept.id);
            await reconnected.restoreWorkspace(withHistory.id);
            assert.equal(await stateOf(kept.id),undefined);
            assert((await stateOf(own.id)).archived);
            assert.equal((await lookupArchive(reconnected,empty.id)).length,1);
            await reconnected.restoreWorkspace(empty.id);
            assert.equal((await reconnected.fetchWorkspace(empty.id,{timeout})).id,empty.id);
            assert((await sameProjects(reconnected)).some(p=>p.projectId===onPhone.projectId));
            assert.equal((await reconnected.fetchAgent(retained.agent,{timeout})).agent.workspaceId,retained.workspace);
            assert.equal((await reconnected.fetchWorkspace(retained.workspace,{timeout})).projectId,project.projectId);
            assert.equal((await reconnected.fetchWorkspace(retained.workspace,{timeout})).title,'手机侧栏工作区');
            assert.equal((await reconnected.fetchAgent(retained.agent,{timeout})).agent.title,'手机会话名');
            await reconnected.setWorkspaceTitle(retained.workspace,'   ');
            assert.equal((await reconnected.fetchWorkspace(retained.workspace,{timeout})).title,null);
            console.log('Shared SQLite projects, desktop and mobile changes and restart persistence passed');
            await call('remoteStop');
            await sleep('idle');
            await sleep('idle',{sleepMode:'off',acOnly:true});
            await until(() => !pending.size);
            for (const scope of [{...grant,fullAccess:false}]) {
                const isolated=await call('remoteStart',scope);
                assert.equal(credentials().length,2);
                assert(!isolated.reused && isolated.password!==saved.password && isolated.offer!==saved.offer);
                await restart();
                await ready();
                const restored=await call('remoteStatus');
                assert(!restored.fullAccess && restored.reused && restored.password===isolated.password);
                assert.equal((await call('serviceSettings')).keepAlive,false);
                await call('remoteStop');
            }
            console.log('Auto reconnect after crash, persisted background option, restricted grant and explicit stop passed');
            assert((await call('remoteForget',grant)).forgotten);
            assert.equal(credentials().length,1);
            const replaced=await call('remoteStart',grant);
            assert(!replaced.reused && replaced.password!==saved.password && replaced.offer!==saved.offer);
            await call('remoteStop');
            await call('remoteForget',grant);
            await restart();
            assert.equal((await call('remoteStatus')).status,'off');
            const damaged=await call('remoteStart',grant);
            assert(!damaged.reused);
            writeFileSync(credential,'corrupt');
            await restart();
            const invalid=await call('remoteStatus',{publicOnly:true});
            assert.equal(invalid.status,'off');
            assert.equal(invalid.restoreError,'AI_PAIRING_INVALID');
            await assert.rejects(call('remoteStart',grant),/AI_PAIRING_INVALID/);
            assert.equal(readFileSync(credential,'utf8'),'corrupt');
            rmSync(credential);
            await restart();
            const missing=await call('remoteStatus',{publicOnly:true});
            assert.equal(missing.status,'off');
            assert.equal(missing.restoreError,'AI_PAIRING_MISSING');
            assert.equal(credentials().length,1);
            console.log('Local pairing restart, encrypted reconnect, scope separation, corruption, missing file and forget passed');
        } finally {
            await call('remoteStop');
            for (const scope of [grant,{...grant,fullAccess:false}]) {
                await call('remoteForget',scope);
                assert.equal((await call('remoteForget',scope)).forgotten,false);
            }
            assert.deepEqual(credentials(),[]);
        }
    }
} finally {
    for (const client of clients) await client.close();
    helper.stdin.end();
    for (const socket of relay.clients) socket.terminate();
    relay.close();
    if (helper.exitCode === null) await once(helper, 'exit');
    rmSync(root, {recursive:true, force:true});
}
