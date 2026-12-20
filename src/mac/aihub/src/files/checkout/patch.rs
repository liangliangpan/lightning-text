//! Paths come from the NUL-terminated raw records. Do not guess where a
//! quoted or renamed path ends by splitting a printable diff header.
use super::{Res, Target, FAILED, LARGE, V};
use serde_json::json;
use std::{io::Read, path::Path};

const MAX_FILES: usize = 512;
const MAX_LINES: usize = 20_000;
const PER_FILE: usize = 384 * 1024;

fn entry(path: &str, kind: &str) -> V {
    json!({"path":path, "isNew":kind=="A","isDeleted":kind=="D",
           "additions":0,"deletions":0,"hunks":[],"status":"ok"})
}
fn range(s: &str) -> Option<(usize, usize)> {
    let (start, count) = s.split_once(',').unwrap_or((s, "1"));
    Some((start.parse().ok()?, count.parse().ok()?))
}
fn hunk(line: &str) -> Option<V> {
    let (header, _) = line.strip_prefix("@@ -")?.split_once(" @@")?;
    let (old, new) = header.split_once(" +")?;
    let (a, n) = range(old)?;
    let (b, m) = range(new)?;
    Some(json!({"oldStart":a,"oldCount":n,"newStart":b,"newCount":m,
        "lines":[{"type":"header","content":format!("@@ -{header} @@")}]}))
}
fn fill(file: &mut V, patch: &str) -> Res<()> {
    if patch.len() > PER_FILE || patch.lines().take(6001).count() > 6000 {
        file["status"] = "too_large".into();
        return Ok(());
    }
    let mut hunks = vec![];
    let (mut added, mut removed) = (0, 0);
    for line in patch.lines().skip(1) {
        if line.starts_with("Binary files ") || line == "GIT binary patch" {
            file["status"] = "binary".into();
            return Ok(());
        }
        if line.starts_with("@@ ") {
            hunks.push(hunk(line).ok_or(FAILED)?);
            continue;
        }
        let Some(h) = hunks.last_mut() else { continue };
        let kind = match line.as_bytes().first() {
            Some(b'+') => {
                added += 1;
                "add"
            }
            Some(b'-') => {
                removed += 1;
                "remove"
            }
            Some(b' ') => "context",
            _ => continue,
        };
        h["lines"]
            .as_array_mut()
            .ok_or(FAILED)?
            .push(json!({"type":kind,"content":&line[1..]}));
    }
    file["additions"] = added.into();
    file["deletions"] = removed.into();
    file["hunks"] = V::Array(hunks);
    Ok(())
}

fn allowed(root: &Target, path: &str) -> bool {
    !path.is_empty()
        && !Path::new(path).is_absolute()
        && super::super::relative(&root.cwd, path).is_ok()
        && !root.cwd.join(path).starts_with(&root.private)
}

pub(super) fn parse(root: Target, raw: Vec<u8>, untracked: Vec<u8>) -> Res<Vec<V>> {
    let mut files = Vec::new();
    let mut budget = super::MAX_PATCH;
    let mut lines = MAX_LINES;
    if !raw.is_empty() {
        let end = raw.windows(2).position(|w| w == b"\0\0").ok_or(FAILED)?;
        let mut names = raw[..end].split(|b| *b == 0);
        let body = String::from_utf8_lossy(&raw[end + 2..]);
        let mut patches = body.split("\ndiff --git ");
        while let Some(meta) = names.next() {
            let header = std::str::from_utf8(meta).map_err(|_| FAILED)?;
            let kind = header
                .split_whitespace()
                .last()
                .and_then(|s| s.get(..1))
                .ok_or(FAILED)?;
            let old = names.next().ok_or(FAILED)?;
            let path = if matches!(kind, "R" | "C") {
                names.next().ok_or(FAILED)?
            } else {
                old
            };
            let patch = patches.next().ok_or(FAILED)?;
            // A type change (e.g. a file replaced by a symlink) emits two
            // patches for one raw row. Consume both to keep later paths aligned.
            if kind == "T" {
                patches.next().ok_or(FAILED)?;
                continue;
            }
            if header.starts_with(":120000 ") || header.starts_with(":000000 120000 ") {
                continue;
            }
            let (Ok(path), Ok(old)) = (std::str::from_utf8(path), std::str::from_utf8(old)) else {
                continue;
            };
            if !allowed(&root, path) || !allowed(&root, old) {
                continue;
            }
            if files.len() >= MAX_FILES {
                return Err(LARGE.into());
            }
            let mut file = entry(path, kind);
            if old != path {
                file["oldPath"] = old.into()
            }
            // Do not reveal hardlinked file contents through the diff path.
            let target = Target {
                path: path.into(),
                ..root.clone()
            };
            if kind != "D" && target.cwd.join(path).exists() && target.regular().is_err() {
                continue;
            }
            let count = patch.lines().count();
            if count > lines || patch.len() > budget {
                file["status"] = "too_large".into()
            } else {
                fill(&mut file, patch)?;
                budget -= patch.len();
                lines -= count;
            }
            files.push(file)
        }
        if patches.next().is_some() {
            return Err(FAILED.into());
        }
    }
    for name in untracked.split(|b| *b == 0) {
        let Ok(path) = std::str::from_utf8(name) else {
            continue;
        };
        if !allowed(&root, path) {
            continue;
        }
        if files.len() >= MAX_FILES {
            return Err(LARGE.into());
        }
        let target = Target {
            path: path.into(),
            ..root.clone()
        };
        let Ok((file, meta)) = target.regular() else {
            continue;
        };
        let mut f = entry(path, "A");
        if meta.len() > budget.min(PER_FILE) as u64 {
            f["status"] = "too_large".into();
        } else {
            let mut data = Vec::new();
            file.take(meta.len() + 1)
                .read_to_end(&mut data)
                .map_err(|_| FAILED)?;
            if data.len() as u64 != meta.len() {
                return Err(FAILED.into());
            }
            budget -= data.len();
            match std::str::from_utf8(&data) {
                Ok(s) if !s.contains('\0') => {
                    let n = s.lines().count();
                    if n > lines.min(6000) {
                        f["status"] = "too_large".into()
                    } else if n > 0 {
                        lines -= n;
                        let mut h = hunk(&format!("@@ -0,0 +1,{n} @@")).ok_or(FAILED)?;
                        h["lines"]
                            .as_array_mut()
                            .ok_or(FAILED)?
                            .extend(s.lines().map(|line| json!({"type":"add","content":line})));
                        f["hunks"] = json!([h]);
                        f["additions"] = n.into()
                    }
                }
                _ => f["status"] = "binary".into(),
            }
        }
        files.push(f)
    }
    files.sort_by(|a, b| a["path"].as_str().cmp(&b["path"].as_str()));
    Ok(files)
}
