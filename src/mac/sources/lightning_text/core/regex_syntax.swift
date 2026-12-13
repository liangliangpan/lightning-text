import Foundation

/// Regex-driven syntax definition with a tiny state machine for multi-line
/// constructs (block comments, template literals, docstrings).
final class RegexSyntax: SyntaxDefinition {
    struct Rule {
        var regex: NSRegularExpression
        var role: TokenRole
        var atLineStart: Bool = false
        var enterState: Int32 = 0
    }

    struct Region {
        var state: Int32
        var terminator: NSRegularExpression
        var role: TokenRole
    }

    let name: String
    let fileExtensions: [String]
    let lineComment: String?
    let blockComment: (start: String, end: String)?

    private let rules: [Rule]
    private let regions: [Int32: Region]

    init(name: String,
         fileExtensions: [String],
         lineComment: String? = nil,
         blockComment: (String, String)? = nil,
         rules: [Rule],
         regions: [Region] = []) {
        self.name = name
        self.fileExtensions = fileExtensions
        self.lineComment = lineComment
        self.blockComment = blockComment
        // Comment handling is derived from the language's declared comment
        // tokens, appended last so strings and keywords keep priority at ties.
        var allRules = rules
        if let lineComment,
           let regex = SyntaxRegex.tryMake(NSRegularExpression.escapedPattern(for: lineComment) + ".*") {
            allRules.append(Rule(regex: regex, role: .comment))
        }
        if let blockComment,
           let regex = SyntaxRegex.tryMake(NSRegularExpression.escapedPattern(for: blockComment.0)) {
            allRules.append(Rule(regex: regex, role: .comment, enterState: 1))
        }
        self.rules = allRules
        var map: [Int32: Region] = [:]
        if let blockComment, let terminator = SyntaxRegex.tryMake(NSRegularExpression.escapedPattern(for: blockComment.1)) {
            map[1] = Region(state: 1, terminator: terminator, role: .comment)
        }
        var nextState: Int32 = 2
        for region in regions {
            var region = region
            if region.state == 0 { region.state = nextState; nextState += 1 }
            map[region.state] = region
        }
        self.regions = map
    }

    func tokenize(line: String, startState: Int32) -> LineTokens {
        let ns = line as NSString
        let length = ns.length
        var tokens: [Token] = []
        tokens.reserveCapacity(8)
        var state = startState
        var position = 0

        while position < length {
            if state != 0, let region = regions[state] {
                let searchRange = NSRange(location: position, length: length - position)
                if let match = region.terminator.firstMatch(in: line, options: [], range: searchRange) {
                    let end = match.range.location + match.range.length
                    append(&tokens, position, end, region.role)
                    position = max(end, position + 1)
                    state = 0
                    continue
                } else {
                    append(&tokens, position, length, region.role)
                    position = length
                    break
                }
            }

            var bestRange: NSRange?
            var bestRule: Rule?
            let searchRange = NSRange(location: position, length: length - position)
            for rule in rules {
                if rule.atLineStart && position != 0 { continue }
                guard let match = rule.regex.firstMatch(in: line, options: [], range: searchRange) else { continue }
                if bestRange == nil || match.range.location < bestRange!.location {
                    bestRange = match.range
                    bestRule = rule
                    if match.range.location == position { break }
                }
            }

            guard let matchRange = bestRange, let rule = bestRule else {
                append(&tokens, position, length, .plain)
                break
            }

            if matchRange.location > position {
                append(&tokens, position, matchRange.location, .plain)
            }
            let end = matchRange.location + matchRange.length
            append(&tokens, matchRange.location, end, rule.role)
            position = max(end, matchRange.location + 1)
            if rule.enterState != 0 { state = rule.enterState }
        }

        return LineTokens(tokens: tokens, endState: state)
    }

    private func append(_ tokens: inout [Token], _ start: Int, _ end: Int, _ role: TokenRole) {
        guard end > start else { return }
        if let last = tokens.last, last.end == start, last.role == role {
            tokens[tokens.count - 1].end = end
            return
        }
        tokens.append(Token(start: start, end: end, role: role))
    }
}

enum SyntaxRegex {
    static func make(_ pattern: String, options: NSRegularExpression.Options = []) -> NSRegularExpression {
        // Patterns are authored by hand and validated by the self-test; a bad
        // pattern degrades to "never matches" instead of crashing the editor.
        (try? NSRegularExpression(pattern: pattern, options: options))
            ?? (try! NSRegularExpression(pattern: "(?!)"))
    }

    static func tryMake(_ pattern: String) -> NSRegularExpression? {
        try? NSRegularExpression(pattern: pattern)
    }

    /// Comma separated keywords to an alternation with word boundaries.
    static func keywords(_ words: String, boundaryLeft: String = "\\b", boundaryRight: String = "\\b") -> String {
        let parts = words.split(separator: " ").map { NSRegularExpression.escapedPattern(for: String($0)) }
        return boundaryLeft + "(?:" + parts.joined(separator: "|") + ")" + boundaryRight
    }
}

enum DefaultSyntaxes {
    static var all: [SyntaxDefinition] { CoreSyntaxes.all + ExtraSyntaxes.all }
}
