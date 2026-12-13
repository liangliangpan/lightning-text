import Foundation

private func rx(_ pattern: String, _ options: NSRegularExpression.Options = []) -> NSRegularExpression {
    (try? NSRegularExpression(pattern: pattern, options: options)) ?? (try! NSRegularExpression(pattern: "(?!)"))
}

private func rule(_ pattern: String, _ role: TokenRole, atLineStart: Bool = false,
                  enterState: Int32 = 0, options: NSRegularExpression.Options = []) -> RegexSyntax.Rule {
    RegexSyntax.Rule(regex: rx(pattern, options), role: role, atLineStart: atLineStart, enterState: enterState)
}

/// Regex-based highlighting for markup, stylesheet and templating languages.
///
/// These definitions deliberately avoid `^` anchors: the tokenizer scopes each
/// regular expression to the remaining part of the current line, so rules can
/// only rely on relative ordering and bounded look-behind. Multi-line
/// constructs (HTML/XML comments, CDATA, CSS comments) use the state machine
/// instead of trying to match newlines.
///
/// ERB/Twig are intentionally omitted: without a way to gate rules to a
/// `{{ ... }}` / `<% ... %>` region they would colour the surrounding markup
/// with the embedded language's grammar, which looks worse than leaving the
/// template itself highlighted as HTML/PHP.
enum WebSyntaxes {
    static var all: [SyntaxDefinition] { [html, xml, css, scss, php] }

    // MARK: - HTML

    static let html: RegexSyntax = {
        var rules: [RegexSyntax.Rule] = []

        // Comments and CDATA are multi-line, so the opener pushes a state and
        // the engine colours everything up to the terminator. DOCTYPE and
        // processing instructions fit on one line and can be matched directly.
        rules.append(rule(#"<!--"#, .comment, enterState: 1))
        rules.append(rule(#"<!\[CDATA\["#, .comment, enterState: 2, options: [.caseInsensitive]))
        rules.append(rule(#"<!DOCTYPE[^>\n]*>"#, .comment, options: [.caseInsensitive]))
        rules.append(rule(#"<\?[A-Za-z][A-Za-z0-9_:.-]*"#, .tag, options: [.caseInsensitive]))
        rules.append(rule(#"\?>"#, .tag))

        // Tag names include the opening angle bracket (but not the closing
        // one), matching how Sublime paints `<div` and `</div` as markup tags.
        rules.append(rule(#"</?[A-Za-z][A-Za-z0-9:._-]*"#, .tag, options: [.caseInsensitive]))
        rules.append(rule(#"[A-Za-z_:][A-Za-z0-9_.:-]*(?=\s*=)"#, .attribute, options: [.caseInsensitive]))

        // Attribute values are only quoted text that directly follows `=`.
        // The bounded look-behind keeps prose apostrophes out of `.string`.
        rules.append(rule(#"(?<==\s{0,8})"[^"\n]*""#, .string))
        rules.append(rule(#"(?<==\s{0,8})'[^'\n]*'"#, .string))
        // Unquoted values need an attribute-like name before `=`, otherwise
        // prose such as "2 + 2 = 4" would turn the trailing number into a string.
        rules.append(rule(#"(?<=[A-Za-z_:-]\s{0,2}=\s{0,8})[^\s"'<>`]+"#, .string))

        rules.append(rule(#"&(?:[A-Za-z][A-Za-z0-9]{1,31}|#[0-9]{1,7}|#[xX][0-9A-Fa-f]{1,6});"#, .constant))
        rules.append(rule(#"/?>"#, .punctuation))
        rules.append(rule(#"<"#, .punctuation))
        rules.append(rule(#"="#, .operatorTok))

        return RegexSyntax(
            name: "HTML",
            fileExtensions: ["html", "htm", "xhtml", "shtml"],
            lineComment: nil,
            blockComment: ("<!--", "-->"),
            rules: rules,
            regions: [RegexSyntax.Region(state: 2, terminator: rx(#"\]\]>"#), role: .comment)]
        )
    }()

    // MARK: - XML

    static let xml: RegexSyntax = {
        var rules: [RegexSyntax.Rule] = []

        // Same shape as HTML, but case-sensitive, with a prolog/PI target that
        // is painted as a tag and namespace-friendly names (`ns:tag`).
        rules.append(rule(#"<!--"#, .comment, enterState: 1))
        rules.append(rule(#"<!\[CDATA\["#, .comment, enterState: 2))
        rules.append(rule(#"<!DOCTYPE[^>\n]*>"#, .comment))
        rules.append(rule(#"<\?[A-Za-z_][A-Za-z0-9_:.-]*"#, .tag))
        rules.append(rule(#"\?>"#, .tag))
        rules.append(rule(#"</?[A-Za-z_][A-Za-z0-9_:.-]*"#, .tag))
        rules.append(rule(#"[A-Za-z_:][A-Za-z0-9_.:-]*(?=\s*=)"#, .attribute))
        rules.append(rule(#"(?<==\s{0,8})"[^"\n]*""#, .string))
        rules.append(rule(#"(?<==\s{0,8})'[^'\n]*'"#, .string))
        rules.append(rule(#"&(?:[A-Za-z_:][A-Za-z0-9_.:-]*|#[0-9]+|#[xX][0-9A-Fa-f]+);"#, .constant))
        rules.append(rule(#"/?>"#, .punctuation))
        rules.append(rule(#"<"#, .punctuation))
        rules.append(rule(#"="#, .operatorTok))

        return RegexSyntax(
            name: "XML",
            fileExtensions: ["xml", "xsd", "xsl", "xslt", "svg", "plist", "rss", "atom",
                             "gpx", "kml", "wsdl", "xib", "storyboard", "iml"],
            lineComment: nil,
            blockComment: ("<!--", "-->"),
            rules: rules,
            regions: [RegexSyntax.Region(state: 2, terminator: rx(#"\]\]>"#), role: .comment)]
        )
    }()

    // MARK: - CSS

    static let css: RegexSyntax = {
        var rules: [RegexSyntax.Rule] = []

        // Comments and quoted strings win over everything that follows because
        // the engine prefers the earliest match, not the first rule in the file.
        rules.append(rule(#"/\*"#, .comment, enterState: 1))
        rules.append(rule(#"@(?:-[a-z]+-)?(?:charset|container|counter-style|font-face|font-feature-values|font-palette-values|import|keyframes|layer|media|namespace|page|position-try|property|scope|starting-style|supports|view-transition)(?![A-Za-z0-9_-])"#, .keyword, options: [.caseInsensitive]))
        rules.append(rule(#"!\s*important\b"#, .keyword, options: [.caseInsensitive]))

        // `url(...)` is painted as one string so dots and slashes inside the
        // URL are not mistaken for class selectors or comments.
        rules.append(rule(#"(?<![\w-])url\((?:[^)"\n]|\\.)*\)"#, .string, options: [.caseInsensitive]))
        rules.append(rule(#""(?:[^"\\\n]|\\.)*""#, .string))
        rules.append(rule(#"'(?:[^'\\\n]|\\.)*'"#, .string))

        // Hex colours are painted as strings. The id rule below specifically
        // skips hex-shaped names so `#fff` is a colour rather than a selector.
        // A hex-shaped id at the start of a selector line is still a selector;
        // the ambiguity cannot be resolved perfectly without declaration context.
        rules.append(rule(#"#[0-9a-fA-F]{3,8}(?=[^{}\n]*\{)"#, .type, atLineStart: true))
        rules.append(rule(#"#[0-9a-fA-F]{3,8}(?![0-9a-fA-F])"#, .string))

        // Only known property names are painted `.attribute`; this avoids
        // confusing element selectors (`a:hover`) and property values with
        // declaration names. Vendor prefixes and custom properties are covered.
        rules.append(rule(#"(?<![\w-])(?:-[a-z]+-)?(?:align-content|align-items|align-self|all|animation|animation-delay|animation-direction|animation-duration|animation-fill-mode|animation-iteration-count|animation-name|animation-play-state|animation-timing-function|appearance|aspect-ratio|backdrop-filter|backface-visibility|background|background-attachment|background-blend-mode|background-clip|background-color|background-image|background-origin|background-position|background-repeat|background-size|block-size|border|border-block|border-block-color|border-block-end|border-block-start|border-block-style|border-block-width|border-bottom|border-bottom-color|border-bottom-left-radius|border-bottom-right-radius|border-bottom-style|border-bottom-width|border-collapse|border-color|border-end-end-radius|border-end-start-radius|border-image|border-image-outset|border-image-repeat|border-image-slice|border-image-source|border-image-width|border-inline|border-inline-end|border-inline-start|border-left|border-left-color|border-left-style|border-left-width|border-radius|border-right|border-right-color|border-right-style|border-right-width|border-spacing|border-start-end-radius|border-start-start-radius|border-style|border-top|border-top-color|border-top-left-radius|border-top-right-radius|border-top-style|border-top-width|border-width|bottom|box-decoration-break|box-shadow|box-sizing|break-after|break-before|break-inside|caption-side|caret-color|clear|clip|clip-path|color|color-scheme|column-count|column-fill|column-gap|column-rule|column-rule-color|column-rule-style|column-rule-width|column-span|column-width|columns|contain|content|content-visibility|counter-increment|counter-reset|cursor|direction|display|empty-cells|filter|flex|flex-basis|flex-direction|flex-flow|flex-grow|flex-shrink|flex-wrap|float|font|font-display|font-family|font-feature-settings|font-kerning|font-optical-sizing|font-size|font-smoothing|font-stretch|font-style|font-variant|font-variation-settings|font-weight|gap|grid|grid-area|grid-auto-columns|grid-auto-flow|grid-auto-rows|grid-column|grid-column-end|grid-column-gap|grid-column-start|grid-gap|grid-row|grid-row-end|grid-row-gap|grid-row-start|grid-template|grid-template-areas|grid-template-columns|grid-template-rows|height|hyphens|image-rendering|inline-size|inset|inset-block|inset-block-end|inset-block-start|inset-inline|inset-inline-end|inset-inline-start|isolation|justify-content|justify-items|justify-self|left|letter-spacing|line-break|line-height|list-style|list-style-image|list-style-position|list-style-type|margin|margin-block|margin-block-end|margin-block-start|margin-bottom|margin-inline|margin-inline-end|margin-inline-start|margin-left|margin-right|margin-top|mask|mask-image|mask-position|mask-repeat|mask-size|max-block-size|max-height|max-inline-size|max-width|min-block-size|min-height|min-inline-size|min-width|mix-blend-mode|object-fit|object-position|offset|opacity|order|orphans|osx-font-smoothing|outline|outline-color|outline-offset|outline-style|outline-width|overflow|overflow-anchor|overflow-wrap|overflow-x|overflow-y|overscroll-behavior|padding|padding-block|padding-block-end|padding-block-start|padding-bottom|padding-inline|padding-inline-end|padding-inline-start|padding-left|padding-right|padding-top|page-break-after|page-break-before|page-break-inside|paint-order|perspective|perspective-origin|place-content|place-items|place-self|pointer-events|position|quotes|resize|right|rotate|row-gap|scale|scroll-behavior|scroll-margin|scroll-padding|scroll-snap-align|scroll-snap-type|shape-rendering|tab-size|table-layout|text-align|text-align-last|text-decoration|text-decoration-color|text-decoration-line|text-decoration-style|text-decoration-thickness|text-emphasis|text-indent|text-justify|text-orientation|text-overflow|text-rendering|text-shadow|text-transform|text-underline-offset|text-wrap|top|touch-action|transform|transform-box|transform-origin|transform-style|transition|transition-delay|transition-duration|transition-property|transition-timing-function|translate|unicode-bidi|user-select|vertical-align|visibility|white-space|widows|width|will-change|word-break|word-spacing|word-wrap|writing-mode|z-index|zoom|fill|fill-opacity|fill-rule|stroke|stroke-dasharray|stroke-dashoffset|stroke-linecap|stroke-linejoin|stroke-opacity|stroke-width)(?=\s*:)"#, .attribute, options: [.caseInsensitive]))
        rules.append(rule(#"(?<![\w-])--[A-Za-z_][A-Za-z0-9_-]*"#, .variable))

        // Numbers may carry a unit; the look-behind keeps digits in `h1` or
        // `.col-12` from being repainted.
        rules.append(rule(#"(?<![\w-])-?(?:(?:\d+\.\d+)|(?:\.\d+)|\d+)(?:[eE][+-]?\d+)?(?:%|[a-zA-Z]+)?"#, .number))
        rules.append(rule(#"[A-Za-z_-][A-Za-z0-9_-]*(?=\()"#, .functionCall))
        rules.append(rule(#"::?[A-Za-z][A-Za-z0-9-]*"#, .functionCall))
        rules.append(rule(#"\.[A-Za-z_-][A-Za-z0-9_-]*"#, .type))
        rules.append(rule(#"#(?![0-9a-fA-F]{3,8}\b)[A-Za-z_-][A-Za-z0-9_-]*"#, .type))
        rules.append(rule(#"(?<=\[)[A-Za-z_-][A-Za-z0-9_:-]*(?=\s*(?:[~|^$*]?=|\]))"#, .attribute))
        rules.append(rule(#"(?<=\()[-A-Za-z][A-Za-z0-9-]*(?=\s*:)"#, .attribute))
        rules.append(rule(#"\b(?:and|or|not|only|screen|print|speech|all)\b"#, .keyword, options: [.caseInsensitive]))

        // An element selector is a lowercase name that precedes a `{` on the
        // same line. Requiring the block opener (rather than matching any bare
        // word) keeps declaration values such as `Arial, sans-serif` plain.
        rules.append(rule(#"(?<![=\w.#-])[a-z][a-z0-9-]*(?=[^;{}\n]*\{)"#, .tag))
        rules.append(rule(#"[{}()\[\];,>+~]"#, .punctuation))

        return RegexSyntax(
            name: "CSS",
            fileExtensions: ["css"],
            lineComment: nil,
            blockComment: ("/*", "*/"),
            rules: rules
        )
    }()

    // MARK: - SCSS / LESS

    static let scss: RegexSyntax = {
        var rules: [RegexSyntax.Rule] = []

        // The stylesheet rules are repeated rather than shared: the added
        // `//` comment rule has to run first, and selectors/properties differ
        // enough from plain CSS that keeping the order explicit is clearer.
        rules.append(rule(#"//[^\n]*"#, .comment))
        rules.append(rule(#"/\*"#, .comment, enterState: 1))

        // Preprocessor at-rules are keywords; an unknown `@name` is a LESS
        // variable, so the keyword list must match whole names only.
        rules.append(rule(#"@(?:-[a-z]+-)?(?:apply|at-root|charset|config|container|content|debug|each|else|error|extend|font-face|font-feature-values|font-palette-values|for|forward|function|if|import|include|keyframes|layer|media|mixin|namespace|page|plugin|property|return|scope|starting-style|supports|tailwind|use|view-transition|warn|while)(?![A-Za-z0-9_-])"#, .keyword, options: [.caseInsensitive]))
        rules.append(rule(#"!\s*important\b"#, .keyword, options: [.caseInsensitive]))

        rules.append(rule(#"(?<![\w-])url\((?:[^)"\n]|\\.)*\)"#, .string, options: [.caseInsensitive]))
        rules.append(rule(#""(?:[^"\\\n]|\\.)*""#, .string))
        rules.append(rule(#"'(?:[^'\\\n]|\\.)*'"#, .string))

        // Sass interpolation (`#{...}`) and `$name` variables. The LESS
        // `@name` rule follows the at-rule rule so `@media` stays a keyword.
        rules.append(rule(#"#\{[^}\n]*\}"#, .variable))
        rules.append(rule(#"\$[A-Za-z_-][A-Za-z0-9_-]*"#, .variable))
        rules.append(rule(#"@[A-Za-z_-][A-Za-z0-9_-]*"#, .variable))
        rules.append(rule(#"%[A-Za-z_-][A-Za-z0-9_-]*"#, .type))
        rules.append(rule(#"&"#, .variable))
        // Sass loop/`@for` syntax words; `to` is left out because it is a
        // common gradient value.
        rules.append(rule(#"\b(?:in|through|from)\b"#, .keyword))

        rules.append(rule(#"#[0-9a-fA-F]{3,8}(?=[^{}\n]*\{)"#, .type, atLineStart: true))
        rules.append(rule(#"#[0-9a-fA-F]{3,8}(?![0-9a-fA-F])"#, .string))
        rules.append(rule(#"(?<![\w-])(?:-[a-z]+-)?(?:align-content|align-items|align-self|all|animation|animation-delay|animation-direction|animation-duration|animation-fill-mode|animation-iteration-count|animation-name|animation-play-state|animation-timing-function|appearance|aspect-ratio|backdrop-filter|backface-visibility|background|background-attachment|background-blend-mode|background-clip|background-color|background-image|background-origin|background-position|background-repeat|background-size|block-size|border|border-block|border-block-color|border-block-end|border-block-start|border-block-style|border-block-width|border-bottom|border-bottom-color|border-bottom-left-radius|border-bottom-right-radius|border-bottom-style|border-bottom-width|border-collapse|border-color|border-end-end-radius|border-end-start-radius|border-image|border-image-outset|border-image-repeat|border-image-slice|border-image-source|border-image-width|border-inline|border-inline-end|border-inline-start|border-left|border-left-color|border-left-style|border-left-width|border-radius|border-right|border-right-color|border-right-style|border-right-width|border-spacing|border-start-end-radius|border-start-start-radius|border-style|border-top|border-top-color|border-top-left-radius|border-top-right-radius|border-top-style|border-top-width|border-width|bottom|box-decoration-break|box-shadow|box-sizing|break-after|break-before|break-inside|caption-side|caret-color|clear|clip|clip-path|color|color-scheme|column-count|column-fill|column-gap|column-rule|column-rule-color|column-rule-style|column-rule-width|column-span|column-width|columns|contain|content|content-visibility|counter-increment|counter-reset|cursor|direction|display|empty-cells|filter|flex|flex-basis|flex-direction|flex-flow|flex-grow|flex-shrink|flex-wrap|float|font|font-display|font-family|font-feature-settings|font-kerning|font-optical-sizing|font-size|font-smoothing|font-stretch|font-style|font-variant|font-variation-settings|font-weight|gap|grid|grid-area|grid-auto-columns|grid-auto-flow|grid-auto-rows|grid-column|grid-column-end|grid-column-gap|grid-column-start|grid-gap|grid-row|grid-row-end|grid-row-gap|grid-row-start|grid-template|grid-template-areas|grid-template-columns|grid-template-rows|height|hyphens|image-rendering|inline-size|inset|inset-block|inset-block-end|inset-block-start|inset-inline|inset-inline-end|inset-inline-start|isolation|justify-content|justify-items|justify-self|left|letter-spacing|line-break|line-height|list-style|list-style-image|list-style-position|list-style-type|margin|margin-block|margin-block-end|margin-block-start|margin-bottom|margin-inline|margin-inline-end|margin-inline-start|margin-left|margin-right|margin-top|mask|mask-image|mask-position|mask-repeat|mask-size|max-block-size|max-height|max-inline-size|max-width|min-block-size|min-height|min-inline-size|min-width|mix-blend-mode|object-fit|object-position|offset|opacity|order|orphans|osx-font-smoothing|outline|outline-color|outline-offset|outline-style|outline-width|overflow|overflow-anchor|overflow-wrap|overflow-x|overflow-y|overscroll-behavior|padding|padding-block|padding-block-end|padding-block-start|padding-bottom|padding-inline|padding-inline-end|padding-inline-start|padding-left|padding-right|padding-top|page-break-after|page-break-before|page-break-inside|paint-order|perspective|perspective-origin|place-content|place-items|place-self|pointer-events|position|quotes|resize|right|rotate|row-gap|scale|scroll-behavior|scroll-margin|scroll-padding|scroll-snap-align|scroll-snap-type|shape-rendering|tab-size|table-layout|text-align|text-align-last|text-decoration|text-decoration-color|text-decoration-line|text-decoration-style|text-decoration-thickness|text-emphasis|text-indent|text-justify|text-orientation|text-overflow|text-rendering|text-shadow|text-transform|text-underline-offset|text-wrap|top|touch-action|transform|transform-box|transform-origin|transform-style|transition|transition-delay|transition-duration|transition-property|transition-timing-function|translate|unicode-bidi|user-select|vertical-align|visibility|white-space|widows|width|will-change|word-break|word-spacing|word-wrap|writing-mode|z-index|zoom|fill|fill-opacity|fill-rule|stroke|stroke-dasharray|stroke-dashoffset|stroke-linecap|stroke-linejoin|stroke-opacity|stroke-width)(?=\s*:)"#, .attribute, options: [.caseInsensitive]))
        rules.append(rule(#"(?<![\w-])--[A-Za-z_][A-Za-z0-9_-]*"#, .variable))

        rules.append(rule(#"(?<![\w-])-?(?:(?:\d+\.\d+)|(?:\.\d+)|\d+)(?:[eE][+-]?\d+)?(?:%|[a-zA-Z]+)?"#, .number))
        rules.append(rule(#"[A-Za-z_-][A-Za-z0-9_-]*(?=\()"#, .functionCall))
        rules.append(rule(#"::?[A-Za-z][A-Za-z0-9-]*"#, .functionCall))
        rules.append(rule(#"\.[A-Za-z_-][A-Za-z0-9_-]*|\.(?=#\{)"#, .type))
        rules.append(rule(#"#(?![0-9a-fA-F]{3,8}\b)[A-Za-z_-][A-Za-z0-9_-]*"#, .type))
        rules.append(rule(#"(?<=\[)[A-Za-z_-][A-Za-z0-9_:-]*(?=\s*(?:[~|^$*]?=|\]))"#, .attribute))
        rules.append(rule(#"(?<=\()[-A-Za-z][A-Za-z0-9-]*(?=\s*:)"#, .attribute))
        rules.append(rule(#"\b(?:and|or|not|only|screen|print|speech|all)\b"#, .keyword, options: [.caseInsensitive]))
        rules.append(rule(#"(?<![=\w.%#-])[a-z][a-z0-9-]*(?=[^;{}\n]*\{)"#, .tag))
        rules.append(rule(#"[{}()\[\];,>+~]"#, .punctuation))

        return RegexSyntax(
            name: "SCSS",
            fileExtensions: ["scss", "sass", "less"],
            lineComment: "//",
            blockComment: ("/*", "*/"),
            rules: rules
        )
    }()

    // MARK: - PHP

    static let php: RegexSyntax = {
        var rules: [RegexSyntax.Rule] = []

        // HTML comments may appear around embedded PHP; the `/* */` block
        // comment uses the automatic state 1, HTML comments use state 2.
        rules.append(rule(#"<!--"#, .comment, enterState: 2))
        rules.append(rule(#"/\*"#, .comment, enterState: 1))
        rules.append(rule(#"//[^\n]*"#, .comment))

        // PHP 8 attributes start with `#[`; they must beat the `#` comment
        // rule. A hex-looking `#fff` is treated as a CSS colour, which keeps
        // inline `<style>` blocks readable at the cost of one odd comment.
        rules.append(rule(#"#\["#, .punctuation))
        rules.append(rule(#"#(?:[0-9A-Fa-f]{3,8})(?![0-9A-Fa-f])"#, .string))
        rules.append(rule(#"#[^\n]*"#, .comment))

        // PHP delimiters and the HTML that surrounds them. PHP's own `<`
        // operator is only adjacent to a name for (invalid) constant access.
        rules.append(rule(#"<\?(?:php\b|=|xml\b)?"#, .tag, options: [.caseInsensitive]))
        rules.append(rule(#"\?>"#, .tag))
        rules.append(rule(#"(?<!<)</?[A-Za-z][A-Za-z0-9:._-]*"#, .tag))
        rules.append(rule(#"(?<![$\w])[a-z][A-Za-z0-9_:.-]*(?=\s*=(?!>))"#, .attribute))

        // A string only starts where a word character does not precede it, so
        // contractions in surrounding HTML text are not turned into strings.
        rules.append(rule(#"(?<!\w)"(?:[^"\\\n]|\\.)*""#, .string))
        rules.append(rule(#"(?<!\w)'(?:[^'\\\n]|\\.)*'"#, .string))
        // An unterminated double quote is usually the first line of a PHP
        // heredoc-style SQL/HTML string; push state 3 so the continuation is
        // painted as a string too. Single quotes stay single-line because an
        // unmatched apostrophe in surrounding prose (“don't”) is far more
        // common than a multi-line single-quoted PHP string.
        rules.append(rule(#"(?<!\w)"(?:[^"\n]|\\.)*$"#, .string, enterState: 3))
        rules.append(rule(#"(?<!\w)'(?:[^'\n]|\\.)*$"#, .string))

        rules.append(rule(#"\$[A-Za-z_][A-Za-z0-9_]*"#, .variable))
        rules.append(rule(#"(?<=->|::)[A-Za-z_][A-Za-z0-9_]*"#, .attribute))

        rules.append(rule(#"\b(?:true|false|null)\b"#, .constant, options: [.caseInsensitive]))
        rules.append(rule(#"\b(?:__CLASS__|__DIR__|__FILE__|__FUNCTION__|__LINE__|__METHOD__|__NAMESPACE__|__PROPERTY__|__TRAIT__|PHP_[A-Z0-9_]+)\b"#, .constant))
        rules.append(rule(#"\b(?:int|float|string|bool|array|object|mixed|void|never|iterable|callable|self|parent)\b"#, .storageType, options: [.caseInsensitive]))
        // `class` only counts when a declaration name or `{` follows, so the
        // very common HTML `class` prose/attribute (when it has no `=`) is not
        // painted as a keyword. Control-flow keywords require a following
        // parenthesis for the same reason ("if" and "for" are ordinary prose).
        rules.append(rule(#"\bclass\b(?=\s*(?:[A-Z_\\{]|extends\b|implements\b|$))"#, .keyword))
        rules.append(rule(#"\b(?:if|elseif|for|foreach|while|switch|catch|declare|list|isset|unset|empty|match)(?=\s*\()"#, .keyword))
        rules.append(rule(#"\b(?:abstract|and|as|break|case|clone|const|continue|default|do|echo|else|enddeclare|endfor|endforeach|endif|endswitch|endwhile|enum|eval|exit|die|extends|final|finally|fn|function|global|goto|implements|include|include_once|instanceof|insteadof|interface|namespace|new|or|print|private|protected|public|readonly|require|require_once|return|static|throw|trait|try|use|var|xor|yield|from)\b"#, .keyword))
        // Capitalised names are painted as types only when the surrounding
        // syntax proves it (call, static access, instantiation, type hint or
        // attribute), so prose such as "Don't" in an HTML block stays plain.
        rules.append(rule(#"\b[A-Z][A-Za-z0-9_]*(?=\s*(?:\(|::|[|&]))"#, .type))
        rules.append(rule(#"(?<=\b(?:new|extends|implements|instanceof|class|interface|trait|enum)\s{1,4})[A-Z][A-Za-z0-9_]*"#, .type))
        rules.append(rule(#"\b[A-Z][A-Za-z0-9_]*(?=\s+\$)"#, .type))
        rules.append(rule(#"(?:(?<=#\[)[A-Z][A-Za-z0-9_]*|(?<=:\s{1,4})[A-Z][A-Za-z0-9_]*)"#, .type))
        rules.append(rule(#"\b[A-Za-z_][A-Za-z0-9_]*(?=\s*\()"#, .functionCall))
        rules.append(rule(#"(?<![\w.])(?:0[xX][0-9A-Fa-f](?:_?[0-9A-Fa-f])*|0[bB][01](?:_?[01])*|0[oO][0-7](?:_?[0-7])*|(?:\d(?:_?\d)*\.(?:\d(?:_?\d)*)?|\.\d(?:_?\d)*|\d(?:_?\d)*)(?:[eE][+-]?\d+)?)(?![\w.])"#, .number))
        rules.append(rule(#"(?:\?->|->|::|=>|\?\?=|\?\?|\*\*=|<<=|>>=|\*\*|<<|>>|<=>|\+\+|--|\+=|-=|\*=|/=|%=|\.=|===|!==|==|!=|<=|>=|&&|\|\||[=<>+\-*/%.!&|^~?@])"#, .operatorTok))
        rules.append(rule(#"[{}()\[\];,]"#, .punctuation))

        return RegexSyntax(
            name: "PHP",
            fileExtensions: ["php", "php3", "php4", "php5", "phtml", "inc"],
            lineComment: "//",
            blockComment: ("/*", "*/"),
            rules: rules,
            regions: [
                RegexSyntax.Region(state: 2, terminator: rx(#"-->"#), role: .comment),
                RegexSyntax.Region(state: 3, terminator: rx(#"(?<!\\)""#), role: .string),
            ]
        )
    }()
}
