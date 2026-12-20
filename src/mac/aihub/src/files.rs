//! Read-only workspace files shared by the local editor and paired Paseo clients.
//! Each socket owns its subscriptions. Disk reads never run on the agent event loop.
pub mod checkout;
use crate::{with_hub, Res, V};
use base64::{engine::general_purpose::STANDARD as B64, Engine};
use serde_json::json;
use std::{
    cell::RefCell,
    collections::HashMap,
    ffi::{CStr, CString},
    fs::{File, Metadata, OpenOptions},
    io::{self, Read},
    os::unix::{
        ffi::OsStrExt,
        fs::{MetadataExt, OpenOptionsExt},
        io::{AsRawFd, FromRawFd},
    },
    path::{Component, Path, PathBuf},
    rc::Rc,
    time::Duration,
};
use tokio::{
    io::{unix::AsyncFd, Interest},
    sync::mpsc,
    task::{spawn_blocking, spawn_local, JoinHandle},
};
use uuid::Uuid;

const DENIED: &str = "AI_FILE_ACCESS";
const MISSING: &str = "AI_FILE_MISSING";
const LIMIT: &str = "AI_FILE_LIMIT";
pub(crate) const MAX: u64 = 4 << 20;
const READ: &str = "file_explorer_request";
const SEARCH: &str = "directory_suggestions_request";
const WATCH: &str = "fs.file.subscribe.request";
const UNWATCH: &str = "fs.file.unsubscribe.request";
const DOWNLOAD: &str = "file_download_token_request";
fn text(v: &V) -> &str {
    v.as_str().unwrap_or("")
}

pub fn accepts(m: &V) -> bool {
    matches!(text(&m["type"]), READ | WATCH | UNWATCH | DOWNLOAD)
        || m["type"] == SEARCH && m["includeFiles"] == true && m["cwd"].is_string()
}
pub fn message(action: &str, o: &V) -> Option<V> {
    let cwd = &o["cwd"];
    let path = o["path"].as_str().unwrap_or(".");
    Some(match action {
        "fileList" => json!({"type":READ,"cwd":cwd,"path":path,"mode":"list"}),
        "fileRead" => {
            json!({"type":READ,"cwd":cwd,"path":path,"mode":"file","acceptBinary":true,"maxBytes":MAX})
        }
        "fileSearch" => {
            json!({"type":SEARCH,"cwd":cwd,"query":o["query"],"includeFiles":true,"includeDirectories":false,"limit":80})
        }
        "fileWatch" => {
            json!({"type":WATCH,"cwd":cwd,"path":path,"subscriptionId":o["subscriptionId"]})
        }
        "fileUnwatch" => json!({"type":UNWATCH,"subscriptionId":o["subscriptionId"]}),
        _ => return None,
    })
}
fn relative(root: &Path, raw: &str) -> Res<PathBuf> {
    if raw.len() > 4096 || raw.contains('\0') {
        return Err(DENIED.into());
    }
    let raw = Path::new(raw);
    let mut out = PathBuf::new();
    for part in raw.strip_prefix(root).unwrap_or(raw).components() {
        match part {
            Component::Normal(s) => out.push(s),
            Component::CurDir => (),
            Component::ParentDir if out.pop() => (),
            _ => return Err(DENIED.into()),
        }
    }
    Ok(out)
}
#[derive(Clone)]
struct Target {
    cwd: PathBuf,
    path: PathBuf,
    private: PathBuf,
}
impl Target {
    fn resolve(m: &V) -> Res<Self> {
        let cwd = text(&m["cwd"]);
        let private = with_hub(|ws| {
            // File reads must not create or re-register the default directory.
            if cwd != ws.default_directory {
                ws.validate_file_root(cwd).map_err(|_| DENIED)?;
            }
            Path::new(&ws.profile_dir)
                .canonicalize()
                .map_err(|_| DENIED.into())
        })?;
        let path = relative(Path::new(cwd), text(&m["path"]))?;
        Ok(Self {
            cwd: cwd.into(),
            path,
            private,
        })
    }
    fn checked(&self, file: File) -> Res<File> {
        // F_GETPATH also checks case-insensitive aliases on APFS.
        let mut buf = [0i8; libc::PATH_MAX as usize];
        if unsafe { libc::fcntl(file.as_raw_fd(), libc::F_GETPATH, buf.as_mut_ptr()) } < 0 {
            return Err(DENIED.into());
        }
        let actual = Path::new(
            unsafe { CStr::from_ptr(buf.as_ptr()) }
                .to_str()
                .map_err(|_| DENIED)?,
        );
        if !actual.starts_with(&self.cwd) || actual.starts_with(&self.private) {
            return Err(DENIED.into());
        }
        Ok(file)
    }
    fn open(&self, path: &Path) -> Res<File> {
        let mut dir = self.checked(
            OpenOptions::new()
                .read(true)
                .custom_flags(libc::O_DIRECTORY | libc::O_NOFOLLOW)
                .open(&self.cwd)
                .map_err(|_| DENIED)?,
        )?;
        for name in path.iter() {
            let s = CString::new(name.as_bytes()).map_err(|_| DENIED)?;
            let fd = unsafe {
                libc::openat(
                    dir.as_raw_fd(),
                    s.as_ptr(),
                    libc::O_RDONLY | libc::O_NOFOLLOW | libc::O_NONBLOCK | libc::O_CLOEXEC,
                )
            };
            if fd < 0 {
                return Err(
                    if io::Error::last_os_error().kind() == io::ErrorKind::NotFound {
                        MISSING
                    } else {
                        DENIED
                    }
                    .into(),
                );
            }
            dir = self.checked(unsafe { File::from_raw_fd(fd) })?;
        }
        Ok(dir)
    }
    fn regular(&self) -> Res<(File, Metadata)> {
        let f = self.open(&self.path)?;
        let info = f.metadata().map_err(|_| DENIED)?;
        if !info.is_file() || info.nlink() != 1 {
            return Err(DENIED.into());
        }
        Ok((f, info))
    }
    fn list(&self, m: &V) -> Res<V> {
        let search = m["type"] == SEARCH;
        let q = text(&m["query"]).to_lowercase();
        if q.len() > 1024 {
            return Err(LIMIT.into());
        }
        let mut entries = vec![];
        let mut queue = std::collections::VecDeque::from([self.path.clone()]);
        let limit = if search {
            m["limit"].as_u64().unwrap_or(40).clamp(1, 100) as usize
        } else {
            5000
        };
        let mut remaining = 20000;
        let mut bytes = 0;
        let start = std::time::Instant::now();
        'walk: while let Some(path) = queue.pop_front() {
            let dir = match self.open(&path) {
                Ok(dir) => dir,
                Err(_) if path != self.path => continue,
                Err(e) => return Err(e),
            };
            let raw = unsafe { libc::fdopendir(dir.as_raw_fd()) };
            if raw.is_null() {
                return Err(DENIED.into());
            }
            // fdopendir takes ownership on success.
            std::mem::forget(dir);
            let dir = Directory(raw);
            loop {
                let entry = unsafe { libc::readdir(dir.0) };
                if entry.is_null() {
                    break;
                }
                let entry = unsafe { &*entry };
                let Ok(name) = unsafe { CStr::from_ptr(entry.d_name.as_ptr()) }.to_str() else {
                    continue;
                };
                if name == "." || name == ".." || name == ".DS_Store" || name == ".git" {
                    continue;
                }
                if remaining == 0 || (search && start.elapsed() > Duration::from_secs(2)) {
                    break 'walk;
                }
                remaining -= 1;
                let nested = path.join(name);
                if self.cwd.join(&nested).starts_with(&self.private) {
                    continue;
                }
                let is_dir = entry.d_type == libc::DT_DIR;
                if !is_dir && entry.d_type != libc::DT_REG {
                    continue;
                }
                let sub = nested.to_string_lossy();
                let kind = if is_dir { "directory" } else { "file" };
                if search {
                    if is_dir {
                        if !matches!(name, "node_modules" | ".build" | "target" | ".venv")
                            && nested.iter().count() < 32
                        {
                            queue.push_back(nested.clone())
                        }
                        if m["includeDirectories"] == false {
                            continue;
                        }
                    }
                    let key = sub.to_lowercase();
                    if m["matchMode"] == "suffix" {
                        if !key.ends_with(&q) {
                            continue;
                        }
                    } else {
                        let mut chars = key.chars();
                        if !q.chars().all(|c| chars.any(|s| c == s)) {
                            continue;
                        }
                    }
                    entries.push(json!({"path":sub,"kind":kind}));
                    if entries.len() == limit {
                        break 'walk;
                    }
                } else {
                    if entries.len() >= limit || bytes > 750_000 {
                        return Err(LIMIT.into());
                    }
                    let mut st = unsafe { std::mem::zeroed::<libc::stat>() };
                    if unsafe {
                        libc::fstatat(
                            libc::dirfd(dir.0),
                            entry.d_name.as_ptr(),
                            &mut st,
                            libc::AT_SYMLINK_NOFOLLOW,
                        )
                    } != 0
                    {
                        continue;
                    }
                    bytes += sub.len();
                    entries.push(json!({"path":sub,"name":name,"kind":kind,"size":st.st_size,"modifiedAt":date(st.st_mtime)}))
                }
            }
            if !search {
                break;
            }
        }
        entries.sort_by_cached_key(|e| (e["kind"] == "file", text(&e["path"]).to_lowercase()));
        if search {
            let dirs: Vec<_> = entries
                .iter()
                .filter(|e| e["kind"] == "directory")
                .map(|v| &v["path"])
                .collect();
            Ok(json!({"entries":entries,"directories":dirs,"error":null}))
        } else {
            // Paseo indexes the tree by the returned key and looks up ".".
            let path = if self.path.as_os_str().is_empty() {
                Path::new(".")
            } else {
                &self.path
            };
            Ok(json!({"path":path,"entries":entries}))
        }
    }
    fn read(&self, m: &V) -> Res<Reply> {
        if m["mode"] == "list" {
            return Ok(Reply::Json(json!({"directory":self.list(m)?,"file":null})));
        }
        let (file, st) = self.regular()?;
        let revision = revision(&st);
        let mime = mime(&self.path);
        if st.len() > MAX.min(m["maxBytes"].as_u64().unwrap_or(MAX)) {
            return Err(LIMIT.into());
        }
        if m["type"] == DOWNLOAD {
            // Paired clients use the relay readFile fallback. No public HTTP URL.
            return Ok(Reply::Json(
                json!({"token":Uuid::new_v4().to_string(),"fileName":self.path.file_name().and_then(|s|s.to_str()),"size":st.len(),"mimeType":mime}),
            ));
        }
        if m["ifRevision"] == revision {
            return Ok(Reply::Json(
                json!({"file":null,"directory":null,"notModified":true,"revision":revision,"size":st.len(),"modifiedAt":date(st.mtime()),"mimeType":mime}),
            ));
        }
        let mut data = Vec::with_capacity(st.len() as usize);
        (&file)
            .take(st.len() + 1)
            .read_to_end(&mut data)
            .map_err(|_| DENIED)?;
        if data.len() as u64 != st.len()
            || self::revision(&file.metadata().map_err(|_| DENIED)?) != revision
        {
            return Err("AI_FILE_CHANGED".into());
        }
        let text = !mime.starts_with("image/")
            && mime != "application/pdf"
            && !data.contains(&0)
            && std::str::from_utf8(&data).is_ok();
        let mime = if text && mime == "application/octet-stream" {
            "text/plain"
        } else {
            mime
        };
        Ok(Reply::Bytes(
            json!({"mime":mime,"size":st.len(),"modifiedAt":date(st.mtime()),"revision":revision,
            "encoding":if text{"utf-8"}else{"binary"}}),
            data,
        ))
    }
}

pub enum Reply {
    Json(V),
    Bytes(V, Vec<u8>),
}
impl Reply {
    pub fn inline(self, path: &V) -> V {
        match self {
            Self::Json(v) => v,
            Self::Bytes(meta, bytes) => {
                let mime = text(&meta["mime"]);
                let (kind, encoding, content) = if meta["encoding"] == "utf-8" {
                    (
                        "text",
                        "utf-8",
                        String::from_utf8(bytes).unwrap_or_default(),
                    )
                } else {
                    (
                        if mime.starts_with("image/") {
                            "image"
                        } else {
                            "binary"
                        },
                        "base64",
                        B64.encode(bytes),
                    )
                };
                let mut v = json!({"directory":null,"file":{"path":path,"kind":kind,"encoding":encoding,
                    "mimeType":mime,"size":meta["size"],"modifiedAt":meta["modifiedAt"],"revision":meta["revision"]}});
                v["file"]["content"] = V::String(content);
                v
            }
        }
    }
}
struct Directory(*mut libc::DIR);
impl Drop for Directory {
    fn drop(&mut self) {
        unsafe {
            libc::closedir(self.0);
        }
    }
}
fn revision(st: &Metadata) -> String {
    format!(
        "{}-{}-{}-{}-{}-{}",
        st.ino(),
        st.len(),
        st.mtime(),
        st.mtime_nsec(),
        st.ctime(),
        st.ctime_nsec()
    )
}
fn date(t: i64) -> String {
    time::OffsetDateTime::from_unix_timestamp(t)
        .ok()
        .and_then(|d| {
            d.format(&time::format_description::well_known::Rfc3339)
                .ok()
        })
        .unwrap_or_default()
}
fn mime(path: &Path) -> &'static str {
    match path
        .extension()
        .and_then(|s| s.to_str())
        .unwrap_or("")
        .to_ascii_lowercase()
        .as_str()
    {
        "jpg" | "jpeg" => "image/jpeg",
        "png" => "image/png",
        "gif" => "image/gif",
        "svg" => "image/svg+xml",
        "bmp" => "image/bmp",
        "webp" => "image/webp",
        "avif" => "image/avif",
        "ico" => "image/x-icon",
        "md" | "markdown" => "text/markdown",
        "txt" => "text/plain",
        "json" => "application/json",
        "pdf" => "application/pdf",
        "html" => "text/html",
        "csv" => "text/csv",
        _ => "application/octet-stream",
    }
}

// Watch the parent as well as the inode so atomic editor saves and recreation
// after deletion both work. No timers run while the workspace is idle.
struct Watch {
    queue: File,
    _parent: File,
    _file: Option<File>,
}
fn observe(t: &Target) -> Res<(Watch, V)> {
    let parent = t.open(t.path.parent().ok_or(DENIED)?)?;
    let fd = unsafe { libc::kqueue() };
    if fd < 0 {
        return Err(DENIED.into());
    }
    let queue = unsafe { File::from_raw_fd(fd) };
    let add = |f: &File| {
        let event = libc::kevent {
            ident: f.as_raw_fd() as _,
            filter: libc::EVFILT_VNODE,
            flags: libc::EV_ADD | libc::EV_CLEAR,
            fflags: libc::NOTE_DELETE
                | libc::NOTE_WRITE
                | libc::NOTE_EXTEND
                | libc::NOTE_RENAME
                | libc::NOTE_ATTRIB,
            data: 0,
            udata: std::ptr::null_mut(),
        };
        if unsafe { libc::kevent(fd, &event, 1, std::ptr::null_mut(), 0, std::ptr::null()) } < 0 {
            Err(DENIED)
        } else {
            Ok(())
        }
    };
    add(&parent)?;
    let (file, v) = match t.regular() {
        Ok((f, _)) => {
            add(&f)?;
            let st = f.metadata().map_err(|_| DENIED)?;
            (
                Some(f),
                json!({"status":"ready","path":t.path,"cwd":t.cwd,"revision":revision(&st),"modifiedAt":date(st.mtime()),"size":st.len()}),
            )
        }
        Err(e) if e == MISSING => (None, json!({"status":"missing","path":t.path,"cwd":t.cwd})),
        Err(e) => return Err(e),
    };
    Ok((
        Watch {
            queue,
            _parent: parent,
            _file: file,
        },
        v,
    ))
}
impl AsRawFd for Watch {
    fn as_raw_fd(&self) -> i32 {
        self.queue.as_raw_fd()
    }
}
async fn monitor(t: Target) -> Res<(AsyncFd<Watch>, V)> {
    let (w, v) = spawn_blocking(move || observe(&t))
        .await
        .map_err(|_| DENIED)??;
    Ok((
        // Watch owns its queue and never replaces it while registered.
        unsafe { AsyncFd::register_with_interest(w, Interest::READABLE) }.map_err(|_| DENIED)?,
        v,
    ))
}
struct Task(JoinHandle<()>);
impl Drop for Task {
    fn drop(&mut self) {
        self.0.abort()
    }
}
pub struct Session {
    tasks: RefCell<HashMap<String, Task>>,
    updates: mpsc::Sender<V>,
}
impl Session {
    pub fn release(&self, id: &str) {
        self.tasks.borrow_mut().remove(id);
    }
    pub fn new() -> (Rc<Self>, mpsc::Receiver<V>) {
        let (updates, rx) = mpsc::channel(16);
        (
            Rc::new(Self {
                tasks: RefCell::default(),
                updates,
            }),
            rx,
        )
    }
    pub fn clear(&self) {
        self.tasks.borrow_mut().clear()
    }
    async fn watch(&self, id: String, t: Target) -> Res<V> {
        self.tasks.borrow_mut().remove(&id);
        if self.tasks.borrow().len() >= 8 {
            return Err(LIMIT.into());
        }
        let (mut watch, initial) = monitor(t.clone()).await?;
        let mut last = initial.clone();
        let updates = self.updates.clone();
        let key = id.clone();
        let task = spawn_local(async move {
            while watch.readable().await.is_ok() {
                tokio::time::sleep(Duration::from_millis(90)).await;
                let v = match monitor(t.clone()).await {
                    Ok((next, v)) => {
                        watch = next;
                        v
                    }
                    Err(e) => json!({"status":"error","cwd":t.cwd,"path":t.path,"error":e}),
                };
                if last == v {
                    continue;
                }
                // A project can be removed while the phone remains connected.
                if Target::resolve(&v).is_err() {
                    break;
                }
                last = v;
                if updates
                    .send(json!({"subscriptionId":key,"version":last}))
                    .await
                    .is_err()
                    || last["status"] == "error"
                {
                    break;
                }
            }
        });
        self.tasks.borrow_mut().insert(id, Task(task));
        Ok(initial)
    }
    pub async fn local(&self, m: V) -> Res<V> {
        let path = m["path"].clone();
        Ok(self.run(m, true).await?.inline(&path))
    }
    async fn run(&self, m: V, full: bool) -> Res<Reply> {
        if !full {
            return Err(DENIED.into());
        }
        let kind = text(&m["type"]);
        if matches!(kind, WATCH | UNWATCH) {
            let key = m["subscriptionId"]
                .as_str()
                .map(str::to_owned)
                .unwrap_or_else(|| Uuid::new_v4().to_string());
            if key.is_empty() || key.len() > 256 {
                return Err(DENIED.into());
            }
            if kind == UNWATCH {
                self.tasks.borrow_mut().remove(&key);
                return Ok(Reply::Json(json!({"subscriptionId":key})));
            }
            let initial = self.watch(key.clone(), Target::resolve(&m)?).await?;
            return Ok(Reply::Json(json!({"subscriptionId":key,"initial":initial})));
        }
        let t = Target::resolve(&m)?;
        spawn_blocking(move || {
            if m["type"] == SEARCH {
                t.list(&m).map(Reply::Json)
            } else {
                t.read(&m)
            }
        })
        .await
        .map_err(|_| DENIED)?
    }
    pub async fn respond(&self, m: &V, full: bool) -> Reply {
        let mut payload = match text(&m["type"]) {
            READ => {
                json!({"cwd":m["cwd"],"path":m["path"].as_str().unwrap_or("."),"mode":m["mode"],"file":null,"directory":null,"error":null})
            }
            SEARCH => json!({"entries":[],"directories":[],"error":null}),
            DOWNLOAD => {
                json!({"cwd":m["cwd"],"path":m["path"],"token":null,"fileName":null,"mimeType":null,"size":null,"error":null})
            }
            _ => json!({"subscriptionId":m["subscriptionId"].as_str().unwrap_or_default()}),
        };
        match self.run(m.clone(), full).await {
            Ok(bytes @ Reply::Bytes(..))
                if m["acceptBinary"] == true
                    && (1..=255).contains(&text(&m["requestId"]).len()) =>
            {
                return bytes
            }
            Ok(response) => {
                if let V::Object(v) = response.inline(&m["path"]) {
                    payload.as_object_mut().unwrap().extend(v)
                }
                if payload.to_string().len() > 7 << 20 {
                    payload["file"] = V::Null;
                    payload["directory"] = V::Null;
                    payload["error"] = LIMIT.into();
                }
            }
            Err(e) if m["type"] == WATCH => {
                payload["initial"] =
                    json!({"status":"error","cwd":m["cwd"],"path":m["path"],"error":e})
            }
            Err(e) => payload["error"] = e.into(),
        }
        payload["requestId"] = m["requestId"].clone();
        let mut frame = json!({"type":"session","message":{"type":text(&m["type"]).replace("request","response")}});
        frame["message"]["payload"] = payload;
        Reply::Json(frame)
    }
}
