import Foundation

/// Byte offsets are independent of the text editor's UTF-16 selections.
final class BinaryBuffer {
    private struct Edit {
        let offset: Int
        let removed: Data
        let inserted: Data
        let before: Selection
        let after: Selection
        let oldRevision: Int
        let newRevision: Int
    }

    private(set) var data: Data
    private(set) var selection = Selection.caret(0)
    private(set) var lowNibble = false
    var ascii = false { didSet { lowNibble = false } }
    var inserting = false { didSet { lowNibble = false } }
    private var history: [Edit] = []
    private var future: [Edit] = []
    private var revision = 0
    private var nextRevision = 1
    private var savedRevision: Int
    private var pendingRevision: Int?

    init(data: Data, dirty: Bool = false) {
        // Files can arrive as read-only mappings. Own mutable, zero-based
        // storage before the first in-place overwrite.
        self.data = data.withUnsafeBytes { Data($0) }
        savedRevision = dirty ? -1 : 0
    }

    var onEdit: (() -> Void)?
    var canUndo: Bool { !history.isEmpty }
    var canRedo: Bool { !future.isEmpty }
    var historyRevision: Int { revision }
    func discardRedo() { future.removeAll() }
    var isDirty: Bool { revision != savedRevision }
    var range: Range<Int> { selection.start..<selection.end }
    var offset: Int { selection.isEmpty ? selection.head : selection.start }

    func markSaved() {
        savedRevision = revision
        pendingRevision = nil
    }

    func select(_ value: Selection) {
        func valid(_ offset: Int) -> Int { min(data.count, max(0, offset)) }
        selection = Selection(valid(value.anchor), valid(value.head))
        lowNibble = false
        pendingRevision = nil
    }

    func move(to offset: Int, extend: Bool = false) {
        select(extend ? Selection(selection.anchor, offset) : .caret(offset))
    }

    func replace(_ range: Range<Int>, with bytes: Data, caret: Int? = nil) {
        guard range.lowerBound >= 0, range.upperBound <= data.count else { return }
        let before = selection
        let removed = data.subdata(in: range)
        let after = Selection.caret(caret ?? range.lowerBound + bytes.count)
        if removed != bytes {
            data.replaceSubrange(range, with: bytes)
            history.append(Edit(offset: range.lowerBound, removed: removed, inserted: bytes,
                                before: before, after: after, oldRevision: revision, newRevision: nextRevision))
            if history.count > 500 { history.removeFirst() }
            future.removeAll()
            revision = nextRevision
            nextRevision += 1
            onEdit?()
        }
        select(after)
    }

    func write(_ bytes: Data) {
        guard !bytes.isEmpty else { return }
        let end = inserting ? offset : min(data.count, offset + bytes.count)
        replace(selection.isEmpty ? offset..<end : range, with: bytes)
    }

    func typeHex(_ digit: UInt8) {
        guard digit < 16 else { return }
        let start = offset
        if lowNibble && start < data.count {
            let byte = (data[start] & 0xF0) | digit
            // Both digits form one undo step, except across a save boundary.
            if pendingRevision == revision, let edit = history.popLast() {
                data.replaceSubrange(start..<(start + 1), with: edit.removed)
                revision = edit.oldRevision
                selection = edit.before
                replace(start..<(start + edit.removed.count), with: Data([byte]))
            } else {
                replace(start..<(start + 1), with: Data([byte]))
            }
        } else {
            let overwrite = !inserting && selection.isEmpty && start < data.count
            let byte = digit << 4 | (overwrite ? data[start] & 0x0F : 0)
            let previous = revision
            replace(overwrite ? start..<(start + 1) : range, with: Data([byte]), caret: start)
            lowNibble = true
            pendingRevision = previous == revision ? nil : revision
        }
    }

    func delete(backward: Bool) {
        if !selection.isEmpty {
            replace(range, with: Data())
        } else if backward && lowNibble {
            if pendingRevision == revision { undo() }
            else { select(selection) }
        } else if backward && offset > 0 {
            replace((offset - 1)..<offset, with: Data())
        } else if !backward && offset < data.count {
            replace(offset..<(offset + 1), with: Data())
        }
    }

    func undo() {
        lowNibble = false
        pendingRevision = nil
        guard let edit = history.popLast() else { return }
        data.replaceSubrange(edit.offset..<(edit.offset + edit.inserted.count), with: edit.removed)
        revision = edit.oldRevision
        select(edit.before)
        future.append(edit)
    }

    func redo() {
        guard let edit = future.popLast() else { return }
        data.replaceSubrange(edit.offset..<(edit.offset + edit.removed.count), with: edit.inserted)
        revision = edit.newRevision
        select(edit.after)
        history.append(edit)
    }

    static func parse(_ input: String, ascii: Bool) -> Data? {
        if ascii { return input.data(using: .ascii) }
        var result = Data()
        var high: UInt8?
        for char in input.utf8 {
            let value: UInt8
            switch char {
            case 9, 10, 13, 32: continue
            case 48...57: value = char - 48
            case 65...70: value = char - 55
            case 97...102: value = char - 87
            default: return nil
            }
            if let first = high {
                result.append(first << 4 | value)
                high = nil
            } else {
                high = value
            }
        }
        return high == nil ? result : nil
    }

    @discardableResult
    func find(_ needle: Data, backwards: Bool = false) -> Bool {
        guard !needle.isEmpty else { return false }
        let options: Data.SearchOptions = backwards ? [.backwards] : []
        let search = backwards ? 0..<selection.start : selection.end..<data.count
        guard let hit = data.range(of: needle, options: options, in: search)
                ?? data.range(of: needle, options: options) else { return false }
        select(Selection(hit.lowerBound, hit.upperBound))
        return true
    }

    @discardableResult
    func replaceMatches(_ needle: Data, with bytes: Data, all: Bool) -> Int {
        guard !needle.isEmpty else { return 0 }
        if !all {
            guard data[range].elementsEqual(needle) || find(needle) else { return 0 }
            replace(range, with: bytes)
            return 1
        }
        var result = Data()
        var cursor = 0
        var count = 0
        var first = 0
        while let hit = data.range(of: needle, in: cursor..<data.count) {
            if count == 0 { first = hit.lowerBound }
            result.append(data[cursor..<hit.lowerBound])
            result.append(bytes)
            cursor = hit.upperBound
            count += 1
        }
        if count > 0 {
            result.append(data[cursor...])
            replace(0..<data.count, with: result, caret: first + bytes.count)
        }
        return count
    }
}
