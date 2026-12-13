import Foundation

/// Scan the JSON grammar and copy tokens verbatim. A dictionary round trip
/// would collapse duplicate keys and could round large or precise numbers.
struct JSONFormatter {
    struct Changes {
        var edits: [Document.EditRequest] = []
        var selections = SelectionSet()
    }

    /// Work on a value snapshot so large documents can be parsed off the
    /// main thread. Validate every selection before committing any edit.
    static func changes(buffer: GapBuffer, lines: LineIndex, selections: SelectionSet,
                        indent: String) throws -> Changes {
        let selected = selections.items.filter { !$0.isEmpty }
        let targets = selected.isEmpty ? [Selection(0, buffer.count)] : selected
        var changes = Changes()
        var shift = 0
        var after: [Selection] = []
        for target in targets {
            let whole = target.start == 0 && target.end == buffer.count
            var start = target.start
            var end = target.end
            var base = ""
            if !whole {
                // Leave whitespace around an embedded value in its host file.
                func whitespace(_ position: Int) -> Bool {
                    switch buffer.unit(at: position) {
                    case 9, 10, 13, 32: return true
                    default: return false
                    }
                }
                while start < end && whitespace(start) { start += 1 }
                while end > start && whitespace(end - 1) { end -= 1 }
                let lineStart = lines.start(ofLine: lines.lineIndex(for: start))
                var prefixEnd = lineStart
                while prefixEnd < start && whitespace(prefixEnd) { prefixEnd += 1 }
                base = buffer.substring(lineStart..<prefixEnd)
            }
            let original = buffer.substring(start..<end)
            var formatter = JSONFormatter(original, indent: indent, origin: start, base: base)
            var text = try formatter.format()
            if whole && original.hasSuffix("\n") { text += "\n" }
            let left = target.start + shift
            if text != original {
                let units = Array(text.utf16)
                changes.edits.append(.init(range: start..<end, units: units))
                shift += units.count - (end - start)
            }
            // Keep formatted selections ready to copy and show the first line.
            after.append(Selection(target.end + shift, left))
        }
        if !selected.isEmpty {
            let primary = selected.firstIndex(of: selections.primary) ?? 0
            changes.selections = SelectionSet(after, primary: primary)
        }
        return changes
    }

    struct Failure: Error {
        let offset: Int  // UTF-16, relative to the document
        let reason: String
    }

    private let input: String.UnicodeScalarView
    private var cursor: String.Index
    private let origin: Int
    private let indent: String
    private var padding: String
    private var output = ""

    init(_ text: String, indent: String, origin: Int = 0, base: String = "") {
        input = text.unicodeScalars
        cursor = input.startIndex
        self.origin = origin
        self.indent = indent
        padding = base
        output.reserveCapacity(text.utf8.count)
    }

    private var current: Unicode.Scalar? { cursor < input.endIndex ? input[cursor] : nil }

    private func failure(_ reason: String) -> Failure {
        Failure(offset: origin + String(input[..<cursor]).utf16.count, reason: reason)
    }

    private mutating func skipSpace() {
        while let c = current, c == " " || c == "\n" || c == "\r" || c == "\t" {
            input.formIndex(after: &cursor)
        }
    }

    @discardableResult
    private mutating func take(_ c: Unicode.Scalar) -> Bool {
        guard current == c else { return false }
        input.formIndex(after: &cursor)
        return true
    }

    // Each open container contributes one closing delimiter to the stack.
    // Empty objects and arrays stay on one line.
    mutating func format() throws -> String {
        var closers: [Unicode.Scalar] = []
        skipSpace()
        while true {
            if current == "{" || current == "[" {
                let object = take("{")
                if !object { take("[") }
                let close: Unicode.Scalar = object ? "}" : "]"
                output += object ? "{" : "["
                skipSpace()
                if take(close) {
                    output.unicodeScalars.append(close)
                } else {
                    closers.append(close)
                    padding += indent
                    newline()
                    if object { try key() }
                    continue
                }
            } else {
                try scalar()
            }
            skipSpace()
            while let close = closers.last {
                if take(close) {
                    closers.removeLast()
                    padding.removeLast(indent.count)
                    newline()
                    output.unicodeScalars.append(close)
                    skipSpace()
                } else {
                    guard take(",") else { throw failure("Expected ',' or '\(close)'.") }
                    output += ","
                    newline()
                    skipSpace()
                    if close == "}" { try key() }
                    break
                }
            }
            if closers.isEmpty {
                guard current == nil else { throw failure("Unexpected content after the JSON value.") }
                return output
            }
        }
    }

    private mutating func newline() {
        output += "\n"
        output += padding
    }

    private mutating func key() throws {
        guard current == "\"" else { throw failure("Expected a double-quoted property name.") }
        try scalar()
        skipSpace()
        guard take(":") else { throw failure("Expected ':' after the property name.") }
        output += ": "
        skipSpace()
    }

    private mutating func scalar() throws {
        let start = cursor
        guard let c = current else { throw failure("Expected a JSON value.") }
        switch c {
        case "\"": try string()
        case "t": try literal("true")
        case "f": try literal("false")
        case "n": try literal("null")
        case "-", Unicode.Scalar("0")...Unicode.Scalar("9"): try number()
        default: throw failure("Expected a JSON value.")
        }
        output += String(input[start..<cursor])
    }

    private mutating func literal(_ word: String) throws {
        for c in word.unicodeScalars {
            guard take(c) else { throw failure("Expected '\(word)'.") }
        }
    }

    private mutating func string() throws {
        take("\"")
        while let c = current {
            if take("\"") { return }
            if take("\\") {
                if take("u") {
                    for _ in 0..<4 {
                        guard let digit = current, digit.isASCII, Character(digit).isHexDigit else {
                            throw failure("Expected four hex digits after '\\u'.")
                        }
                        input.formIndex(after: &cursor)
                    }
                } else {
                    guard let escape = current, "\"\\/bfnrt".unicodeScalars.contains(escape) else {
                        throw failure("Invalid escape sequence.")
                    }
                    input.formIndex(after: &cursor)
                }
            } else {
                guard c.value >= 32 else { throw failure("Unescaped control character in a string.") }
                input.formIndex(after: &cursor)
            }
        }
        throw failure("Unterminated string.")
    }

    private mutating func number() throws {
        take("-")
        if !take("0") { try digits() }
        if take(".") { try digits() }
        if take("e") || take("E") {
            if !take("+") { take("-") }
            try digits()
        }
    }

    private mutating func digits() throws {
        let start = cursor
        while let c = current, ("0"..."9").contains(c) { input.formIndex(after: &cursor) }
        if cursor == start { throw failure("Expected a decimal digit.") }
    }
}
