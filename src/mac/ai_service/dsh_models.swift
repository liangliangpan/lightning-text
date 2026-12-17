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

// Electron can open a JS file inside an ASAR as a script. FileManager cannot.
// Check only the archive index, once per file revision on the helper's main queue.
private struct DSHIndex: Decodable {
    private enum Key: String, CodingKey {
        case files, modules = "node_modules", scope = "@deepseek-ai", dsh, lib, bin = "bin.js", size, offset
    }
    let length: Int
    let offset: String
    init(from decoder: Decoder) throws {
        var node = try decoder.container(keyedBy: Key.self)
        for key in [Key.modules, .scope, .dsh, .lib, .bin] {
            let children = try node.nestedContainer(keyedBy: Key.self, forKey: .files)
            node = try children.nestedContainer(keyedBy: Key.self, forKey: key)
        }
        length = try node.decode(Int.self, forKey: .size)
        offset = try node.decode(String.self, forKey: .offset)
    }
}

enum DSHArchive {
    private static var cache = [String: (revision: String, valid: Bool)]()

    static func hasCLI(_ path: String) -> Bool {
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return false }
        let revision = "\(info.st_dev):\(info.st_ino):\(info.st_size):\(info.st_ctimespec.tv_sec):\(info.st_ctimespec.tv_nsec)"
        if let prior = cache[path], prior.revision == revision { return prior.valid }
        let valid = (try? check(path, size: Int(info.st_size))) == true
        cache[path] = (revision, valid)
        return valid
    }

    private static func check(_ path: String, size: Int) throws -> Bool {
        let fd = open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW)
        guard fd >= 0 else { return false }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        // Two little-endian Chromium pickles, followed by the UTF-8 index.
        guard let prefix = try file.read(upToCount: 16), prefix.count == 16 else { return false }
        func word(_ at: Int) -> Int {
            prefix.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: at, as: UInt32.self))) }
        }
        let length = word(12), start = 8 + word(4)
        guard word(0) == 4, word(8) + 4 == word(4), (1...32 << 20).contains(length),
              start == 16 + ((length + 3) & ~3), start < size,
              let bytes = try file.read(upToCount: length), bytes.count == length else { return false }
        let bin = try JSONDecoder().decode(DSHIndex.self, from: bytes)
        guard let offset = Int(bin.offset), offset >= 0, bin.length > 0 else { return false }
        return offset <= size - start - bin.length
    }
}
