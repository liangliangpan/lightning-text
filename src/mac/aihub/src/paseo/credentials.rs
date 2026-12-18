//! A remembered share grants access to every client holding its password.
//! Scope credentials to the AI Hub profile, permission and relay.
use crate::Res;
use base64::Engine;
use sha2::{Digest, Sha256};
use snow::Keypair;
use std::{
    ffi::CString,
    fs::{File, OpenOptions},
    io::{self, Read, Write},
    os::{
        fd::{AsRawFd, FromRawFd},
        unix::fs::{MetadataExt, OpenOptionsExt},
    },
};
use uuid::Uuid;

pub const ERROR: &str = "AI_PAIRING_STORAGE";
const BAD: &str = "AI_PAIRING_INVALID";
pub(super) struct Identity {
    pub server: String,
    pub pair: Keypair,
    pub password: String,
}
impl Identity {
    pub fn fresh() -> Res<Self> {
        Ok(Self {
            server: super::id(),
            pair: super::channel::keys().ok_or("AI_REMOTE_UNAVAILABLE")?,
            password: Uuid::new_v4().simple().to_string()[..16].to_string(),
        })
    }
    // Fixed-length v1, with the original directory's identity. A folder replaced
    // at the same path must not silently inherit a previous grant.
    fn encode(&self, folder: &[u8; 16]) -> Vec<u8> {
        [
            b"LT01".as_slice(),
            folder,
            self.server.as_bytes(),
            self.password.as_bytes(),
            self.pair.private.as_slice(),
            self.pair.public.as_slice(),
        ]
        .concat()
    }
    fn decode(data: &[u8], folder: &[u8; 16]) -> Res<Self> {
        if data.len() != 136 || &data[..4] != b"LT01" || &data[4..20] != folder {
            return Err(BAD.into());
        }
        let server = std::str::from_utf8(&data[20..56]).map_err(|_| BAD)?;
        if Uuid::parse_str(server).map_err(|_| BAD)?.to_string() != server
            || !data[56..72].iter().all(u8::is_ascii_hexdigit)
        {
            return Err(BAD.into());
        }
        Ok(Self {
            server: server.into(),
            password: std::str::from_utf8(&data[56..72]).map_err(|_| BAD)?.into(),
            pair: Keypair {
                private: data[72..104].to_vec(),
                public: data[104..].to_vec(),
            },
        })
    }
}

// Use a directory descriptor for every operation. A replacement directory or
// symlink must not redirect a credential write during a profile change.
pub struct PairingFile {
    dir: File,
    name: CString,
    folder: [u8; 16],
}
impl PairingFile {
    pub fn new(root: &str, full: bool, relay: &str) -> Res<Self> {
        let dir = OpenOptions::new()
            .read(true)
            .custom_flags(libc::O_DIRECTORY | libc::O_CLOEXEC | libc::O_NOFOLLOW)
            .open(root.trim_end_matches('/'))
            .map_err(|_| ERROR)?;
        let m = dir.metadata().map_err(|_| ERROR)?;
        if m.uid() != unsafe { libc::getuid() } || m.mode() & 0o077 != 0 {
            return Err(ERROR.into());
        }
        let mut folder = [0u8; 16];
        folder[..8].copy_from_slice(&m.dev().to_be_bytes());
        folder[8..].copy_from_slice(&m.ino().to_be_bytes());
        let scope = Sha256::digest(format!("allProjects\0{full}\0{relay}"));
        let name = CString::new(format!(
            "paseo-{}.bin",
            super::URL_SAFE_NO_PAD.encode(scope)
        ))
        .map_err(|_| ERROR)?;
        Ok(Self { dir, name, folder })
    }
    // Detect corruption and mixing up grants. File permissions protect the secret.
    fn checksum(&self, bytes: &[u8]) -> [u8; 32] {
        Sha256::new()
            .chain_update(self.name.as_bytes())
            .chain_update(bytes)
            .finalize()
            .into()
    }
    fn open(&self) -> Res<Option<File>> {
        let fd = unsafe {
            libc::openat(
                self.dir.as_raw_fd(),
                self.name.as_ptr(),
                libc::O_RDONLY | libc::O_NOFOLLOW | libc::O_NONBLOCK | libc::O_CLOEXEC,
            )
        };
        if fd < 0 {
            return if io::Error::last_os_error().kind() == io::ErrorKind::NotFound {
                Ok(None)
            } else {
                Err(ERROR.into())
            };
        }
        let file = unsafe { File::from_raw_fd(fd) };
        let m = file.metadata().map_err(|_| ERROR)?;
        if !m.is_file()
            || m.nlink() != 1
            || m.uid() != unsafe { libc::getuid() }
            || m.mode() & 0o077 != 0
        {
            return Err(ERROR.into());
        }
        Ok(Some(file))
    }
    pub fn load(&self) -> Res<Option<Identity>> {
        let Some(mut file) = self.open()? else {
            return Ok(None);
        };
        let mut data = [0u8; 136 + 32];
        if file.metadata().map_err(|_| ERROR)?.len() != data.len() as u64 {
            return Err(BAD.into());
        }
        file.read_exact(&mut data).map_err(|_| ERROR)?;
        if self.checksum(&data[..136]) != data[136..] {
            return Err(BAD.into());
        }
        Identity::decode(&data[..136], &self.folder).map(Some)
    }
    pub fn load_or_create(&self) -> Res<(Identity, bool)> {
        if let Some(identity) = self.load()? {
            return Ok((identity, true));
        }
        let identity = Identity::fresh()?;
        let mut data = identity.encode(&self.folder);
        data.extend_from_slice(&self.checksum(&data));
        let dir = self.dir.as_raw_fd();
        let tmp = CString::new(format!(".paseo-{}.tmp", Uuid::new_v4())).map_err(|_| ERROR)?;
        let fd = unsafe {
            libc::openat(
                dir,
                tmp.as_ptr(),
                libc::O_WRONLY | libc::O_CREAT | libc::O_EXCL | libc::O_NOFOLLOW | libc::O_CLOEXEC,
                0o600 as libc::c_int,
            )
        };
        if fd < 0 {
            return Err(ERROR.into());
        }
        let mut file = unsafe { File::from_raw_fd(fd) };
        if file.write_all(&data).and_then(|_| file.sync_all()).is_err()
            || unsafe {
                libc::renameatx_np(
                    dir,
                    tmp.as_ptr(),
                    dir,
                    self.name.as_ptr(),
                    libc::RENAME_EXCL,
                )
            } != 0
        {
            unsafe { libc::unlinkat(dir, tmp.as_ptr(), 0) };
            return Err(ERROR.into());
        }
        Ok((identity, false))
    }
    pub fn forget(&self) -> Res<bool> {
        if self.open()?.is_none() {
            return Ok(false);
        }
        if unsafe { libc::unlinkat(self.dir.as_raw_fd(), self.name.as_ptr(), 0) } != 0 {
            return Err(ERROR.into());
        }
        Ok(true)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs::{self, Permissions};
    use std::os::unix::fs::{symlink, DirBuilderExt, PermissionsExt};
    use std::path::PathBuf;
    struct Fixture(PathBuf);
    impl Fixture {
        fn new() -> Self {
            let root = std::env::temp_dir().join(format!("lt-pair-{}", Uuid::new_v4()));
            fs::DirBuilder::new().mode(0o700).create(&root).unwrap();
            Self(root)
        }
        fn grant(&self, full: bool, addr: &str) -> PairingFile {
            PairingFile::new(self.0.to_str().unwrap(), full, addr).unwrap()
        }
        fn path(&self, g: &PairingFile) -> PathBuf {
            self.0.join(g.name.to_str().unwrap())
        }
    }
    impl Drop for Fixture {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }
    #[test]
    fn private_scoped_reconnect_and_revocation() {
        let root = Fixture::new();
        let full = root.grant(true, "relay");
        assert!(full.load().unwrap().is_none());
        let (old, reused) = full.load_or_create().unwrap();
        assert!(!reused);
        let path = root.path(&full);
        assert_eq!(fs::metadata(&path).unwrap().mode() & 0o777, 0o600);
        let (next, reused) = root.grant(true, "relay").load_or_create().unwrap();
        assert!(
            reused
                && old.server == next.server
                && old.password == next.password
                && old.pair.public == next.pair.public
                && old.pair.private == next.pair.private
        );
        for unused in [root.grant(false, "relay"), root.grant(true, "other")] {
            assert!(unused.load().unwrap().is_none());
            fs::copy(&path, root.path(&unused)).unwrap();
            assert!(unused.load_or_create().is_err());
            assert!(unused.forget().unwrap());
        }
        let other = Fixture::new();
        fs::copy(&path, other.path(&full)).unwrap();
        assert!(other.grant(true, "relay").load().is_err());
        assert!(full.forget().unwrap());
        assert!(!full.forget().unwrap());
        assert!(!path.exists());
    }
    #[test]
    fn reject_unsafe_or_damaged_credentials_without_overwriting() {
        let root = Fixture::new();
        let grant = root.grant(true, "relay");
        grant.load_or_create().unwrap();
        let path = root.path(&grant);
        let alias = root.0.join("alias");
        fs::hard_link(&path, &alias).unwrap();
        assert!(grant.load_or_create().is_err() && grant.forget().is_err());
        fs::remove_file(&alias).unwrap();
        fs::set_permissions(&path, Permissions::from_mode(0o644)).unwrap();
        assert!(grant.load().is_err());
        fs::set_permissions(&path, Permissions::from_mode(0o600)).unwrap();
        let mut bytes = fs::read(&path).unwrap();
        bytes[90] ^= 1;
        for broken in [&bytes[..], &bytes[..38]] {
            fs::write(&path, broken).unwrap();
            assert!(grant.load_or_create().is_err());
            assert!(fs::read(&path).unwrap() == broken);
        }
        fs::rename(&path, &alias).unwrap();
        symlink(&alias, &path).unwrap();
        assert!(grant.load_or_create().is_err() && grant.forget().is_err());
        assert!(alias.exists());
    }
}
