import Foundation

enum DataTool: String, CaseIterable {
    case sql = "Format SQL"
    case tree = "JSON Tree & JSONPath…"
    case compact = "Minify JSON"
    case escape = "Escape JSON String"
    case unescape = "Unescape JSON String"
    case log = "Filter Lines & Follow Log…"
    case csv = "Edit CSV Table…"
    case encode64 = "Base64 Encode"
    case decode64 = "Base64 Decode"
    case encodeURL = "URL Encode"
    case decodeURL = "URL Decode"
    case timestamp = "Unix Timestamp to UTC"
    case epoch = "Date to Unix Timestamp"
    case drafts = "Search Temporary Tabs…"
    case archive = "Archive Temporary Tab"
    case history = "Temporary Tab History…"
    case saveSpace = "Save Workspace As…"
    case switchSpace = "Switch Workspace…"

    var id: String { "tools." + String(describing: self) }
    var needsText: Bool { ![.drafts, .history, .saveSpace, .switchSpace].contains(self) }
    var shortcut: String {
        switch self {
        case .sql: return "⌃⌥F"
        case .drafts: return "⌃⌥P"
        default: return ""
        }
    }

    func transform(_ input: String, indent: String) throws -> String {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        switch self {
        case .sql: return try SQLFormatter.format(input, indent: indent)
        case .compact:
            var formatter = JSONFormatter(input, indent: "")
            _ = try formatter.format()
            var result: [UInt8] = []
            result.reserveCapacity(input.utf8.count)
            var string = false, escaped = false
            for b in input.utf8 {
                if !string && (b == 9 || b == 10 || b == 13 || b == 32) { continue }
                result.append(b)
                if escaped { escaped = false }
                else if b == 92 { escaped = true }
                else if b == 34 { string.toggle() }
            }
            return String(decoding: result, as: UTF8.self)
        case .escape: return JSONNode.quote(input)
        case .unescape:
            let source = trimmed.hasPrefix("\"") && trimmed.hasSuffix("\"") ? trimmed : "\"" + input + "\""
            guard let value = try? JSONDecoder().decode(String.self, from: Data(source.utf8)) else {
                throw ToolError("Invalid JSON string")
            }
            return value
        case .encode64: return Data(input.utf8).base64EncodedString()
        case .decode64:
            let compact = input.filter { !$0.isWhitespace }
            guard let data = Data(base64Encoded: compact), let value = String(data: data, encoding: .utf8) else {
                throw ToolError("Expected Base64 containing UTF-8 text")
            }
            return value
        case .encodeURL:
            let safe = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
            guard let value = input.addingPercentEncoding(withAllowedCharacters: safe) else { throw ToolError("Invalid URL component") }
            return value
        case .decodeURL:
            guard let value = input.removingPercentEncoding else { throw ToolError("Invalid percent encoding") }
            return value
        case .timestamp:
            guard let n = Double(trimmed), n.isFinite else { throw ToolError("Expected a Unix timestamp") }
            let seconds = abs(n) >= 1e14 ? n/1e6 : abs(n) >= 1e11 ? n/1e3 : n
            guard abs(seconds) < 253402300800 else { throw ToolError("Timestamp out of range") }
            let formatter = ISO8601DateFormatter()
            if seconds.rounded() != seconds { formatter.formatOptions.insert(.withFractionalSeconds) }
            return formatter.string(from: Date(timeIntervalSince1970: seconds))
        case .epoch:
            let iso = ISO8601DateFormatter()
            let fractions = ISO8601DateFormatter()
            fractions.formatOptions.insert(.withFractionalSeconds)
            let simple = DateFormatter()
            simple.locale = Locale(identifier: "en_US_POSIX")
            simple.timeZone = TimeZone(secondsFromGMT: 0)
            simple.dateFormat = "yyyy-MM-dd HH:mm:ss"
            guard let date = iso.date(from: trimmed) ?? fractions.date(from: trimmed) ?? simple.date(from: trimmed)
            else { throw ToolError("Expected ISO 8601 or yyyy-MM-dd HH:mm:ss (UTC)") }
            let seconds = date.timeIntervalSince1970
            return seconds.rounded() == seconds ? String(Int64(seconds)) : String(Int64((seconds*1000).rounded()))
        default: throw ToolError("Unsupported conversion")
        }
    }

    func changes(buffer: GapBuffer, selections: SelectionSet, indent: String) throws -> StructuredFormat.Changes {
        let selected = selections.items.filter { !$0.isEmpty }
        let targets = selected.isEmpty ? [Selection(0, buffer.count)] : selected
        var result = StructuredFormat.Changes(), after: [Selection] = [], shift = 0
        for item in targets {
            let input = buffer.substring(item.start..<item.end)
            let output = Document.normalizeNewlines(try transform(input, indent: indent))
            let start = item.start + shift
            if !input.utf8.elementsEqual(output.utf8) {
                let units = Array(output.utf16)
                result.edits.append(.init(range: item.start..<item.end, units: units))
                shift += units.count - item.length
            }
            after.append(Selection(start + output.utf16.count, start))
        }
        if !selected.isEmpty { result.selections = SelectionSet(after, primary: selected.firstIndex(of: selections.primary) ?? 0) }
        return result
    }
}

/// RFC-style quoted fields. Keep the original spelling of cells that did
/// not change, including optional quotes, empty rows and final line ending.
struct CSVTable {
    private struct Cell {
        var value: String
        var original: String?
    }
    private var rows: [[Cell]] = []
    private let delimiter: Character
    private let newline: Bool
    var rowCount: Int { rows.count }
    private(set) var columnCount = 1

    init(_ text: String, delimiter: Character = ",") throws {
        self.delimiter = delimiter
        let source = Document.normalizeNewlines(text)
        newline = source.last == "\n"
        var field = "", raw = "", row: [Cell] = []
        var quoted = false, closed = false
        func finishField() {
            row.append(Cell(value: field, original: raw))
            field = ""; raw = ""; closed = false
        }
        func finishRow() {
            finishField()
            columnCount = max(columnCount, row.count)
            rows.append(row)
            row = []
        }
        for c in source {
            if quoted {
                raw.append(c)
                if c == "\"" { closed = true; quoted = false } else { field.append(c) }
            } else if c == delimiter {
                finishField()
            } else if c == "\n" {
                finishRow()
            } else if c == "\"" && (closed || raw.isEmpty) {
                raw.append(c)
                if closed { field.append(c) }
                quoted = true; closed = false
            } else {
                if closed || c == "\"" { throw ToolError("CSV · malformed quote in row \(rows.count + 1)") }
                raw.append(c)
                field.append(c)
            }
        }
        guard !quoted else { throw ToolError("CSV · missing closing quote in row \(rows.count + 1)") }
        if !newline { finishRow() }
    }
    subscript(_ row: Int, _ column: Int) -> String {
        get { column < rows[row].count ? rows[row][column].value : "" }
        set {
            if self[row,column] == newValue { return }
            while rows[row].count <= column { rows[row].append(Cell(value: "")) }
            rows[row][column] = Cell(value: Document.normalizeNewlines(newValue))
        }
    }
    func visibleLines(in row: Int) -> Int {
        var lines = 1
        for cell in rows[row] {
            var n = 1
            for b in cell.value.utf8 where b == 10 {
                n += 1
                if n == 6 { return 6 }
            }
            lines = max(lines, n)
        }
        return lines
    }
    mutating func appendRow() { rows.append(Array(repeating: Cell(value: ""), count: columnCount)) }
    mutating func appendColumn() {
        for r in rows.indices {
            while rows[r].count <= columnCount { rows[r].append(Cell(value: "")) }
        }
        columnCount += 1
    }
    mutating func removeRow(_ row: Int) {
        rows.remove(at: row)
        if rows.isEmpty { appendRow() }
    }
    func serialize() -> String {
        let lines = rows.map { row in
            row.map { cell -> String in
                if let original = cell.original { return original }
                let s = cell.value
                if s.contains(delimiter) || s.contains("\n") || s.contains("\"") {
                    return "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\""
                }
                return s
            }.joined(separator: String(delimiter))
        }
        return lines.joined(separator: "\n") + (newline ? "\n" : "")
    }
}
