import Foundation

/// A whitespace formatter, not a SQL executor. Only unquoted words can
/// introduce clauses. Keep operator spelling, identifiers and literal bytes.
enum SQLFormatter {
    private struct Token {
        var text: String
        var keyword: String = ""
        var spaced: Bool
        var comment = false
    }

    private static func lex(_ input: String) throws -> [Token] {
        let chars = Array(input)
        var i = 0, result: [Token] = []
        func at(_ n: Int) -> Character? { chars.indices.contains(n) ? chars[n] : nil }
        func word(_ c: Character) -> Bool { c.isLetter || c.isNumber || c == "_" || c == "$" }
        func error(_ i: Int) -> ToolError { ToolError("SQL · unmatched delimiter at character \(i + 1)") }
        while i < chars.count {
            let before = i
            while i < chars.count && chars[i].isWhitespace { i += 1 }
            if i == chars.count { break }
            let start = i, c = chars[i]
            var keyword = "", comment = false
            i += 1
            if (c == "-" && at(i) == "-") || (c == "#" && at(i) != ">") {
                while i < chars.count && !chars[i].isNewline { i += 1 }
                comment = true
            } else if c == "/" && at(i) == "*" {
                i += 1
                var nesting = 1
                while i < chars.count && nesting != 0 {
                    if chars[i] == "*" && at(i+1) == "/" { nesting -= 1; i += 2 }
                    else if chars[i] == "/" && at(i+1) == "*" { nesting += 1; i += 2 }
                    else { i += 1 }
                }
                guard nesting == 0 else { throw error(start) }
            } else if "'\"\u{60}[".contains(c) {
                let end: Character = c == "[" ? "]" : c
                var closed = false
                while i < chars.count {
                    let next = chars[i]
                    i += 1
                    if next == end {
                        if at(i) == end { i += 1 } else { closed = true; break }
                    } else if next == "\\" && end != "]" && i < chars.count { i += 1 }
                }
                guard closed else { throw error(start) }
            } else if c == "$" {
                var j = i
                while j < chars.count && (chars[j].isLetter || chars[j].isNumber || chars[j] == "_") { j += 1 }
                if at(j) == "$" {
                    let tag = chars[start...j]
                    i = j + 1
                    while i < chars.count && !chars[i...].starts(with: tag) { i += 1 }
                    guard i < chars.count else { throw error(start) }
                    i += tag.count
                } else { i = j }
            } else if word(c) {
                while i < chars.count && word(chars[i]) { i += 1 }
                keyword = String(chars[start..<i]).uppercased()
            } else if "=<>!+-*/|&%^~:".contains(c) {
                while i < chars.count && "=<>!+-*/|&%^~:".contains(chars[i]) {
                    if (chars[i] == "-" && at(i+1) == "-") || (chars[i] == "/" && at(i+1) == "*") { break }
                    i += 1
                }
            }
            result.append(Token(text: String(chars[start..<i]), keyword: keyword, spaced: before < start, comment: comment))
        }
        return result
    }

    static func format(_ input: String, indent: String) throws -> String {
        let tokens = try lex(input)
        let clauses: Set<String> = ["SELECT","FROM","WHERE","GROUP","ORDER","LIMIT","OFFSET","HAVING","WITH","UNION","INTERSECT","EXCEPT","UPDATE","SET","INSERT","VALUES","DELETE","RETURNING","QUALIFY","WINDOW","FETCH","JOIN","LEFT","RIGHT","INNER","OUTER","FULL","CROSS","ON","AND","OR","WHEN","ELSE","END"]
        let joins: Set<String> = ["LEFT","RIGHT","INNER","OUTER","FULL","CROSS","NATURAL"]
        let operators: Set<String> = ["=","<>","!=","<=",">=","<",">","||","==","=>"]
        var output = "", stack: [Bool] = [], level = 0
        var previous = "", keyword = "", newline = false, between = false
        for (i, token) in tokens.enumerated() {
            let next = i+1 < tokens.count ? tokens[i+1].keyword : ""
            let k = token.keyword, t = token.text
            if t == ")" {
                guard let subquery = stack.popLast() else { throw ToolError("SQL · unmatched )") }
                if subquery { level -= 1; newline = true }
            }
            let top = stack.isEmpty || stack.last == true
            var clause = top && clauses.contains(k)
            if joins.contains(k) { clause = next == "JOIN" || next == "OUTER" }
            if k == "JOIN" && joins.contains(keyword) || k == "OUTER" && joins.contains(keyword) { clause = false }
            if k == "AND" && between { clause = false; between = false }
            if k == "BETWEEN" { between = true }
            if ["GROUP","ORDER"].contains(k) && next != "BY" { clause = false }
            if previous == "." || previous == ":" || previous == "@" { clause = false }
            let extra = top && (["ON","AND","OR","WHEN","ELSE"].contains(k) || previous == ",") ? 1 : 0
            if (newline || clause) && !output.isEmpty {
                output += "\n" + String(repeating: indent, count: level + extra)
            } else if !output.isEmpty && ![",",")",".",";"].contains(t) && !["(","."].contains(previous) &&
                        (token.spaced || previous == "," || operators.contains(t) || operators.contains(previous) ||
                         (previous == ")" && !k.isEmpty) || (t == "(" && ["IN","AS","FROM","WHERE","EXISTS","VALUES"].contains(keyword))) {
                output += " "
            }
            output += t
            newline = token.comment || t == ";" || (top && t == ",")
            if t == "(" {
                guard stack.count < 256 else { throw ToolError("SQL · nesting exceeds 256") }
                let subquery = next == "SELECT" || next == "WITH"
                stack.append(subquery)
                if subquery { level += 1; newline = true }
            }
            previous = t
            keyword = k
        }
        guard stack.isEmpty else { throw ToolError("SQL · missing )") }
        return output + (input.hasSuffix("\n") && !output.isEmpty ? "\n" : "")
    }
}
