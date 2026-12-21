//! Host-owned schedules. Persist the next deadline and claim each run before
//! sending it to a harness. A process restart never replays a prompt.
mod cadence;
pub(crate) mod external;

use super::*;
use std::{rc::Rc, time::Duration};
use time::{format_description::well_known::Rfc3339, OffsetDateTime};
use tokio::sync::Notify;

const MISSING_SCHEDULE: &str = "AI_SCHEDULE_NOT_FOUND";
const STALE: &str = "AI_SCHEDULE_CONFLICT";
const TARGET: &str = "AI_SCHEDULE_TARGET";
const ENDED: &str = "AI_SCHEDULE_EXPIRED";
const STORAGE: &str = "AI_STORAGE_ERROR";
const KEEP: usize = 20;

thread_local! {
    static CHANGED:Rc<Notify>=Rc::new(Notify::new());
}
fn signal() {
    CHANGED.with(|w| w.notify_one());
    publish(json!({"type":"schedules"}))
}
fn millis() -> i64 {
    (now() * 1000.) as i64
}
fn stamp(ms: i64) -> Res<String> {
    OffsetDateTime::from_unix_timestamp_nanos(i128::from(ms) * 1000000)
        .ok()
        .and_then(|v| v.format(&Rfc3339).ok())
        .ok_or_else(|| INVALID.into())
}
fn parse(v: &V) -> Res<i64> {
    OffsetDateTime::parse(v.as_str().ok_or(INVALID)?, &Rfc3339)
        .map(|d| (d.unix_timestamp_nanos() / 1000000) as i64)
        .map_err(|_| INVALID.into())
}
fn field<'a>(v: &'a V, k: &str) -> &'a str {
    v[k].as_str().unwrap_or("")
}
fn only(v: &V, keys: &[&str]) -> Res<()> {
    if !v
        .as_object()
        .is_some_and(|o| o.keys().all(|k| keys.contains(&k.as_str())))
    {
        return Err(INVALID.into());
    }
    Ok(())
}

// The summary is stored separately so listing tasks never loads past output.
struct Schedule {
    data: V,
    runs: Vec<V>,
    count: i64,
}
impl Schedule {
    fn get(store: &Store, id: &str) -> Res<Self> {
        let row = store
            .run("SELECT summary,runs,total FROM schedules WHERE id=?", [id])?
            .pop()
            .ok_or(MISSING_SCHEDULE)?;
        let data: V = serde_json::from_str(field(&row, "summary")).map_err(|_| STORAGE)?;
        if data["id"] != id {
            return Err(STORAGE.into());
        }
        Ok(Self {
            data,
            runs: serde_json::from_str(field(&row, "runs")).map_err(|_| STORAGE)?,
            count: row["total"].as_i64().ok_or(STORAGE)?,
        })
    }
    fn active_agent(&self) -> Option<&str> {
        self.runs.first().filter(|r| r["status"] == "running")?["agentId"].as_str()
    }
    fn expired(&self, at: i64) -> bool {
        self.data["maxRuns"]
            .as_i64()
            .is_some_and(|n| self.count >= n)
            || parse(&self.data["expiresAt"]).is_ok_and(|t| t <= at)
    }
    fn persist(&mut self, store: &Store, at: i64) -> Res<()> {
        let previous = parse(&self.data["updatedAt"]).unwrap_or(0);
        self.data["updatedAt"] = stamp(at.max(previous + 1))?.into();
        if self.active_agent().is_none() && self.expired(at) {
            self.data["status"] = "completed".into();
        }
        if self.data["status"] != "active" {
            self.data["nextRunAt"] = V::Null
        }
        let due = if self.data["status"] == "active" && self.active_agent().is_none() {
            let next = parse(&self.data["nextRunAt"])?;
            Some(parse(&self.data["expiresAt"]).map_or(next, |e| e.min(next)))
        } else {
            None
        };
        store.run("INSERT INTO schedules(id,summary,runs,total,due,activeSession) VALUES(?,?,?,?,?,?)
            ON CONFLICT(id) DO UPDATE SET summary=excluded.summary,runs=excluded.runs,total=excluded.total,due=excluded.due,activeSession=excluded.activeSession",
            params![field(&self.data,"id"),self.data.to_string(),serde_json::to_string(&self.runs).map_err(|_|STORAGE)?,self.count,due,self.active_agent()])?;
        signal();
        Ok(())
    }
    fn next(&mut self, at: i64) -> Res<()> {
        let t = cadence::next(&self.data["cadence"], at)?;
        self.data["nextRunAt"] = stamp(t)?.into();
        Ok(())
    }
    fn check_target(&self, ws: &Workspace) -> Res<()> {
        let target = &self.data["target"];
        match field(target, "type") {
            "agent" => {
                only(target, &["type", "agentId"])?;
                let row = ws
                    .store
                    .session(field(target, "agentId"))
                    .map_err(|_| TARGET)?;
                if !row["parentId"].is_null() || row["archived"] == true {
                    return Err(TARGET.into());
                }
            }
            "new-agent" => {
                only(target, &["type", "config"])?;
                let c = &target["config"];
                only(
                    c,
                    &[
                        "provider",
                        "cwd",
                        "model",
                        "modeId",
                        "thinkingOptionId",
                        "archiveOnFinish",
                        "isolation",
                        "title",
                        "systemPrompt",
                        "mcpServers",
                        "providerOptions",
                        "featureValues",
                    ],
                )?;
                if c.get("isolation").is_some_and(|s| s != "local")
                    || ["mcpServers", "providerOptions", "featureValues"]
                        .iter()
                        .any(|k| {
                            c.get(*k)
                                .is_some_and(|v| !v.as_object().is_some_and(|x| x.is_empty()))
                        })
                {
                    return Err("AI_HOST_UNSUPPORTED".into());
                }
                if c.get("archiveOnFinish").is_some_and(|v| !v.is_boolean()) {
                    return Err(INVALID.into());
                }
                if !c["title"].is_null() {
                    label(c, "title")?;
                }
                if c.get("systemPrompt").is_some() {
                    content(c, "systemPrompt")?;
                }
                let provider = ws
                    .provider_list()
                    .into_iter()
                    .find(|p| p["id"] == c["provider"])
                    .ok_or(TARGET)?;
                for k in ["model", "modeId", "thinkingOptionId"] {
                    if !c[k].is_null() {
                        string(c, k, None, 256)?;
                    }
                }
                let mode = field(c, "modeId");
                if !mode.is_empty()
                    && !provider["chatModes"]
                        .as_array()
                        .is_some_and(|xs| xs.contains(&c["modeId"]))
                    && !(mode == "read-only" && provider["id"] == "codex")
                {
                    return Err(TARGET.into());
                }
                ws.validate_directory(field(c, "cwd"))?;
            }
            _ => return Err(TARGET.into()),
        }
        Ok(())
    }
    fn patch(&mut self, ws: &Workspace, o: &V, creating: bool, at: i64) -> Res<()> {
        let mut recalc = creating;
        if !creating && o.get("target").is_some() {
            return Err(TARGET.into());
        }
        if let Some(patch) = o.get("newAgentConfig") {
            if creating || self.data["target"]["type"] != "new-agent" {
                return Err(TARGET.into());
            }
            only(
                patch,
                &[
                    "provider",
                    "cwd",
                    "model",
                    "modeId",
                    "thinkingOptionId",
                    "archiveOnFinish",
                    "isolation",
                ],
            )?;
            let c = self.data["target"]["config"]
                .as_object_mut()
                .ok_or(TARGET)?;
            for (k, v) in patch.as_object().ok_or(INVALID)? {
                if v.is_null() && matches!(k.as_str(), "model" | "modeId" | "thinkingOptionId") {
                    c.remove(k);
                } else {
                    c.insert(k.clone(), v.clone());
                }
            }
        }
        for key in ["name", "prompt", "cadence", "maxRuns", "expiresAt"] {
            if let Some(v) = o.get(key) {
                if key == "cadence" && self.data[key] != *v {
                    recalc = true
                }
                self.data[key] = v.clone()
            }
        }
        if !self.data["name"].is_null() {
            self.data["name"] = label(&self.data, "name")?.into()
        }
        let prompt = field(&self.data, "prompt");
        if prompt.trim().is_empty() || prompt.contains('\0') {
            return Err(INVALID.into());
        }
        if prompt.len() > 16384 {
            return Err(LIMIT.into());
        }
        let cadence = &self.data["cadence"];
        only(
            cadence,
            if cadence["type"] == "every" {
                &["type", "everyMs"]
            } else {
                &["type", "expression", "timezone"]
            },
        )?;
        if !self.data["maxRuns"].is_null() && !self.data["maxRuns"].as_i64().is_some_and(|n| n > 0)
        {
            return Err(INVALID.into());
        }
        if !self.data["expiresAt"].is_null() && parse(&self.data["expiresAt"])? <= at {
            return Err(ENDED.into());
        }
        if recalc {
            self.next(at)?
        }
        self.check_target(ws)?;
        if self.data.to_string().len() > 32768 {
            return Err(LIMIT.into());
        }
        Ok(())
    }
    fn launch(&mut self, ws: &mut Workspace, at: i64, manual: bool) -> Res<()> {
        if self.active_agent().is_some() {
            return Err(BUSY.into());
        }
        if self.expired(at) {
            self.persist(&ws.store, at)?;
            return Err(ENDED.into());
        }
        let when = stamp(at)?;
        let scheduled = if manual {
            json!(when)
        } else {
            self.data["nextRunAt"].clone()
        };
        if !manual {
            self.next(at)?
        }
        let target = &self.data["target"];
        let create = target["type"] == "new-agent";
        let mut agent = None;
        self.runs.insert(
            0,
            json!({"id":new_id(),"scheduledFor":scheduled,"startedAt":when,
            "endedAt":null,"status":"running","agentId":null,"output":null,"error":null}),
        );
        self.runs.truncate(KEEP);
        self.count += 1;
        self.data["lastRunAt"] = when.into();
        let res = (|| -> Res<()> {
            self.check_target(ws)?;
            if ws.main_turns_full() {
                return Err(BUSY.into());
            }
            let id = if create {
                let c = &self.data["target"]["config"];
                let mut opts = json!({"provider":c["provider"],"cwd":c["cwd"],"mode":field(c,"modeId"),
                    "model":field(c,"model"),"effort":field(c,"thinkingOptionId")});
                if let Some(name) = c["title"].as_str().or(self.data["name"].as_str()) {
                    opts["title"] = name.into()
                }
                if c["systemPrompt"].is_string() {
                    opts["systemPrompt"] = c["systemPrompt"].clone()
                }
                field(&ws.create(&opts)?, "id").to_owned()
            } else {
                let id = field(&self.data["target"], "agentId");
                if ws.turns.contains_key(id) || ws.pending(id).is_some() {
                    return Err(BUSY.into());
                }
                id.to_owned()
            };
            self.runs[0]["agentId"] = id.as_str().into();
            agent = Some(id.clone());
            self.persist(&ws.store, at)?;
            // The automated prompt must not erase an unsent user draft.
            ws.start(&json!({"id":id,"text":self.data["prompt"]}), None, true)
        })();
        if let Err(e) = res {
            if create {
                if let Some(id) = agent {
                    let _ = ws.request("delete", json!({"id":id}));
                    self.runs[0]["agentId"] = V::Null;
                }
            }
            self.finish(&ws.store, at, Some(e.clone()), V::Null)?;
            return Err(e);
        }
        Ok(())
    }
    fn finish(&mut self, store: &Store, at: i64, error: Option<String>, output: V) -> Res<()> {
        let run = self.runs.first_mut().ok_or(STORAGE)?;
        run["endedAt"] = stamp(at)?.into();
        run["status"] = if error.is_none() {
            "succeeded"
        } else {
            "failed"
        }
        .into();
        run["error"] = json!(error);
        run["output"] = output;
        if !self.expired(at)
            && self.data["status"] == "active"
            && parse(&self.data["nextRunAt"])? <= at
        {
            self.next(at)?
        }
        self.persist(store, at)
    }
}

impl Workspace {
    pub(crate) fn schedule(&mut self, op: &str, o: &V) -> Res<V> {
        if op == "list" {
            let mut tasks = Vec::new();
            self.store.visit(
                "SELECT summary FROM schedules ORDER BY rowid DESC",
                [],
                usize::MAX,
                &mut |row| {
                    tasks.push(
                        serde_json::from_str::<V>(field(&row, "summary")).map_err(|_| STORAGE)?,
                    );
                    Ok(())
                },
            )?;
            return Ok(json!({"schedules":tasks}));
        }
        let at = millis();
        let mut task = if op == "create" {
            if o.get("runOnCreate").is_some_and(|flag| !flag.is_boolean()) {
                return Err(INVALID.into());
            }
            self.store.check_capacity("schedules", 100)?;
            let mut target = o["target"].clone();
            if target["type"] == "self" {
                target["type"] = "agent".into()
            }
            let mut task = Schedule {
                data: json!({"id":new_id(),"name":null,"target":target,"status":"active",
                "createdAt":stamp(at)?,"updatedAt":null,"nextRunAt":null,"lastRunAt":null,
                "pausedAt":null,"expiresAt":null,"maxRuns":null}),
                runs: vec![],
                count: 0,
            };
            task.patch(self, o, true, at)?;
            task
        } else {
            let id = string(o, "scheduleId", None, 128)?;
            let task = Schedule::get(&self.store, &id)?;
            if o.get("expectedUpdatedAt")
                .is_some_and(|t| *t != task.data["updatedAt"])
            {
                return Err(STALE.into());
            }
            if op == "delete" {
                if task.active_agent().is_some() {
                    return Err(BUSY.into());
                }
                self.store.run("DELETE FROM schedules WHERE id=?", [&id])?;
                signal();
                return Ok(json!({"scheduleId":id}));
            }
            if op == "logs" {
                return Ok(json!({"runs":task.runs}));
            }
            if op != "inspect" && task.data["status"] == "completed" {
                return Err(ENDED.into());
            }
            task
        };
        match op {
            "inspect" => {}
            "create" => {
                task.persist(&self.store, at)?;
                if o["runOnCreate"] == true {
                    let _ = task.launch(self, at, true);
                }
            }
            "run-once" => task.launch(self, at, true)?,
            "update" => {
                if task.active_agent().is_some() {
                    return Err(BUSY.into());
                }
                task.patch(self, o, false, at)?;
                task.persist(&self.store, at)?;
            }
            "pause" | "resume" => {
                let pause = op == "pause";
                if pause != (task.data["status"] == "paused") {
                    if !pause {
                        if task.expired(at) {
                            return Err(ENDED.into());
                        }
                        task.check_target(self)?;
                        task.next(at)?;
                    }
                    task.data["pausedAt"] = if pause { stamp(at)?.into() } else { V::Null };
                    task.data["status"] = if pause { "paused" } else { "active" }.into();
                    task.persist(&self.store, at)?;
                }
            }
            _ => return Err(INVALID.into()),
        }
        if matches!(op, "inspect" | "update" | "run-once") {
            task.data["runs"] = V::Array(task.runs)
        }
        Ok(json!({"schedule":task.data}))
    }

    pub(super) fn schedule_finished(&self, id: &str, status: &str) -> Res<()> {
        let Some(row) = self
            .store
            .run("SELECT id FROM schedules WHERE activeSession=?", [id])?
            .pop()
        else {
            return Ok(());
        };
        let mut task = Schedule::get(&self.store, field(&row, "id"))?;
        let output=self.store.run("SELECT role,substr(text,1,2048) AS text FROM messages WHERE sessionId=? ORDER BY seq DESC LIMIT 1",[id])?.pop().unwrap_or_default();
        let ok = status == "idle";
        let failure = (!ok).then(|| {
            if output["role"] == "error" {
                field(&output, "text").to_owned()
            } else {
                status.into()
            }
        });
        let text = if ok && output["role"] == "assistant" {
            output["text"].clone()
        } else {
            V::Null
        };
        if task.data["target"]["type"] == "new-agent"
            && task.data["target"]["config"]["archiveOnFinish"] != false
            && self.pending(id).is_none()
        {
            self.store.run(
                "UPDATE sessions SET archived=1,archivedAt=? WHERE id=?",
                params![now(), id],
            )?;
        }
        task.finish(&self.store, millis(), failure, text)
    }
    pub(super) fn tick(&mut self, at: i64, recover: bool) -> Res<Option<i64>> {
        if recover {
            for row in self.store.run(
                "SELECT activeSession FROM schedules WHERE activeSession IS NOT NULL",
                [],
            )? {
                self.schedule_finished(field(&row, "activeSession"), "interrupted")?;
            }
        }
        for row in self.store.run(
            "SELECT id FROM schedules WHERE due<=? ORDER BY due LIMIT 100",
            [at],
        )? {
            let mut task = Schedule::get(&self.store, field(&row, "id"))?;
            if task.expired(at) || recover || at - parse(&task.data["nextRunAt"])? > 60000 {
                if !task.expired(at) {
                    task.next(at)?
                }
                task.persist(&self.store, at)?;
            } else {
                if let Err(reason) = task.launch(self, at, false) {
                    // A harness error already has a run record. A storage
                    // failure needs backoff instead of an immediate retry.
                    if reason == STORAGE {
                        return Err(reason);
                    }
                }
            }
        }
        Ok(self
            .store
            .run("SELECT min(due) AS due FROM schedules", [])?
            .first()
            .and_then(|r| r["due"].as_i64()))
    }
}

// Sleep indefinitely when there are no enabled schedules. Bound the sleep
// only for active timers so system sleep and wall-clock adjustments converge.
pub(crate) async fn drive() {
    let signal = CHANGED.with(Clone::clone);
    let mut recover = true;
    loop {
        let next = crate::with_hub(|ws| ws.tick(millis(), recover));
        recover = false;
        let delay = match next {
            Ok(Some(at)) => (at - millis()).clamp(50, 60000) as u64,
            Ok(None) => {
                signal.notified().await;
                continue;
            }
            Err(_) => 60000,
        };
        tokio::select! {
            _=tokio::time::sleep(Duration::from_millis(delay))=>{},
            _=signal.notified()=>{}
        }
    }
}
