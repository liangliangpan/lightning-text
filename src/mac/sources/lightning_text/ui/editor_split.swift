import AppKit

/// The active tab still owns the menu, find panel and status bar. Track
/// actual responder changes, including keyboard focus and native text views.
final class EditorWindow: NSWindow {
    var didFocusEditor: ((NSView) -> Void)?

    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        let accepted = super.makeFirstResponder(responder)
        if accepted, let view = firstResponder as? NSView { didFocusEditor?(view) }
        return accepted
    }
}

/// A split has either two existing tabs or one document and a read-only
/// rendering of it. Keep tab identities stable across reordering.
final class EditorSplit {
    static let collapseThreshold: CGFloat = 60
    let divider = PaneDivider()
    var other: EditorTab?
    var activeOnRight: Bool
    var source: Document?
    let live: DocumentPreview?
    var sourceCollapsed = false

    init(left: EditorTab) {
        other = left
        activeOnRight = true
        source = nil
        live = nil
    }

    init(source: Document, live: DocumentPreview) {
        self.source = source
        self.live = live
        activeOnRight = false
    }

    func frames(in rect: NSRect, ratio: CGFloat) -> (NSRect, NSRect) {
        let width = max(0, rect.width - 7)
        let minimum = min(180, floor(width / 2))
        let leftMinimum = live == nil ? minimum : min(Self.collapseThreshold, minimum)
        let x = sourceCollapsed ? 0 : max(leftMinimum, min(width - minimum, round(width * ratio)))
        divider.frame = NSRect(x: x, y: 0, width: 7, height: rect.height)
        let left = NSRect(x: 0, y: 0, width: x, height: rect.height)
        let right = NSRect(x: x + 7, y: 0, width: width - x, height: rect.height)
        return activeOnRight ? (right, left) : (left, right)
    }
}

/// Tracks a vertical divider in its parent's coordinates. The sidebar and the
/// editor apply different limits, but must follow the same pointer sequence.
class ColumnDivider: NSView {
    private var grabOffset: CGFloat?
    private var lastDragX: CGFloat?
    private weak var trackingWindow: NSWindow?
    private var resizeCursor: NSCursor {
        if #available(macOS 15, *) { return .columnResize }
        return .resizeLeftRight
    }

    func drag(to x: CGFloat) {}
    func resetPosition() {}
    func finishDrag(cancelled: Bool) {}

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func resetCursorRects() { addCursorRect(bounds, cursor: resizeCursor) }

    override func mouseDown(with event: NSEvent) {
        cancelDrag()
        if event.clickCount == 2 {
            resetPosition()
            restoreCursor(at: event.locationInWindow)
            return
        }
        grabOffset = convert(event.locationInWindow, from: nil).x
        lastDragX = nil
        // Crossing an editor or hitting a width limit can put another view
        // under the pointer. Suspend only this window's cursor rects.
        if let window, window.areCursorRectsEnabled {
            trackingWindow = window
            window.disableCursorRects()
        }
        resizeCursor.set()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let grabOffset, let superview else { return }
        let x = superview.convert(event.locationInWindow, from: nil).x - grabOffset
        lastDragX = x
        drag(to: x)
        if NSCursor.current != resizeCursor { resizeCursor.set() }
    }

    override func mouseUp(with event: NSEvent) {
        guard let grabOffset else { return }
        self.grabOffset = nil
        // Mouse-up can carry a newer position. Skip plain clicks and avoid
        // laying out the panes twice when the last drag already reached it.
        if let lastDragX, let superview {
            let x = superview.convert(event.locationInWindow, from: nil).x - grabOffset
            if x != lastDragX { drag(to: x) }
        }
        finishDrag(cancelled: false)
        restoreCursor(at: event.locationInWindow)
    }

    func cancelDrag() {
        guard grabOffset != nil else { return }
        grabOffset = nil
        finishDrag(cancelled: true)
        restoreCursor(at: nil)
    }

    override func viewDidHide() {
        super.viewDidHide()
        cancelDrag()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow !== window { cancelDrag() }
        super.viewWillMove(toWindow: newWindow)
    }

    private func restoreCursor(at point: NSPoint?) {
        trackingWindow?.enableCursorRects()
        trackingWindow = nil
        if point != nil { superview?.layoutSubtreeIfNeeded() }
        window?.invalidateCursorRects(for: self)
        if let point, !isHiddenOrHasHiddenAncestor, bounds.contains(convert(point, from: nil)) {
            resizeCursor.set()
        } else {
            NSCursor.arrow.set()
        }
    }
}

final class PaneDivider: ColumnDivider {
    var move: ((CGFloat) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityRole(.splitter)
        setAccessibilityLabel(L("Resize Panes"))
    }
    required init?(coder: NSCoder) { fatalError() }
    override func resetPosition() { move?(0.5) }
    override func drag(to x: CGFloat) {
        guard let parent = superview else { return }
        move?(min(1, max(0, x / max(1, parent.bounds.width - bounds.width))))
    }

    override func draw(_ rect: NSRect) {
        Theme.shared.chromeColor("tabBarBackground").setFill()
        bounds.fill()
        Theme.shared.chromeColor("tabInactiveForeground").withAlphaComponent(0.65).setFill()
        NSBezierPath(roundedRect: NSRect(x: bounds.midX - 1, y: bounds.midY - 15, width: 2, height: 30),
                     xRadius: 1, yRadius: 1).fill()
    }
}
