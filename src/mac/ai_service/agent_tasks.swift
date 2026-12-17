import Foundation

final class AgentTask {
    let id = UUID().uuidString
    let parent: String
    let conversation: String
    let agent: Object
    let text: String
    var folder: String?
    var started = false
    var reason: String?
    var waiters = [UUID: (Object) -> Void]()

    init(parent: String, agent: Object, text: String, conversation: String?) {
        self.conversation = conversation ?? UUID().uuidString
        self.parent = parent
        self.agent = agent
        self.text = text
    }
}

extension AIWorkspace {
    // Only the editor can start a manual task. The CLI always derives the
    // parent from its grant and intersects with the live per-chat allowlist.
    func manual(_ o: Object) throws -> Object {
        let parent = try string(o, "id")
        let session = try store.session(parent)
        guard turns[parent] == nil, session["parentId"] == nil else { throw WorkspaceError.busy }
        guard let ids = o["agents"] as? [String], !ids.isEmpty else { throw WorkspaceError.invalid }
        let agents = try (agentList() + temporary(session)).filter {
            ids.contains($0["id"] as? String ?? "")
                && ($0["enabled"] as? Bool == true || $0["temporary"] as? Bool == true)
                && $0["available"] as? Bool == true
        }
        guard agents.count == ids.count else { throw WorkspaceError.unavailable }
        let query = try content(o, "query")
        let tasks = try enqueue(parent, agents, query, turn: nil, options: o)
        return ["ids": tasks.map(\.id)]
    }

    func enqueue(
        _ parent: String, _ agents: [Object], _ query: String, turn: Turn?, options: Object, prior: Object? = nil
    ) throws
        -> [AgentTask]
    {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw WorkspaceError.invalid }
        // If all eight slots belong to leads, a synchronous wait couldn't
        // make progress until another parent exits. Return busy immediately.
        guard turns.count < 8 || jobs.contains(where: { $0.started }) else { throw WorkspaceError.busy }
        let session = try store.session(parent)
        let cwd = try string(session, "cwd", max: 1024)
        try validateDirectory(cwd)
        if options["cwd"] != nil, try canonicalDirectory(string(options, "cwd", max: 1024)) != cwd {
            throw WorkspaceError.forbidden
        }
        guard jobs.count + agents.count <= 48, (turn?.submitted ?? 0) + agents.count <= limits["perTurn"]! else {
            throw WorkspaceError.limit
        }
        let seconds = min(options["timeout"] as? Int ?? limits["timeout"]!, limits["timeout"]!)
        guard seconds > 0 else { throw WorkspaceError.invalid }
        if let prior {
            guard prior["cwd"] as? String == cwd, agents.count == 1 else { throw WorkspaceError.forbidden }
            guard prior["ended"] != nil else { throw WorkspaceError.busy }
            guard prior["resumable"] as? Bool == true, prior["nativeId"] != nil else { throw WorkspaceError.resume }
        }
        let tasks = agents.map {
            AgentTask(parent: parent, agent: $0, text: query, conversation: prior?["conversation"] as? String)
        }
        let now = Date().timeIntervalSince1970
        var seq = turn?.requestSeq ?? 0
        let display = "/" + agents.compactMap { $0["name"] as? String }.joined(separator: ", /") + " " + query
        try store.transaction {
            if turn == nil {
                guard display.utf8.count <= 524288 else { throw WorkspaceError.limit }
                seq = try store.append(parent, "user", display, at: now)
                try store.run("UPDATE sessions SET draft='',updated=? WHERE id=?", [now, parent])
            }
            if let prior {
                // Only the newest task owns the native thread. Keep old results immutable.
                try store.run("UPDATE agent_tasks SET continued=1 WHERE id=?", [prior["id"]])
                try store.run("UPDATE sessions SET nativeId=NULL,resumable=0 WHERE id=?", [prior["id"]])
            }
            for task in tasks {
                let a = task.agent
                let mode =
                    a["provider"] as? String == "codex"
                    ? a["access"] as? String ?? "read-only" : a["mode"] as? String ?? ""
                try store.run(
                    """
                    INSERT INTO sessions(id,title,provider,cwd,model,effort,mode,updated,status,parentId,nativeId,resumable)
                    VALUES(?,?,?,?,?,?,?,?,'queued',?,?,?)
                    """,
                    [
                        task.id, a["title"] ?? a["name"], a["provider"], cwd, a["model"], a["effort"], mode, now,
                        parent,
                        prior?["nativeId"], prior?["resumable"] == nil ? nil : 1,
                    ])
                try store.run(
                    """
                    INSERT INTO agent_tasks(id,turnSeq,agentId,snapshot,created,conversation) VALUES(?,?,?,?,?,?)
                    """, [task.id, seq, a["id"], jsonText(a), now, task.conversation])
                _ = try store.append(task.id, "user", query, at: now)
            }
        }
        if turn == nil { message(parent, seq, "user", display, at: now) }
        turn?.submitted += tasks.count
        jobs += tasks
        for task in tasks {
            notify(["type": "task", "id": task.id, "parent": parent])
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(seconds)) { [weak self, weak task] in
                guard let self, let task else { return }
                self.stopTask(task, "timeout")
            }
        }
        drain()
        changed()
        return tasks
    }

    // No sleeping threads or polling. Skip saturated parents, preserve FIFO
    // within a chat, and serialize writers that target the same workspace.
    func drain() {
        guard !draining else { return }
        draining = true
        defer { draining = false }
        let busyParents = Set(jobs.filter { $0.reason != nil }.map(\.parent))
        for task in jobs where !task.started && task.reason == nil && !busyParents.contains(task.parent) {
            let live = jobs.filter(\.started)
            guard turns.count < 8, live.count < limits["global"]! else { break }
            if live.filter({ $0.parent == task.parent }).count >= limits["parallel"]! { continue }
            do {
                let session = try store.session(task.id)
                if task.agent["access"] as? String != "read-only",
                    let path = session["cwd"] as? String,
                    live.contains(where: { other in
                        guard other.agent["access"] as? String != "read-only", let folder = other.folder else {
                            return false
                        }
                        return path == folder || path.hasPrefix(folder + "/") || folder.hasPrefix(path + "/")
                            || path == "/" || folder == "/"
                    })
                {
                    continue
                }
                task.folder = session["cwd"] as? String
                task.started = true
                try store.run("UPDATE agent_tasks SET started=? WHERE id=?", [Date().timeIntervalSince1970, task.id])
                try start(["id": task.id, "text": task.text], child: task)
            } catch { fail(task.id, error) }
        }
    }

    func stopTask(_ task: AgentTask, _ reason: String) {
        guard task.reason == nil else { return }
        task.reason = reason
        if let turn = turns[task.id] {
            turn.cancelling = true
            turn.permissions.removeAll()
            providers.cancel(task.id)
        } else {
            do { try finish(task.id, "interrupted") } catch { fail(task.id, error) }
        }
    }

    func taskFinished(_ id: String, _ status: String) {
        defer { if !jobs.isEmpty { drain() } }
        guard let index = jobs.firstIndex(where: { $0.id == id }) else {
            if status == "interrupted" { cancelChildren(id) }
            return
        }
        let task = jobs.remove(at: index)
        providers.close(id)
        let now = Date().timeIntervalSince1970
        _ = try? store.run("UPDATE agent_tasks SET ended=?,reason=? WHERE id=?", [now, task.reason, id])
        if task.reason != "cancelled", turns[task.parent] == nil {
            _ = try? store.run(
                """
                UPDATE sessions SET updated=?,unread=(SELECT max(seq) FROM messages WHERE sessionId=?) WHERE id=?
                """, [now, task.parent, task.parent])
        }
        if !task.waiters.isEmpty {
            let response = taskResponse(id)
            for complete in task.waiters.values { complete(response) }
            task.waiters.removeAll()
        }
        notify(["type": "taskFinished", "id": id, "parent": task.parent])
    }

    func cancelChildren(_ parent: String) {
        let prior = draining
        draining = true
        for child in jobs where child.parent == parent { stopTask(child, "cancelled") }
        draining = prior
        drain()
    }

    func taskRows(_ parent: String, id: String? = nil) throws -> [Object] {
        let scope = id == nil ? "ORDER BY t.rowid DESC LIMIT 512" : "AND s.id=?"
        return try store.run(
            """
            SELECT s.id,s.id AS taskId,t.conversation AS sessionId,t.continued,s.resumable,s.title AS name,s.provider,s.model,s.effort,s.used,s.size,s.parentId,
                   coalesce(t.reason,s.status) AS status,t.turnSeq,t.created,t.started,t.ended,t.agentId,
                   json_extract(t.snapshot,'$.access') AS access, json_extract(t.snapshot,'$.temporary') AS temporary,
                   json_extract(t.snapshot,'$.name') AS agentName
            FROM sessions s JOIN agent_tasks t ON t.id=s.id WHERE s.parentId=? \(scope)
            """, [parent] + [id].compactMap { $0 })
    }

    func promoteTask(_ id: String) throws -> Object {
        guard jobs.allSatisfy({ $0.id != id }), try store.session(id)["parentId"] != nil else {
            throw WorkspaceError.busy
        }
        guard try store.run("SELECT 1 FROM agent_tasks WHERE id=? AND continued=0", [id]).first != nil else {
            throw WorkspaceError.resume
        }
        try store.transaction {
            try store.run(
                """
                UPDATE sessions SET parentId=NULL,unread=0,updated=?,
                  mode=CASE WHEN json_extract((SELECT snapshot FROM agent_tasks WHERE id=sessions.id),
                    '$.access')='full-access' THEN '' ELSE mode END WHERE id=?
                """, [Date().timeIntervalSince1970, id])
            try store.run("DELETE FROM agent_tasks WHERE id=?", [id])
        }
        changed()
        return ["id": id]
    }

    private func taskResponse(_ id: String) -> Object {
        do {
            guard
                var row = try store.run(
                    """
                    SELECT s.id,s.id AS taskId,t.conversation AS sessionId,s.resumable,t.continued,
                           coalesce(t.reason,s.status) AS status FROM sessions s JOIN agent_tasks t ON s.id=t.id WHERE s.id=?
                    """, [id]
                ).first
            else { throw WorkspaceError.missing }
            if jobs.contains(where: { $0.id == id }) { return ["result": row] }
            // Preserve all chunks of a long final reply, excluding internal tool traces.
            let messages = try store.run(
                """
                SELECT text,seq FROM messages WHERE sessionId=? AND role IN ('assistant','error')
                AND seq>coalesce((SELECT max(seq) FROM messages WHERE sessionId=? AND role IN ('tool','system')),0)
                ORDER BY seq
                """, [id, id], byteBudget: 4 << 20)
            let body = messages.compactMap { $0["text"] as? String }.joined()
            if let last = messages.last?["seq"] as? Int,
                try !store.run(
                    "SELECT 1 FROM messages WHERE sessionId=? AND seq>? AND role IN ('assistant','error') LIMIT 1",
                    [id, last]
                ).isEmpty
            {
                row["truncated"] = true
            }
            row["text"] =
                body.isEmpty
                ? (row["status"] as? String ?? "")
                : body + (row["truncated"] != nil ? "\n[Truncated. See full task in AI Hub.]" : "")
            return ["result": row]
        } catch { return ["error": error.localizedDescription] }
    }

    private func waitFor(_ id: String, _ seconds: Int?, _ complete: @escaping (Object) -> Void) throws {
        guard let task = jobs.first(where: { $0.id == id }) else {
            complete(taskResponse(id))
            return
        }
        guard task.waiters.count < 32 else { throw WorkspaceError.limit }
        let key = UUID()
        task.waiters[key] = complete
        if let seconds {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(max(1, min(7200, seconds)))) { [weak task] in
                task?.waiters.removeValue(forKey: key)?(["error": WorkspaceError.timeout.rawValue])
            }
        }
    }

    func delegate(_ parent: String, _ o: Object, complete: @escaping (Object) -> Void) {
        do {
            guard let turn = turns[parent], !turn.cancelling, !turn.revoked else { throw WorkspaceError.forbidden }
            let team = try teamMembers(store.session(parent)).filter {
                turn.authorized.contains($0["id"] as? String ?? "")
            }
            guard !team.isEmpty else { throw WorkspaceError.forbidden }
            let op = try string(o, "op")
            var result = Object()
            switch op {
            case "agents":
                result["agents"] = team.map(publicMember)
            case "run":
                var prior: Object?
                if o["resumeSessionId"] != nil {
                    let key = try string(o, "resumeSessionId")
                    guard
                        let record = try store.run(
                            """
                            SELECT s.id,s.cwd,s.nativeId,s.resumable,t.agentId,t.conversation,t.snapshot,t.ended
                            FROM agent_tasks t JOIN sessions s ON s.id=t.id
                            WHERE t.conversation=? AND t.continued=0 AND s.parentId=?
                            """, [key, parent]
                        ).first
                    else { throw WorkspaceError.forbidden }
                    prior = record
                }
                let agent = try resolveAgent(o, team, prior: prior)
                let task = try enqueue(parent, [agent], content(o, "query"), turn: turn, options: o, prior: prior)[0]
                if o["async"] as? Bool != true {
                    try waitFor(task.id, nil, complete)
                    return
                }
                result = [
                    "id": task.id, "taskId": task.id, "sessionId": task.conversation,
                    "status": task.started ? "running" : "queued",
                ]
            case "tasks", "status", "wait", "result", "cancel":
                let permitted = Set(team.compactMap { $0["id"] as? String })
                if op == "tasks" {
                    result["tasks"] = try taskRows(parent).filter {
                        permitted.contains($0["agentId"] as? String ?? "")
                    }
                    break
                }
                let id = try string(o, "id")
                guard let row = try taskRows(parent, id: id).first,
                    permitted.contains(row["agentId"] as? String ?? "")
                else {
                    throw WorkspaceError.forbidden
                }
                if op == "wait" {
                    try waitFor(id, o["timeout"] as? Int, complete)
                    return
                }
                if op == "cancel", let task = jobs.first(where: { $0.id == id }) {
                    stopTask(task, "cancelled")
                    result = ["id": id, "taskId": id, "sessionId": task.conversation, "status": "cancelled"]
                    break
                }
                if op == "result" || op == "cancel" {
                    complete(taskResponse(id))
                    return
                }
                result = row
            default: throw WorkspaceError.forbidden
            }
            complete(["result": result])
        } catch { complete(["error": error.localizedDescription]) }
    }
}
