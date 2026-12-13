import Foundation

/// The original per-action form is always sandboxed. Only the separate
/// executable-only form can request a new, per-program host grant.
struct PluginCommand: Codable, Equatable {
    struct Parameter: Codable, Equatable {
        let type: String
        let min: Int
        let max: Int
    }
    private let operationID: String?
    private let operationName: String?
    private let template: [String]?
    let executable: String
    let description: String?
    enum CodingKeys: String, CodingKey {
        case operationID = "id", operationName = "name", template = "arguments"
        case executable, description, parameters, required, workingDirectory
    }
    var isHostCLI: Bool { operationID == nil }
    var id: String { operationID ?? executable }
    var name: String { operationName ?? description ?? executable }
    var arguments: [String] { template ?? [] }
    let parameters: [String: Parameter]?
    let required: Bool?
    let workingDirectory: String?
    var grant: String { (isHostCLI ? "cli:" : "command:") + id }
    var workspace: Bool { executable == "git" }
    enum Invalid: Error { case definition, parameter }

    func validate() throws {
        if isHostCLI {
            guard operationName == nil, template == nil, parameters == nil, workingDirectory == nil,
                  executable.range(of: #"^[A-Za-z0-9][A-Za-z0-9_.+-]{0,79}\z"#, options: .regularExpression) != nil,
                  (1...160).contains(name.count), name.rangeOfCharacter(from: .controlCharacters) == nil
            else { throw Invalid.definition }
            return
        }
        guard operationName != nil, template != nil, description == nil, id.range(of: #"^[a-zA-Z][a-zA-Z0-9_.-]{0,63}\z"#, options: .regularExpression) != nil,
              (1...80).contains(name.count), executable.range(of: #"^[a-zA-Z0-9_.-]{1,80}\z"#, options: .regularExpression) != nil,
              workingDirectory == nil || workingDirectory == "workspace" || workingDirectory == "isolated",
              arguments.count <= 24, arguments.allSatisfy({ $0.utf8.count <= 128 }),
              ([name] + arguments).allSatisfy({ $0.rangeOfCharacter(from: .controlCharacters) == nil })
        else { throw Invalid.definition }
        let params = parameters ?? [:]
        for (key, param) in params {
            guard key.range(of: #"^[a-zA-Z][a-zA-Z0-9_]{0,39}\z"#, options: .regularExpression) != nil,
                  param.type == "integer", (1...10000).contains(param.min),
                  (param.min...10000).contains(param.max), arguments.contains("${\(key)}")
            else { throw Invalid.definition }
        }
        for arg in arguments where arg.contains("$") {
            guard params.keys.contains(where: { arg == "${\($0)}" }) else { throw Invalid.definition }
        }
    }

    func resolve(_ input: [String: Int]) throws -> [String] {
        try validate()
        guard !isHostCLI else { throw Invalid.definition }
        let params = parameters ?? [:]
        guard Set(params.keys) == Set(input.keys) else { throw Invalid.parameter }
        var args = arguments
        for (key, value) in input {
            guard let rule = params[key], (rule.min...rule.max).contains(value) else { throw Invalid.parameter }
            args = args.map { $0 == "${\(key)}" ? String(value) : $0 }
        }
        guard allowed(args) else { throw Invalid.definition }
        return args
    }

    var supported: Bool {
        if isHostCLI { return Self.allowsProgram(executable) }
        return (try? resolve(parameters?.mapValues(\.min) ?? [:])) != nil
    }

    /// Defense in depth only. Even an ordinary CLI may run external code,
    /// which is why a host grant explicitly requires trusting the plugin.
    static func allowsProgram(_ name: String) -> Bool {
        let normalized = name.lowercased()
        let blocked = ["sh","bash","zsh","ash","dash","ksh","csh","tcsh","fish","nu","pwsh","osascript",
                       "node","nodejs","deno","bun","python","ruby","perl","php","lua","swift","tclsh",
                       "java","js","jsc","irb","rscript","env","sudo","su","doas","xargs","exec","open",
                       "xcrun","launchctl","busybox","ssh","sftp","command","nice","nohup"]
        let stem = normalized.replacingOccurrences(of: #"[0-9.]+$"#, with: "", options: .regularExpression)
        return !blocked.contains(stem) && !stem.isEmpty
    }

    private func allowed(_ args: [String]) -> Bool {
        func flags(_ list: [String]) -> Bool { args.allSatisfy { list.contains($0) } }
        func count(_ values: [String]) -> Bool {
            values.count == 2 && values[0] == "-n" && (1...10000).contains(Int(values[1]) ?? 0)
        }
        guard workingDirectory == nil || workingDirectory == (workspace ? "workspace" : "isolated") else { return false }
        switch executable {
        case "wc": return flags(["-c", "-l", "-w", "-m"])
        case "sort": return flags(["-f", "-r", "-n", "-u"])
        case "uniq": return flags(["-c", "-i", "-u", "-d"])
        case "head", "tail": return args.isEmpty || count(args)
        case "base64": return flags(["-D", "-d", "--decode"])
        case "uname": return flags(["-m", "-r", "-s"])
        case "sw_vers": return args.isEmpty || args == ["-productVersion"] || args == ["-buildVersion"]
        case "git":
            switch args.first {
            case "status": return flags(["status", "--short", "--porcelain", "--branch", "-s", "-b"]) && args.dropFirst().allSatisfy { $0.hasPrefix("-") }
            case "diff": return args.dropFirst().allSatisfy { ["--stat", "--name-only", "--cached", "--shortstat"].contains($0) }
            case "log":
                var rest = Array(args.dropFirst())
                if rest.first == "--oneline" { rest.removeFirst() }
                return rest.isEmpty || count(rest)
            default: return false
            }
        default: return false
        }
    }
}
