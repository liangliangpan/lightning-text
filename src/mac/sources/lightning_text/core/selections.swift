import Foundation

struct Selection: Equatable, Codable {
    var anchor: Int
    var head: Int
    /// Horizontal goal (in points) used by vertical movement through tabs/wrapped text.
    var goalX: CGFloat? = nil

    init(_ anchor: Int, _ head: Int, goalX: CGFloat? = nil) {
        self.anchor = anchor
        self.head = head
        self.goalX = goalX
    }

    static func caret(_ offset: Int) -> Selection { Selection(offset, offset) }

    var start: Int { min(anchor, head) }
    var end: Int { max(anchor, head) }
    var isEmpty: Bool { anchor == head }
    var length: Int { end - start }

    mutating func collapse(to offset: Int) {
        anchor = offset
        head = offset
        goalX = nil
    }
}

struct SelectionSet {
    private(set) var items: [Selection]
    private(set) var primaryIndex: Int

    init() {
        items = [Selection.caret(0)]
        primaryIndex = 0
    }

    init(_ items: [Selection], primary: Int = 0) {
        self.items = items.isEmpty ? [Selection.caret(0)] : items
        self.primaryIndex = min(max(0, primary), self.items.count - 1)
    }

    var primary: Selection { items[primaryIndex] }
    var count: Int { items.count }

    var isSingleCaret: Bool { items.count == 1 && items[0].isEmpty }
    var minOffset: Int { items.map(\.start).min() ?? 0 }
    var maxOffset: Int { items.map(\.end).max() ?? 0 }

    mutating func setPrimary(_ selection: Selection) {
        items = [selection]
        primaryIndex = 0
    }

    mutating func setMany(_ selections: [Selection], primary: Int? = nil) {
        guard !selections.isEmpty else { return }
        items = selections
        primaryIndex = primary ?? min(primaryIndex, selections.count - 1)
        normalize()
    }

    mutating func add(_ selection: Selection) {
        items.append(selection)
        primaryIndex = items.count - 1
        normalize(keepPrimaryNear: items.count - 1)
    }

    /// Sort, merge touching/overlapping ranges, keep the primary caret alive.
    mutating func normalize(keepPrimaryNear hint: Int? = nil) {
        guard items.count > 1 else {
            primaryIndex = 0
            return
        }
        let primaryOffset = items[min(primaryIndex, items.count - 1)].head
        items.sort { a, b in
            if a.start != b.start { return a.start < b.start }
            return a.end < b.end
        }
        var merged: [Selection] = []
        for sel in items {
            if let last = merged.last, sel.start <= last.end {
                // Overlapping: keep the union. If both are carets at the same
                // spot, drop the duplicate.
                if last.isEmpty && sel.isEmpty && last.start == sel.start { continue }
                var union = Selection(min(last.start, sel.start), max(last.end, sel.end))
                union.goalX = last.goalX
                merged[merged.count - 1] = union
            } else {
                merged.append(sel)
            }
        }
        items = merged
        if let idx = merged.firstIndex(where: { $0.head == primaryOffset && $0.anchor == primaryOffset }) {
            primaryIndex = idx
        } else if let idx = merged.firstIndex(where: { $0.end >= primaryOffset && $0.start <= primaryOffset }) {
            primaryIndex = idx
        } else {
            primaryIndex = min(primaryIndex, merged.count - 1)
        }
    }
}
