import Foundation

extension Document {
    // MARK: - Character helpers

    func character(before offset: Int) -> Character? {
        guard offset > 0 else { return nil }
        return string(in: graphemeRange(at: offset - 1)).first
    }

    func character(after offset: Int) -> Character? {
        guard offset < length else { return nil }
        return string(in: graphemeRange(at: offset)).first
    }

    /// Text storage uses UTF-16, but a visible character is indivisible when
    /// selecting or positioning a caret. ASCII boundaries stay allocation-free.
    func graphemeRange(at offset: Int) -> Range<Int> {
        guard offset >= 0, offset < length else { return length..<length }
        let unit = buffer.unit(at: offset)
        if unit == 10 || (unit < 128 && (offset == 0 || buffer.unit(at: offset - 1) < 128)
                         && (offset + 1 == length || buffer.unit(at: offset + 1) < 128)) {
            return offset..<(offset + 1)
        }
        let line = lineIndex(for: offset), start = lineStart(line)
        let text = lineText(line) as NSString
        let range = text.rangeOfComposedCharacterSequence(at: offset - start)
        return (start + range.location)..<(start + NSMaxRange(range))
    }

    private func wordUnit(_ text: NSString, at offset: Int) -> (range: NSRange, isWord: Bool) {
        let unit = text.character(at: offset)
        // Include following combining marks even when the base is ASCII.
        let range = text.rangeOfComposedCharacterSequence(at: offset)
        if unit < 128 {
            return (range, (65...90).contains(unit) || (97...122).contains(unit) || (48...57).contains(unit) || unit == 95)
        }
        return (range, text.substring(with: range).first.map(isWordCharacter) ?? false)
    }

    func isWordCharacter(_ c: Character) -> Bool {
        c.isLetter || c.isNumber || c == "_"
    }

    func wordRange(at offset: Int) -> Range<Int>? {
        let line = lineIndex(for: offset)
        let start = lineStart(line)
        let text = lineText(line) as NSString
        guard text.length > 0 else { return nil }
        var probe = min(max(0, offset - start), text.length)
        if probe == text.length || !wordUnit(text, at: probe).isWord { probe -= 1 }
        guard probe >= 0 else { return nil }
        let hit = wordUnit(text, at: probe)
        guard hit.isWord else { return nil }
        var left = hit.range.location, right = NSMaxRange(hit.range)
        while left > 0 {
            let previous = wordUnit(text, at: left - 1)
            guard previous.isWord else { break }
            left = previous.range.location
        }
        while right < text.length {
            let next = wordUnit(text, at: right)
            guard next.isWord else { break }
            right = NSMaxRange(next.range)
        }
        return (start + left)..<(start + right)
    }

    func nextWordOffset(from offset: Int) -> Int {
        if offset >= length { return length }
        let line = lineIndex(for: offset)
        let start = lineStart(line)
        let end = lineContentEnd(line)
        let text = lineText(line) as NSString
        var column = offset - start
        while column < text.length, !wordUnit(text, at: column).isWord { column = NSMaxRange(wordUnit(text, at: column).range) }
        while column < text.length, wordUnit(text, at: column).isWord { column = NSMaxRange(wordUnit(text, at: column).range) }
        if start + column >= end { return min(end + 1, length) }
        return start + column
    }

    func previousWordOffset(from offset: Int) -> Int {
        if offset <= 0 { return 0 }
        let line = lineIndex(for: offset)
        let start = lineStart(line)
        var column = offset - start
        if column == 0 { return max(0, start - 1) }
        let text = lineText(line) as NSString
        column = min(column, text.length)
        while column > 0, !wordUnit(text, at: column - 1).isWord { column = wordUnit(text, at: column - 1).range.location }
        while column > 0, wordUnit(text, at: column - 1).isWord { column = wordUnit(text, at: column - 1).range.location }
        return start + column
    }

    func lineIndent(_ line: Int) -> String {
        let text = lineText(line)
        var prefix = ""
        for c in text {
            if c == " " || c == "\t" { prefix.append(c) } else { break }
        }
        return prefix
    }

    /// Indentation column count for a prefix, respecting tab stops.
    func indentWidth(_ prefix: String, tabSize: Int) -> Int {
        var width = 0
        for c in prefix {
            if c == "\t" { width += tabSize - (width % tabSize) } else { width += 1 }
        }
        return width
    }

    // MARK: - Insertion

    /// Requests use original offsets. Each caret also needs the size changes
    /// from preceding selections to land in the edited buffer.
    func replaceRanges(_ requests: [EditRequest], kind: UndoGroup.Kind = .other) {
        var shift = 0
        let carets = requests.map { edit -> Selection in
            defer { shift += edit.units.count - edit.range.count }
            return .caret(edit.range.lowerBound + shift + edit.units.count)
        }
        perform(requests, kind: kind, selectionAfter: SelectionSet(carets, primary: selections.primaryIndex))
    }

    func insertText(_ text: String) {
        guard !text.isEmpty else { return }
        if text.count == 1, let c = text.first, applyClosingCharacter(c) { return }
        if text == "\n" {
            insertNewline()
            return
        }
        insertAtSelections(text, kind: .typing)
    }

    func insertPastedText(_ text: String) {
        guard !text.isEmpty else { return }
        insertAtSelections(text, kind: .other)
    }

    private func insertAtSelections(_ text: String, kind: UndoGroup.Kind) {
        let units = Array(Document.normalizeNewlines(text).utf16)
        let requests = selections.items.map { EditRequest(range: $0.start..<$0.end, units: units) }
        replaceRanges(requests, kind: kind)
    }

    func insertNewline() {
        var requests: [EditRequest] = []
        let settings = SettingsStore.shared.settings
        let unit = settings.indentUnit
        let tabSize = settings.tabSize

        for selection in selections.items {
            let offset = selection.start
            let line = lineIndex(for: offset)
            let indent = lineIndent(line)
            let before = buffer.substring(lineStart(line)..<offset)
            let trimmed = before.trimmingCharacters(in: .whitespaces)
            let lastChar = trimmed.last
            var insertion = "\n" + (settings.autoIndent ? indent : "")

            if settings.autoIndent {
                if let lastChar, "{[(<-".contains(lastChar) || before.hasSuffix(":") {
                    insertion += unit
                } else if let lastChar, ">".contains(lastChar) || before.hasSuffix("=>") || before.hasSuffix("->") {
                    insertion += unit
                } else {
                    // Line already indented deeper than its opening bracket.
                    let currentWidth = indentWidth(indent, tabSize: tabSize)
                    let nextChar = byteAt(offset)
                    if nextChar == 0x7D || nextChar == 0x5D || nextChar == 0x29 {
                        insertion = "\n" + String(repeating: " ", count: max(0, currentWidth - tabSize))
                    }
                }
            }

            let range = selection.start..<selection.end
            requests.append(EditRequest(range: range, units: Array(insertion.utf16)))
        }
        replaceRanges(requests)
    }

    private func byteAt(_ offset: Int) -> UInt16 {
        offset < length ? buffer.unit(at: offset) : 0
    }

    /// Auto-close / skip-over brackets and quotes. Returns true if handled.
    private func applyClosingCharacter(_ c: Character) -> Bool {
        guard SettingsStore.shared.settings.autoCloseBrackets else { return false }
        let pairs: [Character: Character] = ["(": ")", "[": "]", "{": "}", "\"": "\"", "'": "'", "`": "`"]
        let closers: [Character: Character] = [")": "(", "]": "[", "}": "{", "\"": "\"", "'": "'", "`": "`"]

        if closers[c] != nil, selections.items.allSatisfy({ $0.isEmpty && character(after: $0.head) == c }) {
            endUndoGroup()
            selections.setMany(selections.items.map { .caret($0.head + 1) })
            return true
        }

        if let closer = pairs[c] {
            var wrapped: [EditRequest] = []
            var newSelections: [Selection] = []
            for (index, selection) in selections.items.enumerated() {
                let inside = selection.start + index * 2 + 1
                if !selection.isEmpty {
                    let text = buffer.substring(selection.start..<selection.end)
                    let replacement = "\(c)\(text)\(closer)"
                    wrapped.append(EditRequest(range: selection.start..<selection.end, units: Array(replacement.utf16)))
                    newSelections.append(Selection(inside, inside + text.utf16.count))
                } else {
                    let next = character(after: selection.head)
                    if c != "\"" && c != "'" && c != "`", let next, isIdentifierCharacter(next) {
                        return false
                    }
                    if c == "\"", let next, next == "\"" { return false }
                    let insertion = "\(c)\(closer)"
                    wrapped.append(EditRequest(range: selection.head..<selection.head, units: Array(insertion.utf16)))
                    newSelections.append(Selection.caret(inside))
                }
            }
            perform(wrapped, kind: .typing, selectionAfter: SelectionSet(newSelections))
            return true
        }

        return false
    }

    private func isIdentifierCharacter(_ c: Character) -> Bool {
        c.isLetter || c.isNumber || c == "_" || c == "$"
    }

    // MARK: - Deletion

    enum Granularity { case character, word, line }

    private func nextCharacterOffset(_ offset: Int) -> Int {
        guard offset < length else { return length }
        let end = lineContentEnd(lineIndex(for: offset))
        guard offset < end else { return offset + 1 }
        let first = buffer.substring(offset..<end).first
        return offset + (first.map { String($0).utf16.count } ?? 1)
    }

    func deleteBackward(_ granularity: Granularity = .character) {
        deleteSelections(backward: true, granularity: granularity, smart: false)
    }

    func deleteForward(_ granularity: Granularity = .character) {
        deleteSelections(backward: false, granularity: granularity, smart: false)
    }

    func smartBackspace() {
        deleteSelections(backward: true, granularity: .character, smart: true)
    }

    private func deleteSelections(backward: Bool, granularity: Granularity, smart: Bool) {
        var ranges: [Range<Int>] = []
        for selection in selections.items {
            let head = selection.head
            var range = selection.start..<selection.end
            if selection.isEmpty {
                let line = lineIndex(for: head)
                switch (backward, granularity) {
                case (true, .character):
                    let start = lineStart(line)
                    let prefix = buffer.substring(start..<head)
                    var count = prefix.last.map { String($0).utf16.count } ?? 1
                    if smart, prefix.last == " ", prefix.allSatisfy({ $0 == " " || $0 == "\t" }) {
                        let size = SettingsStore.shared.settings.tabSize
                        let toStop = (indentWidth(prefix, tabSize: size) - 1) % size + 1
                        count = min(toStop, prefix.reversed().prefix(while: { $0 == " " }).count)
                    }
                    range = max(0, head - count)..<head
                case (false, .character): range = head..<nextCharacterOffset(head)
                case (true, .word): range = previousWordOffset(from: head)..<head
                case (false, .word): range = head..<nextWordOffset(from: head)
                case (true, .line): range = lineStart(line)..<head
                case (false, .line): range = head..<lineEndWithNewline(line)
                }
            }
            if let last = ranges.last, last.upperBound >= range.lowerBound {
                ranges[ranges.count - 1] = min(last.lowerBound, range.lowerBound)..<max(last.upperBound, range.upperBound)
            } else {
                ranges.append(range)
            }
        }
        replaceRanges(ranges.map { EditRequest(range: $0, units: []) }, kind: .deletion)
    }

    // MARK: - Movement

    enum Motion {
        case left, right, up, down, wordLeft, wordRight, lineStart, lineEnd
        case documentStart, documentEnd, pageUp, pageDown
    }

    func moveCaret(_ motion: Motion, extend: Bool) {
        endUndoGroup()
        var newSelections: [Selection] = []

        for selection in selections.items {
            var selection = selection
            if !extend && !selection.isEmpty && (motion == .left || motion == .right) {
                selection.collapse(to: motion == .left ? selection.start : selection.end)
                newSelections.append(selection)
                continue
            }

            let head = selection.head
            var target = head
            var goal = selection.goalX

            switch motion {
            case .left:
                if head > 0 {
                    let line = lineIndex(for: head)
                    let start = lineStart(line)
                    let text = buffer.substring(start..<head)
                    target = head - (text.last.map { String($0).utf16.count } ?? 1)
                }
                goal = nil
            case .right:
                target = nextCharacterOffset(head)
                goal = nil
            case .wordLeft:
                target = previousWordOffset(from: head)
                goal = nil
            case .wordRight:
                target = nextWordOffset(from: head)
                goal = nil
            case .lineStart:
                let line = lineIndex(for: head)
                let start = lineStart(line)
                if let visualStart = layout?.visualLineStart(head) {
                    target = visualStart
                } else {
                    let indentEnd = start + lineIndent(line).utf16.count
                    target = (head == indentEnd || head == start) ? start : indentEnd
                }
                goal = nil
            case .lineEnd:
                target = layout?.visualLineEnd(head) ?? lineContentEnd(lineIndex(for: head))
                goal = nil
            case .documentStart:
                target = 0
                goal = nil
            case .documentEnd:
                target = length
                goal = nil
            case .up, .down, .pageUp, .pageDown:
                guard let layout else { continue }
                var delta = (motion == .up || motion == .pageUp) ? -1 : 1
                if motion == .pageUp { delta = -max(1, layout.visibleLineCount - 2) }
                if motion == .pageDown { delta = max(1, layout.visibleLineCount - 2) }
                if let moved = layout.verticalNeighbor(from: head, rowDelta: delta, goalX: goal) {
                    target = moved.offset
                    goal = moved.goalX
                    break
                }
                let line = lineIndex(for: head)
                let currentX = goal ?? layout.xForOffset(head)
                goal = currentX
                let targetLine = max(0, min(lineCount - 1, line + delta))
                target = layout.offset(forX: currentX, line: targetLine)
            }

            if extend {
                newSelections.append(Selection(selection.anchor, target, goalX: goal))
            } else {
                newSelections.append(Selection.caret(target))
            }
        }
        selections.setMany(newSelections)
    }

    // MARK: - Selection commands

    func selectAll() {
        selections.setPrimary(Selection(0, length))
    }

    func selectLine(extendIfSelected: Bool = false) {
        var items: [Selection] = []
        for selection in selections.items {
            let first = lineIndex(for: selection.start)
            var last = lineIndex(for: selection.end)
            if last > first && selection.end == lineStart(last) { last -= 1 }
            let start = lineStart(first)
            var end = lineEndWithNewline(last)
            if extendIfSelected, selection.start == start, selection.end == end, last + 1 < lineCount {
                end = lineEndWithNewline(last + 1)
            }
            items.append(Selection(start, end))
        }
        selections.setMany(items)
    }

    func splitIntoLines() {
        var result: [Selection] = []
        var primary = 0
        for (index, selection) in selections.items.enumerated() {
            let first = lineIndex(for: selection.start)
            let last = lineIndex(for: max(selection.start, selection.end - 1))
            for line in first...last {
                let start = max(selection.start, lineStart(line))
                let end = min(selection.end, lineContentEnd(line))
                let reversed = selection.anchor > selection.head
                if index == selections.primaryIndex && line == (reversed ? first : last) {
                    primary = result.count
                }
                result.append(reversed ? Selection(end, start) : Selection(start, end))
            }
        }
        selections.setMany(result, primary: primary)
    }

    func selectWord() {
        var items: [Selection] = []
        for selection in selections.items {
            if let range = wordRange(at: selection.head) {
                items.append(Selection(range.lowerBound, range.upperBound))
            } else {
                items.append(selection)
            }
        }
        selections.setMany(items)
    }

    func addNextOccurrence() {
        var items = selections.items
        var changed = false
        for (index, selection) in items.enumerated() {
            if selection.isEmpty {
                if let range = wordRange(at: selection.head) {
                    items[index] = Selection(range.lowerBound, range.upperBound)
                    changed = true
                }
                continue
            }
            let needle = string(in: selection.start..<selection.end)
            guard !needle.isEmpty else { continue }
            if let found = findNext(needle: needle, from: selection.end) {
                items.append(Selection(found.lowerBound, found.upperBound))
                changed = true
            }
        }
        if changed { selections.setMany(items) }
    }

    func findAllOccurrences() {
        var items: [Selection] = []
        for selection in selections.items where !selection.isEmpty {
            let needle = string(in: selection.start..<selection.end)
            guard !needle.isEmpty else { continue }
            var searchStart = 0
            while let found = findNext(needle: needle, from: searchStart, wrap: false), found.lowerBound < length {
                items.append(Selection(found.lowerBound, found.upperBound))
                searchStart = found.upperBound
                if items.count > 20_000 { break }
            }
        }
        if !items.isEmpty { selections.setMany(items) }
    }

    func singleSelection() {
        let primary = selections.primary
        selections.setPrimary(Selection.caret(primary.head))
    }

    func collapseSelectionsToPrimary() {
        let primary = selections.primary
        selections.setPrimary(Selection.caret(primary.head))
    }

    // MARK: - Line commands

    func sortUniqueLines() {
        // Merge only overlapping or consecutive selected lines. A selection ending
        // at column zero does not include the line that starts there.
        var blocks: [ClosedRange<Int>] = []
        for selection in selections.items.sorted(by: { $0.start < $1.start }) where !selection.isEmpty {
            let first = lineIndex(for: selection.start)
            let last = lineIndex(for: selection.end - 1)
            if let previous = blocks.last, first <= previous.upperBound + 1 {
                blocks[blocks.count - 1] = previous.lowerBound...max(previous.upperBound, last)
            } else {
                blocks.append(first...last)
            }
        }
        if blocks.isEmpty { blocks = [0...(lineCount - 1)] }

        var edits: [EditRequest] = []
        var selected: [Selection] = []
        var delta = 0, primary = 0
        let primaryLine = lineIndex(for: selections.primary.start)
        for block in blocks {
            let range = lineStart(block.lowerBound)..<lineEndWithNewline(block.upperBound)
            let newline = !range.isEmpty && buffer.unit(at: range.upperBound - 1) == 10
            var values = block.map(lineText)
            if newline && block.upperBound == lineCount - 1 { values.removeLast() }
            let result = Set(values).sorted().joined(separator: "\n") + (newline ? "\n" : "")
            let start = range.lowerBound + delta
            if result != string(in: range) {
                let units = Array(result.utf16)
                edits.append(EditRequest(range: range, units: units))
                delta += units.count - range.count
            }
            if block.contains(primaryLine) { primary = selected.count }
            selected.append(Selection(start, range.upperBound + delta))
        }
        perform(edits, selectionAfter: SelectionSet(selected, primary: primary))
    }

    func duplicateLines() {
        let lines = uniqueLines(selected: true).sorted()
        let positions = selections.items.map { (lineIndex(for: $0.head), column(of: $0.head)) }
        let requests = lines.map { line -> EditRequest in
            let end = lineContentEnd(line)
            return EditRequest(range: end..<end, units: Array(("\n" + lineText(line)).utf16))
        }
        perform(requests)
        let targets = Dictionary(uniqueKeysWithValues: lines.enumerated().map { ($1, $1 + $0 + 1) })
        selections.setMany(positions.map { line, column in
            .caret(offset(line: targets[line] ?? line, column: column))
        })
        endUndoGroup()
    }

    func deleteLines() {
        let lines = uniqueLines(selected: true)
        guard !lines.isEmpty else { return }
        var requests: [EditRequest] = []
        for line in lines.sorted(by: >) {
            requests.append(EditRequest(range: lineStart(line)..<lineEndWithNewline(line), units: []))
        }
        let firstAffected = lines.min() ?? 0
        perform(requests, kind: .other)
        let target = min(firstAffected, lineCount - 1)
        selections.setPrimary(Selection.caret(lineStart(max(0, target))))
    }

    func insertLineBefore() {
        var requests: [EditRequest] = []
        var newSelections: [Selection] = []
        for line in uniqueLines(selected: false).sorted(by: >) {
            let start = lineStart(line)
            let indent = lineIndent(line)
            requests.append(EditRequest(range: start..<start, units: Array((indent + "\n").utf16)))
            newSelections.append(Selection.caret(start + indent.utf16.count))
        }
        perform(requests, kind: .other, selectionAfter: SelectionSet(newSelections))
    }

    func insertLineAfter() {
        let requests = uniqueLines(selected: false).sorted().map { line -> EditRequest in
            let end = lineContentEnd(line)
            return EditRequest(range: end..<end, units: Array(("\n" + lineIndent(line)).utf16))
        }
        replaceRanges(requests)
    }

    func moveLines(by delta: Int) {
        let lines = uniqueLines(selected: false)
        guard lines.count == 1, let line = lines.first else { return }
        let target = line + delta
        guard target >= 0, target < lineCount else { return }
        let cursorColumn = selections.primary.head - lineStart(line)

        if delta < 0 {
            let upperStart = lineStart(target)
            let lowerEnd = lineContentEnd(line)
            let upper = buffer.substring(upperStart..<lineStart(line))
            let lower = buffer.substring(lineStart(line)..<lowerEnd)
            let combined = lower + "\n" + upper.replacingOccurrences(of: "\n", with: "")
            perform([EditRequest(range: upperStart..<lowerEnd, units: Array(combined.utf16))])
            selections.setPrimary(Selection.caret(lineStart(target) + cursorColumn))
        } else {
            let lowerEnd = lineContentEnd(target)
            let lower = buffer.substring(lineStart(target)..<lowerEnd)
            let currentEnd = lineContentEnd(line)
            let current = buffer.substring(lineStart(line)..<currentEnd)
            let combined = lower + "\n" + current
            perform([EditRequest(range: lineStart(line)..<lowerEnd, units: Array(combined.utf16))])
            selections.setPrimary(Selection.caret(lineStart(target) + cursorColumn))
        }
        endUndoGroup()
    }

    func uniqueLines(selected: Bool) -> [Int] {
        var set = Set<Int>()
        for selection in selections.items {
            let first = lineIndex(for: selection.start)
            let last = lineIndex(for: selection.end)
            if selected && !selection.isEmpty && selection.end == lineStart(last) && last > first {
                for l in first..<last { set.insert(l) }
            } else {
                for l in first...max(first, last) { set.insert(l) }
            }
        }
        return Array(set)
    }

    // MARK: - Indentation & comments

    func indentSelection(outdent: Bool = false) {
        let settings = SettingsStore.shared.settings
        let unit = settings.indentUnit
        let lines = uniqueLines(selected: true).sorted()
        guard !lines.isEmpty else { return }
        var requests: [EditRequest] = []

        for line in lines.reversed() {
            let start = lineStart(line)
            if outdent {
                let indent = lineIndent(line)
                guard !indent.isEmpty else { continue }
                var removed = 0
                var width = 0
                for c in indent {
                    if c == "\t" { removed += 1; width += settings.tabSize; break }
                    removed += 1
                    width += 1
                    if width >= settings.tabSize { break }
                }
                requests.append(EditRequest(range: start..<(start + removed), units: []))
            } else {
                requests.append(EditRequest(range: start..<start, units: Array(unit.utf16)))
            }
        }

        let firstLine = lines.first!
        let lastLine = lines.last!
        let rangeStart = lineStart(firstLine)
        let oldSelections = selections
        perform(requests, kind: .other)
        if oldSelections.items.contains(where: { !$0.isEmpty }) {
            selections.setPrimary(Selection(rangeStart, lineEndWithNewline(lastLine)))
        } else {
            selections.setMany(oldSelections.items.map { caret in
                var position = caret.head
                for edit in requests where edit.range.lowerBound <= caret.head {
                    position += edit.units.count - min(edit.range.count, caret.head - edit.range.lowerBound)
                }
                return .caret(position)
            })
        }
        endUndoGroup()
    }

    func toggleLineComment() {
        guard let token = syntax.lineComment else { return }
        let lines = uniqueLines(selected: true).sorted()
        guard !lines.isEmpty else { return }
        let nonEmpty = lines.filter { !lineText($0).trimmingCharacters(in: .whitespaces).isEmpty }
        guard !nonEmpty.isEmpty else { return }
        let allCommented = nonEmpty.allSatisfy { line in
            lineText(line).trimmingCharacters(in: .whitespaces).hasPrefix(token)
        }

        var requests: [EditRequest] = []
        for line in lines.reversed() {
            let start = lineStart(line)
            let text = lineText(line)
            if text.trimmingCharacters(in: .whitespaces).isEmpty { continue }
            if allCommented {
                guard let range = text.range(of: token) else { continue }
                let offset = text[..<range.lowerBound].utf16.count
                var removeCount = token.utf16.count
                let after = text[range.upperBound...]
                if after.hasPrefix(" ") { removeCount += 1 }
                requests.append(EditRequest(range: (start + offset)..<(start + offset + removeCount), units: []))
            } else {
                let indent = lineIndent(line).utf16.count
                requests.append(EditRequest(range: (start + indent)..<(start + indent), units: Array((token + " ").utf16)))
            }
        }
        let firstLine = lines.first!
        let lastLine = lines.last!
        let rangeStart = lineStart(firstLine)
        perform(requests, kind: .other)
        selections.setPrimary(Selection(rangeStart, lineEndWithNewline(lastLine)))
        endUndoGroup()
    }

    // MARK: - Search

    func findNext(needle: String, from offset: Int, wrap: Bool = true) -> Range<Int>? {
        let units = Array(needle.utf16)
        guard !units.isEmpty else { return nil }
        let total = length
        var index = max(0, min(offset, total))
        while index + units.count <= total {
            var match = true
            for k in 0..<units.count where buffer.unit(at: index + k) != units[k] {
                match = false
                break
            }
            if match { return index..<(index + units.count) }
            index += 1
        }
        guard wrap else { return nil }
        index = 0
        while index + units.count <= total && index < min(offset, total) {
            var match = true
            for k in 0..<units.count where buffer.unit(at: index + k) != units[k] {
                match = false
                break
            }
            if match { return index..<(index + units.count) }
            index += 1
        }
        return nil
    }

    func findPrevious(needle: String, from offset: Int, wrap: Bool = true) -> Range<Int>? {
        let units = Array(needle.utf16)
        guard !units.isEmpty else { return nil }
        var index = min(offset, length) - 1
        while index >= 0 {
            if index + units.count <= length {
                var match = true
                for k in 0..<units.count where buffer.unit(at: index + k) != units[k] {
                    match = false
                    break
                }
                if match { return index..<(index + units.count) }
            }
            index -= 1
        }
        guard wrap else { return nil }
        index = length - units.count
        while index >= max(0, offset) {
            var match = true
            for k in 0..<units.count where buffer.unit(at: index + k) != units[k] {
                match = false
                break
            }
            if match { return index..<(index + units.count) }
            index -= 1
        }
        return nil
    }
}
