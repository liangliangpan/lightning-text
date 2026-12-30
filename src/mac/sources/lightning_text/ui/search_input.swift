import AppKit

final class SearchTextView: NSTextView {
    var onKey: ((NSEvent) -> Bool)?
    var focusChanged: ((Bool) -> Void)?
    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        focusChanged?(true)
        return true
    }
    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        focusChanged?(false)
        return true
    }
    private let history = UndoManager()
    override var undoManager: UndoManager? { history }
    var placeholder = "" { didSet { needsDisplay = true } }
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if string.isEmpty {
            placeholder.draw(at: textContainerOrigin, withAttributes: [
                .font: font ?? NSFont.systemFont(ofSize: 12),
                .foregroundColor: Theme.shared.chromeColor("panelForeground").withAlphaComponent(0.65)
            ])
        }
    }
    override func keyDown(with event: NSEvent) {
        if !hasMarkedText(), onKey?(event) == true { return }
        super.keyDown(with: event)
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self, !hasMarkedText(), onKey?(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }
}

/// A real multiline editor, rather than a single-line field with escaped text.
final class SearchInput: NSScrollView, NSTextViewDelegate {
    let textView = SearchTextView()
    var shiftReturnInsertsNewline = false
    var onChange: (() -> Void)?
    var onCommand: ((NSEvent) -> Bool)?
    var history: () -> [String] = { [] }
    private var historyIndex = -1
    private var pending = ""
    var placeholderAttributedString: NSAttributedString? { didSet { textView.placeholder = placeholderAttributedString?.string ?? "" } }
    var stringValue: String {
        get { textView.string }
        set { textView.string = newValue; historyIndex = -1 }
    }
    var inputHeight: CGFloat {
        let lines = min(4, stringValue.split(separator: "\n", maxSplits: 3, omittingEmptySubsequences: false).count)
        return CGFloat(max(1, lines)) * Theme.shared.uiLineHeight + 12
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        drawsBackground = true
        hasVerticalScroller = true
        autohidesScrollers = true
        borderType = .noBorder
        textView.isRichText = false
        textView.allowsUndo = true
        textView.textContainerInset = NSSize(width: 6, height: 6)
        textView.textContainer?.lineFragmentPadding = 0
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: 300, height: CGFloat.greatestFiniteMagnitude)
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.delegate = self
        documentView = textView
        NotificationCenter.default.addObserver(self, selector: #selector(applyTheme), name: .lightningTextSettingsChanged, object: nil)
        applyTheme()
        textView.onKey = { [weak self] event in self?.handle(event) ?? false }
    }

    required init?(coder: NSCoder) { fatalError() }
    deinit { NotificationCenter.default.removeObserver(self) }
    @objc private func applyTheme() {
        textView.font = .monospacedSystemFont(ofSize: Theme.shared.uiFont.pointSize, weight: .regular)
        backgroundColor = Theme.shared.chromeColor("panelFieldBackground")
        textView.backgroundColor = backgroundColor
        let foreground = Theme.shared.chromeColor("panelForeground")
        textView.textColor = foreground
        textView.insertionPointColor = foreground
        textView.selectedTextAttributes = [.backgroundColor: Theme.shared.color("selection"),
                                          .foregroundColor: Theme.shared.color("selectionForeground")]
    }

    override var acceptsFirstResponder: Bool { true }
    override func becomeFirstResponder() -> Bool { window?.makeFirstResponder(textView) ?? false }
    func currentEditor() -> NSText? { textView }
    func focus() { window?.makeFirstResponder(textView); textView.selectAll(nil) }
    func textDidChange(_ notification: Notification) { historyIndex = -1; onChange?() }

    func handle(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let isReturn = event.keyCode == 36 || event.keyCode == 76
        if isReturn && (flags == .control || (flags == .shift && shiftReturnInsertsNewline)) {
            textView.insertText("\n", replacementRange: textView.selectedRange())
            return true
        }
        if event.keyCode == 48, flags.isEmpty || flags == .shift {
            if flags == .shift { window?.selectPreviousKeyView(textView) }
            else { window?.selectNextKeyView(textView) }
            return true
        }
        // Up/Down recall history at the outer line; interior lines remain editable.
        let selection = textView.selectedRange()
        let ns = stringValue as NSString
        if (event.keyCode == 126 || event.keyCode == 125) && flags.isEmpty {
            let line = ns.lineRange(for: NSRange(location: min(selection.location, ns.length), length: 0))
            if historyIndex >= 0 || event.keyCode == 126 && line.location == 0 ||
                event.keyCode == 125 && NSMaxRange(line) >= ns.length {
                recall(previous: event.keyCode == 126)
                return true
            }
        }
        return onCommand?(event) ?? false
    }

    func recall(previous: Bool) {
        let values = history()
        guard !values.isEmpty else { return }
        if historyIndex < 0 { pending = stringValue }
        historyIndex = min(values.count - 1, max(-1, historyIndex + (previous ? 1 : -1)))
        textView.string = historyIndex < 0 ? pending : values[historyIndex]
        textView.setSelectedRange(NSRange(location: textView.string.utf16.count, length: 0))
        onChange?()
    }
}
