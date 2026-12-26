import Foundation

struct MermaidSyntax: SyntaxDefinition {
    static let extensions = ["mmd", "mermaid"]
    let name = "Mermaid"
    var fileExtensions: [String] { Self.extensions }
    var lineComment: String? { "%%" }
    func affectsSubsequentLines(_ line: String) -> Bool { false }

    // Compile on first use. Scan a chain of nodes once, then classify the
    // identifiers without trying every keyword at every character.
    private static let keywords = Set("""
        flowchart graph sequenceDiagram classDiagram classDiagram-v2 stateDiagram stateDiagram-v2
        erDiagram gantt journey pie mindmap timeline gitGraph quadrantChart requirementDiagram
        C4Context C4Container C4Component C4Dynamic C4Deployment architecture-beta block-beta
        kanban packet-beta radar-beta sankey-beta treemap-beta xychart-beta architecture block
        packet radar sankey treemap xychart subgraph direction end style classDef class linkStyle
        click callback href participant actor as create destroy activate deactivate autonumber
        note Note over left right of loop alt else opt par and critical option break rect box state
        namespace title section dateFormat axisFormat excludes after done active crit milestone
        showData commit branch checkout merge cherry-pick
        """.split(whereSeparator: \.isWhitespace).map(String.init))
    private static let pattern = SyntaxRegex.make([
        #"%%.*"#,
        #"([|}][o|](?:--|\.\.)[o|][|{]|(?:<<|<\|?|[ox*])?(?:-[-.]*|=+|~{3,}|\.{2,})(?:\|?>{1,2}|[ox*)])?|:::)"#,
        #"("(?:[^"\\]|\\.)*"?|\[[^\[\]]*\]|\([^()]*\)|\{[^{}]*\}|\|[^|]+\|)"#,
        #"#[0-9a-fA-F]{3,8}"#,
        #"(\d+(?:\.\d+)?(?!\w))"#,
        #"\w+(?:-\w+)*"#
    ].joined(separator: "|"))

    private static func role(_ match: NSTextCheckingResult, in line: NSString) -> TokenRole {
        if match.range(at: 1).location != NSNotFound { return .operatorTok }
        if match.range(at: 2).location != NSNotFound { return .string }
        if match.range(at: 3).location != NSNotFound { return .number }
        let word = line.substring(with: match.range)
        switch word {
        case "TB", "TD", "BT", "RL", "LR", "true", "false": return .constant
        default:
            if word.hasPrefix("#") { return .constant }
            if word.hasPrefix("%%") { return word.hasPrefix("%%{") ? .attribute : .comment }
            return keywords.contains(word) ? .keyword : .variable
        }
    }

    func tokenize(line: String, startState: Int32) -> LineTokens {
        let text = line as NSString
        var tokens: [Token] = []
        var position = 0
        Self.pattern.enumerateMatches(in: line, range: NSRange(location: 0, length: text.length)) { match, _, _ in
            guard let match else { return }
            let start = match.range.location
            if start > position { tokens.append(Token(start: position, end: start, role: .plain)) }
            position = NSMaxRange(match.range)
            tokens.append(Token(start: start, end: position, role: Self.role(match, in: text)))
        }
        if position < text.length { tokens.append(Token(start: position, end: text.length, role: .plain)) }
        return LineTokens(tokens: tokens, endState: 0)
    }
}
