//! One JSON-RPC connection per live conversation, serviced on the hub's LocalSet.
//! Only session processes can ask questions or delegate work. Discovery runs in
//! disposable directories without the user's conversation, grants or prompts.
use crate::{post, workspace::HubPrompt, Cancel, Reply, Res, V};
use serde_json::json;
use std::{
    cell::{Cell, RefCell},
    collections::{HashMap, HashSet, VecDeque},
    path::{Path, PathBuf},
    rc::{Rc, Weak},
    time::{Duration, Instant, SystemTime, UNIX_EPOCH},
};
use tokio::{
    task::spawn_local,
    time::{sleep, timeout},
};
mod acp;
mod client;
mod codex;
mod desktop;
pub(crate) use desktop::model_key;
mod permissions;
mod proxy;
mod questions;
pub(crate) mod tool_trace;
mod transport;
use desktop::Desktop;
pub use questions::question_response;
use questions::{card, Kind};
use transport::Transport;

const INVALID: &str = "AI_INVALID_REQUEST";
const UNAVAILABLE: &str = "AI_PROVIDER_UNAVAILABLE";
const LIMIT: &str = "AI_LIMIT";
const BUSY: &str = "AI_BUSY";
const EXPIRED: &str = "AI_PERMISSION_EXPIRED";
fn s(v: &V) -> &str {
    v.as_str().unwrap_or("")
}
// Share the same rule at connection setup and on worktree-related turns.
pub(crate) const WORKTREE_POLICY: &str = "\nFor Git worktree tasks, check `aihub workspace status`. Only bind the repository containing the chat's original `projectDir`. \
When creating or switching to its task worktree, immediately run `aihub workspace bind <absolute-worktree-path>` and verify with `aihub workspace status`. \
In multi-repository tasks, manage auxiliary worktrees yourself using explicit paths or `git -C`. Never bind or reset for an auxiliary repository, regardless of creation order. \
Binding changes the file view only. Run commands in each intended directory yourself. Use `aihub workspace reset` when returning to the original project. \
No extra confirmation is needed. Respect requests to keep the binding unchanged. Do not bind for inspection or discussion.\n";

// A prompt hint only. Check once when opening a provider, without spawning
// Git or probing every chat in the sidebar. Binding still verifies with Git.
pub(crate) fn git_project(project: &str) -> bool {
    use std::{fs, io::Read, os::unix::fs::OpenOptionsExt};
    if !Path::new(project).is_absolute() {
        return false;
    }
    for root in Path::new(project).ancestors() {
        let dot = root.join(".git");
        let Ok(meta) = fs::symlink_metadata(&dot) else {
            continue;
        };
        if meta.is_dir() {
            return dot.join("HEAD").is_file() && dot.join("objects").is_dir();
        }
        // Linked checkouts and submodules use a gitfile, possibly relative.
        if !meta.is_file() || meta.len() > 4096 {
            return false;
        }
        let mut contents = String::new();
        let read = fs::OpenOptions::new()
            .read(true)
            .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
            .open(dot)
            .and_then(|f| f.take(4097).read_to_string(&mut contents));
        return read.is_ok()
            && contents.strip_prefix("gitdir: ").is_some_and(|dir| {
                let dir = dir.trim_end_matches(['\r', '\n']);
                !dir.is_empty() && root.join(dir).join("HEAD").is_file()
            });
    }
    false
}
fn arr(v: &V) -> &[V] {
    v.as_array().map_or(&[], Vec::as_slice)
}
fn uuid() -> String {
    uuid::Uuid::new_v4().to_string()
}
fn prefix(text: &str, n: usize) -> String {
    text.chars().take(n).collect()
}
pub(crate) fn home() -> &'static Path {
    static HOME: std::sync::OnceLock<PathBuf> = std::sync::OnceLock::new();
    HOME.get_or_init(|| {
        std::env::var_os("CFFIXED_USER_HOME")
            .or_else(|| std::env::var_os("HOME"))
            .map(PathBuf::from)
            .filter(|p| p.is_absolute())
            .unwrap_or_else(|| PathBuf::from("/"))
    })
}
fn elevated(mode: &str) -> bool {
    crate::workspace::ELEVATED_MODES.contains(&mode)
}
fn unrestricted(session: &V) -> bool {
    session["childAccess"]
        .as_str()
        .map_or_else(|| elevated(s(&session["mode"])), |m| m == "full-access")
}
fn emit(id: &str, event: V) {
    let id = id.to_owned();
    post(move |ws| ws.receive(&id, event))
}
fn state() {
    emit("", json!({"type":"state"}))
}
const TOKEN_MAX: u64 = 1_000_000_000_000;
fn token_count(v: &V) -> u64 {
    v.as_u64().unwrap_or(0).min(TOKEN_MAX)
}
fn token_text(value: &str, limit: usize) -> String {
    value
        .chars()
        .filter(|c| !c.is_control())
        .take(limit)
        .collect()
}
// Codex reports cumulative thread counters; compute the active turn's delta.
fn codex_token_delta(
    usage: &V,
    base: Option<[u64; 3]>,
    active: bool,
) -> (Option<[u64; 3]>, Option<[u64; 3]>) {
    let total = &usage["total"];
    let last = &usage["last"];
    let t = [
        token_count(&total["inputTokens"]),
        token_count(&total["cachedInputTokens"]),
        token_count(&total["outputTokens"]),
    ];
    let l = [
        token_count(&last["inputTokens"]),
        token_count(&last["cachedInputTokens"]),
        token_count(&last["outputTokens"]),
    ];
    if !active {
        let next = base.or_else(|| (t[0] > 0 || t[1] > 0 || t[2] > 0).then_some(t));
        return (next, None);
    }
    let start = base.unwrap_or_else(|| {
        [
            t[0].saturating_sub(l[0]),
            t[1].saturating_sub(l[1]),
            t[2].saturating_sub(l[2]),
        ]
    });
    let delta = if t[0] >= start[0] && t[1] >= start[1] && t[2] >= start[2] {
        [t[0] - start[0], t[1] - start[1], t[2] - start[2]]
    } else {
        l
    };
    let cached = delta[1].min(delta[0]);
    let out = (delta[0] > 0 || delta[2] > 0).then_some([delta[0], cached, delta[2]]);
    (Some(t), out)
}
// DSH and Antigravity report uncached input separately from cache reads/writes;
// normalize both to inclusive input plus the cached-read subset.
fn cached_usage(usage: &V, read_key: &str, write_key: &str) -> Option<[u64; 3]> {
    let raw = token_count(&usage["inputTokens"]);
    let read = token_count(&usage[read_key]);
    let write = token_count(&usage[write_key]);
    let output = token_count(&usage["outputTokens"]);
    let input = raw
        .saturating_add(read)
        .saturating_add(write)
        .min(TOKEN_MAX);
    if input == 0 && output == 0 {
        return None;
    }
    Some([input, read.min(input), output])
}
fn dsh_usage(usage: &V) -> Option<[u64; 3]> {
    cached_usage(usage, "cacheReadTokens", "cacheWriteTokens")
}
// ACP prompt results report uncached input plus separate cache counters.
// Thought tokens, when present, are already included in outputTokens.
fn acp_usage(usage: &V) -> Option<[u64; 3]> {
    cached_usage(usage, "cachedReadTokens", "cachedWriteTokens")
}

#[derive(PartialEq, Eq, Hash, Clone, Copy)]
enum Harness {
    Codex,
    Dsh,
    DshDesktop,
    Qoder,
    Agy,
    OpenCode,
    Claude,
    Pi,
}
use Harness::*;
const ALL: [Harness; 8] = [Codex, Dsh, DshDesktop, Qoder, Agy, OpenCode, Claude, Pi];
impl Harness {
    fn launch_permissions(self) -> bool {
        matches!(self, Agy | OpenCode | Pi) || self.is_dsh()
    }
    fn is_dsh(self) -> bool {
        matches!(self, Dsh | DshDesktop)
    }
    fn id(self) -> &'static str {
        match self {
            Codex => "codex",
            Dsh => "dsh",
            DshDesktop => "dsh-desktop",
            Qoder => "qoder",
            Agy => "antigravity",
            OpenCode => "opencode",
            Claude => "claude",
            Pi => "pi",
        }
    }
    fn name(self) -> &'static str {
        match self {
            Codex => "Codex",
            Dsh => "DeepSeek Harness",
            DshDesktop => "DSH Desktop",
            Qoder => "Qoder",
            Agy => "Antigravity",
            OpenCode => "OpenCode",
            Claude => "Claude Code",
            Pi => "Pi",
        }
    }
}
type ClientRef = Rc<RefCell<Client>>;
type WeakClient = Rc<Tracking>;
#[derive(Default)]
struct Tracking {
    pid: Cell<i32>,
    weak: RefCell<Weak<RefCell<Client>>>,
}
impl Tracking {
    fn client(&self) -> Option<ClientRef> {
        self.weak.borrow().upgrade()
    }
    fn abort(&self, why: &str) {
        if let Some(c) = self.client() {
            c.borrow_mut().abort(why)
        }
    }
    fn timer(&self, duration: Duration, f: impl FnOnce(&mut Client) + 'static) {
        let weak = self.weak.borrow().clone();
        spawn_local(async move {
            sleep(duration).await;
            if let Some(rc) = weak.upgrade() {
                let mut c = rc.borrow_mut();
                if !c.closed {
                    f(&mut c)
                }
            }
        });
    }
}
#[derive(PartialEq, Eq, Hash, Clone, Copy)]
struct Job {
    h: Harness,
    account: bool,
}
impl Job {
    fn models(h: Harness) -> Self {
        Self { h, account: false }
    }
    fn account(h: Harness) -> Self {
        Self { h, account: true }
    }
}
#[derive(Default)]
struct Queue {
    pending: VecDeque<Job>,
    times: HashMap<Job, Instant>,
    probes: HashMap<Harness, ClientRef>,
    queries: HashMap<Harness, tokio::task::AbortHandle>,
    models: HashMap<Harness, String>,
    pump_scheduled: bool,
}
impl Queue {
    fn active(&self, job: Job) -> bool {
        self.pending.contains(&job)
            || if job.account {
                self.queries.contains_key(&job.h)
            } else {
                self.probes.contains_key(&job.h)
            }
    }
}
struct Inner {
    home: String,
    details: HashMap<Harness, Rc<RefCell<V>>>,
    desktop: RefCell<HashMap<Harness, Option<Rc<Desktop>>>>,
    queue: RefCell<Queue>,
    clients: RefCell<HashMap<String, ClientRef>>,
    login: RefCell<Option<tokio::task::AbortHandle>>,
    google: RefCell<Option<ClientRef>>,
}
#[derive(Clone)]
pub struct Providers(Rc<Inner>);

impl Providers {
    pub fn new(directory: &str) -> Self {
        let details = ALL
            .into_iter()
            .map(|h| {
                (
                    h,
                    Rc::new(RefCell::new(if h == Codex {
                        json!({"modes":["read-only","workspace-write"]})
                    } else {
                        json!({})
                    })),
                )
            })
            .collect();
        Self(Rc::new(Inner {
            home: directory.to_owned(),
            details,
            desktop: RefCell::default(),
            queue: RefCell::default(),
            clients: RefCell::default(),
            login: RefCell::default(),
            google: RefCell::default(),
        }))
    }
    fn client(&self, id: &str) -> Option<ClientRef> {
        self.0.clients.borrow().get(id).cloned()
    }
    pub fn workspace_caller(&self, grant: &str, write: bool) -> Option<String> {
        self.0.clients.borrow().values().find_map(|rc| {
            let c = rc.borrow();
            (c.busy
                && !c.cancelled
                && c.launch.workspace_grant.as_deref() == Some(grant)
                && (!write
                    || (c.session["childAccess"] != "read-only"
                        && c.session["mode"] != "read-only")))
                .then(|| c.id.clone())
        })
    }
    pub fn parent(&self, grant: &str) -> Option<String> {
        if grant.is_empty() {
            return None;
        }
        self.0.clients.borrow().values().find_map(|c| {
            let c = c.borrow();
            (c.busy && !c.cancelled && c.launch.grant.as_deref() == Some(grant))
                .then(|| c.id.clone())
        })
    }
    pub fn ask(&mut self, grant: &str, opts: V, reply: Reply) -> Option<Cancel> {
        let rc = self
            .0
            .clients
            .borrow()
            .values()
            .find(|c| c.borrow().launch.input_grant.as_deref() == Some(grant))
            .cloned();
        if let Some(rc) = rc {
            return rc.borrow_mut().ask(opts, reply);
        }
        reply(json!({"error":"AI_COLLAB_DENIED"}));
        None
    }
    fn desktop(&self, h: Harness) -> Option<Rc<Desktop>> {
        self.0
            .desktop
            .borrow_mut()
            .entry(h)
            .or_insert_with(|| Desktop::load(h).map(Rc::new))
            .clone()
    }
    pub fn include_desktop(&self, item: &mut V) {
        let h = match s(&item["id"]) {
            "dsh" => Dsh,
            "dsh-desktop" => DshDesktop,
            _ => return,
        };
        let desktop = self.desktop(h);
        if let Some(d) = &desktop {
            d.include(item);
        }
        item["windowModels"] = json!(arr(&item["models"])
            .iter()
            .filter(|m| desktop::supports_window(desktop.as_deref(), s(m)))
            .collect::<Vec<_>>());
    }
    fn signing(&self, h: Harness) -> bool {
        match h {
            Qoder => self.0.login.borrow().is_some(),
            Agy => self.0.google.borrow().is_some(),
            _ => false,
        }
    }
    fn busy(&self, h: Harness) -> bool {
        self.0.clients.borrow().values().any(|c| {
            let c = c.borrow();
            c.h == h && c.busy
        })
    }
    pub fn signing_in(&self) -> bool {
        self.signing(Qoder) || self.signing(Agy)
    }
    pub fn list(&self) -> Vec<V> {
        let now = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap_or_default()
            .as_secs();
        let q = self.0.queue.borrow();
        ALL.into_iter()
            .map(|h| {
                let mut out = self.0.details[&h].borrow().clone();
                if let Some(windows) = out.get_mut("quotas").and_then(V::as_array_mut) {
                    windows.retain(|w| w["reset"].as_u64().unwrap_or(u64::MAX) > now);
                }
                out["id"] = json!(h.id());
                out["name"] = json!(h.name());
                out["available"] = json!(h.entry().is_some());
                if out["available"] == false {
                    out["reason"] = json!(format!("{} CLI not found", h.id()))
                }
                if h == Codex {
                    out["images"] = json!(true);
                }
                let discovering = q.active(Job::models(h));
                out["discovering"] = json!(discovering);
                if h == Qoder || h == Agy {
                    out["signingIn"] = json!(self.signing(h));
                    out["checkingLogin"] =
                        json!(q.active(Job::account(h)) || h == Agy && discovering);
                }
                let (mut bytes, mut cpu) = (0u64, 0.);
                for c in q
                    .probes
                    .get(&h)
                    .into_iter()
                    .chain(self.0.clients.borrow().values())
                {
                    let c = c.borrow();
                    if c.h == h {
                        let sample = c.io.sample();
                        bytes += sample.0;
                        cpu += sample.1;
                    }
                }
                out["memory"] = json!(bytes);
                out["cpu"] = json!(cpu);
                out
            })
            .collect()
    }
    pub async fn diagnose(&self, id: &str, test: bool) -> Res<V> {
        let h = ALL.into_iter().find(|h| h.id() == id).ok_or(UNAVAILABLE)?;
        let entry = h.entry().ok_or(UNAVAILABLE)?;
        let mut report = entry.describe();
        if test {
            if self.busy(h) || self.signing(h) {
                return Err("AI_BUSY".into());
            }
            self.enqueue(h, 0);
            state();
            if self.0.details[&h].borrow()["version"].is_null() {
                if let Ok(Some(v)) = timeout(Duration::from_secs(3), entry.version()).await {
                    self.0.details[&h].borrow_mut()["version"] = v.into();
                }
            }
        }
        report["provider"] = self
            .list()
            .into_iter()
            .find(|p| p["id"] == id)
            .ok_or(UNAVAILABLE)?;
        Ok(report)
    }
    pub fn refresh(&self, automatic: bool) {
        if !automatic {
            desktop::invalidate();
            self.0.desktop.borrow_mut().clear();
        }
        for h in ALL {
            if h.entry().is_some() {
                self.enqueue(h, if automatic { 60 } else { 2 })
            }
        }
    }
    fn enqueue(&self, h: Harness, interval: u64) {
        if self.signing(h) {
            return;
        }
        if h.is_dsh() && !self.0.queue.borrow().probes.contains_key(&h) {
            self.0.desktop.borrow_mut().remove(&h);
        }
        if !self.busy(h) {
            self.schedule(Job::models(h), interval);
        }
        if h == Agy || h == Qoder {
            self.schedule(Job::account(h), interval);
        }
    }
    pub fn discover_qoder_efforts(&self, model: &str) -> bool {
        if model.is_empty()
            || model.starts_with('-')
            || self.signing(Qoder)
            || self.0.queue.borrow().active(Job::models(Qoder))
            || self.0.details[&Qoder].borrow()["modelEfforts"]
                .get(model)
                .is_some()
        {
            return false;
        }
        self.0
            .queue
            .borrow_mut()
            .models
            .insert(Qoder, model.to_string());
        self.schedule(Job::models(Qoder), 0);
        state();
        true
    }
    pub fn probe_controls(&self, id: &str, model: &str) -> bool {
        let Some(h) = [Dsh, DshDesktop, Agy, OpenCode, Claude, Pi]
            .into_iter()
            .find(|h| h.id() == id)
        else {
            return false;
        };
        let info = self.0.details[&h].borrow();
        if self.signing(h)
            || self.busy(h)
            || self.0.queue.borrow().active(Job::models(h))
            || !info["modelControls"].is_object()
            || info["modelControls"].get(model).is_some()
            || !arr(&info["models"]).iter().any(|m| m == model)
        {
            return false;
        }
        self.0.queue.borrow_mut().models.insert(h, model.into());
        self.schedule(Job::models(h), 0);
        state();
        true
    }
    fn schedule(&self, job: Job, interval: u64) {
        let mut q = self.0.queue.borrow_mut();
        if q.active(job)
            || q.times
                .get(&job)
                .is_some_and(|last| last.elapsed().as_secs() < interval)
        {
            return;
        }
        let idx = if job.account {
            None
        } else {
            q.pending.iter().position(|j| j.account)
        };
        if let Some(i) = idx {
            q.pending.insert(i, job)
        } else {
            q.pending.push_back(job)
        }
        if !q.pump_scheduled {
            q.pump_scheduled = true;
            let owner = self.clone();
            spawn_local(async move {
                owner.0.queue.borrow_mut().pump_scheduled = false;
                owner.pump();
            });
        }
    }
    fn pump(&self) {
        loop {
            let job = {
                let mut q = self.0.queue.borrow_mut();
                if q.queries.len() + q.probes.len() >= 2 {
                    return;
                }
                let Some(job) = q.pending.pop_front() else {
                    return;
                };
                q.times.insert(job, Instant::now());
                job
            };
            let result = if job.account {
                self.query(job.h)
            } else {
                self.probe(job.h)
            };
            if result.is_err() {
                if !job.account {
                    let mut info = self.0.details[&job.h].borrow_mut();
                    info["probeStatus"] = "launch".into();
                    info["checkedAt"] = crate::workspace::now().into();
                }
                state();
            }
        }
    }
    fn probe(&self, h: Harness) -> Res<()> {
        use std::os::unix::fs::DirBuilderExt;
        let dir = std::env::temp_dir().join(format!("lt-catalog-{}", uuid()));
        std::fs::DirBuilder::new()
            .mode(0o700)
            .create(&dir)
            .map_err(|_| UNAVAILABLE)?;
        let model = self
            .0
            .queue
            .borrow_mut()
            .models
            .remove(&h)
            .unwrap_or_default();
        let opts = json!({"cwd":dir.to_string_lossy()});
        if h == Codex {
            self.0.details[&h].borrow_mut()["catalogAt"] = V::Null;
        }
        let rc = Client::open(self, h, &opts, model, None, true).inspect_err(|_| {
            let _ = std::fs::remove_dir_all(&dir);
        })?;
        self.0.queue.borrow_mut().probes.insert(h, rc.clone());
        let mut c = rc.borrow_mut();
        c.initialize();
        c.timer(20, |c| c.abort("Model discovery timed out"));
        Ok(())
    }
    fn query(&self, h: Harness) -> Res<()> {
        use tokio::io::AsyncReadExt;
        let mut cmd = h.entry().ok_or(UNAVAILABLE)?.account(h, false)?;
        let owner = Rc::downgrade(&self.0);
        let task = spawn_local(async move {
            let mut data = Vec::new();
            let result = timeout(Duration::from_secs(15), async {
                proxy::apply(&mut cmd, h).await;
                let mut child = cmd.spawn()?;
                let mut stdout = child
                    .stdout
                    .take()
                    .ok_or(std::io::ErrorKind::BrokenPipe)?
                    .take(256 * 1024 + 1);
                let result = stdout.read_to_end(&mut data).await;
                let _ = child.kill().await;
                result
            })
            .await;
            let Some(inner) = owner.upgrade() else { return };
            let this = Providers(inner);
            let response = match result {
                Ok(Ok(n)) if n <= 256 * 1024 => serde_json::from_slice::<V>(&data).ok(),
                _ => None,
            }
            .unwrap_or_default();
            this.0.queue.borrow_mut().queries.remove(&h);
            {
                let mut details = this.0.details[&h].borrow_mut();
                if h == Qoder && response["logged_in"].is_boolean() {
                    details["signedIn"] = response["logged_in"].clone();
                }
                if h == Agy && details["signedIn"] != false {
                    let quotas = agy_quotas(&response);
                    if quotas.is_some() {
                        details["quotaAt"] = crate::workspace::now().into();
                        details["signedIn"] = json!(true);
                    }
                    details["quotas"] = V::Array(quotas.unwrap_or_default());
                }
            }
            state();
            this.pump();
        });
        self.0
            .queue
            .borrow_mut()
            .queries
            .insert(h, task.abort_handle());
        Ok(())
    }
    fn preempt(&self, h: Harness) {
        let mut q = self.0.queue.borrow_mut();
        q.models.remove(&h);
        q.pending.retain(|j| j.h != h);
        if let Some(rc) = q.probes.remove(&h) {
            rc.borrow_mut().close();
        }
        if let Some(task) = q.queries.remove(&h) {
            task.abort();
        }
        drop(q);
        self.pump()
    }
    pub fn sign_in(&self) -> Res<()> {
        if self.signing(Qoder) || self.busy(Qoder) {
            return Err(BUSY.into());
        }
        self.preempt(Qoder);
        let mut child = Qoder
            .entry()
            .ok_or(UNAVAILABLE)?
            .account(Qoder, true)?
            .spawn()
            .map_err(|_| UNAVAILABLE)?;
        let owner = Rc::downgrade(&self.0);
        let task = spawn_local(async move {
            let ok = matches!(timeout(Duration::from_secs(180),child.wait()).await,Ok(Ok(status)) if status.success());
            if let Some(inner) = owner.upgrade() {
                let this = Providers(inner);
                this.0.login.take();
                this.finish_login(Qoder, ok);
            }
        });
        self.0.login.replace(Some(task.abort_handle()));
        state();
        Ok(())
    }
    pub fn sign_in_antigravity(&self) -> Res<()> {
        if self.signing(Agy) || self.busy(Agy) {
            return Err(BUSY.into());
        }
        self.preempt(Agy);
        let rc = Client::open(self, Agy, &json!({"cwd":"/"}), String::new(), None, false)?;
        self.0.google.replace(Some(rc.clone()));
        let mut c = rc.borrow_mut();
        c.initialize();
        c.timer(180, |c| c.abort("Login timed out"));
        state();
        Ok(())
    }
    fn finish_login(&self, h: Harness, success: bool) {
        if success {
            self.0.details[&h].borrow_mut()["signedIn"] = json!(true);
            self.enqueue(h, 0);
        }
        emit(
            "",
            json!({"type":if h==Qoder{"qoderLogin"}else{"antigravityLogin"},"success":success}),
        )
    }
    pub fn send(&self, session: V, prompt: HubPrompt) -> Res<()> {
        let id = s(&session["id"]);
        let h = ALL
            .into_iter()
            .find(|h| h.id() == session["provider"])
            .ok_or(INVALID)?;
        if id.is_empty() || !s(&session["cwd"]).starts_with('/') {
            return Err(INVALID.into());
        }
        if self.signing(h) {
            return Err(BUSY.into());
        }
        let prompt = prompt.for_harness(h.name());
        self.preempt(h);
        let mut model = String::new();
        if h == Qoder
            && (self.0.details[&h].borrow()["qoderModelFlag"] == true
                || h.entry().is_some_and(|e| e.electron))
        {
            model = s(&session["model"]).to_owned();
            if model.is_empty() {
                model = s(&self.0.details[&h].borrow()["preferredModel"]).to_owned()
            }
            if model.starts_with('-') {
                return Err(INVALID.into());
            }
        }
        let resumable = session["resumable"] == true || session["resumable"] == 1;
        if let Some(rc) = self.client(id) {
            let mut c = rc.borrow_mut();
            if c.busy || c.h != h || c.launch.cwd != s(&session["cwd"]) {
                return Err(BUSY.into());
            }
            let permission_change =
                c.launch.full != (h.launch_permissions() && unrestricted(&session));
            let config_change = c.launch.overrides != session["overrides"];
            if config_change && !resumable {
                return Err(
                    "Changing model settings requires a resumable session. Start a new chat."
                        .into(),
                );
            }
            if permission_change && !resumable {
                return Err(
                    "Changing permissions requires a resumable session. Start a new chat.".into(),
                );
            }
            if !resumable
                || (!permission_change
                    && !config_change
                    && c.launch.model == model
                    && c.launch.collab == s(&session["collaboration"])
                    && (h != Codex || c.guide == prompt.guidance))
            {
                c.begin(session, prompt);
                return Ok(());
            }
            drop(c);
            self.close(id);
        }
        if !s(&session["nativeId"]).is_empty()
            && (session["resumable"] == false || session["resumable"] == 0)
        {
            return Err(format!(
                "{} cannot resume this session. Start a new chat.",
                h.name()
            ));
        }
        // Explain the CLI at setup. Worktree requests also carry the same
        // policy on warm connections without embedding paths or credentials.
        let mut prompt = prompt;
        if git_project(s(&session["projectDir"])) {
            prompt.instructions.push_str(WORKTREE_POLICY);
        }
        let rc = Client::open(self, h, &session, model, Some(&prompt.instructions), false)?;
        self.0
            .clients
            .borrow_mut()
            .insert(id.to_owned(), rc.clone());
        rc.borrow_mut().begin(session, prompt);
        Ok(())
    }
    pub fn prepare_steer(&self, id: &str, input: HubPrompt) -> Res<Box<dyn FnOnce()>> {
        self.client(id)
            .ok_or(BUSY)?
            .borrow_mut()
            .prepare_steer(input)
    }
    pub fn approve(&self, id: &str, request: &str, option: &str) -> Res<()> {
        self.client(id)
            .ok_or(EXPIRED)?
            .borrow_mut()
            .approve(request, option)
    }
    pub fn answer(&self, id: &str, request: &str, input: &V) -> Res<()> {
        self.client(id)
            .ok_or(EXPIRED)?
            .borrow_mut()
            .answer(request, input)
    }
    pub fn cancel(&self, id: &str) {
        if let Some(rc) = self.client(id) {
            rc.borrow_mut().cancel();
        }
    }
    pub fn close(&self, id: &str) {
        if let Some(rc) = self.0.clients.borrow_mut().remove(id) {
            rc.borrow_mut().close();
        }
    }
    pub fn shutdown(&self) {
        self.0.queue.borrow_mut().pending.clear();
        for h in ALL {
            self.preempt(h);
        }
        for (_, rc) in self.0.clients.borrow_mut().drain() {
            rc.borrow_mut().close()
        }
        if let Some(login) = self.0.login.take() {
            login.abort()
        }
        if let Some(rc) = self.0.google.take() {
            rc.borrow_mut().close();
        }
    }
}
fn agy_quotas(result: &V) -> Option<Vec<V>> {
    let cmd = &result["command"];
    if result["status"] != "SUCCESS" || cmd["name"] != "usage" {
        return None;
    }
    let mut windows = vec![];
    for group in cmd["data"]["groups"].as_array()? {
        for b in arr(&group["buckets"]) {
            let Some(f) = b["remaining_fraction"].as_f64() else {
                continue;
            };
            if b["disabled"] == true || !(0.0..=1.0).contains(&f) {
                continue;
            }
            let name = s(&group["name"]);
            let window = s(&b["window"]);
            let label = if name.is_empty() || window.is_empty() {
                s(&b["id"]).to_owned()
            } else {
                format!("{name} · {window}")
            };
            if label.is_empty() {
                continue;
            }
            let mut record = json!({"label":prefix(&label,96),"remaining":f*100.});
            let raw = s(&b["reset_time"]);
            if !raw.is_empty() {
                let Ok(reset) = time::OffsetDateTime::parse(
                    raw,
                    &time::format_description::well_known::Rfc3339,
                ) else {
                    continue;
                };
                if reset.unix_timestamp() > 0 {
                    record["reset"] = json!(reset.unix_timestamp())
                }
            }
            windows.push(record);
        }
    }
    Some(windows)
}

struct Launch {
    h: Harness,
    cwd: String,
    model: String,
    collab: String,
    overrides: V,
    full: bool,
    grant: Option<String>,
    input_grant: Option<String>,
    workspace_grant: Option<String>,
    tracking: WeakClient,
}
struct Permission {
    denied_tools: HashMap<String, String>,
    rpc: V,
    choices: V,
    question: Option<V>,
}
#[derive(Default)]
struct Acp {
    controls: V,
    ids: HashMap<String, String>,
    values: HashMap<String, String>,
    defaults: HashMap<String, String>,
    choices: HashMap<String, Vec<String>>,
    pending: VecDeque<&'static str>,
}
#[derive(Default)]
struct CodexState {
    default_model: String,
    default_effort: Option<String>,
    efforts: HashMap<String, String>,
    streamed: HashMap<String, usize>,
    commentary: HashSet<String>,
    fork_id: String,
    // Cumulative Codex thread token counters (input, cached input, output).
    token_total: Option<[u64; 3]>,
}
struct Client {
    owner: Weak<Inner>,
    info: Rc<RefCell<V>>,
    desktop: Option<Rc<Desktop>>,
    launch: Launch,
    io: Transport,
    h: Harness,
    id: String,
    closed: bool,
    discovering: bool,
    connected: bool,
    busy: bool,
    cancelled: bool,
    prompting: bool,
    native: String,
    resume: &'static str,
    can_close: bool,
    can_steer: bool,
    vision: bool,
    serial: u64,
    generation: u64,
    requests: HashMap<u64, String>,
    permissions: HashMap<String, Permission>,
    local: Option<(String, Reply)>,
    session: V,
    prompt: Option<HubPrompt>,
    guide: String,
    turn: String,
    additions: VecDeque<HubPrompt>,
    steering: Option<u64>,
    continuing: bool,
    deferred: Option<String>,
    tools: HashMap<String, String>,
    trace: tool_trace::Trace,
    compactions: HashMap<String, bool>,
    progress_key: String,
    output_bytes: usize,
    output_time: Option<Instant>,
    acp: Acp,
    codex: CodexState,
}
#[cfg(test)]
mod tests;
