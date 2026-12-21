//! On-demand local catalog. Never insert external tasks into the execution queue.
use super::*;
use std::{
    collections::BTreeMap,
    io::{Read, Write},
    os::unix::fs::OpenOptionsExt,
    process::Stdio,
};

const UNAVAILABLE: &str = "AI_SCHEDULE_SOURCE";
const MAX: usize = 200;
const SNAPSHOT: &str = "codex-schedules.json";

fn root(key: &str, fallback: &str) -> PathBuf {
    std::env::var_os(key)
        .map(PathBuf::from)
        .filter(|p| p.is_absolute())
        .unwrap_or_else(|| crate::providers::home().join(fallback))
}

fn read(path: &Path, limit: u64) -> Res<String> {
    let file = fs::OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
        .open(path)
        .map_err(|_| UNAVAILABLE)?;
    let meta = file.metadata().map_err(|_| UNAVAILABLE)?;
    if !meta.is_file() || meta.len() > limit {
        return Err(UNAVAILABLE.into());
    }
    let mut out = String::new();
    file.take(limit + 1)
        .read_to_string(&mut out)
        .map_err(|_| UNAVAILABLE)?;
    if out.len() as u64 > limit {
        return Err(UNAVAILABLE.into());
    }
    Ok(out)
}

fn entries(dir: &Path) -> Res<impl Iterator<Item = fs::DirEntry>> {
    let entries = match dir.read_dir() {
        Ok(it) => Some(it),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => None,
        Err(_) => return Err(UNAVAILABLE.into()),
    };
    Ok(entries.into_iter().flatten().flatten().take(MAX + 1))
}

fn status(s: &str) -> &'static str {
    match s.to_ascii_lowercase().as_str() {
        "active" | "enabled" => "active",
        "paused" | "disabled" => "paused",
        "completed" | "finished" | "ended" => "completed",
        _ => "unknown",
    }
}

fn codex_row(source: &str, id: &str, name: &str, state: &str, rule: &str) -> V {
    json!({"source":source,"id":id,"name":name,"status":status(state),"rule":rule,
        "target":{"type":"new-agent","config":{"provider":"codex"}}})
}

fn codex_db(dir: &Path, rows: &mut BTreeMap<String, V>) -> Res<()> {
    let db = dir.join("sqlite/codex.db");
    if db.is_file() {
        use rusqlite::{Connection, OpenFlags};
        // macOS can spell the same temporary home as /var or /private/var.
        let parent = fs::canonicalize(dir.join("sqlite")).map_err(|_| UNAVAILABLE)?;
        let conn = Connection::open_with_flags(
            parent.join("codex.db"),
            OpenFlags::SQLITE_OPEN_READ_ONLY
                | OpenFlags::SQLITE_OPEN_NO_MUTEX
                | OpenFlags::SQLITE_OPEN_NOFOLLOW,
        )
        .map_err(|_| UNAVAILABLE)?;
        conn.busy_timeout(Duration::from_millis(200))
            .map_err(|_| UNAVAILABLE)?;
        let mut stmt = conn
            .prepare("SELECT id,name,status,rrule,next_run_at,last_run_at,model FROM automations ORDER BY updated_at DESC LIMIT 200")
            .or_else(|_| conn.prepare("SELECT id,name,status,rrule,NULL,NULL,NULL FROM automations LIMIT 200"))
            .map_err(|_| UNAVAILABLE)?;
        let mut result = stmt.query([]).map_err(|_| UNAVAILABLE)?;
        while let Some(r) = result.next().map_err(|_| UNAVAILABLE)? {
            let val = |i: usize| r.get::<_, String>(i).unwrap_or_default();
            let id = val(0);
            if id.is_empty() || id.len() > 256 {
                continue;
            }
            let mut task = codex_row("codex", &id, &val(1), &val(2), &val(3));
            for (column, key) in [(4, "nextRunAt"), (5, "lastRunAt")] {
                if let Ok(ts) = r.get::<_, i64>(column) {
                    if ts > 0 {
                        task[key] = stamp(if ts < 10000000000 { ts * 1000 } else { ts })
                            .ok()
                            .into()
                    }
                }
            }
            task["model"] = val(6).into();
            rows.insert(id, task);
        }
    }
    Ok(())
}

fn local_codex(dir: &Path, issues: &mut Vec<&'static str>) -> Vec<V> {
    let mut rows = BTreeMap::new();
    let mut incomplete = codex_db(dir, &mut rows).is_err();
    // Legacy standalone Codex installations can also have file-only entries.
    // Read only top-level scalar metadata. Never return a prompt or environment.
    let files = entries(&dir.join("automations"));
    incomplete |= files.is_err();
    for entry in files.into_iter().flatten() {
        if !entry.file_type().is_ok_and(|t| t.is_dir()) {
            continue;
        }
        let file = entry.path().join("automation.toml");
        if !file.exists() {
            continue;
        }
        let Ok(text) = read(&file, 1024 * 1024) else {
            incomplete = true;
            continue;
        };
        let mut fields = BTreeMap::new();
        let mut multiline = None;
        for line in text.lines().map(str::trim) {
            if let Some(end) = multiline {
                if line.contains(end) {
                    multiline = None
                }
                continue;
            }
            if line.starts_with('[') {
                break;
            }
            let Some((key, value)) = line.split_once('=') else {
                continue;
            };
            let value = value.trim();
            if let Some(quote) = ["\"\"\"", "'''"].into_iter().find(|q| value.starts_with(q)) {
                if !value[3..].contains(quote) {
                    multiline = Some(quote)
                }
                continue;
            }
            let key = key.trim();
            if !matches!(key, "id" | "name" | "rrule" | "model" | "status") {
                continue;
            }
            if let Some(s) = serde_json::from_str::<String>(value).ok().or_else(|| {
                value
                    .strip_prefix('\'')?
                    .strip_suffix('\'')
                    .map(str::to_owned)
            }) {
                fields.insert(key, s);
            }
        }
        let get = |k: &str| fields.get(k).map(String::as_str).unwrap_or("");
        let id = get("id");
        if id.is_empty() || id.len() > 256 || rows.contains_key(id) || get("name").is_empty() {
            continue;
        }
        let mut task = codex_row("codex", id, get("name"), get("status"), get("rrule"));
        task["model"] = get("model").into();
        rows.insert(id.to_owned(), task);
    }
    if incomplete || rows.len() > MAX {
        issues.push("codex");
    }
    rows.into_values().take(MAX).collect()
}

fn account_rows(input: &V) -> Res<Vec<V>> {
    let list = input.as_array().filter(|a| a.len() <= MAX).ok_or(INVALID)?;
    let mut rows = Vec::new();
    for (i, t) in list.iter().enumerate() {
        only(t, &["name", "status", "rule", "lastRunAt", "nextRunAt"])?;
        let name = string(t, "name", None, 512)?;
        let rule = string(t, "rule", None, 512)?;
        let state = status(field(t, "status"));
        if name.trim().is_empty() || state == "unknown" || rule.trim().is_empty() {
            return Err(INVALID.into());
        }
        let mut row = codex_row("account", &i.to_string(), &name, state, &rule);
        for key in ["lastRunAt", "nextRunAt"] {
            if !t[key].is_null() {
                row[key] = stamp(parse(&t[key])?)?.into()
            }
        }
        rows.push(row);
    }
    Ok(rows)
}

fn snapshot(profile: &Path, input: &V) -> Res<V> {
    let text = input["text"]
        .as_str()
        .filter(|s| s.len() <= 256 * 1024)
        .ok_or(INVALID)?;
    let data: V = serde_json::from_str(text).map_err(|_| INVALID)?;
    account_rows(&data)?;
    let bytes = serde_json::to_vec(&json!({"savedAt":stamp(millis())?,"tasks":data}))
        .map_err(|_| INVALID)?;
    let temp = profile.join(format!(".snapshot-{}", new_id()));
    let mut file = fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(&temp)
        .map_err(|_| STORAGE)?;
    if file
        .write_all(&bytes)
        .and_then(|_| file.sync_all())
        .and_then(|_| fs::rename(&temp, profile.join(SNAPSHOT)))
        .is_err()
    {
        let _ = fs::remove_file(temp);
        return Err(STORAGE.into());
    }
    Ok(json!({}))
}

fn paseo_cli() -> Option<PathBuf> {
    let home = crate::providers::home();
    [
        home.join(".local/bin/paseo"),
        home.join("Applications/Paseo.app/Contents/Resources/bin/paseo"),
        PathBuf::from("/Applications/Paseo.app/Contents/Resources/bin/paseo"),
        PathBuf::from("/opt/homebrew/bin/paseo"),
        PathBuf::from("/usr/local/bin/paseo"),
    ]
    .into_iter()
    .find(|p| p.is_file())
}

fn paseo_task(dir: &Path, id: &str, detail: bool) -> Res<V> {
    if id.is_empty()
        || id.len() > 128
        || id.starts_with('-')
        || !id
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b"-_".contains(&b))
    {
        return Err(INVALID.into());
    }
    let path = dir.join("schedules").join(format!("{id}.json"));
    let data: V = serde_json::from_str(&read(&path, 4 << 20)?).map_err(|_| UNAVAILABLE)?;
    let config = &data["target"]["config"];
    if data["id"] != id
        || !data["prompt"].is_string()
        || (!data["name"].is_string() && !data["name"].is_null())
        || (data["target"]["type"] == "new-agent"
            && (!config["provider"].is_string()
                || !config["cwd"].is_null() && !config["cwd"].is_string()))
        || !data["updatedAt"].is_string()
        || !matches!(field(&data["cadence"], "type"), "every" | "cron")
        || !matches!(field(&data["target"], "type"), "new-agent" | "agent")
    {
        return Err(UNAVAILABLE.into());
    }
    let mut task = json!({"source":"paseo","status":status(field(&data,"status"))});
    for key in [
        "id",
        "name",
        "cadence",
        "updatedAt",
        "nextRunAt",
        "lastRunAt",
        "expiresAt",
        "maxRuns",
    ] {
        task[key] = data[key].clone();
    }
    let target = &data["target"];
    task["target"] = json!({"type":target["type"],"agentId":target["agentId"]});
    if target["type"] == "new-agent" {
        let mut cfg = json!({});
        for key in [
            "provider",
            "model",
            "modeId",
            "thinkingOptionId",
            "cwd",
            "archiveOnFinish",
            "isolation",
        ] {
            cfg[key] = target["config"][key].clone();
        }
        task["target"]["config"] = cfg;
    }
    if field(&task, "name").is_empty() {
        task["name"] = field(&data, "prompt")
            .trim()
            .lines()
            .next()
            .unwrap_or("")
            .chars()
            .take(80)
            .collect::<String>()
            .into();
    }
    if detail {
        task["prompt"] = data["prompt"].clone();
        task["name"] = data["name"].clone();
        let mut runs = Vec::new();
        if let Some(items) = data["runs"].as_array() {
            let mut sorted: Vec<_> = items.iter().collect();
            sorted.sort_unstable_by_key(|r| std::cmp::Reverse(field(r, "startedAt")));
            for r in sorted.into_iter().take(5) {
                runs.push(json!({"status":r["status"],"startedAt":r["startedAt"],
                    "error":field(r,"error").chars().take(1024).collect::<String>(),
                    "output":field(r,"output").chars().take(16384).collect::<String>()}));
            }
        }
        task["runs"] = runs.into();
        task["readOnly"] = (paseo_cli().is_none() || task["status"] == "unknown").into();
    }
    Ok(task)
}

fn catalog(profile: &Path) -> V {
    let mut issues = Vec::new();
    let mut rows = local_codex(&root("CODEX_HOME", ".codex"), &mut issues);
    let mut saved = V::Null;
    let file = profile.join(SNAPSHOT);
    if file.exists() {
        let snapshot = read(&file, 512 << 10).and_then(|s| {
            let data: V = serde_json::from_str(&s).map_err(|_| INVALID)?;
            parse(&data["savedAt"])?;
            saved = data["savedAt"].clone();
            account_rows(&data["tasks"])
        });
        match snapshot {
            Ok(tasks) => rows.extend(tasks),
            Err(_) => issues.push("account"),
        }
    }
    let dir = root("PASEO_HOME", ".paseo");
    match entries(&dir.join("schedules")) {
        Ok(items) => {
            for (i, e) in items.enumerate() {
                if i >= MAX {
                    issues.push("paseo");
                    break;
                }
                let name = e.file_name();
                let Some(id) = name.to_str().and_then(|n| n.strip_suffix(".json")) else {
                    continue;
                };
                match paseo_task(&dir, id, false) {
                    Ok(task) => rows.push(task),
                    Err(_) if !issues.contains(&"paseo") => issues.push("paseo"),
                    _ => (),
                }
            }
        }
        Err(_) => issues.push("paseo"),
    }
    json!({"schedules":rows,"savedAt":saved,"issues":issues})
}

// Keep mutations on the daemon's public CLI. No shell interpolation, inherited
// host selection, background scheduler, or writes to another app's files.
fn command(o: &V) -> Res<Vec<String>> {
    let op = field(o, "op");
    if !matches!(op, "update" | "pause" | "resume" | "delete") {
        return Err(INVALID.into());
    }
    let mut args = vec![
        "schedule".to_owned(),
        op.to_owned(),
        field(o, "scheduleId").to_owned(),
        "--json".to_owned(),
    ];
    if op == "update" {
        only(
            o,
            &[
                "op",
                "source",
                "scheduleId",
                "expectedUpdatedAt",
                "_host",
                "name",
                "prompt",
                "cadence",
                "maxRuns",
            ],
        )?;
        if o.get("name").is_some() {
            args.push(format!("--name={}", string(o, "name", Some(""), 512)?))
        }
        if o.get("prompt").is_some() {
            let prompt = content(o, "prompt")?;
            if prompt.len() > 65536 || prompt.trim().is_empty() {
                return Err(INVALID.into());
            }
            args.push(format!("--prompt={prompt}"))
        }
        if let Some(c) = o.get("cadence") {
            cadence::next(c, millis())?;
            if c["type"] == "cron" {
                args.push(format!("--cron={}", field(c, "expression")));
                args.push(format!("--timezone={}", field(c, "timezone")));
            } else {
                let ms = c["everyMs"]
                    .as_u64()
                    .filter(|n| n % 60000 == 0)
                    .ok_or(INVALID)?;
                args.push(format!("--every={}m", ms / 60000))
            }
        }
        if let Some(max) = o.get("maxRuns") {
            args.push(if max.is_null() {
                "--no-max-runs".into()
            } else {
                format!(
                    "--max-runs={}",
                    max.as_u64().filter(|n| *n > 0).ok_or(INVALID)?
                )
            });
        }
        if args.len() == 4 {
            return Err(INVALID.into());
        }
    }
    Ok(args)
}

async fn run_cli(path: PathBuf, dir: PathBuf, args: Vec<String>) -> Res<V> {
    let mut cmd = tokio::process::Command::new(path);
    cmd.env_clear()
        .env("HOME", crate::providers::home())
        .env("PATH", "/usr/bin:/bin:/usr/local/bin:/opt/homebrew/bin")
        .arg("--home")
        .arg(dir)
        .args(args)
        .current_dir(crate::providers::home())
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .kill_on_drop(true);
    match tokio::time::timeout(Duration::from_secs(8), cmd.status()).await {
        Ok(Ok(s)) if s.success() => Ok(json!({})),
        _ => Err(UNAVAILABLE.into()),
    }
}

pub(crate) async fn request(profile: String, o: V) -> Res<V> {
    static WRITER: tokio::sync::Mutex<()> = tokio::sync::Mutex::const_new(());
    let op = field(&o, "op");
    let _lock = if matches!(op, "list" | "inspect") {
        None
    } else {
        Some(WRITER.try_lock().map_err(|_| BUSY)?)
    };
    if op == "list" || op == "snapshot" {
        return tokio::task::spawn_blocking(move || {
            let dir = Path::new(&profile);
            if o["op"] == "list" {
                Ok(catalog(dir))
            } else {
                snapshot(dir, &o)
            }
        })
        .await
        .map_err(|_| UNAVAILABLE)?;
    }
    if o["source"] != "paseo" {
        return Err(DENIED.into());
    }
    let dir = root("PASEO_HOME", ".paseo");
    let path = dir.clone();
    let id = string(&o, "scheduleId", None, 128)?;
    let task = tokio::task::spawn_blocking(move || paseo_task(&path, &id, true))
        .await
        .map_err(|_| UNAVAILABLE)??;
    if op == "inspect" {
        return Ok(json!({"schedule":task}));
    }
    if o["expectedUpdatedAt"] != task["updatedAt"] {
        return Err(STALE.into());
    }
    if task["readOnly"] == true {
        return Err(DENIED.into());
    }
    run_cli(paseo_cli().ok_or(UNAVAILABLE)?, dir, command(&o)?).await
}

#[cfg(test)]
mod tests {
    use super::*;
    struct Fixture(PathBuf);
    impl Fixture {
        fn new() -> Self {
            let p = std::env::temp_dir().join(new_id());
            DirBuilder::new().mode(0o700).create(&p).unwrap();
            Self(p)
        }
        fn path(&self) -> &Path {
            &self.0
        }
    }
    impl Drop for Fixture {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }

    #[test]
    fn codex_merges_by_id_ignores_prompt_and_skips_links() {
        let tmp = Fixture::new();
        let base = tmp.path();
        fs::create_dir(base.join("sqlite")).unwrap();
        let conn = rusqlite::Connection::open(base.join("sqlite/codex.db")).unwrap();
        conn.execute_batch("CREATE TABLE automations(id,name,status,rrule,next_run_at,last_run_at,model,updated_at,prompt);
            INSERT INTO automations VALUES('one','Weekly','ACTIVE','FREQ=WEEKLY',1700000000000,1690000000000,'test',42,'PRIVATE');").unwrap();
        for id in ["one", "two"] {
            let folder = base.join("automations").join(id);
            fs::create_dir_all(&folder).unwrap();
            fs::write(folder.join("automation.toml"),format!("id = \"{id}\"\nname = \"本地\"\nprompt = \"\"\"PRIVATE\nname = \"PRIVATE\"\n\"\"\"\nstatus = \"PAUSED\"\nrrule = \"FREQ=DAILY\"")).unwrap();
        }
        let mut issues = Vec::new();
        let rows = local_codex(base, &mut issues);
        assert!(issues.is_empty());
        assert_eq!(rows.len(), 2);
        assert_eq!(rows[0]["name"], "Weekly");
        assert_eq!(rows[0]["nextRunAt"], "2023-11-14T22:13:20Z");
        assert_eq!(rows[1]["status"], "paused");
        assert!(!json!(rows).to_string().contains("PRIVATE"));
        assert_eq!(
            conn.query_row("SELECT count(*) FROM automations", [], |r| r
                .get::<_, i64>(0))
                .unwrap(),
            1
        );
    }

    #[test]
    fn bad_db_or_file_does_not_hide_other_automations() {
        let tmp = Fixture::new();
        let base = tmp.path();
        for folder in ["sqlite", "automations/good", "automations/broken"] {
            fs::create_dir_all(base.join(folder)).unwrap();
        }
        fs::write(base.join("sqlite/codex.db"), "bad db").unwrap();
        fs::write(
            base.join("automations/good/automation.toml"),
            "id='a'\nname='Weekly'",
        )
        .unwrap();
        fs::write(base.join("automations/broken/automation.toml"), [255]).unwrap();
        let mut issues = Vec::new();
        let rows = local_codex(base, &mut issues);
        assert_eq!(rows[0]["name"], "Weekly");
        assert_eq!(issues, ["codex"]);
    }

    #[test]
    fn snapshots_are_bounded_and_never_overwrite_valid_data_on_errors() {
        use std::os::unix::fs::PermissionsExt;
        let tmp = Fixture::new();
        let file = tmp.path().join(SNAPSHOT);
        let good = json!([{"name":"Weekly","status":"active","rule":"Weekly","nextRunAt":"2026-01-01T09:00:00+08:00"}]);
        let save = |data: V| snapshot(tmp.path(), &json!({"text":data.to_string()}));
        save(good.clone()).unwrap();
        assert_eq!(file.metadata().unwrap().permissions().mode() & 0o777, 0o600);
        let original = fs::read(&file).unwrap();
        for key in ["prompt", "accessToken", "nextRunAt", "status"] {
            let mut bad = good.clone();
            bad[0][key] = "invalid".into();
            assert!(save(bad).is_err());
            assert_eq!(fs::read(&file).unwrap(), original);
        }
        save(json!([])).unwrap();
        assert!(account_rows(&json!([])).unwrap().is_empty());
    }

    #[test]
    fn paseo_catalog_never_executes_or_passes_through_arbitrary_options() {
        let tmp = Fixture::new();
        let folder = tmp.path().join("schedules");
        fs::create_dir(&folder).unwrap();
        let task = json!({"id":"a","name":"Test","updatedAt":"1","status":"active","prompt":"PRIVATE",
            "cadence":{"type":"cron","expression":"0 9 * * *"},
            "target":{"type":"new-agent","config":{"provider":"codex","systemPrompt":"SECRET"}},
            "runs":[{"output":"history","status":"succeeded"}]});
        let file = folder.join("a.json");
        fs::write(&file, task.to_string()).unwrap();
        let list = paseo_task(tmp.path(), "a", false).unwrap().to_string();
        assert!(!list.contains("PRIVATE") && !list.contains("SECRET") && !list.contains("history"));
        let details = paseo_task(tmp.path(), "a", true).unwrap();
        assert_eq!(details["runs"][0]["output"], "history");
        assert_eq!(details["prompt"], "PRIVATE");
        assert!(paseo_task(tmp.path(), "../a", true).is_err());
        std::os::unix::fs::symlink(&file, folder.join("link.json")).unwrap();
        assert!(paseo_task(tmp.path(), "link", true).is_err());
        assert!(command(&json!({"op":"run-once"})).is_err());
        assert!(command(&json!({"op":"update","newAgentConfig":{}})).is_err());
        assert_eq!(
            command(&json!({"op":"update","scheduleId":"a","name":"--host=x"}))
                .unwrap()
                .last()
                .unwrap(),
            "--name=--host=x"
        );
    }
}
