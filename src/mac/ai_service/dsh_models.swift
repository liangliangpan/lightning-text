import Foundation

/// DSH Desktop and ACP have independent profiles. Import only the model
/// declarations that Desktop writes. Never apply the desktop UI, permission,
/// plug-in or account entries to an automation client.
struct DSHModels {
    private typealias Object = [String: Any]
    private(set) var models = [String]()
    private(set) var labels = [String: String]()
    private(set) var efforts = [String: [String]]()
    private(set) var preferred: String?
    private(set) var reasoning: String?
    private var routes = [String: Object]()

    static func load() -> Self? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let base = ProcessInfo.processInfo.environment["DSH_HOME"].flatMap {
            $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : nil
        } ?? home.appendingPathComponent(".dsh")
        func profile(_ name: String) -> String? {
            let file = base.appendingPathComponent("profiles/\(name)/cordis.patch.yml")
            let fd = open(file.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW)
            guard fd >= 0 else { return nil }
            defer { close(fd) }
            var st = stat()
            guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, (1...524288).contains(st.st_size) else { return nil }
            var bytes = [UInt8](repeating: 0, count: Int(st.st_size))
            guard read(fd, &bytes, bytes.count) == st.st_size else { return nil }
            return String(bytes: bytes, encoding: .utf8)
        }
        guard let text = profile("desktop") else { return nil }
        // An explicit ACP default takes precedence, without hiding unrelated
        // desktop providers. Leave conflicting routes to the native profile.
        let acp = profile("acp") ?? ""
        var result = Self(text, excluding: Set(Self(acp).routes.keys))
        if acp.contains("agent-default-model") {
            result.preferred = nil
            result.reasoning = nil
        }
        return result.models.isEmpty ? nil : result
    }

    // Deliberately a subset of the Desktop-generated block format. Rebuild
    // the payload from known fields rather than copying arbitrary YAML.
    private init(_ text: String, excluding: Set<String> = []) {
        var section = "", provider = "", field = ""
        var preferredRoute = "", preferredModel = "", preferredEffort = ""
        var route = Object(), entries = [Object](), model = Object()
        func finishModel() {
            if model["id"] != nil { entries.append(model) }
            model = [:]
        }
        func finishRoute() {
            finishModel()
            defer { entries = []; route = [:]; provider = "" }
            guard !provider.isEmpty, !excluding.contains(provider), !entries.isEmpty, route["api"] != nil,
                  let env = route["apiKeyEnv"] as? String, !env.isEmpty,
                  env.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }),
                  let endpoint = route["baseURL"] as? String, let url = URL(string: endpoint),
                  ["http", "https"].contains(url.scheme), url.host != nil,
                  url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else { return }
            route["models"] = entries
            routes[provider] = route
        }
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.drop(while: { $0 == " " })
            let indent = raw.utf8.count - line.utf8.count
            if line.hasPrefix("#") || line.isEmpty { continue }
            let pair = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            let key = String(pair[0])
            let value = pair.count == 2 ? pair[1].trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"'")) : ""
            if indent == 0 {
                finishRoute()
                section = key == "- id" ? value : ""
            } else if section == "agent-default-model" && indent == 4 {
                if key == "provider" { preferredRoute = value }
                if key == "model" { preferredModel = value }
                if key == "reasoningEffort" { preferredEffort = value }
            } else if section == "llm-pi-ai" {
                switch indent {
                case 6:
                    finishRoute()
                    provider = key.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                case 8 where ["api","displayName","baseURL","apiKeyEnv"].contains(key): route[key] = value
                case 10 where key == "- id":
                    finishModel()
                    model["id"] = value
                    field = ""
                case 12:
                    field = key
                    if key == "name" { model[key] = value }
                    if key == "contextWindow" || key == "maxTokens" { model[key] = Int(value) }
                case 14 where field == "input" && key.hasPrefix("- "):
                    model[field] = (model[field] as? [String] ?? []) + [String(key.dropFirst(2))]
                case 14 where field == "reasoningEfforts":
                    var levels = model[field] as? [String: String] ?? [:]
                    levels[key] = value
                    model[field] = levels
                default: break
                }
            }
        }
        finishRoute()
        for name in routes.keys.sorted() {
            guard let item = routes[name], let entries = item["models"] as? [Object] else { continue }
            for entry in entries {
                guard let id = entry["id"] as? String, !id.isEmpty,
                      let data = try? JSONSerialization.data(withJSONObject: [name,id], options: .withoutEscapingSlashes)
                else { continue }
                let token = String(decoding: data, as: UTF8.self)
                models.append(token)
                labels[token] = (item["displayName"] as? String ?? name) + " · " + (entry["name"] as? String ?? id)
                efforts[token] = (entry["reasoningEfforts"] as? [String: String])?.keys.sorted()
                if name == preferredRoute && id == preferredModel {
                    preferred = token
                    if efforts[token]?.contains(preferredEffort) == true { reasoning = preferredEffort }
                }
            }
        }
    }

    /// The only values written are provider endpoints, environment variable
    /// names and model metadata. The file is removed on initialize or failure.
    func writeOverlay() throws -> URL {
        let content: [Object] = [["id": "llm-pi-ai", "name": "@deepseek-ai/dsh-llm-pi-ai",
                                  "config": ["providers": routes]]]
        let bytes = try JSONSerialization.data(withJSONObject: content, options: [.withoutEscapingSlashes])
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("lt-dsh-\(UUID().uuidString).yml")
        let fd = open(path.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do { try handle.write(contentsOf: bytes); try handle.close() }
        catch { try? FileManager.default.removeItem(at: path); throw error }
        return path
    }
}
