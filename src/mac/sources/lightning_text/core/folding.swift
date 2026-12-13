import Foundation

/// Line intervals keep the opening line and hide its following block.
enum Folding {
    static func ranges(in document: Document, tabSize: Int, cancelled: () -> Bool = { false }) -> [Int: Range<Int>] {
        ranges(buffer: document.buffer, lines: document.lineIndex, syntax: document.syntax,
               tabSize: tabSize, cancelled: cancelled)
    }

    /// Immutable, copy-on-write snapshots; token results are consumed one
    /// line at a time instead of populating another Document's token cache.
    static func ranges(buffer: GapBuffer, lines: LineIndex, syntax: SyntaxDefinition,
                       tabSize: Int, cancelled: () -> Bool = { false }) -> [Int: Range<Int>] {
        var result: [Int: Range<Int>] = [:]
        var brackets: [(UInt16, Int)] = []
        var indents: [(line: Int, width: Int)] = []
        var state: Int32 = 0
        let indentation = ["Python", "YAML", "Shell", "Makefile"].contains(syntax.name)
        for line in 0..<lines.lineCount {
            if cancelled() { return [:] }
            let start = lines.start(ofLine: line)
            let end = line + 1 < lines.lineCount ? lines.start(ofLine: line + 1) - 1 : buffer.count
            // A pathological line is still fully editable/searchable. Do not
            // infer folds through text whose syntax has not been classified.
            guard end - start <= Document.syntaxLineLimit else {
                brackets.removeAll(); indents.removeAll(); state = 0
                continue
            }
            autoreleasepool {
                let text = buffer.substring(start..<end)
                let units = Array(text.utf16)
                let parsed = syntax.tokenize(line: text, startState: state)
                state = parsed.endState
                let tokens = parsed.tokens
                if indentation, !text.trimmingCharacters(in: .whitespaces).isEmpty {
                    let width = indentColumns(text, tabSize: tabSize)
                    while let last = indents.last, width <= last.width {
                        indents.removeLast()
                        if line > last.line + 1 { result[last.line] = (last.line + 1)..<line }
                    }
                    indents.append((line, width))
                }
                var ignored = Array(repeating: false, count: units.count)
                for token in tokens where [.string, .stringKey, .comment, .markupCode].contains(token.role) {
                    for i in max(0, token.start)..<min(units.count, max(token.start, token.end)) { ignored[i] = true }
                }
                for (index, unit) in units.enumerated() where !ignored[index] {
                    if unit == 123 || unit == 91 || unit == 40 { brackets.append((unit, line)) }
                    else if unit == 125 || unit == 93 || unit == 41 {
                        let expected: UInt16 = unit == 125 ? 123 : (unit == 93 ? 91 : 40)
                        guard let last = brackets.last, last.0 == expected else { continue }
                        brackets.removeLast()
                        if line > last.1 {
                            let end = max(result[last.1]?.upperBound ?? 0, line + 1)
                            result[last.1] = (last.1 + 1)..<end
                        }
                    }
                }
            }
        }
        if indentation {
            for last in indents where lines.lineCount > last.line + 1 {
                result[last.line] = (last.line + 1)..<lines.lineCount
            }
        }
        return result
    }

    static func indentColumns(_ text: String, tabSize: Int) -> Int {
        let size = max(1, tabSize)
        var width = 0
        for unit in text.utf16 {
            if unit == 32 { width += 1 }
            else if unit == 9 { width += size - width % size }
            else { break }
        }
        return width
    }
}
