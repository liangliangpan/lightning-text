import AppKit

/// An invisible titlebar target that remains available when tabs overflow.
final class WindowDragView: NSView {
    var onDragForTesting: (() -> Void)?
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    // This strip is also the remaining blank tab-bar space when tabs overflow.
    override func menu(for event: NSEvent) -> NSMenu? { superview?.menu(for: event) }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            if let menu = menu(for: event) { NSMenu.popUpContextMenu(menu, with: event, for: self) }
            return
        }
        handleTitleBarClick(event)
    }

    func handleTitleBarClick(_ event: NSEvent) {
        if event.clickCount == 2 {
            if let window, !window.styleMask.contains(.fullScreen) { window.performZoom(nil) }
        } else if let onDragForTesting {
            onDragForTesting()
        } else {
            window?.performDrag(with: event)
        }
    }
}
