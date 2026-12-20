//! A project directory may host many independent workspaces. Archive by
//! workspace ID, never by folder alone. Keep the archive's membership for undo.
use super::{Catalog, Project, Registry, Space};
use crate::{workspace::Workspace, Res, V};
use rusqlite::params;
use serde_json::json;
use std::collections::HashMap;

const MISSING: &str = "Workspace not found";
const STALE: &str = "Workspace archive changed";
impl Catalog {
    pub fn hidden(&self, id: &str) -> bool {
        self.registry.borrow().hidden.contains_key(id)
    }
    pub(super) fn refresh_archives(&self, ws: &Workspace, r: &mut Registry) -> Res<()> {
        let mut hidden = HashMap::new();
        let records = ws
            .store
            .run("SELECT workspaceId,archivedAt FROM paseo_archives", [])?;
        if !records.is_empty() {
            // A desktop restore, or a new desktop chat in the implicit workspace,
            // reopens that workspace without unarchiving its other conversations.
            let active = ws.store.run(
                "SELECT DISTINCT a.workspaceId FROM paseo_archives a
                JOIN sessions s ON s.cwd=a.cwd AND s.parentId IS NULL AND s.archived=0
                LEFT JOIN phone_bindings b ON b.sessionId=s.id
                WHERE b.workspaceId=a.workspaceId OR (a.isHome=1 AND b.workspaceId IS NULL)",
                [],
            )?;
            for row in records {
                let id = row["workspaceId"].as_str().ok_or(MISSING)?;
                if active.iter().any(|a| a["workspaceId"] == id) {
                    ws.store
                        .run("DELETE FROM paseo_archives WHERE workspaceId=?", [id])?;
                } else {
                    hidden.insert(
                        id.to_owned(),
                        row["archivedAt"].as_str().unwrap_or("").to_owned(),
                    );
                }
            }
        }
        r.hidden = hidden;
        Ok(())
    }
    pub fn lookup(&self, key: &str) -> Res<(Project, Space)> {
        let projects = self.projects();
        let space = self
            .spaces(&projects)
            .into_iter()
            .find(|s| s.id == key)
            .ok_or(MISSING)?;
        let p = projects
            .into_iter()
            .find(|p| p.id == space.project)
            .ok_or(MISSING)?;
        Ok((p, space))
    }
    pub fn stamp(&self, key: &str) -> Option<String> {
        self.registry
            .borrow()
            .hidden
            .get(key)
            .filter(|s| !s.is_empty())
            .cloned()
    }
    pub fn archive(
        &self,
        ws: &Workspace,
        key: &str,
        stamp: String,
        check: impl Fn(&V) -> Res<()>,
    ) -> Res<String> {
        let (p, _) = self.lookup(key)?;
        if let Some(prior) = self.stamp(key) {
            return Ok(prior);
        }
        if self.hidden(key) {
            return Err(MISSING.into());
        }
        let home = p.home == key;
        ws.store.transaction(|| {
            let rows = ws.store.run(
                "SELECT s.id,s.status,s.team,s.mode FROM sessions s
                LEFT JOIN phone_bindings b ON b.sessionId=s.id
                WHERE s.cwd=? AND s.parentId IS NULL AND s.archived=0
                AND (b.workspaceId=? OR (? AND b.workspaceId IS NULL))",
                params![p.path, key, home],
            )?;
            for row in &rows {
                check(row)?;
            }
            ws.store.run(
                "INSERT INTO paseo_archives(workspaceId,cwd,isHome,archivedAt) VALUES(?,?,?,?)",
                params![key, p.path, home, stamp],
            )?;
            for row in rows {
                let id = row["id"].as_str().ok_or(MISSING)?;
                ws.store.run(
                    "INSERT INTO paseo_archive_members(sessionId,workspaceId) VALUES(?,?)",
                    params![id, key],
                )?;
                ws.store
                    .run("UPDATE sessions SET archived=1 WHERE id=?", [id])?;
            }
            Ok(())
        })?;
        self.registry
            .borrow_mut()
            .hidden
            .insert(key.into(), stamp.clone());
        self.reload_bindings(ws)?;
        ws.changed();
        Ok(stamp)
    }
    pub fn restore(&self, ws: &Workspace, key: &str, check: impl Fn(&V) -> Res<()>) -> Res<()> {
        let (p, _) = self.lookup(key)?;
        if !self.hidden(key) {
            return Ok(());
        }
        self.stamp(key).ok_or(MISSING)?;
        ws.validate_directory(&p.path)?;
        ws.store.transaction(|| {
            let members = ws.store.run(
                "SELECT s.id,s.cwd,s.status,s.team,s.mode,s.parentId FROM sessions s
                 JOIN paseo_archive_members a ON a.sessionId=s.id WHERE a.workspaceId=? AND s.archived=1",
                [key],
            )?;
            for row in &members {
                let id = row["id"].as_str().ok_or(MISSING)?;
                if row["cwd"] != p.path || !row["parentId"].is_null() || self.space_for(&p,id) != key {
                    return Err(STALE.into());
                }
                check(row)?;
                ws.store.run("UPDATE sessions SET archived=0 WHERE id=?", [id])?;
            }
            ws.store.run("DELETE FROM paseo_archives WHERE workspaceId=?", [key])?;
            Ok(())
        })?;
        self.reload_bindings(ws)?;
        self.registry.borrow_mut().hidden.remove(key);
        ws.changed();
        Ok(())
    }

    // Removing a workspace forgets its container and title only. The implicit
    // directory workspace stays hidden until it is explicitly used again.
    pub fn remove_archive(&self, ws: &Workspace, key: &str, expected: &str) -> Res<()> {
        let (p, _) = self.lookup(key)?;
        if self.stamp(key).as_deref() != Some(expected) {
            return Err(STALE.into());
        }
        ws.store.transaction(|| {
            ws.store
                .run("DELETE FROM paseo_titles WHERE workspaceId=?", [key])?;
            ws.store
                .run("DELETE FROM paseo_pins WHERE workspaceId=?", [key])?;
            if p.home == key {
                ws.store.run(
                    "DELETE FROM paseo_archive_members WHERE workspaceId=?",
                    [key],
                )?;
                ws.store.run(
                    "UPDATE paseo_archives SET archivedAt=NULL WHERE workspaceId=?",
                    [key],
                )?;
            } else {
                ws.store
                    .run("DELETE FROM paseo_archives WHERE workspaceId=?", [key])?;
                ws.store.run("DELETE FROM paseo_spaces WHERE id=?", [key])?;
            }
            Ok(())
        })?;
        let mut r = self.registry.borrow_mut();
        r.titles.remove(key);
        r.pins.remove(key);
        r.spaces.retain(|s| s.id != key);
        r.bindings.retain(|_, v| v != key);
        r.receipts.retain(|_, v| v != key);
        if p.home == key {
            r.hidden.insert(key.into(), String::new());
        } else {
            r.hidden.remove(key);
        }
        drop(r);
        self.reload_bindings(ws)?;
        ws.changed();
        Ok(())
    }
    pub fn reopen_home(&self, ws: &Workspace, p: &Project) -> Res<()> {
        if self.hidden(&p.home) {
            ws.store
                .run("DELETE FROM paseo_archives WHERE workspaceId=?", [&p.home])?;
            self.registry.borrow_mut().hidden.remove(&p.home);
            ws.changed();
        }
        Ok(())
    }
    pub fn archives(&self) -> Vec<V> {
        let projects = self.projects();
        let mut result = Vec::new();
        for s in self.spaces(&projects) {
            let Some(stamp) = self.stamp(&s.id) else {
                continue;
            };
            let Some(p) = projects.iter().find(|p| p.id == s.project) else {
                continue;
            };
            let name = self.title(&s.id).unwrap_or(s.title);
            result.push(
                json!({"workspaceId":s.id,"projectId":p.id,"projectName":p.name,
                "name":name,"branch":null,"archivedAt":stamp,"agents":[]}),
            );
        }
        result.sort_by(|a, b| {
            b["archivedAt"]
                .as_str()
                .cmp(&a["archivedAt"].as_str())
                .then_with(|| b["workspaceId"].as_str().cmp(&a["workspaceId"].as_str()))
        });
        result
    }
}
