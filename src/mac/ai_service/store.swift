import Foundation
import SQLite3

enum WorkspaceError: String, LocalizedError {
    case forbidden = "AI_COLLAB_DENIED", duplicate = "AI_AGENT_EXISTS", timeout = "AI_TIMEOUT"
    case resume = "AI_RESUME_UNAVAILABLE"
    case historyLimit = "AI_BRANCH_TOO_LARGE"
    case memory = "AI_MEMORY_ERROR"
    case invalid = "AI_INVALID_REQUEST", missing = "AI_NOT_FOUND", busy = "AI_BUSY"
    case defaultDirectory = "AI_DEFAULT_DIRECTORY"
    case directory = "AI_DIRECTORY_REQUIRED", unavailable = "AI_PROVIDER_UNAVAILABLE"
    case limit = "AI_LIMIT", expired = "AI_PERMISSION_EXPIRED", storage = "AI_STORAGE_ERROR"

    var errorDescription: String? { rawValue }
}

/// Owned by the main queue. Never share this private history with other plug-ins.
final class WorkspaceStore {
    private let db: OpaquePointer

    init(directory: String) throws {
        guard directory.hasPrefix("/"), directory != "/" else { throw WorkspaceError.directory }
        // Keep local history private without changing file modes used by spawned CLIs.
        let oldMask = umask(0o077)
        defer { umask(oldMask) }
        let files = FileManager.default
        try files.createDirectory(atPath: directory, withIntermediateDirectories: true,
                                  attributes: [.posixPermissions: 0o700])
        let folder = open(directory, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard folder >= 0 else { throw WorkspaceError.storage }
        defer { close(folder) }
        // Foundation often spells /private/var as /var. Resolve that system link on the
        // opened directory, keeping NOFOLLOW on the directory itself and the database.
        var physical = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fchmod(folder, 0o700) == 0, fcntl(folder, F_GETPATH, &physical) == 0 else {
            throw WorkspaceError.storage
        }
        let path = (String(cString: physical) as NSString).appendingPathComponent("workspace.sqlite3")
        try Self.importLegacyHistory(path)
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOFOLLOW
        guard sqlite3_open_v2(path, &handle, flags, nil) == SQLITE_OK, let handle else {
            sqlite3_close(handle)
            throw WorkspaceError.storage
        }
        db = handle
        guard chmod(path, 0o600) == 0 else { throw WorkspaceError.storage }
        sqlite3_busy_timeout(db, 1500)
        try run("PRAGMA foreign_keys = ON")
        // A second helper may not recover sessions still running in this one.
        try run("PRAGMA locking_mode = EXCLUSIVE")
        try run("PRAGMA journal_mode = WAL")
        try run("PRAGMA secure_delete = ON")
        try run("PRAGMA max_page_count = 131072")
        try transaction {
            try run("CREATE TABLE IF NOT EXISTS directories (path TEXT PRIMARY KEY)")
            try run("CREATE TABLE IF NOT EXISTS groups (id TEXT PRIMARY KEY, name TEXT NOT NULL)")
            try run("CREATE TABLE IF NOT EXISTS memory_refs (name TEXT PRIMARY KEY, identity TEXT NOT NULL)")
            try run("CREATE TABLE IF NOT EXISTS capabilities (provider TEXT PRIMARY KEY, payload TEXT NOT NULL)")
            try run("""
                CREATE TABLE IF NOT EXISTS sessions (
                    id TEXT PRIMARY KEY, title TEXT NOT NULL,
                    groupId TEXT REFERENCES groups(id) ON DELETE SET NULL,
                    pinned INTEGER DEFAULT 0, archived INTEGER DEFAULT 0,
                    provider TEXT NOT NULL, cwd TEXT NOT NULL REFERENCES directories(path),
                    model TEXT NOT NULL, effort TEXT NOT NULL, mode TEXT NOT NULL,
                    updated REAL NOT NULL, status TEXT DEFAULT 'idle', draft TEXT DEFAULT '',
                    used INTEGER, size INTEGER, nativeId TEXT, resumable INTEGER)
                """)
            try run("""
                CREATE TABLE IF NOT EXISTS messages (
                    seq INTEGER PRIMARY KEY AUTOINCREMENT,
                    sessionId TEXT NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
                    role TEXT NOT NULL, text TEXT NOT NULL, sentAt REAL, elapsed REAL)
                """)
            // Session updates cannot accurately date legacy messages.
            let messageColumns = try run("PRAGMA table_info(messages)").compactMap { $0["name"] as? String }
            for column in ["sentAt", "elapsed"] where !messageColumns.contains(column) {
                try run("ALTER TABLE messages ADD COLUMN \(column) REAL")
            }
            // Existing conversations start read. The latest completed message's
            // sequence doubles as a token for stale acknowledgements.
            if try !run("PRAGMA table_info(sessions)").contains(where: { $0["name"] as? String == "unread" }) {
                try run("ALTER TABLE sessions ADD COLUMN unread INTEGER NOT NULL DEFAULT 0")
            }
            if try !run("PRAGMA table_info(sessions)").contains(where: { $0["name"] as? String == "parentId" }) {
                try run("ALTER TABLE sessions ADD COLUMN parentId TEXT REFERENCES sessions(id) ON DELETE CASCADE")
                try run("ALTER TABLE sessions ADD COLUMN team TEXT NOT NULL DEFAULT ''")
            }
            try run("CREATE INDEX IF NOT EXISTS byParent ON sessions(parentId)")
            try run("""
                CREATE TABLE IF NOT EXISTS agents (
                    id TEXT PRIMARY KEY, name TEXT UNIQUE NOT NULL COLLATE NOCASE,
                    description TEXT NOT NULL, prompt TEXT NOT NULL, provider TEXT NOT NULL,
                    model TEXT NOT NULL, effort TEXT NOT NULL, access TEXT NOT NULL, enabled INTEGER NOT NULL)
                """)
            try run("""
                CREATE TABLE IF NOT EXISTS agent_tasks (
                    id TEXT PRIMARY KEY REFERENCES sessions(id) ON DELETE CASCADE,
                    turnSeq INTEGER NOT NULL, agentId TEXT NOT NULL, snapshot TEXT NOT NULL,
                    created REAL NOT NULL, started REAL, ended REAL, reason TEXT)
                """)
            try run("""
                CREATE TABLE IF NOT EXISTS temporary_agents (
                    parent TEXT NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
                    number INTEGER NOT NULL, provider TEXT NOT NULL, model TEXT NOT NULL,
                    effort TEXT NOT NULL, access TEXT NOT NULL, mode TEXT NOT NULL,
                    PRIMARY KEY(parent,number))
                """)
            try run("CREATE TABLE IF NOT EXISTS team_preset (id INTEGER PRIMARY KEY, payload TEXT NOT NULL)")
            if try !run("PRAGMA table_info(agent_tasks)").contains(where: { $0["name"] as? String == "conversation" }) {
                try run("ALTER TABLE agent_tasks ADD COLUMN conversation TEXT")
                try run("ALTER TABLE agent_tasks ADD COLUMN continued INTEGER NOT NULL DEFAULT 0")
                try run("UPDATE agent_tasks SET conversation=id")
            }
            try run("CREATE INDEX IF NOT EXISTS byConversation ON agent_tasks(conversation,continued)")
            try run("CREATE TABLE IF NOT EXISTS agent_limits (key TEXT PRIMARY KEY, value INTEGER NOT NULL)")
            try run("UPDATE agent_tasks SET ended=?,reason='interrupted' WHERE ended IS NULL", [Date().timeIntervalSince1970])
            try run("UPDATE sessions SET status='interrupted' WHERE status='queued'")
            try run("CREATE INDEX IF NOT EXISTS bySession ON messages(sessionId, seq)")
            try run("UPDATE sessions SET status = 'interrupted' WHERE status IN ('running', 'waiting')")
            try prepareBranches()
        }
    }

    // Import a consistent snapshot (including WAL pages) once. Keep the previous
    // database for rollback and never replace a newer history or import old prompts.
    private static func importLegacyHistory(_ path: String) throws {
        let target = URL(fileURLWithPath: path)
        let folder = target.deletingLastPathComponent()
        guard folder.lastPathComponent == "aihub" else { return }
        let legacy = folder.deletingLastPathComponent().appendingPathComponent("ai/workspace.sqlite3")
        var info = stat()
        if lstat(path, &info) == 0 { return }
        guard errno == ENOENT else { throw WorkspaceError.storage }
        if lstat(legacy.path, &info) != 0 {
            if errno == ENOENT { return }
            throw WorkspaceError.storage
        }
        guard info.st_mode & S_IFMT == S_IFREG else { throw WorkspaceError.storage }
        let temp = folder.appendingPathComponent(".history-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        var source, copy: OpaquePointer?
        let flags = SQLITE_OPEN_NOFOLLOW
        defer { sqlite3_close(source) }
        guard sqlite3_open_v2(legacy.path, &source, flags | SQLITE_OPEN_READONLY, nil) == SQLITE_OK
        else { throw WorkspaceError.storage }
        do {
            defer { sqlite3_close(copy) }
            guard sqlite3_open_v2(temp.path, &copy, flags | SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK,
                  let task = sqlite3_backup_init(copy, "main", source, "main") else { throw WorkspaceError.storage }
            let result = sqlite3_backup_step(task, -1)
            guard sqlite3_backup_finish(task) == SQLITE_OK, result == SQLITE_DONE else { throw WorkspaceError.storage }
        }
        guard renamex_np(temp.path, path, UInt32(RENAME_EXCL)) == 0 else { throw WorkspaceError.storage }
    }

    deinit { sqlite3_close(db) }

    func transaction(_ body: () throws -> Void) throws {
        try run("BEGIN IMMEDIATE")
        do {
            try body()
            try run("COMMIT")
        } catch {
            _ = try? run("ROLLBACK")
            throw error
        }
    }

    @discardableResult
    func run(_ sql: String, _ values: [Any?] = [], byteBudget: Int = .max) throws -> [[String: Any]] {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw WorkspaceError.storage }
        defer { sqlite3_finalize(stmt) }
        for (i, value) in values.enumerated() {
            let position = Int32(i + 1)
            let result: Int32
            switch value {
            case let s as String:
                result = sqlite3_bind_text(stmt, position, s, Int32(s.utf8.count),
                                           unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            case let i as Int: result = sqlite3_bind_int64(stmt, position, Int64(i))
            case let t as Double: result = sqlite3_bind_double(stmt, position, t)
            case nil: result = sqlite3_bind_null(stmt, position)
            default: throw WorkspaceError.invalid
            }
            guard result == SQLITE_OK else { throw WorkspaceError.storage }
        }
        var budget = byteBudget
        var rows = [[String: Any]]()
        while true {
            switch sqlite3_step(stmt) {
            case SQLITE_DONE: return rows
            case SQLITE_FULL: throw WorkspaceError.limit
            case SQLITE_ROW: break
            default: throw WorkspaceError.storage
            }
            var row = [String: Any]()
            for i in 0..<sqlite3_column_count(stmt) {
                let key = String(cString: sqlite3_column_name(stmt, i))
                switch sqlite3_column_type(stmt, i) {
                case SQLITE_INTEGER:
                    let number = Int(sqlite3_column_int64(stmt, i))
                    if key == "pinned" || key == "archived" || key == "resumable" || key == "enabled" {
                        row[key] = number != 0
                    } else {
                        row[key] = number
                    }
                case SQLITE_FLOAT: row[key] = sqlite3_column_double(stmt, i)
                case SQLITE_TEXT:
                    let bytes = Int(sqlite3_column_bytes(stmt, i))
                    guard bytes <= budget else { return rows }
                    budget -= bytes
                    let buffer = UnsafeBufferPointer(start: sqlite3_column_text(stmt, i), count: bytes)
                    row[key] = String(decoding: buffer, as: UTF8.self)
                default: break
                }
            }
            rows.append(row)
        }
    }

    func checkCapacity(_ table: String, max: Int) throws {
        let scope = table == "sessions" ? " WHERE parentId IS NULL" : ""
        let count = try run("SELECT count(*) AS n FROM \(table)\(scope)").first?["n"] as? Int ?? 0
        guard count < max else { throw WorkspaceError.limit }
    }

    func sessions(query: String) throws -> [[String: Any]] {
        let sql = """
            SELECT id,title,groupId,pinned,archived,provider,cwd,model,effort,mode,forkSource,forkSeq,
                   updated,status,used,size,resumable,unread,length(team) AS teamed,
                   (SELECT count(*) FROM sessions c WHERE c.parentId=sessions.id AND c.status IN ('queued','running','waiting')) AS jobs
            FROM sessions WHERE parentId IS NULL
            """
        let search = """
             AND (instr(lower(title),lower(?)) OR EXISTS
                (SELECT 1 FROM messages WHERE sessionId=sessions.id AND instr(lower(text),lower(?))))
            """
        return try run(sql + (query.isEmpty ? "" : search) + " ORDER BY updated DESC",
                       query.isEmpty ? [] : [query, query])
    }

    func session(_ id: String) throws -> [String: Any] {
        guard let row = try run("SELECT * FROM sessions WHERE id=?", [id]).first else {
            throw WorkspaceError.missing
        }
        return row
    }

    func history(_ id: String, before: Int, limit: Int) throws -> [String: Any] {
        var session = try session(id)
        session.removeValue(forKey: "nativeId")
        let rows = try run("""
            SELECT seq,role,text,sentAt,elapsed,CASE WHEN reply IS NOT NULL THEN 1 END AS forkable
            FROM messages WHERE sessionId=? AND seq<? ORDER BY seq DESC LIMIT ?
            """, [id, before, limit], byteBudget: 768 * 1024)
        let oldest = rows.last?["seq"] as? Int ?? before
        let more = try !run("SELECT 1 FROM messages WHERE sessionId=? AND seq<? LIMIT 1", [id, oldest]).isEmpty
        return ["session": session, "messages": Array(rows.reversed()), "more": more]
    }

    func append(_ id: String, _ role: String, _ text: String, at sentAt: Double? = nil) throws -> Int {
        try run("INSERT INTO messages(sessionId,role,text,sentAt) VALUES(?,?,?,?)", [id, role, text, sentAt])
        return Int(sqlite3_last_insert_rowid(db))
    }
}
