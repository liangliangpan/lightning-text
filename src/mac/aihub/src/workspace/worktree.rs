// A chat's checkout is independent of its project and the provider process.
// Only a live turn can bind its own chat through the CLI. Never run Git on
// startup, listing or state refresh, and never change files in a checkout.
use super::*;
use std::os::unix::fs::MetadataExt;
use tokio::process::Command;

const INVALID_TREE: &str = "Expected an existing Git worktree root of this project";
const LOST: &str = "AI_WORKTREE_MISSING";

pub(super) fn mentioned(text: &str) -> bool {
    let lower = text.to_ascii_lowercase();
    [
        "worktree",
        "work tree",
        "work-tree",
        "工作树",
        "工作区绑定",
        "aihub workspace",
    ]
    .iter()
    .any(|needle| lower.contains(needle))
}
pub(super) fn hint(text: &str, session: &V) -> bool {
    mentioned(text)
        && session["projectDir"]
            .as_str()
            .is_some_and(crate::providers::git_project)
}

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

async fn registered(project: &str) -> Res<Vec<u8>> {
    git(project, &["worktree", "list", "--porcelain", "-z"]).await
}

fn contains_checkout(list: &[u8], target: &str) -> bool {
    list.split(|b| *b == 0)
        .any(|line| line.strip_prefix(b"worktree ") == Some(target.as_bytes()))
}

async fn verify(project: &str, target: &str) -> Res<String> {
    let stamp = identity(target)?;
    if !contains_checkout(&registered(project).await?, target) {
        return Err(INVALID_TREE.into());
    }
    verify_root(project, target).await?;
    Ok(stamp)
}

async fn verify_root(project: &str, target: &str) -> Res<()> {
    let common = ["rev-parse", "--path-format=absolute", "--git-common-dir"];
    if git(project, &common).await? != git(target, &common).await?
        || git(target, &["rev-parse", "--show-toplevel"]).await? != format!("{target}\n").as_bytes()
    {
        return Err(INVALID_TREE.into());
    }
    Ok(())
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
            if op != "status" {
                if let Some(t) = ws.turns.get_mut(&id) {
                    t.skip_checkout = true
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

// An explicit request to keep the current view wins over automatic selection.
pub(super) fn keep_binding(text: &str) -> bool {
    let text = text.to_ascii_lowercase();
    [
        "不要绑定",
        "不用绑定",
        "无需绑定",
        "别绑定",
        "不要切换",
        "不用切换",
        "不要自动",
        "不要改",
        "仅创建",
        "只创建",
        "保持当前",
        "取消绑定",
        "解除绑定",
        "do not bind",
        "don't bind",
        "without binding",
        "no bind",
        "do not switch",
        "don't switch",
        "only create",
    ]
    .iter()
    .any(|s| text.contains(s))
}

// Bound per-turn storage and lookup cost even on long-running agent tasks.
pub(super) const MAX_CHECKOUTS: usize = 16;

// Parse literal destinations from successful tool records only. Never
// execute shell text. Accept a chain only when every add can be identified.
fn add_paths(cmd: &str, cwd: &Path) -> Option<Vec<PathBuf>> {
    let shell = shlex::split(cmd)?;
    let script = match shell.as_slice() {
        [sh, flag, body]
            if matches!(sh.rsplit('/').next()?, "bash" | "zsh" | "sh")
                && matches!(flag.as_str(), "-c" | "-lc") =>
        {
            body.as_str()
        }
        _ => cmd,
    };
    let script = script.trim();
    let strict = script
        .strip_prefix("set -e\n")
        .or_else(|| script.strip_prefix("set -e;"));
    let script = strict.unwrap_or(script).trim();
    let count = script.matches("worktree add").count();
    if !(1..=MAX_CHECKOUTS).contains(&count) || script.contains("||") {
        return None;
    }
    if count == 1 {
        return Some(vec![add_path(script, cwd)?]);
    }
    let mut base = cwd.to_owned();
    let mut paths = Vec::new();
    for line in script.lines().map(str::trim).filter(|s| !s.is_empty()) {
        if strict.is_none() && line != script {
            return None;
        }
        for part in line.split("&&").map(str::trim) {
            if part.starts_with("cd ") {
                let args = shlex::split(part)?;
                if args.len() != 2
                    || args[1].starts_with('-')
                    || args[1].contains(['$', '~', ';', '&', '|'])
                {
                    return None;
                }
                base.push(&args[1]);
            } else {
                paths.push(add_path(part, &base)?);
            }
        }
    }
    (paths.len() == count).then_some(paths)
}

fn add_path(script: &str, cwd: &Path) -> Option<PathBuf> {
    let args = shlex::split(script)?;
    let mut it = args.iter().map(String::as_str).peekable();
    let mut base = cwd.to_owned();
    if it.peek() == Some(&"cd") {
        it.next();
        base.push(it.next()?);
        if it.next()? != "&&" {
            return None;
        }
    }
    if !matches!(
        it.next()?,
        "git" | "/usr/bin/git" | "/opt/homebrew/bin/git" | "/usr/local/bin/git"
    ) {
        return None;
    }
    if it.peek() == Some(&"-C") {
        it.next();
        base.push(it.next()?);
    }
    if it.next()? != "worktree" || it.next()? != "add" {
        return None;
    }
    let path = loop {
        match it.next()? {
            "-b" | "-B" | "--reason" => {
                it.next()?;
            }
            "--detach" | "-d" | "--force" | "-f" | "-q" | "--quiet" | "--lock" | "--track"
            | "--no-track" => (),
            "--" => break it.next()?,
            opt if opt.starts_with('-') => return None,
            path => break path,
        }
    };
    if path.is_empty() || path.contains(['$', '~', '|', ';', '&', '*', '?', '<', '>']) {
        return None;
    }
    Some(base.join(path))
}

pub(super) fn completed_adds(item: &V, cwd: &str) -> Option<Vec<PathBuf>> {
    let d = &item["detail"];
    if item["status"] != "completed"
        || d["type"] != "shell"
        || item["metadata"]["limited"] == true
        || d["exitCode"].as_i64().is_some_and(|code| code != 0)
        || !item["error"].is_null()
    {
        return None;
    }
    let cmd = d["command"].as_str()?;
    if !cmd.contains("worktree add") {
        return None;
    }
    add_paths(cmd, Path::new(d["cwd"].as_str().unwrap_or(cwd)))
}

// One Git listing of the originating repository filters out every auxiliary
// checkout, independent of tool completion order. Verify only the sole match.
async fn select_checkout(project: &str, targets: Vec<(String, String)>) -> Res<(String, String)> {
    let list = registered(project).await?;
    let mut matches = targets
        .into_iter()
        .filter(|(path, _)| contains_checkout(&list, path));
    let (target, stamp) = matches.next().ok_or(INVALID_TREE)?;
    if matches.next().is_some() {
        return Err(INVALID_TREE.into());
    }
    verify_root(project, &target).await?;
    Ok((target, stamp))
}

impl Workspace {
    // Delay the done event only for an unbound candidate. Let explicit CLI
    // actions win, and reject stale callbacks after cancellation or a new turn.
    pub(super) fn auto_checkout(
        &self,
        id: &str,
        paths: Vec<PathBuf>,
        since: SystemTime,
        event: &V,
    ) -> bool {
        let Ok(row) = self.store.session(id) else {
            return false;
        };
        let Some(project) = row["cwd"].as_str() else {
            return false;
        };
        let mut targets = Vec::new();
        for path in paths {
            let Some(target) = path.to_str().and_then(|p| canonical_directory(p).ok()) else {
                continue;
            };
            if target == project
                || target.len() > 1024
                || target.chars().any(char::is_control)
                || Path::new(&target).starts_with(&self.profile_dir)
                || targets.iter().any(|(path, _)| *path == target)
            {
                continue;
            }
            let Ok(gitfile) = fs::symlink_metadata(Path::new(&target).join(".git")) else {
                continue;
            };
            if gitfile.is_file() && gitfile.created().is_ok_and(|t| t >= since) {
                let Ok(stamp) = identity(&target) else {
                    return false;
                };
                targets.push((target, stamp));
            }
        }
        if targets.is_empty() {
            return false;
        }
        let id = id.to_owned();
        let event = event.clone();
        let project = project.to_owned();
        let started = self.turns[&id].started;
        tokio::task::spawn_local(async move {
            let result = tokio::time::timeout(
                std::time::Duration::from_secs(5),
                select_checkout(&project, targets),
            )
            .await;
            post(move |ws| {
                let Some(t) = ws.turns.get(&id).filter(|t| t.started == started) else {
                    return;
                };
                if let Ok(Ok((target, stamp))) = result {
                    if target != row["workingDir"]
                        && !t.cancelling
                        && !t.skip_checkout
                        && identity(&target).is_ok_and(|v| v == stamp)
                        && ws
                            .store
                            .session(&id)
                            .is_ok_and(|s| s["workingDir"] == row["workingDir"])
                        && ws
                            .store
                            .move_checkout(&id, &project, &target, Some(&stamp))
                            .is_ok()
                    {
                        let _ = crate::paseo::bindings_changed(ws);
                    }
                }
                ws.receive(&id, event)
            });
        });
        true
    }
}
