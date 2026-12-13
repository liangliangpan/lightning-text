import Foundation

/// Keep AppKit's text undo grouping, while routing menu and keyboard requests
/// through the document when earlier edits belong to another editing mode.
final class EditorUndoManager: UndoManager {
    var onUndo: (() -> Void)?
    var onRedo: (() -> Void)?
    var undoAvailable: (() -> Bool)?
    var redoAvailable: (() -> Bool)?
    var localCanUndo: Bool { super.canUndo }
    var localCanRedo: Bool { super.canRedo }
    override var canUndo: Bool { undoAvailable?() ?? super.canUndo }
    override var canRedo: Bool { redoAvailable?() ?? super.canRedo }
    override func undo() { if let onUndo { onUndo() } else { super.undo() } }
    override func redo() { if let onRedo { onRedo() } else { super.redo() } }
    func undoLocal() { super.undo() }
    func redoLocal() { super.redo() }
}
