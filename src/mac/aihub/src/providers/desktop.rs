//! DSH Desktop contributes model metadata only. Do not import account,
//! permission, plugin, command or other user configuration into ACP.
use super::*;
use std::{
    fs::{File, OpenOptions},
    io::{Read, Write},
    os::unix::fs::{MetadataExt, OpenOptionsExt},
};
use tokio_tungstenite::tungstenite::http::Uri;

pub(super) struct Desktop {
    routes: V,
    models: Vec<String>,
    efforts: V,
    labels: V,
    pub(super) preferred: Option<String>,
    pub(super) reasoning: Option<String>,
}
// Dataelem's packaged product uses Electron userData/harness, independent
// of the upstream CLI. Discovery and the actual process must agree on it.
pub(super) fn profile_home(h: Harness) -> PathBuf {
    if h == DshDesktop {
        return home().join("Library/Application Support/dsh-desktop/harness");
    }
    std::env::var("DSH_HOME")
        .ok()
        .filter(|v| v.starts_with('/'))
        .map(PathBuf::from)
        .unwrap_or_else(|| home().join(".dsh"))
}
fn read_profile(root: &Path, name: &str) -> Option<String> {
    let base = root.join(format!("profiles/{name}/cordis.patch.yml"));
    let mut file = read_file(&base).ok()?;
    let meta = file.metadata().ok()?;
    if !meta.is_file() || !(1..=524288).contains(&meta.len()) {
        return None;
    }
    let mut buf = vec![0; meta.len() as usize];
    file.read_exact(&mut buf).ok()?;
    String::from_utf8(buf).ok()
}
fn read_file(path: &Path) -> std::io::Result<File> {
    OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_NONBLOCK | libc::O_NOFOLLOW)
        .open(path)
}
fn valid_endpoint(raw: &str) -> bool {
    // Uri discards fragments. Check the source as well, since the overlay
    // contains the original endpoint and must never forward credentials.
    if raw.contains(['?', '#', '\\']) {
        return false;
    }
    let Ok(uri) = raw.parse::<Uri>() else {
        return false;
    };
    let Some(authority) = uri.authority() else {
        return false;
    };
    if !matches!(uri.scheme_str(), Some("http" | "https"))
        || authority.as_str().contains(['@', '%'])
    {
        return false;
    }
    let host = authority.host();
    if host.starts_with('[') && host.ends_with(']') {
        if host[1..host.len() - 1]
            .parse::<std::net::Ipv6Addr>()
            .is_err()
        {
            return false;
        }
    } else if !host.bytes().any(|b| b.is_ascii_alphanumeric())
        || !host
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'.' | b'_'))
    {
        return false;
    }
    // Uri accepts an authority even if a trailing port is malformed.
    match authority.as_str().strip_prefix(host) {
        Some("") => true,
        Some(rest) => rest
            .strip_prefix(':')
            .is_some_and(|v| v.bytes().all(|b| b.is_ascii_digit()) && v.parse::<u16>().is_ok()),
        None => false,
    }
}
fn valid_route(route: &V) -> bool {
    let name = s(&route["apiKeyEnv"]);
    !name.is_empty()
        && name.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'_')
        && route["api"].is_string()
        && valid_endpoint(s(&route["baseURL"]))
        && !arr(&route["models"]).is_empty()
}

impl Desktop {
    pub(super) fn load(h: Harness) -> Option<Self> {
        let root = profile_home(h);
        let text = read_profile(&root, "desktop")?;
        let acp = read_profile(&root, "acp").unwrap_or_default();
        let (mut routes, defaults) = Self::parse(&text);
        let (excluded, _) = Self::parse(&acp);
        let mut result = Self {
            models: Vec::new(),
            routes: V::Null,
            labels: json!({}),
            efforts: json!({}),
            preferred: None,
            reasoning: None,
        };
        routes
            .as_object_mut()?
            .retain(|name, _| excluded.get(name).is_none());
        for (name, route) in routes.as_object()? {
            for model in arr(&route["models"]) {
                let id = s(&model["id"]);
                if id.is_empty() {
                    continue;
                }
                let token = json!([name, id]).to_string();
                result.models.push(token.clone());
                result.labels[&token] = json!(format!(
                    "{} · {}",
                    route["displayName"].as_str().unwrap_or(name),
                    model["name"].as_str().unwrap_or(id)
                ));
                if let Some(levels) = model["reasoningEfforts"].as_object() {
                    result.efforts[&token] = json!(levels.keys().collect::<Vec<_>>());
                }
                if !acp.contains("agent-default-model")
                    && s(&defaults["provider"]) == name
                    && s(&defaults["model"]) == id
                {
                    let level = s(&defaults["reasoningEffort"]);
                    if arr(&result.efforts[&token]).iter().any(|e| e == level) {
                        result.reasoning = Some(level.into());
                    }
                    result.preferred = Some(token);
                }
            }
        }
        result.routes = routes;
        (!result.models.is_empty()).then_some(result)
    }

    fn parse(text: &str) -> (V, V) {
        let (mut routes, mut defaults) = (json!({}), json!({}));
        let (mut section, mut name, mut field) = ("", "", "");
        let mut route = json!({});
        let mut model = V::Null;
        let finish_model = |route: &mut V, model: &mut V| {
            if !model.is_null() {
                if !route["models"].is_array() {
                    route["models"] = json!([])
                }
                if let Some(arr) = route["models"].as_array_mut() {
                    arr.push(model.take())
                }
            }
        };
        for raw in text.lines().chain(["- end:"]) {
            let line = raw.trim_start_matches(' ');
            if line.is_empty() || line.starts_with('#') {
                continue;
            }
            let indent = raw.len() - line.len();
            let (key, v) = line.split_once(':').unwrap_or((line, ""));
            let val = v.trim().trim_matches(['\'', '"']);
            if indent == 0 || section == "llm-pi-ai" && indent == 6 {
                finish_model(&mut route, &mut model);
                if !name.is_empty() && valid_route(&route) {
                    routes[name] = route
                }
                route = json!({});
                name = "";
                if indent == 0 {
                    section = if key == "- id" { val } else { "" };
                } else {
                    name = key.trim_matches(['\'', '"'])
                }
                continue;
            }
            if section == "agent-default-model"
                && indent == 4
                && matches!(key, "provider" | "model" | "reasoningEffort")
            {
                defaults[key] = json!(val);
            }
            if section != "llm-pi-ai" {
                continue;
            }
            match indent {
                8 if matches!(key, "api" | "displayName" | "baseURL" | "apiKeyEnv") => {
                    route[key] = json!(val)
                }
                10 if key == "- id" => {
                    finish_model(&mut route, &mut model);
                    model = json!({"id":val});
                    field = "";
                }
                12 if !model.is_null() => {
                    field = key;
                    if key == "name" {
                        model[key] = json!(val);
                    }
                    if matches!(key, "contextWindow" | "maxTokens") {
                        if let Ok(n) = val.parse::<i64>() {
                            model[key] = json!(n)
                        }
                    }
                }
                14 if !model.is_null() && field == "input" && key.starts_with("- ") => {
                    if !model[field].is_array() {
                        model[field] = json!([])
                    }
                    if let Some(a) = model[field].as_array_mut() {
                        a.push(json!(&key[2..]))
                    }
                }
                14 if !model.is_null() && field == "reasoningEfforts" => {
                    model[field][key] = json!(val)
                }
                _ => {}
            }
        }
        (routes, defaults)
    }
    pub(super) fn include(&self, info: &mut V) {
        let mut models = arr(&info["models"]).to_vec();
        for model in &self.models {
            if !models.iter().any(|m| m == model) {
                models.push(json!(model))
            }
        }
        info["models"] = V::Array(models);
        if let Some(labels) = self.labels.as_object() {
            if !info["modelLabels"].is_object() {
                info["modelLabels"] = json!({});
            }
            for (k, v) in labels {
                info["modelLabels"][k] = v.clone()
            }
        }
        info["modelEfforts"] = self.efforts.clone();
        if let Some(record) = info.as_object_mut() {
            record.remove("preferredModel");
            record.remove("preferredEffort");
            if let Some(m) = &self.preferred {
                record.insert("preferredModel".into(), json!(m));
            }
            if let Some(m) = &self.reasoning {
                record.insert("preferredEffort".into(), json!(m));
            }
        }
    }
}

pub(crate) fn model_key(model: &str) -> Option<[String; 2]> {
    let key: [String; 2] = serde_json::from_str(model).ok()?;
    key.iter()
        .all(|s| !s.is_empty() && !s.chars().any(char::is_control))
        .then_some(key)
}

pub(super) fn supports_window(desktop: Option<&Desktop>, model: &str) -> bool {
    desktop.is_some_and(|d| d.models.iter().any(|m| m == model))
        || model_key(model).is_some_and(|[provider, _]| {
            matches!(provider.as_str(), "deepseek-account" | "deepseek-official")
        })
}

fn layers(desktop: Option<&Desktop>, cfg: &V) -> Res<Vec<V>> {
    let mut layers = Vec::new();
    let mut routes = desktop.map_or(V::Null, |d| d.routes.clone());
    let mut compact = json!({});
    if let Some(auto) = cfg["autoCompact"].as_bool() {
        compact["auto"] = json!(auto);
    }
    if let Some(percent) = cfg["compactPercent"].as_u64() {
        compact["thresholdRatio"] = json!(percent as f64 / 100.);
    }
    if let Some(window) = cfg["windowTokens"].as_u64() {
        let [provider, id] = model_key(s(&cfg["model"])).ok_or(INVALID)?;
        // DSH reserves both output and compaction space before accepting input.
        // Only cap these when necessary for an explicitly reduced window.
        let mut adjust = |model: &mut V, fallback: u64| {
            model["contextWindow"] = json!(window);
            let output = model["maxTokens"].as_u64().unwrap_or(fallback);
            // The trigger is min(ratio * window, window - output - headroom).
            // Leave room for the requested trigger, otherwise preserve at
            // least half the window for input. Never raise a model output cap.
            let budget = window * (100 - cfg["compactPercent"].as_u64().unwrap_or(50)) / 100;
            if output.saturating_add(65536) > budget {
                let headroom = (budget / 3).min(65536);
                if output > budget - headroom {
                    model["maxTokens"] = json!(budget - headroom);
                }
                if headroom < 65536 {
                    compact["headroomTokens"] = json!(headroom);
                }
            }
        };
        match provider.as_str() {
            "deepseek-account" => {
                let mut model = json!({});
                adjust(&mut model, 256000);
                layers.push(json!({"id":"llm-deepseek-account","name":"@deepseek-ai/dsh-llm-deepseek-account",
                    "config":{"modelOverrides":{id:model}}}));
            }
            "deepseek-official" => {
                // The API-key adapter only accepts a models array. Keep this
                // catalog private to the chat process, retaining Flash vision.
                let mut model = if id == "deepseek-flash" {
                    json!({"id":id,"name":"DeepSeek-V4.1-Flash","inputModalities":["text","image"],
                        "systemPromptUpdate":"in-history","toolUpdate":"addition-only"})
                } else {
                    json!({"id":id})
                };
                adjust(&mut model, 256000);
                layers.push(
                    json!({"id":"llm-deepseek","name":"@deepseek-ai/dsh-llm-deepseek-api-key",
                    "config":{"models":[model]}}),
                );
            }
            _ => {
                let model = routes
                    .get_mut(&provider)
                    .and_then(|r| r.get_mut("models"))
                    .and_then(V::as_array_mut)
                    .and_then(|a| a.iter_mut().find(|m| m["id"] == id))
                    .ok_or("Refresh DeepSeek models or clear the context window for this model.")?;
                adjust(model, 128000);
            }
        }
    }
    if routes.is_object() {
        layers.push(json!({"id":"llm-pi-ai","name":"@deepseek-ai/dsh-llm-pi-ai","config":{"providers":routes}}));
    }
    if compact.as_object().is_some_and(|m| !m.is_empty()) {
        layers.push(json!({"id":"compaction-basic","name":"@deepseek-ai/dsh-compaction-basic","config":compact}));
    }
    Ok(layers)
}

pub(super) fn overlay(
    desktop: Option<&Desktop>,
    cfg: &V,
    events: Option<&Path>,
) -> Res<Option<Overlay>> {
    let mut patch = layers(desktop, cfg)?;
    if let Some(path) = events {
        patch.push(json!({"insert":[{"id":"lightningtext-acp-events","name":path}]}));
    }
    if patch.is_empty() {
        return Ok(None);
    }
    let path = std::env::temp_dir().join(format!("lt-dsh-{}.yml", uuid()));
    let mut file = OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(&path)
        .map_err(|_| UNAVAILABLE)?;
    let overlay = Overlay(path);
    file.write_all(V::Array(patch).to_string().as_bytes())
        .map_err(|_| UNAVAILABLE)?;
    Ok(Some(overlay))
}

pub(super) struct Overlay(pub PathBuf);
impl Drop for Overlay {
    fn drop(&mut self) {
        let _ = std::fs::remove_file(&self.0);
    }
}

type Revision = (u64, u64, u64, i64, i64);
thread_local! {
    static ARCHIVES: RefCell<HashMap<PathBuf,(Revision,bool)>> = RefCell::default();
    static INSTALLED: RefCell<Option<Vec<PathBuf>>> = const { RefCell::new(None) };
}

pub(super) fn invalidate() {
    ARCHIVES.with_borrow_mut(HashMap::clear);
    INSTALLED.with_borrow_mut(|paths| *paths = None);
}

// Use Launch Services only as a fallback for renamed or nested installations.
// A registered download, mounted installer or Trash copy is not an installation.
fn registered_paths() -> Vec<PathBuf> {
    use core_foundation::{
        array::{CFArray, CFArrayRef},
        base::TCFType,
        error::CFErrorRef,
        string::{CFString, CFStringRef},
        url::CFURL,
    };
    #[link(name = "CoreServices", kind = "framework")]
    extern "C" {
        fn LSCopyApplicationURLsForBundleIdentifier(
            id: CFStringRef,
            error: *mut CFErrorRef,
        ) -> CFArrayRef;
    }
    let id = CFString::new("io.dsh.desktop");
    // SAFETY: Launch Services returns a retained array of CFURL objects or NULL.
    let urls = unsafe {
        let a = LSCopyApplicationURLsForBundleIdentifier(
            id.as_concrete_TypeRef(),
            std::ptr::null_mut(),
        );
        if a.is_null() {
            return Vec::new();
        }
        CFArray::<CFURL>::wrap_under_create_rule(a)
    };
    let user = home().join("Applications");
    urls.iter()
        .filter_map(|url| url.to_path()?.canonicalize().ok())
        .filter(|path| {
            path.extension().is_some_and(|s| s == "app")
                && (path.starts_with(&user) || path.starts_with("/Applications"))
                && !path.ends_with("DeepSeek Harness.app")
                && path != &user.join("DSH Desktop.app")
                && path != Path::new("/Applications/DSH Desktop.app")
        })
        .collect()
}

pub(super) fn registered_install<T>(mut locate: impl FnMut(&Path) -> Option<T>) -> Option<T> {
    INSTALLED.with_borrow_mut(|cache| {
        cache
            .get_or_insert_with(registered_paths)
            .iter()
            .find_map(|path| locate(path))
    })
}

// Electron can see scripts inside ASAR archives that Rust's filesystem APIs cannot.
pub(super) fn archive_cli(path: &Path) -> bool {
    let Ok(m) = path.symlink_metadata() else {
        return false;
    };
    if !m.is_file() {
        return false;
    }
    let rev = (m.dev(), m.ino(), m.len(), m.ctime(), m.ctime_nsec());
    ARCHIVES.with_borrow_mut(|cache| {
        if let Some((old, yes)) = cache.get(path) {
            if *old == rev {
                return *yes;
            }
        }
        let yes = check_index(path, m.len()).unwrap_or(false);
        cache.insert(path.to_owned(), (rev, yes));
        yes
    })
}
fn check_index(path: &Path, size: u64) -> Option<bool> {
    let mut file = read_file(path).ok()?;
    let mut head = [0; 16];
    file.read_exact(&mut head).ok()?;
    let word =
        |i: usize| u32::from_le_bytes([head[i], head[i + 1], head[i + 2], head[i + 3]]) as u64;
    let start = word(4) + 8;
    let len = word(12);
    if word(0) != 4
        || word(8) + 4 != word(4)
        || !(1..=32 << 20).contains(&len)
        || start != 16 + ((len + 3) & !3)
        || start >= size
    {
        return None;
    }
    let mut buf = vec![0; len as usize];
    file.read_exact(&mut buf).ok()?;
    let index: V = serde_json::from_slice(&buf).ok()?;
    let mut entry = &index;
    for key in ["node_modules", "@deepseek-ai", "dsh", "lib", "bin.js"] {
        entry = &entry["files"][key]
    }
    let n = entry["size"].as_u64()?;
    let offset = entry["offset"].as_str()?.parse::<u64>().ok()?;
    Some(n > 0 && offset <= size.checked_sub(start)?.checked_sub(n)?)
}
#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn dsh_limits_are_local_to_one_model_and_one_process() {
        let model = r#"["demo","b"]"#;
        let desktop = Desktop {
            models: vec![model.to_owned()],
            routes: json!({"demo":{"models":[{"id":"a","contextWindow":500000},{"id":"b","contextWindow":800000,"maxTokens":8192}]}}),
            labels: V::Null,
            efforts: V::Null,
            preferred: None,
            reasoning: None,
        };
        assert!(supports_window(Some(&desktop), model));
        assert!(!supports_window(None, model));
        let cfg = json!({"model":model,"windowTokens":128000,"autoCompact":false});
        let patch = layers(Some(&desktop), &cfg).unwrap();
        let models = &patch[0]["config"]["providers"]["demo"]["models"];
        assert_eq!(models[0], desktop.routes["demo"]["models"][0]);
        assert_eq!(
            models[1],
            json!({"id":"b","contextWindow":128000,"maxTokens":8192})
        );
        assert_eq!(desktop.routes["demo"]["models"][1]["contextWindow"], 800000);
        assert_eq!(
            patch[1]["config"],
            json!({"auto":false,"headroomTokens":21333})
        );
        assert!(layers(None, &cfg).is_err());
        let account = r#"["deepseek-account","pro"]"#;
        assert!(supports_window(None, account));
        let patch = layers(None, &json!({"model":account,"windowTokens":1048576})).unwrap();
        assert_eq!(patch.len(), 1);
        assert_eq!(
            patch[0]["config"],
            json!({"modelOverrides":{"pro":{"contextWindow":1048576}}})
        );
        let compact = layers(None, &json!({"compactPercent":80})).unwrap();
        assert_eq!(compact[0]["config"], json!({"thresholdRatio":0.8}));
        assert!(overlay(None, &V::Null, None).unwrap().is_none());
    }

    #[test]
    fn desktop_endpoints_reject_credentials_and_malformed_authorities() {
        for allowed in [
            "https://example.org/v1",
            "http://localhost:11434",
            "https://127.0.0.1:443",
            "http://[::1]:8000/api",
            "https://[2001:db8::1]/v1",
        ] {
            assert!(valid_endpoint(allowed), "{allowed}");
        }
        for denied in [
            "file:///tmp/a",
            "example.org",
            "http:///v1",
            "https://:80/",
            "http://@example.org",
            "http://user:password@example.org",
            "http://%40example.org",
            "http://example.org/path#token",
            "https://example.org/v1?api_key=token",
            "http://example.org?",
            "http://example.org#secret",
            "http://example.org:65536",
            "http://example.org:xxx",
            "http://example.org:",
            "http://[::1]suffix",
            "http://[not-ipv6]",
            "https://example.org\\@host",
        ] {
            assert!(!valid_endpoint(denied), "{denied}");
        }
    }
    #[test]
    fn desktop_overlay_includes_only_model_metadata_and_key_name() {
        let profile = r#"- id: llm-pi-ai
  config:
    providers:
      local:
        api: openai-completions
        displayName: Local
        baseURL: https://example.org/v1
        apiKeyEnv: EXAMPLE_KEY
        apiKey: secret
        models:
          - id: model
            contextWindow: 4096
            input:
              - text
            reasoningEfforts:
              high: high
- id: not-a-provider
  config:
    command: unexpected"#;
        let (routes, _) = Desktop::parse(profile);
        assert_eq!(
            routes,
            json!({"local":{
                "api":"openai-completions","displayName":"Local","baseURL":"https://example.org/v1",
                "apiKeyEnv":"EXAMPLE_KEY","models":[{"id":"model","contextWindow":4096,"input":["text"],"reasoningEfforts":{"high":"high"}}]
            }})
        );
        for unsafe_endpoint in [
            "https://example.org/v1?k=secret",
            "https://user@example.org",
            "file:///tmp/foo",
        ] {
            assert_eq!(
                Desktop::parse(&profile.replace("https://example.org/v1", unsafe_endpoint)).0,
                json!({})
            );
        }
        assert_eq!(
            Desktop::parse(&profile.replace("EXAMPLE_KEY", "not a variable")).0,
            json!({})
        );
    }
}
