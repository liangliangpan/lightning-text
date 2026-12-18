//! Desktop preferences live on this Mac, even for a remote Host. Only ordinary
//! desktop chats take a snapshot. Phone, role and schedule settings are explicit.
use super::*;

fn token(v: &V) -> bool {
    v.as_str()
        .is_some_and(|s| s.len() <= 256 && !s.chars().any(char::is_control))
}
fn validate(items: &V, local: bool) -> Res<()> {
    let map = items.as_object().ok_or(INVALID)?;
    if map.len() > 64 {
        return Err(LIMIT.into());
    }
    for (id, item) in map {
        if id.is_empty()
            || id.len() > 128
            || !item["hidden"].is_boolean()
            || !token(&item["model"])
            || item.as_object().is_none_or(|m| m.len() != 3)
        {
            return Err(INVALID.into());
        }
        let models = item["byModel"].as_object().ok_or(INVALID)?;
        if models.len() > 256 {
            return Err(LIMIT.into());
        }
        for (name, settings) in models {
            if name.len() > 256 || name.chars().any(char::is_control) {
                return Err(INVALID.into());
            }
            for (key, v) in settings.as_object().ok_or(INVALID)? {
                let ok = match key.as_str() {
                    "effort" => token(v),
                    "context" | "compact" if local && !name.is_empty() => {
                        if id == "codex" {
                            v.as_u64().is_some_and(|n| n > 0 && n <= i32::MAX as u64)
                        } else {
                            token(v) || key == "compact" && v.is_boolean()
                        }
                    }
                    _ => false,
                };
                if !ok {
                    return Err(INVALID.into());
                }
            }
            if id == "codex"
                && settings["context"]
                    .as_u64()
                    .zip(settings["compact"].as_u64())
                    .is_some_and(|(c, t)| t > c)
            {
                return Err(INVALID.into());
            }
        }
    }
    Ok(())
}

impl Store {
    pub fn harness_settings(&self, host: &str) -> Res<V> {
        let Some(row) = self
            .run(
                "SELECT revision,items FROM harness_settings WHERE host=?",
                [host],
            )?
            .pop()
        else {
            return Ok(json!({"revision":0,"items":{}}));
        };
        let items: V =
            serde_json::from_str(row["items"].as_str().ok_or(INVALID)?).map_err(|_| INVALID)?;
        validate(&items, host == "local")?;
        Ok(json!({"revision":row["revision"],"items":items}))
    }
    pub fn save_harness_settings(&self, host: &str, opts: &V) -> Res<V> {
        let items = &opts["items"];
        validate(items, host == "local")?;
        let data = items.to_string();
        if data.len() > 65536 {
            return Err(LIMIT.into());
        }
        let revision = opts["revision"].as_u64().ok_or(INVALID)?;
        // All requests for a profile run on one LocalSet, without yielding here.
        if self.harness_settings(host)?["revision"] != revision {
            return Err("AI_DEFAULTS_CHANGED".into());
        }
        self.run(
            "INSERT INTO harness_settings(host,revision,items) VALUES(?,?,?)
            ON CONFLICT(host) DO UPDATE SET revision=excluded.revision,items=excluded.items",
            params![host, revision + 1, data],
        )?;
        publish(json!({"type":"state","_host":host}));
        Ok(json!({"revision":revision+1,"items":items}))
    }
    pub(super) fn model_settings(&self, opts: &V, provider: &str) -> Res<Option<String>> {
        if opts["_host"] != "local" || opts["leadAgent"].is_string() {
            return Ok(None);
        }
        let Some(model) = opts["model"].as_str().filter(|m| !m.is_empty()) else {
            return Ok(None);
        };
        let prefs = self.harness_settings("local")?;
        let config = &prefs["items"][provider]["byModel"][model];
        let mut snapshot = json!({});
        for k in ["context", "compact"] {
            if !config[k].is_null() {
                snapshot[k] = config[k].clone()
            }
        }
        if snapshot == json!({}) {
            return Ok(None);
        }
        snapshot["model"] = model.into();
        Ok(Some(snapshot.to_string()))
    }
}
