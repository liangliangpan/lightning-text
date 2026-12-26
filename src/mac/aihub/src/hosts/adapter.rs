//! Translate the desktop's bounded set of actions into Paseo session RPCs.
//! Snapshots and UI-only state belong to one connection, never the local store.
mod profiles;
mod schedules;
mod timeline;

use super::Client;
use crate::{Res, V};
use serde_json::json;
use std::{
    cell::RefCell,
    collections::{BTreeMap, HashMap, HashSet},
};
use time::{format_description::well_known::Rfc3339, OffsetDateTime};
use tokio::sync::Mutex;
use uuid::Uuid;

const UNSUPPORTED: &str = "AI_HOST_UNSUPPORTED";
const PROTOCOL: &str = "AI_HOST_PROTOCOL";
const INVALID: &str = "AI_INVALID_REQUEST";
fn text(v: &V) -> &str {
    v.as_str().unwrap_or_default()
}
fn values(v: &V) -> &[V] {
    v.as_array().map_or(&[], Vec::as_slice)
}
fn required(v: &V) -> Res<&str> {
    v.as_str()
        .filter(|s| !s.trim().is_empty())
        .ok_or_else(|| INVALID.into())
}
fn timestamp(v: &V) -> f64 {
    OffsetDateTime::parse(text(v), &Rfc3339).map_or(0., |d| d.unix_timestamp_nanos() as f64 / 1e9)
}
fn uuid() -> String {
    Uuid::new_v4().to_string()
}
fn ids(v: &V) -> Vec<&str> {
    values(v).iter().filter_map(|r| r["id"].as_str()).collect()
}

pub(crate) struct Adapter {
    client: Client,
    features: V,
    cache: RefCell<Cache>,
    init: Mutex<()>,
    profile_write: Mutex<()>,
    schedule_write: Mutex<()>,
    changes: Mutex<()>,
    watches: RefCell<HashSet<String>>,
}

#[derive(Default)]
struct Cache {
    ready: bool,
    subscribed: bool,
    // Directory records only, no transcript or provider persistence handles.
    sessions: HashMap<String, V>,
    drafts: HashMap<String, String>,
    profile_providers: HashSet<String>,
    groups: BTreeMap<String, V>,
    projects: BTreeMap<String, String>,
    providers: Vec<V>,
    quotas: HashMap<String, V>,
    timeline: timeline::Timeline,
    permissions: HashMap<String, Vec<V>>,
}

fn providers(entries: &V) -> Vec<V> {
    values(entries)
        .iter()
        .filter(|p| {
            p["enabled"] != false
                && p["available"] != false
                && p["status"] != "unavailable"
                && p["provider"].is_string()
        })
        .map(provider)
        .collect()
}

fn provider(p: &V) -> V {
    let id = text(&p["provider"]);
    let mut labels = json!({});
    let mut efforts = json!({});
    let mut preferred = "";
    let mut effort = "";
    let mut models = Vec::new();
    for m in values(&p["models"]) {
        let key = text(&m["id"]);
        if key.is_empty()
            || (p["shownModels"].is_array() && !values(&p["shownModels"]).contains(&m["id"]))
        {
            continue;
        }
        if m["isDefault"] == true {
            preferred = key;
            effort = text(&m["defaultThinkingOptionId"]);
        }
        models.push(key);
        labels[key] = m["label"].as_str().unwrap_or(key).into();
        efforts[key] = json!(ids(&m["thinkingOptions"]));
    }
    let modes = ids(&p["modes"]);
    // The official daemon defaults Codex to "auto" even when "full-access"
    // is allowed. Only select a native ID advertised by this particular host.
    let full = crate::workspace::ELEVATED_MODES
        .iter()
        .copied()
        .find(|m| modes.contains(m))
        .or_else(|| (id == "omp" && modes.contains(&"full")).then_some("full"));
    let default = full.or_else(|| p["defaultModeId"].as_str().filter(|m| modes.contains(m)));
    json!({"id":id,"name":p["label"].as_str().unwrap_or(id),"available":p["status"]!="error",
        "signedIn":true,"discovering":p["status"]=="loading","models":models,"modelLabels":labels,
        "preferredModel":preferred,"preferredEffort":effort,"efforts":efforts[preferred].as_array().map_or(&[][..],Vec::as_slice),
        "modelEfforts":efforts,"modes":modes,"chatModes":modes,
        "fullAccessMode":full,"defaultChatMode":default.unwrap_or("")})
}

impl Cache {
    fn set_quotas(&mut self, rows: &V) {
        let mut quotas = HashMap::new();
        for row in values(rows) {
            if let Some(id) = row["id"].as_str() {
                quotas.insert(id.to_owned(), row.clone());
            }
        }
        self.quotas = quotas;
    }
    fn with_quotas(&self) -> Vec<V> {
        self.providers
            .iter()
            .map(|p| {
                let mut p = p.clone();
                if let Some(q) = self.quotas.get(text(&p["id"])) {
                    p["quotas"] = q["quotas"].clone();
                    p["quotaAt"] = q["quotaAt"].clone();
                }
                p
            })
            .collect()
    }
    fn mark_question(&mut self, id: &str) {
        let asking = self
            .permissions
            .get(id)
            .and_then(|p| p.first())
            .is_some_and(timeline::is_question);
        if let Some(row) = self.sessions.get_mut(id) {
            row["asking"] = asking.into();
        }
    }
    fn snapshot(&mut self, a: &V) {
        let Ok(id) = required(&a["id"]) else { return };
        let old = self.sessions.get(id).unwrap_or(&V::Null);
        let pending = values(&a["pendingPermissions"]);
        if pending.is_empty() {
            self.permissions.remove(id);
        } else {
            self.permissions.insert(id.to_owned(), pending.to_vec());
        }
        let status = if pending.iter().any(timeline::blocking) {
            "waiting"
        } else if let Some(s @ ("interrupted" | "queued")) =
            a["labels"]["lightningtext.status"].as_str()
        {
            s
        } else {
            match text(&a["status"]) {
                "running" | "starting" | "waiting" => "running",
                "queued" => "queued",
                "interrupted" | "cancelled" => "interrupted",
                "error" | "failed" => "error",
                _ => "idle",
            }
        };
        let unread = match a["requiresAttention"].as_bool() {
            Some(false) => 0,
            Some(true) => old["unread"].as_u64().unwrap_or(0).max(1),
            None => old["unread"].as_u64().unwrap_or(0),
        };
        let session = json!({"id":id,"title":a["title"].as_str().unwrap_or(text(&a["provider"])),
            "provider":a["provider"],"cwd":a["cwd"],"workingDir":a["cwd"],"groupId":text(&a["workspaceId"]),
            "projectGroup":a["labels"]["lightningtext.projectWorkspace"].as_str(),
            "model":text(&a["model"]),"mode":text(&a["currentModeId"]),"effort":text(&a["thinkingOptionId"]),
            "updated":timestamp(&a["updatedAt"]),"status":status,"archived":a["archivedAt"].is_string(),
            "unread":unread,"pinned":old["pinned"]==true,"teamed":a["labels"]["lightningtext.team"]=="true",
            "profileName":text(&old["profileName"]),"used":a["lastUsage"]["contextWindowUsedTokens"],
            "size":a["lastUsage"]["contextWindowMaxTokens"]});
        self.sessions.insert(id.into(), session);
        self.mark_question(id);
    }
    fn project(&mut self, p: &V) {
        if let (Ok(id), Ok(cwd)) = (required(&p["projectId"]), required(&p["projectRootPath"])) {
            self.projects.insert(id.into(), cwd.into());
        }
    }
    fn group(&mut self, w: &V) {
        let Ok(id) = required(&w["id"]) else { return };
        let cwd = w["workspaceDirectory"]
            .as_str()
            .unwrap_or(text(&w["projectRootPath"]));
        let name = w["name"].as_str().or(w["title"].as_str()).unwrap_or(cwd);
        self.groups.insert(
            id.into(),
            json!({"id":id,"name":name,"cwd":cwd,"projectDir":w["projectRootPath"],"worktree":w["workspaceKind"]=="worktree"}),
        );
    }
    fn remove(&mut self, id: &str) {
        self.sessions.remove(id);
        self.drafts.remove(id);
        self.permissions.remove(id);
        self.timeline.remove(id);
    }
    fn state(&self, query: &str) -> V {
        let mut seen = HashSet::new();
        let dirs: Vec<_> = self
            .projects
            .values()
            .map(String::as_str)
            .chain(self.groups.values().map(|w| text(&w["cwd"])))
            .filter(|p| !p.is_empty() && seen.insert(*p))
            .collect();
        let query = query.trim().to_lowercase();
        let mut sessions: Vec<_> = self
            .sessions
            .values()
            .filter(|s| {
                query.is_empty()
                    || ["title", "cwd", "provider"]
                        .iter()
                        .any(|k| text(&s[*k]).to_lowercase().contains(&query))
            })
            .collect();
        sessions.sort_unstable_by(|a, b| {
            b["updated"]
                .as_f64()
                .partial_cmp(&a["updated"].as_f64())
                .unwrap_or(std::cmp::Ordering::Equal)
                .then_with(|| text(&a["id"]).cmp(text(&b["id"])))
        });
        json!({"groups":self.groups.values().collect::<Vec<_>>(),"sessions":sessions,
            "directories":dirs,"defaultDirectory":dirs.first().copied().unwrap_or(""),"providers":self.with_quotas()})
    }
}

impl Adapter {
    pub(super) fn new(client: Client) -> Self {
        let features = client.info()["features"].take();
        Self {
            client,
            features,
            cache: Default::default(),
            init: Mutex::new(()),
            profile_write: Mutex::new(()),
            schedule_write: Mutex::new(()),
            changes: Mutex::new(()),
            watches: RefCell::default(),
        }
    }
    fn changed(&self) {
        self.client.emit(json!({"type":"state"}))
    }
    async fn directory(&self, agents: bool) -> Res<()> {
        let mut req = json!({"type": if agents {"fetch_agents_request"}else{"fetch_workspaces_request"},
            "page":{"limit":200},"subscribe":{"subscriptionId":if agents {"aihub-agents"}else{"aihub-workspaces"}}});
        if agents {
            req["filter"] = json!({"includeArchived":true,"excludeSubagents":true});
        }
        let mut cursors = HashSet::new();
        loop {
            let page = self.client.rpc(req.clone()).await?;
            {
                let mut cache = self.cache.borrow_mut();
                for entry in page["entries"].as_array().ok_or(PROTOCOL)? {
                    if agents {
                        cache.snapshot(&entry["agent"]);
                    } else {
                        cache.group(entry);
                    }
                }
            }
            if page["pageInfo"]["hasMore"] != true {
                return Ok(());
            }
            let next = required(&page["pageInfo"]["nextCursor"])?;
            if !cursors.insert(next.to_owned()) || cursors.len() > 100 {
                return Err(PROTOCOL.into());
            }
            req["page"]["cursor"] = next.into();
            // The first page subscribed the entire query, not just its page.
            req.as_object_mut().unwrap().remove("subscribe");
        }
    }
    async fn projects(&self) -> Res<()> {
        if self.features["projectList"] == true {
            let r = self
                .client
                .rpc(json!({"type":"project.list.request"}))
                .await?;
            let mut c = self.cache.borrow_mut();
            for p in values(&r["projects"]) {
                c.project(p)
            }
        }
        Ok(())
    }
    async fn load_providers(&self) -> Res<()> {
        let reply = self
            .client
            .rpc(json!({"type":"get_providers_snapshot_request"}))
            .await?;
        self.cache.borrow_mut().providers = providers(&reply["entries"]);
        Ok(())
    }
    async fn load_quotas(&self, automatic: bool) -> Res<()> {
        if self.features["lightningtextProviderQuotas"] != true {
            return Ok(());
        }
        let reply = self
            .client
            .rpc(json!({"type":"lightningtext_provider_quotas_request","automatic":automatic}))
            .await?;
        self.cache.borrow_mut().set_quotas(&reply["providers"]);
        Ok(())
    }
    async fn subscribe_agents(&self) -> Res<()> {
        if !self.cache.borrow().subscribed {
            self.directory(true).await?;
            self.cache.borrow_mut().subscribed = true;
        }
        Ok(())
    }
    pub(super) async fn activity(&self) -> Res<V> {
        let _guard = self.init.lock().await;
        self.subscribe_agents().await?;
        Ok(crate::workspace::task_sessions(
            self.cache.borrow().sessions.values(),
        ))
    }
    async fn load(&self) -> Res<()> {
        let _guard = self.init.lock().await;
        if self.cache.borrow().ready {
            return Ok(());
        }
        // Run independent directory reads together. Keep subscriptions on this
        // connection so searches and ordinary UI refreshes are entirely local.
        tokio::try_join!(
            self.subscribe_agents(),
            self.directory(false),
            self.projects(),
            self.load_providers()
        )?;
        // Quota data is an optional LightningText extension: old Paseo hosts
        // simply do not advertise it and the UI keeps showing "—".
        let _ = self.load_quotas(false).await;
        self.cache.borrow_mut().ready = true;
        Ok(())
    }
    pub(super) fn leave_workspace(&self) {
        for key in self.watches.borrow_mut().drain() {
            let _=self.client.0.outgoing.try_send(json!({"type":"fs.file.unsubscribe.request","subscriptionId":key,"requestId":uuid()}));
        }
    }
    pub(crate) async fn request(&self, action: &str, o: V) -> Res<V> {
        if let Some(message) = crate::files::message(action, &o) {
            if action == "fileWatch" {
                let key = required(&o["subscriptionId"])?;
                self.watches.borrow_mut().insert(key.to_owned());
                let result = self.client.rpc(message).await;
                if result.is_err() {
                    self.watches.borrow_mut().remove(key);
                }
                return result;
            }
            if action == "fileUnwatch" {
                self.watches.borrow_mut().remove(text(&o["subscriptionId"]));
            }
            return self.client.rpc(message).await;
        }
        match action {
            "state" => {
                self.load().await?;
                let cache = self.cache.borrow();
                let query = text(&o["query"]);
                let mut state = cache.state(query);
                if !query.is_empty() && o["includeActivity"] == true {
                    state["taskSessions"] =
                        crate::workspace::task_sessions(cache.sessions.values());
                }
                state["tokenUsage"] = json!(self.features["lightningtextTokenUsage"] == true);
                state["agentProfiles"] = json!(self.features["agentProfiles"] == true);
                Ok(state)
            }
            "tokenUsage" if self.features["lightningtextTokenUsage"] == true => {
                let mut report=self.client.rpc(json!({"type":"lightningtext_token_usage_request","range":o["range"].as_str().unwrap_or("7d"),"harness":o["harness"]})).await?;
                if !report["summary"].is_object()
                    || !report["conversations"].is_array()
                    || !report["buckets"].is_array()
                {
                    return Err(PROTOCOL.into());
                }
                report.as_object_mut().unwrap().remove("requestId");
                Ok(report)
            }
            "stats" => {
                self.load().await?;
                // Only explicit user refresh may invalidate the remote catalog.
                // Old hosts ignore this optional flag or lack the quota RPC.
                let automatic = o["refresh"] == true && o["automatic"] == true;
                if o["refresh"] == true && !automatic {
                    self.client
                        .rpc(json!({"type":"refresh_providers_snapshot_request"}))
                        .await?;
                    self.load_providers().await?;
                }
                let _ = self.load_quotas(automatic).await;
                Ok(json!({"providers":self.cache.borrow().with_quotas()}))
            }
            "taskList" => Ok(json!({"tasks":[],"team":"","temporary":[]})),
            "schedule" => self.schedule(&o).await,
            "agentList" | "agentSave" | "agentDelete" => self.profiles(action, &o).await,
            "addDirectory" | "pickDirectory" => {
                let cwd = required(&o["path"]).or_else(|_| required(&o["cwd"]))?;
                let path = if self.features["projectAdd"] == true {
                    let result = self
                        .client
                        .rpc(json!({"type":"project.add.request","cwd":cwd}))
                        .await?;
                    self.cache.borrow_mut().project(&result["project"]);
                    required(&result["project"]["projectRootPath"])?.to_owned()
                } else {
                    let result = self
                        .client
                        .rpc(json!({"type":"open_project_request","cwd":cwd}))
                        .await?;
                    self.cache.borrow_mut().group(&result["workspace"]);
                    required(&result["workspace"]["workspaceDirectory"])?.to_owned()
                };
                self.changed();
                Ok(json!({"path":path}))
            }
            "workspaceArchives" | "restoreWorkspace" => {
                if action == "restoreWorkspace" {
                    self.client
                        .rpc(json!({"type":"workspace.recovery.restore.request",
                        "workspaceId":required(&o["workspaceId"])?}))
                        .await?;
                    self.changed();
                }
                self.client
                    .rpc(json!({"type":"workspace.archive.list.request","limit":200}))
                    .await
            }
            "create" => self.create(&o).await,
            "history" => self.history(required(&o["id"])?, &o).await,
            "approve" | "answer" => self.respond(action, required(&o["id"])?, &o).await,
            "update" | "send" | "delete" | "cancel" | "markRead" => {
                self.session_action(action, required(&o["id"])?, &o).await
            }
            _ => Err(UNSUPPORTED.into()),
        }
    }

    pub(super) fn event(&self, message: &V) {
        let p = &message["payload"];
        let id = text(&p["agentId"]);
        let kind = text(&message["type"]);
        match kind {
            "lightningtext_scratchpad_changed" => {
                self.client
                    .emit(json!({"type":"scratchpad","revision":p["revision"],"book":p["book"]}));
                return;
            }
            "fs.file.update" => {
                self.client.emit(json!({"type":"fileUpdate","subscriptionId":p["subscriptionId"],"version":p["version"]}));
                return;
            }
            "status" if p["status"] == "daemon_config_changed" => {
                self.client.emit(json!({"type":"agents"}));
                return;
            }
            "agent_stream" | "agent_permission_request" | "agent_permission_resolved" => {
                self.stream(kind, id, p);
                return;
            }
            _ => {}
        }
        let mut c = self.cache.borrow_mut();
        match kind {
            "agent_update" if p["kind"] == "remove" => c.remove(id),
            "agent_update" | "agent_status" => {
                let agent = if kind == "agent_update" {
                    &p["agent"]
                } else {
                    &p["info"]
                };
                let id = text(&agent["id"]);
                let alert = |s: &V| {
                    if s["archived"] == true {
                        return "";
                    }
                    if s["asking"] == true {
                        return "question";
                    }
                    if s["status"] == "waiting" {
                        return "approval";
                    }
                    if s["unread"].as_u64().unwrap_or(0) > 0 {
                        return match text(&s["status"]) {
                            "idle" => "finished",
                            "error" => "failed",
                            _ => "",
                        };
                    }
                    ""
                };
                let previous = c.sessions.get(id).map(alert);
                c.snapshot(agent);
                if let Some(next) = c.sessions.get(id).map(alert) {
                    if !next.is_empty() && previous.is_some_and(|v| v != next) {
                        self.client
                            .emit(json!({"type":"taskAlert","kind":next,"id":id}));
                    }
                }
            }
            "agent_deleted" => c.remove(id),
            "agent_archived" => {
                if let Some(row) = c.sessions.get_mut(id) {
                    row["archived"] = true.into()
                }
            }
            "workspace_update" if p["kind"] == "remove" => {
                c.groups.remove(text(&p["id"]));
                c.project(&p["emptyProject"]);
                c.projects.remove(text(&p["removedProjectId"]));
            }
            "workspace_update" => c.group(&p["workspace"]),
            "project.update" if p["kind"] == "remove" => {
                c.projects.remove(text(&p["projectId"]));
            }
            "project.update" => c.project(&p["project"]),
            "providers_snapshot_update" => {
                let next = providers(&p["entries"]);
                if c.providers == next {
                    return;
                }
                let refresh_profiles = c.profile_providers.iter().any(|id| {
                    c.providers.iter().find(|p| p["id"] == *id)
                        != next.iter().find(|p| p["id"] == *id)
                });
                c.providers = next;
                if refresh_profiles {
                    self.client.emit(json!({"type":"agents"}));
                }
            }
            "lightningtext_provider_quotas_update" => {
                let old = c.quotas.clone();
                c.set_quotas(&p["providers"]);
                if c.quotas == old {
                    return;
                }
            }
            _ => return,
        }
        drop(c);
        self.changed()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::hosts::Inner;
    use std::rc::Rc;

    #[tokio::test(flavor = "current_thread")]
    async fn remote_chat_requests_use_only_advertised_full_access_ids() {
        for (provider_id, full, manual, expected) in [
            ("codex", "full-access", None, "full-access"),
            ("codex", "full-access", Some("auto"), "auto"),
            ("claude", "bypassPermissions", None, "bypassPermissions"),
            ("qoder", "yolo", None, "yolo"),
            ("omp", "full", None, "full"),
            ("codex", "review", None, ""),
        ] {
            let (outgoing, mut wire) = tokio::sync::mpsc::channel(2);
            let client = Client(Rc::new(Inner {
                id: "test".into(),
                info: json!({"features":{}}),
                outgoing,
                replies: Default::default(),
            }));
            let adapter = Adapter::new(client.clone());
            let p = provider(
                &json!({"provider":provider_id,"defaultModeId":"auto","modes":[{"id":"auto"},{"id":full}]}),
            );
            assert_eq!(
                p["defaultChatMode"],
                if expected.is_empty() { "auto" } else { full }
            );
            {
                let mut c = adapter.cache.borrow_mut();
                c.ready = true;
                c.providers.push(p);
            }
            let request = async {
                let result = adapter
                    .request(
                        "create",
                        json!({"provider":provider_id,"cwd":"/project","mode":manual}),
                    )
                    .await
                    .unwrap();
                assert_eq!(result["mode"], expected);
            };
            let server = async {
                let msg = wire.recv().await.unwrap();
                assert_eq!(msg["type"], "create_agent_request");
                assert_eq!(text(&msg["config"]["modeId"]), expected);
                client.receive(&adapter,json!({"type":"create_agent_response","payload":{
                    "requestId":msg["requestId"],"agent":{"id":"s","provider":provider_id,"currentModeId":expected}
                }}));
            };
            tokio::join!(request, server);
        }
        let restricted = provider(
            &json!({"provider":"codex","defaultModeId":"full-access","modes":[{"id":"read-only"}]}),
        );
        assert_eq!(restricted["defaultChatMode"], "");
        assert!(restricted["fullAccessMode"].is_null());
    }

    #[test]
    fn remote_questions_and_approvals_have_distinct_activity() {
        let mut c = Cache::default();
        let question = json!({"id":"q","kind":"question","name":"request_user_input_async",
            "input":{"questions":[{"question":"Choose"}]}});
        let tool = json!({"id":"tool","kind":"tool","name":"shell"});
        c.snapshot(
            &json!({"id":"a","provider":"codex","status":"idle","pendingPermissions":[question]}),
        );
        c.snapshot(&json!({"id":"b","provider":"codex","pendingPermissions":[tool]}));
        c.snapshot(&json!({"id":"c","provider":"dsh","status":"idle","requiresAttention":true}));
        c.snapshot(&json!({"id":"d","provider":"dsh","status":"idle","requiresAttention":true,"archivedAt":"2026-01-01"}));
        assert_eq!(c.sessions["a"]["asking"], true);
        assert_eq!(c.sessions["b"]["status"], "waiting");
        assert_eq!(c.sessions["b"]["asking"], false);
        assert_eq!(
            values(&crate::workspace::task_sessions(c.sessions.values())).len(),
            3
        );
        c.permissions.remove("a");
        c.mark_question("a");
        assert_eq!(
            values(&crate::workspace::task_sessions(c.sessions.values())).len(),
            2
        );
    }

    #[test]
    fn empty_projects_and_multiple_workspaces_share_one_directory() {
        let mut c = Cache::default();
        c.project(&json!({"projectId":"project","projectRootPath":"/repo"}));
        c.project(&json!({"projectId":"empty","projectRootPath":"/empty"}));
        for id in ["w1", "w2"] {
            c.group(&json!({"id":id,"workspaceDirectory":"/repo","name":id}));
        }
        c.snapshot(
            &json!({"id":"s","title":"Phone","workspaceId":"w2","cwd":"/repo","provider":"codex"}),
        );
        let state = c.state("phone");
        assert_eq!(state["directories"], json!(["/empty", "/repo"]));
        assert_eq!(values(&state["groups"]).len(), 2);
        assert_eq!(state["sessions"][0]["groupId"], "w2");
        assert!(values(&c.state("other")["sessions"]).is_empty());
    }

    #[tokio::test(flavor = "current_thread")]
    async fn history_pages_keep_projection_and_unread_position() {
        let (outgoing, mut wire) = tokio::sync::mpsc::channel(8);
        let client = Client(Rc::new(Inner {
            id: "test".into(),
            info: json!({"features":{}}),
            outgoing,
            replies: Default::default(),
        }));
        let adapter = Adapter::new(client.clone());
        let agent = json!({"id":"s","title":"Test","provider":"codex","requiresAttention":true});
        adapter.cache.borrow_mut().snapshot(&agent);
        let request = async {
            adapter
                .request("update", json!({"id":"s","draft":"draft","pinned":true}))
                .await
                .unwrap();
            let opts = json!({"id":"s"});
            let page = adapter.request("history", opts).await.unwrap();
            assert_eq!(page["messages"][0]["seq"], 2);
            assert_eq!(page["session"]["unread"], 2);
            assert_eq!(page["session"]["draft"], "draft");
            assert_eq!(page["session"]["pinned"], true);
            let older = adapter
                .request("history", json!({"id":"s","before":2,"limit":200}))
                .await
                .unwrap();
            assert_eq!(older["session"]["unread"], 2);
            assert_eq!(older["messages"][0]["seq"], 1);
            adapter
                .request("markRead", json!({"id":"s","through":1}))
                .await
                .unwrap();
            assert_eq!(adapter.cache.borrow().sessions["s"]["unread"], 2);
            adapter
                .request("markRead", json!({"id":"s","through":2}))
                .await
                .unwrap();
            assert_eq!(adapter.cache.borrow().sessions["s"]["unread"], 0);
        };
        let server = async {
            for (seq, role) in [(2, "assistant_message"), (1, "user_message")] {
                let q = wire.recv().await.unwrap();
                assert_eq!(q["type"], "fetch_agent_timeline_request");
                assert_eq!(q["limit"], if seq == 1 { 200 } else { 60 });
                if seq == 1 {
                    assert_eq!(q["cursor"], json!({"epoch":"e","seq":2}));
                }
                client.receive(&adapter,json!({"type":"fetch_agent_timeline_response","payload":{
                    "agent":agent,"requestId":q["requestId"],"epoch":"e","hasOlder":seq==2,
                    "entries":[{"seqStart":seq,"seqEnd":if seq==2{9}else{1},"item":{"type":role,"text":"example"}}]}}));
            }
            let q = wire.recv().await.unwrap();
            assert_eq!(q["type"], "clear_agent_attention");
            client.receive(&adapter,json!({"type":"clear_agent_attention_response","payload":{"requestId":q["requestId"]}}));
        };
        tokio::join!(request, server);
    }

    #[test]
    fn remote_quotas_merge_with_providers_and_replace_wholesale() {
        let mut c = Cache::default();
        c.providers = providers(&json!([
            {"provider":"codex","label":"Codex","status":"ready","models":[]},
            {"provider":"claude","label":"Claude","status":"ready","models":[]}
        ]));
        assert!(c.with_quotas()[0].get("quotas").is_none());
        c.set_quotas(&json!([
            {"id":"codex","quotas":[{"label":"5h","remaining":80}],"quotaAt":12.5},
            {"id":"claude","quotas":[],"quotaAt":13.0}
        ]));
        let with = c.with_quotas();
        assert_eq!(with[0]["quotas"][0]["remaining"], 80);
        assert_eq!(with[0]["quotaAt"], 12.5);
        assert_eq!(with[1]["quotas"], json!([]));
        assert_eq!(c.providers[0].get("quotas"), None); // snapshot equality stays quota-free
        assert_eq!(c.state("")["providers"][0]["quotas"][0]["label"], "5h");

        c.set_quotas(&json!([
            {"id":"claude","quotas":[{"label":"weekly","remaining":5}],"quotaAt":14.0}
        ]));
        let with = c.with_quotas();
        assert!(with[0].get("quotas").is_none());
        assert_eq!(with[1]["quotas"][0]["remaining"], 5);
    }

    #[tokio::test(flavor = "current_thread")]
    async fn remote_stats_asks_the_advertised_quota_rpc_and_merges_it() {
        let (outgoing, mut wire) = tokio::sync::mpsc::channel(8);
        let client = Client(Rc::new(Inner {
            id: "test".into(),
            info: json!({"features":{"lightningtextProviderQuotas":true}}),
            outgoing,
            replies: Default::default(),
        }));
        let adapter = Adapter::new(client.clone());
        {
            let mut c = adapter.cache.borrow_mut();
            c.ready = true;
            c.providers = providers(
                &json!([{"provider":"codex","label":"Codex","status":"ready","models":[]}]),
            );
        }
        let request = async {
            let stats = adapter
                .request("stats", json!({"refresh":true,"automatic":true}))
                .await
                .unwrap();
            assert_eq!(stats["providers"][0]["quotas"][0]["label"], "5h");
            assert_eq!(stats["providers"][0]["quotas"][0]["remaining"], 80);
            assert_eq!(stats["providers"][0]["quotaAt"], 1.5);
        };
        let server = async {
            let q = wire.recv().await.unwrap();
            assert_eq!(q["type"], "lightningtext_provider_quotas_request");
            assert_eq!(q["automatic"], true);
            client.receive(
                &adapter,
                json!({"type":"lightningtext_provider_quotas_response","payload":{
                    "requestId":q["requestId"],
                    "providers":[{"id":"codex","quotas":[{"label":"5h","remaining":80}],"quotaAt":1.5}]
                }}),
            );
        };
        tokio::join!(request, server);
    }

    #[tokio::test(flavor = "current_thread")]
    async fn remote_stats_skip_quota_rpc_for_older_hosts() {
        let (outgoing, mut wire) = tokio::sync::mpsc::channel(8);
        let client = Client(Rc::new(Inner {
            id: "test".into(),
            info: json!({"features":{}}),
            outgoing,
            replies: Default::default(),
        }));
        let adapter = Adapter::new(client);
        {
            let mut c = adapter.cache.borrow_mut();
            c.ready = true;
            c.providers = providers(
                &json!([{"provider":"codex","label":"Codex","status":"ready","models":[]}]),
            );
        }
        let stats = adapter.request("stats", json!({})).await.unwrap();
        assert!(stats["providers"][0].get("quotas").is_none());
        adapter
            .request("stats", json!({"refresh":true,"automatic":true}))
            .await
            .unwrap();
        assert!(wire.try_recv().is_err());
    }

    #[tokio::test(flavor = "current_thread")]
    async fn quota_updates_keep_snapshot_equality_and_survive_provider_updates() {
        let (outgoing, _wire) = tokio::sync::mpsc::channel(2);
        let client = Client(Rc::new(Inner {
            id: "test".into(),
            info: json!({"features":{"lightningtextProviderQuotas":true}}),
            outgoing,
            replies: Default::default(),
        }));
        let adapter = Adapter::new(client);
        let modes = json!([{"id":"read-only"}]);
        adapter.cache.borrow_mut().providers = providers(&json!([
            {"provider":"codex","label":"Codex","status":"ready","models":[],"modes":modes}
        ]));
        adapter.event(
            &json!({"type":"lightningtext_provider_quotas_update","payload":{
                "providers":[{"id":"codex","quotas":[{"label":"5h","remaining":66}],"quotaAt":21.0}]
            }}),
        );
        {
            let c = adapter.cache.borrow();
            assert_eq!(c.with_quotas()[0]["quotas"][0]["remaining"], 66);
            assert_eq!(c.providers[0].get("quotas"), None);
        }
        // A normal provider snapshot replaces only provider metadata, not quotas.
        adapter.event(&json!({"type":"providers_snapshot_update","payload":{"entries":[
            {"provider":"codex","label":"Codex Prime","status":"ready","models":[],"modes":modes}
        ]}}));
        let c = adapter.cache.borrow();
        assert_eq!(c.with_quotas()[0]["name"], "Codex Prime");
        assert_eq!(c.with_quotas()[0]["quotas"][0]["remaining"], 66);
    }
}
