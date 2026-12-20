//! Explicit phone access to the AI Hub project registry. No listener is exposed.
//! All relay connections are outbound. Session secrets never enter SQLite or events.
pub(crate) mod channel;
mod credentials;
use credentials::{Identity, PairingFile};
mod projects;
mod protocol;
use crate::{publish, subscribe, with_hub, Res, V};
use base64::{
    engine::general_purpose::{STANDARD, URL_SAFE_NO_PAD},
    Engine,
};
use channel::Channel;
use futures_util::{SinkExt, StreamExt};
pub(crate) use protocol::host_block;
use qrcode::{Color, QrCode};
use serde_json::json;
use std::{
    cell::{Cell, RefCell},
    collections::{HashMap, VecDeque},
    rc::Rc,
    time::Duration,
};
use tokio::{
    net::TcpStream,
    task::{spawn_local, JoinHandle, JoinSet},
    time::{sleep, timeout, Instant},
};
use tokio_tungstenite::{
    connect_async_with_config,
    tungstenite::{protocol::WebSocketConfig, Message},
    MaybeTlsStream, WebSocketStream,
};
use uuid::Uuid;

const RELAY: &str = "relay.paseo.sh:443";
const HANDSHAKE: Duration = Duration::from_secs(15);
const MARKER: &str = "paseo-server.enabled";
type Socket = WebSocketStream<MaybeTlsStream<TcpStream>>;
struct Share {
    catalog: projects::Catalog,
    id: String,

    full: bool,
    remembered: bool,
    reused: bool,
    addr: String,
    tls: bool,
    pair: snow::Keypair,
    password: String,
    url: String,
    qr: Vec<String>,
    status: Cell<&'static str>,
    devices: RefCell<Vec<Rc<RefCell<V>>>>,
    revoked: Cell<bool>,
    // Retries after a phone loses connectivity should not run another turn.
    // Only retain opaque identifiers, never prompts, across connections.
    recent: RefCell<VecDeque<(String, String)>>,
}
struct Remote {
    share: Rc<Share>,
    task: JoinHandle<()>,
}
thread_local! {static REMOTE:RefCell<Option<Remote>>=const{RefCell::new(None)};}
fn restoring() -> bool {
    RESTORING.with(|s| s.borrow().is_some())
}
pub fn active() -> bool {
    REMOTE.with(|s| s.borrow().is_some()) || restoring()
}
pub fn stop() {
    // Cancellation also covers a pending credential read. Its blocking worker
    // only reads bytes and cannot activate a server on its own.
    if let Some(task) = RESTORING.with(|s| s.take()) {
        task.abort();
    }
    if let Some(r) = REMOTE.with(|s| s.take()) {
        r.share.revoked.set(true);
        r.task.abort();
    }
    let _ = with_hub(|ws| Ok(ws.sync_power()));
    publish(json!({"type":"remote","status":"off"}));
}
fn id() -> String {
    Uuid::new_v4().to_string()
}
// Serialize pairing changes across editor windows.
struct Changing;
thread_local! { static BUSY: Cell<bool> = const {Cell::new(false)}; }
impl Drop for Changing {
    fn drop(&mut self) {
        BUSY.with(|flag| flag.set(false));
    }
}
thread_local! {
    static RESTORING: RefCell<Option<JoinHandle<()>>> = const {RefCell::new(None)};
    static RESTORE_ERROR: RefCell<Option<String>> = const {RefCell::new(None)};
}
fn check_relay(addr: &str) -> Res<()> {
    if addr == RELAY
        || addr
            .parse::<std::net::SocketAddr>()
            .is_ok_and(|a| a.ip().is_loopback() && a.port() > 0)
    {
        return Ok(());
    }
    Err("AI_INVALID_REQUEST".into())
}
// Keep a stopped grant separate. Older builds read paseo_resume directly and
// must also respect Stop. A launch hint alone can never turn a server on.
fn disable_resume() -> Res<()> {
    with_hub(|ws| {
        ws.store.transaction(|| {
            ws.store.run(
                "INSERT OR REPLACE INTO paseo_stopped SELECT * FROM paseo_resume WHERE relay<>''",
                [],
            )?;
            ws.store.run("DELETE FROM paseo_resume", [])?;
            Ok(())
        })?;
        ws.set_marker(MARKER, false)
    })
}
fn saved_grant(ws: &crate::workspace::Workspace, stopped: bool) -> Res<Option<(String, bool)>> {
    let query = if stopped {
        "SELECT relay,fullAccess FROM paseo_stopped WHERE singleton=1"
    } else {
        "SELECT relay,fullAccess FROM paseo_resume WHERE singleton=1"
    };
    Ok(ws.store.run(query, [])?.first().and_then(|row| {
        let addr = row["relay"].as_str()?.to_owned();
        (!addr.is_empty()).then_some((addr, row["fullAccess"] == 1))
    }))
}
// Only explicit saved grants can resume. Never generate an identity on startup.
pub fn resume(ws: &crate::workspace::Workspace) {
    // Startup, a preference change and a closing editor may overlap. Never
    // replace an active channel or compete with a pairing change in progress.
    if active() || BUSY.with(Cell::get) {
        return;
    }
    let Ok(Some((addr, full))) = saved_grant(ws, false) else {
        return;
    };
    let root = ws.profile_dir.clone();
    let task = spawn_local(async move {
        let result = resume_inner(root, addr, full).await;
        RESTORING.with(|s| s.take());
        if !active() {
            let _ = with_hub(|ws| Ok(ws.sync_power()));
            RESTORE_ERROR.with(|e| e.replace(result.err()));
            publish(json!({"type":"remote","status":"off"}));
        }
        crate::wake();
    });
    RESTORING.with(|s| s.replace(Some(task)));
    publish(json!({"type":"remote","status":"connecting"}));
}
async fn resume_inner(root: String, addr: String, full: bool) -> Res<()> {
    check_relay(&addr)?;
    let file = PairingFile::new(&root, full, &addr)?;
    let saved = tokio::task::spawn_blocking(move || file.load())
        .await
        .map_err(|_| credentials::ERROR)??;
    if let Some(identity) = saved {
        activate(identity, addr, full, true, true)
    } else {
        forget_grant(&addr, full)?;
        Err("AI_PAIRING_MISSING".into())
    }
}
fn forget_grant(addr: &str, full: bool) -> Res<()> {
    with_hub(|ws| {
        ws.store.transaction(|| {
            let args = rusqlite::params![addr, full];
            ws.store.run(
                "DELETE FROM paseo_stopped WHERE relay=? AND fullAccess=?",
                args,
            )?;
            ws.store.run(
                "DELETE FROM paseo_resume WHERE relay=? AND fullAccess=?",
                args,
            )?;
            Ok(())
        })?;
        if saved_grant(ws, false)?.is_none() {
            ws.set_marker(MARKER, false)?;
        }
        Ok(())
    })
}
fn activate(
    identity: Identity,
    addr: String,
    full: bool,
    remembered: bool,
    reused: bool,
) -> Res<()> {
    let invalid = "AI_INVALID_REQUEST";
    let tls = addr == RELAY;
    let Identity {
        server,
        pair,
        password,
    } = identity;
    let offer = json!({"v":2,"serverId":server,"daemonPublicKeyB64":STANDARD.encode(&pair.public),
                "relay":{"endpoint":addr,"useTls":tls},"minimumSecurityMode":"protected"});
    let url = format!(
        "https://app.paseo.sh/#offer={}",
        URL_SAFE_NO_PAD.encode(offer.to_string())
    );
    let code = QrCode::new(url.as_bytes()).map_err(|_| invalid)?;
    let qr = code
        .to_colors()
        .chunks(code.width())
        .map(|row| {
            row.iter()
                .map(|c| if *c == Color::Dark { '1' } else { '0' })
                .collect()
        })
        .collect();
    let share = Rc::new(Share {
        catalog: with_hub(|ws| projects::Catalog::new(ws))?,
        id: server,
        full,
        remembered,
        reused,
        addr,
        tls,
        pair,
        password,
        url,
        qr,
        status: Cell::new("connecting"),
        devices: RefCell::default(),
        revoked: Cell::new(false),
        recent: RefCell::default(),
    });
    if remembered {
        with_hub(|ws| {
            ws.set_marker(MARKER, true)?;
            ws.store.transaction(|| {
                ws.store.run(
                    "INSERT OR REPLACE INTO paseo_resume VALUES(1,?,?)",
                    rusqlite::params![share.addr, full],
                )?;
                ws.store.run("DELETE FROM paseo_stopped", [])?;
                Ok(())
            })
        })?;
    } else {
        disable_resume()?;
    }
    RESTORE_ERROR.with(|e| e.take());
    let task = spawn_local(lifetime(share.clone()));
    REMOTE.with(|s| s.replace(Some(Remote { share, task })));
    let _ = with_hub(|ws| Ok(ws.sync_power()));
    publish(json!({"type":"remote","status":"connecting"}));
    Ok(())
}
pub(crate) fn bindings_changed(ws: &crate::Workspace) -> Res<()> {
    let active = REMOTE.with(|r| r.borrow().as_ref().map(|r| r.share.clone()));
    if let Some(s) = active {
        s.catalog.reload_bindings(ws)?;
    }
    Ok(())
}
// Desktop-only management stays available with phone sharing turned off.
pub fn desktop_archives(action: &str, opts: &V) -> Res<V> {
    let active = REMOTE.with(|r| r.borrow().as_ref().map(|r| r.share.clone()));
    with_hub(|ws| {
        let local;
        let catalog = if let Some(share) = &active {
            share.catalog.refresh(ws)?;
            &share.catalog
        } else {
            local = projects::Catalog::new(ws)?;
            &local
        };
        if action != "workspaceArchives" {
            let key = opts["workspaceId"].as_str().ok_or("AI_INVALID_REQUEST")?;
            let stamp = opts["archivedAt"].as_str().ok_or("AI_INVALID_REQUEST")?;
            if catalog.stamp(key).as_deref() != Some(stamp) {
                return Err("AI_ARCHIVE_STALE".into());
            }
            match action {
                "restoreWorkspace" => catalog.restore(ws, key, |_| Ok(()))?,
                "deleteWorkspace" => catalog.remove_archive(ws, key, stamp)?,
                _ => return Err("AI_INVALID_REQUEST".into()),
            }
        }
        Ok(json!({"workspaces":catalog.archives()}))
    })
}
pub async fn control(action: &str, opts: V) -> Res<V> {
    let _guard = if action != "remoteStatus" {
        if BUSY.with(|flag| flag.replace(true)) {
            return Err("AI_BUSY".into());
        }
        Some(Changing)
    } else {
        None
    };
    match action {
        "remoteStop" => {
            // Process shutdown calls stop() alone and keeps the grant enabled.
            stop();
            disable_resume()?;
            RESTORE_ERROR.with(|e| e.take());
        }
        "remoteStart" | "remoteForget" => {
            if active() {
                return Err("AI_BUSY".into());
            }
            let invalid = "AI_INVALID_REQUEST";
            // Never silently widen a grant made by an older, single-folder UI.
            if opts["scope"] != "allProjects" || !opts["cwd"].is_null() {
                return Err(invalid.into());
            }
            let full = opts["fullAccess"] == true;
            let restart = action == "remoteStart" && opts["resumeSaved"] == true;
            let remembered = restart || opts["remember"] == true;
            let addr = if restart {
                let (addr, permission) =
                    with_hub(|ws| saved_grant(ws, true))?.ok_or("AI_PAIRING_MISSING")?;
                if opts["fullAccess"].as_bool() != Some(permission) {
                    return Err("AI_INVALID_REQUEST".into());
                }
                addr
            } else {
                opts["relay"].as_str().unwrap_or(RELAY).to_owned()
            };
            check_relay(&addr)?;
            let root = with_hub(|ws| Ok(ws.profile_dir.clone()))?;
            if action == "remoteForget" {
                let file = PairingFile::new(&root, full, &addr)?;
                let forgotten = tokio::task::spawn_blocking(move || file.forget())
                    .await
                    .map_err(|_| credentials::ERROR)??;
                forget_grant(&addr, full)?;
                publish(json!({"type":"remote","status":"off"}));
                RESTORE_ERROR.with(|e| e.take());
                return Ok(json!({"status":"off","forgotten":forgotten}));
            }
            if restart {
                resume_inner(root, addr, full).await?;
            } else {
                let (identity, reused) = if remembered {
                    let file = PairingFile::new(&root, full, &addr)?;
                    tokio::task::spawn_blocking(move || file.load_or_create())
                        .await
                        .map_err(|_| credentials::ERROR)??
                } else {
                    (Identity::fresh()?, false)
                };
                activate(identity, addr, full, remembered, reused)?;
            }
        }
        _ => {}
    }
    if let Some(status) = REMOTE.with(|s|s.borrow().as_ref().map(|r|{
        let s=&r.share;
        let devices=s.devices.borrow();
        let mut result=json!({"status":s.status.get(),"connections":devices.len(),
            "devices":devices.iter().map(|d| d.borrow().clone()).collect::<Vec<_>>(),"scope":"allProjects","fullAccess":s.full,"remembered":s.remembered,"autoResume":s.remembered,"reused":s.reused});
        if opts["publicOnly"]!=true && !(action=="remoteStart" && s.reused){
            result["offer"]=json!(s.url);
            result["qr"]=json!(s.qr);
            result["password"]=json!(s.password);
        }
        result
    })) {
        return Ok(status)
    }
    let (enabled, saved) =
        with_hub(|ws| Ok((saved_grant(ws, false)?.is_some(), saved_grant(ws, true)?)))?;
    Ok(
        json!({"status":"off","connections":0,"devices":[],"restoring":restoring(),"autoResume":enabled,
        "savedFullAccess":saved.map(|(_,full)| full),
        "restoreError":RESTORE_ERROR.with(|e|e.borrow().clone())}),
    )
}
impl Share {
    fn previous(&self, key: &str) -> Option<String> {
        self.recent
            .borrow()
            .iter()
            .find(|(k, _)| k == key)
            .map(|(_, id)| id.clone())
    }
    fn remember(&self, key: String, id: &str) {
        let mut recent = self.recent.borrow_mut();
        if recent.len() >= 512 {
            recent.pop_front();
        }
        recent.push_back((key, id.to_owned()));
    }
    fn notify(&self, phase: &'static str) {
        if !self.revoked.get() && (self.status.replace(phase) != phase || phase == "connected") {
            publish(json!({"type":"remote","status":phase}));
        }
    }
    async fn connect(&self, connection: Option<&str>) -> Option<Socket> {
        let scheme = if self.tls { "wss" } else { "ws" };
        let mut url = format!(
            "{scheme}://{}/ws?serverId={}&role=server&v=2",
            self.addr, self.id
        );
        if let Some(cid) = connection {
            url.push_str("&connectionId=");
            url.extend(form_urlencoded::byte_serialize(cid.as_bytes()));
        }
        let max = if connection.is_none() {
            1 << 16
        } else {
            12 << 20
        };
        let cfg = WebSocketConfig::default()
            .max_message_size(Some(max))
            .max_frame_size(Some(max));
        Some(
            timeout(
                HANDSHAKE,
                connect_async_with_config(url.as_str(), Some(cfg), true),
            )
            .await
            .ok()?
            .ok()?
            .0,
        )
    }
}
// Stay reachable until the user revokes sharing, including across long
// periods without a phone. Network failures back off without an idle timer.
async fn lifetime(share: Rc<Share>) {
    let mut backoff = 1;
    loop {
        let since = Instant::now();
        control_socket(share.clone()).await;
        share.notify("retrying");
        if since.elapsed() > Duration::from_secs(45) {
            backoff = 1
        }
        sleep(Duration::from_secs(backoff)).await;
        backoff = (backoff * 2).min(30);
    }
}
async fn control_socket(share: Rc<Share>) -> Option<()> {
    let mut socket = share.connect(None).await?;
    let mut tasks = JoinSet::new();
    let mut connections = HashMap::<String, tokio::task::AbortHandle>::new();
    let mut heartbeat = tokio::time::interval(Duration::from_secs(25));
    let mut last = Instant::now();
    let mut ready = false;
    loop {
        tokio::select! {
            _=heartbeat.tick()=>{
                if last.elapsed()>Duration::from_secs(65)||!ready&&last.elapsed()>HANDSHAKE{return None}
                send(&mut socket,Message::Ping(Default::default())).await?;
            }
            _=tasks.join_next(),if !tasks.is_empty()=>{connections.retain(|_,handle|!handle.is_finished());}
            frame=socket.next()=>{
                let msg=frame?.ok()?;
                last=Instant::now();
                let body=match msg{
                    Message::Text(s)=>serde_json::from_str::<V>(&s).ok()?,
                    Message::Binary(bytes)=>serde_json::from_slice::<V>(&bytes).ok()?,
                    Message::Close(_)=>return None,
                    Message::Ping(_)=>{socket.flush().await.ok()?;continue},
                    _=>continue
                };
                let kind=body["type"].as_str()?;
                if kind=="ping"{send(&mut socket,Message::text(json!({"type":"pong"}).to_string())).await?;}
                if !matches!(kind,"ping"|"pong"|"connected"|"disconnected"|"sync"){continue}
                if !ready{ready=true;share.notify("ready")}
                if kind=="disconnected"{
                    if let Some(handle)=body["connectionId"].as_str().and_then(|id|connections.remove(id)){handle.abort()}
                    continue
                }
                let ids=match kind{
                    "sync"=>body["connectionIds"].as_array()?.as_slice(),
                    "connected"=>std::slice::from_ref(&body["connectionId"]),
                    _=>continue
                };
                for cid in ids.iter().filter_map(V::as_str){
                    if cid.is_empty()||cid.len()>256||connections.len()>=8||connections.contains_key(cid){continue}
                    let s=share.clone();let id=cid.to_owned();
                    let handle=tasks.spawn_local(async move{
                        if let Some(socket)=s.connect(Some(&id)).await{data_socket(s,socket).await;}
                    });
                    connections.insert(cid.into(),handle);
                }
            }
        }
    }
}
async fn send(ws: &mut Socket, msg: Message) -> Option<()> {
    timeout(HANDSHAKE, ws.send(msg)).await.ok()?.ok()
}
async fn next(ws: &mut Socket) -> Option<Message> {
    loop {
        match ws.next().await?.ok()? {
            Message::Ping(_) => ws.flush().await.ok()?,
            Message::Pong(_) => continue,
            Message::Close(_) => return None,
            data => return Some(data),
        }
    }
}
// Retain only display metadata during the authenticated socket lifetime.
// A reconnect may overlap the previous socket and reuse its client ID.
struct Client(Rc<Share>, Rc<RefCell<V>>);
impl Client {
    // Connection-local milestones. A catalog response alone never implies consent.
    fn scratchpad_progress(&self, response: &str) {
        let mut device = self.1.borrow_mut();
        let next = match (device["scratchpad"].as_str(), response) {
            (Some("waiting"), "plugin.catalog.get.response") => "catalog",
            (Some("waiting" | "catalog"), "plugin.rpc.subscribe.response") => "opened",
            _ => return,
        };
        device["scratchpad"] = next.into();
        drop(device);
        publish(json!({"type":"remote","status":"devices"}));
    }
}
impl Drop for Client {
    fn drop(&mut self) {
        let s = &self.0;
        s.devices.borrow_mut().retain(|d| !Rc::ptr_eq(d, &self.1));
        if s.status.get() == "connected" {
            s.notify(if s.devices.borrow().is_empty() {
                "ready"
            } else {
                "connected"
            })
        }
    }
}
fn device_info(hello: &V, full: bool) -> V {
    let mut out = json!({
        "connectedAt": crate::workspace::now(),
        "authMethod":"password",
        "access": if full {"full-access"} else {"restricted"},
    });
    let info = &hello["clientInfo"];
    for (obj, key, limit) in [
        (hello, "clientType", 32),
        (hello, "appVersion", 48),
        (info, "name", 128),
        (info, "appKind", 32),
        (info, "platform", 16),
        (info, "deviceModel", 96),
        (info, "osName", 48),
        (info, "osVersion", 48),
        (info, "browserName", 48),
    ] {
        if let Some(raw) = obj[key].as_str() {
            let clean: String = raw
                .trim()
                .chars()
                .take(limit)
                .filter(|c| {
                    !c.is_control()
                        && !matches!(c, '\u{202a}'..='\u{202e}' | '\u{2066}'..='\u{2069}')
                })
                .collect();
            if !clean.trim().is_empty() {
                out[key] = clean.into();
            }
        }
    }
    if full && out["clientType"] == "mobile" {
        out["scratchpad"] = "waiting".into();
    }
    out
}
async fn authenticate(ws: &mut Socket, s: &Share) -> Option<(Channel, V, bool)> {
    let Message::Text(hello) = next(ws).await? else {
        return None;
    };
    let (mut channel, ready) = Channel::accept(&hello, &s.pair)?;
    send(ws, Message::text(ready.clone())).await?;
    let auth = loop {
        let frame = next(ws).await?;
        if matches!(&frame,Message::Text(t) if t==&hello) {
            send(ws, Message::text(ready.clone())).await?;
            continue;
        }
        break channel.open(frame)?;
    };
    if auth["type"] != "hello"
        || auth["protocolVersion"] != 1
        || auth["clientId"].as_str()?.is_empty()
    {
        return None;
    }
    let pass = auth["auth"]["password"].as_str().unwrap_or("");
    if auth["auth"]["kind"] != "password" || pass != s.password {
        let why = if pass.is_empty() {
            "password_required"
        } else {
            "incorrect_password"
        };
        send(
            ws,
            channel.seal(&json!({"type":"hello.rejected","reason":why,"accepts":["password"]}))?,
        )
        .await?;
        let _ = ws.close(None).await;
        return None;
    }
    Some((
        channel,
        device_info(&auth, s.full),
        auth["capabilities"]["owned_subscriptions"] == true,
    ))
}
async fn data_socket(s: Rc<Share>, mut ws: Socket) -> Option<()> {
    let (mut channel, device, owned) =
        timeout(HANDSHAKE, authenticate(&mut ws, &s)).await.ok()??;
    if s.revoked.get() {
        return None;
    }
    let mut state = protocol::Session::new(&s);
    state.owned = s.full && owned;
    state.device = device["name"]
        .as_str()
        .or_else(|| device["deviceModel"].as_str())
        .unwrap_or("Paseo")
        .to_owned();
    let client = Client(s.clone(), Rc::new(RefCell::new(device)));
    s.devices.borrow_mut().push(client.1.clone());
    s.notify("connected");
    let (files, mut updates) = crate::files::Session::new();
    let (mut git, mut changes) = crate::files::checkout::Session::new();
    let mut events = subscribe();
    let mut notes = futures_util::stream::FuturesUnordered::new();
    // Forwarding can take a full network round trip. Keep the mobile upload
    // window separate so that it cannot consume the ordinary note RPC slots.
    let mut uploads = futures_util::stream::FuturesUnordered::new();
    let hello = state.info();
    send(&mut ws, channel.seal(&hello)?).await?;
    loop {
        let output = tokio::select! {
            packet=next(&mut ws)=>{
                let (kind, data)=channel.open_record(packet?)?;
                if s.revoked.get(){return None}
                let fits_block=data.len()<=352*1024;
                let mut frame:V=if kind==0 {
                    serde_json::from_slice(&data).ok()?
                } else {
                    protocol::pad_block(&data,s.full)?
                };
                drop(data);
                match frame["type"].as_str()?{
                    "ping"=>vec![json!({"type":"pong"})],
                    "session" if crate::files::checkout::accepts(&frame["message"])=>{
                        git.request(frame["message"].take(),s.full)
                    },
                    "session" if crate::files::accepts(&frame["message"])=>{
                        let m=&frame["message"];
                        match files.respond(m,s.full).await{
                            crate::files::Reply::Json(v)=>vec![v],
                            crate::files::Reply::Bytes(meta,bytes)=>{
                                let id=m["requestId"].as_str()?;
                                let header=serde_json::to_vec(&meta).ok()?;
                                let mut data=Vec::with_capacity(64*1024+257);
                                data.extend_from_slice(&[0x10,id.len() as u8]);
                                data.extend_from_slice(id.as_bytes());
                                let prefix=data.len();
                                data.extend_from_slice(&(header.len() as u16).to_be_bytes());
                                data.extend_from_slice(&header);
                                if s.revoked.get(){return None}
                                send(&mut ws,channel.binary_frame(&data)?).await?;
                                for chunk in bytes.chunks(64*1024) {
                                    if s.revoked.get(){return None}
                                    data.truncate(prefix);
                                    data[0]=0x11;
                                    data.extend_from_slice(chunk);
                                    send(&mut ws,channel.binary_frame(&data)?).await?;
                                }
                                data.truncate(prefix);
                                data[0]=0x12;
                                send(&mut ws,channel.binary_frame(&data)?).await?;
                                vec![]
                            }
                        }
                    },
                    "session"=>{
                        let m=&mut frame["message"];
                        let (queue,limit)=if fits_block && m["input"]["op"]=="filePut" {
                            (&mut uploads,10)
                        } else {
                            (&mut notes,4)
                        };
                        if m["type"]=="plugin.rpc.invoke.request" && queue.len()>=limit {
                            vec![json!({"type":"session","message":{"type":"rpc_error",
                                "payload":{"requestId":m["requestId"],"error":"AI_BUSY"}}})]
                        } else if let Some(call)=state.pad_call(m) {
                            queue.push(call);
                            continue
                        } else {
                            if m["type"]=="subscription.release.request"{
                                if let Some(id)=m["subscriptionId"].as_str(){files.release(id);git.release(id)}
                            }
                            state.request(m)
                        }
                    },
                    _=>return None
                }
            },
            Some(reply)=notes.next(),if !notes.is_empty()=>vec![reply],
            Some(reply)=uploads.next(),if !uploads.is_empty()=>vec![reply],
            Some(reply)=changes.recv()=>match reply.current(){
                Some(frame) if frame["message"]["type"]=="checkout_status_update"=>state.route(vec![frame]),
                Some(frame)=>vec![frame],
                None=>continue,
            },
            Some(update)=updates.recv()=>vec![json!({"type":"session","message":{"type":"fs.file.update","payload":update}})],
            event=events.recv()=>state.event(event.ok()?.as_ref()),
        };
        for frame in output {
            if s.revoked.get() {
                return None;
            }
            send(&mut ws, channel.seal(&frame)?).await?;
            if let Some(kind @ ("plugin.catalog.get.response" | "plugin.rpc.subscribe.response")) =
                frame["message"]["type"].as_str()
            {
                client.scratchpad_progress(kind);
            }
        }
    }
}
