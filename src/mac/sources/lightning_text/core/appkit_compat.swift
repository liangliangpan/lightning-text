import AppKit

extension NSView {
    /// Clip subviews to this view's bounds. `NSView.clipsToBounds` requires
    /// macOS 14; layer masking provides the same result on older systems.
    func applyBoundsClipping() {
        wantsLayer = true
        layer?.masksToBounds = true
    }
}
