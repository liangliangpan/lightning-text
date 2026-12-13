import Foundation

struct TextEdit {
    var offset: Int
    var removed: [UInt16]
    var inserted: [UInt16]
    var removedLength: Int { removed.count }
    var insertedLength: Int { inserted.count }
}

struct UndoGroup {
    var revisionBefore: Int
    var revisionAfter: Int
    var edits: [TextEdit] = []
    var selectionBefore: SelectionSet = SelectionSet()
    var selectionAfter: SelectionSet = SelectionSet()
    var timestamp: TimeInterval = 0
    var kind: Kind = .other

    enum Kind { case typing, deletion, other }
}

final class UndoLog {
    private(set) var undoStack: [UndoGroup] = []
    private(set) var redoStack: [UndoGroup] = []
    private var open: UndoGroup?
    private let limit = 500

    private(set) var revision = 0
    private var nextRevision = 1

    func beginGroup(selection: SelectionSet, kind: UndoGroup.Kind, range: Range<Int>?) {
        let now = Date().timeIntervalSince1970
        if let range, let group = open, group.kind == kind,
           now - group.timestamp < 0.7, let last = group.edits.last {
            let typing = kind == .typing && range.isEmpty && range.lowerBound == last.offset + last.insertedLength
            let deleting = kind == .deletion && last.inserted.isEmpty &&
                (range.upperBound == last.offset || range.lowerBound == last.offset)
            if typing || deleting {
                open?.timestamp = now
                return
            }
        }
        finishGroup(with: selection)
        open = UndoGroup(revisionBefore: revision, revisionAfter: nextRevision,
                         selectionBefore: selection, timestamp: now, kind: kind)
        revision = nextRevision
        nextRevision += 1
        redoStack.removeAll()
    }

    func append(_ edit: TextEdit) {
        open?.edits.append(edit)
    }

    func closeGroup() {
        guard var group = open else { return }
        open = nil
        guard !group.edits.isEmpty else { return }
        group.timestamp = Date().timeIntervalSince1970
        undoStack.append(group)
        if undoStack.count > limit { undoStack.removeFirst(undoStack.count - limit) }
        redoStack.removeAll()
    }

    func finishGroup(with selection: SelectionSet) {
        open?.selectionAfter = selection
        closeGroup()
    }

    func popUndo() -> UndoGroup? {
        closeGroup()
        guard let group = undoStack.popLast() else { return nil }
        redoStack.append(group)
        revision = group.revisionBefore
        return group
    }

    func popRedo() -> UndoGroup? {
        closeGroup()
        guard let group = redoStack.popLast() else { return nil }
        undoStack.append(group)
        revision = group.revisionAfter
        return group
    }

    var canUndo: Bool { !undoStack.isEmpty || !(open?.edits.isEmpty ?? true) }
    var canRedo: Bool { !redoStack.isEmpty }

    func discardRedo() { redoStack.removeAll() }

    func removeAll() {
        undoStack.removeAll()
        redoStack.removeAll()
        open = nil
    }
}
