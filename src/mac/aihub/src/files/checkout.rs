//! Read-only Paseo checkout RPCs. Long-running git commands and filesystem
//! notifications belong to a single phone socket and never block its reader.
mod git;
mod patch;
mod watch;
use super::{text, Res, Target, Task, DENIED, V};
use serde_json::json;
use sha2::{Digest, Sha256};
use std::{
    collections::HashMap,
    path::Path,
    rc::{Rc, Weak},
    time::Duration,
};
use tokio::{
    sync::mpsc,
    task::spawn_local,
    time::{sleep, timeout},
};
use uuid::Uuid;

const STATUS: &str = "checkout_status_request";
const REFRESH: &str = "checkout.refresh.request";
const GET: &str = "checkout.diff.get.request";
const SUB: &str = "subscribe_checkout_diff_request";
const DROP: &str = "unsubscribe_checkout_diff_request";
const MAX_PATCH: usize = 2 << 20;
const FAILED: &str = "Cannot read Git checkout";
const LARGE: &str = "Diff too large";
const NOT_GIT: &str = "Not a Git checkout";

pub fn accepts(m: &V) -> bool {
    matches!(text(&m["type"]), STATUS | REFRESH | GET | SUB | DROP)
}

fn frame(kind: &str, payload: V) -> V {
    let mut frame = json!({"type":"session","message":{"type":kind}});
    frame["message"]["payload"] = payload;
    frame
}
fn error(why: &str) -> V {
    let code = match why {
        DENIED => "NOT_ALLOWED",
        NOT_GIT => "NOT_GIT_REPO",
        _ => "UNKNOWN",
    };
    json!({"code":code,"message":why})
}
fn empty_status(why: &str) -> V {
    let e = if why == NOT_GIT { V::Null } else { error(why) };
    json!({"isGit":false,"isPaseoOwnedWorktree":false,"repoRoot":null,"currentBranch":null,
        "isDirty":null,"baseRef":null,"aheadBehind":null,"aheadOfOrigin":null,"behindOfOrigin":null,
        "hasRemote":false,"remoteUrl":null,"error":e})
}
fn failed_diff(why: &str) -> V {
    let e = if why == LARGE { V::Null } else { error(why) };
    json!({"files":[],"diffTooLarge":why==LARGE,"error":e})
}
pub struct Reply(Option<Weak<()>>, V);
impl Reply {
    pub fn current(self) -> Option<V> {
        if self.0.is_some_and(|w| w.upgrade().is_none()) {
            None
        } else {
            Some(self.1)
        }
    }
}
struct Stream {
    _owner: Rc<()>,
    task: Task,
    cwd: String,
    wake: mpsc::Sender<()>,
}
pub struct Session {
    live: HashMap<String, Stream>,
    jobs: Vec<Task>,
    out: mpsc::Sender<Reply>,
}
impl Session {
    pub fn new() -> (Self, mpsc::Receiver<Reply>) {
        let (out, rx) = mpsc::channel(2);
        (
            Self {
                live: HashMap::new(),
                jobs: vec![],
                out,
            },
            rx,
        )
    }
    pub fn release(&mut self, id: &str) {
        self.live.remove(id);
    }
    pub fn request(&mut self, m: V, full: bool) -> Vec<V> {
        let id = text(&m["subscriptionId"]);
        let kind = text(&m["type"]);
        if kind == DROP {
            self.release(id);
            return vec![];
        }
        self.jobs.retain(|job| !job.0.is_finished());
        self.live.retain(|_, s| !s.task.0.is_finished());
        let cwd = text(&m["cwd"]);
        let stream = kind == SUB && full;
        if stream {
            self.release(id)
        }
        if id.len() > 4096
            || cwd.len() > 4096
            || text(&m["requestId"]).len() > 256
            || (stream && self.live.len() >= 4)
            || (!stream && self.jobs.len() >= 6)
        {
            return vec![frame(
                "rpc_error",
                json!({"requestId":m["requestId"],"error":"AI_BUSY"}),
            )];
        }
        if kind == REFRESH && full {
            for s in self.live.values().filter(|s| s.cwd == cwd) {
                let _ = s.wake.try_send(());
            }
        }
        let id = if kind == SUB && id.is_empty() {
            Uuid::new_v4().to_string()
        } else {
            id.to_string()
        };
        let (wake, rx) = mpsc::channel(1);
        let token = Rc::new(());
        let worker = Worker {
            out: self.out.clone(),
            owner: stream.then(|| Rc::downgrade(&token)),
            id: id.clone(),
            wake: wake.clone(),
            watcher: None,
            full,
        };
        let cwd = cwd.to_owned();
        let task = Task(spawn_local(worker.run(m, rx)));
        if stream {
            self.live.insert(
                id,
                Stream {
                    _owner: token,
                    task,
                    cwd,
                    wake,
                },
            );
        } else {
            self.jobs.push(task)
        }
        vec![]
    }
}

struct Worker {
    out: mpsc::Sender<Reply>,
    owner: Option<Weak<()>>,
    id: String,
    wake: mpsc::Sender<()>,
    watcher: Option<watch::Watch>,
    full: bool,
}
impl Worker {
    async fn read(&mut self, m: &V, status: bool, refresh: bool) -> Res<(V, Option<V>)> {
        if !self.full {
            return Err(DENIED.into());
        }
        let repo = git::Repo::open(Target::resolve(m)?).await?;
        if status {
            return Ok((repo.status().await?, None));
        }
        if self.owner.is_some() && self.watcher.is_none() {
            let mut paths = vec![text(&m["cwd"])];
            if !Path::new(&repo.git_dir).starts_with(&repo.dir.cwd) {
                paths.push(&repo.git_dir)
            }
            self.watcher = watch::Watch::start(&paths, self.wake.clone());
        }
        let diff = repo.diff(&m["compare"]).await?;
        let update = if refresh {
            repo.status().await.ok()
        } else {
            None
        };
        Ok((diff, update))
    }
    async fn send(&self, kind: &str, payload: V) {
        let _ = self
            .out
            .send(Reply(self.owner.clone(), frame(kind, payload)))
            .await;
    }
    async fn run(mut self, m: V, mut rx: mpsc::Receiver<()>) {
        let kind = text(&m["type"]);
        let status = matches!(kind, STATUS | REFRESH);
        let mut previous = None;
        let mut last_status = None;
        loop {
            let update = previous.is_some();
            let result = timeout(Duration::from_secs(10), self.read(&m, status, update))
                .await
                .unwrap_or_else(|_| Err("Git inspection timed out".into()));
            let (mut body, changed) = match result {
                Ok(pair) => pair,
                Err(e) if status => (empty_status(&e), None),
                Err(e) => (failed_diff(&e), None),
            };
            body["cwd"] = m["cwd"].clone();
            if status {
                body["requestId"] = m["requestId"].clone();
                if kind == REFRESH {
                    self.send("checkout.refresh.response",json!({"cwd":m["cwd"],"requestId":m["requestId"],"success":body["error"].is_null(),"error":body["error"]})).await;
                    self.send("checkout_status_update", body).await;
                } else {
                    self.send("checkout_status_response", body).await
                }
                return;
            }
            if let Some(mut s) = changed {
                if last_status.as_ref() != Some(&s) {
                    last_status = Some(s.clone());
                    s["cwd"] = m["cwd"].clone();
                    s["requestId"] = m["requestId"].clone();
                    self.send("checkout_status_update", s).await;
                }
            }
            // Escaping and the parsed line structure can exceed the raw patch limit.
            let mut bytes = serde_json::to_vec(&body).unwrap_or_default();
            if bytes.len() > 5 << 20 {
                body = failed_diff(LARGE);
                body["cwd"] = m["cwd"].clone();
                bytes.clear();
            }
            let digest = Sha256::digest(&bytes);
            drop(bytes);
            if previous != Some(digest) {
                if kind == SUB {
                    body["subscriptionId"] = self.id.clone().into()
                }
                if !update {
                    body["requestId"] = m["requestId"].clone()
                }
                let response = if update {
                    "checkout_diff_update"
                } else if kind == SUB {
                    "subscribe_checkout_diff_response"
                } else {
                    "checkout.diff.get.response"
                };
                self.send(response, body).await;
                previous = Some(digest);
            }
            if self.owner.is_none() || rx.recv().await.is_none() {
                return;
            }
            sleep(Duration::from_millis(300)).await;
            let _ = rx.try_recv();
        }
    }
}
