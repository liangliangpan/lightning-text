import AppKit

private struct GitDiffResult {
    var notice = ""
    var mode = ""
    var model: TabDiff?
    var tokens: DiffHighlighting?
    var available = true

    static func load(provider: NSObject, syntax: SyntaxDefinition, limitMessage: String) -> GitDiffResult {
        let read = NSSelectorFromString("readVersions")
        guard let data = provider.perform(read)?.takeUnretainedValue() as? [String: String] else {
            return GitDiffResult(notice: "Git History unavailable", available: false)
        }
        if let error = data["error"] { return GitDiffResult(notice: error) }
        if let note = data["notice"], !note.isEmpty { return GitDiffResult(notice: note, available: false) }
        let a = data["left"] ?? "", b = data["right"] ?? ""
        for string in [a, b] {
            var lines = 1, width = 0
            for byte in string.utf8 {
                if byte == 10 { lines += 1; width = 0 } else { width += 1 }
                if lines > 3000 || width > 8192 {
                    return GitDiffResult(notice: limitMessage)
                }
            }
        }
        guard let diff = TabDiff.compare(a, b, emptyFileHasNoLines: true, cancelled: { Task.isCancelled }) else {
            return GitDiffResult()
        }
        // Avoid a long regex or attribute pass for generated or minified files.
        func highlight(_ lines: [String]) -> [[Token]] {
            var state: Int32 = 0, budget = 6000
            var result = [[Token]]()
            for line in lines {
                if Task.isCancelled || budget <= 0 { break }
                if line.utf8.count > 512 { result.append([]); state = 0; continue }
                let parsed = syntax.tokenize(line: line, startState: state)
                state = parsed.endState
                budget -= parsed.tokens.count
                result.append(parsed.tokens)
            }
            return result
        }
        let tokens = DiffHighlighting(left: highlight(diff.left), right: highlight(diff.right))
        return GitDiffResult(mode: data["mode"] ?? "", model: diff, tokens: tokens)
    }
}

final class GitDiffView: NSView {
    let root: URL
    let path: String
    let group: String
    private let provider: NSObject
    var pinned: Bool
    var url: URL { root.appendingPathComponent(path, isDirectory: false) }
    var tabTitle: String { (pinned ? "" : "◇ ") + url.lastPathComponent + " · " + label }
    private var label: String {
        switch group {
        case "staged": return T("Staged", "已暂存")
        case "conflict": return T("Conflict", "冲突")
        default: return T("Changes", "更改")
        }
    }
    private weak var host: MainWindowController?
    private let count = NSTextField(labelWithString: "")
    private let note = NSTextField(wrappingLabelWithString: "")
    private let previous = NSButton(), next = NSButton(), toggle = NSButton(), stage = NSButton(), file = NSButton()
    private var buttons: [NSButton] { [previous, next, toggle, stage, file] }
    private var left: DiffPane?, right: DiffPane?
    private var result: GitDiffResult?
    private var changes: [Range<Int>] = []
    private var selected = 0
    private var inline = false
    private var syncing = false
    private var task: Task<Void, Never>?
    private var generation = 0
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    init?(options: NSDictionary, host: MainWindowController) {
        guard let root = options["root"] as? URL, let path = options["path"] as? String,
              let group = options["group"] as? String, let provider = options["source"] as? NSObject else { return nil }
        self.root = root
        self.path = path
        self.group = group
        self.provider = provider
        self.host = host
        pinned = options["pin"] as? Bool ?? false
        super.init(frame: .zero)
        func setup(_ button: NSButton, _ id: String, _ symbol: String, _ title: String, _ action: Selector) {
            button.identifier = .init("git.diff." + id)
            button.target = self
            button.action = action
            button.toolTip = title
            button.setAccessibilityLabel(title)
            button.title = ""
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
            button.imagePosition = .imageOnly
            button.bezelStyle = .texturedRounded
            button.isEnabled = false
            addSubview(button)
        }
        setup(previous, "previous", "chevron.up", T("Previous Change", "上一处更改"), #selector(navigate(_:)))
        setup(next, "next", "chevron.down", T("Next Change", "下一处更改"), #selector(navigate(_:)))
        setup(toggle, "layout", "rectangle.split.1x2", T("Switch to Inline", "切换到行内对比"), #selector(changeLayout))
        let staged = group == "staged"
        setup(stage, "stage", staged ? "minus" : "plus",
              staged ? T("Unstage Changes", "取消暂存") : T("Stage Changes", "暂存更改"), #selector(toggleStage))
        stage.isHidden = group == "conflict"
        setup(file, "file", "doc.text", group == "conflict" ? T("Open File to Resolve", "打开文件解决冲突") :
            T("Open File", "打开文件"), #selector(openFile))
        count.lineBreakMode = .byTruncatingMiddle
        note.alignment = .center
        addSubview(count)
        addSubview(note)
        wantsLayer = true
        applySettings()
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            generation += 1
            task?.cancel()
            task = nil
            result = nil
            changes.removeAll()
            removePanes()
        } else {
            applySettings()
            reload()
        }
    }

    private func removePanes() {
        for pane in [left, right].compactMap({ $0 }) {
            NotificationCenter.default.removeObserver(self, name: NSView.boundsDidChangeNotification, object: pane.scroll.contentView)
            pane.container.removeFromSuperview()
        }
        left = nil
        right = nil
    }

    func reload() {
        guard window != nil else { return }
        task?.cancel()
        generation += 1
        let serial = generation, syntax = SyntaxRegistry.syntax(forURL: url)
        stage.isEnabled = false
        if result == nil {
            for button in buttons { button.isEnabled = false }
            note.isHidden = false
            count.stringValue = path
            note.stringValue = T("Comparing…", "正在对比…")
        }
        let source = provider
        let limitMessage = T("Preview limited to 3,000 lines and 8 KiB per line.", "预览限 3000 行，每行限 8 KiB。")
        task = Task.detached(priority: .userInitiated) { [weak self] in
            // Coalesce rapid row changes before starting any Git process.
            do { try await Task.sleep(nanoseconds: 45_000_000) } catch { return }
            let value = GitDiffResult.load(provider: source, syntax: syntax, limitMessage: limitMessage)
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self, serial == self.generation else { return }
                self.task = nil
                self.stage.isEnabled = value.available && self.group != "conflict"
                self.file.isEnabled = self.canOpen
                if let model = value.model, let old = self.result?.model, value.mode == self.result?.mode,
                   model.left == old.left, model.right == old.right { return }
                self.result = value
                self.selected = 0
                self.render()
            }
        }
    }

    private var canOpen: Bool {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { return false }
        return values.isRegularFile == true && values.isSymbolicLink != true &&
            url.resolvingSymlinksInPath().pathComponents.starts(with: root.resolvingSymlinksInPath().pathComponents)
    }

    func applySettings() {
        let theme = Theme.shared
        layer?.backgroundColor = theme.color("background").cgColor
        count.font = theme.uiFontSmall
        note.font = theme.uiFont
        count.textColor = theme.color("foreground")
        note.textColor = count.textColor
        if result != nil { render() }
    }

    override func layout() {
        super.layout()
        var x = bounds.width - 8
        for button in buttons.reversed() where !button.isHidden {
            x -= 32
            button.frame = NSRect(x: x, y: 6, width: 30, height: 24)
        }
        count.frame = NSRect(x: 10, y: 10, width: max(0, x - 16), height: 20)
        let body = NSRect(x: 0, y: 36, width: bounds.width, height: max(0, bounds.height - 36))
        note.frame = NSRect(x: 14, y: body.minY + 18, width: max(0, bounds.width - 28), height: max(0, body.height - 36))
        let width = inline ? body.width : floor((body.width - 1) / 2)
        left?.container.frame = NSRect(x: 0, y: body.minY, width: width, height: body.height)
        right?.container.frame = NSRect(x: body.width - width, y: body.minY, width: width, height: body.height)
        for pane in [left, right].compactMap({ $0 }) {
            pane.container.layoutSubtreeIfNeeded()
            pane.fitViewport()
        }
    }

    private func makePane(source: Bool) -> DiffPane {
        let pane = DiffPane(source: source)
        pane.applySettings()
        addSubview(pane.container)
        pane.scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled(_:)),
            name: NSView.boundsDidChangeNotification, object: pane.scroll.contentView)
        return pane
    }

    private func render() {
        removePanes()
        count.stringValue = path
        note.stringValue = result?.notice ?? ""
        note.isHidden = result?.model != nil
        toggle.isEnabled = result?.model != nil
        next.isEnabled = result?.model?.changes.isEmpty == false
        previous.isEnabled = next.isEnabled
        guard let result, let model = result.model else { return }
        let a = group == "conflict" ? T("Ours", "我方") : group == "staged" ? "HEAD" : T("Index", "暂存区")
        let b = group == "conflict" ? T("Theirs", "对方") : group == "staged" ? T("Index", "暂存区") : T("Working Tree", "工作区")
        let detail = path + (result.mode.isEmpty ? "" : " · " + result.mode)
        if !inline {
            let pane = makePane(source: true)
            left = pane
            pane.show(.init(title: a, detail: detail, text: "", mode: label), model: model, source: true, syntax: result.tokens)
        }
        let pane = makePane(source: false)
        right = pane
        changes = pane.show(.init(title: inline ? "\(a) → \(b)" : b, detail: detail, text: "", mode: label),
                            model: model, source: false, inline: inline, syntax: result.tokens)
        needsLayout = true
        layoutSubtreeIfNeeded()
        showChange()
    }

    @objc private func scrolled(_ notification: Notification) {
        guard !syncing, let clip = notification.object as? NSClipView else { return }
        left?.ruler.needsDisplay = true
        right?.ruler.needsDisplay = true
        guard let left, let right else { return }
        syncing = true
        defer { syncing = false }
        let other = clip === left.scroll.contentView ? right.scroll : left.scroll
        other.contentView.scroll(to: NSPoint(x: other.contentView.bounds.minX, y: clip.bounds.minY))
        other.reflectScrolledClipView(other.contentView)
    }

    private func showChange() {
        guard !changes.isEmpty else {
            count.stringValue = T("No text differences", "文本无差异")
            return
        }
        let block = changes[selected]
        count.stringValue = "\(selected + 1) / \(changes.count)  ·  " + label +
            (result?.model?.coarse == true ? T(" · Grouped", " · 已合并大块差异") : "")
        for pane in [left, right].compactMap({ $0 }) {
            pane.text.activeChange = block
            let clip = pane.scroll.contentView
            var rect = clip.bounds
            rect.origin.y = max(0, CGFloat(block.lowerBound - 2) * pane.text.rowHeight)
            clip.scroll(to: clip.constrainBoundsRect(rect).origin)
            pane.scroll.reflectScrolledClipView(clip)
            pane.text.needsDisplay = true
        }
    }

    @objc private func navigate(_ button: NSButton) {
        guard !changes.isEmpty else { return }
        selected = (selected + (button === next ? 1 : -1) + changes.count) % changes.count
        showChange()
    }

    @objc private func changeLayout() {
        inline.toggle()
        toggle.toolTip = inline ? T("Switch to Side by Side", "切换到并排对比") : T("Switch to Inline", "切换到行内对比")
        toggle.setAccessibilityLabel(toggle.toolTip)
        toggle.image = NSImage(systemSymbolName: inline ? "rectangle.split.2x1" : "rectangle.split.1x2",
                               accessibilityDescription: toggle.toolTip)
        render()
    }

    @objc private func toggleStage() { _ = provider.perform(NSSelectorFromString("toggleStaging")) }
    @objc private func openFile() { if canOpen { host?.openGitFile(url) } }
}
