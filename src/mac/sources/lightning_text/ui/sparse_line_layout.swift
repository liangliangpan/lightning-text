import AppKit

/// Lazy horizontal geometry. Keep one checkpoint per 1,024 UTF-16 columns
/// and at most four detailed blocks, even for a multi-megabyte physical line.
final class SparseLineLayout {
    static let blockSize = 1024
    let length: Int
    let graphemeRange: (Int) -> Range<Int>
    private let measure: (Range<Int>, CGFloat) -> [CGFloat]
    private var checkpoints: [CGFloat] = [0]
    private var blocks: [Int: [CGFloat]] = [:]

    init(length: Int, graphemeRange: @escaping (Int) -> Range<Int>, measure: @escaping (Range<Int>, CGFloat) -> [CGFloat]) {
        self.length = length
        self.graphemeRange = graphemeRange
        self.measure = measure
    }

    var cachedPositions: Int { checkpoints.count + blocks.values.reduce(0) { $0 + $1.count } }

    private func block(_ index: Int) -> [CGFloat] {
        if let cached = blocks[index] { return cached }
        let start = index * Self.blockSize
        let values = measure(start..<min(length, start + Self.blockSize), checkpoints[index])
        if blocks.count >= 4 { blocks.removeAll(keepingCapacity: true) }
        blocks[index] = values
        return values
    }

    private func extend() {
        let index = checkpoints.count - 1
        checkpoints.append(block(index).last ?? checkpoints[index])
    }

    func x(at column: Int) -> CGFloat {
        let column = min(length, max(0, column))
        let index = column / Self.blockSize
        while checkpoints.count <= index { extend() }
        if column % Self.blockSize == 0 { return checkpoints[index] }
        return block(index)[column % Self.blockSize]
    }

    func column(at target: CGFloat, nearest: Bool = true) -> Int {
        let target = max(0, target)
        while (checkpoints.count - 1) * Self.blockSize < length,
              checkpoints.last! <= target { extend() }
        var low = 0, high = checkpoints.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if checkpoints[mid] <= target { low = mid } else { high = mid - 1 }
        }
        let index = low
        if index * Self.blockSize >= length { return length }
        let offsets = block(index)
        low = 0; high = offsets.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if offsets[mid] <= target { low = mid } else { high = mid - 1 }
        }
        if nearest, low + 1 < offsets.count, offsets[low + 1] - target < target - offsets[low] { low += 1 }
        return min(length, index * Self.blockSize + low)
    }
}
