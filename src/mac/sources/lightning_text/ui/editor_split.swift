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

final class PaneDivider: NSView {
    var move: ((CGFloat) -> Void)?
    private var dragOffset: CGFloat = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityRole(.splitter)
        setAccessibilityLabel(L("Resize Panes"))
    }
    required init?(coder: NSCoder) { fatalError() }
    override var mouseDownCanMoveWindow: Bool { false }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
    override func mouseDown(with event: NSEvent) {
        dragOffset = convert(event.locationInWindow, from: nil).x
        if event.clickCount == 2 { move?(0.5) }
    }
    override func mouseDragged(with event: NSEvent) {
        guard let parent = superview else { return }
        let x = parent.convert(event.locationInWindow, from: nil).x - dragOffset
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
