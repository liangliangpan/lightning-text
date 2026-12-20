//! Only local inspection. No shell, interactive prompts, external diff tools,
//! remote object fetching, index writes or user-selected git switches.
use super::{patch, Res, Target, DENIED, FAILED, LARGE, MAX_PATCH, NOT_GIT, V};
use serde_json::json;
use std::{path::Path, process::Stdio};
use tokio::{io::AsyncReadExt, process::Command, task::spawn_blocking};

pub(super) struct Repo {
    pub dir: Target,
    pub git_dir: String,
}

impl Repo {
    async fn git(&self, args: &[&str], limit: usize) -> Res<Option<Vec<u8>>> {
        let mut child = Command::new("/usr/bin/git")
            .current_dir(&self.dir.cwd)
            .env_clear()
            .env("PATH", "/usr/bin:/bin")
            .env("LC_ALL", "C")
            .env("GIT_CONFIG_NOSYSTEM", "1")
            .env("GIT_CONFIG_GLOBAL", "/dev/null")
            .env("GIT_TERMINAL_PROMPT", "0")
            .env("GIT_NO_LAZY_FETCH", "1")
            .env("GIT_ALLOW_PROTOCOL", "")
            .args([
                "--no-pager",
                "--no-optional-locks",
                "--literal-pathspecs",
                "-c",
                "core.fsmonitor=false",
                "-c",
                "core.hooksPath=/dev/null",
                "-c",
                "core.bigFileThreshold=1m",
                "-c",
                "diff.renames=true",
                "-c",
                "core.untrackedCache=false",
            ])
            .args(args)
            .stdin(Stdio::null())
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .kill_on_drop(true)
            .spawn()
            .map_err(|_| FAILED)?;
        let mut bytes = vec![];
        child
            .stdout
            .take()
            .ok_or(FAILED)?
            .take(limit as u64 + 1)
            .read_to_end(&mut bytes)
            .await
            .map_err(|_| FAILED)?;
        if bytes.len() > limit {
            return Err(LARGE.into());
        }
        let status = child.wait().await.map_err(|_| FAILED)?;
        Ok(status.success().then_some(bytes))
    }
    async fn get(&self, args: &[&str]) -> Res<Vec<u8>> {
        self.git(args, MAX_PATCH)
            .await?
            .ok_or_else(|| FAILED.into())
    }
    async fn value(&self, args: &[&str]) -> Res<Option<String>> {
        Ok(self
            .git(args, 8192)
            .await?
            .and_then(|b| String::from_utf8(b).ok())
            .map(|s| s.trim_end_matches('\n').to_owned())
            .filter(|s| !s.is_empty()))
    }
    pub async fn open(dir: Target) -> Res<Self> {
        let mut repo = Self {
            dir,
            git_dir: String::new(),
        };
        repo.dir.open(Path::new(""))?;
        let root = repo
            .value(&["rev-parse", "--show-toplevel"])
            .await?
            .ok_or(NOT_GIT)?;
        if !repo.dir.cwd.starts_with(&root) || Path::new(&root).starts_with(&repo.dir.private) {
            return Err(DENIED.into());
        }
        repo.git_dir = repo
            .value(&["rev-parse", "--absolute-git-dir"])
            .await?
            .ok_or(FAILED)?;
        if Path::new(&repo.git_dir).starts_with(&repo.dir.private) {
            return Err(DENIED.into());
        }
        // A checkout's attributes can trigger external clean/process filters
        // even for status. Refuse these drivers instead of executing them.
        if repo
            .value(&[
                "config",
                "--name-only",
                "--get-regexp",
                r"^filter\..*\.(clean|process)$",
            ])
            .await?
            .is_some()
        {
            return Err("Repository uses an external Git filter".into());
        }
        Ok(repo)
    }
    async fn commit(&self, name: &str) -> Res<Option<String>> {
        if name.is_empty()
            || name.len() > 512
            || name.starts_with('-')
            || name.contains("..")
            || name
                .chars()
                .any(|c| c.is_control() || " :~^?*[\\@{}".contains(c))
        {
            return Err("Invalid comparison branch".into());
        }
        self.value(&[
            "rev-parse",
            "--verify",
            "--end-of-options",
            &format!("{name}^{{commit}}"),
        ])
        .await
    }
    async fn base(&self) -> Res<Option<String>> {
        let refs = self
            .get(&[
                "for-each-ref",
                "--format=%(refname) %(symref)",
                "refs/remotes/origin/HEAD",
                "refs/heads/main",
                "refs/heads/master",
                "refs/remotes/origin/main",
                "refs/remotes/origin/master",
            ])
            .await?;
        let names = String::from_utf8_lossy(&refs);
        if let Some(r) = names
            .lines()
            .find_map(|s| s.strip_prefix("refs/remotes/origin/HEAD refs/remotes/"))
        {
            return Ok(Some(r.into()));
        }
        Ok([
            "remotes/origin/main",
            "heads/main",
            "remotes/origin/master",
            "heads/master",
        ]
        .iter()
        .find(|name| {
            names
                .lines()
                .any(|line| line.trim_end() == format!("refs/{name}"))
        })
        .and_then(|s| s.split_once('/'))
        .map(|(_, s)| s.into()))
    }
    pub async fn status(&self) -> Res<V> {
        let branch = self
            .value(&["symbolic-ref", "--short", "-q", "HEAD"])
            .await?;
        let base = self.base().await?;
        let dirty = !self
            .get(&[
                "status",
                "--porcelain=v1",
                "-z",
                "-unormal",
                "--ignore-submodules=all",
                "--",
                ".",
            ])
            .await?
            .is_empty();
        let remote = self.value(&["remote"]).await?.is_some();
        // Keep the exposed root scoped to the registered directory, even
        // when it is a subfolder of a larger working tree.
        Ok(
            json!({"isGit":true,"isPaseoOwnedWorktree":false,"repoRoot":self.dir.cwd,
            "worktreeRelativeCwd":"","currentBranch":branch,"isDirty":dirty,"baseRef":base,
            "comparisonBaseRef":base,"aheadBehind":null,"aheadOfOrigin":null,
            "behindOfOrigin":null,"hasRemote":remote,"remoteUrl":null,"error":null}),
        )
    }
    pub async fn diff(&self, compare: &V) -> Res<V> {
        let mode = compare["mode"].as_str().ok_or(FAILED)?;
        let head = self.commit("HEAD").await?;
        let from = match mode {
            "uncommitted" => head.clone(),
            "base" | "all" => {
                let reference = match compare["baseRef"].as_str() {
                    Some(s) => s.into(),
                    None => self.base().await?.ok_or("No comparison branch")?,
                };
                let base = self
                    .commit(&reference)
                    .await?
                    .ok_or("Comparison branch not found")?;
                Some(
                    self.value(&[
                        "merge-base",
                        &base,
                        head.as_deref().ok_or("No commits yet")?,
                    ])
                    .await?
                    .ok_or("No common commit")?,
                )
            }
            _ => return Err("Unknown comparison".into()),
        };
        let mut patch = vec![];
        if let Some(sha) = &from {
            let mut args = vec![
                "diff",
                "--no-color",
                "--no-ext-diff",
                "--no-textconv",
                "--ignore-submodules=all",
                "--relative",
                "--raw",
                "-z",
                "-p",
                "--find-renames",
                "--unified=3",
            ];
            if compare["ignoreWhitespace"] == true {
                args.push("-w")
            }
            args.push(sha);
            if mode == "base" {
                args.push(head.as_deref().ok_or(FAILED)?)
            }
            args.extend(["--", "."]);
            patch = self.get(&args).await?;
        }
        let untracked = if mode == "base" {
            vec![]
        } else {
            let mut args = vec!["ls-files", "--others", "--exclude-standard", "-z"];
            if head.is_none() {
                args.push("--cached")
            }
            args.extend(["--", "."]);
            self.get(&args).await?
        };
        let root = self.dir.clone();
        let files = spawn_blocking(move || patch::parse(root, patch, untracked))
            .await
            .map_err(|_| FAILED)??;
        let mut body = json!({"diffTooLarge":false,"error":null});
        body["files"] = V::Array(files);
        Ok(body)
    }
}
