//! All mutations are serialized on the helper's LocalSet. Harness events use
//! post() to re-enter the workspace only after the current transaction returns.
mod branches;
mod harness;
mod memory;
mod pad_files;
mod power;
pub(crate) mod schedules;
mod scratchpad;
mod store;
mod tokens;
mod turns;
mod worktree;
use crate::{post, providers::Providers, publish, team::AgentTask, Res, V};
pub use memory::HubPrompt;
use memory::Memory;
use rusqlite::params;
use serde_json::json;
use std::{
    collections::{HashMap, HashSet},
    fs::{self, DirBuilder},
    os::unix::fs::DirBuilderExt,
    path::{Path, PathBuf},
    time::{SystemTime, UNIX_EPOCH},
};
pub use store::Store;
pub use turns::Turn;
use uuid::Uuid;

const INVALID: &str = "AI_INVALID_REQUEST";
const DIRECTORY: &str = "AI_DIRECTORY_REQUIRED";
const MISSING: &str = "AI_NOT_FOUND";
const LIMIT: &str = "AI_LIMIT";
const BUSY: &str = "AI_BUSY";
const DENIED: &str = "AI_COLLAB_DENIED";
const EXPIRED: &str = "AI_PERMISSION_EXPIRED";
const DEFAULT_MODE: &str = "full-access";
const MESSAGE_BYTES: usize = 512 * 1024;
pub const ELEVATED_MODES: &[&str] = &[
    "full-access",
    "danger-full-access",
    "bypassPermissions",
    "bypass_permissions",
    "yolo",
];

pub(crate) fn history_limit(options: &V) -> i64 {
    options["limit"].as_i64().unwrap_or(60).clamp(1, 200)
}

pub fn now() -> f64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs_f64()
}

// Only needed during search. The normal state already has one row per chat.
pub(crate) fn task_sessions<'a>(rows: impl Iterator<Item = &'a V>) -> V {
    let mut tasks = Vec::new();
    for s in rows {
        if s["archived"] == true || s["archived"] == 1 {
            continue;
        }
        if s["asking"] == true
            || matches!(s["status"].as_str(), Some("running" | "waiting" | "queued"))
            || s["jobs"].as_u64().unwrap_or(0) > 0
            || s["unread"].as_u64().unwrap_or(0) > 0
        {
            tasks.push(json!({"id":s["id"],"title":s["title"],"cwd":s["cwd"],"provider":s["provider"],
                "groupId":s["groupId"],"updated":s["updated"],"status":s["status"],"asking":s["asking"],
                "unread":s["unread"],"jobs":s["jobs"],"teamed":s["teamed"],"childRequest":s["childRequest"],"queuedOnly":s["queuedOnly"]}));
        }
    }
    V::Array(tasks)
}
fn new_id() -> String {
    Uuid::new_v4().to_string().to_ascii_uppercase()
}
pub fn full_access_mode(p: &V) -> Option<String> {
    if p["id"] == "codex" {
        return Some("danger-full-access".into());
    }
    let advertised = p["modes"]
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(V::as_str)
        .find(|m| ELEVATED_MODES.contains(m));
    if let Some(native) = advertised {
        return Some(native.to_owned());
    }
    // Launch-level permissions can work without a mode selector. Qoder and Claude
    // must choose and verify the native ACP mode before sending a prompt.
    if matches!(
        p["id"].as_str(),
        Some("dsh" | "dsh-desktop" | "antigravity" | "opencode" | "pi")
    ) || (matches!(p["id"].as_str(), Some("qoder" | "claude")) && p["modes"].is_null())
    {
        return Some(DEFAULT_MODE.into());
    }
    None
}
pub fn string(o: &V, key: &str, fallback: Option<&str>, max: usize) -> Res<String> {
    let value = match &o[key] {
        V::Null => fallback.ok_or(INVALID)?,
        V::String(v) if !v.bytes().any(|c| c < 32) => v,
        _ => return Err(INVALID.into()),
    };
    if value.len() > max {
        return Err(LIMIT.into());
    }
    Ok(value.to_owned())
}
pub fn label(o: &V, key: &str) -> Res<String> {
    let value = string(o, key, None, 512)?;
    if value.trim().is_empty() {
        return Err(INVALID.into());
    }
    Ok(value.trim().into())
}
pub fn content(o: &V, key: &str) -> Res<String> {
    let text = o[key].as_str().ok_or(INVALID)?;
    if text.len() > MESSAGE_BYTES {
        return Err(LIMIT.into());
    }
    Ok(text.to_owned())
}
pub fn canonical_directory(path: &str) -> Res<String> {
    let path = Path::new(path);
    if !path.is_absolute() || path.as_os_str().len() > 1024 || !path.is_dir() {
        return Err(DIRECTORY.into());
    }
    fs::canonicalize(path)
        .map_err(|_| DIRECTORY)?
        .into_os_string()
        .into_string()
        .map_err(|_| DIRECTORY.to_owned())
}

pub struct Workspace {
    pub store: Store,
    memory: Memory,
    pub providers: Providers,
    pub jobs: Vec<AgentTask>,
    pub draining: bool,
    pub limits: HashMap<String, usize>,
    pub turns: HashMap<String, Turn>,
    follow_ups: HashMap<String, Vec<V>>,
    cached_choices: HashMap<String, V>,
    pub(crate) default_directory: String,
    pub(crate) profile_dir: String,
    pub keep_alive: bool,
    power: power::Power,
}

fn choices(p: &V) -> V {
    let mut copy = json!({});
    let strings = |v: &V| v.as_array().is_some_and(|a| a.iter().all(V::is_string));
    for key in [
        "models",
        "modes",
        "efforts",
        "modelLabels",
        "modelEfforts",
        "preferredModel",
        "qoderModelFlag",
    ] {
        let valid = match key {
            "modelLabels" => p[key]
                .as_object()
                .is_some_and(|m| m.values().all(V::is_string)),
            "modelEfforts" => p[key].as_object().is_some_and(|m| m.values().all(strings)),
            "preferredModel" => {
                matches!(
                    p["id"].as_str(),
                    Some("qoder" | "opencode" | "claude" | "pi")
                ) && p[key].is_string()
            }
            "qoderModelFlag" => p["id"] == "qoder" && p[key].is_boolean(),
            _ => strings(&p[key]),
        };
        if valid {
            copy[key] = p[key].clone();
        }
    }
    copy
}
fn merge_qoder_levels(current: &mut V, prior: &V) {
    if let Some(levels) = prior["modelEfforts"].as_object() {
        if !current["modelEfforts"].is_object() {
            current["modelEfforts"] = json!(levels);
            return;
        }
        for (id, v) in levels {
            if current["modelEfforts"][id].is_null() {
                current["modelEfforts"][id] = v.clone()
            }
        }
    }
}

impl Workspace {
    pub fn new(directory: &str) -> Res<Self> {
        let store = Store::open(directory)?;
        let memory = Memory::new(directory, store.clone());
        // Missing/unreadable preferences should never block opening history.
        let _ = memory.ensure();
        let _ = memory.prompt("", None);
        let mut cached_choices = HashMap::new();
        for row in store.run("SELECT provider,payload FROM capabilities WHERE length(CAST(payload AS BLOB)) <= 131072", [])? {
            if let (Some(id), Some(payload)) = (row["provider"].as_str(), row["payload"].as_str()) {
                if let Ok(mut details @ V::Object(_)) = serde_json::from_str::<V>(payload) {
                    details["id"] = json!(id);
                    cached_choices.insert(id.to_owned(), choices(&details));
                }
            }
        }
        let home = std::env::var_os("CFFIXED_USER_HOME")
            .or_else(|| std::env::var_os("HOME"))
            .map(PathBuf::from)
            .ok_or(DIRECTORY)?;
        // Don't stat Documents on launch; macOS may ask for access.
        let default_directory = home
            .canonicalize()
            .unwrap_or(home)
            .join("Documents/aihub")
            .to_string_lossy()
            .into_owned();
        let keep_alive_file = Path::new(directory).join("keep-alive.enabled");
        let keep_alive =
            fs::symlink_metadata(&keep_alive_file).is_ok_and(|m| m.is_file() && m.len() == 0);
        let mut ws = Self {
            power: power::Power::load(&store),
            profile_dir: directory.to_owned(),
            keep_alive,
            store,
            memory,
            providers: Providers::new(directory),
            jobs: Vec::new(),
            draining: false,
            limits: HashMap::new(),
            turns: HashMap::new(),
            follow_ups: HashMap::new(),
            cached_choices,
            default_directory,
        };
        ws.load_limits()?;
        Ok(ws)
    }
    // Empty launch hints only. A marker never grants access to a phone.
    pub(crate) fn set_marker(&self, name: &str, enabled: bool) -> Res<()> {
        use std::os::unix::fs::OpenOptionsExt;
        const FAILURE: &str = "AI_STORAGE_ERROR";
        let marker = Path::new(&self.profile_dir).join(name);
        match fs::symlink_metadata(&marker) {
            Ok(m) if m.is_file() && m.len() == 0 => {
                if !enabled {
                    fs::remove_file(marker).map_err(|_| FAILURE)?;
                }
            }
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => {
                if enabled {
                    fs::OpenOptions::new()
                        .write(true)
                        .create_new(true)
                        .mode(0o600)
                        .open(marker)
                        .map_err(|_| FAILURE)?;
                }
            }
            _ => return Err(FAILURE.into()),
        }
        Ok(())
    }

    pub fn busy(&self) -> bool {
        self.has_tasks() || self.providers.signing_in()
    }
    pub fn has_tasks(&self) -> bool {
        !self.jobs.is_empty() || !self.turns.is_empty()
    }
    pub(crate) fn team_enabled_for(&self, row: &V) -> bool {
        // Include permissions already issued to the current turn and any
        // unfinished children. Incomplete records must fail closed.
        let (Some(id), Some(team)) = (row["id"].as_str(), row["team"].as_str()) else {
            return true;
        };
        !team.is_empty()
            || self
                .turns
                .get(id)
                .is_some_and(|turn| !turn.authorized.is_empty())
            || self.jobs.iter().any(|job| job.parent == id)
    }
    pub fn activity(&self) -> Res<V> {
        let rows = self
            .store
            .activity_candidates(!self.follow_ups.is_empty())?;
        Ok(task_sessions(self.mark_questions(rows).iter()))
    }
    pub fn changed(&self) {
        publish(json!({"type":"state"}))
    }

    fn cache_choices(&mut self, id: &str) {
        let Some(details) = self.providers.list().into_iter().find(|p| p["id"] == id) else {
            return;
        };
        let mut current = choices(&details);
        if id == "qoder" {
            // Reasoning queries can refresh one model without the full catalog.
            if let Some(prior) = self.cached_choices.get(id) {
                if current["models"].as_array().is_none_or(Vec::is_empty) {
                    for k in ["models", "modelLabels"] {
                        if !prior[k].is_null() {
                            current[k] = prior[k].clone()
                        }
                    }
                }
                merge_qoder_levels(&mut current, prior);
            }
        }
        let data = current.to_string();
        if data.len() <= 128 * 1024 {
            self.cached_choices.insert(id.to_owned(), current);
            let _ = self.store.run(
                "INSERT INTO capabilities(provider,payload) VALUES(?,?)
                 ON CONFLICT(provider) DO UPDATE SET payload=excluded.payload
                 WHERE payload<>excluded.payload",
                params![id, data],
            );
        }
    }

    pub fn provider_list(&self) -> Vec<V> {
        self.providers
            .list()
            .into_iter()
            .filter(|p| p["available"] == true)
            .map(|mut p| {
                if let Some(saved) = p["id"].as_str().and_then(|id| self.cached_choices.get(id)) {
                    if let Some(prior) = saved.as_object() {
                        for (k, v) in prior {
                            if p[k].is_null() {
                                p[k] = v.clone()
                            }
                        }
                    }
                    if p["id"] == "qoder" {
                        merge_qoder_levels(&mut p, saved)
                    }
                }
                self.providers.include_desktop(&mut p);
                let empty = p["models"].as_array().is_none_or(Vec::is_empty);
                if p["qoderModelFlag"] == true
                    && p["preferredModel"] == "auto"
                    && (empty || p["models"] == json!(["auto"]))
                {
                    p["models"] = json!(["auto", "ultimate"]);
                } else if empty && p["currentModel"].is_string() {
                    p["models"] = json!([p["currentModel"]])
                }
                let mut modes: Vec<_> = p["modes"]
                    .as_array()
                    .into_iter()
                    .flatten()
                    .filter_map(V::as_str)
                    .filter(|m| !ELEVATED_MODES.contains(m))
                    .map(str::to_owned)
                    .collect();
                modes.push(DEFAULT_MODE.into());
                if let Some(mode) = full_access_mode(&p) {
                    p["fullAccessMode"] = mode.into()
                }
                p["defaultChatMode"] = DEFAULT_MODE.into();
                p["chatModes"] = json!(modes);
                p
            })
            .collect()
    }

    pub(crate) fn directories(&self) -> Res<Vec<String>> {
        Ok(self.store.run("SELECT path FROM directories WHERE path NOT IN (SELECT cwd FROM removed_projects) ORDER BY rowid DESC",[])?
            .into_iter().filter_map(|v|v["path"].as_str().map(str::to_owned)).collect())
    }
    pub(crate) fn add_directory(&self, path: &str) -> Res<String> {
        self.register_directory(path, true)
    }
    fn register_directory(&self, path: &str, explicit: bool) -> Res<String> {
        let dir = canonical_directory(path)?;
        if self
            .store
            .run("SELECT 1 FROM directories WHERE path=?", [&dir])?
            .is_empty()
        {
            self.store.check_capacity("directories", 256)?;
            self.store
                .run("INSERT INTO directories VALUES(?)", [&dir])?;
            self.changed();
        } else if !self
            .store
            .run("SELECT 1 FROM removed_projects WHERE cwd=?", [&dir])?
            .is_empty()
        {
            if !explicit {
                return Err(DIRECTORY.into());
            }
            self.store
                .run("DELETE FROM removed_projects WHERE cwd=?", [&dir])?;
            self.changed();
        }
        Ok(dir)
    }
    pub fn validate_directory(&self, path: &str) -> Res<()> {
        if path == self.default_directory {
            if !Path::new(path).exists() {
                DirBuilder::new()
                    .recursive(true)
                    .mode(0o700)
                    .create(path)
                    .map_err(|_| "AI_DEFAULT_DIRECTORY")?;
            }
            if canonical_directory(path).as_deref() != Ok(path) {
                return Err("AI_DEFAULT_DIRECTORY".into());
            }
            self.add_directory(path)?;
        } else if canonical_directory(path)? != path
            || self
                .store
                .run("SELECT 1 FROM directories WHERE path=? AND path NOT IN (SELECT cwd FROM removed_projects)", [path])?
                .is_empty()
        {
            return Err(DIRECTORY.into());
        }
        Ok(())
    }
    fn group_id(&self, o: &V) -> Res<Option<String>> {
        let id = string(o, "groupId", Some(""), 256)?;
        if id.is_empty() {
            return Ok(None);
        }
        if self
            .store
            .run("SELECT 1 FROM groups WHERE id=?", [&id])?
            .is_empty()
        {
            return Err(MISSING.into());
        }
        Ok(Some(id))
    }

    fn create(&mut self, o: &V) -> Res<V> {
        let id = new_id();
        let provider = string(o, "provider", None, 256)?;
        let lead = self.chat_role(o, &provider)?;
        if !self
            .providers
            .list()
            .iter()
            .any(|p| p["id"] == provider && p["available"] == true)
        {
            return Err("AI_PROVIDER_UNAVAILABLE".into());
        }
        let cwd = string(o, "cwd", Some(&self.default_directory), 1024)?;
        self.validate_directory(&cwd)?;
        let title = if o.get("title").is_some() {
            label(o, "title")?
        } else {
            provider.clone()
        };
        let draft = if o.get("draft").is_some() {
            content(o, "draft")?
        } else {
            String::new()
        };
        self.store.check_capacity("sessions", 2000)?;
        self.store.transaction(|| {
            self.store.run(
                "INSERT INTO sessions(id,title,groupId,provider,cwd,model,effort,mode,updated,draft,profileName,profilePrompt,modelSettings)
                 VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?)",
                params![
                    id, title, self.group_id(o)?, provider, cwd,
                    string(o, "model", Some(lead["model"].as_str().unwrap_or("")), 256)?,
                    string(o, "effort", Some(lead["effort"].as_str().unwrap_or("")), 256)?,
                    string(o, "mode", Some(lead["profileMode"].as_str().unwrap_or(DEFAULT_MODE)), 256)?,
                    now(), draft, lead["name"].as_str(), lead["prompt"].as_str(), self.store.model_settings(o,&provider)?
                ],
            )?;
            if o.get("agents").is_some() {
                self.save_team(&self.store.session(&id)?, o)?;
            }
            Ok(())
        })?;
        self.changed();
        crate::paseo::bindings_changed(self)?;
        let mut created = self.store.session(&id)?;
        created.as_object_mut().unwrap().remove("profilePrompt");
        created["temporary"] = V::Array(self.temporary(&created)?);
        Ok(created)
    }

    /// Paired clients can change the *next* turn's settings. The protocol
    /// layer checks provider capabilities and client access before this call.
    pub(crate) fn set_remote_option(&self, id: &str, key: &str, value: &str) -> Res<()> {
        let sql = match key {
            "model" => "UPDATE sessions SET model=? WHERE id=?",
            "mode" => "UPDATE sessions SET mode=? WHERE id=?",
            "effort" => "UPDATE sessions SET effort=? WHERE id=?",
            _ => return Err(INVALID.into()),
        };
        if id.len() > 256 || value.len() > 256 {
            return Err(LIMIT.into());
        }
        if id.is_empty() || id.chars().chain(value.chars()).any(char::is_control) {
            return Err(INVALID.into());
        }
        let session = self
            .store
            .run("SELECT parentId,status FROM sessions WHERE id=?", [id])?
            .pop()
            .ok_or(MISSING)?;
        if !session["parentId"].is_null() {
            return Err(DENIED.into());
        }
        if self.turns.contains_key(id)
            || matches!(
                session["status"].as_str(),
                Some("queued" | "running" | "waiting")
            )
        {
            return Err(BUSY.into());
        }
        self.store.run(sql, [value, id])?;
        self.changed();
        Ok(())
    }

    fn update(&self, o: &V) -> Res<V> {
        use rusqlite::types::Value as Sql;
        let id = string(o, "id", None, 256)?;
        let original = self.store.session(&id)?;
        if let Some(path) = o["resetWorktree"].as_str() {
            if self.turns.contains_key(&id)
                || original["workingDir"] != path
                || original["cwd"] == path
            {
                return Err(BUSY.into());
            }
            let project = original["cwd"].as_str().ok_or(DIRECTORY)?;
            self.store.move_checkout(&id, project, project, None)?;
            crate::paseo::bindings_changed(self)?;
            self.changed();
            return Ok(json!({}));
        }
        if o["archived"] == false && original["archived"] == true {
            self.add_directory(original["cwd"].as_str().ok_or(DIRECTORY)?)?;
        }
        let mut fields = Vec::new();
        let mut values: Vec<Sql> = Vec::new();
        if o.get("draft").is_some() {
            fields.push("draft=?");
            values.push(content(o, "draft")?.into());
        }
        let draft_fields = fields.len();
        if o.get("title").is_some() {
            fields.push("title=?");
            values.push(label(o, "title")?.into());
        }
        if o.get("groupId").is_some() {
            fields.push("groupId=?");
            values.push(self.group_id(o)?.into());
        }
        for (key, field) in [("pinned", "pinned=?"), ("archived", "archived=?")] {
            if let Some(v) = o.get(key) {
                fields.push(field);
                values.push(Sql::Integer(v.as_bool().ok_or(INVALID)? as i64));
            }
        }
        for (key, field) in [
            ("model", "model=?"),
            ("effort", "effort=?"),
            ("mode", "mode=?"),
        ] {
            if o.get(key).is_some() {
                if !original["parentId"].is_null() || self.turns.contains_key(&id) {
                    return Err(BUSY.into());
                }
                fields.push(field);
                values.push(string(o, key, None, 256)?.into());
            }
        }
        if fields.is_empty() {
            return Err(INVALID.into());
        }
        values.push(id.into());
        self.store.run(
            &format!("UPDATE sessions SET {} WHERE id=?", fields.join(",")),
            rusqlite::params_from_iter(values),
        )?;
        if o["archived"].is_boolean() {
            crate::paseo::bindings_changed(self)?;
        }
        if fields.len() != draft_fields {
            self.changed();
        }
        Ok(json!({}))
    }

    pub fn request(&mut self, action: &str, opts: V) -> Res<V> {
        let o = &opts;
        let get_id = || string(o, "id", None, 256);
        match action {
            "schedule" => return self.schedule(o["op"].as_str().ok_or(INVALID)?, o),
            "serviceSettings" => {
                if o.get("sleepMode").is_some() || o.get("acOnly").is_some() {
                    // The file marker and the SQLite policy are independent preferences.
                    if o.get("keepAlive").is_some() {
                        return Err(INVALID.into());
                    }
                    self.power.configure(&self.store, o)?;
                    self.apply_power();
                    self.publish_service_settings();
                }
                if let Some(value) = o.get("keepAlive") {
                    let enabled = value.as_bool().ok_or(INVALID)?;
                    if enabled != self.keep_alive {
                        self.set_marker("keep-alive.enabled", enabled)?;
                        self.keep_alive = enabled;
                        if enabled {
                            crate::paseo::resume(self);
                        }
                        self.publish_service_settings();
                    }
                }
                return Ok(self.service_settings());
            }
            "agentRun" => return self.manual(o),
            "taskList" => {
                let parent = get_id()?;
                let session = self.store.session(&parent)?;
                let tasks = self.mark_questions(self.task_rows(&parent, None)?);
                return Ok(
                    json!({"tasks":tasks,"team":session["team"].as_str().unwrap_or(""),"temporary":self.temporary(&session)?}),
                );
            }
            "promoteTask" => return self.promote_task(&get_id()?),
            "agentList" | "agentLimits" | "agentSave" | "agentDelete" | "team" => {
                return self.registry(action, o)
            }
            "state" => {
                let mut state =
                    json!({"defaultDirectory":self.default_directory,"continuity":true});
                if let Some(project) = o["project"].as_str() {
                    if let Ok(path) = self.register_directory(project, false) {
                        state["project"] = path.into()
                    }
                }
                let query = string(o, "query", Some(""), 1024)?;
                if !query.is_empty() && o["includeActivity"] == true {
                    state["taskSessions"] = self.activity()?;
                }
                state["sessions"] = V::Array(self.mark_questions(self.store.sessions(&query)?));
                state["groups"] =
                    V::Array(self.store.run("SELECT * FROM groups ORDER BY rowid", [])?);
                state["directories"] = json!(self.directories()?);
                state["providers"] = V::Array(self.provider_list());
                return Ok(state);
            }
            "tokenUsage" => return self.token_usage(&o),
            "memoryTree" => return self.memory.tree(),
            "memoryFile" | "readMemory" => {
                return self.memory.document(
                    &string(o, "key", Some("Agents.md"), 262)?,
                    action == "readMemory",
                )
            }
            "memorySave" => {
                return Ok(
                    json!({"saved":self.memory.save(&content(o,"text")?,&string(o,"kind",None,256)?)?}),
                )
            }
            "qoderLogin" => self.providers.sign_in()?,
            "antigravityLogin" => self.providers.sign_in_antigravity()?,
            "stats" => {
                if let Some(provider) = o["controlProvider"].as_str() {
                    let model = string(o, "controlModel", None, 256)?;
                    return Ok(json!({"deferred":!self.providers.probe_controls(provider,&model)}));
                }
                if let Some(model) = o["qoderModel"].as_str() {
                    if model.len() > 256
                        || model.starts_with('-')
                        || !self.provider_list().iter().any(|p| {
                            p["id"] == "qoder"
                                && p["qoderModelFlag"] == true
                                && p["models"]
                                    .as_array()
                                    .is_some_and(|v| v.contains(&o["qoderModel"]))
                        })
                    {
                        return Err(INVALID.into());
                    }
                    return Ok(json!({"deferred":!self.providers.discover_qoder_efforts(model)}));
                }
                let manual = o["refresh"] == true && o["automatic"] != true;
                if o["refresh"] == true {
                    self.providers.refresh(o["automatic"] == true)
                }
                let mut result = json!({"providers":self.provider_list()});
                if manual {
                    result["rescanned"] = true.into();
                    self.changed();
                }
                return Ok(result);
            }
            "addDirectory" => {
                return Ok(json!({"path":self.add_directory(&string(o,"path",None,1024)?)?}))
            }
            "directory" => {
                let id = string(o, "id", Some(""), 256)?;
                let path = if id.is_empty() {
                    string(o, "cwd", None, 1024)?
                } else {
                    string(&self.store.session(&id)?, "workingDir", None, 1024)?
                };
                self.validate_file_root(&path)?;
                return Ok(json!({"path":path}));
            }
            "group" => {
                let name = label(o, "name")?;
                let mut id = string(o, "id", Some(""), 256)?;
                if id.is_empty() {
                    self.store.check_capacity("groups", 256)?;
                    id = new_id();
                    self.store
                        .run("INSERT INTO groups VALUES(?,?)", [&id, &name])?;
                } else {
                    if self
                        .store
                        .run("SELECT 1 FROM groups WHERE id=?", [&id])?
                        .is_empty()
                    {
                        return Err(MISSING.into());
                    }
                    self.store
                        .run("UPDATE groups SET name=? WHERE id=?", [&name, &id])?;
                }
                self.changed();
                return Ok(json!({"id":id,"name":name}));
            }
            "deleteGroup" => {
                self.store
                    .run("DELETE FROM groups WHERE id=?", [get_id()?])?;
                self.changed()
            }
            "fork" => {
                if let Some(target) = o.get("provider") {
                    let p = self
                        .provider_list()
                        .into_iter()
                        .find(|p| p["id"] == *target && p["available"] == true)
                        .ok_or("AI_PROVIDER_UNAVAILABLE")?;
                    if !p["fullAccessMode"].is_string()
                        && ELEVATED_MODES.contains(
                            &self.store.session(&get_id()?)?["mode"]
                                .as_str()
                                .unwrap_or(""),
                        )
                    {
                        return Err("AI_FULL_ACCESS_UNAVAILABLE".into());
                    }
                }
                let result = self.store.branch(o)?;
                crate::paseo::bindings_changed(self)?;
                self.changed();
                return Ok(result);
            }
            "create" => return self.create(o),
            "markRead" => {
                let through = o["through"].as_i64().filter(|v| *v > 0).ok_or(INVALID)?;
                self.store.run(
                    "UPDATE sessions SET unread=0 WHERE id=? AND unread=?",
                    params![get_id()?, through],
                )?;
                self.changed()
            }
            "history" => {
                let id = get_id()?;
                self.flush(&id)?;
                if o["brief"] == true {
                    return self
                        .store
                        .brief(&id, o["before"].as_i64().unwrap_or(i64::MAX));
                }
                let mut reply = self.store.history(
                    &id,
                    o["before"].as_i64().unwrap_or(i64::MAX),
                    history_limit(o),
                )?;
                reply["session"]["temporary"] = V::Array(self.temporary(&reply["session"])?);
                if let Some(p) = self
                    .provider_list()
                    .into_iter()
                    .find(|p| p["id"] == reply["session"]["provider"])
                {
                    reply["provider"] = p
                }
                if let Some(p) = self.pending(&id) {
                    reply["permission"] = p.clone()
                }
                if let Some(t) = self.turns.get(&id) {
                    if t.compacting {
                        reply["compacting"] = true.into()
                    }
                    if let Some(activity) = &t.activity {
                        reply["activity"] = activity.clone()
                    }
                    if let Some(seq) = t.seq {
                        reply["activeSeq"] = seq.into()
                    }
                }
                return Ok(reply);
            }
            "update" => return self.update(o),
            "delete" => {
                let id = get_id()?;
                if self.turns.contains_key(&id)
                    || self.jobs.iter().any(|job| job.id == id || job.parent == id)
                {
                    return Err(BUSY.into());
                }
                self.store.run("DELETE FROM sessions WHERE id=?", [&id])?;
                crate::paseo::bindings_changed(self)?;
                self.follow_ups.remove(&id);
                self.providers.close(&id);
                self.changed()
            }
            "send" => self.send(&get_id()?, o)?,
            "cancel" => {
                let id = get_id()?;
                if self.jobs.iter().any(|job| job.id == id) {
                    self.stop_task(&id, "cancelled");
                } else {
                    self.cancel_children(&id);
                    if let Some(t) = self.turns.get_mut(&id).filter(|t| !t.cancelling) {
                        t.cancelling = true;
                        t.permissions.clear();
                        self.providers.cancel(&id)
                    }
                }
            }
            "approve" | "answer" => return self.resolve(&get_id()?, o, action == "answer"),
            _ => return Err(INVALID.into()),
        }
        Ok(json!({}))
    }
}
#[cfg(test)]
mod tests;
