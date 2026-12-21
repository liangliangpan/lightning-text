// Offline interoperability test with the actual Paseo SDK. See ../aihub/README.md.
import { parseConnectionOfferFromUrl } from '@getpaseo/protocol/connection-offer';
import { assertPluginCompatibility } from '@getpaseo/protocol/plugin-requirements';
import { DaemonClient } from '@getpaseo/client/internal/daemon-client';
import { WebSocketServer } from 'ws';
import { spawn, execFileSync } from 'node:child_process';
import { openSync, closeSync, mkdtempSync, mkdirSync, statSync, symlinkSync, renameSync, readFileSync, readdirSync, writeFileSync, rmSync } from 'node:fs';
import { join, resolve } from 'node:path';
import { tmpdir } from 'node:os';
import { once } from 'node:events';
import { createInterface } from 'node:readline';
import { setTimeout as delay } from 'node:timers/promises';
import { createHash } from 'node:crypto';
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
const controls = new Map();
const pending = new Map();
const frames = [];
let delayRepliesFrom;
relay.on('connection', (socket, request) => {
    const query = new URL(request.url, 'ws://localhost').searchParams;
    const key = query.get('connectionId');
    const server = query.get('serverId');
    assert(!request.headers.authorization);
    assert.equal(query.get('v'), '2');
    socket.on('error', () => {});
    if (!key && query.get('role') === 'server') {
        controls.set(server,socket);
        socket.send(JSON.stringify({ type: 'sync', connectionIds: [] }));
        return;
    }
    assert(key);
    const control = controls.get(server);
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
            // Hold the primary's replies on the wire so the forwarding
            // helper must actually handle a full window of concurrent RPCs.
            const send = () => pair.client.send(data, {binary});
            if (server === delayRepliesFrom) setTimeout(send, 60);
            else send();
        });
        socket.on('close', () => pair.client.close());
        for (const [data, binary] of pair.queue) socket.send(data, {binary});
    }
});
writeFileSync(join(root, 'codex'), '#!/bin/sh\nexec /usr/bin/python3 -B "$FIXTURE" --fake "$@"\n', {mode: 0o700});
execFileSync('/usr/bin/python3', ['-B', '-c',
    'import runpy,sys,pathlib;f=runpy.run_path(sys.argv[1]);p=pathlib.Path(sys.argv[2]);f["install_acp"](p);f["install_bridges"](p)', fixture, root]);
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
    const open = (password, metadata={}, endpointOffer=offer) => {
        const url = 'ws://' + endpoint + '/ws?serverId=' + endpointOffer.serverId +
                    '&role=client&v=2&connectionId=' + crypto.randomUUID();
        const client = new DaemonClient({
            url, clientId:crypto.randomUUID(), clientType:'mobile', password,...metadata,
            e2ee:{ enabled:true, daemonPublicKeyB64:endpointOffer.daemonPublicKeyB64, minimumMode:'protected' },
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
    assert.equal(client.getLastServerInfoMessage().features.workspacePinning,false);
    const limitedSpace=(await client.fetchWorkspaces({timeout})).entries[0];
    await assert.rejects(client.setWorkspacePinned(limitedSpace.id,true),/disabled/);
    assert.equal((await client.fetchWorkspace(limitedSpace.id,{timeout})).pinnedAt,null);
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
    assert(!(await client.getProvidersSnapshot({timeout})).entries.some(p=>p.provider==='pi'));
    assert((await client.getProvidersSnapshot({timeout})).entries.some(p => p.provider === 'codex'));
    console.log('Workspace, restricted session list and provider snapshot passed');
    await assert.rejects(client.listDirectory(cwd,'.'),/AI_FILE_ACCESS/);
    assert.equal((await client.getCheckoutStatus(cwd)).error.code,'NOT_ALLOWED');
    assert.equal((await client.getCheckoutDiff(cwd,{mode:'uncommitted'})).error.code,'NOT_ALLOWED');
    const padId='lightningtext-scratchpad';
    await assert.rejects(client.getPluginCatalog());
    await assert.rejects(client.invokePluginRpc(padId,'scratchpad',{op:'get'}));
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
    const codexTools=await client.createAgent({...config,idempotencyKey:crypto.randomUUID()});
    await client.sendAgentMessage(codexTools.id,'live steps',{timeout});
    await until(async()=>(await call('history',{id:codexTools.id})).messages.at(-1)?.text==='Last answer');
    const codexPage=await client.fetchAgentTimeline(codexTools.id,{timeout,projection:'projected'});
    const commands=codexPage.entries.filter(e=>e.item.type==='tool_call');
    assert.equal(commands.length,1);
    assert.deepEqual(commands[0].item.detail,{type:'shell',command:'run check',output:'check ok',exitCode:0});
    assert(!JSON.stringify(codexPage.entries).includes('private-fixture'));
    await done(codexTools.id);
    await client.deleteAgent(codexTools.id);
    console.log('Codex shell details, exit code and private stream exclusion passed');
    await call('stats', {refresh:true});
    for (const provider of ['dsh','dsh-desktop','antigravity','qoder']) {
        await until(async () => (await call('stats')).providers.find(p => p.id === provider)?.models?.includes('large'));
        const options = {provider,cwd,model:'large'};
        if (!['dsh','dsh-desktop'].includes(provider)) options.modeId = 'plan';
        if (provider !== 'qoder') options.thinkingOptionId = 'high';
        const chat = await client.createAgent(options);
        await client.sendAgentMessage(chat.id,'revert',{timeout});
        await until(async () => (await call('history',{id:chat.id})).messages.some(m => m.text === 'verified revert'));
        await done(chat.id);
        events.length=0;
        await client.sendAgentMessage(chat.id,'tool-details',{timeout});
        await until(async () => (await call('history',{id:chat.id})).messages.some(m=>m.text==='File checked'));
        await until(()=>events.some(m=>m.payload?.event?.item?.text==='File checked'));
        const live=events.filter(m=>m.type==='agent_stream' && m.payload.event.type==='timeline')
            .map(m=>m.payload.event.item);
        const calls=live.filter(m=>m.type==='tool_call');
        assert.deepEqual(calls.map(c=>c.status),['running','running','completed','failed']);
        assert.equal(calls[0].callId,calls[3].callId);
        assert.equal(calls[1].callId,calls[2].callId);
        assert.notEqual(calls[0].callId,calls[1].callId);
        assert.equal(calls[2].detail.output,'result-1\nresult-2');
        assert.equal(calls[3].error,'missing file');
        assert(!JSON.stringify(live).includes('private-thought'));
        assert(!live.some(i=>i.aiHubRole || i.text?.includes('↳')));
        const projected=await client.fetchAgentTimeline(chat.id,{timeout,projection:'projected'});
        const tools=projected.entries.filter(e=>e.item.type==='tool_call');
        assert.deepEqual(tools.map(e=>e.item),[calls[3],calls[2]]);
        assert(tools.every(t=>t.collapsed.includes('tool_lifecycle')));
        assert.equal(tools[0].sourceSeqRanges.length,2);
        const canonical=await client.fetchAgentTimeline(chat.id,{timeout,projection:'canonical'});
        assert.deepEqual(canonical.entries.map(e=>e.item).filter(i=>i.type==='tool_call'),calls);
        const end=await client.fetchAgentTimeline(chat.id,{timeout,limit:1});
        assert.equal(end.entries[0].item.text,'File checked');
        const split=await client.fetchAgentTimeline(chat.id,{timeout,direction:'before',cursor:end.startCursor,limit:1});
        assert.deepEqual(split.entries.map(e=>e.item),tools.map(e=>e.item));
        assert.equal(split.endCursor.seq,end.startCursor.seq-1);
        assert.equal(split.startCursor.seq,tools[0].seqStart);
        const prev=await client.fetchAgentTimeline(chat.id,{timeout,direction:'before',cursor:end.startCursor});
        assert.deepEqual(prev.entries.filter(e=>e.item.type==='tool_call').map(e=>e.item),tools.map(e=>e.item));
        assert.deepEqual((await client.fetchAgentTimeline(chat.id,{timeout,direction:'after',cursor:prev.endCursor})).entries.map(e=>e.item),end.entries.map(e=>e.item));
        if (provider==='dsh') {
            const reconnected=open(share.password);
            await reconnected.connect();
            const replay=await reconnected.fetchAgentTimeline(chat.id,{timeout,direction:'after',cursor:projected.endCursor});
            assert(replay.reset);
            assert.deepEqual(replay.entries.filter(e=>e.item.type==='tool_call').map(e=>e.item),[calls[3],calls[2]]);
            await reconnected.close();
        }
        console.log(provider, 'concurrent tool calls, canonical/projected history, cursors and redaction passed');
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
    assert.equal(trusted.getLastServerInfoMessage().features.plugins,true);
    const padPhase=async ()=>(await call('remoteStatus',{publicOnly:true})).devices[0].scratchpad;
    assert.equal(await padPhase(),'waiting');
    // The app filters incompatible entries before asking the user for consent.
    const catalog=async () => {
        const [entry]=await trusted.getPluginCatalog();
        assert.equal(entry.id,padId);
        assertPluginCompatibility({...entry,version:'0.21.5',runtime:'app'});
        return entry;
    };
    const padPlugin=await catalog();
    assert(padPlugin.clientBundle.includes('addSidebarHeaderItem'));
    assert.deepEqual(await catalog(),padPlugin);
    assert.equal(await padPhase(),'catalog');
    const mobilePad=input=>trusted.invokePluginRpc(padId,'scratchpad',input);
    await assert.rejects(trusted.invokePluginRpc(padId,'upload',new Uint8Array([1,2,3])));
    await assert.rejects(trusted.invokePluginRpc('other','upload',new Uint8Array([1,2,3])));
    const localPad=input=>call('scratchpad',{op:'sync',target:'local',input});
    const changes=[];
    const watchPad=trusted.observePluginRpc(padId,'changes',{});
    watchPad.subscribe({snapshot:()=>{},update:m=>changes.push(m.payload.event)});
    await watchPad.ready;
    assert.equal(await padPhase(),'opened');
    const {book}= (await mobilePad({op:'get'})).record;
    const padChange=(text,baseRevision)=>({op:'append',book,baseRevision,content:text,device:'sdk',operationId:crypto.randomUUID()});
    assert.equal((await localPad(padChange('Mac',0))).record.revision,1);
    await until(()=>changes.some(e=>e.revision===1 && e.book===book));
    assert(!changes.some(e=>'content' in e));
    const note=padChange('手机',1);
    assert.equal((await mobilePad(note)).record.content,'Mac\n\n手机');
    assert((await mobilePad(note)).duplicate);
    assert.equal((await localPad({op:'get',revision:2,book})).status,'same');
    await watchPad.release();
    console.log('Mobile plugin, cached catalog, subscription, access isolation and idempotent save passed');
    assert.equal((await call('remoteStatus',{publicOnly:true})).devices[0].access,'full-access');
    const doc='other/笔记.md', target=join(cwd,doc);
    writeFileSync(target,'# File test');
    const rawData=Buffer.alloc(3*65536+27,0xFE);
    writeFileSync(join(cwd,'other/raw.bin'),rawData);
    writeFileSync(join(cwd,'other/huge.dat'),Buffer.alloc((4<<20)+1));
    writeFileSync(join(cwd,'other/empty.txt'),'');
    writeFileSync(join(cwd,'other/small.png'),Buffer.from([137,80,78,71,0]));
    symlinkSync(target,join(cwd,'link'));
    // Active mobile tree caches by directory.path, then looks up ".".
    const rootListing=await trusted.listDirectory(cwd,'.');
    const tree=new Map([[rootListing.path,rootListing]]);
    const child=tree.get('.')?.entries.find(e=>e.name==='other' && e.kind==='directory');
    assert.equal(child?.path,'other');
    const nested=await trusted.listDirectory(cwd,child.path);
    tree.set(nested.path,nested);
    assert.equal(tree.get(child.path).entries.find(e=>e.name==='笔记.md').path,doc);
    assert.equal((await trusted.listDirectory(cwd,cwd)).path,'.');
    assert.equal((await trusted.listDirectory(cwd,'')).path,'.');
    assert((await trusted.listDirectory(cwd,'other')).entries.some(e=>e.path===doc && e.kind==='file'));
    const fileSuggestions=await trusted.getDirectorySuggestions({cwd,query:'笔记',includeFiles:true});
    assert(fileSuggestions.entries.some(e=>e.path===doc));
    const first=await trusted.readFile(cwd,doc,undefined,1024,timeout);
    assert.equal(Buffer.from(first.bytes).toString(),'# File test');
    assert.equal((await trusted.readFileConditional(cwd,doc,{ifRevision:first.revision,timeout})).status,'not_modified');
    assert.deepEqual([...((await trusted.readFile(cwd,'other/small.png')).bytes)],[137,80,78,71,0]);
    assert.equal((await trusted.requestDownloadToken(cwd,doc)).fileName,'笔记.md');
    assert.deepEqual(Buffer.from((await trusted.readFile(cwd,'other/raw.bin')).bytes),rawData);
    assert.equal((await trusted.readFile(cwd,'other/empty.txt')).size,0);
    await assert.rejects(trusted.readFile(cwd,'other/huge.dat'),/AI_FILE_LIMIT/);
    for(const path of ['link','../unsafe.md','/etc/hosts','data/secret']){
        await assert.rejects(trusted.readFile(cwd,path,undefined,1024,timeout),/AI_FILE_ACCESS/);
    }
    await assert.rejects(trusted.readFile(cwd,doc,undefined,1,timeout),/AI_FILE_LIMIT/);
    const versions=[];
    const watching=await trusted.subscribeFile({cwd,path:doc},v=>versions.push(v));
    assert.equal(watching.initial.status,'ready');
    writeFileSync(target,'edited');
    await until(()=>versions.at(-1)?.size===6);
    writeFileSync(join(cwd,'swap'),'replaced');
    renameSync(join(cwd,'swap'),target);
    await until(()=>versions.at(-1)?.size===8);
    rmSync(target);
    await until(()=>versions.at(-1)?.status==='missing');
    writeFileSync(target,'restored file');
    await until(()=>versions.at(-1)?.size===13);
    await watching.unsubscribe();
    console.log('SDK workspace listing, search, reads, limits, download and atomic save subscriptions passed');
    // Real SDK path behind Paseo 0.21.5's Changes pane, including its
    // JSON fallback when a host does not enable binary diff subscriptions.
    {
        const status=await trusted.getCheckoutStatus(other);
        assert.equal(status.isGit,false);
        assert.equal(status.error,null);
        assert.equal((await trusted.getCheckoutStatus(join(other,'missing'))).error.code,'NOT_ALLOWED');
        assert.equal(trusted.getLastServerInfoMessage().features.checkoutDiffAll,true);
        const git=(...args)=>execFileSync('/usr/bin/git',['-C',other,
            '-c','user.name=Fixture','-c','user.email=test@example.invalid',
            '-c','commit.gpgsign=false','-c','core.hooksPath=/dev/null',...args],
            {env:{PATH:'/usr/bin:/bin',GIT_CONFIG_GLOBAL:'/dev/null',GIT_CONFIG_NOSYSTEM:'1'}});
        const write=(name,data)=>writeFileSync(join(other,name),data);
        const head={kind:'rev',rev:'HEAD'}, work={cwd:other,base:head,head:{kind:'worktree'}};
        git('init','-q','-b','main');
        write('.gitignore','*.dat\n*.bin\n*.png\n');
        write('old name','renamed\n');
        write('diff 中文.md','before');
        write('a-type','normal');
        write('gap','one two\n');
        const initial=await trusted.getCheckoutDiff(other,{mode:'uncommitted'});
        assert.equal(initial.error,null);
        assert(initial.files.some(f=>f.path==='笔记.md' && f.isNew));
        git('add','.');
        git('commit','-qm','first');
        assert.deepEqual((await trusted.readDiff(work)).files,[]);
        git('checkout','-qb','feature');
        write('commit.txt','committed\n');
        git('add','commit.txt');
        git('commit','-qm','second');
        git('mv','old name','改名 test');
        git('rm','-q','empty.txt');
        rmSync(join(other,'a-type'));
        symlinkSync('new file',join(other,'a-type'));
        write('diff 中文.md','变更\nnext\n');
        write('gap','one    two\n');
        write('new file','new\n');
        write('data',Buffer.from([1,0,2]));
        write('large',Buffer.alloc(400*1024,65));
        symlinkSync(join(other,'new file'),join(other,'linked'));
        const s=await trusted.getCheckoutStatus(other);
        assert.deepEqual([s.error,s.isGit,s.currentBranch,s.isDirty,s.baseRef],[null,true,'feature',true,'main']);
        const base={...work,base:{kind:'rev',rev:'main'},mergeBase:true};
        assert.deepEqual((await trusted.readDiff({...base,head})).files.map(f=>f.path),['commit.txt']);
        assert((await trusted.readDiff(base)).files.some(f=>f.path==='commit.txt'));
        assert((await trusted.getCheckoutDiff(other,{mode:'base',baseRef:'--help'})).error);
        const changes=await trusted.getCheckoutDiff(other,{mode:'uncommitted',ignoreWhitespace:true});
        assert.equal(changes.error,null);
        assert(!changes.files.some(f=>['a-type','linked','commit.txt','gap'].includes(f.path)));
        const item=name=>changes.files.find(f=>f.path===name);
        assert.equal(item('改名 test').oldPath,'old name');
        assert.equal(item('empty.txt').isDeleted,true);
        assert.equal(item('data').status,'binary');
        assert.equal(item('large').status,'too_large');
        assert.equal(item('new file').isNew,true);
        const md=item('diff 中文.md');
        assert.deepEqual([md.additions,md.deletions],[2,1]);
        assert.deepEqual(md.hunks[0].lines.slice(1).map(l=>[l.type,l.content]),
            [['remove','before'],['add','变更'],['add','next']]);
        const updates=[], sub=trusted.observeDiff(work);
        sub.subscribe({snapshot:v=>updates.push(v),update(){}});
        await until(()=>updates.at(-1)?.phase==='ready');
        assert(updates.at(-1).files.some(f=>f.path==='gap'));
        write('new file','first\nsecond\n');
        await until(()=>updates.at(-1)?.files?.some(f=>f.path==='new file' && f.additions===2));
        assert.equal((await trusted.checkoutRefresh(other)).success,true);
        await sub.release();
        console.log('SDK checkout status, live diff, branch comparison, rename, binary and size limits passed');
    }
    const entries = (await trusted.getProvidersSnapshot({timeout})).entries;
    assert.equal(entries.length, 8);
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
    console.log('Full Access default and explicit overrides passed for all eight providers');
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
    assert.equal(flags.workspacePinning,true);
    assert(trusted.getLastServerInfoMessage().permissions.includes('workspace.manage'));
    assert.equal(homeWorkspace.pinnedAt,null);
    const pinnedHome=await trusted.setWorkspacePinned(homeWorkspace.id,true);
    assert(Number.isFinite(Date.parse(pinnedHome.pinnedAt)));
    await until(()=>projectEvents.some(m=>m.type==='workspace_update' &&
        m.payload.subscriptionId===workspaces.subscriptionId && m.payload.workspace?.id===homeWorkspace.id &&
        m.payload.workspace.pinnedAt===pinnedHome.pinnedAt));
    await assert.rejects(trusted.setWorkspacePinned('wks_unknown',true),/not found/i);
    assert.equal((await trusted.setWorkspaceTitle(homeWorkspace.id,'  目录里的对话  ')).title,'目录里的对话');
    const renamed=await trusted.fetchWorkspace(homeWorkspace.id,{timeout});
    assert.equal(renamed.name,'目录里的对话');
    assert.equal(renamed.title,'目录里的对话');
    assert.equal(renamed.pinnedAt,pinnedHome.pinnedAt);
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
    const watchSpaces=await observer.fetchWorkspaces({timeout,subscribe:{}});
    assert.equal(watchSpaces.entries.find(w=>w.id===homeWorkspace.id).pinnedAt,pinnedHome.pinnedAt);
    assert.equal(watchSpaces.entries.find(w=>w.id===retained.workspace).pinnedAt,null);
    const afterPin=(events,subscriptionId,key,pinnedAt)=>events.some(m=>m.type==='workspace_update' &&
        m.payload.kind==='upsert' && m.payload.subscriptionId===subscriptionId &&
        m.payload.workspace.id===key && m.payload.workspace.pinnedAt===pinnedAt);
    const pinSnapshot=async()=>(await call('state')).sessions.map(s=>[s.id,s.pinned,s.pinRank]).sort();
    const chatPins=await pinSnapshot();
    const pinnedSpace=await trusted.setWorkspacePinned(retained.workspace,true);
    assert(Number.isFinite(Date.parse(pinnedSpace.pinnedAt)));
    await until(()=>afterPin(notices,watchSpaces.subscriptionId,retained.workspace,pinnedSpace.pinnedAt));
    const beforeUnpin=projectEvents.length;
    assert.equal((await observer.setWorkspacePinned(homeWorkspace.id,false)).pinnedAt,null);
    await until(()=>afterPin(projectEvents.slice(beforeUnpin),workspaces.subscriptionId,homeWorkspace.id,null));
    assert.equal((await trusted.fetchWorkspace(homeWorkspace.id,{timeout})).pinnedAt,null);
    assert.deepEqual(await pinSnapshot(),chatPins);
    console.log('Paseo workspace pin/unpin, two subscriptions and independent desktop chat pins passed');
    await observer.fetchAgents({timeout,subscribe:{}});
    const fromArchive=notices.length;
    const archiveResult=await trusted.archiveWorkspace(retained.workspace);
    assert(!archiveResult.error && archiveResult.archivedAt && archiveResult.removedDirectory===false);
    assert.equal((await trusted.archiveWorkspace(retained.workspace)).archivedAt,archiveResult.archivedAt);
    assert((await trusted.archiveWorkspace('wks_unknown')).error);
    await until(()=>notices.some(m=>m.type==='workspace_update'&&m.payload.kind==='remove'&&m.payload.id===retained.workspace));
    await until(()=>notices.some(m=>m.type==='agent_update'&&m.payload.kind==='remove'&&m.payload.agentId===tied.id));
    assert.equal(await trusted.fetchWorkspace(retained.workspace,{timeout}),null);
    await assert.rejects(trusted.setWorkspacePinned(retained.workspace,false),/archived/);
    assert((await stateOf(retained.agent)).archived && (await stateOf(tied.id)).archived);
    assert(!(await stateOf(id)).archived);
    assert((await trusted.fetchWorkspace(homeWorkspace.id,{timeout})).id===homeWorkspace.id);
    await assert.rejects(trusted.createAgent({provider:'codex',cwd,workspaceId:retained.workspace}),/archived/);
    assert.equal((await trusted.inspectWorkspaceRecovery(retained.workspace)).kind,'recoverable');
    const lookupArchive=async (phone,key)=>(await phone.listArchivedWorkspaces({limit:5,workspaceId:key})).workspaces;
    assert.equal((await lookupArchive(trusted,retained.workspace))[0].name,'手机侧栏工作区');
    assert((await trusted.listArchivedWorkspaces({limit:5,query:'手机会话名'})).workspaces[0].agents.some(a=>a.id===retained.agent));
    await trusted.undoWorkspaceArchive(retained.workspace);
    await until(()=>afterPin(notices.slice(fromArchive),watchSpaces.subscriptionId,retained.workspace,pinnedSpace.pinnedAt));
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
    await trusted.setWorkspacePinned(extraWorkspace.id,true);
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
    await assert.rejects(trusted.setWorkspacePinned(extraWorkspace.id,true),/not found/i);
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
        const background=async()=> (await hub('hostTasks',{id:host})).sessions;
        assert.deepEqual((await hub('hostTasks',{id:'local'})).sessions,[]);
        await assert.rejects(hub('hostTasks',{id:'missing'}),/OFFLINE/);
        await background();
        assert.equal((await hub('scratchpad',{op:'config'})).target,'local');
        await hub('scratchpad',{op:'select',target:host});
        const remotePad=input=>hub('scratchpad',{op:'sync',target:host,input});
        assert.equal((await remotePad({op:'get'})).record.book,book);
        await mobilePad(padChange('extra',2));
        await until(()=>hostEvents.some(e=>e.type==='scratchpad' && e._host===host && e.revision===3));
        await remotePad(padChange('laptop',3));
        assert((await mobilePad({op:'get'})).record.content.endsWith('laptop'));
        await assert.rejects(remotePad({...padChange('private',4),book:'other'}),/CHANGED/);
        await hub('scratchpad',{op:'select',target:'local'});
        assert.equal((await hub('scratchpad',{op:'sync',target:'local',input:{op:'get'}})).record.content,'');
        console.log('Independent desktop scratchpad target, push and book isolation passed');

        // The phone can reach both hosts. Without an explicit selection the
        // second Mac has its own book, even when its chat Host is remote.
        const startLaptop=async fullAccess=>{
            const share=await hub('remoteStart',{scope,relay:endpoint,fullAccess});
            await until(async()=>(await hub('remoteStatus')).status==='ready');
            const client=open(share.password,{},parseConnectionOfferFromUrl(share.offer));
            await client.connect();
            return {client,share};
        };
        const selectPad=target=>hub('scratchpad',{op:'select',target});
        const viaPhone=(client,input)=>client.invokePluginRpc(padId,'scratchpad',input);
        const get={op:'get'};
        const {client:via,share:laptopShare}=await startLaptop(true);
        const changesVia=[];
        const observe=via.observePluginRpc(padId,'changes',{});
        observe.subscribe({snapshot(){},update:m=>changesVia.push(m.payload.event)});
        await observe.ready;
        const otherBook=(await viaPhone(via,get)).record.book;
        assert.notEqual(otherBook,book);
        const localOnly={...padChange('laptop only',0),book:otherBook};
        await viaPhone(via,localOnly);
        await until(()=>changesVia.some(e=>e.book===otherBook && e.revision===1));
        changesVia.length=0;
        await selectPad(host);
        await until(()=>changesVia.some(e=>e.refresh));
        const fromPrimary=await viaPhone(via,{...get,book:otherBook,revision:1});
        assert.equal(fromPrimary.syncHost,'测试 Mac');
        assert.equal(fromPrimary.record.book,book);
        assert.equal(fromPrimary.record.revision,4);
        assert(fromPrimary.record.content.endsWith('laptop'));
        await assert.rejects(viaPhone(via,{...localOnly,content:'wrong host'}),/PAD_CHANGED/);
        const write=padChange('via laptop',4);
        await viaPhone(via,write);
        assert((await mobilePad(write)).duplicate);
        assert((await localPad(get)).record.content.endsWith('via laptop'));
        await mobilePad(padChange('via phone',5));
        await until(()=>changesVia.some(e=>e.book===book && e.revision===6));
        assert(!changesVia.some(e=>'content' in e || '_host' in e));
        assert.equal((await viaPhone(via,{...get,book,revision:6})).status,'same');
        assert.deepEqual(await viaPhone(via,{op:'history',book}).then(r=>r.items),
                         await mobilePad({op:'history',book}).then(r=>r.items));
        await hub('hostEdit',{id:host,name:'测试 Mac',address,password:'bad'});
        await until(async()=>(await list()).hosts[1].status==='auth');
        await assert.rejects(viaPhone(via,get),/OFFLINE/);
        await assert.rejects(viaPhone(via,padChange('offline',6)),/OFFLINE/);
        changesVia.length=0;
        await hub('hostEdit',{id:host,name:'测试 Mac',address,password});
        await until(async()=>(await list()).hosts[1].connected);
        await until(()=>changesVia.some(e=>e.refresh));
        assert.equal((await viaPhone(via,get)).record.revision,6);

        // No transitive grants: two Macs selecting each other fail closed.
        const reverse=(await call('hostAdd',{name:'Second Mac',address:laptopShare.offer,
            password:laptopShare.password})).hosts[1].id;
        await until(async()=>(await call('hostList')).hosts[1].connected);
        await call('scratchpad',{op:'select',target:reverse});
        await assert.rejects(viaPhone(via,get),/NOT_PRIMARY/);
        await assert.rejects(mobilePad(get),/NOT_PRIMARY/);
        await call('scratchpad',{op:'select',target:'local'});
        await call('hostDelete',{id:reverse});
        assert.equal((await viaPhone(via,get)).record.revision,6);
        // The same binary can travel through either Host, independently of
        // note saves. Disconnects and lost acknowledgments must not duplicate it.
        const payload=Buffer.alloc(300001,123);
        const digest=createHash('sha256').update(payload).digest('hex');
        const begin={op:'fileBegin',digest,book,bytes:payload.length};
        const part=(offset,end)=>({...begin,op:'filePut',offset,data:payload.subarray(offset,end).toString('base64')});
        const info={op:'fileInfo',book,digest};
        await assert.rejects(remotePad({...begin,digest:'../unsafe'}));
        await assert.rejects(localPad({...begin,bytes:51<<20}),/SIZE/);
        await assert.rejects(viaPhone(via,{...begin,book:otherBook}));
        assert.equal((await remotePad(begin)).offset,0);
        assert.equal((await remotePad(part(0,262144))).offset,262144);
        await assert.rejects(mobilePad(info));
        assert.equal((await remotePad(begin)).offset,262144);
        assert.equal((await remotePad(part(0,262144))).offset,262144);
        assert((await remotePad(part(262144))).ready);
        assert((await localPad(begin)).ready);
        assert.equal((await viaPhone(via,info)).bytes,payload.length);
        const fetchChunk={op:'fileRead',offset:0,book,digest};
        const first=await viaPhone(via,fetchChunk);
        const rest=await mobilePad({...fetchChunk,offset:first.offset});
        assert.deepEqual(Buffer.concat([first,rest].map(r=>Buffer.from(r.data,'base64'))),payload);
        const bad={...begin,digest:'1'.repeat(64),bytes:1};
        await localPad(bad);
        await assert.rejects(localPad({...bad,op:'filePut',offset:0,data:'QQ=='}),/DIGEST/);
        assert.equal((await localPad({op:'fileUsage',book})).stats.files,1);
        const attached=await remotePad(padChange('[archive.zip](attachment://'+digest+')',6));
        const remove={...padChange('clean',7),op:'save'};
        assert.equal((await viaPhone(via,remove)).record.revision,8);
        assert.equal((await localPad({op:'fileUsage',book})).stats.unlinked,0);
        const restored=await localPad({...padChange('',8),op:'restore',revision:7});
        assert.equal(restored.record.content,attached.record.content);
        await selectPad('local');
        assert.equal((await viaPhone(via,{...get,book,revision:6})).record.content,'laptop only');
        await assert.rejects(viaPhone(via,write),/PAD_CHANGED/);
        await observe.release();
        await via.close();
        await hub('remoteStop');
        await selectPad(host);
        const {client:limitedPhone}=await startLaptop(false);
        await assert.rejects(viaPhone(limitedPhone,get));
        await limitedPhone.close();
        await hub('remoteStop');

        // Simulate a background restart. No editor hostList call may be
        // needed to restore the mobile path or to release the last link.
        await stopViewer();
        viewer=launch(laptop,hostEvents);
        const {client:bootPhone}=await startLaptop(true);
        const phoneWatch=bootPhone.observePluginRpc(padId,'changes',{});
        phoneWatch.subscribe({snapshot(){},update(){}});
        await phoneWatch.ready;
        assert.equal((await viaPhone(bootPhone,get)).record.revision,9);
        assert.equal((await viaPhone(bootPhone,info)).bytes,payload.length);
        await phoneWatch.release();
        await until(async()=>(await call('remoteStatus')).connections===1);
        await bootPhone.close();
        await hub('remoteStop');
        await selectPad('local');
        await until(async()=>(await list()).hosts[1].connected);
        console.log('Two Hosts and phone: local isolation, forwarding, target switch, notifications, offline, cycles, permissions and background restore passed');
        // Host selection in UI tests starts a desktop lease. Run after the
        // headless helper has demonstrated that its last phone lease expires.
        if (process.env.LT_TEST_PAD_PICKER==='1') {
            const {testPicker}=await import('./ai_mobile_picker_test.mjs');
            await selectPad(host);
            const {client:pickerPhone}=await startLaptop(true);
            try {
                delayRepliesFrom=offer.serverId;
                await testPicker({bundle:padPlugin.clientBundle,via:pickerPhone,padId,localPad,selectPad,until});
            } finally {
                delayRepliesFrom=undefined;
                await pickerPhone.close();
                await hub('remoteStop');
                await selectPad('local');
            }
        }
        const outside=await create(cwd,'full-access');
        await trusted.sendAgentMessage(outside.id,'full',{timeout});
        await until(async()=>(await background()).some(s=>s.id===outside.id && s.unread));
        const summary=(await background()).find(s=>s.id===outside.id);
        assert(summary && !('nativeId' in summary || 'draft' in summary || 'messages' in summary));
        assert.equal((await list()).active,'local');
        await assert.rejects(onServer('state'),/HOST_CHANGED/);
        await hub('hostSwitch',{id:host});
        await assert.rejects(hub('hostDelete',{id:host}),/ACTIVE/);
        await assert.rejects(hub('state',{_host:'local'}),/HOST_CHANGED/);
        const remote=await onServer('state');
        assert.equal(remote.tokenUsage,true);
        for(const filters of [{range:'today'},{range:'7d',harness:'antigravity'},{range:'30d'},{range:'all'}]){
            const expected=await call('tokenUsage',filters);
            const actual=await onServer('tokenUsage',filters);
            assert(actual.summary.total>0);
            for(const key of ['hostDay','hostHour','summary','previous','buckets','dailyBuckets','harnessSeries','conversations','models']) assert.deepEqual(actual[key],expected[key]);
        }
        assert((await onServer('fileList',{cwd,path:'other'})).directory.entries.some(e=>e.path===doc));
        assert.equal((await onServer('fileRead',{cwd,path:target})).file.content,'restored file');
        const [image,raw]=await Promise.all(['other/small.png','other/raw.bin'].map(path=>onServer('fileRead',{cwd,path})));
        assert.equal(image.file.kind,'image');
        assert.deepEqual(Buffer.from(raw.file.content,'base64'),rawData);
        await assert.rejects(onServer('fileRead',{cwd,path:'other/huge.dat'}),/AI_FILE_LIMIT/);
        assert((await onServer('fileSearch',{cwd,query:'笔记'})).entries.some(e=>e.path===doc));
        await assert.rejects(onServer('fileRead',{cwd,path:'link'}),/AI_FILE_ACCESS/);
        const subscriptionId=crypto.randomUUID();
        await onServer('fileWatch',{cwd,path:doc,subscriptionId});
        writeFileSync(target,'desktop');
        await until(()=>hostEvents.some(e=>e.type==='fileUpdate' && e._host===host && e.subscriptionId===subscriptionId && e.version.size===7));
        await onServer('fileUnwatch',{subscriptionId});
        console.log('Desktop remote files, change events and host-scoped token reports passed');
        assert(remote.groups.some(g=>g.cwd===cwd));
        assert(remote.providers.some(p=>p.id==='codex'));
        const remoteCodex=remote.providers.find(p=>p.id==='codex');
        assert.equal(remoteCodex.quotas?.[0]?.label,'5h');
        assert.equal(remoteCodex.quotas?.[0]?.remaining,80);
        assert.equal(typeof remoteCodex.quotaAt,'number');
        // Exercise beyond the manual 2s debounce, inside the automatic 60s TTL.
        await onServer('stats',{refresh:true,automatic:true});
        await delay(2750);
        const catalog = () => readFileSync(join(root,'catalog'),'utf8');
        const beforeRefresh = catalog();
        await onServer('stats',{refresh:true,automatic:true});
        await delay(600);
        assert.equal(catalog(),beforeRefresh,'host switching must not restart provider CLIs');
        await onServer('stats',{refresh:true});
        await until(()=>catalog().length > beforeRefresh.length);
        console.log('LightningText remote provider quota RPC and refresh throttling passed');
        assert(remote.sessions.some(s=>s.id===blocked.id));
        const sharedTeam = await call('create',{cwd,provider:'codex',agents:[],temporary:[{provider:'dsh',model:'large'}]});
        const sharedSnapshot = (await trusted.fetchAgent(sharedTeam.id,{timeout})).agent;
        assert.deepEqual(sharedSnapshot.labels,{'lightningtext.team':'true'});
        await until(async () => (await onServer('state')).sessions.some(s=>s.id===sharedTeam.id && s.teamed));
        assert(!remote.sessions.find(s=>s.id===blocked.id).teamed);
        console.log('Remote team icon flag without team roster passed');
        for (const provider of ['codex','dsh','dsh-desktop','qoder','antigravity','opencode','claude','pi']) {
            const p=remote.providers.find(p=>p.id===provider);
            assert.equal(p.defaultChatMode,'full-access');
            const created=await onServer('create',{cwd,provider,title:'Remote defaults'});
            assert.equal(created.mode,'full-access');
            assert.equal((await trusted.fetchAgent(created.id,{timeout})).agent.currentModeId,'full-access');
        }
        const toolChat=await onServer('create',{cwd,provider:'dsh',model:'large',effort:'high'});
        await onServer('history',{id:toolChat.id});
        await onServer('send',{id:toolChat.id,text:'tool-details'});
        await until(async()=>(await onServer('history',{id:toolChat.id})).messages.at(-1)?.text==='File checked');
        const toolRows=(await onServer('history',{id:toolChat.id})).messages.filter(m=>m.role==='tool');
        assert.deepEqual(toolRows.map(r=>r.tool.status),['failed','completed']);
        assert.equal(toolRows[0].tool.detail.filePath,'demo.txt');
        assert.equal(toolRows[1].tool.detail.output,'result-1\nresult-2');
        console.log('Remote AI Hub retains tool details and original call order');
        const transfer=await onServer('create',{cwd,provider:'dsh',mode:'full-access',draft:'reviewed local transfer'});
        const draftPage=await onServer('history',{id:transfer.id});
        assert.equal(draftPage.session.draft,'reviewed local transfer');
        assert.equal(draftPage.session.mode,'full-access');
        assert.equal(draftPage.messages.length,0);
        assert(!(JSON.stringify(await trusted.fetchAgent(transfer.id,{timeout}))).includes('reviewed local transfer'));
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
        await assert.rejects(onServer('externalSchedules',{op:'list'}),/HOST_UNSUPPORTED/);
        await assert.rejects(hub('externalSchedules',{_host:'local',op:'list'}),/HOST_CHANGED/);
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
            {
                // Real linked checkout and signed CLI, invoked from a live offline provider.
                const repo=join(cwd,'source repo'), linked=join(cwd,'任务 worktree');
                mkdirSync(repo);
                const git=(...args)=>execFileSync('/usr/bin/git',['-C',repo,
                    '-c','user.name=Fixture','-c','user.email=test@example.invalid',
                    '-c','commit.gpgsign=false','-c','core.hooksPath=/dev/null',...args],
                    {env:{PATH:'/usr/bin:/bin',GIT_CONFIG_GLOBAL:'/dev/null',GIT_CONFIG_NOSYSTEM:'1'}});
                git('init','-q','-b','main');
                writeFileSync(join(repo,'marker.md'),'original');
                git('add','marker.md');
                git('commit','-qm','initial');
                git('worktree','add','-qb','feature',linked);
                writeFileSync(join(linked,'marker.md'),'checkout');
                mkdirSync(join(linked,'sub'));
                const savedOffer=parseConnectionOfferFromUrl(saved.offer);
                let server;
                async function serveFixture(){
                    // Stdio mode has no Unix listener for tools. Use the real daemon,
                    // inheriting a lock FD exactly like the Mac app. Only the SDK connects.
                    controls.delete(savedOffer.serverId);
                    const fd=openSync(data,'r');
                    try {
                        server=spawn(binary,[data,'--serve'],{cwd:root,stdio:[fd,'ignore','inherit'],
                            env:{HOME:root,CFFIXED_USER_HOME:root,TMPDIR:root,DSH_HOME:join(root,'.dsh'),
                                 FIXTURE:fixture,PATH:root+':/usr/bin:/bin'}});
                    } finally {closeSync(fd)}
                    await until(()=>controls.get(savedOffer.serverId)?.readyState===1);
                    const cliPhone=open(saved.password,{},savedOffer);
                    await cliPhone.connect();
                    return cliPhone;
                }
                const stopServer=async()=>{
                    if(server && server.exitCode===null && server.signalCode===null){
                        const stopped=once(server,'exit');
                        server.kill('SIGTERM');
                        await stopped;
                    }
                };
                await call('stats',{refresh:true});
                await until(async()=> (await call('stats')).providers.filter(p=>p.models?.includes('large')).length===7);
                const stopped=once(helper,'exit');
                helper.stdin.end();
                await stopped;
                try {
                    const trusted=await serveFixture();
                    const changes=[];
                    trusted.subscribeRawMessages(m=>{if(m.type==='workspace_update')changes.push(m.payload)});
                    await trusted.fetchWorkspaces({timeout,subscribe:{}});
                    const original=(await trusted.addProject(repo)).project;
                    const workSource={kind:'directory',path:repo,projectId:original.projectId};
                    const sourceSpace=(await trusted.createWorkspace({source:workSource,title:'original'})).workspace;
                    const configForTree={provider:'codex',cwd:repo,workspaceId:sourceSpace.id};
                    const active=await trusted.createAgent(configForTree);
                    const untouched=await trusted.createAgent(configForTree);
                    const runTree=async (phone,id,...args)=>{
                        await phone.sendAgentMessage(id,'test-workspace '+JSON.stringify(args),{timeout});
                        await until(async()=> (await phone.fetchAgent(id,{timeout})).agent.status!=='running');
                        const msg=(await phone.fetchAgentTimeline(id,{timeout})).entries.at(-1).item;
                        assert(msg?.text?.startsWith('{'),JSON.stringify(msg));
                        return JSON.parse(msg.text);
                    };
                    // Same command shape as a phone turn. The fixture deliberately skips the CLI.
                    const solo=await trusted.createAgent({provider:'codex',cwd:repo});
                    const origin=await trusted.fetchWorkspace(solo.workspaceId,{timeout});
                    const autoPath=join(cwd,'de_vtest-test3');
                    await trusted.sendAgentMessage(solo.id,'开个新的worktree，在里面创建下test3.txt文档，写点测试文本',{timeout});
                    await until(async()=> (await trusted.fetchAgent(solo.id,{timeout})).agent.status!=='running');
                    const autoAgent=(await trusted.fetchAgent(solo.id,{timeout})).agent;
                    assert.equal(autoAgent.cwd,autoPath);
                    assert.equal(autoAgent.workspaceId,solo.workspaceId);
                    const stable=await trusted.fetchWorkspace(solo.workspaceId,{timeout});
                    assert.equal(stable.name,origin.name);
                    assert.equal(stable.workspaceDirectory,autoPath);
                    assert.equal(stable.projectRootPath,repo);
                    assert.equal(Buffer.from((await trusted.readFile(autoPath,'test3.txt')).bytes).toString(),'hello');
                    assert.equal((await trusted.getCheckoutStatus(autoPath)).currentBranch,'worktree/test3');
                    await until(()=>changes.some(m=>m.kind==='upsert' && m.workspace.id===solo.workspaceId && m.workspace.workspaceDirectory===autoPath));
                    const shared=await trusted.createAgent({provider:'codex',cwd:autoPath,workspaceId:solo.workspaceId});
                    assert.equal(shared.workspaceId,solo.workspaceId);
                    assert.equal((await runTree(trusted,shared.id,'status')).reply.workingDir,autoPath);
                    await trusted.deleteAgent(shared.id);
                    assert((await runTree(trusted,solo.id,'reset')).ok);
                    assert.equal((await trusted.fetchWorkspace(solo.workspaceId,{timeout})).workspaceDirectory,repo);
                    const apiRepo=join(cwd,'api repo');
                    mkdirSync(apiRepo);
                    git('-C',apiRepo,'init','-q','-b','main');
                    writeFileSync(join(apiRepo,'marker.md'),'backend');
                    git('-C',apiRepo,'add','marker.md');
                    git('-C',apiRepo,'commit','-qm','initial');
                    for(const scenario of ['front-first','back-first','combined','aux-only','ambiguous','keep','manual']){
                        const expectBind=['front-first','back-first','combined'].includes(scenario);
                        const target=expectBind ? join(cwd,'front '+scenario) : scenario==='manual' ? linked : repo;
                        await trusted.sendAgentMessage(solo.id,'worktree-pair '+scenario+(scenario==='keep'?' 不要绑定':''),{timeout});
                        await until(async()=> (await trusted.fetchAgent(solo.id,{timeout})).agent.status!=='running');
                        const paired=(await trusted.fetchAgent(solo.id,{timeout})).agent;
                        assert.equal(paired.cwd,target,scenario);
                        assert.equal(paired.workspaceId,solo.workspaceId,scenario);
                        const view=await trusted.fetchWorkspace(paired.workspaceId,{timeout});
                        assert.equal(view.projectRootPath,repo);
                        assert.equal(view.workspaceDirectory,target);
                        assert.equal(view.name,origin.name);
                        const aux=join(cwd,'api '+scenario);
                        assert.equal(readFileSync(join(aux,'marker.md'),'utf8'),'backend');
                        assert.equal((await runTree(trusted,solo.id,'bind',aux)).ok,false);
                        assert.deepEqual((await runTree(trusted,solo.id,'status')).reply,
                            {projectDir:repo,workingDir:target,harnessCwd:repo,bound:target!==repo});
                        if(expectBind){
                            writeFileSync(join(target,'marker.md'),scenario);
                            assert.equal(Buffer.from((await trusted.readFile(target,'marker.md')).bytes).toString(),scenario);
                        }
                        if(target!==repo) assert((await runTree(trusted,solo.id,'reset')).ok);
                    }
                    console.log('Multi-repository worktrees: both orders, combined command, auxiliary only, ambiguity, opt-out and explicit bind passed');
                    await trusted.deleteAgent(solo.id);
                    console.log('Implicit workspace retains ID and name through automatic binding, folder sharing and reset');
                    const plain=join(cwd,'Plain folder');
                    mkdirSync(plain);
                    await trusted.addProject(plain);
                    for(const provider of ['codex','dsh','dsh-desktop','qoder','antigravity','opencode','claude','pi']){
                        const chat=await trusted.createAgent({cwd:plain,provider,...(provider==='codex'?{}:{model:'large'})});
                        const result=await runTree(trusted,chat.id,'status');
                        assert.equal(result.hinted,false,provider+' should omit worktree guidance in a plain folder');
                        await trusted.deleteAgent(chat.id);
                    }
                    console.log('Non-Git projects omit worktree instructions across all eight harnesses');
                    mkdirSync(join(repo,'nested'));
                    for(const folder of [join(repo,'nested'),join(linked,'sub')]){
                        await trusted.addProject(folder);
                        const chat=await trusted.createAgent({cwd:folder,provider:'codex'});
                        assert.equal((await runTree(trusted,chat.id,'status')).hinted,true);
                        await trusted.deleteAgent(chat.id);
                    }
                    console.log('Git hint reaches subfolders of ordinary repositories and linked worktrees');
                    const readonly=await trusted.createAgent({...configForTree,modeId:'read-only'});
                    assert.equal((await runTree(trusted,readonly.id,'bind',linked)).ok,false);
                    for(const provider of ['dsh','dsh-desktop','qoder','antigravity','opencode','claude','pi']){
                        const chat=await trusted.createAgent({...configForTree,provider,model:'large'});
                        const bound=await runTree(trusted,chat.id,'bind',linked);
                        assert.equal(bound.hinted,true,provider);
                        assert.equal(bound.reply.workingDir,linked,provider+JSON.stringify(bound));
                        const reset=await runTree(trusted,chat.id,'reset');
                        assert.equal(reset.pid,bound.pid);
                        assert.equal(reset.reply.workingDir,repo);
                        await trusted.deleteAgent(chat.id);
                    }
                    console.log('ACP worktree binding on seven harness fixtures and read-only guards passed');
                    const firstStatus=await runTree(trusted,active.id,'status');
                    assert.equal(firstStatus.hinted,true);
                    assert.deepEqual(firstStatus.reply,{projectDir:repo,workingDir:repo,harnessCwd:repo,bound:false});
                    for(const invalid of [other,join(linked,'sub'),join(linked,'missing'),cwd]){
                        assert.equal((await runTree(trusted,active.id,'bind',invalid)).ok,false);
                    }
                    for(const args of [['bind',linked],['bind',linked],['status']]){
                        const result=await runTree(trusted,active.id,...args);
                        assert(result.ok,JSON.stringify(result));
                        assert.equal(result.pid,firstStatus.pid);
                        assert.equal(result.cwd,repo);
                        assert.deepEqual(result.reply,{projectDir:repo,workingDir:linked,harnessCwd:repo,bound:true});
                    }
                    const moved=(await trusted.fetchAgent(active.id,{timeout})).agent;
                    assert.equal(moved.cwd,linked);
                    assert.notEqual(moved.workspaceId,sourceSpace.id);
                    assert.equal((await trusted.fetchAgent(untouched.id,{timeout})).agent.workspaceId,sourceSpace.id);
                    const treeSpace=await trusted.fetchWorkspace(moved.workspaceId,{timeout});
                    await until(()=>changes.some(m=>m.kind==='upsert' && m.workspace.id===treeSpace.id &&
                        m.workspace.workspaceDirectory===linked && m.workspace.projectRootPath===repo));
                    assert.equal(treeSpace.projectId,original.projectId);
                    assert.equal(treeSpace.projectRootPath,repo);
                    assert.equal(treeSpace.workspaceKind,'worktree');
                    assert.equal(treeSpace.workspaceDirectory,linked);
                    assert((await trusted.fetchAgents({filter:{workspaceId:treeSpace.id},timeout})).entries
                        .some(e=>e.agent.id===active.id && e.project.checkout.cwd===linked && !e.project.checkout.isPaseoOwnedWorktree));
                    assert((await trusted.listDirectory(linked,'.')).entries.some(e=>e.name==='marker.md'));
                    assert.equal(Buffer.from((await trusted.readFile(linked,'marker.md')).bytes).toString(),'checkout');
                    assert.equal((await trusted.getCheckoutStatus(linked)).currentBranch,'feature');
                    assert.deepEqual((await trusted.getCheckoutDiff(linked,{mode:'uncommitted'})).files.map(f=>f.path),['marker.md']);
                    assert.equal((await trusted.getCheckoutStatus(repo)).isDirty,false);
                    const secondChat=await trusted.createAgent({provider:'codex',cwd:linked,workspaceId:treeSpace.id});
                    assert.equal((await runTree(trusted,secondChat.id,'status')).cwd,linked);
                    await trusted.deleteAgent(secondChat.id);
                    assert.equal((await runTree(trusted,active.id,'reset')).reply.workingDir,repo);
                    assert.equal((await trusted.fetchAgent(active.id,{timeout})).agent.workspaceId,sourceSpace.id);
                    await until(()=>changes.some(m=>m.kind==='remove' && m.id===treeSpace.id));
                    assert(!(await trusted.fetchWorkspaces({timeout})).entries.some(w=>w.id===treeSpace.id));
                    await assert.rejects(trusted.readFile(linked,'marker.md'),/AI_FILE_ACCESS/);
                    assert((await runTree(trusted,active.id,'bind',linked)).ok);
                    await trusted.deleteAgent(untouched.id);
                    await trusted.deleteAgent(readonly.id);
                    const savedWorkspace=(await trusted.fetchAgent(active.id,{timeout})).agent.workspaceId;
                    assert.equal(savedWorkspace,sourceSpace.id);
                    const folded=await trusted.fetchWorkspace(savedWorkspace,{timeout});
                    assert.equal(folded.name,sourceSpace.name);
                    assert.equal(folded.workspaceDirectory,linked);
                    console.log('Named workspace splits only for divergent directories and regroups when alone');
                    assert.equal(readFileSync(join(repo,'marker.md'),'utf8'),'original');
                    console.log('Worktree CLI, warm process, isolation, mobile workspace, Files, Changes and reset passed');
                    await trusted.close();
                    await stopServer();
                    helper=launch();
                    await ready();
                    const stateBound=await stateOf(active.id);
                    assert.equal(stateBound.cwd,repo);
                    assert.equal(stateBound.workingDir,linked);
                    assert.equal((await call('directory',{id:active.id})).path,linked);
                    await assert.rejects(call('directory',{id:untouched.id}),/AI_NOT_FOUND/);
                    renameSync(linked,linked+'.old');
                    mkdirSync(linked);
                    await assert.rejects(call('directory',{id:active.id}), /AI_WORKTREE_MISSING/);
                    await assert.rejects(call('fileList',{cwd:linked,path:'.'}), /AI_FILE_ACCESS/);
                    rmSync(linked,{recursive:true});
                    renameSync(linked+'.old',linked);
                    assert(!(await call('state')).directories.includes(linked));
                    const ended=once(helper,'exit');
                    helper.stdin.end();
                    await ended;
                    const reconnected=await serveFixture();
                    assert.equal((await reconnected.fetchAgent(active.id,{timeout})).agent.workspaceId,savedWorkspace);
                    assert.equal((await runTree(reconnected,active.id,'status')).reply.workingDir,linked);
                    assert((await runTree(reconnected,active.id,'reset')).ok);
                    assert.equal((await reconnected.fetchAgent(active.id,{timeout})).agent.workspaceId,sourceSpace.id);
                    console.log('Worktree persists across helper restart and native thread resume passed');
                    await reconnected.close();
                } finally {
                    await stopServer();
                    if(helper.exitCode!==null) helper=launch();
                    await ready();
                }
            }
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
            assert.equal((await reconnected.fetchWorkspace(retained.workspace,{timeout})).pinnedAt,pinnedSpace.pinnedAt);
            assert.equal((await reconnected.fetchWorkspace(homeWorkspace.id,{timeout})).pinnedAt,null);
            assert.equal((await reconnected.setWorkspacePinned(retained.workspace,false)).pinnedAt,null);
            console.log('Paseo workspace pins survive archive undo, reconnect and service restart');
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
