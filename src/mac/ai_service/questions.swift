import Foundation

/// Transient, typed prompts. The page receives display data and returns values
/// in field order. Only the service owns RPC ids and builds protocol replies.
struct HubQuestion {
    enum Kind { case codex, form, choice, message }
    let kind: Kind
    let fields: [Object]
    let card: Object

    init?(_ kind: Kind, _ params: Object, from source: String) {
        guard let data = try? JSONSerialization.data(withJSONObject: params), data.count <= 128 << 10 else { return nil }
        var rows = [Object](), title = ""
        switch kind {
        case .codex, .message:
            guard let questions = params["questions"] as? [Object], !questions.isEmpty else { return nil }
            for (i, q) in questions.enumerated() {
                guard let text = q[kind == .message ? "title" : "question"] as? String, !text.isEmpty,
                      let id = kind == .message ? String(i) : q["id"] as? String, !id.isEmpty else { return nil }
                var choices = [[String: String]]()
                if let raw = q["options"], !(raw is NSNull) {
                    guard let options = raw as? [Any] else { return nil }
                    for option in options {
                        let spec = option as? Object
                        guard let label = kind == .message ? option as? String : spec?["label"] as? String else { return nil }
                        choices.append(["value": label, "label": label, "detail": spec?["description"] as? String ?? ""])
                    }
                }
                rows.append(["id":id, "title":q["header"] as? String ?? "", "text":text,
                             "type":"codex", "secret":q["isSecret"] as? Bool == true,
                             "other":kind == .message || q["isOther"] as? Bool == true,
                             "required":true, "options":choices])
            }
        case .choice:
            guard let tool = params["toolCall"] as? Object, let options = params["options"] as? [Object],
                  !options.isEmpty else { return nil }
            var choices = [[String: String]]()
            for option in options {
                guard let id = option["optionId"] as? String, let label = option["name"] as? String,
                      !label.isEmpty else { return nil }
                choices.append(["value":id, "label":label])
            }
            let input = tool["rawInput"] as? Object
            let text = input?["question"] as? String ?? tool["title"] as? String ?? ""
            let parts = (tool["content"] as? [Object] ?? []).compactMap { ($0["content"] as? Object)?["text"] as? String }
            rows.append(["id":"choice", "type":"string", "required":true, "options":choices,
                         "text":([text]+parts).filter { !$0.isEmpty }.joined(separator:"\n")])
        case .form:
            guard (params["mode"] as? String ?? "form") == "form", params["url"] == nil,
                  let schema = params["requestedSchema"] as? Object, schema["type"] as? String == "object",
                  let properties = schema["properties"] as? [String:Object] else { return nil }
            title = params["message"] as? String ?? ""
            let required = schema["required"] as? [String] ?? []
            guard Set(required).isSubset(of: properties.keys) else { return nil }
            // Preserve the agent's ordering of required fields (including Qoder q0…qN).
            for id in required + properties.keys.filter({ !required.contains($0) }).sorted() {
                guard let field = properties[id], let type = field["type"] as? String,
                      ["string","boolean","integer","number","array"].contains(type) else { return nil }
                var row: Object = ["id":id, "title":field["title"] as? String ?? id,
                                   "text":field["description"] as? String ?? "", "type":type,
                                   "required":required.contains(id)]
                for key in ["minLength","maxLength","minimum","maximum","minItems","maxItems","format"] {
                    row[key] = field[key]
                }
                let items = type == "array" ? field["items"] as? Object : field
                var choices = [[String:String]]()
                if let values = items?["enum"] as? [String] {
                    let names = items?["enumNames"] as? [String] ?? []
                    for (i, value) in values.enumerated() {
                        choices.append(["value":value, "label":i < names.count ? names[i] : value])
                    }
                } else if let list = (items?["oneOf"] ?? items?["anyOf"]) as? [Object] {
                    for item in list {
                        guard let value = item["const"] as? String else { return nil }
                        choices.append(["value":value,"label":item["title"] as? String ?? value,
                                        "detail":item["description"] as? String ?? ""])
                    }
                } else if type == "array" || items?["enum"] != nil || items?["oneOf"] != nil { return nil }
                guard type != "array" || !choices.isEmpty else { return nil }
                row["options"] = choices
                rows.append(row)
            }
            guard !title.isEmpty || !rows.isEmpty else { return nil }
        }
        guard rows.count <= 32, Set(rows.compactMap { $0["id"] as? String }).count == rows.count else { return nil }
        for row in rows {
            let choices = row["options"] as? [[String:String]] ?? []
            let values = Set(choices.compactMap { $0["value"] })
            guard choices.count <= 100, values.count == choices.count, !values.contains("") else { return nil }
        }
        self.kind = kind
        fields = rows
        card = ["id": UUID().uuidString, "kind":"question", "source":source, "text":title, "fields":rows,
                "form":kind == .form, "message":kind == .message,
                "blocking":kind != .message && (kind != .codex || params["isBlocking"] as? Bool != false)]
    }

    var cancelled: Object {
        switch kind {
        case .choice: return ["outcome":["outcome":"cancelled"]]
        case .form: return ["action":"cancel"]
        case .codex, .message: return ["answers":Object()]
        }
    }

    func response(_ input: Object) throws -> Object {
        if input["decision"] as? String == "cancel" { return cancelled }
        if kind == .form, input["decision"] as? String == "decline" { return ["action":"decline"] }
        guard input["decision"] as? String == "accept", let values = input["values"] as? [[String]],
              values.count == fields.count else { throw WorkspaceError.invalid }
        var content = Object(), budget = 64 << 10
        for (row, answers) in zip(fields, values) {
            guard let id = row["id"] as? String, let type = row["type"] as? String else { throw WorkspaceError.invalid }
            budget -= answers.reduce(0) { $0 + $1.utf8.count }
            guard budget >= 0 else { throw WorkspaceError.limit }
            let choices = (row["options"] as? [[String:String]] ?? []).compactMap { $0["value"] }
            if type == "codex" {
                guard answers.count == 2 else { throw WorkspaceError.invalid }
                let choice = answers[0], note = answers[1]
                let hasNote = !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                guard (choice.isEmpty ? hasNote : choices.contains(choice)) else { throw WorkspaceError.invalid }
                var result = choice.isEmpty ? [] : [choice]
                if hasNote { result.append(kind == .message ? note : "user_note: " + note) }
                content[id] = ["answers":result]
                continue
            }
            if answers.isEmpty && row["required"] as? Bool != true { continue }
            if type == "array" {
                guard answers.count >= (row["minItems"] as? Int ?? 0),
                      answers.count <= (row["maxItems"] as? Int ?? choices.count),
                      Set(answers).count == answers.count, Set(answers).isSubset(of: choices) else { throw WorkspaceError.invalid }
                content[id] = answers
                continue
            }
            guard answers.count == 1, let value = answers.first,
                  choices.isEmpty || choices.contains(value) else { throw WorkspaceError.invalid }
            if kind == .choice { return ["outcome":["outcome":"selected","optionId":value]] }
            switch type {
            case "boolean":
                guard let value = Bool(value) else { throw WorkspaceError.invalid }
                content[id] = value
            case "number", "integer":
                guard let n = Double(value), n.isFinite, n >= (row["minimum"] as? Double ?? -.infinity),
                      n <= (row["maximum"] as? Double ?? .infinity) else { throw WorkspaceError.invalid }
                if type == "integer" {
                    guard let n = Int(value) else { throw WorkspaceError.invalid }
                    content[id] = n
                } else { content[id] = n }
            default:
                let count = value.unicodeScalars.count
                guard count >= (row["minLength"] as? Int ?? 0), count <= (row["maxLength"] as? Int ?? Int.max)
                else { throw WorkspaceError.invalid }
                content[id] = value
            }
        }
        return kind == .form ? ["action":"accept","content":content] : ["answers":content]
    }
}
