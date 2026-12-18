//! Paseo sends a complete profile list. Keep one registry and keep mobile
//! identifiers separate from the internal UUIDs used for delegation grants.
use super::*;
use std::collections::HashMap;

fn external_id(agent: &V) -> &str {
    agent["profileKey"]
        .as_str()
        .unwrap_or_else(|| agent["id"].as_str().unwrap_or(""))
}

fn profile(agent: &V) -> V {
    let mut out = agent["profileExtras"]
        .as_str()
        .and_then(|s| serde_json::from_str::<V>(s).ok())
        .filter(V::is_object)
        .unwrap_or_else(|| json!({}));
    out["id"] = json!(external_id(agent));
    for (from, to) in [
        ("name", "name"),
        ("provider", "provider"),
        ("model", "model"),
        ("effort", "thinkingOptionId"),
        ("profileMode", "modeId"),
        ("description", "notes"),
        ("prompt", "systemPrompt"),
    ] {
        if agent[from].as_str().is_some_and(|s| !s.is_empty()) {
            out[to] = agent[from].clone();
        }
    }
    out
}

impl Workspace {
    pub(super) fn remove_agent(&self, id: &str) -> Res<()> {
        self.store.run("DELETE FROM agents WHERE id=?", [id])?;
        self.store.run(
            "UPDATE sessions SET team=trim(replace(',' || team || ',', ',' || ? || ',', ','), ',')
             WHERE team!=''",
            [id],
        )?;
        Ok(())
    }

    pub(crate) fn profiles(&self) -> Res<Vec<V>> {
        Ok(self
            .agent_list()?
            .iter()
            .filter(|a| a["enabled"] == true)
            .map(profile)
            .collect())
    }

    pub(crate) fn replace_profiles(&mut self, profiles: &[V]) -> Res<()> {
        if profiles.len() > 64 {
            return Err(LIMIT.into());
        }
        let rows = self.agent_list()?;
        let existing: HashMap<_, _> = rows.iter().map(|a| (external_id(a), a)).collect();
        let mut keys = HashSet::new();
        let mut changes = Vec::new();
        let mut revoke = HashSet::new();
        for p in profiles {
            let key = label(p, "id")?;
            if key.len() > 256 || key != p["id"] || !keys.insert(key.clone()) {
                return Err(INVALID.into());
            }
            let old = existing.get(key.as_str()).copied();
            if let Some(row) = old {
                if row["enabled"] != true {
                    return Err(DENIED.into());
                }
                if profile(row) == *p {
                    continue;
                }
            }
            let mut extra = json!({});
            for field in ["color", "icon", "featureValues", "options"] {
                if let Some(value) = p.get(field) {
                    if matches!(field, "color" | "icon") && !value.is_string()
                        || matches!(field, "featureValues" | "options") && !value.is_object()
                    {
                        return Err(INVALID.into());
                    }
                    extra[field] = value.clone();
                }
            }
            let extra = extra.to_string();
            if extra.len() > 4096 {
                return Err(LIMIT.into());
            }
            let id = old.and_then(|a| a["id"].as_str()).unwrap_or_default();
            let agent = json!({
                "name":p["name"],"enabled":true,"provider":p["provider"],
                "model":string(p,"model",Some(""),256)?,
                "effort":string(p,"thinkingOptionId",Some(""),256)?,
                "profileMode":string(p,"modeId",Some(""),256)?,
                "description":p.get("notes").cloned().unwrap_or(json!("")),
                "prompt":p.get("systemPrompt").cloned().unwrap_or(json!("")),
                // A chat's mode can never widen an existing subagent's permissions.
                "access":old.and_then(|a|a["access"].as_str()).unwrap_or("read-only")
            });
            if !id.is_empty() {
                revoke.insert(id.to_owned());
            }
            changes.push((key, id, agent, extra));
        }
        self.store.transaction(|| {
            for row in &rows {
                if row["enabled"] == true && !keys.contains(external_id(row)) {
                    let id = row["id"].as_str().ok_or(INVALID)?;
                    self.remove_agent(id)?;
                    revoke.insert(id.to_owned());
                }
            }
            // Allow two renamed agents to exchange names in a single patch.
            for (_, id, _, _) in &changes {
                if !id.is_empty() {
                    self.store
                        .run("UPDATE agents SET name=':'||id WHERE id=?", [id])?;
                }
            }
            for (key, id, agent, extra) in &changes {
                let internal = self.save_agent(id, agent)?;
                self.store.run(
                    "UPDATE agents SET profileKey=?,profileExtras=? WHERE id=?",
                    params![key, extra, internal],
                )?;
            }
            Ok(())
        })?;
        if !changes.is_empty() || !revoke.is_empty() {
            for turn in self.turns.values_mut() {
                turn.authorized.retain(|id| !revoke.contains(id));
            }
            publish(json!({"type":"agents"}));
            self.changed();
        }
        Ok(())
    }

    pub(crate) fn chat_role(&self, o: &V, provider: &str) -> Res<V> {
        if let Some(id) = o.get("leadAgent") {
            return self
                .agent_list()?
                .into_iter()
                .find(|a| a["id"] == *id && enabled(a) && a["provider"] == provider)
                .ok_or_else(|| UNAVAILABLE.into());
        }
        // The official mobile create RPC carries resolved values, not a
        // profile ID. Never assign a role based on the model alone.
        if o.get("systemPrompt").is_none() {
            return Ok(V::Null);
        }
        let prompt = content(o, "systemPrompt")?;
        if prompt.len() > 32768 {
            return Err(LIMIT.into());
        }
        if prompt.is_empty() {
            return Ok(V::Null);
        }
        let roles = self.agent_list()?;
        let mut matches = roles
            .iter()
            .filter(|a| enabled(a) && a["provider"] == provider && a["prompt"] == prompt);
        let first = matches.next();
        let name = first
            .filter(|_| matches.next().is_none())
            .map(|a| &a["name"]);
        Ok(json!({"name":name.unwrap_or(&V::Null),"prompt":prompt}))
    }
}
