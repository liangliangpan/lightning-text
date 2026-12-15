import Foundation

/// One-based source coordinates. Match the editor's UTF-16 column convention.
struct SourceLocation: Equatable {
    let line: Int
    var column = 1
    var symbol: String?
}

struct ConsoleDiagnostic {
    let path: String
    let location: SourceLocation
    let range: NSRange

    // Swift/clang, Node stack frames, TypeScript and Python tracebacks.
    // No file access during hover. Never interpret a URL as a command or path.
    private static let pattern = try! NSRegularExpression(pattern:
        #"(?<![\w./:~\\-])(?:"([^"\r\n]+)"|'([^'\r\n]+)'|((?:/|\.\.?/|~/)[^:"'|\r\n]*?|[^\s:"'|()<>\[\],]+))(?::|\(|,\s*line\s+)([1-9]\d{0,8})(?:[:,]\s*([1-9]\d{0,8}))?\)?(?!\d)"#)

    static func links(in text: String) -> [ConsoleDiagnostic] {
        let string = text as NSString
        guard string.length <= 4096 && (text.contains(":") || text.contains("(") || text.contains(", line ")) else { return [] }
        return pattern.matches(in: text, range: NSRange(location: 0, length: string.length)).compactMap { match in
            guard let pathRange = (1...3).map({ match.range(at: $0) }).first(where: { $0.location != NSNotFound }),
                  let line = Int(string.substring(with: match.range(at: 4))) else { return nil }
            let path = string.substring(with: pathRange)
            guard !path.contains("://"), !path.hasPrefix("//"), !path.contains("\0"),
                  path.contains("/") || (path as NSString).pathExtension.first?.isLetter == true else { return nil }
            let col = match.range(at: 5)
            let column = col.location == NSNotFound ? 1 : Int(string.substring(with: col)) ?? 1
            return ConsoleDiagnostic(path: path, location: SourceLocation(line: line, column: column), range: match.range)
        }
    }
}
