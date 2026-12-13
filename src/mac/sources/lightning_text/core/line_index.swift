import Foundation

/// Sorted array of line start offsets (UTF-16). Patched incrementally on edit.
struct LineIndex {
    private(set) var starts: [Int] = [0]

    var lineCount: Int { starts.count }

    init() {}

    init?(plainASCII bytes: Data) {
        var positions = [0]
        positions.reserveCapacity(max(16, bytes.count / 100))
        let valid = bytes.withUnsafeBytes { raw -> Bool in
            let input = raw.bindMemory(to: UInt8.self)
            for i in input.indices {
                let b = input[i]
                if b == 10 { positions.append(i + 1) }
                else if b >= 127 || (b < 32 && b != 9 && b != 12) { return false }
            }
            return true
        }
        guard valid else { return nil }
        starts = positions
    }

    init(units: [UInt16]) {
        rebuild(units: units)
    }

    mutating func rebuild(units: [UInt16]) {
        var s: [Int] = [0]
        s.reserveCapacity(max(16, units.count / 40))
        var i = 0
        while i < units.count {
            if units[i] == 10 { s.append(i + 1) }
            i += 1
        }
        // A trailing newline means there is an empty last line, which the
        // index already represents (start == count).
        starts = s
    }

    func start(ofLine line: Int) -> Int {
        if line <= 0 { return 0 }
        if line >= starts.count { return starts[starts.count - 1] }
        return starts[line]
    }

    /// Index of the line containing `offset`.
    func lineIndex(for offset: Int) -> Int {
        var lo = 0
        var hi = starts.count - 1
        if offset <= 0 { return 0 }
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if starts[mid] <= offset { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }

    /// Patch the index after `removed` units at `offset` were replaced by `inserted`.
    mutating func adjust(offset: Int, removed: Int, inserted: [UInt16]) {
        let firstLine = lineIndex(for: offset)
        let delta = inserted.count - removed
        if lineIndex(for: offset + removed) == firstLine, !inserted.contains(10) {
            if delta != 0 {
                starts.withUnsafeMutableBufferPointer { positions in
                    for index in (firstLine + 1)..<positions.count { positions[index] += delta }
                }
            }
            return
        }
        var rebuilt: [Int] = []
        rebuilt.reserveCapacity(starts.count + 8)
        rebuilt.append(contentsOf: starts[0...firstLine])

        if !inserted.isEmpty {
            for (i, u) in inserted.enumerated() where u == 10 {
                rebuilt.append(offset + i + 1)
            }
        }

        let cutoff = offset + removed
        var j = firstLine + 1
        while j < starts.count && starts[j] <= cutoff { j += 1 }
        while j < starts.count {
            rebuilt.append(starts[j] + delta)
            j += 1
        }
        starts = rebuilt
    }
}
