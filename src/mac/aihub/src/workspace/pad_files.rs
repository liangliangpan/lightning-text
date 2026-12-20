//! Content-addressed attachments. The primary owns bytes and history. A
//! partial upload reserves its entire quota, and cannot be read until verified.
use super::*;
use base64::{engine::general_purpose::STANDARD as B64, Engine};
use sha2::{Digest, Sha256};
use std::io::{Read, Seek, SeekFrom, Write};

const IO: &str = "AI_STORAGE_ERROR";
const QUOTA: &str = "AI_FILE_QUOTA";
const CHUNK: usize = 256 << 10;
const MIB: u64 = 1 << 20;
fn digest(s: &str) -> bool {
    s.len() == 64
        && s.bytes()
            .all(|b| b.is_ascii_hexdigit() && !b.is_ascii_uppercase())
}

pub(super) fn references(text: &str) -> HashSet<&str> {
    text.split("attachment://")
        .skip(1)
        .filter_map(|s| s.get(..64))
        .filter(|s| digest(s))
        .collect()
}

impl Workspace {
    // Revision 0 represents the live note. Move its references to the new
    // checkpoint inside the same transaction that saves and prunes history.
    pub(super) fn pad_references(&self, refs: &HashSet<&str>, rev: i64, at: f64) -> Res<()> {
        if rev > 0 {
            self.store
                .run("UPDATE pad_refs SET rev=? WHERE rev=0", [rev])?;
        }
        self.store.run(
            "DELETE FROM pad_refs WHERE rev NOT IN (SELECT revision FROM scratchpad_history)",
            [],
        )?;
        for id in refs {
            self.store
                .run("INSERT OR IGNORE INTO pad_refs VALUES(?,0)", [id])?;
        }
        self.store.run("UPDATE pad_files SET unused=0 WHERE unused>0 AND digest IN (SELECT digest FROM pad_refs)",[])?;
        self.store.run("UPDATE pad_files SET unused=? WHERE unused=0 AND digest NOT IN (SELECT digest FROM pad_refs)",[at])?;
        Ok(())
    }

    fn pad_dir(&self) -> Res<PathBuf> {
        let dir = Path::new(&self.profile_dir).join("scratchpad-files");
        if let Err(e) = DirBuilder::new().mode(0o700).create(&dir) {
            if e.kind() != std::io::ErrorKind::AlreadyExists {
                return Err(IO.into());
            }
        }
        if !dir.symlink_metadata().is_ok_and(|m| m.is_dir()) {
            return Err(IO.into());
        }
        Ok(dir)
    }

    fn file_limits(&self) -> Res<V> {
        Ok(self
            .store
            .run("SELECT singleMiB,totalMiB,days FROM pad_limits", [])?
            .pop()
            .unwrap_or_else(|| json!({"singleMiB":50,"totalMiB":1024,"days":7})))
    }
    fn file_usage(&self, mut limits: V) -> Res<V> {
        let stats=self.store.run("SELECT count(*) AS files,coalesce(sum(bytes+length(thumb)),0) AS used,
            coalesce(sum(CASE WHEN unused>0 THEN bytes+length(thumb) ELSE 0 END),0) AS unlinked FROM pad_files",[])?.pop().ok_or(IO)?;
        limits["stats"] = stats;
        Ok(limits)
    }

    // Opportunistic collection. No timer or directory scan on app startup.
    fn collect_files(&self, days: u64) -> Res<()> {
        let before = now()
            - if days == 0 {
                3600.
            } else {
                86400. * days as f64
            };
        let expired=self.store.run("SELECT digest FROM pad_files WHERE unused>0 AND unused<? AND digest NOT IN (SELECT digest FROM pad_refs)",[before])?;
        if !expired.is_empty() {
            let dir = self.pad_dir()?;
            for row in expired {
                let id = row["digest"].as_str().filter(|s| digest(s)).ok_or(IO)?;
                if let Err(e) = fs::remove_file(dir.join(id)) {
                    if e.kind() != std::io::ErrorKind::NotFound {
                        return Err(IO.into());
                    }
                }
                self.store
                    .run("DELETE FROM pad_files WHERE digest=?", [id])?;
            }
        }
        Ok(())
    }

    pub(crate) fn pad_file_settings(&self, o: &V) -> Res<V> {
        if let Some(l) = o.get("limits") {
            let single = l["singleMiB"]
                .as_u64()
                .filter(|n| (1..=200).contains(n))
                .ok_or(INVALID)?;
            let total = l["totalMiB"]
                .as_u64()
                .filter(|n| (single..=102400).contains(n))
                .ok_or(INVALID)?;
            let days = l["days"]
                .as_u64()
                .filter(|n| (1..=365).contains(n))
                .ok_or(INVALID)?;
            self.store.run(
                "INSERT OR REPLACE INTO pad_limits VALUES(1,?,?,?)",
                params![single, total, days],
            )?;
        }
        let limits = self.file_limits()?;
        self.collect_files(if o["clean"] == true {
            0
        } else {
            limits["days"].as_u64().ok_or(IO)?
        })?;
        self.file_usage(limits)
    }

    pub(super) fn pad_file(&self, o: &V, op: &str) -> Res<V> {
        if op == "fileUsage" {
            return self.file_usage(self.file_limits()?);
        }
        let id = o["digest"].as_str().filter(|s| digest(s)).ok_or(INVALID)?;
        if op == "fileInfo" {
            return self
                .store
                .run(
                    "SELECT bytes,thumb FROM pad_files WHERE digest=? AND ready=1",
                    [id],
                )?
                .pop()
                .ok_or_else(|| MISSING.into());
        }
        if op == "fileBegin" {
            let size = o["bytes"].as_u64().ok_or(INVALID)?;
            let limits = self.file_limits()?;
            if size > limits["singleMiB"].as_u64().ok_or(IO)? * MIB {
                return Err("AI_FILE_SIZE".into());
            }
            self.collect_files(limits["days"].as_u64().ok_or(IO)?)?;
            if self
                .store
                .run("SELECT 1 FROM pad_files WHERE digest=?", [id])?
                .is_empty()
            {
                let thumb = o["thumb"].as_str().unwrap_or_default();
                if !thumb.is_empty()
                    && (thumb.len() > 180000
                        || !B64
                            .decode(thumb)
                            .is_ok_and(|v| v.starts_with(&[255, 216, 255])))
                {
                    return Err(INVALID.into());
                }
                let usage = self.file_usage(limits)?;
                let stats = &usage["stats"];
                if stats["files"].as_u64().ok_or(IO)? >= 4096
                    || stats["used"].as_u64().ok_or(IO)? + size + thumb.len() as u64
                        > usage["totalMiB"].as_u64().ok_or(IO)? * MIB
                {
                    return Err(QUOTA.into());
                }
                self.store.run(
                    "INSERT INTO pad_files VALUES(?,?,0,?,?)",
                    params![id, size, thumb, now()],
                )?;
            }
        }
        let row = self
            .store
            .run("SELECT bytes,ready FROM pad_files WHERE digest=?", [id])?
            .pop()
            .ok_or(MISSING)?;
        let size = row["bytes"].as_u64().ok_or(IO)?;
        let ready = row["ready"] == 1;
        let path = self.pad_dir()?.join(id);
        if ready && !path.is_file() {
            return Err(MISSING.into());
        }
        let mut file = store::private_file(&path, false)?;
        let mut pos = file.metadata().map_err(|_| IO)?.len();
        if ready && pos != size {
            return Err(IO.into());
        }
        if matches!(op, "fileRead" | "fileText") {
            if !ready {
                return Err(MISSING.into());
            }
            if op == "fileText" {
                if size > CHUNK as u64 {
                    return Err("AI_FILE_SIZE".into());
                }
                let mut text = String::new();
                file.take(size)
                    .read_to_string(&mut text)
                    .map_err(|_| INVALID)?;
                return Ok(json!({"text":text}));
            }
            let offset = o["offset"].as_u64().filter(|&n| n <= size).ok_or(INVALID)?;
            let mut buf = vec![0; (size - offset).min(CHUNK as u64) as usize];
            file.seek(SeekFrom::Start(offset))
                .and_then(|_| file.read_exact(&mut buf))
                .map_err(|_| IO)?;
            return Ok(
                json!({"data":B64.encode(&buf),"offset":offset+buf.len() as u64,"bytes":size}),
            );
        }
        if !matches!(op, "fileBegin" | "filePut") || (op == "fileBegin" && o["bytes"] != size) {
            return Err(INVALID.into());
        }
        self.store.run(
            "UPDATE pad_files SET unused=? WHERE digest=? AND unused>0",
            params![now(), id],
        )?;
        if ready {
            return Ok(json!({"offset":size,"ready":true}));
        }
        if op == "filePut" && o["offset"].as_u64().ok_or(INVALID)? == pos && pos < size {
            let b64 = o["data"]
                .as_str()
                .filter(|v| v.len() <= CHUNK * 4 / 3 + 4)
                .ok_or(INVALID)?;
            let part = B64.decode(b64).map_err(|_| INVALID)?;
            if part.is_empty() || part.len() > CHUNK || pos + part.len() as u64 > size {
                return Err(INVALID.into());
            }
            file.seek(SeekFrom::End(0))
                .and_then(|_| file.write_all(&part))
                .map_err(|_| IO)?;
            pos += part.len() as u64;
        }
        if pos == size {
            file.rewind().map_err(|_| IO)?;
            let mut hash = Sha256::new();
            let mut buf = vec![0; CHUNK];
            loop {
                let n = file.read(&mut buf).map_err(|_| IO)?;
                if n == 0 {
                    break;
                }
                hash.update(&buf[..n]);
            }
            if hash
                .finalize()
                .iter()
                .map(|b| format!("{b:02x}"))
                .collect::<String>()
                != id
            {
                drop(file);
                fs::remove_file(self.pad_dir()?.join(id)).map_err(|_| IO)?;
                self.store
                    .run("DELETE FROM pad_files WHERE digest=?", [id])?;
                return Err("AI_FILE_DIGEST".into());
            }
            file.sync_data().map_err(|_| IO)?;
            self.store.run("UPDATE pad_files SET ready=1,unused=CASE WHEN EXISTS(SELECT 1 FROM pad_refs WHERE digest=?) THEN 0 ELSE unused END WHERE digest=?",params![id,id])?;
        }
        Ok(json!({"offset":pos,"ready":pos==size}))
    }
}
