//! Local IPC. The socket name, framing, flock handoff and peer checks match AIConnection.
use crate::{request, subscribe, wake, with_hub, Cancel, Reply, Res, IDLE, V};
use serde_json::json;
use std::{
    cell::Cell,
    env,
    ffi::CStr,
    fs::{self, File, OpenOptions, Permissions},
    io::{self, BufRead, Read, Write},
    mem,
    os::unix::{
        fs::{FileTypeExt, MetadataExt, OpenOptionsExt, PermissionsExt},
        io::{AsRawFd, RawFd},
        net::UnixStream as BlockingSocket,
    },
    path::{Path, PathBuf},
    rc::Rc,
    time::Duration,
};
use tokio::{
    io::{AsyncBufReadExt, AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt, BufReader},
    net::{UnixListener, UnixStream},
    sync::oneshot,
    task::spawn_local,
    time::sleep,
};

const MAX_INPUT: usize = 4 << 20;
const MAX_OUTPUT: usize = 8 << 20;
fn socket_name(info: &fs::Metadata) -> io::Result<PathBuf> {
    if !info.is_dir() || info.uid() != unsafe { libc::getuid() } {
        return Err(io::ErrorKind::PermissionDenied.into());
    }
    let mut buf = [0i8; 4096];
    let len = unsafe { libc::confstr(libc::_CS_DARWIN_USER_TEMP_DIR, buf.as_mut_ptr(), buf.len()) };
    if len == 0 || len > buf.len() {
        return Err(io::ErrorKind::InvalidInput.into());
    }
    let dir = unsafe { CStr::from_ptr(buf.as_ptr()) }
        .to_str()
        .map_err(|_| io::ErrorKind::InvalidInput)?;
    Ok(Path::new(dir).join(format!("lt-hub-{}-{}.sock", info.dev(), info.ino())))
}
pub struct Guard(PathBuf);
impl Drop for Guard {
    fn drop(&mut self) {
        let _ = fs::remove_file(&self.0);
    }
}

pub fn listen(root: &str) -> io::Result<(UnixListener, Guard)> {
    let expected = fs::symlink_metadata(root)?;
    // Borrow the inherited descriptor without closing it; its lifetime holds the flock.
    let info = io::stdin().as_raw_fd();
    let mut stat = unsafe { mem::zeroed::<libc::stat>() };
    if !expected.is_dir()
        || unsafe { libc::fstat(info, &mut stat) } != 0
        || expected.dev() != stat.st_dev as u64
        || expected.ino() != stat.st_ino
        || unsafe { libc::flock(info, libc::LOCK_EX | libc::LOCK_NB) } != 0
        || unsafe { libc::fcntl(info, libc::F_SETFD, libc::FD_CLOEXEC) } != 0
    {
        return Err(io::ErrorKind::PermissionDenied.into());
    }
    let path = socket_name(&expected)?;
    if let Ok(st) = fs::symlink_metadata(&path) {
        if !st.file_type().is_socket() || st.uid() != expected.uid() {
            return Err(io::ErrorKind::PermissionDenied.into());
        }
        fs::remove_file(&path)?;
    }
    let listener = UnixListener::bind(&path)?;
    let guard = Guard(path);
    fs::set_permissions(&guard.0, Permissions::from_mode(0o600))?;
    Ok((listener, guard))
}

fn same_binary(a: &Path, b: &Path) -> io::Result<bool> {
    if a == b {
        return Ok(true);
    }
    let mut left = File::open(a)?;
    let mut right = File::open(b)?;
    if left.metadata()?.len() != right.metadata()?.len() {
        return Ok(false);
    }
    let (mut x, mut y) = ([0; 32768], [0; 32768]);
    loop {
        let n = left.read(&mut x)?;
        if n == 0 {
            return Ok(true);
        }
        right.read_exact(&mut y[..n])?;
        if x[..n] != y[..n] {
            return Ok(false);
        }
    }
}
#[derive(PartialEq)]
enum Peer {
    Editor,
    Cli,
}
fn identity(fd: RawFd) -> Option<Peer> {
    let (mut uid, mut gid, mut pid) = (0, 0, 0i32);
    let mut len = mem::size_of_val(&pid) as libc::socklen_t;
    let mut name = [0i8; 4096];
    let path = unsafe {
        if libc::getpeereid(fd, &mut uid, &mut gid) != 0
            || uid != libc::getuid()
            || libc::getsockopt(
                fd,
                libc::SOL_LOCAL,
                libc::LOCAL_PEERPID,
                (&mut pid as *mut i32).cast(),
                &mut len,
            ) != 0
            || pid <= 0
            || libc::proc_pidpath(pid, name.as_mut_ptr().cast(), name.len() as u32) <= 0
        {
            return None;
        }
        Path::new(CStr::from_ptr(name.as_ptr()).to_str().ok()?)
    };
    let me = env::current_exe().ok()?.canonicalize().ok()?;
    let (target, kind) = match path.file_name()?.to_str()? {
        "LightningTextAI" => (me, Peer::Cli),
        "LightningText" => (
            me.parent()?.parent()?.join("MacOS/LightningText"),
            Peer::Editor,
        ),
        _ => return None,
    };
    same_binary(path, &target).ok()?.then_some(kind)
}
pub fn cli_request(opts: V) -> Res<V> {
    let denied = "AI_COLLAB_DENIED";
    let unavailable = "AI_PROVIDER_UNAVAILABLE";
    let ask = opts["op"] == "ask";
    let root = env::var("AIHUB_HOME").map_err(|_| denied)?;
    let workspace = opts["op"] == "workspace";
    let grant = env::var(if workspace {
        "AIHUB_WORKSPACE"
    } else if ask {
        "AIHUB_INPUT"
    } else {
        "AIHUB_GRANT"
    })
    .map_err(|_| denied)?;
    let dir = OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_DIRECTORY | libc::O_NOFOLLOW)
        .open(root)
        .map_err(|_| unavailable)?;
    let addr = socket_name(&dir.metadata().map_err(|_| unavailable)?).map_err(|_| denied)?;
    let mut sock = BlockingSocket::connect(addr).map_err(|_| unavailable)?;
    if identity(sock.as_raw_fd()) != Some(Peer::Cli) {
        return Err(denied.into());
    }
    let frame = json!({"action":if workspace{"workspace"}else if ask{"ask"}else{"delegate"},"request":"cli","grant":grant,"options":opts});
    let line = frame.to_string();
    if line.len() >= MAX_INPUT {
        return Err("AI_LIMIT".into());
    }
    writeln!(sock, "{line}").map_err(|_| unavailable)?;
    let mut data = Vec::new();
    io::BufReader::new(sock.take(MAX_OUTPUT as u64 + 1))
        .read_until(b'\n', &mut data)
        .map_err(|_| unavailable)?;
    if data.len() > MAX_OUTPUT {
        return Err("AI_LIMIT".into());
    }
    serde_json::from_slice(&data).map_err(|_| unavailable.into())
}

fn dispatch_cli(frame: &V, reply: Reply) -> Option<Cancel> {
    let grant = frame["grant"].as_str().unwrap_or("");
    let opts = frame["options"].clone();
    let mut send = Some(reply);
    let result = with_hub(|ws| {
        if !grant.is_empty() {
            if frame["action"] == "ask" {
                return Ok(ws.providers.ask(grant, opts, send.take().unwrap()));
            }
            if frame["action"] == "delegate" {
                if let Some(parent) = ws.providers.parent(grant) {
                    ws.delegate(&parent, opts, send.take().unwrap());
                    return Ok(None);
                }
            }
        }
        Err("AI_COLLAB_DENIED".into())
    });
    if let (Err(e), Some(cb)) = (&result, send) {
        cb(json!({"error":e}))
    }
    result.unwrap_or(None)
}
async fn cli_peer(socket: UnixStream) {
    let (r, mut w) = socket.into_split();
    let mut src = BufReader::new(r);
    let mut data = Vec::new();
    if (&mut src)
        .take(MAX_INPUT as u64 + 1)
        .read_until(b'\n', &mut data)
        .await
        .is_err()
        || data.len() > MAX_INPUT
    {
        return;
    }
    let Ok(frame) = serde_json::from_slice::<V>(&data) else {
        return;
    };
    let (send, recv) = oneshot::channel();
    if frame["action"] == "workspace" {
        let grant = frame["grant"].as_str().unwrap_or("");
        let mut reply = match crate::Workspace::workspace_cli(grant, &frame["options"]).await {
            Ok(value) => json!({"result":value}),
            Err(e) => json!({"error":e}),
        };
        reply["request"] = frame["request"].clone();
        let _ = write_frame(&mut w, &reply).await;
        return;
    }
    let cancel = dispatch_cli(
        &frame,
        Box::new(move |value| {
            let _ = send.send(value);
        }),
    );
    tokio::select! {
        res=recv=>if let Ok(mut result)=res {
            result["request"]=frame["request"].clone();
            let _=write_frame(&mut w,&result).await;
        },
        _=src.fill_buf()=>{}
    }
    if let Some(cb) = cancel {
        cb()
    }
}
async fn write_frame(w: &mut (impl AsyncWrite + Unpin), frame: &V) -> io::Result<()> {
    let mut bytes = serde_json::to_vec(frame)?;
    if bytes.len() >= MAX_OUTPUT {
        let Some(id) = frame.get("request") else {
            return Err(io::ErrorKind::InvalidData.into());
        };
        bytes = serde_json::to_vec(&json!({"request":id,"error":"AI_LIMIT"}))?;
    }
    bytes.push(10);
    w.write_all(&bytes).await
}

pub async fn editor(r: impl AsyncRead + Unpin, mut w: impl AsyncWrite + Unpin, shared: bool) {
    use futures_util::{stream::FuturesUnordered, StreamExt};
    let mut remote = FuturesUnordered::new();
    let (files, mut updates) = crate::files::Session::new();
    let mut events = subscribe();
    let mut src = BufReader::new(r);
    let mut data = Vec::new();
    loop {
        let mut bounded = (&mut src).take((MAX_INPUT + 1 - data.len()) as u64);
        tokio::select! {
            Some(mut update)=updates.recv()=>{
                update["type"]="fileUpdate".into();
                update["_host"]="local".into();
                if write_frame(&mut w,&json!({"event":update})).await.is_err(){return}
            }
            Some(response)=remote.next(),if !remote.is_empty()=>{
                if write_frame(&mut w,&response).await.is_err(){return}
            }
            event=events.recv()=>{
                let Ok(event)=event else{return};
                if write_frame(&mut w,&json!({"event":&*event})).await.is_err(){return}
            },
            bytes=bounded.read_until(b'\n',&mut data)=>{
                if !matches!(bytes,Ok(n) if n>0) || data.len()>MAX_INPUT{return}
                let frame=serde_json::from_slice::<V>(&data);
                data.clear();
                let Ok(frame)=frame else{continue};
                let (Some(action),Some(id))=(frame["action"].as_str(),frame["request"].as_str()) else{continue};
                if id.len()>128{continue}
                let stop=!shared && action=="shutdown";
                let options=frame.get("options").filter(|o|o.is_object()).cloned().unwrap_or_else(||json!({}));
                // A slow server must not block switching back to the local workspace.
                let leaving_local=action=="hostSwitch" && options["id"]!="local";
                let file=crate::files::message(action,&options);
                let result=if stop{Ok(json!({}))}
                else if file.is_some() || action=="externalSchedules" || (action=="scratchpad" && options["op"]=="sync") || action=="hostTasks" || (action=="stats" && options.get("diagnose").is_some()) || options["_host"].as_str().is_some_and(|id|id!="local") {
                    if remote.len()>=32 {Err("AI_BUSY".into())}
                    else {
                        let (action,id)=(action.to_string(),id.to_string());
                        let files=files.clone();
                        remote.push(async move {
                            let response=match file{
                                Some(m)=>match crate::hosts::destination(&options){
                                    Ok(Some(host))=>host.request(&action,options).await,
                                    Ok(None)=>files.local(m).await,
                                    Err(e)=>Err(e)
                                },
                                None=>request(&action,options).await
                            };
                            match response {
                                Ok(value)=>json!({"request":id,"result":value}),
                                Err(error)=>json!({"request":id,"error":error})
                            }
                        });
                        continue
                    }
                } else {request(action,options).await};
                if leaving_local && result.is_ok(){files.clear()}
                let reply=match result{
                    Ok(value)=>json!({"request":id,"result":value}),
                    Err(error)=>json!({"request":id,"error":error})
                };
                if write_frame(&mut w,&reply).await.is_err()||stop{return}
            }
        }
    }
}

pub(crate) fn editor_left(editors: &Cell<usize>) {
    editors.set(editors.get() - 1);
    if editors.get() == 0 {
        let _ = with_hub(|ws| {
            if ws.keep_alive {
                crate::paseo::resume(ws);
            }
            Ok(())
        });
    }
}

pub async fn serve(listener: UnixListener) {
    let count = Rc::new(Cell::new(0usize));
    // A long-running agent CLI can still be attached after the last window exits.
    let editors = Rc::new(Cell::new(0usize));
    let idle = IDLE.with(Clone::clone);
    let mut grace = Duration::from_secs(5);
    loop {
        let unused = count.get() == 0
            && !with_hub(|ws| Ok(ws.keep_alive || ws.busy())).unwrap_or(false)
            && !crate::paseo::active();
        tokio::select! {
            _=idle.notified()=>{},
            _=sleep(grace),if unused=>return,
            accepted=listener.accept()=>{
                let Ok((sock,_))=accepted else{break};
                if count.get()>=32{continue}
                let Some(peer)=identity(sock.as_raw_fd()) else{continue};
                grace=Duration::from_millis(350);
                count.set(count.get()+1);
                let count=count.clone();
                let editors=editors.clone();
                if peer==Peer::Editor { editors.set(editors.get()+1); }
                spawn_local(async move{
                    if peer==Peer::Cli{cli_peer(sock).await}
                    else{
                        let (r,w)=sock.into_split();
                        editor(r,w,true).await;
                        editor_left(&editors);
                    }
                    count.set(count.get()-1);
                    if count.get()==0 {crate::hosts::editor_idle()}
                    wake();
                });
            }
        }
    }
}
