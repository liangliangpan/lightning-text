import Foundation

struct ToolError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// Keep number lexemes and duplicate members. A dictionary/Double round trip
/// changes both. Each node stores a byte range into the shared UTF-8 snapshot.
final class JSONNode {
    enum Kind { case object, array, string, atom }
    let kind: Kind
    let key: String?
    let index: Int
    private weak var parent: JSONNode?
    private let bytes: Data
    private var range: Range<Int>
    private(set) var children: [JSONNode] = []
    var raw: String { String(decoding: bytes[range], as: UTF8.self) }
    var label: String { key ?? (parent == nil ? "$" : "[\(index)]") }
    var path: String {
        guard let parent else { return "$" }
        guard let key else { return parent.path + "[\(index)]" }
        if key.range(of: #"^[a-zA-Z_][a-zA-Z_0-9]*\z"#, options: .regularExpression) != nil { return parent.path + "." + key }
        return parent.path + "[" + Self.quote(key) + "]"
    }
    var summary: String {
        switch kind {
        case .object: return "{ \(children.count) }"
        case .array: return "[ \(children.count) ]"
        default:
            return String(decoding: bytes[range].prefix(240), as: UTF8.self) + (range.count > 240 ? "…" : "")
        }
    }
    var value: String {
        kind == .string ? ((try? JSONDecoder().decode(String.self, from: bytes[range])) ?? raw) : raw
    }
    static func quote(_ value: String) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        return String(decoding: try! encoder.encode(value), as: UTF8.self)
    }
    private init(_ kind: Kind, _ key: String?, _ parent: JSONNode?, _ data: Data, _ start: Int) {
        self.kind = kind
        self.key = key
        self.parent = parent
        self.index = parent?.children.count ?? 0
        bytes = data
        range = start..<start
    }

    static func parse(_ text: String) throws -> JSONNode {
        let bytes = Data(text.utf8)
        var i = 0
        func fail() -> ToolError { ToolError("Invalid JSON · UTF-8 byte \(i + 1)") }
        func skip() {
            while i < bytes.count && (bytes[i] == 32 || bytes[i] == 9 || bytes[i] == 10 || bytes[i] == 13) { i += 1 }
        }
        func take(_ byte: UInt8) -> Bool {
            if i < bytes.count && bytes[i] == byte { i += 1; return true }
            return false
        }
        func quoted() throws -> String {
            let start = i
            guard take(34) else { throw fail() }
            var escaped = false
            while i < bytes.count {
                if take(34) {
                    if !escaped { return String(decoding: bytes[(start+1)..<(i-1)], as: UTF8.self) }
                    guard let s = try? JSONDecoder().decode(String.self, from: bytes[start..<i]) else { throw fail() }
                    return s
                }
                if bytes[i] < 32 { throw fail() }
                if take(92) { escaped = true }
                i += 1
            }
            throw fail()
        }
        func digits() throws {
            let start = i
            while i < bytes.count && (48...57).contains(bytes[i]) { i += 1 }
            if i == start { throw fail() }
        }
        func read(_ key: String?, _ parent: JSONNode?, _ depth: Int) throws -> JSONNode {
            skip()
            guard depth <= 256, i < bytes.count else { throw fail() }
            let start = i
            let kind: Kind
            switch bytes[i] {
            case 123: kind = .object
            case 91: kind = .array
            case 34: kind = .string
            default: kind = .atom
            }
            let node = JSONNode(kind, key, parent, bytes, start)
            switch kind {
            case .array, .object:
                let close: UInt8 = kind == .object ? 125 : 93
                i += 1
                skip()
                if !take(close) {
                    repeat {
                        skip()
                        var name: String?
                        if kind == .object {
                            name = try quoted()
                            skip()
                            guard take(58) else { throw fail() }
                        }
                        node.children.append(try read(name, node, depth+1))
                        skip()
                    } while take(44)
                    guard take(close) else { throw fail() }
                }
            case .string: _ = try quoted()
            case .atom:
                if bytes[i] == 116 || bytes[i] == 102 || bytes[i] == 110 {
                    let word = bytes[i] == 116 ? "true" : bytes[i] == 102 ? "false" : "null"
                    for byte in word.utf8 { guard take(byte) else { throw fail() } }
                } else {
                    _ = take(45)
                    if !take(48) { try digits() }
                    if take(46) { try digits() }
                    if take(69) || take(101) {
                        if !take(43) { _ = take(45) }
                        try digits()
                    }
                }
            }
            node.range = start..<i
            return node
        }
        let result = try read(nil, nil, 0)
        skip()
        guard i == bytes.count else { throw fail() }
        return result
    }

    func canonical() -> String {
        var output = ""
        func write(_ node: JSONNode, _ pad: String) {
            switch node.kind {
            case .object, .array:
                let object = node.kind == .object
                output += object ? "{" : "["
                let items = object ? node.children.sorted {
                    let a = $0.key!, b = $1.key!
                    return a.utf8.elementsEqual(b.utf8) ? $0.index < $1.index : a.utf8.lexicographicallyPrecedes(b.utf8)
                } : node.children
                for (i, child) in items.enumerated() {
                    output += (i == 0 ? "\n" : ",\n") + pad + "  "
                    if let key = child.key { output += Self.quote(key) + ": " }
                    write(child, pad + "  ")
                }
                if !items.isEmpty { output += "\n" + pad }
                output += object ? "}" : "]"
            case .string: output += Self.quote(node.value)
            case .atom: output += node.raw
            }
        }
        write(self, "")
        return output
    }

    /// Parse a single comparison, never execute user-provided expressions.
    private static func predicate(_ token: String) throws -> (JSONNode) -> Bool {
        let expression = try NSRegularExpression(pattern: #"^\?\s*\(\s*@((?:\.[\p{L}_][\p{L}_0-9]*)*)\s*(?:(==|!=|>=|<=|>|<)\s*(.+?))?\s*\)\z"#)
        let source = token as NSString
        guard let match = expression.firstMatch(in: token, range: NSRange(location: 0, length: source.length)) else {
            throw ToolError("JSONPath · [?(@.price < 20)]")
        }
        let path = source.substring(with: match.range(at: 1)).split(separator: ".").map(String.init)
        let op = match.range(at: 2).location == NSNotFound ? "" : source.substring(with: match.range(at: 2))
        var rhs: JSONNode?
        if !op.isEmpty {
            var literal = source.substring(with: match.range(at: 3))
            if literal.hasPrefix("'"), literal.hasSuffix("'"), literal.count >= 2 {
                literal = quote(String(literal.dropFirst().dropLast()).replacingOccurrences(of: "\\'", with: "'"))
            }
            rhs = try parse(literal)
        }
        let locale = Locale(identifier: "en_US_POSIX")
        return { item in
            var lhs = item
            for name in path {
                guard let child = lhs.children.first(where: { $0.key == name }) else { return false }
                lhs = child
            }
            guard let rhs else { return true }
            guard lhs.kind == rhs.kind else { return op == "!=" }
            let a = lhs.value, b = rhs.value
            let order: ComparisonResult
            if lhs.kind == .atom, let x = Decimal(string: a, locale: locale), let y = Decimal(string: b, locale: locale) {
                order = x == y ? .orderedSame : x < y ? .orderedAscending : .orderedDescending
            } else if lhs.kind == .string { order = a.compare(b, options: .literal) }
            else { return op == "==" ? a == b : op == "!=" && a != b }
            switch op {
            case "==": return order == .orderedSame
            case "!=": return order != .orderedSame
            case "<": return order == .orderedAscending
            case ">": return order == .orderedDescending
            case "<=": return order != .orderedDescending
            default: return order != .orderedAscending
            }
        }
    }

    /// JSONPath child, index, predicate, slice, wildcard and recursive descendant steps.
    func query(_ input: String) throws -> [JSONNode] {
        var s = input.trimmingCharacters(in: .whitespacesAndNewlines)[...]
        if s.isEmpty { return [self] }
        let invalid = ToolError("Invalid JSONPath · $.items[0].name · $..id · $[\"a.b\"]")
        guard s.popFirst() == "$" else { throw invalid }
        var nodes = [self]
        while !s.isEmpty {
            let recursive = s.hasPrefix("..")
            if recursive { s.removeFirst(2) }
            var selector: (JSONNode) -> Bool
            if s.first == "[" {
                s.removeFirst()
                var token = "", quote: Character?, escaped = false
                while let c = s.first {
                    if quote == nil && c == "]" { break }
                    token.append(c)
                    if escaped { escaped = false }
                    else if c == "\\" { escaped = true }
                    else if c == quote { quote = nil }
                    else if quote == nil && (c == "\"" || c == "'") { quote = c }
                    s.removeFirst()
                }
                guard s.popFirst() == "]" else { throw invalid }
                token = token.trimmingCharacters(in: .whitespaces)
                if token == "*" { selector = { _ in true } }
                else if token.hasPrefix("?") { selector = try Self.predicate(token) }
                else if token.hasPrefix("\"") || token.hasPrefix("'") {
                    if token.first == "'", token.last == "'", token.count >= 2 {
                        token = "\"" + token.dropFirst().dropLast().replacingOccurrences(of: "\\'", with: "'").replacingOccurrences(of: "\"", with: "\\\"") + "\""
                    }
                    guard let key = try? JSONDecoder().decode(String.self, from: Data(token.utf8)) else { throw invalid }
                    selector = { $0.key?.utf8.elementsEqual(key.utf8) == true }
                } else if let n = Int(token) {
                    selector = { $0.key == nil && $0.index == (n < 0 ? ($0.parent?.children.count ?? 0) + n : n) }
                } else if token.contains(":") {
                    let parts = token.components(separatedBy: ":")
                    guard parts.count == 2, parts.allSatisfy({ $0.isEmpty || Int($0) != nil }) else { throw invalid }
                    selector = { node in
                        let n = node.parent?.children.count ?? 0
                        func bound(_ x: Int) -> Int { x < 0 ? max(0, x+n) : min(x,n) }
                        return node.key == nil && node.index >= bound(Int(parts[0]) ?? 0) && node.index < bound(Int(parts[1]) ?? n)
                    }
                } else { throw invalid }
            } else {
                guard recursive || s.popFirst() == "." else { throw invalid }
                let token = String(s.prefix { $0 != "[" && $0 != "." && $0 != "]" && !$0.isWhitespace })
                guard !token.isEmpty else { throw invalid }
                s.removeFirst(token.count)
                selector = { token == "*" || $0.key?.utf8.elementsEqual(token.utf8) == true }
            }
            var next: [JSONNode] = []
            func visit(_ node: JSONNode) {
                for child in node.children {
                    if selector(child) { next.append(child) }
                    if recursive { visit(child) }
                }
            }
            if recursive {
                // Recursive results may contain both an ancestor and its child.
                // Avoid revisiting the same subtree exponentially for $..*..*.
                var seen = Set<ObjectIdentifier>()
                for node in nodes {
                    var parent = node.parent
                    while let p = parent, !seen.contains(ObjectIdentifier(p)) { parent = p.parent }
                    if parent == nil { seen.insert(ObjectIdentifier(node)); visit(node) }
                }
            } else { for node in nodes { visit(node) } }
            nodes = next
        }
        return nodes
    }
}
