import Foundation

struct SearchOptions: Codable, Equatable {
    var regex = false
    var caseSensitive = false
    var wholeWord = false
    var wrap = true
    var preserveCase = false
}

struct SearchFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// Shared by the find bar and Find in Files. All ranges use UTF-16 offsets.
struct TextSearch {
    let expression: NSRegularExpression
    let options: SearchOptions

    init(_ query: String, options: SearchOptions) throws {
        self.options = options
        var pattern = options.regex ? query : NSRegularExpression.escapedPattern(for: query)
        if options.wholeWord { pattern = "(?<![\\p{L}\\p{N}_])(?:\(pattern))(?![\\p{L}\\p{N}_])" }
        do {
            expression = try NSRegularExpression(pattern: pattern,
                options: options.caseSensitive ? [.anchorsMatchLines] : [.anchorsMatchLines, .caseInsensitive])
        } catch { throw SearchFailure(message: "Invalid regular expression: \(error.localizedDescription)") }
    }

    func matches(in text: String, scopes: [NSRange]? = nil) -> [NSTextCheckingResult] {
        // Match against the original text so a selection edge is not an invented
        // line/word boundary, and lookarounds can see their surrounding context.
        expression.matches(in: text, range: NSRange(location: 0, length: text.utf16.count)).filter { match in
            guard let scopes else { return true }
            return scopes.contains { match.range.location >= $0.location && NSMaxRange(match.range) <= NSMaxRange($0) }
        }
    }

    func replacement(_ template: String, match: NSTextCheckingResult, text: String) throws -> String {
        let original = (text as NSString).substring(with: match.range)
        var value = options.regex ? try expand(template, match: match, text: text) : template
        if options.preserveCase {
            if original != original.lowercased(), original == original.uppercased() { value = value.uppercased() }
            else if original != original.uppercased(), original == original.lowercased() { value = value.lowercased() }
            else if original.lowercased() != original.uppercased(), original == original.capitalized { value = value.capitalized }
        }
        return Document.normalizeNewlines(value)
    }

    private func expand(_ template: String, match: NSTextCheckingResult, text: String) throws -> String {
        let chars = Array(template)
        let source = text as NSString
        var i = 0, result = "", mode = "", nextCase = ""
        func emit(_ string: String) {
            var value = mode == "U" ? string.uppercased() : mode == "L" ? string.lowercased() : string
            if let first = value.first, !nextCase.isEmpty {
                value = (nextCase == "u" ? String(first).uppercased() : String(first).lowercased()) + value.dropFirst()
                nextCase = ""
            }
            result += value
        }
        func capture(_ key: String) throws -> String {
            let range: NSRange
            if let index = Int(key) {
                guard index >= 0 && index < match.numberOfRanges else {
                    throw SearchFailure(message: "Unknown replacement group: \(key)")
                }
                range = match.range(at: index)
            } else {
                // Foundation returns NSNotFound for both an unmatched and an unknown name.
                range = match.range(withName: key)
            }
            return range.location == NSNotFound ? "" : source.substring(with: range)
        }
        func braced() throws -> String {
            i += 1
            let start = i
            while i < chars.count && chars[i] != "}" { i += 1 }
            guard i < chars.count else { throw SearchFailure(message: "Unclosed replacement group.") }
            let key = String(chars[start..<i])
            i += 1
            return key
        }
        while i < chars.count {
            let c = chars[i]; i += 1
            if c == "\\" {
                guard i < chars.count else { throw SearchFailure(message: "Replacement ends with an incomplete escape.") }
                let e = chars[i]; i += 1
                switch e {
                case "n": emit("\n")
                case "r": emit("\r")
                case "t": emit("\t")
                case "a": emit("\u{7}")
                case "e": emit("\u{1b}")
                case "f": emit("\u{c}")
                case "v": emit("\u{b}")
                case "u", "l": nextCase = String(e)
                case "U", "L": mode = String(e)
                case "E": mode = ""; nextCase = ""
                case "{": i -= 1; emit(try capture(braced()))
                case "0"..."9": emit(try capture(String(e)))
                case "x":
                    let hex: String
                    if i < chars.count && chars[i] == "{" { hex = try braced() }
                    else {
                        guard i + 2 <= chars.count else { throw SearchFailure(message: "Incomplete hexadecimal escape.") }
                        hex = String(chars[i..<i+2]); i += 2
                    }
                    guard let code = UInt32(hex, radix: 16), let scalar = UnicodeScalar(code) else {
                        throw SearchFailure(message: "Invalid hexadecimal escape.")
                    }
                    emit(String(scalar))
                default: emit(String(e))
                }
            } else if c == "$", i < chars.count {
                if chars[i] == "$" { emit("$"); i += 1 }
                else if chars[i] == "&" { emit(originalMatch(match, source)); i += 1 }
                else if chars[i] == "\u{60}" {
                    emit(source.substring(to: match.range.location)); i += 1
                }
                else if chars[i] == "'" { emit(source.substring(from: NSMaxRange(match.range))); i += 1 }
                else if chars[i] == "+" && (i + 1 == chars.count || chars[i+1] != "{") {
                    let index = (1..<match.numberOfRanges).reversed().first { match.range(at: $0).location != NSNotFound }
                    if let index { emit(try capture(String(index))) }
                    i += 1
                }
                else if chars[i] == "{" { emit(try capture(braced())) }
                else if chars[i] == "+", i + 1 < chars.count, chars[i+1] == "{" {
                    i += 1; emit(try capture(braced()))
                } else if chars[i].isASCII && chars[i].isNumber {
                    let start = i
                    while i < chars.count && chars[i].isASCII && chars[i].isNumber { i += 1 }
                    emit(try capture(String(chars[start..<i])))
                } else { emit("$") }
            } else { emit(String(c)) }
        }
        return result
    }

    private func originalMatch(_ match: NSTextCheckingResult, _ source: NSString) -> String {
        source.substring(with: match.range)
    }

    func edits(in text: String, matches: [NSTextCheckingResult], replacement: String) throws -> [Document.EditRequest] {
        try matches.map {
            .init(range: $0.range.location..<NSMaxRange($0.range),
                  units: Array(try self.replacement(replacement, match: $0, text: text).utf16))
        }
    }

    static func shifted(_ scopes: [NSRange], by edits: [Document.EditRequest]) -> [NSRange] {
        func map(_ position: Int, trailing: Bool) -> Int {
            var shift = 0
            for edit in edits.sorted(by: { $0.range.lowerBound < $1.range.lowerBound }) {
                if position < edit.range.lowerBound || (position == edit.range.lowerBound && !trailing) { break }
                if position < edit.range.upperBound || (position == edit.range.upperBound && trailing) {
                    return edit.range.lowerBound + shift + (trailing ? edit.units.count : 0)
                }
                shift += edit.units.count - edit.range.count
            }
            return position + shift
        }
        return scopes.map {
            let start = map($0.location, trailing: false), end = map(NSMaxRange($0), trailing: true)
            return NSRange(location: start, length: max(0, end - start))
        }
    }
}

/// Histories are shared between panels and survive relaunches. Test processes
/// keep them in memory so running regression checks cannot change user choices.
final class SearchPreferences {
    static let shared = SearchPreferences()
    var options = SearchOptions()
    private(set) var queries: [String] = []
    private(set) var replacements: [String] = []
    private(set) var locations: [String] = []
    private let testing = CommandLine.arguments.contains { $0.hasPrefix("--") && $0.hasSuffix("test") }

    init() {
        guard !testing else { return }
        let defaults = UserDefaults.standard
        queries = defaults.stringArray(forKey: "find.queries") ?? []
        replacements = defaults.stringArray(forKey: "find.replacements") ?? []
        locations = defaults.stringArray(forKey: "find.locations") ?? []
        if let data = defaults.data(forKey: "find.options"), let value = try? JSONDecoder().decode(SearchOptions.self, from: data) {
            options = value
        }
    }

    func remember(query: String, replacement: String? = nil, location: String? = nil) {
        func add(_ value: String, to list: inout [String]) {
            list.removeAll { $0 == value }; list.insert(value, at: 0); list = Array(list.prefix(30))
        }
        if !query.isEmpty { add(query, to: &queries) }
        if let replacement { add(replacement, to: &replacements) }
        if let location, !location.isEmpty { add(location, to: &locations) }
        save()
    }

    func save() {
        guard !testing else { return }
        let defaults = UserDefaults.standard
        defaults.set(queries, forKey: "find.queries")
        defaults.set(replacements, forKey: "find.replacements")
        defaults.set(locations, forKey: "find.locations")
        defaults.set(try? JSONEncoder().encode(options), forKey: "find.options")
    }
}
