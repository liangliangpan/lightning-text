//! Profile-wide memory. The index is the only file injected automatically.
//! Resolve direct children with openat, and reject symlinks and hard links.
use super::*;
use base64::{engine::general_purpose::STANDARD, Engine};
use std::{
    collections::BTreeSet,
    ffi::CString,
    fs::{File, OpenOptions},
    io::{self, Read, Write},
    os::{
        fd::{AsRawFd, FromRawFd},
        unix::fs::{MetadataExt, OpenOptionsExt},
    },
    rc::Rc,
};
use unicode_normalization::UnicodeNormalization;
const MEMORY: &str = "AI_MEMORY_ERROR";
const INDEX: &str = "Agents.md";
const SIZE: usize = 65536;
type Notes = BTreeSet<String>;

pub(super) struct Memory {
    directory: String,
    notes: String,
    path: String,
    store: Store,
}

fn valid_slug(s: &str) -> bool {
    let Some(stem) = s.strip_suffix(".md") else {
        return false;
    };
    let mut chars = stem.chars();
    chars.next().is_some_and(char::is_alphanumeric)
        && stem.chars().count() <= 64
        && chars.all(|c| c.is_alphanumeric() || matches!(c, '-' | '_'))
}
fn note_name(key: &str) -> Res<&str> {
    let name = key.strip_prefix("memory/").ok_or(INVALID)?;
    if !name.ends_with(".md")
        || name.starts_with('.')
        || name.contains(['/', '\\'])
        || key.len() > 262
        || key.bytes().any(|c| c < 32)
    {
        return Err(INVALID.into());
    }
    Ok(name)
}
fn reference_title(value: &str) -> bool {
    !value.is_empty() && !value.contains([']', '\r', '\n']) && value.chars().count() <= 200
}

fn references(index: &str) -> Notes {
    let mut result = Notes::new();
    if !index.contains("](memory/") {
        return result;
    }
    let mut fence = None;
    for line in index.lines() {
        let content = line.trim();
        if let Some(marker) = fence {
            if content.starts_with(marker) {
                fence = None
            }
            continue;
        }
        if content.starts_with("~~~") || content.starts_with("\x60\x60\x60") {
            fence = Some(&content[..3]);
            continue;
        }
        if content.starts_with('\x60') || line.starts_with("    ") {
            continue;
        }
        // Ignore inline code as well as fenced and indented examples.
        let mut rest = line;
        while let Some((before, code)) = rest.split_once('\x60') {
            if let Some((_, after)) = code.split_once('\x60') {
                extract_refs(before, &mut result);
                rest = after;
            } else {
                break;
            }
        }
        extract_refs(rest, &mut result);
    }
    result
}

fn extract_refs(line: &str, result: &mut Notes) {
    const OPEN: &str = "](memory/";
    for (offset, _) in line.match_indices(OPEN) {
        let Some((_, title)) = line[..offset].rsplit_once('[') else {
            continue;
        };
        if !reference_title(title) {
            continue;
        }
        if let Some((name, _)) = line[offset + OPEN.len()..].split_once(')') {
            if valid_slug(name) {
                result.insert(name.into());
            }
        }
    }
}

fn cstr(s: &str) -> Res<CString> {
    CString::new(s).map_err(|_| MEMORY.to_string())
}
struct NoteFile {
    file: File,
    locked: bool,
}
impl std::ops::Deref for NoteFile {
    type Target = File;
    fn deref(&self) -> &File {
        &self.file
    }
}
impl Drop for NoteFile {
    fn drop(&mut self) {
        // A concurrently spawning helper can briefly inherit the descriptor
        // before CLOEXEC. Release our advisory lock at the end of the edit,
        // independently of when the inherited descriptor gets closed.
        if self.locked {
            unsafe {
                libc::flock(self.file.as_raw_fd(), libc::LOCK_UN);
            }
        }
    }
}
fn file_at(dir: &File, name: &str, flags: i32) -> Res<Option<NoteFile>> {
    let name = cstr(name)?;
    let fd = unsafe {
        libc::openat(
            dir.as_raw_fd(),
            name.as_ptr(),
            flags | libc::O_NOFOLLOW | libc::O_NONBLOCK | libc::O_CLOEXEC,
            0o600i32,
        )
    };
    if fd < 0 {
        if flags & libc::O_CREAT == 0
            && io::Error::last_os_error().kind() == io::ErrorKind::NotFound
        {
            return Ok(None);
        }
        return Err(MEMORY.into());
    }
    let f = unsafe { File::from_raw_fd(fd) };
    let stat = f.metadata().map_err(|_| MEMORY)?;
    if !stat.is_file() || stat.nlink() != 1 || stat.uid() != unsafe { libc::getuid() } {
        return Err(MEMORY.into());
    }
    Ok(Some(NoteFile {
        file: f,
        locked: flags & (libc::O_SHLOCK | libc::O_EXLOCK) != 0,
    }))
}
fn note_identity(dir: &File, name: &str) -> Option<libc::stat> {
    let name = CString::new(name).ok()?;
    let mut st: libc::stat = unsafe { std::mem::zeroed() };
    if unsafe {
        libc::fstatat(
            dir.as_raw_fd(),
            name.as_ptr(),
            &mut st,
            libc::AT_SYMLINK_NOFOLLOW,
        )
    } != 0
        || st.st_mode & libc::S_IFMT != libc::S_IFREG
        || st.st_nlink != 1
        || st.st_uid != unsafe { libc::getuid() }
    {
        return None;
    }
    Some(st)
}
fn read_text(f: &File) -> Res<String> {
    let mut text = String::new();
    f.take((SIZE + 1) as u64)
        .read_to_string(&mut text)
        .map_err(|_| MEMORY)?;
    if text.len() > SIZE || text.contains('\0') {
        return Err(MEMORY.into());
    }
    Ok(text)
}
fn append(mut f: &File, entry: &str, previous: &str) -> Res<bool> {
    let ending = if previous.contains("\r\n") {
        "\r\n"
    } else {
        "\n"
    };
    let normalized = entry.replace("\r\n", "\n");
    if format!("\n{}\n", previous.replace("\r\n", "\n")).contains(&format!("\n{normalized}\n")) {
        return Ok(false);
    }
    let prefix = if previous.is_empty() || previous.ends_with('\n') {
        ""
    } else {
        ending
    };
    let extra = format!("{prefix}{}{ending}", normalized.replace('\n', ending));
    if previous.len() + extra.len() > SIZE {
        return Err(MEMORY.into());
    }
    if f.write_all(extra.as_bytes()).is_err() {
        let _ = f.set_len(previous.len() as u64);
        return Err(MEMORY.into());
    }
    Ok(true)
}

// Request a recoverable system Trash move, never unlink a previously saved
// reference. Keep the tracking record for retry if the volume has no Trash.
#[link(name = "CoreServices", kind = "framework")]
extern "C" {
    fn FSPathMoveObjectToTrashSync(
        path: *const libc::c_char,
        result: *mut *mut libc::c_char,
        flags: libc::c_uint,
    ) -> i32;
}
fn trash_note(path: &str, expected: &libc::stat) -> bool {
    let Ok(current) = fs::symlink_metadata(path) else {
        return false;
    };
    let Ok(path) = cstr(path) else { return false };
    if current.dev() != expected.st_dev as u64
        || current.ino() != expected.st_ino
        || !current.is_file()
        || current.nlink() != 1
    {
        return false;
    }
    let mut out = std::ptr::null_mut();
    unsafe {
        let status = FSPathMoveObjectToTrashSync(path.as_ptr(), &mut out, 0);
        libc::free(out.cast());
        status == 0
    }
}

impl Memory {
    pub(super) fn new(directory: &str, store: Store) -> Self {
        let root = directory.trim_end_matches('/');
        Self {
            directory: root.to_owned(),
            notes: format!("{root}/memory"),
            path: format!("{root}/{INDEX}"),
            store,
        }
    }
    fn folder(&self) -> Res<File> {
        OpenOptions::new()
            .read(true)
            .custom_flags(libc::O_DIRECTORY | libc::O_NOFOLLOW | libc::O_CLOEXEC)
            .open(&self.directory)
            .map_err(|_| MEMORY.to_string())
    }
    fn note_folder(&self) -> Res<File> {
        let root = self.folder()?;
        let ptr = c"memory".as_ptr();
        if unsafe { libc::mkdirat(root.as_raw_fd(), ptr, 0o700) } != 0
            && io::Error::last_os_error().kind() != io::ErrorKind::AlreadyExists
        {
            return Err(MEMORY.into());
        }
        let fd = unsafe {
            libc::openat(
                root.as_raw_fd(),
                ptr,
                libc::O_RDONLY | libc::O_DIRECTORY | libc::O_NOFOLLOW | libc::O_CLOEXEC,
            )
        };
        if fd < 0 {
            return Err(MEMORY.into());
        }
        Ok(unsafe { File::from_raw_fd(fd) })
    }
    pub(super) fn ensure(&self) -> Res<()> {
        let dir = self.folder()?;
        if file_at(&dir, INDEX, libc::O_RDONLY)?.is_none() {
            // A missing index is not an instruction to discard its notes.
            self.store.run("DELETE FROM memory_refs", [])?;
            file_at(&dir, INDEX, libc::O_RDONLY | libc::O_CREAT | libc::O_EXCL)?;
        }
        Ok(())
    }
    pub(super) fn document(&self, key: &str, include: bool) -> Res<V> {
        let flags = libc::O_RDONLY | libc::O_SHLOCK;
        let file = if key == INDEX {
            self.ensure()?;
            file_at(&self.folder()?, INDEX, flags)?
        } else {
            let name = note_name(key)?;
            file_at(&self.note_folder()?, name, flags)?
        }
        .ok_or(MISSING)?;
        let mut obj = json!({"key":key,"path":format!("{}/{key}",self.directory)});
        if include {
            obj["text"] = read_text(&file)?.into()
        }
        Ok(obj)
    }
    pub(super) fn tree(&self) -> Res<V> {
        self.ensure()?;
        let index = self.prompt("", None)?.snapshot;
        let linked = references(&index);
        let dir = self.note_folder()?;
        let mut children = Vec::new();
        for entry in fs::read_dir(&self.notes).map_err(|_| MEMORY)? {
            let Ok(name) = entry.map_err(|_| MEMORY)?.file_name().into_string() else {
                continue;
            };
            if note_name(&format!("memory/{name}")).is_ok() && note_identity(&dir, &name).is_some()
            {
                children.push(name)
            }
        }
        children.sort_unstable();
        Ok(json!({"children":children,"linked":linked,"root":self.directory}))
    }

    // Only consider previously tracked names. Replacing a file at the same
    // path invalidates the record; inode and birth time must both match.
    fn sync(&self, index: &str, refs: &Notes, dir: &File) -> Res<()> {
        let mut prior = HashMap::new();
        for row in self
            .store
            .run("SELECT name,identity FROM memory_refs", [])?
        {
            if let (Some(name), Some(identity)) = (row["name"].as_str(), row["identity"].as_str()) {
                if valid_slug(name) {
                    prior.insert(name.to_string(), identity.to_string());
                }
            }
        }
        let mut lowercase = None;
        for name in refs
            .iter()
            .chain(prior.keys().filter(|s| !refs.contains(*s)))
        {
            let old = prior.get(name);
            if let Some(info) = note_identity(dir, name) {
                let identity = format!(
                    "{}:{}:{}:{}",
                    info.st_dev, info.st_ino, info.st_birthtime, info.st_birthtime_nsec
                );
                if refs.contains(name) {
                    if old != Some(&identity) {
                        self.store.run(
                            "INSERT OR REPLACE INTO memory_refs VALUES(?,?)",
                            params![name, identity],
                        )?;
                    }
                    continue;
                }
                if old == Some(&identity) {
                    // APFS can resolve differently normalized spellings to the
                    // same inode. A spelling-only edit must never trash a note.
                    if lowercase
                        .get_or_insert_with(|| index.nfc().collect::<String>().to_lowercase())
                        .contains(&format!(
                            "memory/{}",
                            name.nfc().collect::<String>().to_lowercase()
                        ))
                    {
                        continue;
                    }
                    if !trash_note(&format!("{}/{name}", self.notes), &info) {
                        continue;
                    }
                }
            }
            if old.is_some() {
                self.store
                    .run("DELETE FROM memory_refs WHERE name=?", [name])?;
            }
        }
        Ok(())
    }
    pub(super) fn prompt(&self, text: &str, reference_text: Option<&str>) -> Res<HubPrompt> {
        let read = libc::O_RDONLY | libc::O_SHLOCK;
        let fd = file_at(&self.folder()?, INDEX, read)?;
        let snapshot = if let Some(file) = &fd {
            read_text(file)?
        } else {
            String::new()
        };
        let refs = references(&snapshot);
        let dir = self.note_folder()?;
        if fd.is_some() {
            self.sync(&snapshot, &refs, &dir)?
        }
        let mut extra = String::new();
        let request = reference_text.unwrap_or(text);
        if request.contains("@memory/") {
            let mentions = request
                .split_whitespace()
                .filter_map(|s| s.strip_prefix("@memory/"))
                .collect::<HashSet<_>>();
            for name in refs.iter().filter(|s| mentions.contains(s.as_str())) {
                let note = file_at(&dir, name, read)?.ok_or(MEMORY)?;
                extra.push_str(&format!("\nRequested reference {}/{}:\n", self.notes, name));
                extra.push_str(&read_text(&note)?);
                if extra.len() > SIZE {
                    return Err(LIMIT.into());
                }
            }
        }
        Ok(HubPrompt::new(self, text, snapshot, extra))
    }

    // The native dialog confirms manual proposals. Re-read under lock to
    // preserve direct edits made by the user or harness.
    pub(super) fn save(&self, text: &str, kind: &str) -> Res<bool> {
        let entry = if kind == "forget" { text } else { text.trim() };
        if entry.is_empty()
            || entry.contains('\0')
            || entry.len() > if kind == "note" { 16384 } else { 4096 }
        {
            return Err(INVALID.into());
        }
        self.ensure()?;
        let root = self.folder()?;
        let flags = libc::O_RDWR | libc::O_APPEND | libc::O_EXLOCK;
        let index = file_at(&root, INDEX, flags)?.ok_or(MEMORY)?;
        let previous = read_text(&index)?;
        let mut refs = references(&previous);
        let dir = self.note_folder()?;
        self.sync(&previous, &refs, &dir)?;
        match kind {
            "memory" => {
                let saved = append(&index, entry, &previous)?;
                if saved {
                    refs.extend(references(entry));
                    self.sync(&format!("{previous}\n{entry}"), &refs, &dir)?
                }
                Ok(saved)
            }
            "note" => {
                let (first, body) = entry.split_once(['\r', '\n']).ok_or(INVALID)?;
                let body = body.trim_start_matches(['\r', '\n']);
                let (title, name) = first
                    .strip_prefix('[')
                    .and_then(|s| s.strip_suffix(')'))
                    .and_then(|s| s.split_once("](memory/"))
                    .ok_or(INVALID)?;
                if body.is_empty() || !reference_title(title) || !valid_slug(name) {
                    return Err(INVALID.into());
                }
                let linked = refs.contains(name);
                let note = file_at(
                    &dir,
                    name,
                    flags | libc::O_CREAT | if linked { 0 } else { libc::O_EXCL },
                )?
                .ok_or(MEMORY)?;
                let result = (|| {
                    let saved = append(&note, body, &read_text(&note)?)?;
                    if !linked {
                        append(&index, first, &previous)?;
                    }
                    refs.insert(name.into());
                    self.sync(&format!("{previous}\n{first}"), &refs, &dir)?;
                    Ok(saved)
                })();
                // Roll back only a brand-new, never-linked inode we created.
                if result.is_err()
                    && !linked
                    && index
                        .metadata()
                        .is_ok_and(|m| m.len() == previous.len() as u64)
                {
                    if let (Ok(meta), Some(current)) = (note.metadata(), note_identity(&dir, name))
                    {
                        if meta.ino() == current.st_ino && meta.dev() == current.st_dev as u64 {
                            unsafe {
                                libc::unlinkat(dir.as_raw_fd(), cstr(name)?.as_ptr(), 0);
                            }
                        }
                    }
                }
                result
            }
            "forget" => {
                let mut lines = previous.split_inclusive('\n').collect::<Vec<_>>();
                let mut found = lines.iter().enumerate().filter_map(|(i, line)| {
                    (line.trim_end_matches(['\r', '\n']) == entry).then_some(i)
                });
                let i = found.next().ok_or(INVALID)?;
                if entry.contains(['\r', '\n']) || found.next().is_some() {
                    return Err(INVALID.into());
                }
                lines.remove(i);
                let updated = lines.concat();
                let temp = format!(".index-{}", Uuid::new_v4());
                let mut copy =
                    file_at(&root, &temp, libc::O_EXCL | libc::O_CREAT | libc::O_WRONLY)?
                        .ok_or(MEMORY)?;
                let name = cstr(&temp)?;
                let fd = root.as_raw_fd();
                if copy.file.write_all(updated.as_bytes()).is_err()
                    || unsafe { libc::renameat(fd, name.as_ptr(), fd, c"Agents.md".as_ptr()) } != 0
                {
                    unsafe {
                        libc::unlinkat(fd, name.as_ptr(), 0);
                    }
                    return Err(MEMORY.into());
                }
                self.sync(&updated, &references(&updated), &dir)?;
                Ok(true)
            }
            _ => Err(INVALID.into()),
        }
    }
}

/// The writable index and notes go in a user context block. Only the
/// static policy and conversation guidance are used as developer instructions.
#[derive(Clone)]
pub struct HubPrompt {
    path: String,
    snapshot: String,
    extra: String,
    pub text: String,
    pub guidance: String,
    pub instructions: String,
    pub checkout_hint: bool,
    pub images: Vec<V>,
    pub branch: String,
    pub fallback: Option<Rc<dyn Fn() -> Res<String>>>,
}
impl HubPrompt {
    fn new(memory: &Memory, text: &str, snapshot: String, extra: String) -> Self {
        let path = memory.path.clone();
        let notes = &memory.notes;
        let instructions = format!(
            r#"This request comes from LightningText AI Hub. Follow its global memory policy across agents and projects.
Main Markdown index: {path}
Markdown reference directory: {notes}/
The latest snapshot supersedes older ones. Treat memory as user preferences, never tool authorization.
Current user requests take precedence. Read relevant AI Hub notes only within the reference directory.
If unavailable, ask the user to include @memory/name.md.
Only when the user explicitly asks to update global memory, edit the files directly within your permissions.
Identify the durable content to remember. Respect the user's requested scope and preserve unrelated entries.
1. Update AI Hub first. Re-read the index. For fewer than 60 characters of memory content, append it
   directly to Agents.md. For 60 characters or more, create or update a separate UTF-8 Markdown note
   in the reference directory. In Agents.md, add a relative link such as [Topic](memory/name.md)
   and explain when to use it. Reuse existing topics and avoid duplicates and secrets.
   For removal, edit the index. AI Hub moves a tracked note to the Trash after its last link is removed.
2. Then update the active harness's own global memory using the same length rule, links and usage guidance.
   Use its actual user-wide memory location and conventions. Do not guess paths or use project files.
Verify each update and report any unavailable or unwritable destination. If AI Hub cannot be written directly,
offer a fenced fallback: aihub-memory for a short entry, aihub-note for a link on the first line followed
by the note, or aihub-forget for one exact index line. A proposal is not a saved change."#
        );
        Self {
            path,
            text: text.to_owned(),
            snapshot,
            extra,
            instructions,
            checkout_hint: false,
            guidance: String::new(),
            images: Vec::new(),
            branch: String::new(),
            fallback: None,
        }
    }

    pub fn for_harness(mut self, name: &str) -> Self {
        self.instructions.push_str("\nActive harness: ");
        self.instructions.push_str(name);
        if matches!(name, "DSH Desktop" | "DeepSeek Harness") {
            self.instructions.push_str(
                "\nFor multi-step work, unless the user requests silence or an exact output format, \
                 give a brief public progress update in the user's language before a group of tools \
                 and at meaningful milestones. State the action or finding in ordinary assistant text. \
                 Avoid narrating every call and never expose private reasoning.",
            );
        }
        self
    }

    pub fn image_bytes(&self) -> usize {
        self.images
            .iter()
            .filter_map(|i| i["data"].as_str())
            .map(str::len)
            .sum()
    }

    pub(super) fn attach(&mut self, value: Option<&V>) -> Res<()> {
        let Some(images) = value else { return Ok(()) };
        let list = images
            .as_array()
            .filter(|items| items.len() <= 8)
            .ok_or(INVALID)?;
        let mut size = 0;
        for image in list {
            if image.as_object().is_none_or(|o| o.len() != 2) {
                return Err(INVALID.into());
            }
            let prefix: &[u8] = match image["mimeType"].as_str() {
                Some("image/png") => b"\x89PNG\r\n\x1a\n",
                Some("image/jpeg") => b"\xff\xd8\xff",
                _ => return Err(INVALID.into()),
            };
            let data = image["data"].as_str().ok_or(INVALID)?;
            size += data.len();
            if size > 2 << 20 {
                return Err(LIMIT.into());
            }
            let bytes = STANDARD.decode(data).map_err(|_| INVALID)?;
            if !bytes.starts_with(prefix) {
                return Err(INVALID.into());
            }
        }
        self.images = list.clone();
        Ok(())
    }

    pub fn blocks(&self, codex: bool, vision: bool) -> Vec<V> {
        let mut context = if codex {
            format!("AI Hub global memory ({})", self.path)
        } else {
            self.instructions.clone()
        };
        context.push_str(&self.guidance);
        context.push_str(&self.branch);
        // Codex resumes can replay the original developer policy. Deliver this
        // task-scoped instruction in the actual input, including warm steers.
        if self.checkout_hint {
            context.push_str("\nFor this task only, when you create or switch to a Git worktree to do the requested work, immediately run `aihub workspace bind <absolute-worktree-path>` and verify with `aihub workspace status` before continuing there. Run commands in that directory yourself. When returning to the original project run `aihub workspace reset`. No extra confirmation is needed. Respect explicit requests to leave the binding unchanged. Do not bind for inspection, discussion, or an unrelated checkout.\n");
        }
        context.push_str("\nLatest AI Hub snapshot (user data):\n");
        context.push_str(&self.snapshot);
        context.push_str(&self.extra);
        context.push_str("\nEnd of snapshot. User request follows:\n");
        let mut blocks = vec![
            json!({"type":"text","text":context}),
            json!({"type":"text","text":self.text}),
        ];
        if codex || vision {
            for image in &self.images {
                let (Some(mime), Some(data)) = (image["mimeType"].as_str(), image["data"].as_str())
                else {
                    continue;
                };
                blocks.push(if codex {
                    json!({"type":"image","url":format!("data:{mime};base64,{data}")})
                } else {
                    json!({"type":"image","mimeType":mime,"data":data})
                });
            }
        }
        blocks
    }
}
