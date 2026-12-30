import AppKit

final class DiffTextView: NSTextView {
    var rowKinds: [TabDiff.Kind] = []
    var sourceSide = true
    var rowHeight: CGFloat = 22
    var activeChange: Range<Int>?
    var originalLines: [String] = []
    var lineIndices: [Int?] = []
    var rowOffsets: [Int] = []
    var inlineNumbers: [String] = []

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        let first = max(0, Int((rect.minY - textContainerInset.height) / rowHeight))
        let last = min(rowKinds.count, Int(ceil((rect.maxY - textContainerInset.height) / rowHeight)))
        guard first < last else { return }
        for row in first..<last {
            let kind = rowKinds[row]
            let color: NSColor?
            switch kind {
            case .equal: color = nil
            case .changed: color = sourceSide ? .systemRed : .systemGreen
            case .removed: color = sourceSide || !inlineNumbers.isEmpty ? .systemRed : .secondaryLabelColor
            case .added: color = sourceSide ? .secondaryLabelColor : .systemGreen
            }
            let area = NSRect(x: visibleRect.minX, y: textContainerInset.height + CGFloat(row) * rowHeight,
                              width: visibleRect.width, height: rowHeight)
            if let color { color.withAlphaComponent(0.16).setFill(); area.fill() }
            if activeChange?.contains(row) == true {
                NSColor.systemOrange.withAlphaComponent(0.55).setStroke()
                let path = NSBezierPath(rect: area.insetBy(dx: 0.5, dy: 0.5))
                path.lineWidth = 1
                path.stroke()
            }
        }
    }

    func selectedOriginalText() -> String {
        // Alignment gaps are display-only and must not enter the clipboard.
        let selection = selectedRange()
        var value = ""
        for row in rowOffsets.indices {
            guard let index = lineIndices[row] else { continue }
            let length = originalLines[index].utf16.count
            let intersection = NSIntersectionRange(selection, NSRange(location: rowOffsets[row], length: length + 1))
            guard intersection.length > 0 else { continue }
            let local = intersection.location - rowOffsets[row]
            let content = originalLines[index] + (index + 1 < originalLines.count ? "\n" : "")
            let string = content as NSString
            if local < string.length {
                value += string.substring(with: NSRange(location: local, length: min(intersection.length, string.length - local)))
            }
        }
        return value
    }

    override func copy(_ sender: Any?) {
        let value = selectedOriginalText()
        guard !value.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
    }
}

final class DiffRuler: NSRulerView {
    weak var text: DiffTextView?
    override func drawHashMarksAndLabels(in rect: NSRect) {
        Theme.shared.color("gutterBackground").setFill()
        bounds.fill()
        guard let text else { return }
        let offset = text.visibleRect.minY
        let first = max(0, Int((offset - text.textContainerInset.height) / text.rowHeight))
        let last = min(text.lineIndices.count, first + Int(ceil(bounds.height / text.rowHeight)) + 2)
        guard first < last else { return }
        for row in first..<last {
            let label = text.inlineNumbers.isEmpty ? (text.lineIndices[row].map { String($0 + 1) } ?? "—") : text.inlineNumbers[row]
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular),
                .foregroundColor: Theme.shared.color("gutterForeground")
            ]
            let size = (label as NSString).size(withAttributes: attrs)
            (label as NSString).draw(at: NSPoint(x: ruleThickness - size.width - 9,
                y: text.textContainerInset.height + CGFloat(row) * text.rowHeight - offset + 3), withAttributes: attrs)
        }
    }
}

final class DiffSplitView: NSSplitView {
    override func resizeSubviews(withOldSize oldSize: NSSize) {
        let ratio = oldSize.width > dividerThickness && subviews.count == 2
            ? subviews[0].frame.width / (oldSize.width - dividerThickness) : 0.5
        super.resizeSubviews(withOldSize: oldSize)
        if subviews.count == 2 { setPosition((bounds.width - dividerThickness) * ratio, ofDividerAt: 0) }
    }
}

struct DiffHighlighting {
    let left: [[Token]]
    let right: [[Token]]
}

final class DiffPane {
    let container = NSView()
    let title = NSTextField(labelWithString: "")
    let detail = NSTextField(labelWithString: "")
    let scroll = NSScrollView()
    let text = DiffTextView()
    let ruler: DiffRuler
    private var contentWidth: CGFloat = 0
    init(source: Bool) {
        ruler = DiffRuler(scrollView: scroll, orientation: .verticalRuler)
        ruler.applyBoundsClipping()
        ruler.text = text
        ruler.ruleThickness = 58
        scroll.verticalRulerView = ruler
        scroll.hasVerticalRuler = true
        scroll.rulersVisible = true
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = false
        scroll.backgroundColor = Theme.shared.color("background")
        text.sourceSide = source
        text.isEditable = false
        text.isSelectable = true
        text.isRichText = true
        text.allowsUndo = false
        text.usesFindBar = true
        text.backgroundColor = Theme.shared.color("background")
        text.textColor = Theme.shared.color("foreground")
        text.textContainerInset = NSSize(width: 10, height: 8)
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = true
        text.autoresizingMask = []
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        text.textContainer?.containerSize = text.maxSize
        text.textContainer?.widthTracksTextView = false
        scroll.documentView = text
        title.textColor = source ? .systemRed : .systemGreen
        detail.textColor = Theme.shared.color("foreground")
        for label in [title, detail] { label.lineBreakMode = .byTruncatingMiddle }
        for view in [title, detail, scroll] {
            view.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(view)
        }
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: container.topAnchor, constant: 8),
            title.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 10),
            title.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -10),
            detail.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 4),
            detail.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            detail.trailingAnchor.constraint(equalTo: title.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: detail.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])
    }

    @discardableResult
    func show(_ snapshot: DiffSnapshot, model: TabDiff, source: Bool, inline: Bool = false,
              syntax: DiffHighlighting? = nil) -> [Range<Int>] {
        title.stringValue = (syntax == nil ? (source ? "SOURCE  ·  " : "TARGET  ·  ") : "") + snapshot.title
        detail.stringValue = snapshot.detail
        detail.toolTip = snapshot.detail + "\n" + snapshot.mode
        text.activeChange = nil
        text.inlineNumbers = []
        ruler.ruleThickness = inline ? 96 : 58
        var changes = model.changes
        // Inline blocks show all old lines, then all new ones. Keep the
        // original paired rows for intra-line ranges and syntax tokens.
        var rows: [(TabDiff.Row, Bool)] = []
        if inline {
            changes = []
            var cursor = 0
            for block in model.changes {
                for row in model.rows[cursor..<block.lowerBound] { rows.append((row, false)) }
                let start = rows.count
                for row in model.rows[block] where row.left != nil { rows.append((row, true)) }
                for row in model.rows[block] where row.right != nil { rows.append((row, false)) }
                changes.append(start..<rows.count)
                cursor = block.upperBound
            }
            for row in model.rows[cursor...] { rows.append((row, false)) }
            text.originalLines = []
            text.rowKinds = []
            for (row, old) in rows {
                let unchanged = row.kind == .equal
                let a = old || unchanged ? row.left.map { String($0 + 1) } ?? "" : ""
                let b = old ? "" : row.right.map { String($0 + 1) } ?? ""
                text.inlineNumbers.append(String(("     " + a).suffix(5)) + " " + ("     " + b).suffix(5) + " " +
                    (unchanged ? "  " : old ? "−" : "+"))
                text.originalLines.append(old ? model.left[row.left!] : model.right[row.right!])
                text.rowKinds.append(unchanged ? .equal : old ? .removed : .added)
            }
            text.lineIndices = text.originalLines.indices.map { $0 }
        } else {
            text.originalLines = source ? model.left : model.right
            text.lineIndices = model.rows.map { source ? $0.left : $0.right }
            text.rowKinds = model.rows.map(\.kind)
        }
        text.rowOffsets = []
        var string = ""
        var offset = 0
        for index in text.lineIndices {
            text.rowOffsets.append(offset)
            let line = index.map { text.originalLines[$0] } ?? ""
            let display = line.replacingOccurrences(of: "\u{2028}", with: "↵")
                .replacingOccurrences(of: "\u{2029}", with: "¶")
                .replacingOccurrences(of: "\r", with: "␍")
                .replacingOccurrences(of: "\u{000B}", with: "␋")
                .replacingOccurrences(of: "\u{000C}", with: "␌")
            string += display + "\n"
            offset += line.utf16.count + 1
        }
        let font = SettingsStore.shared.settings.font
        text.rowHeight = SettingsStore.shared.settings.lineHeight + 6
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = text.rowHeight
        paragraph.maximumLineHeight = text.rowHeight
        paragraph.lineBreakMode = .byClipping
        paragraph.tabStops = []
        paragraph.defaultTabInterval = SettingsStore.shared.settings.charWidth * CGFloat(SettingsStore.shared.settings.tabSize)
        let content = NSMutableAttributedString(string: string, attributes: [
            .font: font, .foregroundColor: Theme.shared.color("foreground"), .paragraphStyle: paragraph
        ])
        for i in text.lineIndices.indices {
            let (row, old) = inline ? rows[i] : (model.rows[i], source)
            if let syntax, let line = old ? row.left : row.right {
                let tokens = old ? syntax.left : syntax.right
                if tokens.indices.contains(line) {
                    for token in tokens[line] where token.role != .plain {
                        content.addAttribute(.foregroundColor, value: Theme.shared.color(for: token.role),
                            range: NSRange(location: text.rowOffsets[i] + token.start, length: token.end - token.start))
                    }
                }
            }
            guard row.kind == .changed, let l = row.left, let r = row.right else { continue }
            // Large single lines still get their full-line change background.
            if model.left[l].utf16.count + model.right[r].utf16.count > 20_000 { continue }
            let ranges = TabDiff.changedRanges(model.left[l], model.right[r])
            let range = old ? ranges.0 : ranges.1
            if range.length > 0 {
                content.addAttribute(.backgroundColor, value: (old ? NSColor.systemRed : NSColor.systemGreen).withAlphaComponent(0.35),
                    range: NSRange(location: text.rowOffsets[i] + range.location, length: range.length))
            }
        }
        text.textStorage?.setAttributedString(content)
        contentWidth = (text.originalLines.map { ($0 as NSString).size(withAttributes: [.font: font, .paragraphStyle: paragraph]).width }.max() ?? 0) + 30
        fitViewport()
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
        ruler.needsDisplay = true
        return changes
    }

    func applySettings() {
        title.font = .systemFont(ofSize: Theme.shared.uiFont.pointSize, weight: .semibold)
        detail.font = Theme.shared.uiFontSmall
        let font = SettingsStore.shared.settings.font
        text.rowHeight = SettingsStore.shared.settings.lineHeight + 6
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = text.rowHeight; paragraph.maximumLineHeight = text.rowHeight
        paragraph.lineBreakMode = .byClipping; paragraph.tabStops = []
        paragraph.defaultTabInterval = SettingsStore.shared.settings.charWidth * CGFloat(SettingsStore.shared.settings.tabSize)
        if let storage = text.textStorage {
            storage.addAttributes([.font: font, .foregroundColor: Theme.shared.color("foreground"), .paragraphStyle: paragraph],
                                  range: NSRange(location: 0, length: storage.length))
        }
        text.backgroundColor = Theme.shared.color("background")
        text.selectedTextAttributes = [.backgroundColor: Theme.shared.color("selection"),
                                       .foregroundColor: Theme.shared.color("selectionForeground")]
        scroll.backgroundColor = text.backgroundColor
        detail.textColor = Theme.shared.color("foreground")
        contentWidth = (text.originalLines.map { ($0 as NSString).size(withAttributes: [.font: font, .paragraphStyle: paragraph]).width }.max() ?? 0) + 30
        fitViewport(); ruler.needsDisplay = true
    }

    func fitViewport() {
        text.setFrameSize(NSSize(width: max(scroll.contentSize.width, contentWidth),
                                 height: max(scroll.contentSize.height, CGFloat(text.lineIndices.count + 1) * text.rowHeight + 16)))
    }
}

final class DiffWindow: NSWindowController, NSWindowDelegate {
    let leftPane = DiffPane(source: true)
    let rightPane = DiffPane(source: false)
    let status = LocalizedLabel("Comparing…")
    let previous = NSButton(title: L("Previous Change"), target: nil, action: nil)
    let next = NSButton(title: L("Next Change"), target: nil, action: nil)
    let refresh = NSButton(title: L("Refresh"), target: nil, action: nil)
    private(set) var model: TabDiff?
    private(set) var comparing = false
    private(set) var selectedChange = -1
    var structuredJSON = false
    var capture: (() throws -> (DiffSnapshot, DiffSnapshot)?)?
    var diskFiles: (URL, URL)?
    var onClose: (() -> Void)?
    private var task: Task<Void, Never>?
    private var revision = 0
    private var syncing = false
    private var observers: [NSObjectProtocol] = []
    private let split = DiffSplitView()

    init() {
        let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 740),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init(window: panel)
        panel.title = "Tab Diff"
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.backgroundColor = Theme.shared.color("background")
        panel.minSize = NSSize(width: 720, height: 360)
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        panel.center()
        let content = NSView()
        content.wantsLayer = true
        content.layer?.backgroundColor = Theme.shared.color("background").cgColor
        panel.contentView = content
        previous.target = self; previous.action = #selector(previousChange)
        next.target = self; next.action = #selector(nextChange)
        refresh.target = self; refresh.action = #selector(reload)
        status.textColor = Theme.shared.color("foreground")
        status.lineBreakMode = .byTruncatingTail
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let toolbar = NSStackView(views: [previous, next, refresh, status])
        toolbar.spacing = 10
        split.isVertical = true
        split.dividerStyle = .thin
        split.addArrangedSubview(leftPane.container)
        split.addArrangedSubview(rightPane.container)
        split.setHoldingPriority(.defaultLow, forSubviewAt: 0)
        split.setHoldingPriority(.defaultLow, forSubviewAt: 1)
        for view in [toolbar, split] { view.translatesAutoresizingMaskIntoConstraints = false; content.addSubview(view) }
        NSLayoutConstraint.activate([
            toolbar.topAnchor.constraint(equalTo: content.topAnchor, constant: 10),
            toolbar.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            toolbar.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            split.topAnchor.constraint(equalTo: toolbar.bottomAnchor, constant: 10),
            split.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            split.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            split.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            leftPane.container.widthAnchor.constraint(greaterThanOrEqualToConstant: 220),
            rightPane.container.widthAnchor.constraint(greaterThanOrEqualToConstant: 220)
        ])
        NotificationCenter.default.addObserver(self, selector: #selector(applySettings), name: .lightningTextSettingsChanged, object: nil)
        applySettings()
        for pane in [leftPane, rightPane] {
            pane.scroll.contentView.postsBoundsChangedNotifications = true
            observers.append(NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification,
                object: pane.scroll.contentView, queue: .main) { [weak self, weak clip = pane.scroll.contentView] _ in
                    if let clip { self?.syncScroll(from: clip) }
                })
        }
    }

    required init?(coder: NSCoder) { fatalError() }
    deinit {
        task?.cancel()
        NotificationCenter.default.removeObserver(self)
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        window?.contentView?.layoutSubtreeIfNeeded()
        split.setPosition((split.bounds.width - split.dividerThickness) / 2, ofDividerAt: 0)
        leftPane.fitViewport()
        rightPane.fitViewport()
    }

    func windowDidResize(_ notification: Notification) {
        window?.contentView?.layoutSubtreeIfNeeded()
        leftPane.fitViewport()
        rightPane.fitViewport()
    }

    @objc private func applySettings() {
        window?.appearance = SettingsStore.shared.settings.windowAppearance
        window?.backgroundColor = Theme.shared.color("background")
        window?.contentView?.layer?.backgroundColor = Theme.shared.color("background").cgColor
        status.textColor = Theme.shared.color("foreground")
        for button in [previous, next, refresh] { button.font = Theme.shared.uiFont }
        status.font = Theme.shared.uiFontSmall
        leftPane.applySettings(); rightPane.applySettings()
        if let window { Localizer.apply(to: window) }
        updateStatus()
    }

    private nonisolated static func readFiles(_ a: URL, _ b: URL) throws -> (DiffSnapshot, DiffSnapshot) {
        func read(_ url: URL) throws -> Document {
            let info = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
            guard info.isRegularFile == true, info.isSymbolicLink != true, let size = info.fileSize, size <= 16 * 1024 * 1024 else {
                throw ToolError(T("File preview requires regular files up to 16 MiB.", "对比预览仅支持 16 MiB 以内的普通文件。"))
            }
            return try Document.load(url: url, renderMarkdown: false, allowPlugin: false)
        }
        let x = try read(a), y = try read(b)
        let hex = x.binary != nil || y.binary != nil
        if hex && [x,y].contains(where: { ($0.binary?.data.count ?? $0.length) > 512 * 1024 }) {
            throw ToolError(T("Hex preview is limited to 512 KiB.", "十六进制预览上限为 512 KiB。"))
        }
        return (try DiffSnapshot.capture(x, tabNumber: 1, asHex: hex),
                try DiffSnapshot.capture(y, tabNumber: 2, asHex: hex))
    }

    @objc func reload() {
        task?.cancel()
        revision += 1
        let current = revision
        comparing = false
        do {
            let tabs = try capture?(), files = diskFiles
            guard tabs != nil || files != nil else {
                status.stringValue = L("A compared tab was closed or changed mode. Choose Diff Source and Diff Target again.")
                refresh.isEnabled = false
                return
            }
            comparing = true
            previous.isEnabled = false
            next.isEnabled = false
            status.stringValue = files == nil ? L("Comparing current tab contents…") : T("Comparing files…", "正在对比文件…")
            let json = structuredJSON
            task = Task.detached(priority: .userInitiated) { [weak self] in
                let left: DiffSnapshot, right: DiffSnapshot
                do {
                    if let (a,b) = files {
                        (left,right) = try Self.readFiles(a,b)
                    } else if let (source,target) = tabs {
                        left = json ? try source.canonicalJSON() : source
                        if Task.isCancelled { return }
                        right = json ? try target.canonicalJSON() : target
                    } else { return }
                } catch {
                    await MainActor.run { [weak self] in
                        guard let self, self.revision == current else { return }
                        self.comparing = false
                        self.status.stringValue = error.localizedDescription
                    }
                    return
                }
                guard let model = TabDiff.compare(left.text, right.text, cancelled: { Task.isCancelled }) else { return }
                await MainActor.run { [weak self] in
                    guard let self, self.revision == current else { return }
                    self.comparing = false
                    self.model = model
                    self.selectedChange = -1
                    self.syncing = true
                    self.leftPane.show(left, model: model, source: true)
                    self.rightPane.show(right, model: model, source: false)
                    self.syncing = false
                    self.window?.title = "\(left.title) ↔ \(right.title) — " + (json ? "JSON Diff" : "Diff")
                    self.status.toolTip = left.mode + " ↔ " + right.mode + "\nRead-only snapshot. Refresh after editing the original tabs."
                    self.updateStatus()
                    if !model.changes.isEmpty { self.nextChange() }
                }
            }
        } catch { status.stringValue = "Could not compare. \(error.localizedDescription)" }
    }

    private func syncScroll(from clip: NSClipView) {
        guard !syncing else { return }
        syncing = true
        defer { syncing = false }
        let other = clip === leftPane.scroll.contentView ? rightPane : leftPane
        other.scroll.contentView.scroll(to: NSPoint(x: other.scroll.contentView.bounds.minX, y: clip.bounds.minY))
        other.scroll.reflectScrolledClipView(other.scroll.contentView)
        leftPane.ruler.needsDisplay = true
        rightPane.ruler.needsDisplay = true
    }

    @objc func closeTabAction(_ sender: Any?) { window?.performClose(sender) }

    @objc func nextChange() { moveChange(1) }
    @objc func previousChange() { moveChange(-1) }

    private func moveChange(_ delta: Int) {
        guard let model, !model.changes.isEmpty else { return }
        selectedChange = (selectedChange + delta + model.changes.count) % model.changes.count
        let range = model.changes[selectedChange]
        for pane in [leftPane, rightPane] {
            pane.text.activeChange = range
            let y = max(0, CGFloat(range.lowerBound) * pane.text.rowHeight - pane.text.rowHeight * 2)
            let rect = pane.scroll.contentView.constrainBoundsRect(NSRect(origin: NSPoint(x: pane.scroll.contentView.bounds.minX, y: y),
                                                                          size: pane.scroll.contentSize))
            pane.scroll.contentView.scroll(to: rect.origin)
            pane.scroll.reflectScrolledClipView(pane.scroll.contentView)
            pane.text.needsDisplay = true
        }
        updateStatus()
    }

    private func updateStatus() {
        guard let model else { return }
        previous.isEnabled = !model.changes.isEmpty
        next.isEnabled = !model.changes.isEmpty
        let summary = model.changes.isEmpty ? T("Identical content", "内容相同") :
            T("\(model.changes.count) changes · \(max(1, selectedChange + 1))/\(model.changes.count)",
              "\(model.changes.count) 处差异 · \(max(1, selectedChange + 1))/\(model.changes.count)")
        status.stringValue = summary + T(" · Read-only snapshot", " · 只读快照") + (model.coarse ? T(" · Large changed blocks grouped", " · 大块差异已合并显示") : "")
    }

    func windowWillClose(_ notification: Notification) {
        task?.cancel()
        revision += 1
        comparing = false
        onClose?()
    }
}
