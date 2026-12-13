import Foundation

enum StructuredFormat: String {
    case json = "JSON", xml = "XML"

    struct Changes {
        var edits: [Document.EditRequest] = []
        var selections = SelectionSet()
    }

    /// Work on a value snapshot so large documents can be parsed off the
    /// main thread. Validate every selection before committing any edit.
    func changes(buffer: GapBuffer, lines: LineIndex, selections: SelectionSet,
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
            var text: String
            switch self {
            case .json:
                var formatter = JSONFormatter(original, indent: indent, origin: start, base: base)
                text = try formatter.format()
            case .xml:
                text = try XMLFormatter.format(original, indent: indent, origin: start, base: base)
            }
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
}
