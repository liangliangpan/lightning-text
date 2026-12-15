import AppKit

final class FindButton: NSButton {
    var isOn = false {
        didSet { state = isOn ? .on : .off; needsDisplay = true }
    }
    var isAction = false
    var symbol: String? {
        didSet {
            guard oldValue != symbol else { return }
            image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
            imagePosition = image == nil ? .noImage : .imageOnly
            if image == nil { title = L(title) }
        }
    }
    private var hovering = false { didSet { needsDisplay = true } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isBordered = false
        refusesFirstResponder = true
        symbolConfiguration = .init(pointSize: 12, weight: .semibold)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited],
                                       owner: self, userInfo: nil))
    }
    required init?(coder: NSCoder) { fatalError() }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func draw(_ dirtyRect: NSRect) {
        let theme = Theme.shared
        let foreground = theme.chromeColor("panelForeground")
        let accent = theme.chromeColor("accent")
        let fill = NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5)
        if isOn {
            accent.withAlphaComponent(hovering ? 0.25 : 0.16).setFill()
            fill.fill()
        } else if isAction || isHighlighted || hovering {
            foreground.withAlphaComponent(isHighlighted ? 0.24 : hovering ? 0.16 : 0.09).setFill()
            fill.fill()
        }
        if image != nil {
            super.draw(dirtyRect)
            return
        }
        let color = isOn ? accent : foreground.withAlphaComponent(isAction || hovering ? 1 : 0.85)
        let label = NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: theme.uiFont.pointSize, weight: isOn ? .semibold : .medium),
            .foregroundColor: color
        ])
        let size = label.size()
        label.draw(at: NSPoint(x: floor((bounds.width - size.width) / 2), y: floor((bounds.height - size.height) / 2)))
    }
}

/// The icon and history menu belong to the field, outside its scrollable text.
final class FindInputRow: NSView {
    let input = SearchInput()
    let history = NSPopUpButton()
    private let icon = NSImageView()
    private var focused = false
    var hasError = false { didSet { updateColors() } }

    init(symbol: String) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 6
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        icon.symbolConfiguration = .init(pointSize: 13, weight: .medium)
        history.pullsDown = true
        history.isBordered = false
        history.imagePosition = .imageOnly
        (history.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
        history.symbolConfiguration = .init(pointSize: 10, weight: .bold)
        for view in [icon, input, history] { addSubview(view) }
        input.textView.focusChanged = { [weak self] focused in
            self?.focused = focused
            self?.updateColors()
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    func updateColors() {
        let theme = Theme.shared
        let muted = theme.chromeColor("panelForeground").withAlphaComponent(0.7)
        let tint = hasError ? NSColor.systemRed : theme.chromeColor("accent")
        icon.contentTintColor = focused || hasError ? tint : muted
        history.contentTintColor = muted
        layer?.backgroundColor = theme.chromeColor("panelFieldBackground").cgColor
        layer?.borderWidth = focused ? 1.5 : 1
        layer?.borderColor = (focused || hasError ? tint : muted.withAlphaComponent(0.3)).cgColor
    }

    func setHistory(_ values: [String], title: String) {
        history.removeAllItems()
        history.addItem(withTitle: "")
        history.lastItem?.image = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)
        for (index, value) in values.enumerated() {
            let label = value.isEmpty ? "(empty)" : String(value.replacingOccurrences(of: "\n", with: " ↵ ").prefix(80))
            history.menu?.addItem(withTitle: label, action: nil, keyEquivalent: "")
            history.lastItem?.tag = index
        }
        history.toolTip = L(title)
        history.setAccessibilityLabel(history.toolTip)
    }

    var heightLimit: CGFloat = .greatestFiniteMagnitude
    var inputHeight: CGFloat { min(input.inputHeight + 4, heightLimit) }

    override func layout() {
        super.layout()
        icon.isHidden = bounds.width < 150
        let leading: CGFloat = icon.isHidden ? 4 : 25
        let center = bounds.height - floor((Theme.shared.uiLineHeight + 16) / 2)
        icon.frame = NSRect(x: 8, y: center - 10, width: 17, height: 19)
        history.frame = NSRect(x: bounds.width - 28, y: center - 15, width: 26, height: 29)
        input.frame = NSRect(x: leading, y: 2, width: max(1, history.frame.minX - leading), height: bounds.height - 4)
    }
}

protocol FindPanelDelegate: AnyObject {
    func findPanelDidChangeQuery(_ query: String, caseSensitive: Bool, regex: Bool, wholeWord: Bool)
    func findPanelNext()
    func findPanelPrevious()
    func findPanelSelectAll()
    func findPanelSetSelectionScope(_ enabled: Bool)
    func findPanelReplace(with replacement: String, all: Bool)
    func findPanelClose()
}

final class FindPanelView: NSView {
    weak var delegate: FindPanelDelegate?
    private let searchRow = FindInputRow(symbol: "magnifyingglass")
    private let replaceRow = FindInputRow(symbol: "arrow.triangle.swap")
    var searchField: SearchInput { searchRow.input }
    var replaceField: SearchInput { replaceRow.input }
    private let countLabel = NSTextField(labelWithString: "")
    private let caseButton = FindButton()
    private let regexButton = FindButton()
    private let wordButton = FindButton()
    private let selectionButton = FindButton()
    private let wrapButton = FindButton()
    private let preserveButton = FindButton()
    private let moreOptions = FindButton()
    private let asciiButton = FindButton()
    private let nextButton = FindButton()
    private let previousButton = FindButton()
    private let allButton = FindButton()
    private let closeButton = FindButton()
    private var searchHistory: NSPopUpButton { searchRow.history }
    private var replaceHistory: NSPopUpButton { replaceRow.history }
    private let replaceAllButton = FindButton()
    private let replaceOneButton = FindButton()
    private var binary = false
    private(set) var showingReplace = false
    var options: SearchOptions {
        get { SearchOptions(regex: regexButton.isOn, caseSensitive: caseButton.isOn, wholeWord: wordButton.isOn,
                            wrap: wrapButton.isOn, preserveCase: preserveButton.isOn) }
        set {
            regexButton.isOn = newValue.regex; caseButton.isOn = newValue.caseSensitive
            wordButton.isOn = newValue.wholeWord; wrapButton.isOn = newValue.wrap
            preserveButton.isOn = newValue.preserveCase
        }
    }
    var inSelection: Bool { selectionButton.isOn }
    var statusText: String { countLabel.stringValue }
    var query: String { searchField.stringValue }
    var caseSensitive: Bool { options.caseSensitive }
    var useRegex: Bool { options.regex }
    var wholeWord: Bool { options.wholeWord }
    var replacement: String { replaceField.stringValue }
    var findASCII: Bool { asciiButton.isOn }
    var byteQuery: Data? { BinaryBuffer.parse(query, ascii: findASCII) }
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        for row in [searchRow, replaceRow] {
            addSubview(row)
            let field = row.input
            field.onChange = { [weak self] in self?.notify() }
            field.onCommand = { [weak self] event in self?.handleKey(event) ?? false }
        }
        searchField.history = { SearchPreferences.shared.queries }
        replaceField.history = { SearchPreferences.shared.replacements }
        searchField.textView.nextKeyView = replaceField.textView
        replaceField.textView.nextKeyView = searchField.textView
        func button(_ button: FindButton, _ title: String, _ tip: String, _ action: Selector) {
            button.title = title; button.toolTip = tip; button.target = self; button.action = action
            addSubview(button)
        }
        button(caseButton, "Aa", "Case sensitive (⌥⌘C)", #selector(toggleCase))
        button(regexButton, ".*", "Regular expression (⌥⌘R)", #selector(toggleRegex))
        button(wordButton, "Word", "Whole word (⌥⌘W)", #selector(toggleWord))
        button(selectionButton, "Selection", "Find and replace only in the captured selections", #selector(toggleSelection))
        button(wrapButton, "Wrap", "Continue from the other end of the document", #selector(toggleWrap))
        button(preserveButton, "Preserve case", "Match the original capitalization (⌥⌘A)", #selector(togglePreserve))
        button(moreOptions, "…", "More options", #selector(showOptions))
        moreOptions.symbol = "ellipsis"
        button(asciiButton, "ASCII", "ASCII text instead of hexadecimal bytes", #selector(toggleASCII))
        button(previousButton, "↑", "Previous match (⇧Enter)", #selector(previous))
        button(nextButton, "↓", "Next match (Enter)", #selector(next))
        button(allButton, "Find All", "Select every match (⌥Enter)", #selector(selectMatches))
        button(closeButton, "×", "Close (Esc)", #selector(close))
        button(replaceAllButton, "Replace All", "Replace all matches (⌃⌥Enter)", #selector(replaceAll))
        button(replaceOneButton, "Replace", "Replace next (⌥⌘E)", #selector(replaceOne))
        for popup in [searchHistory, replaceHistory] {
            popup.target = self; popup.action = #selector(chooseHistory(_:))
        }
        previousButton.symbol = "arrow.up"
        nextButton.symbol = "arrow.down"
        closeButton.symbol = "xmark"
        for button in [previousButton, nextButton, allButton, replaceOneButton, replaceAllButton] {
            button.isAction = true
        }
        countLabel.alignment = .right
        countLabel.lineBreakMode = .byTruncatingMiddle
        addSubview(countLabel)
        options = SearchPreferences.shared.options
        searchField.stringValue = SearchPreferences.shared.queries.first ?? ""
        replaceField.stringValue = SearchPreferences.shared.replacements.first ?? ""
        rebuildHistory()
        configureForBinary(false)
        showReplaceRow(false)
        NotificationCenter.default.addObserver(self, selector: #selector(applySettings), name: .lightningTextSettingsChanged, object: nil)
        applySettings()
    }
    deinit { NotificationCenter.default.removeObserver(self) }
    @objc private func applySettings() {
        configureForBinary(binary)
        Localizer.apply(to: self)
        let font = Theme.shared.uiFont
        for row in [searchRow, replaceRow] {
            row.updateColors()
            row.history.font = font
            row.history.setAccessibilityLabel(row.history.toolTip)
        }
        countLabel.font = .monospacedDigitSystemFont(ofSize: font.pointSize, weight: .medium)
        for button in subviews.compactMap({ $0 as? FindButton }) {
            button.contentTintColor = Theme.shared.chromeColor("panelForeground")
            button.setAccessibilityLabel(button.toolTip)
        }
        setMatchCount(rawStatus, error: searchRow.hasError)
        needsLayout = true
    }
    required init?(coder: NSCoder) { fatalError() }

    func configureForBinary(_ enabled: Bool) {
        if enabled != binary { searchField.stringValue = ""; replaceField.stringValue = ""; setSelectionScope(false) }
        binary = enabled
        for button in [caseButton, regexButton, wordButton, selectionButton, wrapButton, preserveButton, allButton] {
            button.isHidden = enabled || button === preserveButton && !showingReplace
        }
        asciiButton.isHidden = !enabled
        searchField.toolTip = L(enabled ? (findASCII ? "ASCII text" : "Hex bytes, e.g. 48 65 78") : "Find · ⌃Enter inserts a newline · ↑/↓ recalls history")
        replaceField.shiftReturnInsertsNewline = !enabled
        replaceField.toolTip = L(enabled ? "Replacement bytes" : "Replace · ⇧Enter or ⌃Enter inserts a newline · regular expressions support $1, \\1, \\n, \\t")
        searchField.textView.setAccessibilityLabel(L("Find"))
        replaceField.textView.setAccessibilityLabel(L("Replace"))
        searchField.placeholderAttributedString = NSAttributedString(string: L(enabled ? (findASCII ? "ASCII text" : "Hex bytes") : "Find"))
        replaceField.placeholderAttributedString = NSAttributedString(string: L(enabled ? "Replacement bytes" : "Replace"))
        needsLayout = true
    }

    func setSelectionScope(_ enabled: Bool) { selectionButton.isOn = enabled }
    private var rawStatus = ""
    func setMatchCount(_ text: String, error: Bool = false) {
        rawStatus = text
        searchRow.hasError = error
        countLabel.stringValue = Localizer.status(text)
        countLabel.toolTip = countLabel.stringValue
        countLabel.textColor = error ? .systemRed : Theme.shared.chromeColor("panelForeground")
    }
    func focusSearch() { searchField.focus() }
    func showReplaceRow(_ visible: Bool) {
        showingReplace = visible
        for view in [replaceRow, replaceOneButton, replaceAllButton] { view.isHidden = !visible }
        preserveButton.isHidden = !visible || binary
        searchField.textView.nextKeyView = visible ? replaceField.textView : searchField.textView
        needsLayout = true; superview?.needsLayout = true
    }
    override func draw(_ dirtyRect: NSRect) {
        Theme.shared.chromeColor("panelBackground").setFill(); bounds.fill()
        Theme.shared.chromeColor("panelBorder").setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
    }

    private var optionsTop: CGFloat {
        10 + searchRow.inputHeight + (showingReplace ? 6 + replaceRow.inputHeight : 0) + 6
    }

    private var secondaryOptions: [FindButton] {
        showingReplace ? [selectionButton, wrapButton, preserveButton] : [selectionButton, wrapButton]
    }

    @objc private func showOptions() {
        let menu = NSMenu()
        for button in secondaryOptions {
            let item = menu.addItem(withTitle: button.title, action: button.action, keyEquivalent: "")
            item.target = self
            item.state = button.state
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: moreOptions.bounds.maxY), in: moreOptions)
    }

    // Measure and place from the same widths so opening a sidebar can wrap the options.
    private func arrangeOptions(width: CGFloat, top: CGFloat, apply: Bool) -> CGFloat {
        let size = Theme.shared.uiFont.pointSize
        let font = NSFont.systemFont(ofSize: size, weight: .semibold)
        let compact = width < 310 + size * 12
        let height = Theme.shared.uiLineHeight + (compact ? 5 : 8)
        let options = binary ? [asciiButton] :
            [caseButton, regexButton, wordButton] + (compact ? [moreOptions] : secondaryOptions)
        if apply {
            for button in [selectionButton, wrapButton, preserveButton, moreOptions] {
                button.isHidden = !options.contains(button)
            }
            moreOptions.isOn = selectionButton.isOn || (showingReplace && preserveButton.isOn)
        }
        var x: CGFloat = 10, y = top
        for button in options {
            let symbol = compact && button === wordButton ? "textformat.abc" : nil
            let w = compact && button !== asciiButton ? max(26, min(36, floor((width - 112) / 4))) :
                max(32, ceil((button.title as NSString).size(withAttributes: [.font: font]).width) + 14)
            if apply { button.symbol = symbol }
            if x + w > width - 10 { x = 10; y += height + 3 }
            if apply { button.frame = NSRect(x: x, y: y, width: w, height: height) }
            x += w + 3
        }
        if width - x < (compact ? 74 : 9 * size + 12) { x = 10; y += height + 3 }
        if apply {
            countLabel.font = .monospacedDigitSystemFont(ofSize: compact ? min(13, size) : size, weight: .medium)
            countLabel.frame = NSRect(x: x + 4, y: y + 3, width: max(0, width - x - 14), height: height - 5)
        }
        return y + height + 7
    }

    func preferredHeight(for area: NSSize) -> CGFloat {
        let options = arrangeOptions(width: area.width, top: 0, apply: false)
        // Reserve four editor lines in short windows. Extra input lines scroll.
        let available = area.height - options - 16 - 4 * SettingsStore.shared.settings.lineHeight
        let perField = showingReplace ? (available - 6) / 2 : available
        let line = Theme.shared.uiLineHeight
        let limit = max(1, floor((perField - 16) / line)) * line + 16
        searchRow.heightLimit = limit
        replaceRow.heightLimit = limit
        return optionsTop + options
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        let size = Theme.shared.uiFont.pointSize
        let buttonHeight = Theme.shared.uiLineHeight + 12
        let compact = width < 250 + 13 * size
        let arrow: CGFloat = compact ? 28 : ceil(2.7 * size)
        let action: CGFloat = compact ? 28 : ceil(7.3 * size)
        let gap: CGFloat = compact ? 6 : 10
        let right = width - 10
        let allX = right - 30 - action
        let navX = (binary && !showingReplace ? right - 26 : allX) - 2 * arrow - 8
        let fieldWidth = max(1, navX - gap - 10)
        let y: CGFloat = 12
        searchRow.frame = NSRect(x: 10, y: y - 2, width: fieldWidth, height: searchRow.inputHeight)
        previousButton.frame = NSRect(x: navX, y: y, width: arrow, height: buttonHeight)
        nextButton.frame = NSRect(x: navX + arrow + 4, y: y, width: arrow, height: buttonHeight)
        allButton.frame = NSRect(x: allX, y: y, width: action, height: buttonHeight)
        closeButton.frame = NSRect(x: right - 24, y: y, width: 24, height: buttonHeight)
        allButton.symbol = compact ? "text.badge.checkmark" : nil
        if showingReplace {
            let ry = y + searchRow.inputHeight + 6
            replaceRow.frame = NSRect(x: 10, y: ry - 2, width: fieldWidth, height: replaceRow.inputHeight)
            replaceOneButton.frame = NSRect(x: navX, y: ry, width: 2 * arrow + 4, height: buttonHeight)
            replaceAllButton.frame = NSRect(x: allX, y: ry, width: action, height: buttonHeight)
            replaceOneButton.symbol = compact && size > 13 ? "arrow.turn.down.right" : nil
            replaceAllButton.symbol = compact ? "arrow.triangle.2.circlepath" : nil
        }
        _ = arrangeOptions(width: width, top: optionsTop, apply: true)
    }

    func remember(replacement: Bool = false) {
        SearchPreferences.shared.remember(query: query, replacement: replacement ? self.replacement : nil)
        rebuildHistory()
    }
    private func rebuildHistory() {
        searchRow.setHistory(SearchPreferences.shared.queries, title: "Find history")
        replaceRow.setHistory(SearchPreferences.shared.replacements, title: "Replacement history")
    }
    @objc private func chooseHistory(_ sender: NSPopUpButton) {
        guard let item = sender.selectedItem, sender.indexOfSelectedItem > 0 else { return }
        let values = sender === searchHistory ? SearchPreferences.shared.queries : SearchPreferences.shared.replacements
        guard values.indices.contains(item.tag) else { return }
        let field = sender === searchHistory ? searchField : replaceField
        field.stringValue = values[item.tag]; field.focus(); notify()
    }
    func notify() {
        SearchPreferences.shared.options = options; SearchPreferences.shared.save()
        needsLayout = true; superview?.needsLayout = true
        delegate?.findPanelDidChangeQuery(query, caseSensitive: caseSensitive, regex: useRegex, wholeWord: wholeWord)
    }
    @objc func toggleCase() { caseButton.isOn.toggle(); notify() }
    @objc func toggleRegex() { regexButton.isOn.toggle(); notify() }
    @objc func toggleWord() { wordButton.isOn.toggle(); notify() }
    @objc func toggleWrap() { wrapButton.isOn.toggle(); notify() }
    @objc func togglePreserve() { preserveButton.isOn.toggle(); notify() }
    @objc func toggleSelection() {
        selectionButton.isOn.toggle(); delegate?.findPanelSetSelectionScope(inSelection); notify()
    }
    @objc private func toggleASCII() { asciiButton.isOn.toggle(); configureForBinary(binary); notify() }
    @objc private func next() { remember(); delegate?.findPanelNext() }
    @objc private func previous() { remember(); delegate?.findPanelPrevious() }
    @objc private func selectMatches() { remember(); delegate?.findPanelSelectAll() }
    @objc private func replaceAll() { remember(replacement: true); delegate?.findPanelReplace(with: replacement, all: true) }
    @objc private func replaceOne() { remember(replacement: true); delegate?.findPanelReplace(with: replacement, all: false) }
    @objc private func close() { delegate?.findPanelClose() }

    func handleKey(_ event: NSEvent) -> Bool {
        let f = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if event.keyCode == 53 { close(); return true }
        if f == [.command, .option], !binary {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "c": toggleCase()
            case "r": toggleRegex()
            case "w": toggleWord()
            case "a": togglePreserve()
            case "e": replaceOne()
            default: return false
            }
            return true
        }
        if event.keyCode == 36 || event.keyCode == 76 {
            if f == [.control, .option], showingReplace { replaceAll() }
            else if f == .option, !binary { selectMatches() }
            else if f == .shift { previous() }
            else if f.isEmpty { next() }
            else { return false }
            return true
        }
        return false
    }
}

// MARK: - Goto Anything / Command Palette

struct OverlayItem {
    var title: String
    var detail: String
    var keyHint: String = ""
    var payload: Any?
}

protocol OverlayPanelDelegate: AnyObject {
    func overlayDidChangeQuery(_ query: String)
    func overlayDidChoose(_ item: OverlayItem, index: Int)
    func overlayDidCancel()
}

final class OverlayPanelView: NSView {
    weak var delegate: OverlayPanelDelegate?
    let field = NSTextField()
    private(set) var items: [OverlayItem] = []
    private(set) var selected = 0
    private(set) var firstVisible = 0
    private var capacity = 9
    private var wheelRemainder: CGFloat = 0
    var summary = "" { didSet { needsLayout = true; needsDisplay = true } }
    private var summaryWidth: CGFloat { summary.isEmpty ? 0 : min(bounds.width * 0.46, ceil((summary as NSString).size(withAttributes: [.font: Theme.shared.uiFontSmall]).width) + 10) }
    var visibleRange: Range<Int> { firstVisible..<min(items.count, firstVisible + capacity) }
    private var rowHeight: CGFloat { max(26, Theme.shared.uiLineHeight + 8) }
    private var fieldHeight: CGFloat { rowHeight + 8 }
    var placeholder: String = "" {
        didSet {
            field.placeholderAttributedString = NSAttributedString(string: L(placeholder), attributes: [
                .foregroundColor: Theme.shared.chromeColor("panelMutedForeground")
            ])
        }
    }

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.masksToBounds = true
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        applyTheme()
        field.delegate = self
        addSubview(field)
    }

    required init?(coder: NSCoder) { fatalError() }

    func applyTheme() {
        field.font = Theme.shared.uiFont
        field.textColor = Theme.shared.chromeColor("panelForeground")
        resizeToFit()
        needsLayout = true
        needsDisplay = true
    }

    func setItems(_ items: [OverlayItem]) {
        self.items = items
        selected = 0
        firstVisible = 0
        wheelRemainder = 0
        resizeToFit()
        needsDisplay = true
    }

    func fit(height: CGFloat) {
        let available = max(1, min(9, Int((height - fieldHeight - 6) / rowHeight)))
        guard capacity != available else { return }
        capacity = available
        revealSelection()
        resizeToFit()
    }

    private func resizeToFit() {
        let visible = min(items.count, capacity)
        let height = fieldHeight + CGFloat(visible) * rowHeight + (visible > 0 ? 6 : 0)
        if abs(frame.height - height) > 0.5 {
            setFrameSize(NSSize(width: frame.width, height: height))
            superview?.needsLayout = true
        }
    }

    override func layout() {
        super.layout()
        field.frame = NSRect(x: 14, y: 7, width: bounds.width - 28 - summaryWidth, height: fieldHeight - 14)
    }

    override func draw(_ dirtyRect: NSRect) {
        let theme = Theme.shared
        theme.chromeColor("overlayBackground").setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        theme.chromeColor("panelBorder").setFill()
        NSRect(x: 0, y: fieldHeight, width: bounds.width, height: 1).fill()

        let titleFont = theme.uiFont
        let detailFont = theme.uiFontSmall
        if !summary.isEmpty {
            let rect = NSRect(x: bounds.width - summaryWidth - 12, y: (fieldHeight - detailFont.pointSize)/2 - 1,
                              width: summaryWidth, height: fieldHeight - 4)
            (summary as NSString).draw(in: rect, withAttributes: [.font: detailFont, .foregroundColor: theme.chromeColor("panelMutedForeground")])
        }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingMiddle
        for index in visibleRange {
            let item = items[index]
            let row = NSRect(x: 0, y: fieldHeight + CGFloat(index - firstVisible) * rowHeight + 3, width: bounds.width, height: rowHeight)
            if index == selected {
                theme.chromeColor("overlaySelection").setFill()
                NSRect(x: 6, y: row.minY, width: bounds.width - 12, height: row.height).fill()
            }
            let title = NSAttributedString(string: item.title, attributes: [
                .font: titleFont,
                .paragraphStyle: style,
                .foregroundColor: index == selected ? theme.color("foreground") : theme.chromeColor("panelForeground"),
            ])
            let detailText = item.keyHint.isEmpty ? item.detail : item.keyHint
            let available = bounds.width - 32
            let titleWidth = detailText.isEmpty ? available : min(ceil(title.size().width), available * 0.55)
            title.draw(in: NSRect(x: 16, y: row.midY - title.size().height / 2, width: titleWidth, height: row.height))
            if !detailText.isEmpty {
                let detail = NSAttributedString(string: detailText, attributes: [
                    .font: detailFont,
                    .paragraphStyle: style,
                    .foregroundColor: theme.chromeColor("panelMutedForeground"),
                ])
                let width = min(ceil(detail.size().width), available - titleWidth - 12)
                detail.draw(in: NSRect(x: bounds.width - width - 16, y: row.midY - detail.size().height / 2,
                                       width: width, height: row.height))
            }
        }
        if items.count > capacity {
            let track = CGFloat(capacity) * rowHeight
            let height = max(14, track * CGFloat(capacity) / CGFloat(items.count))
            let y = fieldHeight + 3 + (track - height) * CGFloat(firstVisible) / CGFloat(items.count - capacity)
            theme.chromeColor("scrollbarThumbActive").setFill()
            NSBezierPath(roundedRect: NSRect(x: bounds.maxX - 5, y: y, width: 3, height: height),
                         xRadius: 1.5, yRadius: 1.5).fill()
        }
    }

    func highlight(_ index: Int) {
        guard items.indices.contains(index) else { return }
        selected = index
        revealSelection()
    }

    private func moveSelection(_ delta: Int) {
        guard !items.isEmpty else { return }
        selected = (selected + delta + items.count) % items.count
        revealSelection()
    }

    private func revealSelection() {
        firstVisible = max(0, min(firstVisible, items.count - capacity))
        firstVisible = min(selected, max(firstVisible, selected - capacity + 1))
        needsDisplay = true
    }

    override func scrollWheel(with event: NSEvent) {
        guard items.count > capacity else { return }
        wheelRemainder -= event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : rowHeight)
        let rows = Int(wheelRemainder / rowHeight)
        wheelRemainder -= CGFloat(rows) * rowHeight
        firstVisible = min(items.count - capacity, max(0, firstVisible + rows))
        selected = min(max(selected, firstVisible), firstVisible + capacity - 1)
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard point.y >= fieldHeight + 3 else { return }
        let index = firstVisible + Int((point.y - fieldHeight - 3) / rowHeight)
        guard visibleRange.contains(index) else { return }
        selected = index
        delegate?.overlayDidChoose(items[index], index: index)
    }
}

extension OverlayPanelView: NSTextFieldDelegate {
    func controlTextDidChange(_ obj: Notification) {
        delegate?.overlayDidChangeQuery(field.stringValue)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.moveUp(_:)):
            moveSelection(-1)
            return true
        case #selector(NSResponder.moveDown(_:)):
            moveSelection(1)
            return true
        case #selector(NSResponder.insertNewline(_:)):
            if !items.isEmpty {
                delegate?.overlayDidChoose(items[min(selected, items.count - 1)], index: selected)
            }
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            delegate?.overlayDidCancel()
            return true
        default:
            return false
        }
    }
}
