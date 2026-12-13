import Foundation

// MARK: - Shared helpers
//
// Every language below is a plain list of `rules` walked left to right by
// RegexSyntax. Two engine details drive most of the ordering decisions in this
// file:
//   * the first rule that matches exactly at the current position wins, so
//     comment/string rules must be listed before the operator rules that would
//     otherwise swallow their opening delimiter;
//   * `atLineStart` rules only fire at position 0 and their pattern must start
//     with `^`.

private func rx(_ pattern: String, _ options: NSRegularExpression.Options = []) -> NSRegularExpression {
    (try? NSRegularExpression(pattern: pattern, options: options)) ?? (try! NSRegularExpression(pattern: "(?!)"))
}

private func rule(_ pattern: String, _ role: TokenRole, atLineStart: Bool = false,
                  enterState: Int32 = 0, options: NSRegularExpression.Options = []) -> RegexSyntax.Rule {
    RegexSyntax.Rule(regex: rx(pattern, options), role: role, atLineStart: atLineStart, enterState: enterState)
}

enum SystemsSyntaxes {
    static var all: [SyntaxDefinition] {
        [c, cpp, objc, java, kotlin, go, rust, ruby, sql, yaml, toml, ini, diff, lua, makefile, dockerfile]
    }

    // MARK: - C
    //
    // The preprocessor directive is matched first at line start, then a
    // lookbehind anchored on the word "include" picks up `<stdio.h>` (ICU
    // lookbehind can see text before the position the engine resumes at, which
    // is how the angle-bracket header gets a string role without a second
    // state). `NULL`/macro constants are matched before the generic
    // capitalized-identifier type rule.
    static let c: RegexSyntax = {
        var rules: [RegexSyntax.Rule] = []
        rules.append(rule(#"//.*$"#, .comment))
        rules.append(rule(#"/\*"#, .comment, enterState: 1))
        rules.append(rule(#"\"(?:[^\"\\\n]|\\.)*\""#, .string))
        rules.append(rule(#"'(?:[^'\\\n]|\\.)*'"#, .string))
        rules.append(rule(#"^[ \t]*#[ \t]*(?:include|include_next|define|undef|if|ifdef|ifndef|elif|else|endif|pragma|error|warning|line|import|assert)\b"#, .keyword, atLineStart: true))
        rules.append(rule(#"(?<=\binclude)[ \t]*<[^>\n]+>"#, .string))
        rules.append(rule(#"\b(?:auto|break|case|const|continue|default|do|else|enum|extern|for|goto|if|inline|register|restrict|return|signed|sizeof|static|struct|switch|typedef|union|unsigned|volatile|while|asm|typeof|_Atomic|_Alignas|_Alignof|_Generic|_Noreturn|_Static_assert|_Thread_local|__attribute__|__declspec|__inline|__restrict)\b"#, .keyword))
        rules.append(rule(#"\b(?:true|false|NULL|EOF|stdin|stdout|stderr|EXIT_SUCCESS|EXIT_FAILURE|SEEK_SET|SEEK_CUR|SEEK_END)\b"#, .constant))
        rules.append(rule(#"\b(?:void|char|short|int|long|float|double|bool|size_t|ssize_t|ptrdiff_t|int8_t|int16_t|int32_t|int64_t|uint8_t|uint16_t|uint32_t|uint64_t|intptr_t|uintptr_t|wchar_t|char16_t|char32_t|FILE|va_list|time_t|off_t|pid_t|mode_t|socklen_t)\b"#, .storageType))
        rules.append(rule(#"\b[A-Z][A-Z0-9_]{2,}\b"#, .constant))
        rules.append(rule(#"\b[A-Z][A-Za-z0-9_]*\b"#, .type))
        rules.append(rule(#"\b(?:0[xX][0-9a-fA-F]+(?:\.[0-9a-fA-F]*)?(?:[pP][+-]?\d+)?|0[bB][01]+|\d+(?:\.\d*)?(?:[eE][+-]?\d+)?)[uUlLfF]*\b"#, .number))
        rules.append(rule(#"\b[A-Za-z_][A-Za-z0-9_]*(?=\s*\()"#, .functionCall))
        rules.append(rule(#"<<=|>>=|->|&&|\|\||\+\+|--|[-+*/%=<>!&|^~?:]"#, .operatorTok))
        rules.append(rule(#"[{}()\[\];,]"#, .punctuation))
        return RegexSyntax(
            name: "C",
            fileExtensions: ["c", "h"],
            lineComment: "//",
            blockComment: ("/*", "*/"),
            rules: rules
        )
    }()

    // MARK: - C++
    //
    // Extends the C rule set with classes/templates and a multi-line raw-string
    // state for `R"(...)"`. `std` is typed so `std::vector<Foo>` reads as
    // namespace + type; `operator`-like keywords stay keywords.
    static let cpp: RegexSyntax = {
        var rules: [RegexSyntax.Rule] = []
        rules.append(rule(#"//.*$"#, .comment))
        rules.append(rule(#"/\*"#, .comment, enterState: 1))
        rules.append(rule(#"\b(?:u8|u|U|L)?R\""#, .string, enterState: 2))
        rules.append(rule(#"\"(?:[^\"\\\n]|\\.)*\""#, .string))
        rules.append(rule(#"'(?:[^'\\\n]|\\.)*'"#, .string))
        rules.append(rule(#"^[ \t]*#[ \t]*(?:include|include_next|define|undef|if|ifdef|ifndef|elif|else|endif|pragma|error|warning|line|import|assert)\b"#, .keyword, atLineStart: true))
        rules.append(rule(#"(?<=\binclude)[ \t]*<[^>\n]+>"#, .string))
        rules.append(rule(#"\b(?:alignas|alignof|and|and_eq|asm|auto|bitand|bitor|break|case|catch|class|compl|concept|const|consteval|constexpr|constinit|const_cast|continue|co_await|co_return|co_yield|decltype|default|delete|do|dynamic_cast|else|enum|explicit|export|extern|final|for|friend|goto|if|inline|mutable|namespace|new|noexcept|not|not_eq|nullptr|operator|or|or_eq|override|private|protected|public|register|reinterpret_cast|requires|return|sizeof|static|static_assert|static_cast|struct|switch|template|this|thread_local|throw|try|typedef|typeid|typename|union|using|virtual|volatile|while|xor|xor_eq)\b"#, .keyword))
        rules.append(rule(#"\b(?:true|false|NULL|EOF|stdin|stdout|stderr)\b"#, .constant))
        rules.append(rule(#"\b(?:void|bool|char|char8_t|char16_t|char32_t|wchar_t|short|int|long|float|double|size_t|ssize_t|ptrdiff_t|int8_t|int16_t|int32_t|int64_t|uint8_t|uint16_t|uint32_t|uint64_t|intptr_t|uintptr_t|string|wstring|u16string|u32string|string_view|std::size_t|std::string|std::string_view)\b"#, .storageType))
        rules.append(rule(#"\bstd\b"#, .type))
        rules.append(rule(#"\b[A-Z][A-Z0-9_]{2,}\b"#, .constant))
        rules.append(rule(#"\b[A-Z][A-Za-z0-9_]*\b"#, .type))
        rules.append(rule(#"\b(?:0[xX][0-9a-fA-F']+(?:\.[0-9a-fA-F']*)?(?:[pP][+-]?\d+)?|0[bB][01']+|\d[\d']*(?:\.\d[\d']*)?(?:[eE][+-]?\d+)?)[uUlLfF]*\b"#, .number))
        rules.append(rule(#"\b[A-Za-z_][A-Za-z0-9_]*(?=\s*\()"#, .functionCall))
        rules.append(rule(#"::|->|\.\.\.|<<=|>>=|&&|\|\||\+\+|--|[-+*/%=<>!&|^~?:]"#, .operatorTok))
        rules.append(rule(#"[{}()\[\];,]"#, .punctuation))
        return RegexSyntax(
            name: "C++",
            fileExtensions: ["cpp", "cc", "cxx", "c++", "hpp", "hh", "hxx", "h++", "ipp", "tpp", "inl"],
            lineComment: "//",
            blockComment: ("/*", "*/"),
            rules: rules,
            regions: [RegexSyntax.Region(state: 2, terminator: rx(#"\)\""#), role: .string)]
        )
    }()

    // MARK: - Objective-C
    //
    // Adds `@"literal"` strings, `@interface`-style keywords and the `- (void)`
    // method markers to the C rule set. Selectors (`setName:`) are matched only
    // when a typed argument follows the colon so ternaries stay operators.
    static let objc: RegexSyntax = {
        var rules: [RegexSyntax.Rule] = []
        rules.append(rule(#"//.*$"#, .comment))
        rules.append(rule(#"/\*"#, .comment, enterState: 1))
        rules.append(rule(#"@\"(?:[^\"\\\n]|\\.)*\""#, .string))
        rules.append(rule(#"\"(?:[^\"\\\n]|\\.)*\""#, .string))
        rules.append(rule(#"'(?:[^'\\\n]|\\.)*'"#, .string))
        rules.append(rule(#"^[ \t]*#[ \t]*(?:include|import|include_next|define|undef|if|ifdef|ifndef|elif|else|endif|pragma|error|warning|line)\b"#, .keyword, atLineStart: true))
        rules.append(rule(#"(?<=\binclude)[ \t]*<[^>\n]+>"#, .string))
        rules.append(rule(#"(?<=\bimport)[ \t]*<[^>\n]+>"#, .string))
        rules.append(rule(#"@(?:interface|implementation|protocol|end|property|synthesize|dynamic|selector|encode|autoreleasepool|try|catch|finally|throw|synchronized|required|optional|public|private|protected|package|class|import|compatibility_alias|defs|available)\b"#, .keyword))
        rules.append(rule(#"\b(?:auto|break|case|const|continue|default|do|else|enum|extern|for|goto|if|inline|register|restrict|return|sizeof|static|struct|switch|typedef|union|unsigned|volatile|while|_Atomic|_Static_assert|__attribute__|__declspec|self|super)\b"#, .keyword))
        rules.append(rule(#"\b(?:nil|Nil|YES|NO|TRUE|FALSE|NULL|true|false|EOF)\b"#, .constant))
        rules.append(rule(#"\b(?:id|BOOL|SEL|Class|IMP|instancetype|NSInteger|NSUInteger|CGFloat|NSTimeInterval|NSRange|NSRect|NSPoint|NSSize|void|char|short|int|long|float|double|signed|size_t|ssize_t|int8_t|int16_t|int32_t|int64_t|uint8_t|uint16_t|uint32_t|uint64_t|intptr_t|uintptr_t|wchar_t|FILE|time_t|off_t|pid_t)\b"#, .storageType))
        rules.append(rule(#"\b[A-Z][A-Z0-9_]{2,}\b"#, .constant))
        rules.append(rule(#"\b[A-Z][A-Za-z0-9_]*\b"#, .type))
        rules.append(rule(#"\b(?:0[xX][0-9a-fA-F]+(?:\.[0-9a-fA-F]*)?(?:[pP][+-]?\d+)?|0[bB][01]+|\d+(?:\.\d*)?(?:[eE][+-]?\d+)?)[uUlLfF]*\b"#, .number))
        rules.append(rule(#"^[ \t]*[-+][ \t]*(?=\()"#, .function, atLineStart: true))
        rules.append(rule(#"\b[A-Za-z_][A-Za-z0-9_]*(?=:\()"#, .function))
        rules.append(rule(#"\b[A-Za-z_][A-Za-z0-9_]*(?=\s*\()"#, .functionCall))
        rules.append(rule(#"<<=|>>=|->|&&|\|\||\+\+|--|[-+*/%=<>!&|^~?:]"#, .operatorTok))
        rules.append(rule(#"[{}()\[\];,]"#, .punctuation))
        return RegexSyntax(
            name: "Objective-C",
            fileExtensions: ["m", "mm"],
            lineComment: "//",
            blockComment: ("/*", "*/"),
            rules: rules
        )
    }()

    // MARK: - Java
    //
    // Text blocks (`"""`) get their own state so they cannot be confused with
    // concatenated `""` literals. Capitalized identifiers become types, with the
    // boxed primitives and collections pinned to storageType first.
    static let java: RegexSyntax = {
        var rules: [RegexSyntax.Rule] = []
        rules.append(rule(#"//.*$"#, .comment))
        rules.append(rule(#"/\*"#, .comment, enterState: 1))
        rules.append(rule(#"\"\"\""#, .string, enterState: 2))
        rules.append(rule(#"\"(?:[^\"\\\n]|\\.)*\""#, .string))
        rules.append(rule(#"'(?:[^'\\\n]|\\.)'"#, .string))
        rules.append(rule(#"\b(?:abstract|assert|break|case|catch|class|const|continue|default|do|else|enum|extends|final|finally|for|goto|if|implements|import|instanceof|interface|module|native|new|non-sealed|opens|package|permits|private|protected|provides|public|record|requires|return|sealed|static|strictfp|super|switch|synchronized|this|throw|throws|transient|try|uses|var|volatile|while|with|yield)\b"#, .keyword))
        rules.append(rule(#"\b(?:true|false|null)\b"#, .constant))
        rules.append(rule(#"\b(?:boolean|byte|char|short|int|long|float|double|void|String|Object|Integer|Long|Short|Byte|Double|Float|Boolean|Character|Void|Number|List|Map|Set|ArrayList|LinkedList|HashMap|TreeMap|HashSet|Optional|Stream|Collection|Iterable|Iterator|Comparable|Comparator|Runnable|Thread|Exception|RuntimeException|Error|Throwable|Class|Enum|Record|StringBuilder|BigDecimal|BigInteger|LocalDate|LocalDateTime|Instant|Duration)\b"#, .storageType))
        rules.append(rule(#"@[A-Za-z_][A-Za-z0-9_.]*"#, .keyword))
        rules.append(rule(#"\b[A-Z][A-Za-z0-9_]*\b"#, .type))
        rules.append(rule(#"\b(?:0[xX][0-9a-fA-F_]+|0[bB][01_]+|\d[\d_]*(?:\.\d[\d_]*)?(?:[eE][+-]?\d+)?)[fFdDlL]?\b"#, .number))
        rules.append(rule(#"\b[A-Za-z_][A-Za-z0-9_]*(?=\s*\()"#, .functionCall))
        rules.append(rule(#"->|::|&&|\|\||==|!=|<=|>=|\+\+|--|[-+*/%=<>!&|^~?]"#, .operatorTok))
        rules.append(rule(#"[{}()\[\];,.]"#, .punctuation))
        return RegexSyntax(
            name: "Java",
            fileExtensions: ["java"],
            lineComment: "//",
            blockComment: ("/*", "*/"),
            rules: rules,
            regions: [RegexSyntax.Region(state: 2, terminator: rx(#"\"\"\""#), role: .string)]
        )
    }()

    // MARK: - Kotlin
    //
    // Same shape as Java plus soft keywords (`data`, `suspend`, ...), the
    // `fun name` declaration rule and `$name`/`${expr}` string templates. Text
    // blocks reuse the Java `"""` state.
    static let kotlin: RegexSyntax = {
        var rules: [RegexSyntax.Rule] = []
        rules.append(rule(#"//.*$"#, .comment))
        rules.append(rule(#"/\*"#, .comment, enterState: 1))
        rules.append(rule(#"\"\"\""#, .string, enterState: 2))
        rules.append(rule(#"\"(?:[^\"\\\n]|\\.)*\""#, .string))
        rules.append(rule(#"'(?:[^'\\\n]|\\.)'"#, .string))
        rules.append(rule(#"\b(?:abstract|actual|annotation|as|break|by|catch|class|companion|const|constructor|continue|crossinline|data|delegate|do|dynamic|else|enum|expect|external|false|field|file|final|finally|for|fun|get|if|import|in|infix|init|inline|inner|interface|internal|is|lateinit|noinline|object|open|operator|out|override|package|param|private|property|protected|public|receiver|reified|return|sealed|set|setparam|suspend|tailrec|this|throw|true|try|typealias|typeof|val|var|vararg|when|where|while)\b"#, .keyword))
        rules.append(rule(#"\b(?:true|false|null)\b"#, .constant))
        rules.append(rule(#"\b(?:Any|Array|Boolean|Byte|Char|CharSequence|Collection|Double|Exception|Float|Int|IntArray|Iterable|Lazy|List|Long|Map|MutableList|MutableMap|MutableSet|Nothing|Number|Pair|Result|Sequence|Set|Short|String|StringBuilder|Throwable|Triple|Unit|Regex)\b"#, .storageType))
        rules.append(rule(#"@[A-Za-z_][A-Za-z0-9_.]*"#, .keyword))
        rules.append(rule(#"\b[A-Z][A-Za-z0-9_]*\b"#, .type))
        rules.append(rule(#"\b(?:0[xX][0-9a-fA-F_]+|0[bB][01_]+|\d[\d_]*(?:\.\d[\d_]*)?(?:[eE][+-]?\d+)?)[fFLuU]?\b"#, .number))
        rules.append(rule(#"(?<=\bfun\s)[A-Za-z_][A-Za-z0-9_.]*"#, .function))
        rules.append(rule(#"\b[A-Za-z_][A-Za-z0-9_]*(?=\s*\()"#, .functionCall))
        rules.append(rule(#"\$\{[^}\n]*\}|\$[A-Za-z_][A-Za-z0-9_]*"#, .variable))
        rules.append(rule(#"->|::|\?\.|\?:|!!|&&|\|\||==|!=|<=|>=|\.\.<?|[-+*/%=<>!&|^~?:]"#, .operatorTok))
        rules.append(rule(#"[{}()\[\];,.]"#, .punctuation))
        return RegexSyntax(
            name: "Kotlin",
            fileExtensions: ["kt", "kts"],
            lineComment: "//",
            blockComment: ("/*", "*/"),
            rules: rules,
            regions: [RegexSyntax.Region(state: 2, terminator: rx(#"\"\"\""#), role: .string)]
        )
    }()

    // MARK: - Go
    //
    // Backtick raw strings can span lines, so they push a string state; `:=`,
    // `<-` and the usual operators are separated from punctuation. Builtins are
    // split into types and functions to match Go's own colouring.
    static let go: RegexSyntax = {
        var rules: [RegexSyntax.Rule] = []
        rules.append(rule(#"//.*$"#, .comment))
        rules.append(rule(#"/\*"#, .comment, enterState: 1))
        rules.append(rule(#"`"#, .string, enterState: 2))
        rules.append(rule(#"\"(?:[^\"\\\n]|\\.)*\""#, .string))
        rules.append(rule(#"'(?:[^'\\\n]|\\.)'"#, .string))
        rules.append(rule(#"\b(?:break|case|chan|const|continue|default|defer|else|fallthrough|for|func|go|goto|if|import|interface|map|package|range|return|select|struct|switch|type|var)\b"#, .keyword))
        rules.append(rule(#"\b(?:true|false|nil|iota)\b"#, .constant))
        rules.append(rule(#"\b(?:any|bool|byte|comparable|complex64|complex128|error|float32|float64|int|int8|int16|int32|int64|rune|string|uint|uint8|uint16|uint32|uint64|uintptr)\b"#, .type))
        rules.append(rule(#"\b(?:append|cap|clear|close|complex|copy|delete|imag|len|make|max|min|new|panic|print|println|real|recover)\b"#, .functionCall))
        rules.append(rule(#"\b(?:0[xX][0-9a-fA-F_]+|0[bB][01_]+|0[oO][0-7_]+|\d[\d_]*(?:\.\d[\d_]*)?(?:[eE][+-]?\d+)?i?)\b"#, .number))
        rules.append(rule(#"(?<=\bfunc\s)[A-Za-z_][A-Za-z0-9_]*"#, .function))
        rules.append(rule(#"(?<=\)\s)[A-Za-z_][A-Za-z0-9_]*(?=\s*\()"#, .function))
        rules.append(rule(#"\b[A-Za-z_][A-Za-z0-9_]*(?=\s*\()"#, .functionCall))
        rules.append(rule(#":=|<-|\+\+|--|&&|\|\||==|!=|<=|>=|<<|>>|&^|[+\-*/%&|^<>=!]"#, .operatorTok))
        rules.append(rule(#"[{}()\[\];,.]"#, .punctuation))
        return RegexSyntax(
            name: "Go",
            fileExtensions: ["go"],
            lineComment: "//",
            blockComment: ("/*", "*/"),
            rules: rules,
            regions: [RegexSyntax.Region(state: 2, terminator: rx(#"`"#), role: .string)]
        )
    }()

    // MARK: - Rust
    //
    // Raw strings get one state per terminator length (0, 1 or 2 `#`); the
    // one- and two-hash rules need `##"..."##`/`###"..."###` literals because
    // the regex itself ends in a quote followed by hashes. Lifetimes
    // are matched after char literals so `'a'` stays a string while `'a` is a
    // type; attributes are matched before the `#`-free operator rule.
    static let rust: RegexSyntax = {
        var rules: [RegexSyntax.Rule] = []
        rules.append(rule(#"//.*$"#, .comment))
        rules.append(rule(#"/\*"#, .comment, enterState: 1))
        rules.append(rule(##"\b(?:br|r|b)##""##, .string, enterState: 4))
        rules.append(rule(##"\b(?:br|r|b)#""##, .string, enterState: 3))
        rules.append(rule(##"\b(?:br|r|b)""##, .string, enterState: 2))
        rules.append(rule(#"\"(?:[^\"\\\n]|\\.)*\""#, .string))
        rules.append(rule(#"'(?:[^'\\\n]|\\.)'"#, .string))
        rules.append(rule(#"'[A-Za-z_][A-Za-z0-9_]*"#, .type))
        rules.append(rule(#"#!?\[[^\]\n]*\]"#, .keyword))
        rules.append(rule(#"\b[A-Za-z_][A-Za-z0-9_]*!"#, .function))
        rules.append(rule(#"\b(?:as|async|await|break|const|continue|crate|dyn|else|enum|extern|fn|for|if|impl|in|let|loop|macro_rules|match|mod|move|mut|pub|ref|return|self|Self|static|struct|super|trait|type|union|unsafe|use|where|while|yield|try)\b"#, .keyword))
        rules.append(rule(#"\b(?:true|false|None|Some|Ok|Err)\b"#, .constant))
        rules.append(rule(#"\b(?:u8|u16|u32|u64|u128|usize|i8|i16|i32|i64|i128|isize|f32|f64|bool|char|str|String|Vec|Option|Result|Box|Rc|Arc|RefCell|Cell|HashMap|HashSet|BTreeMap|BTreeSet|Cow|Path|PathBuf|OsStr|OsString|CString|Duration)\b"#, .storageType))
        rules.append(rule(#"\b[A-Z][A-Za-z0-9_]*\b"#, .type))
        rules.append(rule(#"\b(?:0[xX][0-9a-fA-F_]+|0[bB][01_]+|0[oO][0-7_]+|\d[\d_]*(?:\.\d[\d_]*)?(?:[eE][+-]?\d+)?)(?:[iu](?:8|16|32|64|128|size)|f(?:32|64))?\b"#, .number))
        rules.append(rule(#"(?<=\bfn\s)[A-Za-z_][A-Za-z0-9_]*"#, .function))
        rules.append(rule(#"\b[A-Za-z_][A-Za-z0-9_]*(?=\s*\()"#, .functionCall))
        rules.append(rule(#"->|=>|::|&&|\|\||==|!=|<=|>=|<<|>>|\.\.=?|[+\-*/%=<>!&|^~?]"#, .operatorTok))
        rules.append(rule(#"[{}()\[\];,.]"#, .punctuation))
        return RegexSyntax(
            name: "Rust",
            fileExtensions: ["rs"],
            lineComment: "//",
            blockComment: ("/*", "*/"),
            rules: rules,
            regions: [
                RegexSyntax.Region(state: 2, terminator: rx(#"\""#), role: .string),
                RegexSyntax.Region(state: 3, terminator: rx(##"\"#"##), role: .string),
                RegexSyntax.Region(state: 4, terminator: rx(###"\"##"###), role: .string),
            ]
        )
    }()

    // MARK: - Ruby
    //
    // Comments come first so `#` outside strings is a comment; symbols use a
    // negative lookbehind to leave `::` and hash rockets alone; `=begin/=end`
    // is a line-anchored region because it must start at column 0.
    static let ruby: RegexSyntax = {
        var rules: [RegexSyntax.Rule] = []
        rules.append(rule(#"#.*$"#, .comment))
        rules.append(rule(#"^=begin\b.*$"#, .comment, atLineStart: true, enterState: 2))
        rules.append(rule(#"\"(?:[^\"\\\n]|\\.)*\""#, .string))
        rules.append(rule(#"'(?:[^'\\\n]|\\.)*'"#, .string))
        rules.append(rule(#"%[wWiI]\[[^\]\n]*\]"#, .string))
        rules.append(rule(#"\b(?:BEGIN|END|alias|and|begin|break|case|class|def|do|else|elsif|end|ensure|false|for|if|in|module|next|nil|not|or|redo|rescue|retry|return|self|super|then|true|undef|unless|until|when|while|yield|require|require_relative|include|extend|attr_accessor|attr_reader|attr_writer|private|protected|public|raise|lambda|proc|loop|catch|throw|new|freeze)\b"#, .keyword))
        rules.append(rule(#"\b(?:true|false|nil|__FILE__|__LINE__|__dir__|__method__)\b"#, .constant))
        rules.append(rule(#"(?<![\w:]):[A-Za-z_][A-Za-z0-9_]*[?!=]?"#, .constant))
        rules.append(rule(#"@@?[A-Za-z_][A-Za-z0-9_]*"#, .variable))
        rules.append(rule(#"\$[A-Za-z_][A-Za-z0-9_]*|\$\d+"#, .variable))
        rules.append(rule(#"\b[A-Z][A-Za-z0-9_]*\b"#, .constant))
        rules.append(rule(#"\b(?:0[xX][0-9a-fA-F_]+|0[bB][01_]+|\d[\d_]*(?:\.\d[\d_]*)?(?:[eE][+-]?\d+)?)\b"#, .number))
        rules.append(rule(#"(?<=\bdef\s)[A-Za-z_][A-Za-z0-9_]*[?!=]?"#, .function))
        rules.append(rule(#"\b[A-Za-z_][A-Za-z0-9_]*[?!]?(?=\s*\()"#, .functionCall))
        rules.append(rule(#"(?<=\.)[A-Za-z_][A-Za-z0-9_]*[?!]?"#, .attribute))
        rules.append(rule(#"<=>|===|==|!=|>=|<=|&&|\|\||<<|>>|=>|=~|!~|\*\*|[+\-*/%<>=!&|^~]"#, .operatorTok))
        rules.append(rule(#"[{}()\[\];,.]"#, .punctuation))
        return RegexSyntax(
            name: "Ruby",
            fileExtensions: ["rb", "rake", "gemspec", "ru"],
            lineComment: "#",
            blockComment: nil,
            rules: rules,
            regions: [RegexSyntax.Region(state: 2, terminator: rx(#"^=end\b.*$"#), role: .comment)]
        )
    }()

    // MARK: - SQL
    //
    // Every keyword/type/function rule is case-insensitive; the standard `''`
    // escape inside strings and `""` quoted identifiers are kept. Bind
    // parameters (`:name`, `@name`, `$1`) are variables.
    static let sql: RegexSyntax = {
        var rules: [RegexSyntax.Rule] = []
        rules.append(rule(#"--.*$"#, .comment))
        rules.append(rule(#"/\*"#, .comment, enterState: 1))
        rules.append(rule(#"'(?:[^'\n]|'')*'"#, .string))
        rules.append(rule(#"\"(?:[^\"\n]|\"\")*\""#, .string))
        rules.append(rule(#"\b(?:add|all|alter|analyze|and|any|as|asc|begin|between|by|case|check|column|commit|conflict|constraint|copy|create|cross|database|declare|cursor|default|delete|desc|distinct|do|drop|else|end|except|execute|exists|explain|fetch|foreign|from|full|function|generated|grant|group|having|identity|if|ilike|in|index|inner|insert|intersect|into|is|join|key|language|left|like|limit|loop|materialized|nothing|not|null|nulls|offset|on|or|order|outer|owner|primary|procedure|raise|references|returning|revoke|right|rollback|schema|select|sequence|set|table|tablespace|then|top|transaction|trigger|truncate|union|unique|update|using|vacuum|values|view|when|where|while|window|with)\b"#, .keyword, options: .caseInsensitive))
        rules.append(rule(#"\b(?:true|false|null|current_date|current_time|current_timestamp|current_user|localtime|localtimestamp|session_user)\b"#, .constant, options: .caseInsensitive))
        rules.append(rule(#"\b(?:int|integer|bigint|smallint|tinyint|numeric|decimal|real|float|double|precision|char|varchar|nvarchar|nchar|text|blob|bytea|boolean|bool|date|time|datetime|timestamp|timestamptz|interval|serial|bigserial|uuid|json|jsonb|array|money|xml|bit|varbit|inet|cidr|macaddr)\b"#, .storageType, options: .caseInsensitive))
        rules.append(rule(#"\b(?:count|sum|avg|min|max|coalesce|nullif|greatest|least|cast|convert|now|age|date_trunc|date_part|extract|to_char|to_date|to_timestamp|lower|upper|length|char_length|substr|substring|trim|btrim|replace|split_part|concat|concat_ws|round|ceil|floor|abs|power|sqrt|random|array_agg|string_agg|json_agg|jsonb_agg|row_number|rank|dense_rank|ntile|lag|lead|first_value|last_value|generate_series|unnest|regexp_replace|regexp_match|md5|encode|decode)\b(?=\s*\()"#, .functionCall, options: .caseInsensitive))
        rules.append(rule(#"\b(?:0[xX][0-9a-fA-F]+|\d+(?:\.\d+)?(?:[eE][+-]?\d+)?)\b"#, .number))
        rules.append(rule(#"[:@$][A-Za-z_][A-Za-z0-9_]*|\$\d+"#, .variable))
        rules.append(rule(#"<>|!=|<=|>=|\|\||::|[-+*/%=<>]"#, .operatorTok))
        rules.append(rule(#"[(),;.]"#, .punctuation))
        return RegexSyntax(
            name: "SQL",
            fileExtensions: ["sql", "psql", "pgsql", "mysql", "sqlite"],
            lineComment: "--",
            blockComment: ("/*", "*/"),
            rules: rules
        )
    }()

    // MARK: - YAML
    //
    // Keys are matched at line start with a `(?=:)` lookahead, values with a
    // lookbehind on `: ` / `- ` so `https://...` is never read as a key. The
    // trailing-comment rule requires whitespace before `#` to leave URL
    // fragments alone. Block scalar bodies (`|`, `>`) are not indented-parsed
    // here; only the indicator is coloured.
    static let yaml: RegexSyntax = {
        var rules: [RegexSyntax.Rule] = []
        rules.append(rule(#"^[ \t]*#.*$"#, .comment, atLineStart: true))
        rules.append(rule(#"(?<=\s)#.*$"#, .comment))
        rules.append(rule(#"^(?:---|\.\.\.)[ \t]*$"#, .punctuation, atLineStart: true))
        rules.append(rule(#"\"(?:[^\"\\\n]|\\.)*\""#, .string))
        rules.append(rule(#"'(?:[^'\n]|'')*'"#, .string))
        rules.append(rule(#"^[ \t]*(?:\"[^\"\n]*\"|'[^'\n]*'|[A-Za-z0-9_][A-Za-z0-9_.\-]*)[ \t]*(?=[ \t]*:(?:[ \t]|$))"#, .stringKey, atLineStart: true))
        rules.append(rule(#"[&*][A-Za-z0-9_-]+"#, .variable))
        rules.append(rule(#"!{1,2}[A-Za-z0-9_:/-]*"#, .tag))
        rules.append(rule(#"\b(?:true|false|yes|no|on|off|null)\b"#, .constant, options: .caseInsensitive))
        rules.append(rule(#"~(?=[ \t]|$)"#, .constant))
        rules.append(rule(#"^[ \t]*-[ \t]"#, .punctuation, atLineStart: true))
        rules.append(rule(#"-?\b\d+(?:\.\d+)?\b"#, .number))
        rules.append(rule(#"[|>][+-]?[ \t]*$"#, .string))
        rules.append(rule(#"(?<=[:\-][ \t])\S[^#\n]*"#, .string))
        rules.append(rule(#"[:\-,]"#, .punctuation))
        rules.append(rule(#"[\[\]{}]"#, .punctuation))
        return RegexSyntax(
            name: "YAML",
            fileExtensions: ["yaml", "yml"],
            lineComment: "#",
            blockComment: nil,
            rules: rules
        )
    }()

    // MARK: - TOML
    //
    // Tables (`[a.b]`, `[[bin]]`) are types, `key =` is a stringKey, and
    // RFC 3339 dates are matched before plain numbers so `2024-01-02` does not
    // become the integer 2024. Triple-quoted strings are multi-line states.
    static let toml: RegexSyntax = {
        var rules: [RegexSyntax.Rule] = []
        rules.append(rule(#"#.*$"#, .comment))
        rules.append(rule(#"^[ \t]*\[\[?[^\]\n]+\]\]?"#, .type, atLineStart: true))
        rules.append(rule(#"^[ \t]*(?:\"[^\"\n]*\"|'[^'\n]*'|[A-Za-z0-9_.-]+)(?=[ \t]*=)"#, .stringKey, atLineStart: true))
        rules.append(rule(#"\"\"\""#, .string, enterState: 2))
        rules.append(rule(#"'''"#, .string, enterState: 3))
        rules.append(rule(#"\"(?:[^\"\\\n]|\\.)*\""#, .string))
        rules.append(rule(#"'[^'\n]*'"#, .string))
        rules.append(rule(#"\b(?:true|false)\b"#, .constant))
        rules.append(rule(#"\b\d{4}-\d{2}-\d{2}(?:[T ]\d{2}:\d{2}:\d{2}(?:\.\d+)?(?:Z|[+-]\d{2}:\d{2})?)?\b|\b\d{2}:\d{2}:\d{2}(?:\.\d+)?\b"#, .number))
        rules.append(rule(#"\b(?:0[xX][0-9a-fA-F_]+|0[oO][0-7_]+|0[bB][01_]+|[+-]?\d[\d_]*(?:\.\d[\d_]*)?(?:[eE][+-]?\d+)?)\b"#, .number))
        rules.append(rule(#"="#, .operatorTok))
        rules.append(rule(#"[\[\]{},.]"#, .punctuation))
        return RegexSyntax(
            name: "TOML",
            fileExtensions: ["toml"],
            lineComment: "#",
            blockComment: nil,
            rules: rules,
            regions: [
                RegexSyntax.Region(state: 2, terminator: rx(#"\"\"\""#), role: .string),
                RegexSyntax.Region(state: 3, terminator: rx(#"'''"#), role: .string),
            ]
        )
    }()

    // MARK: - INI
    //
    // Both `;` and `#` start comments (line-leading or after whitespace),
    // `[section]` headers are types and `key =` / `key:` are stringKeys.
    static let ini: RegexSyntax = {
        var rules: [RegexSyntax.Rule] = []
        rules.append(rule(#"^[ \t]*[;#].*$"#, .comment, atLineStart: true))
        rules.append(rule(#"(?<=\s)[;#].*$"#, .comment))
        rules.append(rule(#"^[ \t]*\[[^\]\n]+\]"#, .type, atLineStart: true))
        rules.append(rule(#"^[ \t]*[A-Za-z0-9_.-]+(?=[ \t]*=)"#, .stringKey, atLineStart: true))
        rules.append(rule(#"^[ \t]*[A-Za-z0-9_.-]+(?=[ \t]*:(?:[ \t]|$))"#, .stringKey, atLineStart: true))
        rules.append(rule(#"\"(?:[^\"\\\n]|\\.)*\""#, .string))
        rules.append(rule(#"'[^'\n]*'"#, .string))
        rules.append(rule(#"\b(?:true|false|yes|no|on|off|null|none)\b"#, .constant, options: .caseInsensitive))
        rules.append(rule(#"%[A-Za-z_][A-Za-z0-9_]*%"#, .variable))
        rules.append(rule(#"\b(?:0[xX][0-9a-fA-F]+|[+-]?\d+(?:\.\d+)?)\b"#, .number))
        rules.append(rule(#"="#, .operatorTok))
        rules.append(rule(#"[\[\]{}]"#, .punctuation))
        return RegexSyntax(
            name: "INI",
            fileExtensions: ["ini", "cfg", "conf", "properties", "desktop", "editorconfig"],
            lineComment: ";",
            blockComment: nil,
            rules: rules
        )
    }()

    // MARK: - Diff
    //
    // All rules are anchored at line start; `+++`/`---` file headers are tested
    // before plain `+`/`-` lines, which in turn exclude the header prefixes so
    // `+++ b/x` is not reported as an added line. The normal-diff `<`/`>` forms
    // and the `\ No newline` marker are covered for completeness.
    static let diff: RegexSyntax = {
        var rules: [RegexSyntax.Rule] = []
        rules.append(rule(#"^(?:\+\+\+|---)[ \t].*$"#, .diffChanged, atLineStart: true))
        rules.append(rule(#"^@@.*$"#, .diffChanged, atLineStart: true))
        rules.append(rule(#"^diff --git.*$"#, .diffChanged, atLineStart: true))
        rules.append(rule(#"^(?:diff --cc|diff --combined|index |old mode|new mode|deleted file mode|new file mode|similarity index|dissimilarity index|rename from|rename to|copy from|copy to|Binary files|Index:).*$"#, .diffChanged, atLineStart: true))
        rules.append(rule(#"^commit [0-9a-f]{7,40}.*$"#, .diffChanged, atLineStart: true))
        rules.append(rule(#"^(?:Author|Date):.*$"#, .comment, atLineStart: true))
        rules.append(rule(#"^\d+(?:,\d+)?[acd]\d+(?:,\d+)?$"#, .punctuation, atLineStart: true))
        rules.append(rule(#"^\+.*$"#, .diffAdded, atLineStart: true))
        rules.append(rule(#"^-.*$"#, .diffDeleted, atLineStart: true))
        rules.append(rule(#"^<.*$"#, .diffDeleted, atLineStart: true))
        rules.append(rule(#"^>.*$"#, .diffAdded, atLineStart: true))
        rules.append(rule(#"^!.*$"#, .diffChanged, atLineStart: true))
        rules.append(rule(#"^\\ No newline at end of file.*$"#, .comment, atLineStart: true))
        return RegexSyntax(
            name: "Diff",
            fileExtensions: ["diff", "patch"],
            lineComment: nil,
            blockComment: nil,
            rules: rules
        )
    }()

    // MARK: - Lua
    //
    // `--[[ ... ]]` (and `--[==[ ... ]==]`) is a comment region entered before
    // the generic `--` rule so the longer opener wins; long strings share the
    // same `[=*[` shape. Stdlib functions are functionCall, module tables are
    // types.
    static let lua: RegexSyntax = {
        var rules: [RegexSyntax.Rule] = []
        rules.append(rule(#"--\[=*\["#, .comment, enterState: 2))
        rules.append(rule(#"--.*$"#, .comment))
        rules.append(rule(#"\[=*\["#, .string, enterState: 3))
        rules.append(rule(#"\"(?:[^\"\\\n]|\\.)*\""#, .string))
        rules.append(rule(#"'(?:[^'\\\n]|\\.)*'"#, .string))
        rules.append(rule(#"\b(?:and|break|do|else|elseif|end|for|function|goto|if|in|local|not|or|repeat|return|then|until|while)\b"#, .keyword))
        rules.append(rule(#"\b(?:true|false|nil|_G|_ENV|self)\b"#, .constant))
        rules.append(rule(#"\b(?:assert|collectgarbage|dofile|error|getmetatable|ipairs|load|loadstring|next|pairs|pcall|print|rawequal|rawget|rawlen|rawset|require|select|setmetatable|tonumber|tostring|type|unpack|xpcall)\b"#, .functionCall))
        rules.append(rule(#"\b(?:coroutine|debug|io|math|os|package|string|table|utf8)\b"#, .type))
        rules.append(rule(#"\b(?:0[xX][0-9a-fA-F]+|\d+(?:\.\d*)?(?:[eE][+-]?\d+)?)\b"#, .number))
        rules.append(rule(#"(?<=\bfunction\s)[A-Za-z_][A-Za-z0-9_.:]*"#, .function))
        rules.append(rule(#"\b[A-Za-z_][A-Za-z0-9_]*(?=\s*\()"#, .functionCall))
        rules.append(rule(#"(?<=[.:])[A-Za-z_][A-Za-z0-9_]*"#, .attribute))
        rules.append(rule(#"\.\.\.|\.\.|//|<<|>>|<=|>=|==|~=|[+\-*/%^#<>=]"#, .operatorTok))
        rules.append(rule(#"[{}()\[\];,.]"#, .punctuation))
        return RegexSyntax(
            name: "Lua",
            fileExtensions: ["lua"],
            lineComment: "--",
            blockComment: nil,
            rules: rules,
            regions: [
                RegexSyntax.Region(state: 2, terminator: rx(#"\]=*\]"#), role: .comment),
                RegexSyntax.Region(state: 3, terminator: rx(#"\]=*\]"#), role: .string),
            ]
        )
    }()

    // MARK: - Makefile
    //
    // Targets are matched with a `(?=:(?![:=]))` lookahead so `:=`/`::=`
    // assignments are not mistaken for rules; functions are recognised by the
    // `(` that precedes them inside `$(...)`, which keeps `ifeq` directives
    // from being coloured as calls.
    static let makefile: RegexSyntax = {
        var rules: [RegexSyntax.Rule] = []
        rules.append(rule(#"#.*$"#, .comment))
        rules.append(rule(#"^[ \t]*(?:ifeq|ifneq|ifdef|ifndef|else|endif|include|-include|sinclude|export|unexport|override|define|endef|undefine|vpath)\b"#, .keyword, atLineStart: true))
        rules.append(rule(#"^[A-Za-z0-9_./%$(){}][^:=\n]*?(?=\s*:(?![=:]))"#, .keyword, atLineStart: true))
        rules.append(rule(#"\$\([A-Za-z_][A-Za-z0-9_]*(?::[^)\n]*)?\)|\$\{[A-Za-z_][A-Za-z0-9_]*\}"#, .variable))
        rules.append(rule(#"\$[@<^?*%+]|\$\d"#, .variable))
        rules.append(rule(#"(?<=[({\[])(?:abspath|addprefix|addsuffix|and|basename|call|dir|error|eval|file|filter|filter-out|findstring|firstword|flavor|foreach|if|info|join|lastword|notdir|or|origin|patsubst|realpath|shell|sort|strip|subst|suffix|value|warning|wildcard|word|wordlist|words)\b"#, .functionCall))
        rules.append(rule(#"\b(?:ar|brew|cc|clang|clang\+\+|cp|curl|echo|find|gcc|g\+\+|git|grep|install|ld|ln|make|mkdir|mv|pkg-config|python3?|rm|sed|tar|touch|xargs)\b"#, .functionCall))
        rules.append(rule(#":=|\+=|\?=|::=|!=|="#, .operatorTok))
        rules.append(rule(#"\\$"#, .operatorTok))
        rules.append(rule(#"-{1,2}[A-Za-z][A-Za-z0-9-]*"#, .attribute))
        rules.append(rule(#"\b\d+(?:\.\d+)?\b"#, .number))
        rules.append(rule(#"[(){}]"#, .punctuation))
        return RegexSyntax(
            name: "Makefile",
            fileExtensions: ["mk", "mak", "make"],
            lineComment: "#",
            blockComment: nil,
            rules: rules
        )
    }()

    // MARK: - Dockerfile
    //
    // Instructions are case-insensitive and line-anchored. `FROM`'s image is
    // coloured as a string by a lookbehind (flags are skipped via `(?!--)`) with
    // an `AS`-anchored fallback for `FROM --flag image AS stage`; `KEY=value`
    // pairs get a stringKey only for the name, and shell words are left plain so
    // COPY paths such as `go.mod` are not mistaken for commands.
    static let dockerfile: RegexSyntax = {
        var rules: [RegexSyntax.Rule] = []
        rules.append(rule(#"^[ \t]*#.*$"#, .comment, atLineStart: true))
        rules.append(rule(#"^[ \t]*(?:FROM|RUN|CMD|LABEL|MAINTAINER|EXPOSE|ENV|ADD|COPY|ENTRYPOINT|VOLUME|USER|WORKDIR|ARG|ONBUILD|STOPSIGNAL|HEALTHCHECK|SHELL)\b"#, .keyword, atLineStart: true, options: .caseInsensitive))
        rules.append(rule(#"(?<=\bFROM[ \t])(?!--)[^ \t\n]+"#, .string, options: .caseInsensitive))
        rules.append(rule(#"(?<=\s)(?!--)[^ \t\n]+(?=[ \t]+AS\b)"#, .string, options: .caseInsensitive))
        rules.append(rule(#"\$(?:\{[A-Za-z_][A-Za-z0-9_]*(?::-[^}]*)?\}|[A-Za-z_][A-Za-z0-9_]*)"#, .variable))
        rules.append(rule(#"--[a-z][a-z0-9-]*"#, .attribute, options: .caseInsensitive))
        rules.append(rule(#"\b[A-Z_][A-Z0-9_]{1,}(?==)"#, .stringKey))
        rules.append(rule(#"\"(?:[^\"\\\n]|\\.)*\""#, .string))
        rules.append(rule(#"'(?:[^'\\\n]|\\.)*'"#, .string))
        rules.append(rule(#"(?<=\s)AS(?=\s)"#, .keyword, options: .caseInsensitive))
        rules.append(rule(#"\\$"#, .operatorTok))
        rules.append(rule(#"&&|\|\||[|&;]"#, .operatorTok))
        rules.append(rule(#"\b(?:true|false|yes|no)\b"#, .constant, options: .caseInsensitive))
        rules.append(rule(#"(?<![:@\w.])\b\d+(?:\.\d+)*\b"#, .number))
        rules.append(rule(#"[\[\]{}()]"#, .punctuation))
        return RegexSyntax(
            name: "Dockerfile",
            fileExtensions: ["dockerfile"],
            lineComment: "#",
            blockComment: nil,
            rules: rules
        )
    }()
}
