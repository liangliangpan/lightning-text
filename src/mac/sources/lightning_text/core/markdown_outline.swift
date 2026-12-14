import Foundation

struct MarkdownHeading {
    let level: Int
    let title: String
    let line: Int
    let offset: Int
    let ordinal: Int

    // Read the existing line index. Decode only heading text, never whole
    // paragraphs, fenced blocks or an unbounded single-line title.
    static func scan(_ text: GapBuffer, _ lines: LineIndex) -> [Self] {
        var results: [Self] = []
        var fence: (UInt16, Int)?
        var previous: Range<Int>?
        func add(_ level: Int, _ line: Int, _ range: Range<Int>) {
            let stop = min(range.upperBound, range.lowerBound + 512)
            let title = text.substring(range.lowerBound..<stop).trimmingCharacters(in: .whitespaces)
            results.append(Self(level: level, title: title + (stop < range.upperBound ? "…" : ""),
                                line: line, offset: lines.start(ofLine: line), ordinal: results.count))
        }
        for (line, start) in lines.starts.enumerated() {
            if Task.isCancelled { return [] }
            let end = line + 1 < lines.lineCount ? lines.starts[line+1]-1 : text.count
            func unit(_ i: Int) -> UInt16 { i < end ? text.unit(at: i) : 0 }
            func space(_ i: Int) -> Bool { unit(i) == 32 || unit(i) == 9 }
            var i = start
            while i < start + 4 && unit(i) == 32 { i += 1 }
            let prior = previous
            previous = nil
            guard i < end, i - start < 4, unit(i) != 9 else { continue }
            let mark = unit(i)
            if mark == 96 || mark == 126 {
                var j = i
                while j < end && unit(j) == mark { j += 1 }
                if j - i >= 3 {
                    if let (ch, n) = fence {
                        if ch == mark && j - i >= n {
                            while space(j) { j += 1 }
                            if j == end { fence = nil }
                        }
                    } else { fence = (mark, j - i) }
                    continue
                }
            }
            if fence != nil { continue }
            if mark == 35 {
                var j = i
                while unit(j) == 35 && j - i <= 6 { j += 1 }
                if j - i <= 6 && (j == end || space(j)) {
                    var limit = end
                    while limit > j && space(limit-1) { limit -= 1 }
                    var k = limit
                    while k > j && unit(k-1) == 35 { k -= 1 }
                    if k > j && space(k-1) { limit = k }
                    add(j-i, line, j..<limit)
                    continue
                }
            }
            if mark == 61 || mark == 45 {
                var j = i
                while unit(j) == mark { j += 1 }
                while space(j) { j += 1 }
                if j == end {
                    if let prior { add(mark == 61 ? 1 : 2, line-1, prior) }
                    continue
                }
            }
            if mark != 62 && !([45, 42, 43].contains(mark) && space(i+1)) { previous = i..<end }
        }
        return results
    }
}
