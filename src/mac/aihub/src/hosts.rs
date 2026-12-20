//! One outgoing Paseo connection per saved host, shared across editor windows.
//! This is deliberately separate from the server's local Workspace. A request
//! carrying a stale destination must never run against a different host.
mod adapter;
mod storage;
mod transport;

use crate::{publish, Res, V};
use adapter::Adapter;
use serde_json::json;
use std::{
    cell::{Cell, RefCell},
    collections::HashMap,
    rc::Rc,
    time::{Duration, Instant},
};
use storage::Storage;
use tokio::{
    sync::{mpsc, oneshot},
    task::{spawn_local, JoinHandle},
    time::{sleep, timeout},
};
use transport::Transport;
use uuid::Uuid;

const OFFLINE: &str = "AI_HOST_OFFLINE";
const CHANGED: &str = "AI_HOST_CHANGED";
const INVALID: &str = "AI_INVALID_REQUEST";
const LOCAL: &str = "local";
const RPC_LIMIT: Duration = Duration::from_secs(12);

struct Inner {
    id: String,
    info: V,
    outgoing: mpsc::Sender<V>,
    replies: RefCell<HashMap<String, oneshot::Sender<Res<V>>>>,
}
#[derive(Clone)]
struct Client(Rc<Inner>);

impl Client {
    fn info(&self) -> V {
        self.0.info.clone()
    }
    fn emit(&self, mut event: V) {
        // A previous connection can still finish work after a reconnect.
        let current = HOSTS.with(|m| {
            let slot = m.borrow();
            let Some(h) = slot.as_ref() else { return false };
            // Inactive hosts may invalidate the task overview and notes, never forward chat content.
            (event["type"] == "state"
                || event["type"] == "scratchpad"
                || event["type"] == "taskAlert"
                || h.config["active"] == self.0.id)
                && h.links
                    .get(&self.0.id)
                    .and_then(|l| l.client.as_ref())
                    .is_some_and(|c| Rc::ptr_eq(&c.0, &self.0))
        });
        if current {
            event["_host"] = self.0.id.as_str().into();
            publish(event)
        }
    }
    async fn notify(&self, message: V) -> Res<()> {
        self.0.outgoing.try_send(message).map_err(|e| match e {
            mpsc::error::TrySendError::Full(_) => "AI_BUSY".into(),
            mpsc::error::TrySendError::Closed(_) => OFFLINE.into(),
        })
    }
    async fn rpc(&self, mut message: V) -> Res<V> {
        let key = Uuid::new_v4().to_string();
        message["requestId"] = json!(key);
        let (send, recv) = oneshot::channel();
        self.notify(message).await?;
        // Removing an editor can cancel RPC futures before their timeout.
        self.0
            .replies
            .borrow_mut()
            .retain(|_, reply| !reply.is_closed());
        self.0.replies.borrow_mut().insert(key.clone(), send);
        let result = timeout(RPC_LIMIT, recv).await;
        self.0.replies.borrow_mut().remove(&key);
        result
            .map_err(|_| "AI_HOST_TIMEOUT")?
            .map_err(|_| OFFLINE)?
    }
    fn receive(&self, adapter: &Adapter, mut msg: V) {
        if let Some(key) = msg["payload"]["requestId"].as_str() {
            let reply = self.0.replies.borrow_mut().remove(key);
            if let Some(reply) = reply {
                let payload = msg["payload"].take();
                let result = if msg["type"] == "rpc_error"
                    || payload["status"] == "agent_create_failed"
                    || payload["error"].is_string()
                    || payload["accepted"] == false
                {
                    let error = payload["error"].as_str().unwrap_or("AI_HOST_PROTOCOL");
                    Err(error.chars().take(256).collect())
                } else {
                    Ok(payload)
                };
                let _ = reply.send(result);
                return;
            }
        }
        adapter.event(&msg);
    }
    async fn heartbeat(&self) -> Res<()> {
        loop {
            let start = Instant::now();
            let sent = std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap_or_default()
                .as_millis() as u64;
            self.rpc(json!({"type":"ping","clientSentAt":sent})).await?;
            let ms = start.elapsed().as_millis().clamp(1, 999999) as u64;
            update(&self.0.id, |link| {
                link.latency = Some(ms);
                link.status = "connected";
            });
            sleep(Duration::from_secs(30)).await;
        }
    }
}

struct Link {
    task: JoinHandle<()>,
    status: &'static str,
    latency: Option<u64>,
    error: Option<String>,
    client: Option<Client>,
    adapter: Option<Rc<Adapter>>,
}
impl Link {
    fn disconnect(&mut self) {
        if let Some(client) = self.client.take() {
            client.0.replies.borrow_mut().clear();
        }
        self.adapter = None;
        self.latency = None;
    }
}
impl Drop for Link {
    fn drop(&mut self) {
        self.task.abort();
        self.disconnect();
    }
}

struct Hosts {
    config: V,
    storage: Storage,
    links: HashMap<String, Link>,
    background: bool,
}
thread_local! {
    static PAD_USERS: Cell<usize> = const {Cell::new(0)};
    static HOSTS: RefCell<Option<Hosts>> = const {RefCell::new(None)};
}
fn update(id: &str, change: impl FnOnce(&mut Link)) {
    HOSTS.with(|slot| {
        let mut guard = slot.borrow_mut();
        if let Some(manager) = guard.as_mut() {
            if let Some(link) = manager.links.get_mut(id) {
                let connected = link.status == "connected";
                change(link);
                if connected != (link.status == "connected") {
                    pad_link_changed(id);
                }
                manager.changed();
            }
        }
    })
}
async fn connected(id: &str, mut socket: Transport, info: V) -> Res<()> {
    let (outgoing, mut receiver) = mpsc::channel::<V>(64);
    let client = Client(Rc::new(Inner {
        id: id.into(),
        info,
        outgoing,
        replies: RefCell::default(),
    }));
    let adapter = Rc::new(Adapter::new(client.clone()));
    update(id, |l| {
        l.client = Some(client.clone());
        l.adapter = Some(adapter.clone());
        l.error = None;
    });
    let drive = async {
        loop {
            tokio::select! {
                data=socket.recv()=>client.receive(&adapter,data?),
                message=receiver.recv()=>{
                    let m=message.ok_or(OFFLINE)?;
                    socket.expire_downloads(|id|client.0.replies.borrow().contains_key(id));
                    timeout(RPC_LIMIT,socket.send(&m)).await.map_err(|_|OFFLINE)??;
                }
            }
        }
    };
    tokio::select! {res=drive=>res,res=client.heartbeat()=>res}
}
async fn supervise(id: String, address: String, password: String) {
    let mut delay = 2;
    loop {
        let started = Instant::now();
        let result = match transport::connect(&address, &password).await {
            Ok((socket, info)) => connected(&id, socket, info).await,
            Err(e) => Err(e),
        };
        let error = result.err().unwrap_or_else(|| OFFLINE.into());
        let retry = matches!(error.as_str(), OFFLINE | "AI_HOST_TIMEOUT");
        update(&id, |link| {
            link.disconnect();
            link.status = if matches!(error.as_str(), transport::AUTH | transport::REQUIRED) {
                "auth"
            } else {
                "offline"
            };
            link.error = Some(error);
        });
        if !retry {
            return;
        }
        if started.elapsed().as_secs() >= 30 {
            delay = 2
        }
        sleep(Duration::from_secs(delay)).await;
        delay = (delay * 2).min(60);
        update(&id, |l| l.status = "connecting");
    }
}
impl Hosts {
    fn new(root: &str, only: Option<&str>) -> Res<Self> {
        let storage = Storage::open(root)?;
        let config = storage.load()?;
        let mut manager = Self {
            config,
            storage,
            links: HashMap::new(),
            background: only.is_some(),
        };
        manager.connect_missing(only);
        Ok(manager)
    }
    fn connect_missing(&mut self, only: Option<&str>) {
        for row in self.config["hosts"].as_array().unwrap() {
            let id = row["id"].as_str().unwrap();
            if only.is_none_or(|target| target == id) && !self.links.contains_key(id) {
                Self::launch(&mut self.links, row)
            }
        }
    }
    fn launch(links: &mut HashMap<String, Link>, row: &V) {
        let id = row["id"].as_str().unwrap().to_owned();
        let task = spawn_local(supervise(
            id.clone(),
            row["address"].as_str().unwrap().into(),
            row["password"].as_str().unwrap().into(),
        ));
        links.insert(
            id,
            Link {
                task,
                status: "connecting",
                latency: None,
                error: None,
                client: None,
                adapter: None,
            },
        );
    }
    fn snapshot(&self) -> V {
        let mut rows = vec![
            json!({"id":LOCAL,"name":"Local","connected":true,"status":"connected","latencyMs":0}),
        ];
        for row in self.config["hosts"].as_array().unwrap() {
            let id = row["id"].as_str().unwrap();
            if let Some(link) = self.links.get(id) {
                rows.push(
                    json!({"id":id,"name":row["name"],"connected":link.status=="connected",
                    "latencyMs":link.latency,"status":link.status,"error":link.error}),
                );
            }
        }
        json!({"active":self.config["active"],"hosts":rows})
    }
    fn changed(&self) {
        let mut event = self.snapshot();
        event["type"] = "hosts".into();
        publish(event);
    }
    fn manage(&mut self, action: &str, o: &V) -> Res<V> {
        if action == "hostList" {
            return Ok(self.snapshot());
        }
        let mut next = self.config.clone();
        let id = if action == "hostAdd" {
            Uuid::new_v4().to_string()
        } else {
            o["id"].as_str().ok_or(INVALID)?.to_owned()
        };
        let mut launch = false;
        let name = o["name"].as_str().unwrap_or("").trim();
        let connection = || {
            json!({"id":id,"name":name,"address":o["address"].as_str().unwrap_or("").trim(),
            "password":o["password"].as_str().unwrap_or("")})
        };
        if action == "hostSwitch" {
            if id != LOCAL && !self.links.get(&id).is_some_and(|l| l.status == "connected") {
                return Err(OFFLINE.into());
            }
            next["active"] = json!(id);
        } else {
            let rows = next["hosts"].as_array_mut().unwrap();
            if action == "hostAdd" {
                rows.push(connection());
                launch = true;
            } else {
                let index = rows.iter().position(|r| r["id"] == id).ok_or(INVALID)?;
                match action {
                    "hostDelete" => {
                        if self.config["active"] == id {
                            return Err("AI_HOST_ACTIVE".into());
                        }
                        rows.remove(index);
                    }
                    "hostRename" => rows[index]["name"] = name.into(),
                    "hostEdit" => {
                        rows[index] = connection();
                        launch = true;
                    }
                    "hostReconnect" => launch = true,
                    _ => return Err(INVALID.into()),
                }
            }
        }
        if next != self.config {
            self.storage.save(&next)?;
            if next["active"] != self.config["active"] {
                let old = self.config["active"].as_str().unwrap_or(LOCAL);
                if let Some(adapter) = self.links.get(old).and_then(|l| l.adapter.as_ref()) {
                    adapter.leave_workspace();
                }
            }
            self.config = next;
        }
        if action == "hostDelete" {
            self.links.remove(&id);
        }
        if launch {
            let row = self.config["hosts"]
                .as_array()
                .unwrap()
                .iter()
                .find(|a| a["id"] == id)
                .ok_or(INVALID)?;
            Self::launch(&mut self.links, row);
        }
        if launch || matches!(action, "hostDelete" | "hostRename") {
            pad_link_changed(&id);
        }
        self.changed();
        Ok(self.snapshot())
    }
}

pub fn close() {
    HOSTS.with(|slot| slot.take());
}
pub fn manage(action: &str, o: &V) -> Res<V> {
    HOSTS.with(|slot| {
        let mut guard = slot.borrow_mut();
        if guard.is_none() {
            let root = crate::with_hub(|_| {
                std::env::args()
                    .nth(1)
                    .ok_or_else(|| "AI_STORAGE_ERROR".into())
            })?;
            *guard = Some(Hosts::new(&root, None)?);
        }
        let hosts = guard.as_mut().unwrap();
        if hosts.background {
            hosts.connect_missing(None);
            hosts.background = false;
        }
        hosts.manage(action, o)
    })
}

fn pad_link_changed(id: &str) {
    publish(json!({"type":"scratchpadLink","_host":id}));
}

// The last editor can leave while a phone is subscribed. Keep only the
// upstream note connection, and only while a reader or RPC still needs it.
pub fn editor_idle() {
    let target = crate::with_hub(|ws| ws.pad_target()).ok();
    HOSTS.with(|slot| {
        let mut guard = slot.borrow_mut();
        if PAD_USERS.get() == 0 || target.as_deref().is_none_or(|id| id == LOCAL) {
            guard.take();
        } else if let Some(hosts) = guard.as_mut() {
            hosts.background = true;
            hosts.links.retain(|id, _| Some(id) == target.as_ref());
        }
    });
}

pub struct PadLease;
impl PadLease {
    pub fn new() -> Self {
        PAD_USERS.set(PAD_USERS.get() + 1);
        Self
    }
}
impl Drop for PadLease {
    fn drop(&mut self) {
        PAD_USERS.set(PAD_USERS.get() - 1);
        if PAD_USERS.get() == 0 {
            HOSTS.with(|slot| {
                let mut guard = slot.borrow_mut();
                if guard.as_ref().is_some_and(|h| h.background) {
                    guard.take();
                }
            });
        }
    }
}

pub async fn mobile_pad(target: &str, input: &V, author: &str) -> Res<V> {
    if target == LOCAL {
        return crate::with_hub(|ws| {
            if ws.pad_target()? != target {
                return Err("AI_PAD_CHANGED".into());
            }
            ws.pad_request(input, author)
        });
    }
    let _lease = PadLease::new();
    // A server restored without a desktop must not dial unrelated Hosts.
    HOSTS.with(|slot| -> Res<()> {
        let mut guard = slot.borrow_mut();
        if guard.is_none() {
            let root = std::env::args().nth(1).ok_or("AI_STORAGE_ERROR")?;
            *guard = Some(Hosts::new(&root, Some(target))?);
        }
        Ok(())
    })?;
    let mut events = crate::subscribe();
    let source = timeout(RPC_LIMIT, async {
        loop {
            if crate::with_hub(|ws| ws.pad_target())? != target {
                return Err::<String, String>("AI_PAD_CHANGED".into());
            }
            let source = HOSTS.with(|slot| -> Res<Option<String>> {
                let guard = slot.borrow();
                let hosts = guard.as_ref().ok_or(OFFLINE)?;
                let link = hosts.links.get(target).ok_or(OFFLINE)?;
                if link.status == "connecting" {
                    return Ok(None);
                }
                let row = hosts.config["hosts"]
                    .as_array()
                    .unwrap()
                    .iter()
                    .find(|v| v["id"] == target)
                    .ok_or(OFFLINE)?;
                Ok(Some(row["name"].as_str().unwrap_or("").into()))
            })?;
            if let Some(name) = source {
                return Ok(name);
            }
            events.recv().await.map_err(|_| OFFLINE)?;
        }
    })
    .await
    .map_err(|_| OFFLINE)??;
    let mut reply = remote_pad(target, input).await?;
    if crate::with_hub(|ws| ws.pad_target())? != target {
        return Err("AI_PAD_CHANGED".into());
    }
    reply["syncHost"] = source.into();
    Ok(reply)
}

/// The note sync target is independent of the chat destination. Only this
/// whitelisted RPC may send its own draft to the configured authority.
pub async fn scratchpad(o: &V) -> Res<V> {
    let op = o["op"].as_str().ok_or(INVALID)?;
    let target = crate::with_hub(|ws| ws.pad_target())?;
    if op == "config" {
        let mut list = manage("hostList", &json!({}))?;
        list["target"] = target.into();
        return Ok(list);
    }
    if op == "fileSettings" {
        // Only this Mac may administer its own store, never a paired client.
        return crate::with_hub(|ws| ws.pad_file_settings(o));
    }
    let host = crate::workspace::string(o, "target", None, 256)?;
    if op == "select" {
        if !manage("hostList", &json!({}))?["hosts"]
            .as_array()
            .is_some_and(|arr| arr.iter().any(|r| r["id"] == host))
        {
            return Err(INVALID.into());
        }
    } else if host != target && op != "cache" {
        return Err(CHANGED.into());
    }
    if op != "sync" {
        return crate::with_hub(|ws| ws.pad_cache(&host, o));
    }
    let input = &o["input"];
    if host == LOCAL {
        let name = o["name"].as_str().unwrap_or("Mac");
        return crate::with_hub(|ws| ws.pad_request(input, name));
    }
    remote_pad(&host, input).await
}

async fn remote_pad(host: &str, input: &V) -> Res<V> {
    let peer = HOSTS
        .with(|slot| {
            slot.borrow()
                .as_ref()?
                .links
                .get(host)
                .filter(|l| l.status == "connected")?
                .client
                .clone()
        })
        .ok_or(OFFLINE)?;
    let book = peer.0.info["features"]["lightningtextScratchpad"]
        .as_str()
        .ok_or("AI_HOST_UNSUPPORTED")?;
    // A clean reader may move to a different book. Never forward a stale
    // write (or its contents) to the new destination.
    let read = json!({"op":"get"});
    let input = if input["book"] == book {
        input
    } else if input["op"] == "get" {
        &read
    } else {
        return Err("AI_PAD_CHANGED".into());
    };
    let mut reply = peer
        .rpc(json!({"type":"lightningtext_scratchpad_request","input":input}))
        .await?;
    reply
        .as_object_mut()
        .ok_or("AI_HOST_PROTOCOL")?
        .remove("requestId");
    Ok(reply)
}

/// Read-only aggregate projection. Never bypass destination() for workspace actions.
pub async fn activity(id: &str) -> Res<V> {
    if id == LOCAL {
        return crate::with_hub(|ws| ws.activity());
    }
    let adapter = HOSTS
        .with(|slot| {
            slot.borrow()
                .as_ref()?
                .links
                .get(id)
                .filter(|l| l.status == "connected")?
                .adapter
                .clone()
        })
        .ok_or(OFFLINE)?;
    adapter.activity().await
}

pub fn destination(opts: &V) -> Res<Option<Rc<Adapter>>> {
    let Some(host) = opts.get("_host") else {
        return Ok(None);
    };
    let id = host.as_str().ok_or(INVALID)?;
    HOSTS.with(|slot| {
        let guard = slot.borrow();
        let manager = guard.as_ref().ok_or(CHANGED)?;
        if manager.config["active"] != id {
            return Err(CHANGED.into());
        }
        if id == LOCAL {
            return Ok(None);
        }
        let link = manager
            .links
            .get(id)
            .filter(|l| l.status == "connected")
            .ok_or(OFFLINE)?;
        Ok(Some(link.adapter.clone().ok_or(OFFLINE)?))
    })
}
