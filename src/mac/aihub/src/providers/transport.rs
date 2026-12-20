use super::*;
use std::{ffi::CString, os::unix::ffi::OsStrExt, process::Stdio};
use tokio::{
    io::{AsyncReadExt, AsyncWriteExt},
    process::Command,
    sync::{mpsc, oneshot},
};

pub(super) struct Entry {
    exe: PathBuf,
    args: Vec<String>,
    pub(super) electron: bool,
}
pub(super) fn version_number(raw: &str) -> Option<String> {
    raw.split(|c: char| !(c.is_ascii_alphanumeric() || matches!(c, '.' | '-' | '+')))
        .map(|s| s.trim_start_matches('v'))
        .find(|s| {
            s.len() <= 48
                && s.split('.')
                    .take_while(|p| !p.is_empty() && p.bytes().all(|c| c.is_ascii_digit()))
                    .count()
                    >= 2
        })
        .map(str::to_owned)
}
fn paths() -> &'static [PathBuf] {
    // Cache the search path only. Installations can change during the service lifetime.
    static DIRS: std::sync::OnceLock<Vec<PathBuf>> = std::sync::OnceLock::new();
    DIRS.get_or_init(|| {
        let mut dirs = std::env::split_paths(&std::env::var_os("PATH").unwrap_or_default())
            .filter(|p| p.is_absolute())
            .collect::<Vec<_>>();
        dirs.extend(
            [
                ".local/bin",
                ".qoder/bin",
                ".npm-global/bin",
                ".bun/bin",
                ".opencode/bin",
                ".volta/bin",
            ]
            .map(|s| home().join(s)),
        );
        dirs.extend(["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"].map(PathBuf::from));
        dirs
    })
}
fn regular(path: &Path, execute: bool) -> bool {
    if !path.is_file() {
        return false;
    }
    let Ok(path) = CString::new(path.as_os_str().as_bytes()) else {
        return false;
    };
    let access = libc::R_OK | if execute { libc::X_OK } else { 0 };
    unsafe { libc::access(path.as_ptr(), access) == 0 }
}
// A PATH symlink to a desktop app's private runtime is not a global dsh.
fn dsh_executable(file: &Path) -> bool {
    regular(file, true)
        && file.canonicalize().is_ok_and(|path| {
            path.ancestors()
                .find(|p| p.extension().is_some_and(|ext| ext == "app"))
                .is_none_or(|app| app.ends_with("DeepSeek Harness.app"))
        })
}
impl Harness {
    pub(super) fn entry(self) -> Option<Entry> {
        // Standalone ACP bridges speak JSON-RPC directly on stdio. Never try
        // starting an interactive CLI with an unrecognised "acp" argument.
        if matches!(self, Claude | Pi) {
            let find = |name: &str| {
                paths()
                    .iter()
                    .map(|d| d.join(name))
                    .find(|p| regular(p, true))
            };
            let exe = if self == Pi {
                find("pi")?;
                find("pi-acp")?
            } else {
                find("claude-agent-acp").or_else(|| find("claude-code-acp"))?
            };
            return Some(Entry {
                exe,
                args: vec![],
                electron: false,
            });
        }
        let args = vec![match self {
            Codex => "app-server",
            Qoder => "--acp",
            _ => "acp",
        }
        .to_owned()];
        let direct = |exe| Entry {
            exe,
            args: args.clone(),
            electron: false,
        };
        let electron = |exe, script: PathBuf| Entry {
            exe,
            args: vec![script.to_string_lossy().into_owned(), args[0].clone()],
            electron: true,
        };
        let roots = [home().join("Applications"), PathBuf::from("/Applications")];
        if self == Agy {
            let mut candidates = Vec::new();
            for root in &roots {
                for package in ["Antigravity", "Antigravity IDE", "Gemini"] {
                    let root = root.join(format!("{package}.app/Contents"));
                    if !root.is_dir() {
                        continue;
                    }
                    for file in [
                        "Resources/bin/agy",
                        "Helpers/agy",
                        "Resources/app/bin/agy",
                        "Resources/app/extensions/antigravity/bin/agy",
                        "Resources/app/extensions/agy/bin/agy",
                        "MacOS/agy",
                        "Resources/agy",
                    ] {
                        candidates.push(root.join(file));
                    }
                }
            }
            candidates.extend(paths().iter().map(|dir| dir.join("agy")));
            candidates.push(home().join(".gemini/bin/agy"));
            return candidates
                .into_iter()
                .find(|p| {
                    if !regular(p, true) {
                        return false;
                    }
                    let Ok(real) = p.canonicalize() else {
                        return false;
                    };
                    let real = real.as_os_str().as_bytes();
                    !real.ends_with(b".app/Contents/Resources/app/bin/antigravity")
                        && !real.ends_with(b".app/Contents/Resources/app/bin/antigravity-ide")
                })
                .map(direct);
        }
        if self == DshDesktop {
            let locate = |bundle: &Path| {
                let base = bundle.join("Contents");
                let resources = base.join("Resources");
                let wrapper = resources.join("runtime/cli/bin/dsh");
                if regular(&wrapper, true) {
                    return Some(direct(wrapper));
                }
                let helper = base
                    .join("Frameworks/DSH Desktop Helper.app/Contents/MacOS/DSH Desktop Helper");
                let exe = if regular(&helper, true) {
                    helper
                } else {
                    base.join("MacOS/DSH Desktop")
                };
                if !regular(&exe, true) {
                    return None;
                }
                for folder in ["host", "app", "app.asar.unpacked", "app.asar"] {
                    let package = resources.join(folder);
                    let script = package.join("node_modules/@deepseek-ai/dsh/lib/bin.js");
                    let present = if folder == "app.asar" {
                        desktop::archive_cli(&package)
                    } else {
                        regular(&script, false)
                    };
                    if present {
                        return Some(electron(exe, script));
                    }
                }
                None
            };
            return roots
                .iter()
                .find_map(|root| locate(&root.join("DSH Desktop.app")))
                .or_else(|| desktop::registered_install(locate));
        }
        if self == Dsh {
            for root in &roots {
                let wrapper =
                    root.join("DeepSeek Harness.app/Contents/Resources/runtime/cli/bin/dsh");
                if dsh_executable(&wrapper) {
                    return Some(direct(wrapper));
                }
            }
        }
        let mut candidates = vec![];
        for dir in paths() {
            if self == Qoder {
                candidates.push(dir.join("qodercli"))
            }
            candidates.push(dir.join(self.id()));
        }
        if self == Codex {
            candidates.extend(
                [
                    "/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex",
                    "/Applications/Codex.app/Contents/Resources/codex",
                ]
                .map(PathBuf::from),
            );
        }
        if let Some(exe) = candidates.into_iter().find(|p| {
            if self == Dsh {
                dsh_executable(p)
            } else {
                regular(p, true)
            }
        }) {
            return Some(direct(exe));
        }
        if self == Qoder {
            let base = Path::new("/Applications/Qoder.app/Contents");
            let exe = base.join("MacOS/Qoder");
            let script=base.join("Resources/app.asar.unpacked/node_modules/@qoder-ai/qoder-agent-sdk/dist/_worker/qoder-worker-runtime.obf.mjs");
            if regular(&exe, true) && regular(&script, false) {
                return Some(electron(exe, script));
            }
        }
        None
    }
}
impl Entry {
    pub(super) fn describe(&self) -> V {
        let path = if self.electron {
            self.args[0].as_str()
        } else {
            self.exe.to_str().unwrap_or("")
        };
        json!({"path":path,"bundled":path.contains(".app/Contents/")})
    }
    pub(super) async fn version(&self) -> Option<String> {
        let mut child = self
            .command(Path::new("/"), false)
            .ok()?
            .args(&self.args[..self.args.len().saturating_sub(1)])
            .arg("--version")
            .spawn()
            .ok()?;
        let mut output = Vec::new();
        let mut stdout = child.stdout.take()?.take(4096);
        stdout.read_to_end(&mut output).await.ok()?;
        if !child.wait().await.ok()?.success() {
            return None;
        }
        // Never forward arbitrary CLI output, credentials or command arguments.
        let raw = std::str::from_utf8(&output).ok()?;
        version_number(raw)
    }
    fn command(&self, cwd: &Path, read_only: bool) -> Res<Command> {
        let mut cmd = if read_only {
            let mut cmd = Command::new("/usr/bin/sandbox-exec");
            let path = cwd.canonicalize().map_err(|_| "AI_DIRECTORY_REQUIRED")?;
            cmd.arg("-D")
                .arg(format!("WORK={}", path.display()))
                .arg("-p")
                .arg(r#"(version 1)(allow default)(deny file-write* (subpath (param "WORK")))"#)
                .arg(&self.exe);
            cmd
        } else {
            Command::new(&self.exe)
        };
        cmd.current_dir(cwd)
            .env(
                "PATH",
                std::env::join_paths(paths()).map_err(|_| UNAVAILABLE)?,
            )
            .stdin(Stdio::null())
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .kill_on_drop(true);
        for key in [
            "AIHUB_HOME",
            "AIHUB_INPUT",
            "AIHUB_GRANT",
            "AIHUB_WORKSPACE",
        ] {
            cmd.env_remove(key);
        }
        if self.electron {
            cmd.env("ELECTRON_RUN_AS_NODE", "1");
        }
        Ok(cmd)
    }
    pub(super) fn account(&self, h: Harness, login: bool) -> Res<Command> {
        let mut cmd = self.command(if login { home() } else { Path::new("/") }, false)?;
        cmd.args(&self.args[..self.args.len().saturating_sub(1)]);
        if login {
            cmd.arg("login").stdout(Stdio::null());
        } else if h == Qoder {
            cmd.args(["status", "-o", "json"]);
        } else {
            cmd.args(["usage", "--json"]);
        }
        Ok(cmd)
    }
}

pub(super) struct Transport {
    tx: Option<mpsc::Sender<Vec<u8>>>,
    stop: Option<oneshot::Sender<bool>>,
    sample: Cell<Option<(Instant, u64)>>,
    pub(super) overlay: Option<desktop::Overlay>,
    client: WeakClient,
}

impl Transport {
    pub(super) fn open(
        owner: &Providers,
        launch: &Launch,
        session: &V,
        policy: Option<&str>,
        desktop: Option<&Desktop>,
    ) -> Res<Self> {
        let h = launch.h;
        // A resumed session must use the same harness as a new one.
        let entry = h.entry().ok_or(UNAVAILABLE)?;
        let mut cmd = entry.command(
            Path::new(&launch.cwd),
            session["childAccess"] == "read-only",
        )?;
        cmd.args(&entry.args);
        if h == Pi && !launch.full && !s(&session["id"]).is_empty() {
            return Err("Pi requires Full Access. This adapter has no restricted mode.".into());
        }
        if h == OpenCode {
            if launch.full {
                cmd.env("OPENCODE_PERMISSION", r#"{"*":"allow"}"#);
            } else {
                cmd.env_remove("OPENCODE_PERMISSION");
            }
        }
        if h == Claude && std::env::var_os("CLAUDE_CODE_EXECUTABLE").is_none() {
            if let Some(exe) = paths()
                .iter()
                .map(|d| d.join("claude"))
                .find(|p| regular(p, true))
            {
                cmd.env("CLAUDE_CODE_EXECUTABLE", exe);
            }
        }
        let cfg = &launch.overrides;
        if h == Qoder {
            if !launch.model.is_empty() {
                cmd.args(["--model", &launch.model]);
            }
            if let Some(n) = cfg["windowTokens"].as_u64() {
                cmd.arg("--context-window").arg(n.to_string());
            }
            if entry.electron {
                if let Some(policy) = policy {
                    cmd.args(["--append-system-prompt", policy]);
                }
            }
        }
        if h == Agy {
            if launch.full {
                cmd.arg("--dangerously-skip-permissions");
            }
            if let Some(at) = cfg["compactAt"].as_str() {
                cmd.env("AGY_CLI_AUTO_COMPACT_OVERRIDE", at);
            }
        }
        if h.is_dsh() {
            cmd.env("DSH_HOME", desktop::profile_home(h));
            if launch.full {
                cmd.env("DSH_PERMISSION_MODE", "danger-full-access");
            } else {
                cmd.env_remove("DSH_PERMISSION_MODE");
            }
        }
        let exe = std::env::current_exe().map_err(|_| UNAVAILABLE)?;
        let dir = exe.parent().ok_or(UNAVAILABLE)?;
        let overlay = if h.is_dsh() {
            let events = (h.is_dsh() && launch.input_grant.is_some())
                .then(|| dir.parent().map(|p| p.join("Resources/dsh-events.cjs")))
                .flatten()
                .filter(|p| regular(p, false));
            desktop::overlay(desktop, cfg, events.as_deref())?
        } else {
            None
        };
        if let Some(layer) = &overlay {
            cmd.arg("--patch").arg(&layer.0);
        }
        if h == Codex && !s(&session["nativeId"]).is_empty() && !launch.collab.is_empty() {
            // Only validated collaboration tags and the CLI path belong in argv, never the token.
            let path = json!(dir.join("aihub").to_string_lossy());
            let tag = json!(&launch.collab);
            cmd.arg("-c").arg(format!(r#"mcp_servers.lightningtext_aihub={{command={path},args=["--codex-tools",{tag}],env_vars=["AIHUB_HOME","AIHUB_GRANT"],tool_timeout_sec=7205}}"#));
        }
        if let Some(workspace) = &launch.workspace_grant {
            cmd.env("AIHUB_WORKSPACE", workspace);
            let env_paths = std::iter::once(dir).chain(paths().iter().map(PathBuf::as_path));
            cmd.env(
                "PATH",
                std::env::join_paths(env_paths).map_err(|_| UNAVAILABLE)?,
            )
            .env("AIHUB_HOME", &owner.0.home);
        }
        if let Some(input) = &launch.input_grant {
            cmd.env("AIHUB_INPUT", input);
        }
        if let Some(grant) = &launch.grant {
            cmd.env("AIHUB_GRANT", grant);
        }
        let (tx, rx) = mpsc::channel::<Vec<u8>>(64);
        let (stop, mut end) = oneshot::channel::<bool>();
        let tracking = launch.tracking.clone();
        if h == Agy {
            // Buffer initialization in the existing bounded queue. Cancellation
            // during PAC lookup must not start a late CLI or create a session.
            spawn_local(async move {
                tokio::select! {
                    biased;
                    _ = &mut end => return,
                    _ = proxy::apply(&mut cmd, h) => {}
                }
                if Self::connect(cmd, &tracking, rx, end).is_err() {
                    tracking.abort(UNAVAILABLE);
                }
            });
        } else {
            Self::connect(cmd, &tracking, rx, end)?;
        }
        let io = Self {
            tx: Some(tx),
            stop: Some(stop),
            sample: Cell::new(None),
            overlay,
            client: launch.tracking.clone(),
        };
        io.sample();
        Ok(io)
    }
    fn connect(
        mut cmd: Command,
        tracking: &WeakClient,
        mut rx: mpsc::Receiver<Vec<u8>>,
        end: oneshot::Receiver<bool>,
    ) -> Res<()> {
        let mut child = cmd.stdin(Stdio::piped()).spawn().map_err(|_| UNAVAILABLE)?;
        let pid = child.id().ok_or(UNAVAILABLE)? as i32;
        tracking.pid.set(pid);
        let mut output = child.stdout.take().ok_or(UNAVAILABLE)?;
        let mut input = child.stdin.take().ok_or(UNAVAILABLE)?;
        let handle = tracking.clone();
        let writer = spawn_local(async move {
            while let Some(data) = rx.recv().await {
                if input.write_all(&data).await.is_err() {
                    handle.abort("CLI input closed");
                    return;
                }
            }
        });
        let handle = tracking.clone();
        let mut reader = spawn_local(async move {
            let mut line = vec![];
            let mut bytes = [0; 32768];
            // Process a bounded block per iteration, then yield to cancellation and IPC.
            loop {
                let Ok(n) = output.read(&mut bytes).await else {
                    break;
                };
                if n == 0 {
                    break;
                }
                for part in bytes[..n].split_inclusive(|b| *b == b'\n') {
                    line.extend_from_slice(part);
                    if line.len() > 16 * 1024 * 1024 + 1 {
                        handle.abort("CLI message exceeds 16 MiB");
                        return;
                    }
                    if part.last() == Some(&b'\n') {
                        if let Ok(message) = serde_json::from_slice::<V>(&line) {
                            let Some(rc) = handle.client() else { return };
                            let mut client = rc.borrow_mut();
                            if client.closed {
                                return;
                            }
                            client.receive(message);
                        }
                        if line.capacity() > 65536 {
                            line = vec![];
                        } else {
                            line.clear();
                        }
                    }
                }
                tokio::task::yield_now().await;
            }
            handle.abort("CLI disconnected. Check its installation and sign in from Terminal.");
        });
        let handle = tracking.clone();
        spawn_local(async move {
            tokio::select! {
                _ = child.wait() => {}
                graceful = end => {
                    if !graceful.unwrap_or(false)
                        || timeout(Duration::from_millis(400), child.wait()).await.is_err()
                    {
                        // The child is still owned and unreaped. Signal it only.
                        unsafe { libc::kill(pid, libc::SIGTERM); }
                        if timeout(Duration::from_millis(650), child.wait()).await.is_err() {
                            let _ = child.kill().await;
                        }
                    }
                }
            }
            handle.pid.set(0);
            writer.abort();
            // Flush buffered output, but do not keep a client or its pipes alive
            // indefinitely if the CLI's descendants inherited a descriptor.
            if timeout(Duration::from_secs(1), &mut reader).await.is_err() {
                reader.abort();
                handle.abort("CLI exited without closing its output.");
            }
        });
        Ok(())
    }
    pub(super) fn write(&self, msg: V) {
        let Some(tx) = &self.tx else { return };
        let Ok(mut bytes) = serde_json::to_vec(&msg) else {
            return;
        };
        bytes.push(b'\n');
        if tx.try_send(bytes).is_err() {
            let client = self.client.clone();
            tokio::task::spawn_local(async move {
                client.abort("CLI input queue full");
            });
        }
    }
    pub(super) fn close(&mut self, graceful: bool) {
        self.overlay.take();
        self.tx.take();
        if let Some(tx) = self.stop.take() {
            let _ = tx.send(graceful);
        }
    }
    #[cfg(target_os = "macos")]
    pub(super) fn sample(&self) -> (u64, f64) {
        if self.client.pid.get() == 0 {
            return (0, 0.);
        }
        let mut task: libc::proc_taskinfo = unsafe { std::mem::zeroed() };
        let size = std::mem::size_of_val(&task) as i32;
        if unsafe {
            libc::proc_pidinfo(
                self.client.pid.get(),
                libc::PROC_PIDTASKINFO,
                0,
                &mut task as *mut _ as *mut _,
                size,
            )
        } != size
        {
            return (0, 0.);
        }
        let now = Instant::now();
        let ticks = task.pti_total_user.saturating_add(task.pti_total_system);
        let cpu = match self.sample.replace(Some((now, ticks))) {
            Some((last, prior)) if now > last => {
                ticks.saturating_sub(prior) as f64 * nanos_per_tick()
                    / 1e7
                    / now.duration_since(last).as_secs_f64()
            }
            _ => 0.,
        };
        (task.pti_resident_size, cpu)
    }
    #[cfg(not(target_os = "macos"))]
    pub(super) fn sample(&self) -> (u64, f64) {
        (0, 0.)
    }
}

// libSystem's timebase is constant for this machine. The libc crate deprecated
// its binding in favor of mach2, but macOS continues to supply the underlying API.
#[cfg(target_os = "macos")]
#[allow(deprecated)]
fn nanos_per_tick() -> f64 {
    static SCALE: std::sync::OnceLock<f64> = std::sync::OnceLock::new();
    *SCALE.get_or_init(|| {
        let mut ratio = libc::mach_timebase_info_data_t { numer: 1, denom: 1 };
        unsafe {
            libc::mach_timebase_info(&mut ratio);
        }
        ratio.numer as f64 / ratio.denom.max(1) as f64
    })
}
