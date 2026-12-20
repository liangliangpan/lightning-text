// A chat's checkout is independent of its project and the provider process.
// Only a live turn can bind its own chat through the CLI. Never run Git on
// startup, listing or state refresh, and never change files in a checkout.
use super::*;
use std::os::unix::fs::MetadataExt;
use tokio::process::Command;

const INVALID_TREE: &str = "Expected an existing Git worktree root of this project";
const LOST: &str = "AI_WORKTREE_MISSING";

fn identity(path: &str) -> Res<String> {
    let meta = fs::symlink_metadata(path).map_err(|_| LOST)?;
    if !meta.is_dir() || canonical_directory(path).as_deref() != Ok(path) {
        return Err(LOST.into());
    }
    Ok(format!("{}:{}", meta.dev(), meta.ino()))
}

async fn git(dir: &str, args: &[&str]) -> Res<Vec<u8>> {
    use tokio::io::AsyncReadExt;
    let mut child = Command::new("/usr/bin/git")
        .current_dir(dir)
        .env_clear()
        .env("PATH", "/usr/bin:/bin")
        .env("GIT_CONFIG_NOSYSTEM", "1")
        .env("GIT_CONFIG_GLOBAL", "/dev/null")
        .env("GIT_ALLOW_PROTOCOL", "")
        .env("GIT_TERMINAL_PROMPT", "0")
        .args([
            "--no-optional-locks",
            "-c",
            "core.fsmonitor=false",
            "-c",
            "core.hooksPath=/dev/null",
        ])
        .args(args)
        .stdin(std::process::Stdio::null())
        .stdout(std::process::Stdio::piped())
        .stderr(std::process::Stdio::null())
        .kill_on_drop(true)
        .spawn()
        .map_err(|_| INVALID_TREE)?;
    let mut out = Vec::new();
    child
        .stdout
        .take()
        .ok_or(INVALID_TREE)?
        .take(1024 * 1024)
        .read_to_end(&mut out)
        .await
        .map_err(|_| INVALID_TREE)?;
    if out.len() >= 1024 * 1024 || !child.wait().await.is_ok_and(|s| s.success()) {
        return Err(INVALID_TREE.into());
    }
    Ok(out)
}

async fn verify(project: &str, target: &str) -> Res<String> {
    let stamp = identity(target)?;
    let list = git(project, &["worktree", "list", "--porcelain", "-z"]).await?;
    if !list
        .split(|b| *b == 0)
        .any(|line| line.strip_prefix(b"worktree ") == Some(target.as_bytes()))
    {
        return Err(INVALID_TREE.into());
    }
    let common = ["rev-parse", "--path-format=absolute", "--git-common-dir"];
    if git(project, &common).await? != git(target, &common).await?
        || git(target, &["rev-parse", "--show-toplevel"]).await? != format!("{target}\n").as_bytes()
    {
        return Err(INVALID_TREE.into());
    }
    Ok(stamp)
}

impl Store {
    // Forking, opening another agent from the phone or spawning a worker
    // inherits the checkout without changing an existing provider's cwd.
    pub(crate) fn inherit_checkout(&self, source: &str, id: &str) -> Res<()> {
        self.run("INSERT INTO paseo_bindings(sessionId,workspaceId,previous)
            SELECT ?,b.workspaceId,b.previous FROM paseo_bindings b JOIN paseo_spaces w ON w.id=b.workspaceId
            WHERE b.sessionId=? AND w.worktree IS NOT NULL",params![id,source])?;
        self.run(
            "UPDATE sessions SET launchDir=(SELECT CASE WHEN sessions.nativeId IS NOT NULL
             THEN src.harnessCwd ELSE src.workingDir END FROM chat_paths src WHERE src.id=?)
             WHERE id=? AND EXISTS(SELECT 1 FROM paseo_bindings WHERE sessionId=?)",
            params![source, id, id],
        )?;
        Ok(())
    }

    pub(super) fn move_checkout(
        &self,
        id: &str,
        project: &str,
        path: &str,
        stamp: Option<&str>,
    ) -> Res<()> {
        self.transaction(|| {
            let current = self.run(
                "SELECT b.workspaceId, b.previous, w.worktree FROM paseo_bindings b
                 JOIN paseo_spaces w ON w.id=b.workspaceId WHERE b.sessionId=?", [id],
            )?;
            let row = current.first().unwrap_or(&V::Null);
            // Preserve the original non-worktree workspace across A → B → reset.
            let prior = if row["worktree"].is_string() {
                row["previous"].as_str()
            } else {
                row["workspaceId"].as_str()
            };
            if row["worktree"] == path {
                return Ok(());
            }
            self.run("DELETE FROM paseo_bindings WHERE sessionId=?", [id])?;
            if let Some(stamp) = stamp {
                let title = Path::new(path).file_name().and_then(|s|s.to_str()).ok_or(INVALID_TREE)?;
                self.run(
                    "INSERT OR IGNORE INTO paseo_spaces(id,cwd,title,worktree,identity) VALUES(?,?,?,?,?)",
                    params![format!("wks_{}", new_id()), project, title, path, stamp],
                )?;
                let dest = self.run(
                    "SELECT id FROM paseo_spaces WHERE cwd=? AND worktree=? AND identity=?",
                    params![project, path, stamp],
                )?;
                let target = dest.first().and_then(|v|v["id"].as_str()).ok_or(LOST)?;
                self.run(
                    "INSERT INTO paseo_bindings(sessionId,workspaceId,previous) VALUES(?,?,?)",
                    params![id, target, prior],
                )?;
            } else if let Some(previous) = prior {
                self.run("INSERT INTO paseo_bindings(sessionId,workspaceId) VALUES(?,?)", params![id, previous])?;
            }
            Ok(())
        })
    }
}

impl Workspace {
    pub(crate) fn validate_file_root(&self, path: &str) -> Res<()> {
        let rows=self.store.run(
            "SELECT identity FROM paseo_spaces WHERE worktree=? AND cwd NOT IN (SELECT cwd FROM removed_projects)",[path])?;
        if rows.is_empty() {
            return self.validate_directory(path);
        }
        let key = identity(path)?;
        if rows.iter().all(|r| r["identity"] == key) {
            Ok(())
        } else {
            Err(LOST.into())
        }
    }

    pub(crate) fn check_checkout(&self, session: &V) -> Res<()> {
        if session["workingDir"] != session["cwd"] {
            self.validate_file_root(session["workingDir"].as_str().ok_or(LOST)?)?;
        }
        Ok(())
    }

    pub(crate) async fn workspace_cli(grant: &str, opts: &V) -> Res<V> {
        let op = opts["action"].as_str().ok_or(INVALID)?;
        let caller = |ws: &mut Workspace| {
            ws.providers
                .workspace_caller(grant, op != "status")
                .ok_or_else(|| DENIED.to_owned())
        };
        let (id, row) = crate::with_hub(|ws| {
            let id = caller(ws)?;
            let row = ws.store.session(&id)?;
            Ok((id, row))
        })?;
        let project = row["cwd"].as_str().ok_or(DIRECTORY)?;
        let path = match op {
            "status" => row["workingDir"].as_str().ok_or(DIRECTORY)?.to_owned(),
            "reset" => project.to_owned(),
            "bind" => canonical_directory(opts["path"].as_str().ok_or(INVALID)?)?,
            _ => return Err(INVALID.into()),
        };
        let stamp = if op == "bind" && path != project {
            if path.chars().any(char::is_control) || path.len() > 1024 {
                return Err(INVALID_TREE.into());
            }
            Some(
                tokio::time::timeout(std::time::Duration::from_secs(5), verify(project, &path))
                    .await
                    .map_err(|_| INVALID_TREE)??,
            )
        } else {
            None
        };
        crate::with_hub(|ws| {
            if caller(ws)? != id || ws.store.session(&id)?["workingDir"] != row["workingDir"] {
                return Err(BUSY.into());
            }
            if let Some(key) = &stamp {
                if identity(&path)? != *key || Path::new(&path).starts_with(&ws.profile_dir) {
                    return Err(INVALID_TREE.into());
                }
            }
            if op != "status" && row["workingDir"] != path {
                ws.store
                    .move_checkout(&id, project, &path, stamp.as_deref())?;
                crate::paseo::bindings_changed(ws)?;
                ws.changed();
            }
            Ok(
                json!({"projectDir":project,"harnessCwd":row["harnessCwd"],"workingDir":path,"bound":path!=project}),
            )
        })
    }
}
