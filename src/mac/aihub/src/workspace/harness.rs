//! Desktop preferences live on this Mac, even for a remote Host. Only ordinary
//! desktop chats take a snapshot. Phone, role and schedule settings are explicit.
use super::*;

fn token(v: &V) -> bool {
    v.as_str()
        .is_some_and(|s| s.len() <= 256 && !s.chars().any(char::is_control))
}
// Keep startup settings separate from negotiated ACP control values. Only
// validated, per-model values can reach a child process (including on resume).
const OVERRIDES: [&str; 6] = [
    "context",
    "compact",
    "windowTokens",
    "autoCompact",
    "compactPercent",
    "compactAt",
];

fn agy_threshold(value: &str) -> bool {
    if value.is_empty() || value.len() > 16 || !value.as_bytes()[0].is_ascii_digit() {
        return false;
    }
    let digits = |s: &str| !s.is_empty() && s.bytes().all(|b| b.is_ascii_digit());
    if let Some(ratio) = value.strip_suffix('%') {
        return digits(ratio) && matches!(ratio.parse::<u8>(), Ok(1..=100));
    }
    let (raw, places) = match value.as_bytes().last() {
        Some(b'K') => (&value[..value.len() - 1], 3),
        Some(b'M') => (&value[..value.len() - 1], 6),
        _ => (value, 0),
    };
    let (whole, fraction) = raw.split_once('.').unwrap_or((raw, ""));
    if !digits(whole) || fraction.len() > places || raw.contains('.') && !digits(fraction) {
        return false;
    }
    let Ok(n) = format!("{whole}{fraction:0<places$}").parse::<u64>() else {
        return false;
    };
    (1..=i32::MAX as u64).contains(&n)
}

fn valid_override(id: &str, key: &str, cfg: &V) -> bool {
    let v = &cfg[key];
    match key {
        "context" | "compact" if id == "codex" => {
            v.as_u64().is_some_and(|n| n > 0 && n <= i32::MAX as u64)
        }
        "context" | "compact" => token(v) || key == "compact" && v.is_boolean(),
        "windowTokens" if cfg["context"].is_null() => match id {
            "dsh" | "dsh-desktop" => v
                .as_u64()
                .is_some_and(|n| (1024..=i32::MAX as u64).contains(&n)),
            "qoder" => matches!(v.as_u64(), Some(200000 | 400000 | 1000000)),
            _ => false,
        },
        "autoCompact" => {
            matches!(id, "dsh" | "dsh-desktop") && cfg["compact"].is_null() && v.is_boolean()
        }
        "compactPercent" => {
            matches!(id, "dsh" | "dsh-desktop")
                && cfg["autoCompact"] != false
                && cfg["compact"] != false
                && matches!(v.as_u64(), Some(17..=99))
        }
        "compactAt" => id == "antigravity" && v.as_str().is_some_and(agy_threshold),
        _ => false,
    }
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
                let ok = if key == "effort" {
                    token(v)
                } else {
                    local && !name.is_empty() && valid_override(id, key, settings)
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
        for k in OVERRIDES {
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

pub(super) fn check_snapshot(id: &str, settings: &V) -> Res<()> {
    if settings.as_object().is_none_or(|m| {
        m.keys()
            .any(|k| k != "model" && !valid_override(id, k, settings))
    }) {
        return Err(INVALID.into());
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reject_conflicting_unsupported_and_malformed_startup_settings() {
        for at in ["1%", "80%", "100%", "400000", "800K", "0.5M", "0.001K"] {
            assert!(agy_threshold(at), "{at}");
        }
        for at in [
            "",
            "0",
            "0%",
            "101%",
            "-80%",
            "--help",
            "NaN",
            "1e6",
            "1.5",
            "0.0001K",
            "0.00000001M",
            "1.0%",
            "8 M",
            "2KK",
            "90000000000",
            "0.0M",
            "1K\n",
        ] {
            assert!(!agy_threshold(at), "{at}");
        }
        for (id, cfg) in [
            ("dsh", json!({"compactPercent":16})),
            ("dsh", json!({"compactPercent":100})),
            ("dsh", json!({"context":"32k","windowTokens":32000})),
            ("dsh", json!({"autoCompact":false,"compactPercent":90})),
            ("dsh", json!({"autoCompact":true,"compact":true})),
            ("qoder", json!({"windowTokens":204800})),
            ("qoder", json!({"autoCompact":false})),
            ("antigravity", json!({"windowTokens":100000})),
            ("codex", json!({"compactAt":"80%"})),
        ] {
            assert!(check_snapshot(id, &cfg).is_err(), "{cfg}");
        }
        let items =
            json!({"dsh":{"hidden":false,"model":"demo","byModel":{"demo":{"autoCompact":false}}}});
        assert!(validate(&items, true).is_ok());
        assert!(validate(&items, false).is_err());
    }
}
