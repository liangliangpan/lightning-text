import Foundation

/// Align the two sides of each change without generating another diff.
/// No line wrapping means the two synchronized scroll views share their y axis.
struct PatchColumns {
    struct Side {
        var text = ""
        var changes: [NSRange] = []
        var headings: [NSRange] = []
        private var offset = 0

        mutating func append(_ line: String, changed: Bool = false, heading: Bool = false) {
            let row = line + "\n"
            let range = NSRange(location: offset, length: row.utf16.count)
            text += row
            if changed { changes.append(range) }
            if heading { headings.append(range) }
            offset += range.length
        }
    }

    var old = Side()
    var new = Side()

    init?(_ patch: String) {
        guard patch.utf8.count <= 524288 else { return nil }
        var left = 0, right = 0, started = false
        var removed = [String](), added = [String]()
        func numbered(_ n: Int, _ content: Substring) -> String {
            String(format: "%5d │ ", n) + content.replacingOccurrences(of: "\t", with: "    ")
        }
        func flush() {
            for i in 0..<max(removed.count, added.count) {
                old.append(i < removed.count ? removed[i] : "", changed: i < removed.count)
                new.append(i < added.count ? added[i] : "", changed: i < added.count)
            }
            removed.removeAll(keepingCapacity: true)
            added.removeAll(keepingCapacity: true)
        }
        let lines = patch.split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.count < 10000 else { return nil }
        for line in lines {
            if line.hasPrefix("@@ ") {
                flush()
                let parts = line.split(separator: " ")
                guard parts.count >= 4,
                      let a = Int(parts[1].dropFirst().prefix(while: \.isNumber)),
                      let b = Int(parts[2].dropFirst().prefix(while: \.isNumber)) else { return nil }
                left = a
                right = b
                started = true
                old.append("  ⋯    −\(left)", heading: true)
                new.append("  ⋯    +\(right)", heading: true)
            } else if started {
                switch line.first {
                case "-": removed.append(numbered(left, line.dropFirst())); left += 1
                case "+": added.append(numbered(right, line.dropFirst())); right += 1
                case " ":
                    flush()
                    old.append(numbered(left, line.dropFirst()))
                    new.append(numbered(right, line.dropFirst()))
                    left += 1
                    right += 1
                case "\\": break
                default: break
                }
            }
        }
        guard started else { return nil }
        flush()
    }
}
