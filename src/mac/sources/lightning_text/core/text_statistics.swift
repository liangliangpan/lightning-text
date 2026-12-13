import Foundation

/// Cache counts per logical line. Cursor motion reuses the cache, and a single
/// edit only recounts its affected lines. Newlines count as one character.
final class TextStatistics {
    private var generation = -1
    private var counts: [Int] = []
    private var ascii: [Bool] = []
    private var sum = 0
    private var asciiLength = 0

    func total(in document: Document) -> Int {
        if document.buffer.compactASCII {
            // Don't retain a copy-on-write line table across keystrokes.
            generation = document.generation
            asciiLength = document.length
            counts = []; ascii = []
            return asciiLength
        }
        if asciiLength > 0, generation + 1 == document.generation,
           let before = document.lastEditOldLines, let after = document.lastEditNewLines,
           before.count == 1, after.count == 1 {
            let lines = document.lineCount
            counts = (0..<lines).map { document.lineContentRange($0).count }
            ascii = Array(repeating: true, count: lines)
            counts[before.lowerBound] += asciiLength - document.length
            sum = asciiLength - (lines-1)
        }
        asciiLength = 0
        guard generation != document.generation else { return sum + max(0, counts.count - 1) }
        if generation + 1 == document.generation,
           let old = document.lastEditOldLines, let new = document.lastEditNewLines,
           old.lowerBound >= 0, old.upperBound <= counts.count,
           new.lowerBound >= 0, new.upperBound <= document.lineCount,
           counts.count - old.count + new.count == document.lineCount {
            // ASCII edits cannot merge graphemes. Avoid rescanning a multi-MB
            // physical line just to update the status bar after each key.
            if old.count == 1, new.count == 1, ascii[old.lowerBound], document.lastAppliedEdits.count == 1,
               let edit = document.lastAppliedEdits.first, edit.units.allSatisfy({ $0 < 128 }) {
                let delta = edit.units.count - edit.range.count
                counts[old.lowerBound] += delta
                sum += delta
                generation = document.generation
                return sum + max(0, counts.count - 1)
            }
            let measured = new.map { measure($0, in: document) }
            let replacement = measured.map(\.count)
            sum += replacement.reduce(0, +) - counts[old].reduce(0, +)
            counts.replaceSubrange(old, with: replacement)
            ascii.replaceSubrange(old, with: measured.map(\.ascii))
        } else {
            let measured = (0..<document.lineCount).map { measure($0, in: document) }
            counts = measured.map(\.count)
            ascii = measured.map(\.ascii)
            sum = counts.reduce(0, +)
        }
        generation = document.generation
        return sum + max(0, counts.count - 1)
    }

    private func measure(_ line: Int, in document: Document) -> (count: Int, ascii: Bool) {
        let range = document.lineContentRange(line)
        for offset in range where document.buffer.unit(at: offset) >= 128 {
            return (document.string(in: range).count, false)
        }
        return (range.count, true)
    }

    func selected(in document: Document) -> Int {
        if document.buffer.compactASCII { return document.selections.items.reduce(0) { $0 + $1.length } }
        let total = total(in: document)
        return document.selections.items.reduce(0) { count, selection in
            if selection.start == 0 && selection.end == document.length { return count + total }
            return count + document.string(in: selection.start..<selection.end).count
        }
    }

    struct RichCount {
        var characters = 0
        var images = 0
    }
}
