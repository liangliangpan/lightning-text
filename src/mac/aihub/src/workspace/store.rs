//! The SQLite layout is shared with earlier releases. No daemon may recover
//! interrupted turns while another process still owns the profile.
use super::*;
use rusqlite::{
    backup::{Backup, StepResult},
    types::ValueRef,
    Connection, OpenFlags, Params,
};
use std::{
    ffi::{CStr, CString, OsStr},
    fs::{self, File, OpenOptions, Permissions},
    io,
    os::{
        fd::AsRawFd,
        unix::{
            ffi::OsStrExt,
            fs::{MetadataExt, OpenOptionsExt, PermissionsExt},
        },
    },
    path::Path,
    rc::Rc,
    time::Duration,
};

const STORAGE: &str = "AI_STORAGE_ERROR";
fn sql_error(error: rusqlite::Error) -> String {
    match error.sqlite_error_code() {
        Some(rusqlite::ErrorCode::DiskFull) => LIMIT.into(),
        _ => STORAGE.into(),
    }
}
pub(super) fn private_file(path: &Path, exclusive: bool) -> Res<File> {
    let f = OpenOptions::new()
        .read(true)
        .write(true)
        .create(true)
        .create_new(exclusive)
        .mode(0o600)
        .custom_flags(libc::O_CLOEXEC | libc::O_NOFOLLOW | libc::O_NONBLOCK)
        .open(path)
        .map_err(|_| STORAGE)?;
    let info = f.metadata().map_err(|_| STORAGE)?;
    if !info.is_file() || info.nlink() != 1 || info.uid() != unsafe { libc::getuid() } {
        return Err(STORAGE.into());
    }
    f.set_permissions(Permissions::from_mode(0o600))
        .map_err(|_| STORAGE)?;
    Ok(f)
}

// Preserve the source DB and its WAL on a profile upgrade. Publish the new
// snapshot only after the last write succeeds, never overwriting an existing DB.
fn import_legacy(root: &Path, target: &Path) -> Res<()> {
    if root.file_name() != Some(OsStr::new("aihub")) {
        return Ok(());
    }
    match target.symlink_metadata() {
        Ok(_) => return Ok(()),
        Err(e) if e.kind() == io::ErrorKind::NotFound => {}
        Err(_) => return Err(STORAGE.into()),
    }
    let legacy = root.parent().ok_or(STORAGE)?.join("ai/workspace.sqlite3");
    match legacy.symlink_metadata() {
        Ok(info)
            if info.is_file() && info.nlink() == 1 && info.uid() == unsafe { libc::getuid() } => {}
        Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(()),
        _ => return Err(STORAGE.into()),
    }
    let src = Connection::open_with_flags(
        legacy,
        OpenFlags::SQLITE_OPEN_READ_ONLY | OpenFlags::SQLITE_OPEN_NOFOLLOW,
    )
    .map_err(sql_error)?;
    let tmp = root.join(format!(".history-{}", Uuid::new_v4()));
    private_file(&tmp, true)?;
    let result = (|| {
        let mut dst = Connection::open_with_flags(
            &tmp,
            OpenFlags::SQLITE_OPEN_READ_WRITE | OpenFlags::SQLITE_OPEN_NOFOLLOW,
        )
        .map_err(sql_error)?;
        {
            let backup = Backup::new(&src, &mut dst).map_err(sql_error)?;
            if !matches!(backup.step(-1).map_err(sql_error)?, StepResult::Done) {
                return Err(STORAGE.into());
            }
        }
        dst.close().map_err(|_| STORAGE)?;
        // Publish in one operation. A pair of link/unlink calls could leave
        // the DB with two hard links after a crash, failing the private-file check.
        let src = CString::new(tmp.as_os_str().as_bytes()).map_err(|_| STORAGE)?;
        let dst = CString::new(target.as_os_str().as_bytes()).map_err(|_| STORAGE)?;
        if unsafe { libc::renamex_np(src.as_ptr(), dst.as_ptr(), libc::RENAME_EXCL) } != 0 {
            return Err(STORAGE.into());
        }
        Ok(())
    })();
    let _ = fs::remove_file(tmp);
    result
}

#[derive(Clone)]
pub struct Store(Rc<Connection>);
impl Store {
    pub(super) fn open(directory: &str) -> Res<Self> {
        // A trailing slash makes Darwin resolve the symlink as an intermediate
        // component, bypassing O_NOFOLLOW on the directory descriptor.
        let path = Path::new(directory.trim_end_matches('/'));
        if !path.is_absolute()
            || path.parent().is_none()
            || directory.split('/').any(|s| matches!(s, "." | ".."))
        {
            return Err(DIRECTORY.into());
        }
        fs::DirBuilder::new()
            .recursive(true)
            .mode(0o700)
            .create(path)
            .map_err(|_| STORAGE)?;
        let handle = OpenOptions::new()
            .read(true)
            .custom_flags(libc::O_DIRECTORY | libc::O_NOFOLLOW | libc::O_CLOEXEC)
            .open(path)
            .map_err(|_| STORAGE)?;
        // Resolve /var to /private/var using the opened folder, not the
        // caller's mutable path. The final component must not be a symlink.
        let mut buf = [0i8; libc::MAXPATHLEN as usize];
        if unsafe { libc::fcntl(handle.as_raw_fd(), libc::F_GETPATH, buf.as_mut_ptr()) } != 0 {
            return Err(STORAGE.into());
        }
        let root = Path::new(OsStr::from_bytes(
            unsafe { CStr::from_ptr(buf.as_ptr()) }.to_bytes(),
        ));
        if root.parent().is_none()
            || handle.metadata().map_err(|_| STORAGE)?.uid() != unsafe { libc::getuid() }
        {
            return Err(STORAGE.into());
        }
        handle
            .set_permissions(Permissions::from_mode(0o700))
            .map_err(|_| STORAGE)?;
        let db = root.join("workspace.sqlite3");
        import_legacy(root, &db)?;
        // Close the transient fd before SQLite takes any POSIX locks.
        let opened = private_file(&db, false)?.metadata().map_err(|_| STORAGE)?;
        let conn = Connection::open_with_flags(
            &db,
            OpenFlags::SQLITE_OPEN_NOFOLLOW | OpenFlags::SQLITE_OPEN_READ_WRITE,
        )
        .map_err(sql_error)?;
        let info = db.symlink_metadata().map_err(|_| STORAGE)?;
        if info.ino() != opened.ino() || info.dev() != opened.dev() {
            return Err(STORAGE.into());
        }
        conn.busy_timeout(Duration::from_millis(1500))
            .map_err(sql_error)?;
        let store = Store(Rc::new(conn));
        for pragma in [
            "foreign_keys=ON",
            "locking_mode=EXCLUSIVE",
            "journal_mode=WAL",
            "secure_delete=ON",
            "max_page_count=131072",
        ] {
            store.run(&format!("PRAGMA {pragma}"), [])?;
        }
        store.transaction(|| store.migrate())?;
        Ok(store)
    }

    fn migrate(&self) -> Res<()> {
        self.0.execute_batch("
            CREATE TABLE IF NOT EXISTS scratchpad (
                id INTEGER PRIMARY KEY CHECK(id=1), book TEXT NOT NULL UNIQUE, revision INTEGER NOT NULL,
                content TEXT NOT NULL, hash TEXT NOT NULL, modified REAL NOT NULL, author TEXT NOT NULL,
                device TEXT NOT NULL, checkpoint REAL NOT NULL);
            CREATE TABLE IF NOT EXISTS scratchpad_history (
                revision INTEGER PRIMARY KEY, content TEXT NOT NULL, modified REAL NOT NULL, author TEXT NOT NULL);
            CREATE TABLE IF NOT EXISTS scratchpad_ops (
                op TEXT PRIMARY KEY, fingerprint TEXT NOT NULL, revision INTEGER NOT NULL);
            CREATE TABLE IF NOT EXISTS scratchpad_cache (
                host TEXT NOT NULL, draft TEXT NOT NULL, data TEXT NOT NULL, modified REAL NOT NULL,
                PRIMARY KEY(host,draft));
            CREATE TABLE IF NOT EXISTS pad_files (
                digest TEXT PRIMARY KEY, bytes INTEGER NOT NULL, ready INTEGER NOT NULL,
                thumb TEXT NOT NULL, unused REAL NOT NULL);
            CREATE TABLE IF NOT EXISTS pad_refs (
                digest TEXT NOT NULL, rev INTEGER NOT NULL, PRIMARY KEY (digest,rev));
            CREATE TABLE IF NOT EXISTS pad_limits (
                id INTEGER PRIMARY KEY CHECK(id=1), singleMiB INTEGER, totalMiB INTEGER, days INTEGER);
            CREATE TABLE IF NOT EXISTS scratchpad_target (id INTEGER PRIMARY KEY CHECK(id=1), host TEXT NOT NULL);
            CREATE TABLE IF NOT EXISTS directories (path TEXT PRIMARY KEY);
            CREATE TABLE IF NOT EXISTS groups (id TEXT PRIMARY KEY, name TEXT NOT NULL);
            CREATE TABLE IF NOT EXISTS memory_refs (name TEXT PRIMARY KEY,identity TEXT NOT NULL);
            CREATE TABLE IF NOT EXISTS harness_settings (host TEXT PRIMARY KEY, revision INTEGER NOT NULL, items TEXT NOT NULL);
            CREATE TABLE IF NOT EXISTS capabilities (provider TEXT PRIMARY KEY,payload TEXT NOT NULL);
            CREATE TABLE IF NOT EXISTS schedules (
                id TEXT PRIMARY KEY,summary TEXT NOT NULL,runs TEXT NOT NULL,total INTEGER NOT NULL,
                due INTEGER,activeSession TEXT UNIQUE);
            CREATE INDEX IF NOT EXISTS schedule_deadline ON schedules(due);
            CREATE TABLE IF NOT EXISTS sleep_policy (
                singleton INTEGER PRIMARY KEY CHECK(singleton=1), mode TEXT NOT NULL, acOnly INTEGER NOT NULL);
            CREATE TABLE IF NOT EXISTS sessions (
                id TEXT PRIMARY KEY, title TEXT NOT NULL,
                groupId TEXT REFERENCES groups(id) ON DELETE SET NULL,
                pinned INTEGER DEFAULT 0, archived INTEGER DEFAULT 0,
                provider TEXT NOT NULL, cwd TEXT NOT NULL REFERENCES directories(path),
                model TEXT NOT NULL, effort TEXT NOT NULL, mode TEXT NOT NULL,
                updated REAL NOT NULL, status TEXT DEFAULT 'idle', draft TEXT DEFAULT '',
                used INTEGER, size INTEGER, nativeId TEXT, resumable INTEGER);
            CREATE TABLE IF NOT EXISTS removed_projects (
                cwd TEXT PRIMARY KEY REFERENCES directories(path) ON DELETE CASCADE);
            CREATE TABLE IF NOT EXISTS paseo_spaces (
                id TEXT PRIMARY KEY, cwd TEXT NOT NULL REFERENCES directories(path),
                title TEXT NOT NULL, receipt TEXT UNIQUE);
            CREATE TABLE IF NOT EXISTS paseo_resume (
                singleton INTEGER PRIMARY KEY CHECK(singleton=1), relay TEXT NOT NULL, fullAccess INTEGER NOT NULL);
            CREATE TABLE IF NOT EXISTS paseo_stopped (
                singleton INTEGER PRIMARY KEY CHECK(singleton=1), relay TEXT NOT NULL, fullAccess INTEGER NOT NULL);
            CREATE TABLE IF NOT EXISTS paseo_archives (
                workspaceId TEXT PRIMARY KEY, cwd TEXT NOT NULL REFERENCES directories(path) ON DELETE CASCADE,
                isHome INTEGER NOT NULL, archivedAt TEXT);
            CREATE TABLE IF NOT EXISTS paseo_archive_members (
                sessionId TEXT PRIMARY KEY REFERENCES sessions(id) ON DELETE CASCADE,
                workspaceId TEXT NOT NULL REFERENCES paseo_archives(workspaceId) ON DELETE CASCADE);
            CREATE TABLE IF NOT EXISTS paseo_titles (
                workspaceId TEXT PRIMARY KEY, title TEXT NOT NULL);
            CREATE TABLE IF NOT EXISTS paseo_pins (
                workspaceId TEXT PRIMARY KEY, pinnedAt TEXT NOT NULL);
            CREATE TABLE IF NOT EXISTS paseo_bindings (
                sessionId TEXT PRIMARY KEY REFERENCES sessions(id) ON DELETE CASCADE,
                workspaceId TEXT NOT NULL REFERENCES paseo_spaces(id) ON DELETE CASCADE);
            CREATE TABLE IF NOT EXISTS messages (
                seq INTEGER PRIMARY KEY AUTOINCREMENT,
                sessionId TEXT NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
                role TEXT NOT NULL,text TEXT NOT NULL,sentAt REAL,elapsed REAL);
            -- Token history intentionally outlives sessions. Only normalized totals are stored.
            CREATE TABLE IF NOT EXISTS token_usage (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                at REAL NOT NULL, harness TEXT NOT NULL, model TEXT NOT NULL DEFAULT '',
                session_id TEXT NOT NULL, title TEXT NOT NULL DEFAULT '', turn TEXT NOT NULL DEFAULT '',
                input INTEGER NOT NULL, cached INTEGER NOT NULL, output INTEGER NOT NULL);
            CREATE INDEX IF NOT EXISTS token_usage_at ON token_usage(at);
            CREATE TABLE IF NOT EXISTS agents (
                id TEXT PRIMARY KEY, name TEXT UNIQUE NOT NULL COLLATE NOCASE,
                description TEXT NOT NULL, prompt TEXT NOT NULL, provider TEXT NOT NULL,
                model TEXT NOT NULL,effort TEXT NOT NULL, access TEXT NOT NULL,enabled INTEGER NOT NULL);
            CREATE TABLE IF NOT EXISTS agent_tasks (
                id TEXT PRIMARY KEY REFERENCES sessions(id) ON DELETE CASCADE,
                turnSeq INTEGER NOT NULL, agentId TEXT NOT NULL, snapshot TEXT NOT NULL,
                created REAL NOT NULL,started REAL,ended REAL,reason TEXT);
            CREATE TABLE IF NOT EXISTS temporary_agents (
                parent TEXT NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
                number INTEGER NOT NULL,provider TEXT NOT NULL,model TEXT NOT NULL,
                effort TEXT NOT NULL,access TEXT NOT NULL,mode TEXT NOT NULL,
                PRIMARY KEY(parent,number));
            CREATE TABLE IF NOT EXISTS team_preset (id INTEGER PRIMARY KEY, payload TEXT NOT NULL);
            CREATE TABLE IF NOT EXISTS agent_limits (key TEXT PRIMARY KEY,value INTEGER NOT NULL);
        ").map_err(sql_error)?;
        // Older DSH compactions used a bare model name. Repair only an
        // unambiguous route in that session/harness, even for deleted chats.
        // This runs once inside the schema transaction, never on range reads.
        if self.run("PRAGMA user_version", [])?[0]["user_version"] == 0 {
            self.0.execute_batch("
                WITH routes AS (
                    SELECT DISTINCT harness, session_id, model AS key
                    FROM token_usage
                    WHERE harness IN ('dsh','dsh-desktop') AND model LIKE '[%' AND json_valid(model)
                ), unique_routes AS (
                    SELECT harness, session_id, json_extract(key,'$[1]') AS name, MIN(json(key)) AS canonical
                    FROM routes
                    WHERE json_array_length(key)=2 AND json_type(key,'$[0]')='text'
                        AND json_type(key,'$[1]')='text' AND json_extract(key,'$[1]')<>''
                    GROUP BY harness, session_id, name HAVING COUNT(DISTINCT json(key))=1
                )
                UPDATE token_usage AS t SET model=r.canonical FROM unique_routes AS r
                WHERE t.harness=r.harness AND t.session_id=r.session_id AND t.model=r.name;
                PRAGMA user_version=1;
            ").map_err(sql_error)?;
        }
        let add_column = |table: &str, column: &str, ty: &str| -> Res<bool> {
            let exists = self
                .run(&format!("PRAGMA table_info({table})"), [])?
                .iter()
                .any(|r| r["name"] == column);
            if !exists {
                self.run(&format!("ALTER TABLE {table} ADD COLUMN {column} {ty}"), [])?;
            }
            Ok(!exists)
        };
        add_column("agents", "profileKey", "TEXT")?;
        add_column("agents", "profileMode", "TEXT")?;
        add_column("agents", "profileExtras", "TEXT")?;
        add_column("sessions", "profileName", "TEXT")?;
        add_column("sessions", "profilePrompt", "TEXT")?;
        add_column("messages", "sentAt", "REAL")?;
        add_column("messages", "elapsed", "REAL")?;
        if add_column("sessions", "archivedAt", "REAL")? {
            self.run(
                "UPDATE sessions SET archivedAt=updated WHERE archived=1",
                [],
            )?;
        }
        // All writers (including the desktop and project removal) share the archive clock.
        self.0
            .execute_batch(
                "
            CREATE TRIGGER IF NOT EXISTS session_archive_time AFTER UPDATE OF archived ON sessions
            WHEN NEW.archived IS NOT OLD.archived BEGIN
                UPDATE sessions SET archivedAt=CASE WHEN NEW.archived=1 THEN
                    (julianday('now')-2440587.5)*86400.0 END WHERE id=NEW.id;
                DELETE FROM paseo_archive_members WHERE NEW.archived=0 AND sessionId=NEW.id;
            END;
        ",
            )
            .map_err(sql_error)?;
        add_column("sessions", "unread", "INTEGER NOT NULL DEFAULT 0")?;
        add_column(
            "sessions",
            "parentId",
            "TEXT REFERENCES sessions(id) ON DELETE CASCADE",
        )?;
        add_column("sessions", "team", "TEXT NOT NULL DEFAULT ''")?;
        if add_column("agent_tasks", "conversation", "TEXT")? {
            self.run("UPDATE agent_tasks SET conversation=id", [])?;
        }
        add_column("agent_tasks", "continued", "INTEGER NOT NULL DEFAULT 0")?;
        self.run(
            "UPDATE agent_tasks SET ended=?,reason='interrupted' WHERE ended IS NULL",
            [now()],
        )?;
        self.0
            .execute_batch(
                "
            UPDATE sessions SET status='interrupted',
                unread=coalesce((SELECT max(seq) FROM messages WHERE sessionId=sessions.id),0)
                WHERE status IN ('running','waiting','queued');
            CREATE INDEX IF NOT EXISTS byConversation ON agent_tasks(conversation,continued);
            CREATE INDEX IF NOT EXISTS byParent ON sessions(parentId);
            CREATE INDEX IF NOT EXISTS bySession ON messages(sessionId,seq);
        ",
            )
            .map_err(sql_error)?;
        add_column(
            "sessions",
            "forkSource",
            "TEXT REFERENCES sessions(id) ON DELETE SET NULL",
        )?;
        add_column("sessions", "forkSeq", "INTEGER")?;
        add_column("sessions", "modelSettings", "TEXT")?;
        // cwd is the original project. A linked checkout is a workspace, never a
        // second project. Keep the launch path stable across resume and reset.
        add_column("sessions", "launchDir", "TEXT")?;
        add_column("paseo_spaces", "worktree", "TEXT")?;
        add_column("paseo_spaces", "identity", "TEXT")?;
        add_column(
            "paseo_bindings",
            "previous",
            "TEXT REFERENCES paseo_spaces(id) ON DELETE SET NULL",
        )?;
        self.0.execute_batch("
            CREATE UNIQUE INDEX IF NOT EXISTS byWorktree ON paseo_spaces(worktree,cwd) WHERE worktree IS NOT NULL;
            CREATE INDEX IF NOT EXISTS byWorkspace ON paseo_bindings(workspaceId);
            CREATE TEMP VIEW chat_paths AS
              SELECT s.*,s.cwd AS projectDir,coalesce(s.launchDir,s.cwd) AS harnessCwd,
                     coalesce(w.worktree,s.cwd) AS workingDir,b.previous AS priorWorkspace
              FROM sessions s LEFT JOIN paseo_bindings b ON b.sessionId=s.id
              LEFT JOIN paseo_spaces w ON w.id=b.workspaceId;
            -- Build 65 stored a private checkout workspace per path. Present the
            -- original room to Paseo whenever all its active chats agree.
            -- NULL origin denotes the project home, including legacy bindings.
            CREATE TEMP VIEW phone_bindings AS
              WITH roots AS (
                SELECT s.id,s.cwd,s.archived,w.worktree,b.workspaceId AS backing,
                       CASE WHEN w.worktree IS NULL THEN b.workspaceId ELSE b.previous END AS origin
                FROM sessions s LEFT JOIN paseo_bindings b ON b.sessionId=s.id
                LEFT JOIN paseo_spaces w ON w.id=b.workspaceId
                WHERE s.parentId IS NULL AND s.cwd IN (SELECT cwd FROM paseo_spaces WHERE worktree IS NOT NULL)
              ), shared AS (
                SELECT cwd, origin, min(worktree) AS path FROM roots WHERE archived=0
                GROUP BY cwd,origin HAVING count(*)=count(worktree) AND min(worktree)=max(worktree)
              )
              SELECT b.sessionId,b.workspaceId AS backing,r.cwd,r.worktree,
                CASE WHEN a.sessionId IS NOT NULL THEN CASE WHEN h.isHome=1 THEN NULL ELSE a.workspaceId END
                     WHEN r.worktree IS NOT NULL AND (r.archived=1 OR r.worktree=g.path) THEN r.origin
                     ELSE b.workspaceId END AS workspaceId,
                r.archived
              FROM paseo_bindings b LEFT JOIN roots r ON r.id=b.sessionId
              LEFT JOIN shared g ON g.cwd=r.cwd AND g.origin IS r.origin
              LEFT JOIN paseo_archive_members a ON a.sessionId=b.sessionId
              LEFT JOIN paseo_archives h ON a.workspaceId=h.workspaceId;
            CREATE TEMP TRIGGER drop_empty_checkout AFTER DELETE ON paseo_bindings
            WHEN EXISTS(SELECT 1 FROM paseo_spaces WHERE id=OLD.workspaceId AND worktree IS NOT NULL)
             AND NOT EXISTS(SELECT 1 FROM paseo_bindings WHERE workspaceId=OLD.workspaceId) BEGIN
                DELETE FROM paseo_titles WHERE workspaceId=OLD.workspaceId;
                DELETE FROM paseo_pins WHERE workspaceId=OLD.workspaceId;
                DELETE FROM paseo_archives WHERE workspaceId=OLD.workspaceId;
                DELETE FROM paseo_spaces WHERE id=OLD.workspaceId;
            END;
        ").map_err(sql_error)?;
        self.run(
            "CREATE INDEX IF NOT EXISTS byFork ON sessions(forkSource)",
            [],
        )?;
        if add_column("messages", "reply", "TEXT")? {
            // Legacy replies lack turn metadata. Infer only completed main-chat turns.
            self.run("UPDATE messages AS m SET reply=(
                SELECT json_object('model',model,'effort',effort,'mode',mode)
                FROM sessions WHERE id=m.sessionId AND parentId IS NULL)
                WHERE role='assistant' AND coalesce(
                    (SELECT n.role FROM messages n WHERE n.sessionId=m.sessionId AND n.seq>m.seq ORDER BY n.seq LIMIT 1),
                    (SELECT CASE WHEN status='idle' THEN 'user' END FROM sessions WHERE id=m.sessionId))='user'",[])?;
        }
        // Keep the original pinned flag compatible with older clients. Seed
        // pre-existing pins once in activity order, then keep order independent.
        if self
            .run(
                "SELECT 1 FROM sqlite_master WHERE type='table' AND name='chat_pins'",
                [],
            )?
            .is_empty()
        {
            self.0.execute_batch("
                CREATE TABLE chat_pins(
                    pos INTEGER PRIMARY KEY, host TEXT NOT NULL, chat TEXT NOT NULL, UNIQUE(host,chat));
                CREATE INDEX pins_by_host ON chat_pins(host,pos);
                INSERT INTO chat_pins(host,chat) SELECT 'local',id FROM sessions
                    WHERE pinned=1 AND parentId IS NULL ORDER BY updated ASC,id DESC;
                CREATE TRIGGER pin_chat AFTER UPDATE OF pinned ON sessions
                    WHEN NEW.pinned=1 AND NEW.parentId IS NULL BEGIN
                    INSERT OR IGNORE INTO chat_pins(host,chat) VALUES('local',NEW.id);
                END;
                CREATE TRIGGER unpin_chat AFTER UPDATE OF pinned ON sessions WHEN NEW.pinned=0 BEGIN
                    DELETE FROM chat_pins WHERE host='local' AND chat=NEW.id;
                END;
                CREATE TRIGGER forget_pin AFTER DELETE ON sessions BEGIN
                    DELETE FROM chat_pins WHERE host='local' AND chat=OLD.id;
                END;
            ").map_err(sql_error)?;
        }
        Ok(())
    }

    pub fn remote_pin(&self, host: &str, id: &str, pin: bool) -> Res<()> {
        self.run(
            if pin {
                "INSERT OR IGNORE INTO chat_pins(host,chat) VALUES(?,?)"
            } else {
                "DELETE FROM chat_pins WHERE host=? AND chat=?"
            },
            [host, id],
        )?;
        Ok(())
    }

    pub fn pin_order(&self, host: &str) -> Res<Vec<String>> {
        self.0
            .prepare_cached("SELECT chat FROM chat_pins WHERE host=? ORDER BY pos DESC")
            .map_err(sql_error)?
            .query_map([host], |row| row.get(0))
            .map_err(sql_error)?
            .collect::<Result<Vec<_>, _>>()
            .map_err(sql_error)
    }

    // Move one pin relative to a visible neighbour. Other pins (including
    // those omitted by a search) keep their order, even across editor windows.
    pub fn move_pin(&self, host: &str, opts: &V) -> Res<V> {
        let id = string(opts, "id", None, 256)?;
        let target = string(opts, "target", None, 256)?;
        let after = opts["after"].as_bool().ok_or(INVALID)?;
        if id == target {
            return Err(INVALID.into());
        }
        let mut order = self.pin_order(host)?;
        let from = order.iter().position(|s| s == &id).ok_or(MISSING)?;
        order.remove(from);
        let to = order.iter().position(|s| s == &target).ok_or(MISSING)? + usize::from(after);
        if from != to {
            order.insert(to, id);
            self.transaction(|| {
                self.run("DELETE FROM chat_pins WHERE host=?", [host])?;
                let mut insert = self
                    .0
                    .prepare_cached("INSERT INTO chat_pins(host,chat) VALUES(?,?)")
                    .map_err(sql_error)?;
                for chat in order.iter().rev() {
                    insert.execute(params![host, chat]).map_err(sql_error)?;
                }
                Ok(())
            })?;
            publish(json!({"type":"state","_host":host}));
        }
        Ok(json!({}))
    }

    pub fn transaction<T>(&self, body: impl FnOnce() -> Res<T>) -> Res<T> {
        let txn =
            rusqlite::Transaction::new_unchecked(&self.0, rusqlite::TransactionBehavior::Immediate)
                .map_err(sql_error)?;
        let value = body()?;
        txn.commit().map_err(sql_error)?;
        Ok(value)
    }
    pub fn run(&self, sql: &str, args: impl Params) -> Res<Vec<V>> {
        self.run_budget(sql, args, usize::MAX)
    }
    pub fn run_budget(&self, sql: &str, args: impl Params, budget: usize) -> Res<Vec<V>> {
        let mut result = Vec::new();
        self.visit(sql, args, budget, &mut |row| {
            result.push(row);
            Ok(())
        })?;
        Ok(result)
    }
    pub(super) fn visit(
        &self,
        sql: &str,
        args: impl Params,
        mut budget: usize,
        push: &mut dyn FnMut(V) -> Res<()>,
    ) -> Res<()> {
        let mut stmt = self.0.prepare(sql).map_err(sql_error)?;
        let columns = stmt
            .column_names()
            .iter()
            .map(|s| s.to_string())
            .collect::<Vec<_>>();
        let mut rows = stmt.query(args).map_err(sql_error)?;
        while let Some(row) = rows.next().map_err(sql_error)? {
            let mut record = serde_json::Map::new();
            for (i, k) in columns.iter().enumerate() {
                let value = match row.get_ref(i).map_err(sql_error)? {
                    ValueRef::Integer(n)
                        if matches!(
                            k.as_str(),
                            "pinned" | "archived" | "resumable" | "enabled"
                        ) =>
                    {
                        V::Bool(n != 0)
                    }
                    ValueRef::Integer(n) => n.into(),
                    ValueRef::Real(n) => n.into(),
                    ValueRef::Text(bytes) => {
                        if bytes.len() > budget {
                            return Ok(());
                        }
                        budget -= bytes.len();
                        V::String(String::from_utf8_lossy(bytes).into_owned())
                    }
                    // The front end distinguishes omitted fields from null values.
                    _ => continue,
                };
                record.insert(k.clone(), value);
            }
            push(V::Object(record))?;
        }
        Ok(())
    }
    pub fn check_capacity(&self, table: &str, max: i64) -> Res<()> {
        let scope = match table {
            "sessions" => " WHERE parentId IS NULL",
            "directories" | "groups" | "agents" | "schedules" => "",
            _ => return Err(INVALID.into()),
        };
        let count = self
            .0
            .query_row(&format!("SELECT count(*) FROM {table}{scope}"), [], |r| {
                r.get::<_, i64>(0)
            })
            .map_err(sql_error)?;
        if count >= max {
            return Err(LIMIT.into());
        }
        Ok(())
    }
    // Search only needs a compact list of active rows outside its results.
    // Optional follow-ups may still be actionable after a chat becomes idle.
    pub(super) fn activity_candidates(&self, follow_ups: bool) -> Res<Vec<V>> {
        self.run(
            "SELECT id,title,provider,cwd,groupId,updated,status,unread,length(team) AS teamed,
            EXISTS(SELECT 1 FROM sessions c WHERE c.parentId=sessions.id
                AND c.status IN ('queued','running','waiting')) AS jobs
            FROM sessions WHERE parentId IS NULL AND archived=0
                AND (unread>0 OR status IN ('queued','running','waiting') OR jobs OR ?)",
            [follow_ups as i64],
        )
    }
    pub(super) fn sessions(&self, query: &str) -> Res<Vec<V>> {
        let select="SELECT id,title,groupId,pinned,archived,provider,cwd,projectDir,harnessCwd,workingDir,model,effort,mode,profileName,forkSource,forkSeq,
            updated,status,used,size,resumable,unread,length(team) AS teamed,
            (SELECT count(*) FROM sessions c WHERE c.parentId=sessions.id AND c.status IN ('queued','running','waiting')) AS jobs
            FROM chat_paths AS sessions WHERE parentId IS NULL";
        let search = " AND (instr(lower(title),lower(?)) OR EXISTS
            (SELECT 1 FROM messages WHERE sessionId=sessions.id AND instr(lower(text),lower(?))))";
        if query.is_empty() {
            self.run(&format!("{select} ORDER BY updated DESC"), [])
        } else {
            self.run(
                &format!("{select}{search} ORDER BY updated DESC"),
                [query, query],
            )
        }
    }
    pub fn session(&self, id: &str) -> Res<V> {
        self.run("SELECT * FROM chat_paths WHERE id=?", [id])?
            .pop()
            .ok_or_else(|| MISSING.into())
    }
    pub(super) fn history(&self, id: &str, before: i64, limit: i64) -> Res<V> {
        let mut session = self.session(id)?;
        if let Some(obj) = session.as_object_mut() {
            obj.remove("nativeId");
            obj.remove("profilePrompt");
        }
        let mut messages = self.run_budget(
            "
            SELECT seq,role,text,sentAt,elapsed,CASE WHEN reply IS NOT NULL THEN 1 END AS forkable
            FROM messages WHERE sessionId=? AND seq<? ORDER BY seq DESC LIMIT ?",
            params![id, before, limit],
            768 * 1024,
        )?;
        let oldest = messages
            .last()
            .and_then(|m| m["seq"].as_i64())
            .unwrap_or(before);
        let more = !self
            .run(
                "SELECT 1 FROM messages WHERE sessionId=? AND seq<? LIMIT 1",
                params![id, oldest],
            )?
            .is_empty();
        messages.reverse();
        for row in &mut messages {
            if let Some(call) = crate::providers::tool_trace::decode(row) {
                crate::providers::tool_trace::desktop(row, call);
            }
        }
        let mut page = json!({"more":more});
        page["session"] = session;
        page["messages"] = V::Array(messages);
        Ok(page)
    }
    pub fn append(&self, id: &str, role: &str, text: &str, sent_at: Option<f64>) -> Res<i64> {
        self.run(
            "INSERT INTO messages(sessionId,role,text,sentAt) VALUES(?,?,?,?)",
            params![id, role, text, sent_at],
        )?;
        Ok(self.0.last_insert_rowid())
    }
}
