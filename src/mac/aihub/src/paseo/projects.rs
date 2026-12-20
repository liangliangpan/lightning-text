//! Project identities and workspace bindings belong to the local AI Hub
//! profile. Every connection reads the editor's directory registry.
mod archives;
use super::id;
use crate::{
    workspace::{canonical_directory, Workspace},
    Res, V,
};
use rusqlite::params;
use serde_json::json;
use sha2::{Digest, Sha256};
use std::{
    cell::RefCell,
    collections::HashMap,
    ffi::CString,
    fs::{self, File, OpenOptions},
    os::unix::{fs::OpenOptionsExt, io::AsRawFd},
    path::Path,
};
const INVALID: &str = "Choose an existing directory on this Mac";

fn name_ok(s: &str) -> bool {
    !s.is_empty()
        && !matches!(s, "." | "..")
        && s.trim() == s
        && s.len() <= 255
        && !s
            .chars()
            .any(|c| c.is_control() || matches!(c, '/' | '\\' | ':'))
}
fn open_dir(path: &str) -> Res<File> {
    let f = OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_DIRECTORY | libc::O_NOFOLLOW | libc::O_CLOEXEC)
        .open(path)
        .map_err(|_| INVALID)?;
    if canonical_directory(path).as_deref() != Ok(path) {
        return Err(INVALID.into());
    }
    Ok(f)
}
fn key(prefix: &str, path: &str) -> String {
    let hash = Sha256::digest(format!("{prefix}/{path}").as_bytes());
    format!(
        "{prefix}_{:016x}",
        u64::from_be_bytes(hash[..8].try_into().unwrap())
    )
}
#[derive(Clone)]
pub(super) struct Project {
    pub path: String,
    pub name: String,
    pub id: String,
    pub home: String,
}
impl Project {
    fn new(path: &str, default: &str) -> Self {
        let name = if path == default {
            "default"
        } else {
            Path::new(path)
                .file_name()
                .and_then(|s| s.to_str())
                .unwrap_or(path)
        };
        Self {
            path: path.into(),
            name: name.into(),
            id: key("prj", path),
            home: key("wks", path),
        }
    }
    pub fn descriptor(&self) -> V {
        json!({"projectId":self.id,"projectKey":self.id,"projectDisplayName":self.name,
            "projectRootPath":self.path,"projectKind":"directory"})
    }
    pub fn placement(&self) -> V {
        json!({"projectKey":self.id,"projectName":self.name,
            "checkout":{"cwd":self.path,"isGit":false,"currentBranch":null,"remoteUrl":null,
                "isPaseoOwnedWorktree":false,"mainRepoRoot":null}})
    }
}
#[derive(Clone)]
pub(super) struct Space {
    pub project: String,
    pub worktree: Option<String>,
    pub id: String,
    pub title: String,
}
#[derive(Default)]
struct Registry {
    projects: Vec<Project>,
    spaces: Vec<Space>,
    bindings: HashMap<String, String>,
    // Public workspace -> (checkout directory, representative chat).
    checkouts: HashMap<String, (String, String)>,
    hidden: HashMap<String, String>,
    titles: HashMap<String, String>,
    pins: HashMap<String, String>,
    receipts: HashMap<String, String>,
}
pub(super) struct Catalog {
    home: String,
    registry: RefCell<Registry>,
}
impl Catalog {
    pub fn new(ws: &Workspace) -> Res<Self> {
        let home = std::env::var("CFFIXED_USER_HOME")
            .or_else(|_| std::env::var("HOME"))
            .map_err(|_| INVALID)?;
        let catalog = Self {
            home: canonical_directory(&home)?,
            registry: RefCell::default(),
        };
        catalog.refresh(ws)?;
        {
            let mut r = catalog.registry.borrow_mut();
            for row in ws
                .store
                .run("SELECT workspaceId,title FROM paseo_titles", [])?
            {
                let key = row["workspaceId"].as_str().ok_or(INVALID)?;
                let title = row["title"].as_str().ok_or(INVALID)?;
                r.titles.insert(key.into(), title.into());
            }
            for row in ws
                .store
                .run("SELECT workspaceId,pinnedAt FROM paseo_pins", [])?
            {
                let key = row["workspaceId"].as_str().ok_or(INVALID)?;
                let stamp = row["pinnedAt"].as_str().ok_or(INVALID)?;
                r.pins.insert(key.into(), stamp.into());
            }
        }
        catalog.reload_bindings(ws)?;
        Ok(catalog)
    }
    pub fn reload_bindings(&self, ws: &Workspace) -> Res<()> {
        let mut r = self.registry.borrow_mut();
        r.spaces.clear();
        r.bindings.clear();
        r.receipts.clear();
        r.checkouts.clear();
        let mut splits = std::collections::HashSet::new();
        for row in ws.store.run("SELECT * FROM phone_bindings", [])? {
            let chat = row["sessionId"].as_str().ok_or(INVALID)?;
            let workspace = row["workspaceId"].as_str();
            if let Some(id) = workspace {
                r.bindings.insert(chat.to_owned(), id.to_owned());
            }
            if let Some(dir) = row["worktree"].as_str() {
                let id = match workspace {
                    Some(id) => id.to_owned(),
                    None => key("wks", row["cwd"].as_str().ok_or(INVALID)?),
                };
                if row["backing"] == id {
                    splits.insert(id.clone());
                }
                if row["archived"] == false || row["archived"] == 0 {
                    r.checkouts.insert(id, (dir.to_owned(), chat.to_owned()));
                }
            }
        }
        for row in ws.store.run(
            "SELECT id,cwd,title,receipt,worktree FROM paseo_spaces ORDER BY rowid",
            [],
        )? {
            let sid = row["id"].as_str().ok_or(INVALID)?.to_owned();
            if row["worktree"].is_string() && !splits.contains(&sid) {
                continue;
            }
            if let Some(receipt) = row["receipt"].as_str() {
                r.receipts.insert(receipt.to_owned(), sid.clone());
            }
            let worktree = r
                .checkouts
                .get(&sid)
                .map(|(dir, _)| dir.clone())
                .or_else(|| row["worktree"].as_str().map(str::to_owned));
            r.spaces.push(Space {
                id: sid,
                worktree,
                project: key("prj", row["cwd"].as_str().ok_or(INVALID)?),
                title: row["title"].as_str().ok_or(INVALID)?.to_owned(),
            });
        }
        Ok(())
    }
    pub fn refresh(&self, ws: &Workspace) -> Res<()> {
        let all = ws.directories()?;
        let mut r = self.registry.borrow_mut();
        let paths = std::iter::once(&ws.default_directory)
            .chain(all.iter().filter(|p| **p != ws.default_directory));
        if !paths.clone().eq(r.projects.iter().map(|p| &p.path)) {
            r.projects = paths
                .map(|p| Project::new(p, &ws.default_directory))
                .collect();
        }
        self.refresh_archives(ws, &mut r)
    }
    pub fn projects(&self) -> Vec<Project> {
        self.registry.borrow().projects.clone()
    }
    fn expand(&self, path: &str) -> String {
        if path == "~" {
            self.home.clone()
        } else if let Some(leaf) = path.strip_prefix("~/") {
            format!("{}/{leaf}", self.home)
        } else {
            path.to_owned()
        }
    }
    fn resolve(&self, path: &str) -> Res<String> {
        let path = self.expand(path);
        if !path.starts_with('/')
            || path.len() > 1024
            || path.split('/').any(|s| s == "..")
            || fs::symlink_metadata(Path::new(&path)).is_ok_and(|m| m.is_symlink())
        {
            return Err(INVALID.into());
        }
        canonical_directory(&path).map_err(|_| INVALID.into())
    }
    pub fn checkout_project(&self, path: &str, space: &V) -> Option<Project> {
        if let Some(id) = space.as_str() {
            let r = self.registry.borrow();
            if let Some((dir, _)) = r.checkouts.get(id) {
                if dir != path {
                    return None;
                }
                let extra = r.spaces.iter().find(|s| s.id == id);
                return r
                    .projects
                    .iter()
                    .find(|p| p.home == id || extra.is_some_and(|s| s.project == p.id))
                    .cloned();
            }
        }
        self.registered(path)
    }
    pub fn registered(&self, path: &str) -> Option<Project> {
        self.registry
            .borrow()
            .projects
            .iter()
            .find(|p| p.path == path)
            .cloned()
    }
    pub fn find(&self, path: &str) -> Option<Project> {
        let p = self.registered(&self.expand(path))?;
        (canonical_directory(&p.path).as_deref() == Ok(&p.path)).then_some(p)
    }
    pub fn add(&self, ws: &Workspace, input: &str) -> Res<Project> {
        let path = self.resolve(input)?;
        let path = ws.add_directory(&path)?;
        self.refresh(ws)?;
        self.registered(&path).ok_or_else(|| INVALID.into())
    }
    pub fn remove(&self, ws: &Workspace, project_id: &str, full: bool) -> Res<Vec<String>> {
        let projects = self.projects();
        let p = projects
            .iter()
            .find(|p| p.id == project_id)
            .ok_or(INVALID)?;
        if p.path == ws.default_directory {
            return Err("The default AI Hub project is always available".into());
        }
        let mut ids = vec![p.home.clone()];
        ids.extend(
            self.registry
                .borrow()
                .spaces
                .iter()
                .filter(|s| s.project == p.id)
                .map(|s| s.id.clone()),
        );
        let active = ws.store.run(
            "SELECT id,status FROM sessions WHERE cwd=? AND archived=0",
            [&p.path],
        )?;
        if !full && !active.is_empty() {
            return Err("Full Access required to archive chats".into());
        }
        if active
            .iter()
            .any(|a| matches!(a["status"].as_str(), Some("running" | "queued" | "waiting")))
        {
            return Err("Finish running tasks first".into());
        }
        // Archive the chats, retaining their data and all files on disk.
        ws.store.transaction(|| {
            ws.store
                .run("DELETE FROM paseo_archives WHERE cwd=?", [&p.path])?;
            for key in &ids {
                ws.store
                    .run("DELETE FROM paseo_titles WHERE workspaceId=?", [key])?;
                ws.store
                    .run("DELETE FROM paseo_pins WHERE workspaceId=?", [key])?;
            }
            ws.store.run(
                "INSERT OR IGNORE INTO removed_projects(cwd) VALUES(?)",
                [&p.path],
            )?;
            ws.store
                .run("UPDATE sessions SET archived=1 WHERE cwd=?", [&p.path])?;
            ws.store
                .run("DELETE FROM paseo_spaces WHERE cwd=?", [&p.path])?;
            Ok(())
        })?;
        self.refresh(ws)?;
        let mut r = self.registry.borrow_mut();
        r.spaces.retain(|s| s.project != p.id);
        r.titles.retain(|k, _| !ids.contains(k));
        r.pins.retain(|k, _| !ids.contains(k));
        r.receipts.retain(|_, v| !ids.contains(v));
        r.bindings.retain(|_, v| !ids.contains(v));
        ws.changed();
        Ok(ids)
    }
    pub fn create_folder(
        &self,
        ws: &Workspace,
        parent: &str,
        name: &str,
    ) -> Result<Project, (&'static str, String)> {
        if !name_ok(name) {
            return Err(("invalid_name", "Invalid folder name".into()));
        }
        let path = self
            .resolve(parent)
            .map_err(|e| ("parent_directory_not_found", e))?;
        let dir = open_dir(&path).map_err(|e| ("parent_directory_not_found", e))?;
        let child = Path::new(&path).join(name);
        let child = child
            .to_str()
            .filter(|s| s.len() <= 1024)
            .ok_or(("invalid_name", "Path too long".into()))?;
        ws.store
            .check_capacity("directories", 256)
            .map_err(|e| ("registration_failed", e))?;
        let name = CString::new(name).map_err(|_| ("invalid_name", INVALID.into()))?;
        // Anchor creation at the verified file descriptor even during renames.
        if unsafe { libc::mkdirat(dir.as_raw_fd(), name.as_ptr(), 0o700) } != 0 {
            return Err(match std::io::Error::last_os_error().kind() {
                std::io::ErrorKind::AlreadyExists => {
                    ("directory_exists", "Folder already exists".into())
                }
                std::io::ErrorKind::PermissionDenied => {
                    ("permission_denied", "Cannot write to this folder".into())
                }
                _ => ("filesystem_error", "Unable to create folder".into()),
            });
        }
        self.add(ws, child).map_err(|e| ("registration_failed", e))
    }
    pub fn suggestions(&self, m: &V) -> Vec<String> {
        if m["includeDirectories"] == false {
            return vec![];
        }
        let query = m["query"].as_str().unwrap_or("").trim();
        let limit = m["limit"].as_u64().unwrap_or(30).clamp(1, 100) as usize;
        let mut paths = vec![];
        let mut seen = std::collections::HashSet::new();
        let expanded = self.expand(query);
        let search = expanded.to_lowercase();
        for p in self.projects() {
            if paths.len() >= limit {
                return paths;
            }
            if p.path.to_lowercase().contains(&search) && seen.insert(p.path.clone()) {
                paths.push(p.path)
            }
        }
        let (base, partial) = query.rsplit_once('/').unwrap_or(("~", query));
        let base = if base.is_empty() { "/" } else { base };
        let Ok(folder) = self.resolve(base) else {
            return paths;
        };
        let partial = partial.to_lowercase();
        if let Ok(entries) = fs::read_dir(folder) {
            for entry in entries.take(4096).flatten() {
                if paths.len() >= limit {
                    break;
                }
                if !entry.file_type().is_ok_and(|t| t.is_dir()) {
                    continue;
                }
                let Ok(name) = entry.file_name().into_string() else {
                    continue;
                };
                if name.starts_with('.') && !partial.starts_with('.')
                    || !name.to_lowercase().contains(&partial)
                {
                    continue;
                }
                let Ok(path) = entry.path().into_os_string().into_string() else {
                    continue;
                };
                if seen.insert(path.clone()) {
                    paths.push(path)
                }
            }
        }
        paths
    }
    pub fn spaces(&self, projects: &[Project]) -> Vec<Space> {
        let mut list: Vec<_> = projects
            .iter()
            .map(|p| Space {
                project: p.id.clone(),
                worktree: self
                    .registry
                    .borrow()
                    .checkouts
                    .get(&p.home)
                    .map(|(dir, _)| dir.clone()),
                id: p.home.clone(),
                title: p.name.clone(),
            })
            .collect();
        list.extend(
            self.registry
                .borrow()
                .spaces
                .iter()
                .filter(|s| projects.iter().any(|p| p.id == s.project))
                .cloned(),
        );
        list
    }
    // The phone sidebar edits workspace titles, whereas the tab menu edits
    // individual agents. Keep the derived name intact so reset works on both
    // the implicit folder workspace and persistent extra workspaces.
    pub fn title(&self, key: &str) -> Option<String> {
        self.registry.borrow().titles.get(key).cloned()
    }
    // One Paseo workspace may contain several independently pinned AI Hub chats.
    pub fn pinned_at(&self, key: &str) -> Option<String> {
        self.registry.borrow().pins.get(key).cloned()
    }
    pub fn set_pin(&self, ws: &Workspace, key: &str, stamp: Option<String>) -> Res<Option<String>> {
        self.lookup(key)?;
        if self.hidden(key) {
            return Err("Workspace is archived".into());
        }
        let mut r = self.registry.borrow_mut();
        if let Some(value) = &stamp {
            ws.store.run(
                "INSERT OR REPLACE INTO paseo_pins(workspaceId,pinnedAt) VALUES(?,?)",
                params![key, value],
            )?;
            r.pins.insert(key.into(), value.clone());
        } else {
            ws.store
                .run("DELETE FROM paseo_pins WHERE workspaceId=?", [key])?;
            r.pins.remove(key);
        }
        ws.changed();
        Ok(stamp)
    }
    fn parse_title(raw: &V) -> Res<Option<String>> {
        if raw.is_null() {
            return Ok(None);
        }
        let t = raw.as_str().ok_or("Invalid workspace title")?.trim();
        if t.chars().count() > 512 || t.chars().any(char::is_control) {
            return Err("Invalid workspace title".into());
        }
        Ok((!t.is_empty()).then(|| t.to_owned()))
    }
    pub fn set_title(&self, ws: &Workspace, key: &str, raw: &V) -> Res<Option<String>> {
        if self.hidden(key) {
            return Err("Workspace is archived".into());
        }
        let value = Self::parse_title(raw)?;
        let mut r = self.registry.borrow_mut();
        if !r.projects.iter().any(|p| p.home == key) && !r.spaces.iter().any(|s| s.id == key) {
            return Err("Workspace not found".into());
        }
        if value.as_ref() == r.titles.get(key) {
            return Ok(value);
        }
        if let Some(t) = &value {
            ws.store.run(
                "INSERT OR REPLACE INTO paseo_titles(workspaceId,title) VALUES(?,?)",
                params![key, t],
            )?;
            r.titles.insert(key.into(), t.clone());
        } else {
            ws.store
                .run("DELETE FROM paseo_titles WHERE workspaceId=?", [key])?;
            r.titles.remove(key);
        }
        ws.changed();
        Ok(value)
    }
    pub fn space_for(&self, p: &Project, session: &str) -> String {
        self.registry
            .borrow()
            .bindings
            .get(session)
            .cloned()
            .unwrap_or_else(|| p.home.clone())
    }
    pub fn checkout_source(&self, space: &str, path: &str) -> Option<String> {
        self.registry
            .borrow()
            .checkouts
            .get(space)
            .filter(|(dir, _)| dir == path)
            .map(|(_, id)| id.clone())
    }
    pub fn bind(
        &self,
        ws: &Workspace,
        p: &Project,
        session: &str,
        space: &str,
        source: Option<&str>,
    ) -> Res<()> {
        if let Some(source) = source {
            ws.store
                .transaction(|| ws.store.inherit_checkout(source, session))?;
        } else if space != p.home {
            ws.store.run(
                "INSERT INTO paseo_bindings(sessionId,workspaceId) VALUES(?,?)",
                params![session, space],
            )?;
        }
        self.reload_bindings(ws)
    }
    pub fn check_space(&self, p: &Project, requested: &V) -> Res<String> {
        if requested.as_str().is_some_and(|key| self.hidden(key)) {
            return Err("Workspace is archived".into());
        }
        if requested.is_null() || *requested == p.home {
            return Ok(p.home.clone());
        }
        self.registry
            .borrow()
            .spaces
            .iter()
            .find(|v| v.project == p.id && v.id == *requested)
            .map(|v| v.id.clone())
            .ok_or_else(|| "Access to this session is disabled".into())
    }
    pub fn create_space(&self, ws: &Workspace, m: &V) -> Res<Space> {
        let source = &m["source"];
        if source["kind"] != "directory"
            || m["background"] == true
            || m["agent"].is_object()
            || m["workspaceId"].is_string()
        {
            return Err("Choose a local directory workspace".into());
        }
        let p = self
            .registered(&self.expand(source["path"].as_str().ok_or(INVALID)?))
            .ok_or(INVALID)?;
        ws.validate_directory(&p.path)?;
        if !source["projectId"].is_null() && source["projectId"] != p.id {
            return Err(INVALID.into());
        }
        let receipt = m["idempotencyKey"]
            .as_str()
            .filter(|s| !s.is_empty() && s.len() <= 512);
        let mut r = self.registry.borrow_mut();
        if let Some(prior) = receipt.and_then(|k| r.receipts.get(k)) {
            if r.hidden.contains_key(prior) {
                return Err("Workspace is archived".into());
            }
            return r
                .spaces
                .iter()
                .find(|s| s.id == *prior && s.project == p.id)
                .cloned()
                .ok_or_else(|| INVALID.into());
        }
        if r.spaces.len() >= 256 {
            return Err("Too many workspaces".into());
        }
        let count = r.spaces.iter().filter(|s| s.project == p.id).count() + 1;
        let title = Self::parse_title(&m["title"])?;
        let space = Space {
            id: key("wks", &id()),
            worktree: None,
            project: p.id.clone(),
            title: format!("{} · {count}", p.name),
        };
        ws.store.transaction(|| {
            ws.store.run(
                "INSERT INTO paseo_spaces(id,cwd,title,receipt) VALUES(?,?,?,?)",
                params![space.id, p.path, space.title, receipt],
            )?;
            if let Some(t) = &title {
                ws.store.run(
                    "INSERT INTO paseo_titles(workspaceId,title) VALUES(?,?)",
                    params![space.id, t],
                )?;
            }
            Ok(())
        })?;
        if let Some(t) = title {
            r.titles.insert(space.id.clone(), t);
        }
        if let Some(k) = receipt {
            r.receipts.insert(k.to_owned(), space.id.clone());
        }
        r.spaces.push(space.clone());
        Ok(space)
    }
}
