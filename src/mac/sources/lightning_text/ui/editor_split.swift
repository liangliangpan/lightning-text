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

/// Tracks a divider under the pointer. The sidebar, console and
/// editor apply different limits, but follow the same pointer sequence.
class ResizeDivider: NSView {
    // An exit can arrive after another divider with the same cursor
    // has already received its cursor update.
    private static weak var hovered: ResizeDivider?
    private var grabOffset: CGFloat?
    private var lastDragPosition: CGFloat?
    private weak var trackingWindow: NSWindow?
    var resizesHeight: Bool { false }
    private var resizeCursor: NSCursor {
        if resizesHeight {
            if #available(macOS 15, *) { return .rowResize }
            return .resizeUpDown
        }
        if #available(macOS 15, *) { return .columnResize }
        return .resizeLeftRight
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow,
            .cursorUpdate, .mouseEnteredAndExited], owner: self))
    }
    required init?(coder: NSCoder) { fatalError() }

    // The console is anchored at the bottom, so its height grows with window Y.
    private func position(_ point: NSPoint, in parent: NSView) -> CGFloat {
        resizesHeight ? point.y : parent.convert(point, from: nil).x
    }

    func drag(to position: CGFloat) {}
    func resetPosition() {}
    func finishDrag(cancelled: Bool) {}

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func cursorUpdate(with event: NSEvent) {
        guard grabOffset == nil else { return }
        updateHover(at: event.locationInWindow)
    }

    override func mouseExited(with event: NSEvent) {
        if grabOffset == nil { endHover() }
    }

    private func updateHover(at point: NSPoint) {
        guard !isHiddenOrHasHiddenAncestor, visibleRect.contains(convert(point, from: nil)) else {
            endHover()
            return
        }
        ResizeDivider.hovered = self
        resizeCursor.set()
    }

    private func endHover() {
        guard ResizeDivider.hovered === self else { return }
        ResizeDivider.hovered = nil
        // A text field or a link may already have selected its own cursor.
        if NSCursor.current == resizeCursor { NSCursor.arrow.set() }
    }

    override func mouseDown(with event: NSEvent) {
        guard let superview else { return }
        if grabOffset != nil { cancelTracking() }
        ResizeDivider.hovered = self
        if event.clickCount == 2 {
            resetPosition()
            restoreCursor(at: event.locationInWindow)
            return
        }
        let initial = resizesHeight ? superview.bounds.height : frame.minX
        grabOffset = position(event.locationInWindow, in: superview) - initial
        lastDragPosition = nil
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
        let value = position(event.locationInWindow, in: superview) - grabOffset
        lastDragPosition = value
        drag(to: value)
        if NSCursor.current != resizeCursor { resizeCursor.set() }
    }

    override func mouseUp(with event: NSEvent) {
        guard let grabOffset else { return }
        self.grabOffset = nil
        // Mouse-up can carry a newer position. Skip plain clicks and avoid
        // laying out the panes twice when the last drag already reached it.
        if let lastDragPosition, let superview {
            let value = position(event.locationInWindow, in: superview) - grabOffset
            if value != lastDragPosition { drag(to: value) }
        }
        finishDrag(cancelled: false)
        restoreCursor(at: event.locationInWindow)
    }

    func cancelTracking() {
        guard grabOffset != nil else { endHover(); return }
        grabOffset = nil
        finishDrag(cancelled: true)
        restoreCursor(at: nil)
    }

    override func viewDidHide() {
        super.viewDidHide()
        cancelTracking()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow !== window { cancelTracking() }
        super.viewWillMove(toWindow: newWindow)
    }

    private func restoreCursor(at point: NSPoint?) {
        trackingWindow?.enableCursorRects()
        trackingWindow = nil
        guard let point else { endHover(); return }
        superview?.layoutSubtreeIfNeeded()
        updateHover(at: point)
    }
}

final class PaneDivider: ResizeDivider {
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
