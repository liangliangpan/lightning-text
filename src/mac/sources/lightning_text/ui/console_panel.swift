import AppKit

final class ConsoleButton: NSButton {
    var showing = false {
        didSet { state = showing ? .on : .off; needsDisplay = true }
    }
    var caption: String { T("Console", "控制台") }
    var preferredWidth: CGFloat {
        ceil((caption as NSString).size(withAttributes: [.font: Theme.shared.uiFont]).width) + 40
    }
    override func draw(_ dirtyRect: NSRect) {
        let theme = Theme.shared
        let accent = theme.chromeColor("accent")
        let color = showing ? accent : theme.chromeColor("statusBarForeground")
        if showing || isHighlighted {
            accent.withAlphaComponent(isHighlighted ? 0.24 : 0.14).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 2), xRadius: 4, yRadius: 4).fill()
        }
        // This control is in every editor frame, including when no console
        // exists. Draw the two strokes directly to avoid symbol image creation.
        let mid = bounds.midY.rounded()
        let outline = NSBezierPath(roundedRect: NSRect(x: 8.5, y: mid-6.5, width: 16, height: 13),
                                   xRadius: 2, yRadius: 2)
        color.set()
        if showing { outline.fill(); theme.chromeColor("statusBarBackground").setStroke() }
        else { outline.stroke() }
        let prompt = NSBezierPath()
        prompt.lineWidth = 1.3
        prompt.lineCapStyle = .round
        prompt.lineJoinStyle = .round
        let flip: CGFloat = isFlipped ? 1 : -1
        prompt.move(to: NSPoint(x: 12, y: mid-2.5))
        prompt.line(to: NSPoint(x: 15, y: mid))
        prompt.line(to: NSPoint(x: 12, y: mid+2.5))
        prompt.move(to: NSPoint(x: 17, y: mid+2.5*flip))
        prompt.line(to: NSPoint(x: 21, y: mid+2.5*flip))
        prompt.stroke()
        let attrs: [NSAttributedString.Key:Any] = [.font: theme.uiFont, .foregroundColor: color]
        let text = caption as NSString
        text.draw(at: NSPoint(x: 29, y: floor(bounds.midY-text.size(withAttributes: attrs).height/2)), withAttributes: attrs)
    }
}

final class ConsoleText: NSTextView {
    weak var panel: ConsolePanel?
    private var hovered: NSRange?

    func clearLink() {
        if let hovered, NSMaxRange(hovered) <= (textStorage?.length ?? 0) {
            layoutManager?.removeTemporaryAttribute(.underlineStyle, forCharacterRange: hovered)
        }
        self.hovered = nil
    }

    private func diagnostic(_ event: NSEvent) -> ConsoleDiagnostic? {
        guard !hasMarkedText(), let layoutManager, let textContainer, let storage = textStorage, storage.length > 0 else { return nil }
        var point = convert(event.locationInWindow, from: nil)
        point.x -= textContainerOrigin.x
        point.y -= textContainerOrigin.y
        let glyph = layoutManager.glyphIndex(for: point, in: textContainer)
        guard glyph < layoutManager.numberOfGlyphs,
              layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: textContainer).contains(point) else { return nil }
        return panel?.diagnostic(at: layoutManager.characterIndexForGlyph(at: glyph))
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        let range = diagnostic(event)?.range
        if range != hovered {
            clearLink()
            if let range {
                hovered = range
                layoutManager?.addTemporaryAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue,
                                                     forCharacterRange: range)
            }
        }
        if range != nil { NSCursor.pointingHand.set() }
    }
    override func mouseExited(with event: NSEvent) { clearLink(); super.mouseExited(with: event) }
    override func mouseDown(with event: NSEvent) {
        let click = event.clickCount == 1 && event.modifierFlags.intersection([.control,.option,.shift]).isEmpty
        let link = click ? diagnostic(event) : nil
        let target = panel?.target
        super.mouseDown(with: event)
        if let link, let panel, let target, target == panel.target, selectedRange().length == 0 {
            clearLink()
            panel.openDiagnostic(link, target: target)
        }
    }

    override func keyDown(with event: NSEvent) {
        if hasMarkedText() { interpretKeyEvents([event]); return }
        let modifiers = event.modifierFlags
        let prefix = panel?.screen.applicationKeys == true ? "\u{1b}O" : "\u{1b}["
        let key: String
        switch event.keyCode {
        case 123: key = prefix+"D"
        case 124: key = prefix+"C"
        case 125: key = prefix+"B"
        case 126: key = prefix+"A"
        case 115: key = "\u{1b}[H"
        case 119: key = "\u{1b}[F"
        case 117: key = "\u{1b}[3~"
        case 36,76: key = "\r"
        case 48: key = "\t"
        case 51: key = "\u{7f}"
        case 53: key = "\u{1b}"
        default:
            if modifiers.contains(.control), let c = event.charactersIgnoringModifiers?.utf8.first, c < 128 {
                key = String(Unicode.Scalar(c & 31))
            } else { interpretKeyEvents([event]); return }
        }
        panel?.send(key)
    }
    override func insertText(_ string: Any, replacementRange: NSRange) {
        if hasMarkedText() {
            let marked = markedRange()
            super.unmarkText()
            if marked.location != NSNotFound { textStorage?.replaceCharacters(in: marked, with: "") }
        }
        if let value = (string as? NSAttributedString)?.string ?? (string as? String) { panel?.send(value) }
    }
    override func paste(_ sender: Any?) {
        guard var text = NSPasteboard.general.string(forType: .string) else { return }
        text = Document.normalizeNewlines(text).replacingOccurrences(of: "\u{1b}", with: "")
        if text.utf8.count > 1_000_000 { NSSound.beep(); return }
        if panel?.screen.bracketedPaste == true { text = "\u{1b}[200~" + text + "\u{1b}[201~" }
        else if text.contains("\n") {
            let alert = NSAlert()
            alert.messageText = T("Paste multiple lines into the console?", "将多行内容粘贴到控制台？")
            alert.informativeText = T("Newlines can run commands immediately.", "换行可能会立即执行命令。")
            alert.addButton(withTitle: L("Cancel"))
            alert.addButton(withTitle: L("Paste"))
            guard alert.runModal() == .alertSecondButtonReturn else { return }
        }
        panel?.send(text)
    }
    override func cut(_ sender: Any?) { copy(sender) }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command {
            switch event.charactersIgnoringModifiers {
            case "k": panel?.clear(); return true
            case "v": paste(nil); return true
            case "c": copy(nil); return true
            case "a": selectAll(nil); return true
            default: break
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

// Tabs own the PTY and bounded scrollback. Only the selected tab uses TextKit.
final class ConsoleSession {
    let number: Int
    let button = NSButton()
    var target: ConsoleTarget?
    var activity = false
    var screen = ConsoleScreen()
    var job: ConsolePTY?
    var scrollY: CGFloat?

    init(_ number: Int) { self.number = number }
    func stop() {
        job?.output = nil
        job?.ended = nil
        job?.stop()
        job = nil
    }
    deinit { stop() }
}

private final class ConsoleDivider: ResizeDivider {
    override var resizesHeight: Bool { true }
    override func resetPosition() { drag(to: ConsolePanel.defaultHeight) }
    override func drag(to height: CGFloat) {
        guard let panel = superview as? ConsolePanel else { return }
        let next = max(110, height)
        guard next != panel.preferredHeight else { return }
        panel.preferredHeight = next
        panel.owner?.layoutChrome()
    }
}

final class ConsolePanel: NSView {
    weak var owner: MainWindowController?
    private let scroll = NSScrollView()
    let terminal = ConsoleText()
    private let heading = NSTextField(labelWithString: "")
    private let path = NSTextField(labelWithString: "")
    private let clearButton = NSButton(), restartButton = NSButton()
    let closeButton = NSButton(), newButton = NSButton(), closeTabButton = NSButton(), moreButton = NSButton()
    private(set) var sessions = [ConsoleSession(1)]
    private var index = 0, serial = 1
    private var active: ConsoleSession { sessions[index] }
    private var highlight = NSRect.zero
    private let divider = ConsoleDivider()
    func cancelResize() { divider.cancelTracking() }
    private var rendering = false
    private var lineLinks: (range: NSRange, links: [ConsoleDiagnostic])?
    private var wrapped = [Bool]()
    private var starts: [Int] = []
    private var epoch = -1
    var screen: ConsoleScreen { active.screen }
    private var workspace: ConsoleTarget?
    var target: ConsoleTarget? { active.target }
    var job: ConsolePTY? { active.job }
    static let defaultHeight: CGFloat = 235
    var preferredHeight = ConsolePanel.defaultHeight
    override var isFlipped: Bool { true }
    private var header: CGFloat { max(33, Theme.shared.uiLineHeight+14) }
    private(set) var font = SettingsStore.shared.settings.consoleFont
    private var boldFont: NSFont?

    init(owner: MainWindowController) {
        self.owner = owner
        super.init(frame: .zero)
        path.lineBreakMode = .byTruncatingMiddle
        for view in [heading,path,scroll,clearButton,restartButton,newButton,closeTabButton,moreButton,closeButton] { addSubview(view) }
        for (button, icon, action) in [
            (clearButton,"eraser",#selector(clear)), (restartButton,"arrow.clockwise",#selector(restart)),
            (newButton,"plus",#selector(newTab)), (closeTabButton,"xmark",#selector(closeTab)),
            (moreButton,"ellipsis",#selector(showTabs)), (closeButton,"chevron.down",#selector(hidePanel))
        ] {
            button.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
            button.isBordered = false
            button.bezelStyle = .inline
            button.imagePosition = .imageOnly
            button.target = self
            button.action = action
        }
        divider.setAccessibilityRole(.splitter)
        addSubview(divider)
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.documentView = terminal
        terminal.panel = self
        terminal.addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseMoved, .mouseEnteredAndExited], owner: terminal, userInfo: nil))
        terminal.isRichText = false
        terminal.isAutomaticQuoteSubstitutionEnabled = false
        terminal.isAutomaticDashSubstitutionEnabled = false
        terminal.isAutomaticTextReplacementEnabled = false
        terminal.isContinuousSpellCheckingEnabled = false
        terminal.isVerticallyResizable = true
        terminal.isHorizontallyResizable = false
        terminal.autoresizingMask = .width
        terminal.textContainer?.widthTracksTextView = true
        terminal.textContainerInset = NSSize(width: 9, height: 6)
        terminal.textContainer?.lineFragmentPadding = 0
        terminal.insertionPointColor = .clear
        terminal.allowsUndo = false
        terminal.setAccessibilityLabel(T("Console", "控制台"))
        applyTheme()
    }
    required init?(coder: NSCoder) { fatalError() }

    func applyTheme() {
        let theme = Theme.shared
        font = SettingsStore.shared.settings.consoleFont
        boldFont = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)
        divider.setAccessibilityLabel(T("Resize Console", "调整控制台高度"))
        heading.stringValue = T("CONSOLE", "控制台")
        heading.font = .systemFont(ofSize: theme.uiFontSmall.pointSize, weight: .semibold)
        heading.textColor = theme.chromeColor("sidebarHeading")
        heading.sizeToFit()
        path.font = theme.uiFontSmall
        path.textColor = theme.chromeColor("statusBarForeground")
        terminal.backgroundColor = theme.color("background")
        for (button, title) in [(clearButton,T("Clear · ⌘K","清空 · ⌘K")),
                                (restartButton,T("Restart session","重启会话")),
                                (newButton,T("New console","新建控制台标签")),
                                (moreButton,T("All sessions","全部会话")),
                                (closeTabButton,T("Close tab and end its jobs","关闭标签并结束任务")),
                                (closeButton,T("Hide console","收起控制台"))] {
            button.toolTip = title
            button.setAccessibilityLabel(title)
            button.contentTintColor = theme.chromeColor("statusBarForeground")
        }
        updateTabs()
        epoch = -1
        needsLayout = true
        needsDisplay = true
        scheduleRender()
    }
    override func draw(_ rect: NSRect) {
        let theme = Theme.shared
        theme.color("background").setFill()
        bounds.fill()
        theme.chromeColor("sidebarBorder").setFill()
        NSRect(x: 0,y: 2,width: bounds.width,height: 1).fill()
        let accent = theme.chromeColor("accent")
        accent.withAlphaComponent(0.11).setFill()
        NSBezierPath(roundedRect: highlight, xRadius: 5, yRadius: 5).fill()
    }
    override var mouseDownCanMoveWindow: Bool { false }
    override func mouseDown(with event: NSEvent) {
        terminal.window?.makeFirstResponder(terminal)
    }

    override func layout() {
        super.layout()
        divider.frame = NSRect(x: 0, y: 0, width: bounds.width, height: 7)
        layoutTabs()
        scroll.frame = NSRect(x: 0, y: header, width: bounds.width, height: max(0,bounds.height-header))
        terminal.minSize = scroll.contentSize
        terminal.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        let w = max(1,("M" as NSString).size(withAttributes: [.font:font]).width)
        let h = max(1,terminal.layoutManager?.defaultLineHeight(for:font) ?? 16)
        let cols = min(512,max(8,Int((scroll.contentSize.width-20)/w)))
        let rows = min(160,max(2,Int((scroll.contentSize.height-12)/h)))
        for tab in sessions where cols != tab.screen.columns || rows != tab.screen.height {
            tab.screen.resize(cols: cols, rows: rows)
            tab.job?.resize(cols: cols, rows: rows)
            if tab === active {
                epoch = -1
                scheduleRender()
            }
        }
    }
    private func updateTabs() {
        let theme = Theme.shared
        let ended = T("Session ended", "会话已结束")
        path.stringValue = (job == nil ? ended + "  ·  " : "") + (target?.shortLabel ?? "")
        path.toolTip = target?.label
        for (i,tab) in sessions.enumerated() {
            let b = tab.button
            if b.superview == nil {
                b.isBordered = false
                b.bezelStyle = .inline
                b.target = self
                b.action = #selector(selectTab(_:))
                addSubview(b)
            }
            b.tag = i
            let shell = tab.target?.profile == nil ? "zsh" : "ssh"
            let name = shell + " \(tab.number)"
            b.toolTip = name + "  ·  " + (tab.target?.label ?? "") + (tab.job == nil ? "  ·  " + ended : "")
            b.setAccessibilityLabel(b.toolTip)
            b.setAccessibilityValue(i == index ? 1 : 0)
            b.attributedTitle = NSAttributedString(string: (tab.activity ? "• " : "") + name, attributes: [
                .font: NSFont.systemFont(ofSize: theme.uiFontSmall.pointSize, weight: i == index ? .semibold : .regular),
                .foregroundColor: theme.chromeColor(i == index ? "accent" : "statusBarForeground")
            ])
        }
        closeTabButton.contentTintColor = theme.chromeColor("accent")
        needsLayout = true
        needsDisplay = true
    }

    private func layoutTabs() {
        let y = floor((header-22)/2)+2
        func place(_ b: NSButton, _ x: CGFloat, _ w: CGFloat = 22) {
            b.frame = NSRect(x: x, y: y, width: w, height: 22)
        }
        for (i,b) in [closeButton,restartButton,clearButton].enumerated() {
            place(b, bounds.width-30-CGFloat(i*26))
            b.isHidden = i > 0 && bounds.width < 245
        }
        heading.isHidden = bounds.width < 330
        heading.setFrameOrigin(NSPoint(x: 14, y: floor((header-heading.frame.height)/2)+2))
        var x = heading.isHidden ? 6 : heading.frame.maxX+12
        let right = (clearButton.isHidden ? closeButton : clearButton).frame.minX-4
        let width = max(56,ceil(sessions.map { $0.button.attributedTitle.size().width }.max() ?? 0)+20)
        let spare = right-x-24-19
        moreButton.isHidden = CGFloat(sessions.count)*width <= spare
        let count = max(1,Int((spare-(moreButton.isHidden ? 0 : 24))/width))
        let first = max(0,min(index-count/2,sessions.count-count))
        for (i,tab) in sessions.enumerated() {
            let b = tab.button
            b.isHidden = !(first..<first+count).contains(i)
            guard !b.isHidden else { continue }
            place(b,x,width)
            x += width
            if i == index {
                place(closeTabButton,x-4,19)
                highlight = NSRect(x: b.frame.minX, y: y, width: width+18, height: 22)
                x += 19
            }
        }
        if !moreButton.isHidden { place(moreButton,x); x += 24 }
        place(newButton,x+2)
        x += 34
        path.isHidden = right-x < 64
        path.frame = NSRect(x: x,y: heading.frame.minY,width: max(0,right-x),height: heading.frame.height)
    }

    @objc private func showTabs() {
        let menu = NSMenu()
        for (i,tab) in sessions.enumerated() {
            let item = menu.addItem(withTitle: tab.button.toolTip ?? "", action: #selector(selectTab(_:)), keyEquivalent: "")
            item.target = self
            item.tag = i
            item.state = i == index ? .on : .off
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0,y: moreButton.bounds.height), in: moreButton)
    }
    @objc private func selectTab(_ sender: Any) {
        let i = (sender as? NSButton)?.tag ?? (sender as? NSMenuItem)?.tag ?? -1
        guard sessions.indices.contains(i) else { return }
        if i != index {
            saveScroll()
            activate(i)
        }
        window?.makeFirstResponder(terminal)
    }
    private func saveScroll() {
        if active.job?.hasJobs == true { active.activity = true }
        let rect = scroll.documentVisibleRect
        active.scrollY = rect.maxY >= terminal.bounds.height-6 ? nil : rect.minY
    }
    private func activate(_ i: Int) {
        index = i
        active.activity = false
        terminal.clearLink()
        terminal.unmarkText()
        terminal.string = ""
        epoch = -1
        updateTabs()
        layoutSubtreeIfNeeded()
        render()
        if let y = active.scrollY { terminal.scroll(NSPoint(x: 0, y: y)) }
        else { terminal.scrollToEndOfDocument(nil) }
    }
    @objc private func newTab() {
        guard let target else { return }
        appendSession(target)
        start()
        window?.makeFirstResponder(terminal)
    }
    private func appendSession(_ destination: ConsoleTarget) {
        saveScroll()
        serial += 1
        sessions.append(ConsoleSession(serial))
        index = sessions.count-1
        active.target = destination
    }
    @objc private func closeTab() {
        if sessions.count == 1 {
            stop()
            hidePanel()
            return
        }
        active.stop()
        active.button.removeFromSuperview()
        sessions.remove(at: index)
        activate(min(index,sessions.count-1))
        window?.makeFirstResponder(terminal)
    }

    func show(_ destination: ConsoleTarget, command: [String]? = nil) {
        if workspace != destination || target == nil || command != nil {
            workspace = destination
            if let existing = sessions.lastIndex(where: { $0.target == destination && $0.job != nil }), command == nil {
                if existing != index { saveScroll(); activate(existing) }
            } else {
                if target == nil { active.target = destination } else { appendSession(destination) }
                start(command)
            }
        }
        scheduleRender()
    }

    // SSH cannot report remote child PIDs, so always ask for live SSH tabs.
    func confirmEnding(_ tabs: [ConsoleSession]? = nil) -> Bool {
        let busy = (tabs ?? sessions).filter { tab in
            guard let job = tab.job else { return false }
            return tab.target?.profile != nil || job.hasJobs
        }
        guard !busy.isEmpty else { return true }
        let alert = NSAlert()
        alert.messageText = T("End console jobs and SSH sessions?", "结束运行中的任务和 SSH 会话？")
        alert.informativeText = busy.compactMap { $0.button.toolTip }.joined(separator: "\n")
        alert.addButton(withTitle: L("Cancel"))
        alert.addButton(withTitle: T("End Sessions", "结束会话")).hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }

    func disconnect(_ profile: SSHProfile) -> Bool {
        let matches = sessions.filter { $0.target?.profile == profile }
        guard !matches.isEmpty else { return true }
        guard confirmEnding(matches) else { return false }
        let previous = active
        if workspace?.profile == profile { workspace = nil }
        if matches.count == sessions.count {
            stop()
            if !isHidden { hidePanel() }
        } else {
            for tab in matches { tab.stop(); tab.button.removeFromSuperview() }
            sessions.removeAll { $0.target?.profile == profile }
            activate(sessions.firstIndex(where: { $0 === previous }) ?? 0)
        }
        return true
    }
    private func start(_ command: [String]? = nil) {
        guard let target else { return }
        let tab = active
        tab.stop()
        tab.screen = ConsoleScreen()
        tab.scrollY = nil
        activate(index)
        do {
            let p = try ConsolePTY(target, cols: screen.columns, rows: screen.height, command: command)
            tab.job = p
            p.output = { [weak self, weak tab] data in
                guard let self, let tab else { return }
                tab.screen.feed(data)
                if tab === self.active { self.scheduleRender() }
                else if !tab.activity { tab.activity = true; self.updateTabs() }
            }
            p.ended = { [weak self, weak tab] in
                guard let self, let tab else { return }
                tab.stop()
                tab.activity = false
                self.updateTabs()
                if tab === self.active { self.scheduleRender() }
            }
        } catch {
            screen.feed(Data(error.localizedDescription.utf8))
        }
        updateTabs()
        scheduleRender()
    }
    func stop() {
        for tab in sessions {
            tab.stop()
            tab.button.removeFromSuperview()
        }
        sessions = [ConsoleSession(1)]
        serial = 1
        index = 0
        workspace = nil
        terminal.clearLink()
        lineLinks = nil
        wrapped = []
        terminal.string = ""
        epoch = -1
    }
    func send(_ text: String) {
        if let job {
            terminal.scrollToEndOfDocument(nil)
            job.send(text)
        } else { NSSound.beep() }
    }
    @objc private func restart() {
        guard confirmEnding([active]) else { return }
        start()
        window?.makeFirstResponder(terminal)
    }
    @objc private func hidePanel() { owner?.toggleConsole(nil) }
    @objc func clear() {
        screen.clear()
        send("\u{0c}")
        scheduleRender()
    }

    private func scheduleRender() {
        guard !isHidden, !rendering else { return }
        rendering = true
        DispatchQueue.main.asyncAfter(deadline: .now()+0.025) { [weak self] in
            guard let self else { return }
            self.rendering = false
            self.render()
        }
    }
}

private extension ConsolePanel {
    func color(_ n: Int, fallback: NSColor) -> NSColor {
        guard n >= 0 else { return fallback }
        if n < 16 {
            let palette: [NSColor] = [.darkGray,.systemRed,.systemGreen,.systemYellow,.systemBlue,
                                      .systemPurple,.systemTeal,.lightGray,.gray,.systemPink,.systemMint,
                                      .systemOrange,.systemIndigo,.systemPurple,.systemCyan,.white]
            return palette[n]
        }
        if n >= 232 { return NSColor(white: CGFloat(8+(n-232)*10)/255, alpha: 1) }
        func component(_ v: Int) -> CGFloat { v%6 == 0 ? 0 : CGFloat(55+v%6*40)/255 }
        return NSColor(srgbRed: component((n-16)/36), green: component((n-16)/6), blue: component(n-16), alpha: 1)
    }

}

extension ConsolePanel {
    // Only parse the logical line under the pointer. The terminal's storage
    // has extra newlines at soft wraps. Translate link ranges back to grid rows.
    func diagnostic(at index: Int) -> ConsoleDiagnostic? {
        guard let text = terminal.textStorage?.mutableString, index >= 0, index < text.length,
              starts.count == wrapped.count, !starts.isEmpty else { return nil }
        if let cache = lineLinks, NSLocationInRange(index, cache.range) {
            return cache.links.first { NSLocationInRange(index, $0.range) }
        }
        guard var first = starts.lastIndex(where: { $0 <= index }) else { return nil }
        var last = first
        while first > 0 && wrapped[first] { first -= 1 }
        while last + 1 < starts.count && wrapped[last + 1] { last += 1 }
        let end = last + 1 == starts.count ? text.length : starts[last+1]-1
        guard end <= text.length, end > starts[first] else { return nil }
        let span = NSRange(location: starts[first], length: end - starts[first])
        guard span.length <= 4096 else { return nil }
        let line = text.substring(with: span).replacingOccurrences(of: "\n", with: "")
        func offset(_ pos: Int) -> Int {
            var cursor = starts[first] + pos
            for i in first..<last where cursor >= starts[i+1]-1 { cursor += 1 }
            return cursor
        }
        let links = ConsoleDiagnostic.links(in: line).map { link in
            let start = offset(link.range.location)
            let end = offset(NSMaxRange(link.range)-1)+1
            return ConsoleDiagnostic(path: link.path, location: link.location, range: NSRange(location: start, length: end-start))
        }
        lineLinks = (span, links)
        return links.first { NSLocationInRange(index, $0.range) }
    }

    func openDiagnostic(_ link: ConsoleDiagnostic, target: ConsoleTarget) {
        guard let owner else { return }
        switch target {
        case .local(let root):
            let path = (link.path as NSString).expandingTildeInPath
            var cwd = path.hasPrefix("/") ? root : (job?.currentDirectory ?? root)
            if cwd != root, cwd.resolvingSymlinksInPath() == root.resolvingSymlinksInPath() { cwd = root }
            for base in cwd == root ? [root] : [cwd,root] {
                let url = URL(fileURLWithPath: path, isDirectory: false, relativeTo: base).absoluteURL.standardizedFileURL
                if (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                    owner.openSource(url, at: link.location)
                    return
                }
            }
            owner.toolStatus(T("File not found", "未找到文件") + " · " + link.path)
        case .remote(let profile, let directory):
            guard let folder = owner.sshFolder, folder.session.profile == profile else {
                owner.toolStatus(T("Reconnect to ", "请重新连接 ") + profile.label)
                return
            }
            let absolute = link.path.hasPrefix("/") ? link.path : (directory as NSString).appendingPathComponent(link.path)
            var segments = [Substring]()
            for part in absolute.split(separator: "/") where part != "." {
                if part == ".." { _ = segments.popLast() } else { segments.append(part) }
            }
            let root = folder.root.path.split(separator: "/")
            guard !link.path.hasPrefix("~/"), segments.count > root.count, segments.starts(with: root) else {
                owner.toolStatus(T("Outside the SSH folder", "路径在 SSH 工作目录之外"))
                return
            }
            let url = folder.root.appendingPathComponent(segments.dropFirst(root.count).joined(separator: "/"), isDirectory: false)
            owner.openRemote(url, in: folder, location: link.location)
        }
    }

    fileprivate func render() {
        guard !isHidden, !terminal.hasMarkedText(), let storage = terminal.textStorage else { return }
        let theme = Theme.shared
        let base = font, bold = boldFont ?? font
        let following = scroll.documentVisibleRect.maxY >= terminal.bounds.height - 6
        let selected = terminal.selectedRange()
        // Repaint only the live grid. Scrollback up to this boundary is immutable.
        if epoch != screen.epoch || (starts.last ?? 0) > storage.length { starts.removeAll(); epoch = screen.epoch }
        let first = min(max(0,starts.count-screen.height-1),screen.firstVisibleRow)
        let start = first == 0 ? 0 : starts[first]
        starts.removeSubrange(first...)
        let result = NSMutableAttributedString()
        var style = ConsoleScreen.Ink(), run = ""
        var cursorIndex = 0
        func flush() {
            guard !run.isEmpty else { return }
            let fg = color(style.fg, fallback: theme.color("foreground"))
            let bg = color(style.bg, fallback: theme.color("background"))
            var attrs: [NSAttributedString.Key:Any] = [.font: style.bold ? bold : base,
                                                       .foregroundColor: style.inverse ? bg : fg]
            if style.bg != -1 || style.inverse { attrs[.backgroundColor] = style.inverse ? fg : bg }
            result.append(NSAttributedString(string: run, attributes: attrs))
            run.removeAll(keepingCapacity: true)
        }
        for i in first..<screen.lines.count {
            let row = screen.lines[i]
            starts.append(start+result.length)
            let caret = i == screen.y && screen.cursorVisible && job != nil
            let column = min(screen.columns-1,screen.x)
            for j in 0..<max(row.count,caret ? column+1 : 0) {
                let cell = j < row.count ? row[j] : ConsoleScreen.Cell()
                var ink = cell.ink
                if caret && j == column {
                    flush()
                    cursorIndex = start + result.length
                    ink.inverse.toggle()
                }
                if ink != style { flush(); style = ink }
                run += cell.text
            }
            if i+1 < screen.lines.count { run += "\n" }
            flush()
        }
        terminal.clearLink()
        lineLinks = nil
        wrapped = screen.continuation
        storage.replaceCharacters(in: NSRange(location: start,length: storage.length-start), with: result)
        if selected.length > 0 && NSMaxRange(selected) <= storage.length { terminal.setSelectedRange(selected) }
        else {
            terminal.setSelectedRange(NSRange(location: min(cursorIndex,storage.length),length: 0))
            if following { terminal.scrollToEndOfDocument(nil) }
        }
    }
}
