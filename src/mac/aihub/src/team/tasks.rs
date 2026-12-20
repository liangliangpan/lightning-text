//! Queue on the main loop. Job admission and the native session handoff are
//! committed before publishing an event or spawning a child process.
use super::{
    enabled, ids_from, new_id, public_member, temporary::resolve_agent, DENIED, INVALID, LIMIT,
    MISSING, UNAVAILABLE,
};
use crate::workspace::{canonical_directory, content, now, string, Workspace};
use crate::{post, publish, Reply, Res, V};
use rusqlite::params;
use serde_json::json;
use std::collections::HashMap;
use std::path::Path;
use std::rc::Rc;
use std::time::Duration;
use tokio::task::{spawn_local, JoinHandle};

const BUSY: &str = "AI_BUSY";
const CANNOT_RESUME: &str = "AI_RESUME_UNAVAILABLE";

// End timers as soon as a job or waiter leaves the queue. The callback only
// holds IDs and always rechecks that the job/waiter is still live.
struct Deadline(JoinHandle<()>);
impl Deadline {
    fn after(seconds: u64, f: impl FnOnce(&mut Workspace) + 'static) -> Self {
        Self(spawn_local(async move {
            tokio::time::sleep(Duration::from_secs(seconds)).await;
            post(f)
        }))
    }
}
impl Drop for Deadline {
    fn drop(&mut self) {
        self.0.abort();
    }
}

struct Waiter {
    reply: Reply,
    _deadline: Option<Deadline>,
}

pub struct AgentTask {
    pub id: String,
    pub parent: String,
    agent: V,
    text: Rc<str>,
    pub(crate) started: bool,
    reason: Option<String>,
    folder: String,
    waiters: HashMap<String, Waiter>,
    _deadline: Deadline,
}

struct Handle {
    id: String,
    conversation: String,
}

enum Dispatch {
    Immediate(V),
    Wait(String, Option<i64>),
}

fn overlaps(a: &str, b: &str) -> bool {
    let a = Path::new(a);
    let b = Path::new(b);
    a.starts_with(b) || b.starts_with(a)
}

impl Workspace {
    /// The editor alone can select a named role for one manual submission.
    /// A running lead must also hold a per-turn grant (see delegate).
    pub fn manual(&mut self, o: &V) -> Res<V> {
        let parent = string(o, "id", None, 256)?;
        let session = self.store.session(&parent)?;
        if self.turns.contains_key(&parent) || !session["parentId"].is_null() {
            return Err(BUSY.into());
        }
        let ids = ids_from(o)?;
        if ids.is_empty() {
            return Err(INVALID.into());
        }
        let agents: Vec<_> = self
            .agent_list()?
            .into_iter()
            .chain(self.temporary(&session)?)
            .filter(|a| enabled(a) && a["id"].as_str().is_some_and(|id| ids.contains(&id)))
            .collect();
        if agents.len() != ids.len() {
            return Err(UNAVAILABLE.into());
        }
        let query = content(o, "query")?;
        let tasks = self.enqueue(&parent, agents, &query, o, None)?;
        Ok(json!({"ids":tasks.into_iter().map(|job|job.id).collect::<Vec<_>>()}))
    }

    fn enqueue(
        &mut self,
        parent: &str,
        agents: Vec<V>,
        query: &str,
        options: &V,
        prior: Option<&V>,
    ) -> Res<Vec<Handle>> {
        if query.trim().is_empty() {
            return Err(INVALID.into());
        }
        let session = self.store.session(parent)?;
        let cwd = string(&session, "cwd", None, 1024)?;
        self.validate_directory(&cwd)?;
        self.check_checkout(&session)?;
        if options.get("cwd").is_some()
            && canonical_directory(&string(options, "cwd", None, 1024)?)? != session["workingDir"]
        {
            return Err(DENIED.into());
        }
        let turn = self.turns.get(parent);
        if self.jobs.len() + agents.len() > 48
            || turn.map_or(0, |t| t.submitted) + agents.len() > self.limits["perTurn"]
        {
            return Err(LIMIT.into());
        }
        let max = self.limits["timeout"] as i64;
        let seconds = options["timeout"].as_i64().unwrap_or(max).min(max);
        if seconds <= 0 {
            return Err(INVALID.into());
        }
        if let Some(row) = prior {
            if row["cwd"] != cwd || agents.len() != 1 {
                return Err(DENIED.into());
            }
            if row["ended"].is_null() {
                return Err(BUSY.into());
            }
            if row["resumable"] != true || row["nativeId"].is_null() {
                return Err(CANNOT_RESUME.into());
            }
        }
        let handles: Vec<_> = agents
            .iter()
            .map(|_| Handle {
                id: new_id(),
                conversation: prior
                    .and_then(|r| r["conversation"].as_str())
                    .map_or_else(new_id, str::to_owned),
            })
            .collect();
        let timestamp = now();
        let manual = turn.is_none();
        let display = if manual {
            let names = agents
                .iter()
                .filter_map(|a| a["name"].as_str())
                .collect::<Vec<_>>()
                .join(", /");
            let text = format!("/{names} {query}");
            if text.len() > 524288 {
                return Err(LIMIT.into());
            }
            text
        } else {
            String::new()
        };
        let seq = self.store.transaction(|| {
            let seq = if let Some(t) = turn {
                t.request_seq
            } else {
                let seq = self
                    .store
                    .append(parent, "user", &display, Some(timestamp))?;
                self.store.run(
                    "UPDATE sessions SET draft='',updated=? WHERE id=?",
                    params![timestamp, parent],
                )?;
                seq
            };
            if let Some(row) = prior {
                // The previous turn remains available as an immutable result. Only
                // the newest task may resume the native conversation.
                let id = row["id"].as_str().ok_or(DENIED)?;
                self.store
                    .run("UPDATE agent_tasks SET continued=1 WHERE id=?", [id])?;
                self.store.run(
                    "UPDATE sessions SET nativeId=NULL,resumable=0 WHERE id=?",
                    [id],
                )?;
            }
            for (handle, a) in handles.iter().zip(&agents) {
                let mode = if a["provider"] == "codex" || a["access"] == "full-access" {
                    a["access"].as_str().unwrap_or("read-only")
                } else {
                    a["mode"].as_str().unwrap_or("")
                };
                self.store.run(
                    "INSERT INTO sessions(id,title,provider,cwd,model,effort,mode,updated,
                                          status,parentId,nativeId,resumable)
                     VALUES(?,?,?,?,?,?,?,?,'queued',?,?,?)",
                    params![
                        handle.id,
                        a["title"].as_str().or_else(|| a["name"].as_str()),
                        a["provider"].as_str(),
                        cwd,
                        a["model"].as_str(),
                        a["effort"].as_str(),
                        mode,
                        timestamp,
                        parent,
                        prior.and_then(|r| r["nativeId"].as_str()),
                        prior.map(|_| 1)
                    ],
                )?;
                let source = prior.and_then(|s| s["id"].as_str()).unwrap_or(parent);
                self.store.inherit_checkout(source, &handle.id)?;
                self.store.run(
                    "INSERT INTO agent_tasks(id,turnSeq,agentId,snapshot,created,conversation)
                     VALUES(?,?,?,?,?,?)",
                    params![
                        handle.id,
                        seq,
                        a["id"].as_str(),
                        a.to_string(),
                        timestamp,
                        handle.conversation
                    ],
                )?;
                self.store
                    .append(&handle.id, "user", query, Some(timestamp))?;
            }
            Ok(seq)
        })?;
        if let Some(turn) = self.turns.get_mut(parent) {
            turn.submitted += handles.len();
        } else {
            self.message(parent, seq, "user", &display, Some(timestamp));
        }
        // A single manual submission can fan out a 512 KiB query to 32 jobs.
        let text: Rc<str> = Rc::from(query);
        for (handle, agent) in handles.iter().zip(agents) {
            let key = handle.id.clone();
            self.jobs.push(AgentTask {
                id: handle.id.clone(),
                parent: parent.to_owned(),
                agent,
                text: text.clone(),
                started: false,
                folder: cwd.clone(),
                reason: None,
                waiters: HashMap::new(),
                _deadline: Deadline::after(seconds as u64, move |ws| ws.stop_task(&key, "timeout")),
            });
            publish(json!({"type":"task","id":handle.id,"parent":parent}));
        }
        self.drain();
        self.changed();
        Ok(handles)
    }

    // Keep admission and the explanation returned by taskList/CLI in sync.
    fn queue_reason(&self, job: &AgentTask) -> Option<&'static str> {
        if self
            .jobs
            .iter()
            .any(|j| j.parent == job.parent && j.reason.is_some())
        {
            return Some("stopping");
        }
        let live = self.jobs.iter().filter(|j| j.started);
        if live.clone().count() >= self.limits["global"] {
            return Some("global");
        }
        if live.clone().filter(|j| j.parent == job.parent).count() >= self.limits["parallel"] {
            return Some("parallel");
        }
        // One lead can coordinate disjoint edits among its Full Access workers.
        // Independent leads and workspace-write roles still serialize writers.
        if job.agent["access"] != "read-only"
            && live.into_iter().any(|j| {
                j.agent["access"] != "read-only"
                    && !(j.parent == job.parent
                        && j.agent["access"] == "full-access"
                        && job.agent["access"] == "full-access")
                    && overlaps(&job.folder, &j.folder)
            })
        {
            return Some("workspace");
        }
        None
    }

    pub fn drain(&mut self) {
        if self.draining {
            return;
        }
        self.draining = true;
        // A failed launch can remove a job synchronously. Snapshot IDs only.
        let ready: Vec<_> = self
            .jobs
            .iter()
            .filter(|j| !j.started && j.reason.is_none())
            .map(|j| j.id.clone())
            .collect();
        for id in ready {
            let Some(job) = self.jobs.iter().find(|j| j.id == id) else {
                continue;
            };
            if self.queue_reason(job).is_some() {
                continue;
            }
            if let Err(error) = self.launch_task(&id) {
                self.fail(&id, error)
            }
        }
        self.draining = false;
    }

    fn launch_task(&mut self, id: &str) -> Res<()> {
        let task = self.jobs.iter_mut().find(|j| j.id == id).ok_or(MISSING)?;
        task.started = true;
        let agent = task.agent.clone();
        let opts = json!({"id":id,"text":std::mem::take(&mut task.text).as_ref()});
        self.store.run(
            "UPDATE agent_tasks SET started=? WHERE id=?",
            params![now(), id],
        )?;
        self.start(&opts, Some(&agent), false)
    }

    pub fn stop_task(&mut self, id: &str, reason: &str) {
        let Some(task) = self.jobs.iter_mut().find(|j| j.id == id) else {
            return;
        };
        if task.reason.is_some() {
            return;
        }
        task.reason = Some(reason.to_owned());
        if let Some(turn) = self.turns.get_mut(id) {
            turn.cancelling = true;
            turn.permissions.clear();
            self.providers.cancel(id);
        } else if let Err(error) = self.finish(id, "interrupted", None) {
            self.fail(id, error)
        }
    }

    pub fn task_finished(&mut self, id: &str, status: &str) {
        if let Some(index) = self.jobs.iter().position(|j| j.id == id) {
            let task = self.jobs.remove(index);
            self.providers.close(id);
            let timestamp = now();
            let _ = self.store.run(
                "UPDATE agent_tasks SET ended=?,reason=? WHERE id=?",
                params![timestamp, task.reason, id],
            );
            if task.reason.as_deref() != Some("cancelled") && !self.turns.contains_key(&task.parent)
            {
                let _ = self.store.run(
                    "UPDATE sessions SET updated=?,
                        unread=(SELECT max(seq) FROM messages WHERE sessionId=?) WHERE id=?",
                    params![timestamp, task.parent, task.parent],
                );
            }
            if !task.waiters.is_empty() {
                let response = self.task_response(id);
                for waiter in task.waiters.into_values() {
                    (waiter.reply)(response.clone());
                }
            }
            publish(json!({"type":"taskFinished","id":id,"parent":task.parent}));
        } else if status == "interrupted" {
            self.cancel_children(id)
        }
        if !self.jobs.is_empty() {
            self.drain()
        }
    }

    pub fn cancel_children(&mut self, parent: &str) {
        let previous = self.draining;
        self.draining = true;
        let children: Vec<_> = self
            .jobs
            .iter()
            .filter(|j| j.parent == parent)
            .map(|j| j.id.clone())
            .collect();
        for child in children {
            self.stop_task(&child, "cancelled");
        }
        self.draining = previous;
        self.drain();
    }

    pub fn task_rows(&self, parent: &str, id: Option<&str>) -> Res<Vec<V>> {
        let scope = if id.is_some() {
            "AND s.id=?"
        } else {
            "ORDER BY t.rowid DESC LIMIT 512"
        };
        let sql = format!(
            "SELECT s.id,s.id AS taskId,t.conversation AS sessionId,t.continued,s.resumable,
                    s.title AS name,s.provider,s.model,s.effort,s.used,s.size,s.parentId,
                    coalesce(t.reason,s.status) AS status,t.turnSeq,t.created,t.started,t.ended,t.agentId,
                    json_extract(t.snapshot,'$.access') AS access,json_extract(t.snapshot,'$.temporary') AS temporary,
                    json_extract(t.snapshot,'$.name') AS agentName
             FROM sessions s JOIN agent_tasks t ON t.id=s.id WHERE s.parentId=? {scope}"
        );
        let mut rows = if let Some(id) = id {
            self.store.run(&sql, [parent, id])?
        } else {
            self.store.run(&sql, [parent])?
        };
        for row in rows.iter_mut().filter(|row| row["status"] == "queued") {
            if let Some(reason) = self
                .jobs
                .iter()
                .find(|j| row["id"] == j.id)
                .and_then(|job| self.queue_reason(job))
            {
                row["queueReason"] = reason.into();
            }
        }
        Ok(rows)
    }

    pub fn promote_task(&mut self, id: &str) -> Res<V> {
        if self.jobs.iter().any(|j| j.id == id) || self.store.session(id)?["parentId"].is_null() {
            return Err(BUSY.into());
        }
        if self
            .store
            .run("SELECT 1 FROM agent_tasks WHERE id=? AND continued=0", [id])?
            .is_empty()
        {
            return Err(CANNOT_RESUME.into());
        }
        self.store.transaction(||{
            self.store.run(
                "UPDATE sessions SET parentId=NULL,unread=0,updated=?,
                   mode=CASE WHEN json_extract((SELECT snapshot FROM agent_tasks WHERE id=sessions.id),
                   '$.access')='full-access' THEN '' ELSE mode END WHERE id=?",
                params![now(),id])?;
            self.store.run("DELETE FROM agent_tasks WHERE id=?",[id])?;
            Ok(())
        })?;
        crate::paseo::bindings_changed(self)?;
        self.changed();
        Ok(json!({"id":id}))
    }

    fn task_result(&self, id: &str) -> Res<V> {
        let mut row=self.store.run(
            "SELECT s.id,s.id AS taskId,t.conversation AS sessionId,s.resumable,t.continued,
                    coalesce(t.reason,s.status) AS status FROM sessions s JOIN agent_tasks t ON s.id=t.id WHERE s.id=?",
            [id])?.pop().ok_or(MISSING)?;
        if self.jobs.iter().any(|j| j.id == id) {
            return Ok(row);
        }
        // Only return the final answer, never the tool trace. A large final
        // answer can span multiple SQLite rows.
        let messages=self.store.run_budget(
            "SELECT text,seq FROM messages WHERE sessionId=? AND role IN ('assistant','error')
             AND seq>coalesce((SELECT max(seq) FROM messages WHERE sessionId=? AND role IN ('tool','system')),0)
             ORDER BY seq", [id,id], 4<<20)?;
        let mut body: String = messages
            .iter()
            .filter_map(|msg| msg["text"].as_str())
            .collect();
        if let Some(last) = messages.last().and_then(|msg| msg["seq"].as_i64()) {
            if !self.store.run(
                "SELECT 1 FROM messages WHERE sessionId=? AND seq>? AND role IN ('assistant','error') LIMIT 1",
                params![id,last])?.is_empty(){
                row["truncated"]=V::Bool(true);
                if !body.is_empty(){body.push_str("\n[Truncated. See full task in AI Hub.]");}
            }
        }
        row["text"] = if body.is_empty() {
            row["status"].clone()
        } else {
            V::String(body)
        };
        Ok(row)
    }

    fn task_response(&self, id: &str) -> V {
        match self.task_result(id) {
            Ok(row) => json!({"result":row}),
            Err(error) => json!({"error":error}),
        }
    }

    fn wait_for(&mut self, id: String, seconds: Option<i64>, reply: Reply) {
        let Some(task) = self.jobs.iter_mut().find(|j| j.id == id) else {
            reply(self.task_response(&id));
            return;
        };
        if task.waiters.len() >= 32 {
            reply(json!({"error":LIMIT}));
            return;
        }
        let key = new_id();
        let waiter = key.clone();
        let timer = seconds.map(|s| {
            Deadline::after(s.clamp(1, 7200) as u64, move |ws| {
                if let Some(pending) = ws
                    .jobs
                    .iter_mut()
                    .find(|j| j.id == id)
                    .and_then(|j| j.waiters.remove(&waiter))
                {
                    (pending.reply)(json!({"error":"AI_TIMEOUT"}));
                }
            })
        });
        task.waiters.insert(
            key,
            Waiter {
                reply,
                _deadline: timer,
            },
        );
    }

    pub fn delegate(&mut self, parent: &str, opts: V, reply: Reply) {
        match self.dispatch(parent, &opts) {
            Ok(Dispatch::Immediate(row)) => reply(json!({"result":row})),
            Ok(Dispatch::Wait(id, timeout)) => self.wait_for(id, timeout, reply),
            Err(error) => reply(json!({"error":error})),
        }
    }

    fn dispatch(&mut self, parent: &str, o: &V) -> Res<Dispatch> {
        let turn = self
            .turns
            .get(parent)
            .filter(|t| !t.cancelling && !t.revoked)
            .ok_or(DENIED)?;
        let team: Vec<_> = self
            .team_members(&self.store.session(parent)?)?
            .into_iter()
            .filter(|a| {
                a["id"]
                    .as_str()
                    .is_some_and(|id| turn.authorized.contains(id))
            })
            .collect();
        if team.is_empty() {
            return Err(DENIED.into());
        }
        let op = string(o, "op", None, 256)?;
        let result = match op.as_str() {
            "agents" => json!({"agents":team.iter().map(public_member).collect::<Vec<_>>()}),
            "run" => {
                let prior = if o.get("resumeSessionId").is_some() {
                    let conversation = string(o, "resumeSessionId", None, 256)?;
                    Some(self.store.run(
                        "SELECT s.id,s.cwd,s.nativeId,s.resumable,t.agentId,t.conversation,t.snapshot,t.ended
                         FROM agent_tasks t JOIN sessions s ON s.id=t.id
                         WHERE t.conversation=? AND t.continued=0 AND s.parentId=?",
                        params![conversation,parent])?.pop().ok_or(DENIED)?)
                } else {
                    None
                };
                let agent = resolve_agent(o, &team, prior.as_ref())?;
                let query = content(o, "query")?;
                let handle = self
                    .enqueue(parent, vec![agent], &query, o, prior.as_ref())?
                    .pop()
                    .ok_or(MISSING)?;
                if o["async"] != true {
                    return Ok(Dispatch::Wait(handle.id, None));
                }
                let Some(task) = self.jobs.iter().find(|j| j.id == handle.id) else {
                    return Ok(Dispatch::Immediate(self.task_result(&handle.id)?));
                };
                let mut result = json!({"id":handle.id,"taskId":handle.id,"sessionId":handle.conversation,
                    "status":if task.started {"running"} else {"queued"}});
                if !task.started {
                    if let Some(reason) = self.queue_reason(task) {
                        result["queueReason"] = reason.into();
                    }
                }
                result
            }
            "tasks" | "status" | "wait" | "result" | "cancel" => {
                let visible = |row: &V| team.iter().any(|a| a["id"] == row["agentId"]);
                if op == "tasks" {
                    let tasks: Vec<_> = self
                        .task_rows(parent, None)?
                        .into_iter()
                        .filter(visible)
                        .collect();
                    json!({"tasks":tasks})
                } else {
                    let id = string(o, "id", None, 256)?;
                    let row = self
                        .task_rows(parent, Some(&id))?
                        .pop()
                        .filter(visible)
                        .ok_or(DENIED)?;
                    match op.as_str() {
                        "wait" => return Ok(Dispatch::Wait(id, o["timeout"].as_i64())),
                        "cancel" if self.jobs.iter().any(|j| j.id == id) => {
                            self.stop_task(&id, "cancelled");
                            json!({"id":id,"taskId":id,"sessionId":row["sessionId"],"status":"cancelled"})
                        }
                        "result" | "cancel" => self.task_result(&id)?,
                        _ => row,
                    }
                }
            }
            _ => return Err(DENIED.into()),
        };
        Ok(Dispatch::Immediate(result))
    }
}
