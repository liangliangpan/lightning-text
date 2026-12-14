import Foundation

struct TabDiff {
    enum Kind { case equal, added, removed, changed }
    struct Row {
        let left: Int?
        let right: Int?
        let kind: Kind
    }
    let left: [String]
    let right: [String]
    let rows: [Row]
    let changes: [Range<Int>]
    let coarse: Bool

    static func compare(_ source: String, _ target: String, emptyFileHasNoLines: Bool = false,
                        cancelled: () -> Bool = { false }) -> TabDiff? {
        let left = emptyFileHasNoLines && source.isEmpty ? [] : source.components(separatedBy: "\n")
        let right = emptyFileHasNoLines && target.isEmpty ? [] : target.components(separatedBy: "\n")
        enum Edit { case same(Int, Int), remove(Int), add(Int) }
        var edits: [Edit] = []
        var coarse = false

        // Patience anchors keep unrelated regions small. Myers handles repeated
        // lines between anchors with a bounded trace for highly different input.
        func myers(_ a: Range<Int>, _ b: Range<Int>) {
            let n = a.count, m = b.count
            if n == 0 { edits += b.map(Edit.add); return }
            if m == 0 { edits += a.map(Edit.remove); return }
            let limit = min(n + m, 512)
            let origin = limit + 1
            var frontier = Array(repeating: 0, count: 2 * limit + 3)
            var trace: [[Int]] = []
            for distance in 0...limit {
                if cancelled() { return }
                trace.append(frontier)
                for diagonal in stride(from: -distance, through: distance, by: 2) {
                    let slot = origin + diagonal
                    var x: Int
                    if diagonal == -distance || (diagonal != distance && frontier[slot - 1] < frontier[slot + 1]) {
                        x = frontier[slot + 1]
                    } else { x = frontier[slot - 1] + 1 }
                    var y = x - diagonal
                    while x < n && y < m && left[a.lowerBound + x] == right[b.lowerBound + y] {
                        x += 1
                        y += 1
                    }
                    frontier[slot] = x
                    if x >= n && y >= m {
                        var reverse: [Edit] = []
                        for d in stride(from: distance, through: 0, by: -1) {
                            let previous = trace[d]
                            let k = x - y
                            let previousK = k == -d || (k != d && previous[origin + k - 1] < previous[origin + k + 1]) ? k + 1 : k - 1
                            let previousX = previous[origin + previousK]
                            let previousY = previousX - previousK
                            while x > previousX && y > previousY {
                                x -= 1; y -= 1
                                reverse.append(.same(a.lowerBound + x, b.lowerBound + y))
                            }
                            if d == 0 { break }
                            if x == previousX { y -= 1; reverse.append(.add(b.lowerBound + y)) }
                            else { x -= 1; reverse.append(.remove(a.lowerBound + x)) }
                        }
                        edits.append(contentsOf: reverse.reversed())
                        return
                    }
                }
            }
            coarse = true
            edits += a.map(Edit.remove)
            edits += b.map(Edit.add)
        }

        func diff(_ a: Range<Int>, _ b: Range<Int>, depth: Int) {
            if cancelled() { return }
            var startA = a.lowerBound, startB = b.lowerBound
            var endA = a.upperBound, endB = b.upperBound
            while startA < endA && startB < endB && left[startA] == right[startB] {
                edits.append(.same(startA, startB))
                startA += 1; startB += 1
            }
            while startA < endA && startB < endB && left[endA - 1] == right[endB - 1] {
                endA -= 1; endB -= 1
            }
            var positionsA: [String: Int] = [:], positionsB: [String: Int] = [:]
            if depth < 32 {
                for i in startA..<endA { positionsA[left[i]] = positionsA[left[i]] == nil ? i : -1 }
                for i in startB..<endB { positionsB[right[i]] = positionsB[right[i]] == nil ? i : -1 }
            }
            let pairs: [(Int, Int)] = (startA..<endA).compactMap { i in
                guard positionsA[left[i]] == i, let j = positionsB[left[i]], j >= 0 else { return nil }
                return (i, j)
            }
            var tails: [Int] = []
            var previous = Array(repeating: -1, count: pairs.count)
            for i in pairs.indices {
                var low = 0, high = tails.count
                while low < high {
                    let mid = (low + high) / 2
                    if pairs[tails[mid]].1 < pairs[i].1 { low = mid + 1 } else { high = mid }
                }
                if low > 0 { previous[i] = tails[low - 1] }
                if low == tails.count { tails.append(i) } else { tails[low] = i }
            }
            if let last = tails.last {
                var anchors: [Int] = []
                var index = last
                while index >= 0 { anchors.append(index); index = previous[index] }
                var x = startA, y = startB
                for index in anchors.reversed() {
                    let (i, j) = pairs[index]
                    diff(x..<i, y..<j, depth: depth + 1)
                    edits.append(.same(i, j))
                    x = i + 1; y = j + 1
                }
                diff(x..<endA, y..<endB, depth: depth + 1)
            } else { myers(startA..<endA, startB..<endB) }
            for offset in 0..<(a.upperBound - endA) {
                edits.append(.same(endA + offset, endB + offset))
            }
        }
        diff(left.indices, right.indices, depth: 0)
        guard !cancelled() else { return nil }
        var rows: [Row] = []
        var changes: [Range<Int>] = []
        var removals: [Int] = [], additions: [Int] = []
        func flush() {
            guard !removals.isEmpty || !additions.isEmpty else { return }
            let start = rows.count
            for i in 0..<max(removals.count, additions.count) {
                let l = i < removals.count ? removals[i] : nil
                let r = i < additions.count ? additions[i] : nil
                rows.append(Row(left: l, right: r, kind: l == nil ? .added : (r == nil ? .removed : .changed)))
            }
            changes.append(start..<rows.count)
            removals.removeAll(keepingCapacity: true)
            additions.removeAll(keepingCapacity: true)
        }
        for edit in edits {
            switch edit {
            case .same(let l, let r): flush(); rows.append(Row(left: l, right: r, kind: .equal))
            case .remove(let l): removals.append(l)
            case .add(let r): additions.append(r)
            }
        }
        flush()
        return TabDiff(left: left, right: right, rows: rows, changes: changes, coarse: coarse)
    }

    /// Boundaries are grapheme-safe, including emoji and combining characters.
    static func changedRanges(_ left: String, _ right: String) -> (NSRange, NSRange) {
        let a = Array(left), b = Array(right)
        var prefix = 0
        while prefix < min(a.count, b.count) && a[prefix] == b[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < min(a.count, b.count) - prefix && a[a.count - suffix - 1] == b[b.count - suffix - 1] { suffix += 1 }
        func range(_ chars: [Character]) -> NSRange {
            let location = String(chars[..<prefix]).utf16.count
            let length = String(chars[prefix..<(chars.count - suffix)]).utf16.count
            return NSRange(location: location, length: length)
        }
        return (range(a), range(b))
    }
}
