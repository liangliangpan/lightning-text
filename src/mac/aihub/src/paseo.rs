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
const IDLE_LIMIT: Duration = Duration::from_secs(600);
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
    users: Cell<usize>,
    last: Cell<Instant>,
    revoked: Cell<bool>,
    policy_changed: tokio::sync::Notify,
    // Retries after a phone loses connectivity should not run another turn.
    // Only retain opaque identifiers, never prompts, across connections.
    recent: RefCell<VecDeque<(String, String)>>,
}
struct Remote {
    share: Rc<Share>,
    task: JoinHandle<()>,
}
thread_local! {static REMOTE:RefCell<Option<Remote>>=const{RefCell::new(None)};}
pub fn active() -> bool {
    REMOTE.with(|s| s.borrow().is_some()) || RESTORING.with(Cell::get)
}
pub fn stop() {
    if let Some(r) = REMOTE.with(|s| s.take()) {
        r.share.revoked.set(true);
        r.task.abort();
        let _ = with_hub(|ws| Ok(ws.sync_power()));
        publish(json!({"type":"remote","status":"off"}));
    }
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
    static RESTORING: Cell<bool> = const {Cell::new(false)};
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
fn save_resume(addr: &str, full: bool) -> Res<()> {
    with_hub(|ws| {
        ws.store.run(
            "INSERT OR REPLACE INTO paseo_resume VALUES(1,?,?)",
            rusqlite::params![addr, full],
        )?;
        Ok(())
    })
}
pub fn policy_changed() {
    REMOTE.with(|s| {
        if let Some(r) = s.borrow().as_ref() {
            r.share.last.set(Instant::now());
            r.share.policy_changed.notify_one();
        }
    });
}
// Only explicit saved grants can resume. Never generate an identity on startup.
pub fn resume(root: &str) {
    let Ok(rows) = with_hub(|ws| {
        ws.store.run(
            "SELECT relay,fullAccess FROM paseo_resume WHERE singleton=1",
            [],
        )
    }) else {
        return;
    };
    let Some(saved) = rows.first() else {
        return;
    };
    let addr = saved["relay"].as_str().unwrap_or("").to_owned();
    if addr.is_empty() {
        return;
    }
    let full = saved["fullAccess"] == 1;
    let root = root.to_owned();
    RESTORING.with(|s| s.set(true));
    BUSY.with(|s| s.set(true));
    spawn_local(async move {
        let guard = Changing;
        let result = resume_inner(root, addr, full).await;
        RESTORING.with(|s| s.set(false));
        drop(guard);
        if !active() {
            let _ = with_hub(|ws| Ok(ws.sync_power()));
            RESTORE_ERROR.with(|e| e.replace(result.err()));
            publish(json!({"type":"remote","status":"off"}));
        }
        crate::wake();
    });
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
        save_resume("", false)?;
        Err("AI_PAIRING_MISSING".into())
    }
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
        users: Cell::new(0),
        last: Cell::new(Instant::now()),
        revoked: Cell::new(false),
        policy_changed: tokio::sync::Notify::new(),
        recent: RefCell::default(),
    });
    if remembered {
        save_resume(&share.addr, full)?
    } else {
        save_resume("", false)?
    }
    RESTORE_ERROR.with(|e| e.take());
    let task = spawn_local(lifetime(share.clone()));
    REMOTE.with(|s| s.replace(Some(Remote { share, task })));
    let _ = with_hub(|ws| Ok(ws.sync_power()));
    publish(json!({"type":"remote","status":"connecting"}));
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
            // Only an explicit stop opts out. Process shutdown and idle timeout
            // must leave the saved reconnect preference intact.
            stop();
            save_resume("", false)?;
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
            let remembered = opts["remember"] == true;
            let addr = opts["relay"].as_str().unwrap_or(RELAY).to_owned();
            check_relay(&addr)?;
            let root = std::env::args().nth(1).ok_or(invalid)?;
            if action == "remoteForget" {
                let file = PairingFile::new(&root, full, &addr)?;
                let forgotten = tokio::task::spawn_blocking(move || file.forget())
                    .await
                    .map_err(|_| credentials::ERROR)??;
                with_hub(|ws| {
                    ws.store.run("UPDATE paseo_resume SET relay='', fullAccess=0 WHERE relay=? AND fullAccess=?",rusqlite::params![addr,full])
                })?;
                RESTORE_ERROR.with(|e| e.take());
                return Ok(json!({"status":"off","forgotten":forgotten}));
            }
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
        _ => {}
    }
    Ok(REMOTE.with(|s|s.borrow().as_ref().map(|r|{
        let s=&r.share;
        let mut result=json!({"status":s.status.get(),"connections":s.users.get(),"scope":"allProjects","fullAccess":s.full,"remembered":s.remembered,"reused":s.reused});
        if opts["publicOnly"]!=true && !(action=="remoteStart" && s.reused){
            result["offer"]=json!(s.url);
            result["qr"]=json!(s.qr);
            result["password"]=json!(s.password);
        }
        result
    }).unwrap_or_else(||json!({"status":"off","restoring":RESTORING.with(Cell::get),
        "restoreError":RESTORE_ERROR.with(|e|e.borrow().clone())}))))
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
// Disconnection records the start of the idle period. A pending wakeup for
// an older deadline must not restart the countdown when it fires.
fn idle_deadline(now: Instant, last: Instant, users: usize) -> Option<Instant> {
    let deadline = if users == 0 { last } else { now } + IDLE_LIMIT;
    (deadline > now).then_some(deadline)
}

async fn lifetime(share: Rc<Share>) {
    let mut backoff = 1;
    let control = async {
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
    };
    let expiry = async {
        loop {
            if share.remembered && with_hub(|ws| Ok(ws.keep_alive)).unwrap_or(false) {
                share.policy_changed.notified().await;
                continue;
            }
            let Some(deadline) = idle_deadline(Instant::now(), share.last.get(), share.users.get())
            else {
                break;
            };
            tokio::select! {
                _=tokio::time::sleep_until(deadline)=>{},
                _=share.policy_changed.notified()=>{},
            }
        }
    };
    tokio::select! {_=control=>{},_=expiry=>{}}
    if !share.revoked.get() {
        stop()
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
struct Client(Rc<Share>);
impl Drop for Client {
    fn drop(&mut self) {
        let s = &self.0;
        s.users.set(s.users.get().saturating_sub(1));
        s.last.set(Instant::now());
        if s.status.get() == "connected" {
            s.notify(if s.users.get() == 0 {
                "ready"
            } else {
                "connected"
            })
        }
    }
}
async fn authenticate(ws: &mut Socket, s: &Share) -> Option<Channel> {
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
    Some(channel)
}
async fn data_socket(s: Rc<Share>, mut ws: Socket) -> Option<()> {
    let mut channel = timeout(HANDSHAKE, authenticate(&mut ws, &s)).await.ok()??;
    if s.revoked.get() {
        return None;
    }
    s.users.set(s.users.get() + 1);
    s.notify("connected");
    let _client = Client(s.clone());
    let mut state = protocol::Session::new(&s);
    let mut events = subscribe();
    let hello = state.info();
    send(&mut ws, channel.seal(&hello)?).await?;
    loop {
        let output = tokio::select! {
            packet=next(&mut ws)=>{
                let frame=channel.open(packet?)?;
                if s.revoked.get(){return None}
                match frame["type"].as_str()?{
                    "ping"=>vec![json!({"type":"pong"})],
                    "session"=>state.request(&frame["message"]),
                    _=>return None
                }
            },
            event=events.recv()=>state.event(event.ok()?.as_ref()),
        };
        for frame in output {
            if s.revoked.get() {
                return None;
            }
            send(&mut ws, channel.seal(&frame)?).await?;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn idle_expiry_follows_last_disconnect() {
        let start = Instant::now();
        let first = start + IDLE_LIMIT;
        let disconnect = start + Duration::from_secs(30);
        assert_eq!(idle_deadline(first, start, 0), None);
        assert!(idle_deadline(first, start, 1).is_some());
        let deadline = disconnect + IDLE_LIMIT;
        assert_eq!(idle_deadline(first, disconnect, 0), Some(deadline));
        assert_eq!(idle_deadline(deadline, disconnect, 0), None);
    }
}
