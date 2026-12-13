import AppKit

/// AppKit handles inline attachment layout, selection, IME and rich text undo.
final class RichTextView: NSTextView, NSTextViewDelegate {
    private weak var document: Document?
    private weak var host: EditorHost?
    private let pasteboard: NSPasteboard
    private let history: EditorUndoManager
    private var previewWidth: CGFloat = 0
    override var undoManager: UndoManager? { history }

    init(buffer: RichTextBuffer, document: Document, host: EditorHost, pasteboard: NSPasteboard) {
        self.pasteboard = pasteboard
        self.history = buffer.history
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 800, height: CGFloat.greatestFiniteMagnitude))
        buffer.storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        super.init(frame: NSRect(x: 0, y: 0, width: 800, height: 500), textContainer: container)
        self.document = document
        self.host = host
        isRichText = true
        importsGraphics = true
        allowsUndo = true
        usesFindBar = true
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        backgroundColor = Theme.shared.color("background")
        insertionPointColor = Theme.shared.color("caret")
        minSize = .zero
        maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        isVerticallyResizable = true
        isHorizontallyResizable = false
        autoresizingMask = [.width]
        textContainerInset = NSSize(width: 12, height: 6)
        container.widthTracksTextView = true
        typingAttributes = RichTextBuffer.textAttributes
        delegate = self
        applySettings()
        NotificationCenter.default.addObserver(self, selector: #selector(applySettings), name: .lightningTextSettingsChanged, object: nil)
        history.onUndo = { [weak host] in host?.undo(nil) }
        history.onRedo = { [weak host] in host?.redo(nil) }
        history.undoAvailable = { [weak document] in document?.canUndoContent ?? false }
        history.redoAvailable = { [weak document] in document?.canRedoContent ?? false }
    }

    required init?(coder: NSCoder) { fatalError() }
    deinit { NotificationCenter.default.removeObserver(self) }

    @objc func applySettings() {
        backgroundColor = Theme.shared.color("background")
        insertionPointColor = Theme.shared.color("caret")
        selectedTextAttributes = [.backgroundColor: Theme.shared.color("selection"),
                                  .foregroundColor: Theme.shared.color("selectionForeground")]
        enclosingScrollView?.backgroundColor = backgroundColor
        typingAttributes = RichTextBuffer.textAttributes
        if let storage = textStorage {
            storage.addAttributes(RichTextBuffer.textAttributes, range: NSRange(location: 0, length: storage.length))
        }
        needsDisplay = true
    }

    func clearFindHighlights() {
        let range = NSRange(location: 0, length: textStorage?.length ?? 0)
        layoutManager?.removeTemporaryAttribute(.backgroundColor, forCharacterRange: range)
        layoutManager?.removeTemporaryAttribute(.foregroundColor, forCharacterRange: range)
    }

    func showFindHighlights(_ matches: [NSRange]) {
        let selected = selectedRange()
        let theme = Theme.shared
        for range in matches where range.length > 0 {
            let current = range == selected
            layoutManager?.addTemporaryAttributes([
                .backgroundColor: theme.color(current ? "findCurrentBackground" : "findMatchBackground"),
                .foregroundColor: theme.color(current ? "findCurrentForeground" : "findHighlightForeground")
            ], forCharacterRange: range)
        }
    }

    func textDidChange(_ notification: Notification) {
        if let document {
            document.contentWasEdited()
            host?.documentDidChangeText(document)
        }
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        if let document { host?.documentDidChangeSelection(document) }
    }

    // Scale the attachment cell only. The embedded file retains its pixels.
    func fitImages(force: Bool = false) {
        guard let storage = textStorage, let scroll = enclosingScrollView else { return }
        let viewport = scroll.contentSize
        guard viewport.width > 0 else { return }
        if frame.width != viewport.width {
            setFrameSize(NSSize(width: viewport.width, height: max(frame.height, viewport.height)))
        }
        let width = min(800, max(80, scroll.contentSize.width - textContainerInset.width * 2 - 16))
        guard force || width != previewWidth else { return }
        previewWidth = width
        let range = NSRange(location: 0, length: storage.length)
        storage.enumerateAttribute(.attachment, in: range) { value, range, _ in
            guard let attachment = value as? NSTextAttachment,
                  let data = attachment.fileWrapper?.regularFileContents,
                  let image = NSImage(data: data), image.size.width > 0, image.size.height > 0 else { return }
            let scale = min(1, width / image.size.width, 540 / image.size.height)
            image.size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
            attachment.attachmentCell = NSTextAttachmentCell(imageCell: image)
            self.layoutManager?.invalidateLayout(forCharacterRange: range, actualCharacterRange: nil)
        }
        needsDisplay = true
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event)
        func localize(_ menu: NSMenu) {
            for item in menu.items {
                item.title = L(item.title)
                if let submenu = item.submenu { localize(submenu) }
            }
        }
        if let menu { localize(menu) }
        return menu
    }

    override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(paste(_:)) {
            return isEditable && pasteboard.availableType(from: RichTextBuffer.pasteTypes) != nil
        }
        return super.validateMenuItem(item)
    }

    override func paste(_ sender: Any?) {
        if let content = RichTextBuffer.image(from: pasteboard) {
            insertContent(content)
        } else if let text = RichTextBuffer.plainText(from: pasteboard), !text.isEmpty {
            insertContent(NSAttributedString(string: Document.normalizeNewlines(text), attributes: RichTextBuffer.textAttributes))
        }
    }

    func insertContent(_ content: NSAttributedString, replacing selections: [NSValue]? = nil) {
        guard let storage = textStorage else { return }
        // NSTextView collapses multiple zero-length selections when focused.
        // Use the original editor's ranges for the first image paste.
        let ranges = selections ?? selectedRanges
        breakUndoCoalescing()
        guard shouldChangeText(inRanges: ranges, replacementStrings: Array(repeating: content.string, count: ranges.count)) else { return }
        storage.beginEditing()
        for value in ranges.reversed() {
            storage.replaceCharacters(in: value.rangeValue, with: content)
        }
        storage.endEditing()
        var shift = 0
        selectedRanges = ranges.map { value in
            let range = value.rangeValue
            let position = range.location + shift + content.length
            shift += content.length - range.length
            return NSValue(range: NSRange(location: position, length: 0))
        }
        typingAttributes = RichTextBuffer.textAttributes
        didChangeText()
        breakUndoCoalescing()
        fitImages(force: true)
        scrollRangeToVisible(selectedRange())
    }

    func replaceSearchResults(_ edits: [Document.EditRequest]) {
        guard let storage = textStorage else { return }
        let ranges = edits.map { NSValue(range: NSRange(location: $0.range.lowerBound, length: $0.range.count)) }
        let strings = edits.map { String(decoding: $0.units, as: UTF16.self) }
        breakUndoCoalescing()
        guard shouldChangeText(inRanges: ranges, replacementStrings: strings) else { return }
        storage.beginEditing()
        for (range, string) in zip(ranges, strings).reversed() {
            storage.replaceCharacters(in: range.rangeValue, with: NSAttributedString(string: string, attributes: RichTextBuffer.textAttributes))
        }
        storage.endEditing()
        didChangeText()
        breakUndoCoalescing()
        fitImages(force: true)
    }

    func find(_ action: NSTextFinder.Action) {
        let item = NSMenuItem()
        item.tag = action.rawValue
        performTextFinderAction(item)
    }
}
