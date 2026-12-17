import Foundation

typealias Object = [String: Any]
private let messageBytes = 512 * 1024

func string(_ object: Object, _ key: String, default fallback: String? = nil,
                    max: Int = 256) throws -> String {
    if object[key] == nil || object[key] is NSNull, let fallback { return fallback }
    guard let value = object[key] as? String,
          !value.unicodeScalars.contains(where: { $0.value < 32 }) else { throw WorkspaceError.invalid }
    guard value.utf8.count <= max else { throw WorkspaceError.limit }
    return value
}

func label(_ object: Object, _ key: String) throws -> String {
    let text = try string(object, key, max: 512).trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { throw WorkspaceError.invalid }
    return text
}

func content(_ object: Object, _ key: String) throws -> String {
    guard let text = object[key] as? String else { throw WorkspaceError.invalid }
    guard text.utf8.count <= messageBytes else { throw WorkspaceError.limit }
    return text
}

func canonicalDirectory(_ path: String) throws -> String {
    var directory: ObjCBool = false
    guard path.hasPrefix("/"), path.utf8.count <= 1024, !path.contains("\0"),
          FileManager.default.fileExists(atPath: path, isDirectory: &directory), directory.boolValue else {
        throw WorkspaceError.directory
    }
    return URL(fileURLWithPath: path).resolvingSymlinksInPath().path
}

final class Turn {
    var submitted = 0
    var revoked = false
    var authorized = Set<String>()
    var requestSeq = 0
    var binding: (String, Int)?
    var startingBranch = false
    var seq: Int?
    var role = ""
    var item = ""
    var activity: Object?
    var buffer = ""
    var dirty = false
    var scheduled = false
    var bytes = 0
    var cancelling = false
    var permissions = [Object]()
}

final class AIWorkspace {
    let store: WorkspaceStore
    let memory: HubMemory
    let notify: (Object) -> Void
    var jobs = [AgentTask]()
    var draining = false
    lazy var providers = AIProviders(home: memory.directory, delegate: { [weak self] parent, options, reply in
        self?.delegate(parent, options, complete: reply)
    }) { [weak self] id, event in
        self?.receive(id, event)
    }
    var limits = AIWorkspace.defaults
    var turns = [String: Turn]()
    var busy: Bool { !jobs.isEmpty || !turns.isEmpty || providers.signingIn }
    private var cachedChoices = [String: Object]()

    init(directory: String, notify: @escaping ([String: Any]) -> Void) throws {
        store = try WorkspaceStore(directory: directory)
        memory = HubMemory(directory: directory, store: store)
        // An unreadable memory must not prevent opening existing conversations.
        try? memory.ensureFile()
        _ = try? memory.prompt("")
        self.notify = notify
        for item in try store.run("SELECT * FROM agent_limits") {
            if let key = item["key"] as? String, let value = item["value"] as? Int, Self.bounds[key]?.contains(value) == true {
                limits[key] = value
            }
        }
        for row in try store.run("SELECT provider,payload FROM capabilities") {
            guard let id = row["provider"] as? String, let payload = row["payload"] as? String,
                  let saved = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? Object else { continue }
            cachedChoices[id] = choices(saved)
        }
    }

    func changed() { notify(["type": "state"]) }

    // Only negotiated selectors survive a restart. Never cache process state, quota or account data.
    private func choices(_ details: Object) -> Object {
        var result = Object()
        for key in ["models", "modes", "efforts"] { result[key] = details[key] as? [String] }
        result["modelEfforts"] = details["modelEfforts"] as? [String: [String]]
        result["modelLabels"] = details["modelLabels"] as? [String: String]
        return result
    }

    private func cacheChoices(_ id: String) {
        guard let details = providers.list().first(where: { $0["id"] as? String == id }) else { return }
        // Fresh capabilities replace the previous snapshot, including removed selectors.
        cachedChoices[id] = nil
        let current = choices(details)
        guard let data = try? JSONSerialization.data(withJSONObject: current, options: [.sortedKeys]),
              data.count <= 128 * 1024 else { return }
        _ = try? store.run("""
            INSERT INTO capabilities(provider,payload) VALUES(?,?)
            ON CONFLICT(provider) DO UPDATE SET payload=excluded.payload WHERE payload<>excluded.payload
            """, [id, String(decoding: data, as: UTF8.self)])
    }

    func providerList() -> [Object] {
        providers.list().compactMap { provider in
            guard provider["available"] as? Bool == true else { return nil }
            guard let id = provider["id"] as? String, let prior = cachedChoices[id] else { return provider }
            return provider.merging(prior) { live, _ in live }
        }.map { (item: Object) -> Object in
            var result = item
            if item["id"] as? String == "dsh" { providers.includeDesktop(in: &result) }
            if (item["models"] as? [String] ?? []).isEmpty, let current = item["currentModel"] as? String {
                result["models"] = [current]
            }
            // Keep child policy tied to advertised capabilities. Main chats
            // also support launch-time policies before the first ACP handshake.
            result["fullAccessMode"] = fullAccessMode(item)
            result["defaultChatMode"] = Self.defaultChatMode
            result["chatModes"] = ((item["modes"] as? [String]) ?? []).filter { !elevatedModes.contains($0) } + ["full-access"]
            return result
        }
    }

    // Only a fresh main chat gets this default. Empty mode is an explicit
    // request for the harness default, including when restoring older chats.
    private static let defaultChatMode = "full-access"
    private static let defaultDirectory = FileManager.default.homeDirectoryForCurrentUser
        .resolvingSymlinksInPath().appendingPathComponent("Documents/aihub", isDirectory: true).path

    private func addDirectory(_ path: String) throws -> String {
        let cwd = try canonicalDirectory(path)
        if try store.run("SELECT 1 FROM directories WHERE path=?", [cwd]).isEmpty {
            try store.checkCapacity("directories", max: 256)
            try store.run("INSERT INTO directories VALUES(?)", [cwd])
        }
        return cwd
    }

    func validateDirectory(_ path: String) throws {
        // Merely listing workspaces must not touch Documents or trigger a privacy prompt.
        if path == Self.defaultDirectory {
            do {
                if !FileManager.default.fileExists(atPath: path) {
                    try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true,
                                                            attributes: [.posixPermissions: 0o700])
                }
                guard try canonicalDirectory(path) == path else { throw WorkspaceError.defaultDirectory }
            } catch { throw WorkspaceError.defaultDirectory }
            _ = try addDirectory(path)
            return
        }
        guard try canonicalDirectory(path) == path,
              try !store.run("SELECT 1 FROM directories WHERE path=?", [path]).isEmpty else {
            throw WorkspaceError.directory
        }
    }

    private func groupID(_ options: Object) throws -> String? {
        let group = try string(options, "groupId", default: "")
        if group.isEmpty { return nil }
        guard try !store.run("SELECT 1 FROM groups WHERE id=?", [group]).isEmpty else {
            throw WorkspaceError.missing
        }
        return group
    }

    func request(_ action: String, _ options: [String: Any]) throws -> [String: Any] {
        switch action {
        case "agentRun": return try manual(options)
        case "taskList":
            let parent = try string(options,"id")
            let session = try store.session(parent)
            return ["tasks": try taskRows(parent), "team": session["team"] as? String ?? "",
                    "temporary": try temporary(session)]
        case "promoteTask": return try promoteTask(string(options,"id"))
        case "agentList", "agentLimits", "agentSave", "agentDelete", "team": return try registry(action, options)
        case "state":
            var state: Object = ["defaultDirectory": Self.defaultDirectory]
            if let project = options["project"] as? String { state["project"] = try? addDirectory(project) }
            state["sessions"] = try store.sessions(query: string(options, "query", default: "", max: 1024))
            state["groups"] = try store.run("SELECT * FROM groups ORDER BY rowid")
            state["directories"] = try store.run("SELECT path FROM directories ORDER BY rowid DESC")
                .compactMap { $0["path"] as? String }
            state["providers"] = providerList()
            return state
        case "memoryTree": return try memory.tree()
        case "memoryFile", "readMemory":
            let key = try string(options, "key", default: "Agents.md", max: 262)
            return try memory.document(key, includeText: action == "readMemory")
        case "memorySave":
            return ["saved": try memory.save(content(options, "text"), kind: string(options, "kind"))]
        case "qoderLogin": try providers.signIn()
        case "antigravityLogin": try providers.signInAntigravity()
        case "stats":
            if options["refresh"] as? Bool == true { providers.refresh(automatic: options["automatic"] as? Bool == true) }
            return ["providers": providerList()]
        case "addDirectory": return ["path": try addDirectory(string(options, "path", max: 1024))]
        case "directory":
            let id = try string(options, "id", default: "")
            let path = try id.isEmpty ? string(options, "cwd", max: 1024)
                                      : store.session(id)["cwd"] as? String ?? ""
            try validateDirectory(path)
            return ["path": path]
        case "group":
            let name = try label(options, "name")
            var id = try string(options, "id", default: "")
            if id.isEmpty {
                try store.checkCapacity("groups", max: 256)
                id = UUID().uuidString
                try store.run("INSERT INTO groups VALUES(?,?)", [id, name])
            } else {
                guard try !store.run("SELECT 1 FROM groups WHERE id=?", [id]).isEmpty else {
                    throw WorkspaceError.missing
                }
                try store.run("UPDATE groups SET name=? WHERE id=?", [name, id])
            }
            changed()
            return ["id": id, "name": name]
        case "deleteGroup":
            try store.run("DELETE FROM groups WHERE id=?", [string(options, "id")])
            changed()
            return [:]
        case "fork":
            let result = try store.branch(options)
            changed()
            return result
        case "create":
            let id = UUID().uuidString
            let provider = try string(options, "provider")
            guard providers.list().contains(where: { $0["id"] as? String == provider && $0["available"] as? Bool == true }) else {
                throw WorkspaceError.unavailable
            }
            let cwd = try string(options, "cwd", default: Self.defaultDirectory, max: 1024)
            try validateDirectory(cwd)
            let title = try options["title"] == nil ? provider : label(options, "title")
            try store.checkCapacity("sessions", max: 2000)
            try store.transaction {
                try store.run("""
                    INSERT INTO sessions(id,title,groupId,provider,cwd,model,effort,mode,updated,draft)
                    VALUES(?,?,?,?,?,?,?,?,?,?)
                    """, [id, title, groupID(options), provider, cwd, string(options, "model", default: ""),
                          string(options, "effort", default: ""), string(options, "mode", default: Self.defaultChatMode),
                          Date().timeIntervalSince1970, options["draft"] == nil ? "" : content(options, "draft")])
                if options["agents"] != nil {
                    _ = try saveTeam(store.session(id), options)
                }
            }
            changed()
            var created = try store.session(id)
            created["temporary"] = try temporary(created)
            return created
        case "markRead":
            let id = try string(options, "id")
            guard let through = options["through"] as? Int, through > 0 else { throw WorkspaceError.invalid }
            try store.run("UPDATE sessions SET unread=0 WHERE id=? AND unread=?", [id, through])
            changed()
        case "history":
            let id = try string(options, "id")
            if let turn = turns[id] { try flush(id, turn) }
            let before = options["before"] as? Int ?? Int.max
            let limit = min(100, max(1, options["limit"] as? Int ?? 60))
            var reply = try store.history(id, before: before, limit: limit)
            if var session = reply["session"] as? Object {
                session["temporary"] = try temporary(session)
                reply["session"] = session
            }
            let provider = (reply["session"] as? Object)?["provider"] as? String
            reply["provider"] = providerList().first { $0["id"] as? String == provider }
            reply["permission"] = turns[id]?.permissions.first
            reply["activity"] = turns[id]?.activity
            reply["activeSeq"] = turns[id]?.seq
            return reply
        case "update":
            let id = try string(options, "id")
            _ = try store.session(id)
            var fields = [String]()
            var values = [Any?]()
            if options["draft"] != nil {
                fields.append("draft=?")
                values.append(try content(options, "draft"))
            }
            let draftFields = fields.count
            if options["title"] != nil {
                fields.append("title=?")
                values.append(try label(options, "title"))
            }
            if options["groupId"] != nil {
                fields.append("groupId=?")
                values.append(try groupID(options))
            }
            for key in ["pinned", "archived"] where options[key] != nil {
                guard let flag = options[key] as? Bool else { throw WorkspaceError.invalid }
                fields.append("\(key)=?")
                values.append(flag ? 1 : 0)
            }
            guard !fields.isEmpty else { throw WorkspaceError.invalid }
            try store.run("UPDATE sessions SET \(fields.joined(separator: ",")) WHERE id=?", values + [id])
            if fields.count != draftFields { changed() }
        case "delete":
            let id = try string(options, "id")
            guard turns[id] == nil, !jobs.contains(where: { $0.parent == id || $0.id == id }) else { throw WorkspaceError.busy }
            try store.run("DELETE FROM sessions WHERE id=?", [id])
            providers.close(id)
            changed()
        case "send":
            let id = try string(options, "id")
            if options["steer"] as? Bool == true, let turn = turns[id] {
                try steer(id, turn, options)
            } else {
                // The original turn may have finished between keydown and delivery.
                try start(options)
            }
        case "cancel":
            let id = try string(options, "id")
            if let job = jobs.first(where:{ $0.id == id }) {
                stopTask(job,"cancelled")
                return [:]
            }
            cancelChildren(id)
            if let turn = turns[id], !turn.cancelling {
                turn.cancelling = true
                turn.permissions.removeAll()
                providers.cancel(id)
            }
        case "approve":
            let id = try string(options, "id")
            let request = try string(options, "requestId")
            let option = try string(options, "optionId")
            guard let turn = turns[id], !turn.cancelling,
                  let first = turn.permissions.first, first["id"] as? String == request,
                  let choices = first["options"] as? [Object],
                  choices.contains(where: { $0["id"] as? String == option }) else {
                throw WorkspaceError.expired
            }
            try providers.approve(id, requestId: request, optionId: option)
            guard turns[id] === turn else { return [:] }
            turn.permissions.removeFirst()
            if let next = turn.permissions.first {
                // The host clears its waiting indicator on the approval reply.
                // Deliver the next prompt after that reply, never before it.
                DispatchQueue.main.async { [weak self, weak turn] in
                    guard let self, let turn, self.turns[id] === turn,
                          turn.permissions.first?["id"] as? String == next["id"] as? String else { return }
                    self.notify(["type": "permission", "id": id, "permission": next])
                }
            } else {
                try store.run("UPDATE sessions SET status='running' WHERE id=?", [id])
                changed()
            }
        default: throw WorkspaceError.invalid
        }
        return [:]
    }

    func start(_ options: Object, child: AgentTask? = nil) throws {
        let id = try string(options, "id")
        guard turns[id] == nil, turns.count < 8 else { throw WorkspaceError.busy }
        let text = try content(options, "text")
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw WorkspaceError.invalid }
        var session = try store.session(id)
        guard (session["parentId"] == nil) == (child == nil) else { throw WorkspaceError.forbidden }
        try validateDirectory(session["cwd"] as? String ?? "")
        for key in ["model", "effort", "mode"] where options[key] != nil {
            session[key] = try string(options, key)
        }
        let typed = options["typed"] as? String
        if let typed, !text.hasPrefix(typed) { throw WorkspaceError.invalid }
        var prompt = try memory.prompt(text, referenceText: child == nil ? typed : "")
        try prompt.attach(options["images"])
        var members = [Object]()
        if let child {
            prompt.guidance = try childPolicy(child.agent)
            session["childAccess"] = child.agent["access"]
        } else {
            if let seq = session["forkSeq"] as? Int, session["nativeId"] == nil {
                let point = try store.branchPoint(id,seq)
                let history = { [store] in try store.branchHistory(id,through:seq) }
                session["sourceNative"] = point["thread"]
                if session["provider"] as? String == "codex", point["thread"] != nil, point["turn"] != nil {
                    session["sourceTurn"] = point["turn"]
                    prompt.fallback = history
                } else {
                    prompt.branch = try history()
                }
            }
            members = try teamMembers(session)
            prompt.guidance = try parentPolicy(members)
            session["collaboration"] = Set(members.map { $0["temporary"] == nil ? "named" : "temporary" })
                .sorted().joined(separator: "-")

        }
        let now = Date().timeIntervalSince1970
        var seq = 0
        var started = false
        do {
            try store.transaction {
                try store.run("""
                    UPDATE sessions SET model=?, effort=?, mode=?, updated=?, status='running', unread=0, draft='' WHERE id=?
                    """, [session["model"], session["effort"], session["mode"], now, id])
                if child == nil { seq = try store.append(id, "user", text) }
                try providers.send(session: session, prompt: prompt)
                started = true
            }
        } catch {
            // A failed COMMIT must not leave a prompt queued without a corresponding local turn.
            if started { providers.close(id) }
            throw error
        }
        turns[id] = Turn()
        turns[id]?.authorized = Set(members.compactMap { $0["id"] as? String })
        turns[id]?.requestSeq = seq
        turns[id]?.startingBranch = session["forkSeq"] != nil && session["nativeId"] == nil
        if child == nil { message(id, seq, "user", text) }
        changed()
    }

    private func steer(_ id: String, _ turn: Turn, _ options: Object) throws {
        guard !turn.cancelling, turn.permissions.isEmpty else { throw WorkspaceError.busy }
        let session = try store.session(id)
        guard session["parentId"] == nil else { throw WorkspaceError.forbidden }
        let text = try content(options, "text")
        let typed = options["typed"] as? String
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              typed.map({ text.hasPrefix($0) }) ?? true else { throw WorkspaceError.invalid }
        var input = try memory.prompt(text, referenceText: typed)
        try input.attach(options["images"])
        let deliver = try providers.prepareSteer(id, input)
        // Separate the two sides of a user message even if the CLI keeps
        // streaming deltas for the very same item. Commit before posting RPC.
        try flush(id, turn)
        var seq = 0
        try store.transaction {
            seq = try store.append(id, "user", text)
            try store.run("UPDATE sessions SET draft='',updated=? WHERE id=?", [Date().timeIntervalSince1970, id])
        }
        turn.requestSeq = seq
        turn.role = ""
        turn.seq = nil
        turn.buffer = ""
        turn.activity = nil
        message(id, seq, "user", text)
        deliver()
        changed()
    }

    func message(_ id: String, _ seq: Int, _ role: String, _ text: String) {
        notify(["type": "message", "id": id, "message": ["seq": seq, "role": role, "text": text]])
    }

    private func flush(_ id: String, _ turn: Turn) throws {
        guard turn.dirty else { return }
        let seq: Int
        if let existing = turn.seq {
            seq = existing
            try store.run("UPDATE messages SET text=? WHERE seq=?", [turn.buffer, seq])
        } else {
            seq = try store.append(id, turn.role, turn.buffer)
            turn.seq = seq
        }
        turn.dirty = false
        message(id, seq, turn.role, turn.buffer)
    }

    private func delta(_ id: String, _ turn: Turn, _ role: String, _ text: String, item: String = "") throws {
        guard !text.isEmpty else { return }
        turn.bytes += text.utf8.count
        guard turn.bytes <= 16 * 1024 * 1024 else { throw WorkspaceError.limit }
        // An item boundary separates two independent messages even when
        // their role is identical. Plan updates replace a snapshot in place.
        if role == "plan" && turn.role == role { turn.buffer = "" }
        if role != "tool" { turn.activity = nil }
        var rest = text[...]
        while !rest.isEmpty {
            if role != turn.role || item != turn.item || turn.buffer.utf8.count + rest.utf8.count > messageBytes {
                try flush(id, turn)
                turn.role = role
                turn.item = item
                turn.seq = nil
                turn.buffer = ""
            }
            if rest.utf8.count <= messageBytes {
                turn.buffer.append(contentsOf: rest)
                rest = ""
            } else {
                // Split large tool output at a Unicode scalar boundary, even for very long graphemes.
                var cut = rest.utf8.index(rest.startIndex, offsetBy: messageBytes)
                while rest.utf8[cut] & 0xc0 == 0x80 { cut = rest.utf8.index(before: cut) }
                turn.buffer = String(rest[..<cut])
                rest = rest[cut...]
            }
            turn.dirty = true
        }
        // Paint the first chunk immediately. Coalesce the following tokens
        // so a fast generator cannot force a database write per token.
        if turn.seq == nil { try flush(id, turn) }
        guard !turn.scheduled else { return }
        turn.scheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(100)) { [weak self, weak turn] in
            guard let self, let turn, self.turns[id] === turn else { return }
            turn.scheduled = false
            do { try self.flush(id, turn) } catch { self.fail(id, error) }
        }
    }

    private func receive(_ id: String, _ event: Object) {
        let type = event["type"] as? String
        if type == "qoderLogin" || type == "antigravityLogin" { notify(event); changed(); return }
        if type == "state" {
            if let provider = event["capabilities"] as? String { cacheChoices(provider) }
            changed()
            return
        }
        guard let turn = turns[id] else { return }
        do {
            switch type {
            case "bound":
                let native = try string(event, "nativeId", max: 1024)
                guard !native.isEmpty else { throw WorkspaceError.invalid }
                let resumable = event["resumable"] as? Bool == true ? 1 : 0
                if turn.startingBranch {
                    // If the first request fails before accepting the history,
                    // a retry must still seed a fresh and independent branch.
                    turn.binding = (native,resumable)
                } else {
                    try store.run("UPDATE sessions SET nativeId=?,resumable=? WHERE id=?", [native,resumable,id])
                }
            case "delta":
                guard let role = event["role"] as? String, ["assistant","commentary","summary","plan","tool","system"].contains(role),
                      let text = event["text"] as? String else { throw WorkspaceError.invalid }
                try delta(id, turn, role, text, item: event["item"] as? String ?? "")
            case "activity":
                var signal = event
                signal["id"] = id
                turn.activity = signal
                notify(signal)
            case "usage":
                guard let used = event["used"] as? Int, let size = event["size"] as? Int else { return }
                try store.run("UPDATE sessions SET used=?,size=? WHERE id=?", [used, size, id])
                notify(["type": "usage", "id": id, "used": used, "size": size])
            case "permission":
                guard !turn.cancelling else { return }
                try flush(id, turn)
                guard let permission = event["permission"] as? Object,
                      let request = permission["id"] as? String, !request.isEmpty,
                      let choices = permission["options"] as? [Object], !choices.isEmpty,
                      turn.permissions.count < 16 else { throw WorkspaceError.limit }
                turn.permissions.append(permission)
                if turn.permissions.count == 1 {
                    try store.run("UPDATE sessions SET status='waiting' WHERE id=?", [id])
                    notify(["type": "permission", "id": id, "permission": permission])
                    changed()
                }
            case "done":
                try flush(id, turn)
                let status = turn.cancelling ? "interrupted" : event["status"] as? String ?? "error"
                if !turn.cancelling, let error = event["error"] as? String, !error.isEmpty {
                    try delta(id, turn, "error", error)
                    try flush(id, turn)
                }
                try finish(id, status, reply: event["reply"] as? Object)
            default: break
            }
        } catch { fail(id, error) }
    }

    func finish(_ id: String, _ status: String, reply: Object? = nil) throws {
        var unread = 0
        let turn = turns[id]
        if status != "idle", turn?.startingBranch == true { providers.close(id) }
        if status == "idle" || status == "error" {
            let row = try store.run("SELECT max(seq) AS last FROM messages WHERE sessionId=?", [id]).first
            unread = row?["last"] as? Int ?? 0
        }
        var point: Int?
        try store.transaction {
            if status == "idle" {
                if let (native,resumable) = turn?.binding {
                    try store.run("UPDATE sessions SET nativeId=?,resumable=? WHERE id=?", [native,resumable,id])
                }
                if let reply, let turn, turn.requestSeq != 0, turn.role == "assistant", let seq = turn.seq {
                    try store.run("UPDATE messages SET reply=? WHERE sessionId=? AND seq=?", [jsonText(reply),id,seq])
                    point = seq
                }
            }
            try store.run("UPDATE sessions SET status=?,updated=?,unread=? WHERE id=?",
                          [status, Date().timeIntervalSince1970, unread, id])
        }
        completed(id, status, unread, point)
    }

    private func completed(_ id: String, _ status: String, _ unread: Int = 0, _ point: Int? = nil) {
        turns.removeValue(forKey: id)
        taskFinished(id,status)
        var event: Object = ["type": "done", "id": id, "status": status, "unread": unread]
        event["forkableSeq"] = point
        notify(event)
        changed()
    }

    func fail(_ id: String, _ error: Error) {
        // Preserve the tail of an otherwise valid stream when a later chunk exceeds its limit.
        if let turn = turns.removeValue(forKey: id) { try? flush(id, turn) }
        providers.close(id)
        let text = error.localizedDescription
        if let seq = try? store.append(id, "error", text) { message(id, seq, "error", text) }
        do { try finish(id, "error") }
        catch { completed(id, "error") }
    }

    func shutdown() {
        for (id, turn) in turns {
            try? flush(id, turn)
            _ = try? store.run("UPDATE sessions SET status='interrupted' WHERE id=?", [id])
        }
        turns.removeAll()
        providers.shutdown()
    }
}
