//! Private, atomic registry. Keep offers and passwords out of SQLite, UI
//! snapshots and events. Resolve every file relative to one open directory.
use super::{transport, Res, V};
use serde_json::json;
use std::{
    collections::HashSet,
    ffi::CString,
    fs::{File, OpenOptions},
    io::{Read, Write},
    os::unix::{
        fs::{MetadataExt, OpenOptionsExt},
        io::{AsRawFd, FromRawFd},
    },
};
const ERROR: &str = "AI_STORAGE_ERROR";
const FILE: &std::ffi::CStr = c"hosts.json";
const LIMIT: u64 = 1 << 20;

pub(super) struct Storage(File);
impl Storage {
    pub fn open(root: &str) -> Res<Self> {
        let dir = OpenOptions::new()
            .read(true)
            .custom_flags(libc::O_DIRECTORY | libc::O_NOFOLLOW | libc::O_CLOEXEC)
            .open(root.trim_end_matches('/'))
            .map_err(|_| ERROR)?;
        let m = dir.metadata().map_err(|_| ERROR)?;
        if m.mode() & 0o077 != 0 || m.uid() != unsafe { libc::getuid() } {
            return Err(ERROR.into());
        }
        Ok(Self(dir))
    }
    pub fn load(&self) -> Res<V> {
        let fd = unsafe {
            libc::openat(
                self.0.as_raw_fd(),
                FILE.as_ptr(),
                libc::O_RDONLY | libc::O_NOFOLLOW | libc::O_CLOEXEC | libc::O_NONBLOCK,
            )
        };
        if fd < 0 {
            if std::io::Error::last_os_error().kind() == std::io::ErrorKind::NotFound {
                return Ok(json!({"version":1,"active":"local","hosts":[]}));
            }
            return Err(ERROR.into());
        }
        let file = unsafe { File::from_raw_fd(fd) };
        let m = file.metadata().map_err(|_| ERROR)?;
        if !m.is_file()
            || m.nlink() != 1
            || m.uid() != unsafe { libc::getuid() }
            || m.mode() & 0o077 != 0
            || m.len() > LIMIT
        {
            return Err(ERROR.into());
        }
        let mut bytes = Vec::new();
        file.take(LIMIT + 1)
            .read_to_end(&mut bytes)
            .map_err(|_| ERROR)?;
        let config: V = serde_json::from_slice(&bytes).map_err(|_| ERROR)?;
        if config["version"] != 1 {
            return Err(ERROR.into());
        }
        validate(&config)?;
        Ok(config)
    }
    pub fn save(&self, config: &V) -> Res<()> {
        validate(config)?;
        let bytes = serde_json::to_vec(config).map_err(|_| ERROR)?;
        if bytes.len() > LIMIT as usize {
            return Err("AI_LIMIT".into());
        }
        let name = CString::new(format!(".hosts-{}", uuid::Uuid::new_v4())).unwrap();
        let dir = self.0.as_raw_fd();
        let fd = unsafe {
            libc::openat(
                dir,
                name.as_ptr(),
                libc::O_WRONLY | libc::O_CREAT | libc::O_EXCL | libc::O_NOFOLLOW | libc::O_CLOEXEC,
                0o600 as libc::c_int,
            )
        };
        if fd < 0 {
            return Err(ERROR.into());
        }
        let mut file = unsafe { File::from_raw_fd(fd) };
        if file
            .write_all(&bytes)
            .and_then(|_| file.sync_all())
            .is_err()
            || unsafe { libc::renameat(dir, name.as_ptr(), dir, FILE.as_ptr()) } != 0
        {
            unsafe {
                libc::unlinkat(dir, name.as_ptr(), 0);
            }
            return Err(ERROR.into());
        }
        Ok(())
    }
}
fn validate(config: &V) -> Res<()> {
    let rows = config["hosts"].as_array().ok_or(ERROR)?;
    if rows.len() > 16 {
        return Err("AI_LIMIT".into());
    }
    let mut ids = HashSet::from(["local"]);
    let mut names = HashSet::from(["local".to_owned(), "本机".to_owned()]);
    let mut addresses = HashSet::new();
    for row in rows {
        let id = row["id"].as_str().ok_or(ERROR)?;
        let name = row["name"].as_str().ok_or("AI_HOST_NAME")?;
        let address = row["address"].as_str().ok_or("AI_HOST_ADDRESS")?;
        let password = row["password"].as_str().ok_or("AI_HOST_AUTH")?;
        if uuid::Uuid::parse_str(id).is_err() || !ids.insert(id) {
            return Err(ERROR.into());
        }
        if name.is_empty()
            || name.trim() != name
            || name.chars().count() > 64
            || name.chars().any(char::is_control)
        {
            return Err("AI_HOST_NAME".into());
        }
        if !names.insert(name.to_lowercase()) || !addresses.insert(address) {
            return Err("AI_HOST_DUPLICATE".into());
        }
        if password.len() > 4096 || address.len() > 32768 {
            return Err("AI_LIMIT".into());
        }
        transport::validate(address)?;
    }
    if !config["active"].as_str().is_some_and(|id| ids.contains(id)) {
        return Err(ERROR.into());
    }
    Ok(())
}
