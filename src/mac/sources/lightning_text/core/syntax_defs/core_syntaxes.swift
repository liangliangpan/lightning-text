import Foundation

private func rx(_ pattern: String, _ options: NSRegularExpression.Options = []) -> NSRegularExpression {
    SyntaxRegex.make(pattern, options: options)
}

private func rule(_ pattern: String,
                  _ role: TokenRole,
                  atLineStart: Bool = false,
                  enterState: Int32 = 0,
                  options: NSRegularExpression.Options = []) -> RegexSyntax.Rule {
    RegexSyntax.Rule(regex: rx(pattern, options), role: role, atLineStart: atLineStart, enterState: enterState)
}

enum CoreSyntaxes {
    static var all: [SyntaxDefinition] {
        [swift, javascript, typescript, python, json, shell, markdown]
    }

    // MARK: Swift

    static let swift: RegexSyntax = {
        var rules: [RegexSyntax.Rule] = []
        rules.append(rule(#"\b(?:func|let|var|if|else|guard|switch|case|default|for|while|repeat|return|break|continue|fallthrough|defer|do|catch|throw|throws|rethrows|try|import|typealias|associatedtype|protocol|extension|class|struct|enum|actor|init|deinit|subscript|inout|where|as|is|any|some|async|await|convenience|required|override|final|static|mutating|nonmutating|lazy|weak|unowned|public|private|fileprivate|internal|open|in|indirect|optional|nil|self|super|true|false)\b"#, .keyword))
        rules.append(rule(#"\b(?:Int|Int8|Int16|Int32|Int64|UInt|UInt8|UInt16|UInt32|UInt64|Float|Double|Bool|String|Character|Array|Dictionary|Set|Optional|Any|AnyObject|Void|Never|Result|Error|Self)\b"#, .storageType))
        rules.append(rule(#"\b(?:@[A-Za-z_][A-Za-z0-9_]*)\b"#, .keyword))
        rules.append(rule(#"\b\d+(?:\.\d+)?(?:[eE][+-]?\d+)?\b"#, .number))
        rules.append(rule(#"\b(?:0x[0-9a-fA-F]+|0b[01]+|0o[0-7]+)\b"#, .number))
        rules.append(rule(#"\b[A-Z][A-Za-z0-9_]*\b"#, .type))
        rules.append(rule(#"\bfunc\s+([A-Za-z_][A-Za-z0-9_]*)"#, .function))
        rules.append(rule(#"\b([A-Za-z_][A-Za-z0-9_]*)\s*(?=\()"#, .functionCall))
        rules.append(rule(#"(?<=\.)[A-Za-z_][A-Za-z0-9_]*"#, .attribute))
        rules.append(rule(#"\"(?:[^\"\\\n]|\\.)*\""#, .string))
        rules.append(rule(#"\"(?:[^\"\n]|\\.)*$"#, .string))
        return RegexSyntax(
            name: "Swift",
            fileExtensions: ["swift"],
            lineComment: "//",
            blockComment: ("/*", "*/"),
            rules: rules
        )
    }()

    // MARK: JavaScript

    static let javascript: RegexSyntax = {
        var rules: [RegexSyntax.Rule] = []
        rules.append(rule(#"\b(?:break|case|catch|class|const|continue|debugger|default|delete|do|else|export|extends|finally|for|function|if|import|in|instanceof|let|new|of|return|static|super|switch|this|throw|try|typeof|var|void|while|with|yield|async|await|get|set|from|as)\b"#, .keyword))
        rules.append(rule(#"\b(?:true|false|null|undefined|NaN|Infinity)\b"#, .constant))
        rules.append(rule(#"\b(?:0[xX][0-9a-fA-F]+|0[bB][01]+|0[oO][0-7]+|\d+(?:\.\d+)?(?:[eE][+-]?\d+)?)\b"#, .number))
        rules.append(rule(#"\b(?:Array|Object|String|Number|Boolean|Math|JSON|Date|RegExp|Promise|Map|Set|Symbol|Error|console|window|document|globalThis|process)\b"#, .type))
        rules.append(rule(#"\b([A-Za-z_$][A-Za-z0-9_$]*)\s*(?=\()"#, .functionCall))
        rules.append(rule(#"(?<=\.)[A-Za-z_$][A-Za-z0-9_$]*"#, .attribute))
        rules.append(rule(#"`"#, .string, enterState: 2))
        rules.append(rule(#"'(?:[^'\\\n]|\\.)*'"#, .string))
        rules.append(rule(#"'(?:[^'\n]|\\.)*$"#, .string))
        rules.append(rule(#""(?:[^"\\\n]|\\.)*""#, .string))
        rules.append(rule(#""(?:[^"\n]|\\.)*$"#, .string))
        rules.append(rule(#"\b(?:\d+)\b(?=\s*:)"#, .stringKey))
        return RegexSyntax(
            name: "JavaScript",
            fileExtensions: ["js", "jsx", "mjs", "cjs", "json5"],
            lineComment: "//",
            blockComment: ("/*", "*/"),
            rules: rules,
            regions: [RegexSyntax.Region(state: 2, terminator: rx(#"`"#), role: .string)]
        )
    }()

    static let typescript: RegexSyntax = {
        var rules: [RegexSyntax.Rule] = []
        rules.append(rule(#"\b(?:break|case|catch|class|const|continue|debugger|default|delete|do|else|export|extends|finally|for|function|if|import|in|instanceof|let|new|of|return|static|super|switch|this|throw|try|typeof|var|void|while|with|yield|async|await|get|set|from|as|interface|type|enum|namespace|declare|implements|abstract|readonly|public|private|protected|satisfies|keyof|infer|is|asserts)\b"#, .keyword))
        rules.append(rule(#"\b(?:true|false|null|undefined|NaN|Infinity)\b"#, .constant))
        rules.append(rule(#"\b(?:string|number|boolean|any|unknown|never|object|symbol|bigint|void)\b"#, .storageType))
        rules.append(rule(#"\b(?:0[xX][0-9a-fA-F]+|0[bB][01]+|0[oO][0-7]+|\d+(?:\.\d+)?(?:[eE][+-]?\d+)?)\b"#, .number))
        rules.append(rule(#"\b(?:Array|Object|String|Number|Boolean|Math|JSON|Date|RegExp|Promise|Map|Set|Symbol|Error|console|Partial|Record|Readonly)\b"#, .type))
        rules.append(rule(#"\b([A-Za-z_$][A-Za-z0-9_$]*)\s*(?=\()"#, .functionCall))
        rules.append(rule(#"(?<=\.)[A-Za-z_$][A-Za-z0-9_$]*"#, .attribute))
        rules.append(rule(#"`"#, .string, enterState: 2))
        rules.append(rule(#"'(?:[^'\\\n]|\\.)*'"#, .string))
        rules.append(rule(#"'(?:[^'\n]|\\.)*$"#, .string))
        rules.append(rule(#""(?:[^"\\\n]|\\.)*""#, .string))
        rules.append(rule(#""(?:[^"\n]|\\.)*$"#, .string))
        return RegexSyntax(
            name: "TypeScript",
            fileExtensions: ["ts", "tsx", "mts", "cts"],
            lineComment: "//",
            blockComment: ("/*", "*/"),
            rules: rules,
            regions: [RegexSyntax.Region(state: 2, terminator: rx(#"`"#), role: .string)]
        )
    }()

    // MARK: Python

    static let python: RegexSyntax = {
        var rules: [RegexSyntax.Rule] = []
        rules.append(rule(#"\b(?:and|as|assert|async|await|break|class|continue|def|del|elif|else|except|finally|for|from|global|if|import|in|is|lambda|nonlocal|not|or|pass|raise|return|try|while|with|yield|match|case|self|cls)\b"#, .keyword))
        rules.append(rule(#"\b(?:True|False|None|NotImplemented|Ellipsis)\b"#, .constant))
        rules.append(rule(#"\b(?:int|float|str|bool|bytes|list|dict|set|tuple|object|type|Exception|ValueError|TypeError|KeyError|IndexError|range|len|print|open|super|enumerate|zip|map|filter|sorted|sum|min|max|any|all|isinstance|getattr|setattr|hasattr)\b"#, .type))
        rules.append(rule(#"\b\d+(?:\.\d+)?(?:[eE][+-]?\d+)?\b"#, .number))
        rules.append(rule(#"\b(?:0[xX][0-9a-fA-F]+|0[bB][01]+|0[oO][0-7]+)\b"#, .number))
        rules.append(rule(#"@[A-Za-z_][A-Za-z0-9_.]*"#, .keyword))
        rules.append(rule(#"\bdef\s+([A-Za-z_][A-Za-z0-9_]*)"#, .function))
        rules.append(rule(#"\b([A-Za-z_][A-Za-z0-9_]*)\s*(?=\()"#, .functionCall))
        rules.append(rule(#"\"\"\""#, .string, enterState: 2))
        rules.append(rule(#"'''"#, .string, enterState: 3))
        rules.append(rule(#"[rbfuRBFU]{0,2}"(?:[^"\\\n]|\\.)*""#, .string))
        rules.append(rule(#"[rbfuRBFU]{0,2}"(?:[^"\n]|\\.)*$"#, .string))
        rules.append(rule(#"[rbfuRBFU]{0,2}'(?:[^'\\\n]|\\.)*'"#, .string))
        rules.append(rule(#"[rbfuRBFU]{0,2}'(?:[^'\n]|\\.)*$"#, .string))
        return RegexSyntax(
            name: "Python",
            fileExtensions: ["py", "pyw", "pyi"],
            lineComment: "#",
            blockComment: nil,
            rules: rules,
            regions: [
                RegexSyntax.Region(state: 2, terminator: rx(#"\"\"\""#), role: .string),
                RegexSyntax.Region(state: 3, terminator: rx(#"'''"#), role: .string),
            ]
        )
    }()

    // MARK: JSON

    static let json: RegexSyntax = {
        var rules: [RegexSyntax.Rule] = []
        rules.append(rule(#""(?:[^"\\]|\\.)*"(?=\s*:)"#, .stringKey))
        rules.append(rule(#""(?:[^"\\]|\\.)*""#, .string))
        rules.append(rule(#"-?\b\d+(?:\.\d+)?(?:[eE][+-]?\d+)?\b"#, .number))
        rules.append(rule(#"\b(?:true|false|null)\b"#, .constant))
        rules.append(rule(#"[{}\[\],:]"#, .punctuation))
        return RegexSyntax(
            name: "JSON",
            fileExtensions: ["json", "jsonc", "sublime-settings", "sublime-keymap", "sublime-theme", "sublime-color-scheme", "sublime-syntax", "sublime-session", "ipynb"],
            lineComment: nil,
            blockComment: ("/*", "*/"),
            rules: rules
        )
    }()

    // MARK: Shell

    static let shell: RegexSyntax = {
        var rules: [RegexSyntax.Rule] = []
        rules.append(rule(#"\b(?:if|then|else|elif|fi|for|while|until|do|done|case|esac|function|return|break|continue|local|export|readonly|declare|source|alias|unalias|shift|trap|set|unset|in|select|time|coproc)\b"#, .keyword))
        rules.append(rule(#"\b(?:echo|printf|read|cd|pwd|ls|cp|mv|rm|mkdir|rmdir|touch|cat|grep|sed|awk|find|xargs|sort|uniq|head|tail|wc|cut|tr|chmod|chown|curl|wget|git|docker|kubectl|make|brew|sudo|apt|yum|tar|gzip|ssh|scp|rsync|npm|node|python3?|pip3?|swift)\b"#, .functionCall))
        rules.append(rule(#"\$\{?[A-Za-z_][A-Za-z0-9_]*\}?"#, .variable))
        rules.append(rule(#"\$[0-9@*#?$!-]"#, .variable))
        rules.append(rule(#"\b\d+\b"#, .number))
        rules.append(rule(#""(?:[^"\\]|\\.)*""#, .string))
        rules.append(rule(#"'[^']*'"#, .string))
        rules.append(rule(#"(?:^|\s)(--?[A-Za-z][A-Za-z0-9-]*)"#, .attribute))
        rules.append(rule(#"&&|\|\||[|&;<>()]"#, .operatorTok))
        return RegexSyntax(
            name: "Shell",
            fileExtensions: ["sh", "bash", "zsh", "fish", "command", "env", "bashrc", "zshrc", "profile", "bash_profile", "zprofile"],
            lineComment: "#",
            blockComment: nil,
            rules: rules
        )
    }()

    // MARK: Markdown

    static let markdown: RegexSyntax = {
        var rules: [RegexSyntax.Rule] = []
        rules.append(rule(#"^#{1,6}\s.*$"#, .markupHeading, atLineStart: true))
        rules.append(rule(#"^```.*$"#, .markupCode, atLineStart: true))
        rules.append(rule(#"`[^`\n]+`"#, .markupCode))
        rules.append(rule(#"\*\*[^*\n]+\*\*|__[^_\n]+__"#, .markupBold))
        rules.append(rule(#"(?<![\*_])\*[^*\n]+\*(?![\*_])|(?<![_])_[^_\n]+_(?!_)"#, .markupItalic))
        rules.append(rule(#"!?\[[^\]\n]*\]\([^)\n]*\)"#, .markupLink))
        rules.append(rule(#"^>\s.*$"#, .comment, atLineStart: true))
        rules.append(rule(#"^\s*(?:[-*+]|\d+\.)\s"#, .markupList))
        rules.append(rule(#"^\s*(?:---+|\*\*\*+|___+)\s*$"#, .comment, atLineStart: true))
        rules.append(rule(#"https?://\S+"#, .markupLink))
        return RegexSyntax(
            name: "Markdown",
            fileExtensions: ["md", "markdown", "mdown", "mdx", "rst"],
            lineComment: nil,
            blockComment: nil,
            rules: rules
        )
    }()
}
