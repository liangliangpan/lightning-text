import Foundation

enum TokenRole: String {
    case plain
    case comment
    case string
    case stringKey
    case number
    case constant
    case keyword
    case storageType
    case type
    case function
    case functionCall
    case tag
    case attribute
    case variable
    case parameter
    case operatorTok
    case punctuation
    case invalid
    case markupHeading
    case markupBold
    case markupItalic
    case markupLink
    case markupCode
    case markupList
    case diffAdded
    case diffDeleted
    case diffChanged
}

struct Token {
    var start: Int
    var end: Int
    var role: TokenRole

    var range: Range<Int> { start..<end }
}

/// One line of tokens plus the parser state to carry into the next line.
struct LineTokens {
    var tokens: [Token]
    var endState: Int32
}

protocol SyntaxDefinition {
    var name: String { get }
    var fileExtensions: [String] { get }
    var lineComment: String? { get }
    var blockComment: (start: String, end: String)? { get }
    /// Tokenize a single line (without its trailing newline).
    func tokenize(line: String, startState: Int32) -> LineTokens
    /// Cheap test: can this line change the state of following lines?
    func affectsSubsequentLines(_ line: String) -> Bool
}

extension SyntaxDefinition {
    var lineComment: String? { nil }
    var blockComment: (start: String, end: String)? { nil }
    func affectsSubsequentLines(_ line: String) -> Bool { true }
}

enum SyntaxRegistry {
    private static var byExtension: [String: SyntaxDefinition] = [:]
    private static var byName: [String: SyntaxDefinition] = [:]
    private(set) static var all: [SyntaxDefinition] = []
    static let plainText = PlainTextSyntax()

    static func register(_ defs: [SyntaxDefinition]) {
        for def in defs {
            all.append(def)
            byName[def.name.lowercased()] = def
            for ext in def.fileExtensions {
                byExtension[ext.lowercased()] = def
            }
        }
        all.sort { $0.name < $1.name }
    }

    static func syntax(forURL url: URL) -> SyntaxDefinition {
        let ext = url.pathExtension.lowercased()
        let name = url.lastPathComponent.lowercased()
        if let def = byExtension[ext] { return def }
        switch name {
        case "makefile", "gnumakefile": return byName["makefile"] ?? plainText
        case "dockerfile": return byName["dockerfile"] ?? plainText
        case ".bashrc", ".zshrc", ".profile", ".bash_profile": return byName["shell"] ?? plainText
        case ".gitconfig": return byName["ini"] ?? plainText
        default: return plainText
        }
    }

    static func syntax(named name: String) -> SyntaxDefinition {
        byName[name.lowercased()] ?? plainText
    }

    static var names: [String] { all.map(\.name) + ["Plain Text"] }
}

struct PlainTextSyntax: SyntaxDefinition {
    var name: String { "Plain Text" }
    var fileExtensions: [String] { ["txt", "text", "log"] }
    func tokenize(line: String, startState: Int32) -> LineTokens {
        LineTokens(tokens: [], endState: 0)
    }
    func affectsSubsequentLines(_ line: String) -> Bool { false }
}
