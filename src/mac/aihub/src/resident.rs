//! A resident service can outlive every editor. One sleeping pipe reader
//! survives its owner, even on SIGKILL. It has no runtime, database or socket.
use std::{
    cell::RefCell,
    env, fs,
    io::{self, Read, Write},
    os::unix::{
        fs::{MetadataExt, OpenOptionsExt},
        net::UnixStream,
        process::CommandExt,
    },
    path::Path,
    process::{Command, Stdio},
    time::{Duration, Instant},
};

thread_local! {
    static STATE: RefCell<Option<(String, Option<UnixStream>)>> = const { RefCell::new(None) };
}

fn requested(root: &str) -> bool {
    ["keep-alive.enabled", "paseo-server.enabled"]
        .iter()
        .any(|name| {
            fs::symlink_metadata(Path::new(root).join(name))
                .is_ok_and(|m| m.is_file() && m.len() == 0 && m.uid() == unsafe { libc::getuid() })
        })
}

pub fn begin(root: &str) {
    STATE.with(|s| s.replace(Some((root.to_owned(), None))));
    sync()
}

pub fn sync() {
    STATE.with(|s| {
        let mut state = s.borrow_mut();
        let Some((root, guard)) = state.as_mut() else {
            return;
        };
        if !requested(root) {
            disarm(guard);
        } else if guard.is_none() {
            *guard = watch(root).ok();
        }
    });
}

fn watch(root: &str) -> io::Result<UnixStream> {
    let (tx, rx) = UnixStream::pair()?;
    // Do not inherit the directory lock (FD_CLOEXEC). Tokio reaps the reader
    // on opt-out. EOF is reserved for death of the serving process.
    tokio::process::Command::new(env::current_exe()?)
        .args([root, "--watch-resident"])
        .stdin(Stdio::from(std::os::fd::OwnedFd::from(rx)))
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()?;
    Ok(tx)
}

fn disarm(guard: &mut Option<UnixStream>) {
    if let Some(mut pipe) = guard.take() {
        let _ = pipe.write_all(&[1]);
    }
}

pub fn end() {
    if let Some((_, mut guard)) = STATE.with(|s| s.take()) {
        disarm(&mut guard);
    }
}

pub fn recover(root: &str) -> io::Result<()> {
    // Resolve the original bundle location before an atomic app replacement.
    let exe = env::current_exe()?;
    let profile = fs::symlink_metadata(root)?;
    let start = Instant::now();
    if io::stdin().read(&mut [0])? != 0 {
        return Ok(());
    }
    // Give a concurrently launched editor priority. Back off repeated crashes.
    std::thread::sleep(if start.elapsed() < Duration::from_secs(3) {
        Duration::from_secs(3)
    } else {
        Duration::from_millis(350)
    });
    let lock = fs::OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_DIRECTORY | libc::O_NOFOLLOW)
        .open(root)?;
    let info = lock.metadata()?;
    if profile.dev() != info.dev()
        || profile.ino() != info.ino()
        || info.uid() != unsafe { libc::getuid() }
        || !requested(root)
    {
        return Ok(());
    }
    // ipc::listen rechecks the descriptor and takes the same nonblocking
    // lock as the editor before touching SQLite or unlinking a stale socket.
    Err(Command::new(exe).args([root, "--serve"]).stdin(lock).exec())
}
