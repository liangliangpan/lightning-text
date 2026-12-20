//! One versioned Markdown document per Hub. Only the authority assigns revisions.
//! Drafts and the selected sync destination never cross the wire.
use super::*;
use sha2::{Digest, Sha256};
const MAX: usize = 256 << 10;
const TOO_BIG: &str = "AI_PAD_LIMIT";
const CHANGED: &str = "AI_PAD_CHANGED";
fn hash(s: &str) -> String {
    Sha256::digest(s.as_bytes())
        .iter()
        .map(|b| format!("{b:02x}"))
        .collect()
}
fn body<'a>(o: &'a V, key: &str) -> Res<&'a str> {
    let s = o[key].as_str().ok_or(INVALID)?;
    if s.len() > MAX {
        return Err(TOO_BIG.into());
    }
    Ok(s)
}
fn key(o: &V, field: &str) -> Res<String> {
    let s = string(o, field, None, 128)?;
    if s.is_empty() {
        return Err(INVALID.into());
    }
    Ok(s)
}

#[derive(PartialEq, Debug)]
struct Edit<'a> {
    start: usize,
    end: usize,
    lines: &'a [&'a str],
}
// Reduce a change to disjoint line edits. Large replacements are conservative:
// trim the common ends and avoid quadratic work on untrusted input.
fn edits<'a>(base: &[&str], next: &'a [&'a str]) -> Vec<Edit<'a>> {
    let prefix = base.iter().zip(next).take_while(|(a, b)| a == b).count();
    let suffix = base[prefix..]
        .iter()
        .rev()
        .zip(next[prefix..].iter().rev())
        .take_while(|(a, b)| a == b)
        .count();
    let a = &base[prefix..base.len() - suffix];
    let b = &next[prefix..next.len() - suffix];
    if a.is_empty() && b.is_empty() {
        return vec![];
    }
    if a.is_empty() || b.is_empty() || (a.len() + 1) * (b.len() + 1) > 250_000 {
        return vec![Edit {
            start: prefix,
            end: prefix + a.len(),
            lines: b,
        }];
    }
    let w = b.len() + 1;
    let mut lcs = vec![0u16; (a.len() + 1) * w];
    for i in (0..a.len()).rev() {
        for j in (0..b.len()).rev() {
            let k = i * w + j;
            lcs[k] = if a[i] == b[j] {
                1 + lcs[k + w + 1]
            } else {
                lcs[k + w].max(lcs[k + 1])
            }
        }
    }
    let (mut i, mut j) = (0, 0);
    let mut out = Vec::new();
    while i < a.len() || j < b.len() {
        if i < a.len() && j < b.len() && a[i] == b[j] {
            i += 1;
            j += 1;
            continue;
        }
        let (start, from) = (i, j);
        while i < a.len() || j < b.len() {
            if i < a.len() && j < b.len() && a[i] == b[j] {
                break;
            }
            let k = i * w + j;
            if j == b.len() || (i < a.len() && lcs[k + w] >= lcs[k + 1]) {
                i += 1
            } else {
                j += 1
            }
        }
        out.push(Edit {
            start: prefix + start,
            end: prefix + i,
            lines: &b[from..j],
        });
    }
    out
}
fn merge(base: &str, local: &str, server: &str) -> Option<String> {
    if local == server || server == base {
        return Some(local.into());
    }
    if local == base {
        return Some(server.into());
    }
    if let (Some(a), Some(b)) = (server.strip_prefix(base), local.strip_prefix(base)) {
        let gap = if a.ends_with('\n') || b.starts_with('\n') {
            ""
        } else {
            "\n"
        };
        return Some(format!("{server}{gap}{b}"));
    }
    let lines = |s: &str| s.bytes().filter(|&c| c == b'\n').count();
    if [base, local, server].iter().any(|s| lines(s) > 16000) {
        return None;
    }
    let original = base.split('\n').collect::<Vec<_>>();
    let left = local.split('\n').collect::<Vec<_>>();
    let right = server.split('\n').collect::<Vec<_>>();
    let mut changes = edits(&original, &right);
    changes.extend(edits(&original, &left));
    changes.sort_by_key(|e| (e.start, e.end));
    changes.dedup();
    let mut offset = 0;
    let mut result = Vec::new();
    let mut insertion = None;
    for e in changes {
        if e.start < offset
            || (e.start == e.end && insertion == Some(e.start) && e.start != original.len())
        {
            return None;
        }
        result.extend_from_slice(&original[offset..e.start]);
        result.extend_from_slice(e.lines);
        offset = e.end;
        insertion = (e.start == e.end).then_some(e.start);
    }
    result.extend_from_slice(&original[offset..]);
    Some(result.join("\n"))
}
impl Workspace {
    pub(crate) fn pad_book(&self) -> Res<String> {
        let mut rows = self.store.run("SELECT book FROM scratchpad", [])?;
        if let Some(r) = rows.pop() {
            return key(&r, "book");
        }
        let id = new_id();
        self.store.run(
            "INSERT INTO scratchpad VALUES(1,?,0,'',?,0,'','',0)",
            params![id, hash("")],
        )?;
        Ok(id)
    }
    fn pad_current(&self) -> Res<V> {
        self.store.run("SELECT book,revision,content,hash,modified AS updatedAt,author AS updatedBy FROM scratchpad",[])?.pop().ok_or_else(||MISSING.into())
    }
    pub(crate) fn pad_request(&self, o: &V, author: &str) -> Res<V> {
        let op = o["op"].as_str().ok_or(INVALID)?;
        let book = self.pad_book()?;
        if op == "get" {
            let current = self.pad_current()?;
            if o["book"] == book && o["revision"] == current["revision"] {
                return Ok(json!({"status":"same","book":book,"revision":o["revision"]}));
            }
            return Ok(json!({"status":"ok","record":current}));
        }
        if o["book"] != book {
            return Err(CHANGED.into());
        }
        match op {
            op if op.starts_with("file") => return self.pad_file(o, op),
            "history" => {
                return Ok(
                    json!({"items":self.store.run("SELECT revision,modified AS updatedAt,author AS updatedBy, substr(content,1,100) AS preview FROM scratchpad_history ORDER BY revision DESC LIMIT 30",[])?}),
                )
            }
            "snapshot" => return Ok(json!({"record":self.pad_snapshot(o)?})),
            "save" | "append" | "restore" => (),
            _ => return Err(INVALID.into()),
        }
        let id = key(o, "operationId")?;
        let device = key(o, "device")?;
        let fingerprint = hash(&o.to_string());
        let mut changed = false;
        let result = self.store.transaction(|| {
            let current = self.pad_current()?;
            let previous = self.store.run(
                "SELECT fingerprint, revision FROM scratchpad_ops WHERE op=?", [&id]
            )?.pop();
            if let Some(previous) = previous {
                if previous["fingerprint"] != fingerprint {
                    return Err(INVALID.into());
                }
                return Ok(json!({"status":"ok","record":current,
                    "acceptedRevision":previous["revision"],"duplicate":true}));
            }
            let revision = current["revision"].as_i64().ok_or(INVALID)?;
            let server = body(&current, "content")?;
            let base_rev = o["baseRevision"].as_i64()
                .filter(|r| *r>=0 && *r<=revision).ok_or(CHANGED)?;
            let conflict = || Ok(json!({"status":"conflict","record":current}));
            let content = match op {
                "restore" if base_rev != revision => return conflict(),
                "restore" => body(&self.pad_snapshot(o)?, "content")?.to_string(),
                "append" => {
                    let gap = if server.is_empty() || server.ends_with("\n\n") {
                        ""
                    } else if server.ends_with('\n') {
                        "\n"
                    } else {
                        "\n\n"
                    };
                    format!("{server}{gap}{}", body(o,"content")?)
                },
                _ => {
                    let local = body(o, "content")?;
                    if base_rev == revision {
                        local.to_string()
                    } else {
                        match merge(body(o, "base")?, local, server) {
                            Some(s) if s.len() <= MAX => s,
                            _ => return conflict(),
                        }
                    }
                }
            };
            if content.len() > MAX {
                return Err(TOO_BIG.into());
            }
            if server != content {
                let at = now();
                // Coalesce typing by one client into one-minute undo groups.
                let refs = pad_files::references(&content);
                let attachments_changed = refs != pad_files::references(server);
                let checkpoint = attachments_changed || revision==1 || op!="save" || base_rev!=revision ||
                    self.store.run(
                        "SELECT 1 FROM scratchpad WHERE device=? AND checkpoint BETWEEN ? AND ?",
                        params![device, at-60., at]
                    )?.is_empty();
                if checkpoint && revision>0 {
                    self.store.run(
                        "INSERT OR IGNORE INTO scratchpad_history
                         SELECT revision,content,modified,author FROM scratchpad", []
                    )?;
                    self.store.run(
                        "DELETE FROM scratchpad_history WHERE revision IN (
                          SELECT revision FROM (
                            SELECT revision,row_number() OVER newest n,
                                   sum(length(CAST(content AS BLOB))) OVER newest bytes
                            FROM scratchpad_history WINDOW newest AS (ORDER BY revision DESC)
                          ) WHERE n>30 OR bytes>5242880
                        )", []
                    )?;
                }
                self.store.run(
                    "UPDATE scratchpad SET content=?,hash=?,revision=revision+1,modified=?,
                     author=?,device=?,checkpoint=CASE WHEN ? THEN ? ELSE checkpoint END",
                    params![content,hash(&content),at,author,device,checkpoint,at]
                )?;
                if checkpoint || attachments_changed {
                    self.pad_references(&refs, revision, at)?;
                }
                changed = true;
            }
            let saved = self.pad_current()?;
            self.store.run(
                "INSERT INTO scratchpad_ops(op,fingerprint,revision) SELECT ?,?,revision FROM scratchpad",
                params![id,fingerprint]
            )?;
            self.store.run(
                "DELETE FROM scratchpad_ops WHERE rowid <=
                 (SELECT rowid FROM scratchpad_ops ORDER BY rowid DESC LIMIT 1 OFFSET 1024)",[]
            )?;
            Ok(json!({"status":"ok","acceptedRevision":saved["revision"],"record":saved}))
        })?;
        if changed {
            publish(
                json!({"type":"scratchpad","revision":result["record"]["revision"],"book":book}),
            )
        }
        Ok(result)
    }
    fn pad_snapshot(&self, o: &V) -> Res<V> {
        self.store.run("SELECT revision,content,modified AS updatedAt,author AS updatedBy FROM scratchpad_history WHERE revision=?",[o["revision"].as_i64().ok_or(INVALID)?])?.pop().ok_or_else(||MISSING.into())
    }
    pub(crate) fn pad_target(&self) -> Res<String> {
        Ok(self
            .store
            .run("SELECT host FROM scratchpad_target", [])?
            .pop()
            .and_then(|v| v["host"].as_str().map(String::from))
            .unwrap_or_else(|| "local".into()))
    }
    pub(crate) fn pad_cache(&self, host: &str, o: &V) -> Res<V> {
        let draft = o["draft"].as_str().unwrap_or("");
        if draft.len() > 128 {
            return Err(INVALID.into());
        }
        match o["op"].as_str() {
            Some("select") => {
                self.store.run(
                    "INSERT OR REPLACE INTO scratchpad_target VALUES(1,?)",
                    [host],
                )?;
                publish(json!({"type":"scratchpadTarget","target":host,"_host":"local"}));
            }
            Some("load") => {
                let rows=self.store.run("SELECT data,draft FROM scratchpad_cache WHERE host=? ORDER BY (draft<>'') DESC, modified DESC LIMIT 1",[host])?;
                if let Some(row) = rows.first() {
                    let mut data: V = serde_json::from_str(row["data"].as_str().ok_or(INVALID)?)
                        .map_err(|_| INVALID)?;
                    data["draft"] = row["draft"].clone();
                    return Ok(data);
                }
            }
            Some("cache") => {
                let data = &o["data"];
                if !data.is_object() {
                    return Err(INVALID.into());
                }
                body(data, "content")?;
                body(&data["base"], "content")?;
                let encoded = data.to_string();
                if encoded.len() > 3 << 20 {
                    return Err(TOO_BIG.into());
                }
                self.store.transaction(|| {
                    if draft.is_empty() {
                        if let Some(done) = o["done"].as_str() {
                            self.store.run(
                                "DELETE FROM scratchpad_cache WHERE host=? AND draft=?",
                                params![host, done],
                            )?;
                        }
                    }
                    self.store.run(
                        "INSERT OR REPLACE INTO scratchpad_cache VALUES(?,?,?,?)",
                        params![host, draft, encoded, now()],
                    )?;
                    Ok(())
                })?;
            }
            _ => return Err(INVALID.into()),
        }
        Ok(json!({}))
    }
}
