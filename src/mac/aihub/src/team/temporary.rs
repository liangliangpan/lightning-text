//! Temporary agent handles belong to one parent and are never reassigned.
use super::{DENIED, INVALID, LIMIT, UNAVAILABLE};
use crate::workspace::{full_access_mode, label, string, Workspace};
use crate::{Res, V};
use rusqlite::params;
use serde_json::json;
use std::collections::HashSet;

fn valid_combination(row: &V, providers: &[V]) -> bool {
    let Some(p) = providers.iter().find(|p| p["id"] == row["provider"]) else {
        return false;
    };
    let (Some(model), Some(effort)) = (row["model"].as_str(), row["effort"].as_str()) else {
        return false;
    };
    if row["access"] == "full-access" {
        // A grant made before discovery uses the generic Full Access name.
        let Some(mode) = full_access_mode(p) else {
            return false;
        };
        if row["mode"] != "full-access" && row["mode"] != mode {
            return false;
        }
    }
    if !model.is_empty()
        && !p["models"]
            .as_array()
            .is_some_and(|list| list.iter().any(|m| m == model))
    {
        return false;
    }
    if effort.is_empty() {
        return true;
    }
    let key = if model.is_empty() {
        p["preferredModel"].as_str().unwrap_or("")
    } else {
        model
    };
    p["modelEfforts"][key]
        .as_array()
        .or_else(|| p["efforts"].as_array())
        .is_some_and(|list| list.iter().any(|e| e == effort))
}

impl Workspace {
    pub(super) fn recent_team(&self) -> Res<V> {
        let rows = self
            .store
            .run("SELECT payload FROM team_preset WHERE id=1", [])?;
        if let Some(data) = rows.first().and_then(|row| row["payload"].as_str()) {
            let payload: V = serde_json::from_str(data).map_err(|_| "AI_STORAGE_ERROR")?;
            if payload.is_object() {
                return Ok(payload);
            }
        }
        Ok(json!({}))
    }

    pub fn temporary(&self, session: &V) -> Res<Vec<V>> {
        let numbers: Vec<_> = session["team"]
            .as_str()
            .unwrap_or("")
            .split(',')
            .filter_map(|key| key.strip_prefix('t')?.parse::<i64>().ok())
            .collect();
        if numbers.is_empty() {
            return Ok(vec![]);
        }
        let providers = self.provider_list();
        let mut rows = self.store.run(
            "SELECT 't' || number AS id,provider,model,effort,access,mode FROM temporary_agents
             WHERE parent=? AND number IN (SELECT value FROM json_each(?)) ORDER BY number",
            params![session["id"].as_str(), json!(numbers).to_string()],
        )?;
        for a in &mut rows {
            a["name"] = a["id"].clone();
            a["temporary"] = V::Bool(true);
            a["prompt"] = V::String(String::new());
            a["available"] = V::Bool(valid_combination(a, &providers));
        }
        Ok(rows)
    }

    // Part of the caller's transaction for session creation or team selection.
    pub fn save_team(&self, session: &V, options: &V) -> Res<String> {
        let parent = string(session, "id", None, 256)?;
        let default = if session["mode"]
            .as_str()
            .is_none_or(|m| crate::workspace::ELEVATED_MODES.contains(&m))
        {
            "full-access"
        } else {
            "read-only"
        };
        let access = string(options, "access", Some(default), 256)?;
        let items = match options.get("temporary") {
            None => &[][..],
            Some(v) => v.as_array().ok_or(INVALID)?.as_slice(),
        };
        if !session["parentId"].is_null()
            || !matches!(
                access.as_str(),
                "read-only" | "workspace-write" | "full-access"
            )
            || items.len() > 64
        {
            return Err(INVALID.into());
        }
        let named = self.checked_team(options)?;
        let mut ids = named.clone();
        let mut seen = HashSet::new();
        let mut preset = Vec::new();
        let providers = if items.is_empty() {
            Vec::new()
        } else {
            self.provider_list()
        };
        for item in items {
            let provider = string(item, "provider", None, 256)?;
            let model = string(item, "model", Some(""), 256)?;
            let effort = string(item, "effort", Some(""), 256)?;
            if !seen.insert((provider.clone(), model.clone())) {
                return Err(INVALID.into());
            }
            let mode = if access == "full-access" {
                providers
                    .iter()
                    .find(|p| p["id"] == provider)
                    .and_then(full_access_mode)
                    .ok_or(UNAVAILABLE)?
            } else {
                String::new()
            };
            let row = json!({"provider":provider,"model":model,"effort":effort,"access":access,"mode":mode});
            if !valid_combination(&row, &providers) {
                return Err(UNAVAILABLE.into());
            }
            preset.push(json!({"provider":provider,"model":model,"effort":effort}));
            if parent.is_empty() {
                continue;
            }
            let prior = self.store.run(
                "SELECT number FROM temporary_agents WHERE parent=? AND provider=? AND model=?
                    AND effort=? AND access=? AND (mode=? OR (access='full-access' AND mode='full-access'))
                    ORDER BY number LIMIT 1",
                params![parent, provider, model, effort, access, mode],
            )?;
            let number = match prior.first().and_then(|row| row["number"].as_i64()) {
                Some(n) => n,
                None => {
                    let n=self.store.run("SELECT coalesce(max(number),0)+1 AS n FROM temporary_agents WHERE parent=?",[&parent])?
                        .first().and_then(|r|r["n"].as_i64()).ok_or(LIMIT)?;
                    self.store.run("INSERT INTO temporary_agents(parent,provider,model,effort,access,mode,number) VALUES(?,?,?,?,?,?,?)",
                        params![parent,provider,model,effort,access,mode,n])?;
                    n
                }
            };
            ids.push(format!("t{number}"));
        }
        let team = ids.join(",");
        if !parent.is_empty() {
            self.store.run(
                "UPDATE sessions SET team=? WHERE id=?",
                params![team, parent],
            )?;
        }
        if !team.is_empty() || !preset.is_empty() {
            let payload = json!({"agents":named,"temporary":preset,"access":access});
            self.store.run(
                "INSERT OR REPLACE INTO team_preset(id,payload) VALUES(1,?)",
                [payload.to_string()],
            )?;
        }
        Ok(team)
    }
}

pub(super) fn resolve_agent(o: &V, team: &[V], prior: Option<&V>) -> Res<V> {
    let mut selectors = ["agent", "temp", "harness", "resumeSessionId"]
        .into_iter()
        .filter(|key| o.get(*key).is_some());
    let selector = selectors.next().ok_or(INVALID)?;
    let extra = o.as_object().ok_or(INVALID)?.keys().any(|k| {
        !matches!(
            k.as_str(),
            "op" | "agent"
                | "temp"
                | "harness"
                | "resumeSessionId"
                | "model"
                | "effort"
                | "title"
                | "query"
                | "async"
                | "timeout"
                | "cwd"
        )
    });
    if selectors.next().is_some()
        || extra
        || (selector != "harness" && (o.get("model").is_some() || o.get("effort").is_some()))
    {
        return Err(INVALID.into());
    }
    let value = string(o, selector, None, 256)?;
    let model = string(o, "model", Some(""), 256)?;
    let effort = string(o, "effort", Some(""), 256)?;
    let mut agent = team
        .iter()
        .find(|item| {
            let temporary = item["temporary"] == true;
            match selector {
                "resumeSessionId" => prior.is_some_and(|row| item["id"] == row["agentId"]),
                "agent" => !temporary && item["name"] == value,
                "temp" => temporary && item["id"] == value,
                _ => {
                    temporary
                        && item["provider"] == value
                        && item["model"] == model
                        && item["effort"] == effort
                }
            }
        })
        .ok_or(DENIED)?
        .clone();
    if let Some(row) = prior {
        let original: V =
            serde_json::from_str(row["snapshot"].as_str().ok_or(DENIED)?).map_err(|_| DENIED)?;
        if !original.is_object()
            || ![
                "id",
                "provider",
                "model",
                "effort",
                "mode",
                "access",
                "name",
                "prompt",
                "description",
            ]
            .iter()
            .all(|&key| original[key] == agent[key])
        {
            return Err(DENIED.into());
        }
        if let Some(title) = original.get("title") {
            agent["title"] = title.clone();
        }
    }
    if o.get("title").is_some() {
        let title = label(o, "title")?;
        if title.chars().count() > 96 {
            return Err(LIMIT.into());
        }
        agent["title"] = V::String(title);
    }
    Ok(agent)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn full_access_uses_launch_flags_and_validates_acp_grants() {
        for id in ["dsh", "dsh-desktop", "antigravity"] {
            assert_eq!(
                full_access_mode(&json!({"id":id,"modes":["ask"]})).as_deref(),
                Some("full-access")
            );
        }
        let mut row = json!({"provider":"qoder","model":"","effort":"","mode":"full-access","access":"full-access"});
        let qoder = [json!({"id":"qoder","modes":["plan","yolo"]})];
        assert!(valid_combination(&row, &qoder));
        assert!(!valid_combination(
            &row,
            &[json!({"id":"qoder","modes":["ask"]})]
        ));
        row["mode"] = json!("yolo");
        assert!(valid_combination(&row, &qoder));
        row["mode"] = json!("ask");
        assert!(!valid_combination(&row, &qoder));
    }

    #[test]
    fn resume_requires_same_role_and_access() {
        let original = json!({"id":"t1","name":"t1","temporary":true,"access":"read-only","provider":"codex","model":"test","effort":"low","mode":"","prompt":""});
        let prior = json!({"agentId":"t1","snapshot":original.to_string()});
        let o = json!({"resumeSessionId":"session","query":"continue"});
        assert_eq!(
            resolve_agent(&o, std::slice::from_ref(&original), Some(&prior)).unwrap(),
            original
        );
        for key in [
            "id",
            "mode",
            "prompt",
            "model",
            "access",
            "provider",
            "effort",
            "description",
            "name",
        ] {
            let mut changed = original.clone();
            changed[key] = json!("new-value");
            assert_eq!(
                resolve_agent(&o, &[changed], Some(&prior)).unwrap_err(),
                DENIED,
                "{key}"
            );
        }
    }
}
