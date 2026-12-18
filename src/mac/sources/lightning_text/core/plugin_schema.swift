import Foundation

/// Only scalar JSON values cross the preferences boundary. In particular,
/// a checkbox value of false is a value, not an absent field.
enum PluginValue: Codable, Equatable {
    case text(String), number(Double), flag(Bool)

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if let bool = try? value.decode(Bool.self) { self = .flag(bool) }
        else if let number = try? value.decode(Double.self), number.isFinite { self = .number(number) }
        else { self = .text(try value.decode(String.self)) }
    }
    func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        switch self {
        case .text(let s): try value.encode(s)
        case .number(let n): try value.encode(n)
        case .flag(let b): try value.encode(b)
        }
    }
    var object: Any {
        switch self {
        case .text(let s): return s
        case .number(let n): return n
        case .flag(let b): return b
        }
    }
    var display: String {
        if case .number(let n) = self, let integer = Int(exactly: n) { return String(integer) }
        return String(describing: object)
    }
}

struct PluginField: Codable {
    enum Kind: String, Codable { case string, boolean, integer, number, `enum` }
    let key: String
    let label: String?
    let labelZh: String?
    let type: Kind
    let `default`: PluginValue?
    let required: Bool?
    let min: Double?
    let max: Double?
    let options: [String]?
    var title: String { (Localizer.chinese ? labelZh : nil) ?? label ?? key }

    func accepts(_ input: PluginValue?) -> Bool {
        guard let input else { return required != true }
        switch (type, input) {
        case (.string, .text(let s)):
            return s.utf8.count <= 8192 && (required != true || !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        case (.enum, .text(let s)): return options?.contains(s) == true
        case (.boolean, .flag): return true
        case (.number, .number(let n)), (.integer, .number(let n)):
            return n.isFinite && (type != .integer || (n.rounded() == n && abs(n) <= 9007199254740991)) &&
                (min.map { n >= $0 } ?? true) && (max.map { n <= $0 } ?? true)
        default: return false
        }
    }
    func validate() throws {
        guard PluginManifest.identifier(key), (label?.count ?? 0) <= 120, (labelZh?.count ?? 0) <= 120,
              (min == nil && max == nil || type == .integer || type == .number),
              (min ?? -.infinity) <= (max ?? .infinity),
              (`default` == nil || accepts(`default`)) else { throw PluginError.manifest }
        if type == .enum {
            guard let options, (1...64).contains(options.count), Set(options).count == options.count,
                  options.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.count <= 128 })
            else { throw PluginError.manifest }
        } else if options != nil { throw PluginError.manifest }
    }
}

extension PluginManifest {
    static func identifier(_ string: String) -> Bool {
        string.range(of: #"^[A-Za-z][A-Za-z0-9_.-]{0,63}\z"#, options: .regularExpression) != nil &&
            !["constructor", "prototype", "__proto__"].contains(string)
    }
    var usesHTTP: Bool { permissions?.contains("network") == true }
    var usesAICompose: Bool { permissions?.contains("aihub.compose") == true }
    var usesFiles: Bool { permissions?.contains("filesystem.read") == true }
    var needsApproval: Bool { !(permissions ?? []).isEmpty }
    var fields: [PluginField] { settings ?? [] }
    var tools: [PluginCommand] { commands ?? [] }
    func validateCapabilities() throws {
        let list = permissions ?? []
        if isText {
            guard (3...4).contains(apiVersion), list == ["text.edit"], commands == nil, let textCommands,
                  (1...32).contains(textCommands.count), Set(textCommands.map(\.id)).count == textCommands.count,
                  apiVersion == 4 || textCommands.allSatisfy({ $0.contextMenu == nil }),
                  textCommands.allSatisfy(\.valid) else { throw PluginError.manifest }
        } else {
            guard textCommands == nil, apiVersion == 2 || (apiVersion == 1 && list.isEmpty && fields.isEmpty && tools.isEmpty),
                  Set(list).isSubset(of: ["network", "commands", "filesystem.read", "aihub.compose"]) else { throw PluginError.manifest }
        }
        guard Set(list).count == list.count,
              list.contains("commands") == !tools.isEmpty,
              tools.count <= 32, Set(tools.map(\.id)).count == tools.count,
              fields.count <= 64, Set(fields.map(\.key)).count == fields.count else { throw PluginError.manifest }
        for field in fields { try field.validate() }
        for tool in tools { try tool.validate() }
    }
}

extension InstalledPlugin {
    var effectiveValues: [String: PluginValue] {
        var result: [String: PluginValue] = [:]
        for field in manifest.fields {
            result[field.key] = values?[field.key] ?? field.default
        }
        return result
    }
    var configured: Bool {
        if manifest.isText && grants?.contains("text.edit") != true { return false }
        let current = effectiveValues
        return manifest.fields.allSatisfy { $0.accepts(current[$0.key]) } &&
            manifest.tools.allSatisfy { $0.required != true || allowed($0) }
    }
    func allowed(_ command: PluginCommand) -> Bool {
        command.supported && grants?.contains(command.grant) == true &&
            (!command.isHostCLI || cliApprovals?[command.executable] != nil)
    }
    var aiComposeAllowed: Bool { manifest.usesAICompose && grants?.contains("aihub.compose") == true }
    var filesAllowed: Bool { manifest.usesFiles && grants?.contains("filesystem.read") == true }
    var networkAllowed: Bool { manifest.usesHTTP && grants?.contains("network") == true }
    var canOpen: Bool { enabled && configured }
}
