import AppKit

/// Keep an ordinary button action for keyboard and accessibility activation.
/// Track left clicks separately so a hold can turn into a drag without opening a tab.
final class PluginIconButton: NSButton {
    private static let holdDuration: TimeInterval = 3
    private var press: NSEvent?
    private var timer: Timer?
    private var preview: NSImageView?
    private var slots: [NSRect] = []
    private var bar: TabBarView? { superview as? TabBarView }
    private var icons: [PluginIconButton] { bar?.creationButtons.compactMap { $0 as? PluginIconButton } ?? [] }

    func observeAI() {
        NotificationCenter.default.addObserver(self, selector: #selector(refreshActivity),
                                               name: AIWorkspace.activityChanged, object: nil)
    }

    @objc private func refreshActivity() { needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard identifier?.rawValue == PluginLibrary.aiID, let color = AIWorkspace.activity else { return }
        color.setFill()
        NSBezierPath(ovalIn: NSRect(x: bounds.maxX - 7, y: isFlipped ? 2 : bounds.maxY - 7, width: 5, height: 5)).fill()
    }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func rightMouseDown(with event: NSEvent) {
        cancelPress()
        if let menu = menu(for: event) { NSMenu.popUpContextMenu(menu, with: event, for: self) }
    }

    override func mouseDown(with event: NSEvent) {
        cancelPress()
        guard isEnabled else { return }
        if event.modifierFlags.contains(.control) { rightMouseDown(with: event); return }
        press = event
        highlight(true)
        NotificationCenter.default.addObserver(self, selector: #selector(cancelPress),
                                               name: NSWindow.didResignKeyNotification, object: window)
        let timer = Timer(timeInterval: Self.holdDuration, repeats: false) { [weak self] _ in self?.beginMove() }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func beginMove() {
        guard let bar, let press, preview == nil else { return }
        let buttons = icons
        guard buttons.count > 1 else { cancelPress(); return }
        slots = buttons.map(\.frame)
        highlight(false)
        let ghost = NSImageView(frame: frame)
        ghost.image = image
        ghost.symbolConfiguration = symbolConfiguration
        ghost.contentTintColor = contentTintColor
        ghost.wantsLayer = true
        ghost.layer?.backgroundColor = Theme.shared.chromeColor("accent").withAlphaComponent(0.35).cgColor
        ghost.layer?.cornerRadius = 6
        bar.addSubview(ghost, positioned: .above, relativeTo: nil)
        preview = ghost
        alphaValue = 0
        NSCursor.closedHand.push()
        _ = placement(for: press)
    }

    /// Shift neighbours in memory only. The original button frames define
    /// stable drop targets, even after the pointer crosses multiple slots.
    private func placement(for event: NSEvent) -> [String]? {
        let buttons = icons
        guard let bar, let first = slots.first, let last = slots.last,
              buttons.count == slots.count, let source = buttons.firstIndex(of: self) else { return nil }
        let point = bar.convert(event.locationInWindow, from: nil)
        let inside = first.union(last).insetBy(dx: 0, dy: -10).contains(point)
        let target = inside ? slots.firstIndex(where: { point.x < $0.maxX }) ?? source : source
        var order = buttons
        order.remove(at: source)
        order.insert(self, at: target)
        for (button, slot) in zip(order, slots) where button !== self { button.frame = slot }
        let x = min(last.minX, max(first.minX, point.x - first.width / 2))
        preview?.frame.origin.x = inside ? x : slots[source].minX
        preview?.alphaValue = inside ? 1 : 0.5
        guard target != source else { return nil }
        return order.compactMap { $0.identifier?.rawValue }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let press else { return }
        if preview == nil && event.timestamp - press.timestamp >= Self.holdDuration { beginMove() }
        if preview != nil {
            _ = placement(for: event)
        } else {
            let start = press.locationInWindow, now = event.locationInWindow
            if hypot(now.x - start.x, now.y - start.y) > 5 { cancelPress() }
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard let press else { return }
        let click = preview == nil && event.timestamp - press.timestamp < Self.holdDuration &&
            bounds.contains(convert(event.locationInWindow, from: nil))
        let order = preview == nil ? nil : placement(for: event)
        cancelPress()
        if let order { bar?.commitIconOrder(order) }
        else if click { sendAction(action, to: target) }
    }

    @objc func cancelPress() {
        guard press != nil else { return }
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: window)
        timer?.invalidate()
        timer = nil
        press = nil
        highlight(false)
        guard let preview else { return }
        preview.removeFromSuperview()
        self.preview = nil
        alphaValue = 1
        for (button, slot) in zip(icons, slots) { button.frame = slot }
        slots.removeAll()
        NSCursor.pop()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        cancelPress()
        super.viewWillMove(toWindow: newWindow)
    }
}
