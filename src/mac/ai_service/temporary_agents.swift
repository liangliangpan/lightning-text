import Foundation

// Use only advertised IDs. Merely opening the picker must never launch a harness.
let elevatedModes = ["full-access", "danger-full-access", "bypassPermissions", "bypass_permissions", "yolo"]

func fullAccessMode(_ provider: Object) -> String? {
    if provider["id"] as? String == "codex" { return "danger-full-access" }
    return (provider["modes"] as? [String])?.first(where: elevatedModes.contains)
}

extension AIWorkspace {
    func recentTeam() throws -> Object {
        guard let data = try store.run("SELECT payload FROM team_preset WHERE id=1").first?["payload"] as? String
        else { return [:] }
        return try JSONSerialization.jsonObject(with: Data(data.utf8)) as? Object ?? [:]
    }

    func temporary(_ session: Object) throws -> [Object] {
        let ids = (session["team"] as? String ?? "").split(separator: ",").filter { $0.first == "t" }
        guard !ids.isEmpty else { return [] }
        let providers = providerList()
        let placeholders = ids.map { _ in "?" }.joined(separator: ",")
        let rows = try store.run(
            """
            SELECT 't' || number AS id,provider,model,effort,access,mode FROM temporary_agents
            WHERE parent=? AND number IN (\(placeholders)) ORDER BY number
            """, [session["id"]] + ids.map { Int($0.dropFirst()) })
        return rows.map { row in
            var a = row
            a["name"] = a["id"]
            a["temporary"] = true
            a["prompt"] = ""
            a["available"] = validCombination(row, providers)
            return a
        }
    }

    private func validCombination(_ row: Object, _ providers: [Object]) -> Bool {
        guard let p = providers.first(where: { $0["id"] as? String == row["provider"] as? String }),
            let model = row["model"] as? String, let effort = row["effort"] as? String
        else { return false }
        if row["access"] as? String == "full-access" && fullAccessMode(p) != row["mode"] as? String { return false }
        if !model.isEmpty && (p["models"] as? [String])?.contains(model) != true { return false }
        if effort.isEmpty { return true }
        let key = model.isEmpty ? (p["preferredModel"] as? String ?? "") : model
        let levels = (p["modelEfforts"] as? [String: [String]])?[key] ?? p["efforts"] as? [String]
        return levels?.contains(effort) == true
    }

    // Called in the same transaction as session creation / selection. Keep retired
    // numbers so an old short ID can never point to a different model or privilege.
    func saveTeam(_ session: Object, _ options: Object) throws -> String {
        let parent = try string(session, "id")
        let access = try string(options, "access", default: "read-only")
        guard session["parentId"] == nil, ["read-only", "workspace-write", "full-access"].contains(access),
            let items = (options["temporary"] ?? [Object]()) as? [Object], items.count <= 64
        else {
            throw WorkspaceError.invalid
        }
        let named = try checkedTeam(options).split(separator: ",").map(String.init)
        var ids = named
        var seen = Set<[String]>()
        var preset = [Object]()
        let providers = items.isEmpty ? [] : providerList()
        for item in items {
            let provider = try string(item, "provider")
            let model = try string(item, "model", default: "")
            let effort = try string(item, "effort", default: "")
            guard seen.insert([provider, model]).inserted else { throw WorkspaceError.invalid }
            let p = providers.first { $0["id"] as? String == provider } ?? [:]
            let mode = access == "full-access" ? fullAccessMode(p) ?? "" : ""
            let row = ["provider": provider, "model": model, "effort": effort, "access": access, "mode": mode]
            guard validCombination(row, providers) else { throw WorkspaceError.unavailable }
            preset.append(["provider": provider, "model": model, "effort": effort])
            if parent.isEmpty { continue }
            let fields = [parent, provider, model, effort, access, mode]
            let prior =
                try store.run(
                    """
                    SELECT number FROM temporary_agents WHERE parent=? AND provider=? AND model=?
                    AND effort=? AND access=? AND mode=?
                    """, fields
                ).first?["number"] as? Int
            let number: Int
            if let prior {
                number = prior
            } else {
                number =
                    try store.run(
                        "SELECT coalesce(max(number),0)+1 AS n FROM temporary_agents WHERE parent=?",
                        [parent]
                    ).first?["n"] as? Int ?? 1
                try store.run(
                    "INSERT INTO temporary_agents(parent,provider,model,effort,access,mode,number) VALUES(?,?,?,?,?,?,?)",
                    fields + [number] as [Any])
            }
            ids.append("t\(number)")
        }
        let team = ids.joined(separator: ",")
        if !parent.isEmpty { try store.run("UPDATE sessions SET team=? WHERE id=?", [team, parent]) }
        if !team.isEmpty || !preset.isEmpty {
            let payload: Object = ["agents": named, "temporary": preset, "access": access]
            try store.run("INSERT OR REPLACE INTO team_preset VALUES(1,?)", [jsonText(payload)])
        }
        return team
    }

    func publicMember(_ a: Object) -> Object {
        if a["temporary"] as? Bool == true {
            return [
                "temp": a["id"]!, "harness": a["provider"]!, "model": a["model"]!, "effort": a["effort"]!,
                "access": a["access"]!,
            ]
        }
        return a.filter { ["name", "description", "access"].contains($0.key) }
    }

    func resolveAgent(_ o: Object, _ team: [Object], prior: Object?) throws -> Object {
        let selector = ["agent", "temp", "harness", "resumeSessionId"].filter { o[$0] != nil }
        guard selector.count == 1,
            Set(o.keys).isSubset(of: [
                "op", "agent", "temp", "harness", "resumeSessionId", "model", "effort", "title", "query", "async",
                "timeout", "cwd",
            ]),
            selector[0] == "harness" || (o["model"] == nil && o["effort"] == nil)
        else { throw WorkspaceError.invalid }
        let value = try string(o, selector[0])
        let model = try string(o, "model", default: "")
        let effort = try string(o, "effort", default: "")
        guard
            var a = team.first(where: { item in
                let temporary = item["temporary"] as? Bool == true
                switch selector[0] {
                case "resumeSessionId": return item["id"] as? String == prior?["agentId"] as? String
                case "agent": return !temporary && item["name"] as? String == value
                case "temp": return temporary && item["id"] as? String == value
                default:
                    return temporary && item["provider"] as? String == value
                        && item["model"] as? String == model && item["effort"] as? String == effort
                }
            })
        else { throw WorkspaceError.forbidden }
        if let prior {
            guard let raw = prior["snapshot"] as? String,
                let original = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? Object,
                ["id", "provider", "model", "effort", "mode", "access", "name", "prompt", "description"].allSatisfy({
                    original[$0] as? String == a[$0] as? String
                })
            else { throw WorkspaceError.forbidden }
            a["title"] = original["title"]
        }
        if o["title"] != nil {
            let title = try label(o, "title")
            guard title.count <= 96 else { throw WorkspaceError.limit }
            a["title"] = title
        }
        return a
    }
}
