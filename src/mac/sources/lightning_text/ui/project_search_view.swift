import AppKit

/// Mounted lazily in the main window's sidebar. Keep state when changing views.
final class ProjectSearchView: NSView, NSTextFieldDelegate {
    private let formScroll = NSScrollView()
    private let form = FlippedContainer()
    private let queryRow = FindInputRow(symbol: "magnifyingglass")
    private let replaceRow = FindInputRow(symbol: "arrow.turn.down.right")
    var query: SearchInput { queryRow.input }
    var replacement: SearchInput { replaceRow.input }
    let whereField = NSComboBox()
    let includeField = NSTextField()
    let excludeField = NSTextField()
    let caseButton = FindButton()
    let regexButton = FindButton()
    let wordButton = FindButton()
    let preserveButton = FindButton()
    let replaceButton = FindButton()
    private let searchButton = FindButton()
    private let disclosure = FindButton()
    private let filterButton = FindButton()
    private let folderButton = FindButton()
    private let scope = NSTextField(labelWithString: "")
    let status = NSTextField(wrappingLabelWithString: "")
    let largeFiles = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    let skipped = NSButton(title: "", target: nil, action: nil)
    private let omissions = NSPopover()
    let results = ProjectResultsView()
    private(set) var result = ProjectSearchResult()
    private(set) var searching = false { didSet { updateSearchButton() } }
    private var task: Task<Void, Never>?
    private var revision = 0
    private var searchedSignature = ""
    var root: URL? {
        didSet {
            updateScope()
            if root != oldValue { resetScope() }
        }
    }
    var snapshots: (SearchScope) -> [SearchSource] = { _ in [] }
    var onOpen: ((ProjectSearchHit) -> String?)?
    var onChooseFolder: (() -> Void)?
    var onClose: (() -> Void)?
    var onReplace: (([SearchSource], TextSearch, String, ProjectSearchHit?) throws -> (Int, Int))?
    var options: SearchOptions {
        SearchOptions(regex: regexButton.state == .on, caseSensitive: caseButton.state == .on,
                      wholeWord: wordButton.state == .on, wrap: SearchPreferences.shared.options.wrap, preserveCase: preserveButton.state == .on)
    }
    private var signature: String {
        [query.stringValue, whereField.stringValue, includeField.stringValue, excludeField.stringValue,
         String(describing: [options.regex, options.caseSensitive, options.wholeWord, largeFiles.state == .on])].joined(separator: "\u{0}")
    }
    override var isFlipped: Bool { true }

    init(root: URL?) {
        self.root = root
        super.init(frame: .zero)
        formScroll.drawsBackground = false
        formScroll.hasVerticalScroller = true
        formScroll.autohidesScrollers = true
        formScroll.scrollerStyle = .overlay
        formScroll.documentView = form
        addSubview(formScroll)
        addSubview(status)
        addSubview(results)
        form.addSubview(largeFiles)
        largeFiles.target = self
        largeFiles.action = #selector(changeLargeFiles)
        addSubview(skipped)
        skipped.target = self
        skipped.action = #selector(showOmissions)
        skipped.isBordered = false
        skipped.isHidden = true
        for view in [queryRow, replaceRow, whereField, includeField, excludeField, scope] as [NSView] {
            form.addSubview(view)
        }
        for (button, action) in [(disclosure, #selector(toggleReplacement)), (searchButton, #selector(findOrCancel)), (replaceButton, #selector(replaceAll)),
                                 (folderButton, #selector(chooseFolder)), (filterButton, #selector(toggleFilters))] {
            button.target = self
            button.action = action
            form.addSubview(button)
        }
        for button in [caseButton, wordButton, regexButton, preserveButton] {
            button.target = self
            button.action = #selector(toggleOption(_:))
            form.addSubview(button)
        }
        searchButton.isAction = true
        replaceButton.isAction = true
        replaceButton.isEnabled = false
        replaceButton.alphaValue = 0.55
        folderButton.symbol = "folder"
        filterButton.symbol = "line.3.horizontal.decrease.circle"
        status.maximumNumberOfLines = 2
        status.lineBreakMode = .byTruncatingTail
        scope.lineBreakMode = .byTruncatingMiddle
        query.history = { SearchPreferences.shared.queries }
        replacement.shiftReturnInsertsNewline = true
        replacement.history = { SearchPreferences.shared.replacements }
        query.stringValue = SearchPreferences.shared.queries.first ?? ""
        replacement.stringValue = SearchPreferences.shared.replacements.first ?? ""
        query.onChange = { [weak self] in self?.invalidateResults() }
        replacement.onChange = { [weak self] in self?.needsLayout = true }
        for row in [queryRow, replaceRow] {
            row.history.target = self
            row.history.action = #selector(chooseHistory(_:))
            row.input.onCommand = { [weak self] event in self?.handleKey(event) ?? false }
        }
        for field in [whereField, includeField, excludeField] {
            field.target = self
            field.action = #selector(startSearch)
            field.delegate = self
        }
        updateVisibility()
        whereField.nextKeyView = query.textView
        whereField.stringValue = root == nil ? "<open files>" : "<open folders>"
        results.onOpen = { [weak self] hit in
            if let message = self?.onOpen?(hit) { self?.showMessage(message) }
        }
        results.onReplace = { [weak self] hit, wholeFile in self?.replace(hit, wholeFile: wholeFile) }
        let saved = SearchPreferences.shared.options
        caseButton.isOn = saved.caseSensitive
        regexButton.isOn = saved.regex
        wordButton.isOn = saved.wholeWord
        preserveButton.isOn = saved.preserveCase
        showMessage(L("Enter a query and press Return."))
        rebuildHistory()
        applySettings()
    }

    required init?(coder: NSCoder) { fatalError() }
    deinit { task?.cancel() }

    @objc private func changeLargeFiles() { updateFilterIndicator(); invalidateResults() }

    @objc private func showOmissions() {
        guard result.skipped > 0 else { return }
        let content = NSViewController()
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 440, height: min(370, CGFloat(result.skipped) * 64 + 28)))
        scroll.hasVerticalScroller = true
        let list = NSTextView(frame: scroll.bounds)
        list.isEditable = false
        list.isVerticallyResizable = true
        list.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        list.textContainerInset = NSSize(width: 12, height: 12)
        list.autoresizingMask = .width
        list.textContainer?.widthTracksTextView = true
        let rows = NSMutableAttributedString()
        let deferred = result.deferredTabs.map { ($0, ProjectSearchResult.Reason.context) }
        for (name, reason) in result.omissions.map({ ($0.url.path, $0.reason) }) + deferred {
            rows.append(NSAttributedString(string: reason.title + "\n", attributes: [
                .font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: NSColor.labelColor]))
            rows.append(NSAttributedString(string: name + "\n\n", attributes: [
                .font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor]))
        }
        list.textStorage?.setAttributedString(rows)
        scroll.documentView = list
        if result.needsFullSearch {
            let button = NSButton(title: T("Search entire files once…", "仅本次读取全文搜索…"), target: self, action: #selector(confirmFullSearch))
            button.sizeToFit()
            let wrapper = NSView(frame: NSRect(x: 0, y: 0, width: 440, height: scroll.frame.height + 42))
            button.setFrameOrigin(NSPoint(x: 10, y: 8))
            scroll.setFrameOrigin(NSPoint(x: 0, y: 42))
            wrapper.addSubview(scroll)
            wrapper.addSubview(button)
            content.view = wrapper
        } else { content.view = scroll }
        omissions.behavior = .transient
        omissions.contentViewController = content
        omissions.show(relativeTo: skipped.bounds, of: skipped, preferredEdge: .maxX)
    }

    private func showMessage(_ message: String) {
        status.stringValue = message
        status.toolTip = message
        needsLayout = true
    }

    var sshLabel: String? { didSet { updateScope() } }
    private func updateScope() {
        let whereText = whereField.stringValue
        let folder = whereText.isEmpty || whereText == "<open folders>" || whereText == "<project>"
        let target = whereText == "<current file>" ? T("Current file", "当前文件") :
            (whereText == "<open files>" || (folder && root == nil) ? T("Open files", "已打开的文件") :
                T("Local · ", "本地 · ") + (folder ? (root?.lastPathComponent ?? "") : whereText))
        let remote = sshLabel.map { T("SSH · \($0) — open tabs only", "SSH · \($0) 仅已打开标签") } ?? ""
        let filters = [includeField.stringValue, excludeField.stringValue.isEmpty ? "" : "−" + excludeField.stringValue,
                       largeFiles.state == .on ? ">16 MiB" : ""].filter { !$0.isEmpty }
        scope.stringValue = ([target] + filters).joined(separator: "  ·  ") + (remote.isEmpty ? "" : "   ·   " + T("SSH tabs only", "SSH 仅已打开标签"))
        scope.toolTip = ([folder ? root?.path ?? target : whereText] + filters).joined(separator: "\n") + (remote.isEmpty ? "" : "\n" + remote)
        needsLayout = true
    }

    func applySettings() {
        let theme = Theme.shared
        for field in [whereField, includeField, excludeField] { field.font = theme.uiFont }
        for field in [scope, status] { field.font = theme.uiFontSmall }
        scope.textColor = theme.chromeColor("sidebarMutedForeground")
        status.textColor = theme.chromeColor("sidebarForeground")
        largeFiles.title = T("Include large files (>16 MiB)", "搜索大文件（超过 16 MiB）")
        largeFiles.font = theme.uiFontSmall
        largeFiles.toolTip = T("Large disk matches are read-only. Open the file to replace.", "大文件磁盘匹配项只读，打开文件后可替换。")
        skipped.font = theme.uiFontSmall
        skipped.contentTintColor = theme.chromeColor("accent")
        queryRow.updateColors()
        replaceRow.updateColors()
        query.textView.placeholder = L("Find")
        replacement.textView.placeholder = L("Replace")
        query.textView.setAccessibilityLabel(L("Find"))
        replacement.textView.setAccessibilityLabel(L("Replace"))
        query.toolTip = L("Find · ⌃Enter for a newline · ↑/↓ for history")
        replacement.toolTip = L("Replace · ⇧Enter or ⌃Enter for a newline · ↑/↓ for history")
        whereField.setAccessibilityLabel(L("Where:"))
        whereField.toolTip = L("Comma-separated folders, files, *.swift, -build/, <open files>, <current file>. Quote paths containing commas.")
        includeField.placeholderString = T("Include files  ·  *.swift, *.md", "包含文件  ·  *.swift, *.md")
        excludeField.placeholderString = T("Exclude files  ·  build/, *.log", "排除文件  ·  build/, *.log")
        includeField.setAccessibilityLabel(includeField.placeholderString)
        excludeField.setAccessibilityLabel(excludeField.placeholderString)
        caseButton.title = "Aa"
        wordButton.title = T("Word", "全词")
        regexButton.title = ".*"
        preserveButton.title = "aA"
        caseButton.toolTip = L("Case sensitive (⌥⌘C)")
        wordButton.toolTip = L("Whole word (⌥⌘W)")
        regexButton.toolTip = L("Regular expression (⌥⌘R)")
        preserveButton.toolTip = L("Match the original capitalization (⌥⌘A)")
        replaceButton.toolTip = L("Replace all matches (⌃⌥Enter)")
        folderButton.toolTip = L("Choose Folder…")
        filterButton.toolTip = T("Scope, file patterns and large files", "搜索范围、过滤规则和大文件")
        disclosure.toolTip = L("Replace")
        for button in [disclosure, caseButton, wordButton, regexButton, preserveButton, searchButton, replaceButton, folderButton, filterButton] {
            button.setAccessibilityLabel(button.toolTip)
            button.contentTintColor = theme.chromeColor("panelForeground")
            button.needsDisplay = true
        }
        updateSearchButton()
        updateFilterIndicator()
        results.applySettings()
        if !searchedSignature.isEmpty { updateResultStatus() }
        else if searching { showMessage(L("Searching…")) }
        else { showMessage(L(status.stringValue)) }
    }

    private func updateSearchButton() {
        searchButton.toolTip = searching ? L("Cancel Search") : L("Find")
        searchButton.setAccessibilityLabel(searchButton.toolTip)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let w = max(1, bounds.width - 16)
        let line = Theme.shared.uiLineHeight
        let small = bounds.height < 335
        let gap: CGFloat = small ? 3 : 6
        let desired = ceil((L("Replace All") as NSString).size(withAttributes: [
            .font: NSFont.systemFont(ofSize: Theme.shared.uiFont.pointSize, weight: .medium)
        ]).width) + 16
        let compact = w - desired < 146
        let actionWidth = compact ? 36 : desired
        func configure(_ button: FindButton, title: String, icon: String) {
            let label = compact ? "" : title
            if button.title != label { button.title = label }
            button.symbol = compact ? icon : nil
            let position: NSControl.ImagePosition = compact ? .imageOnly : .noImage
            if button.imagePosition != position { button.imagePosition = position }
        }
        configure(searchButton, title: searching ? L("Cancel") : L("Find"), icon: searching ? "stop.fill" : "magnifyingglass")
        configure(replaceButton, title: L("Replace All"), icon: "arrow.triangle.2.circlepath")
        var y: CGFloat = 7
        for (row, button) in [(queryRow, searchButton), (replaceRow, replaceButton)] where !row.isHidden {
            let height = min(row.inputHeight, small ? line + 14 : line * 3 + 16)
            row.frame = NSRect(x: 9, y: y, width: max(1, w - actionWidth - 5), height: height)
            button.frame = NSRect(x: row.frame.maxX + 5, y: y, width: actionWidth, height: height)
            y += height + gap
        }
        disclosure.frame = NSRect(x: 8, y: y, width: 25, height: line + 6)
        let optionWidth = min(56, floor((w - 58) / (disclosure.isOn ? 4 : 3)))
        let word = optionWidth < 50 && !Localizer.chinese ? "“w”" : T("Word", "全词")
        if wordButton.title != word { wordButton.title = word }
        for (i, option) in [caseButton, wordButton, regexButton, preserveButton].enumerated() {
            option.frame = NSRect(x: 34 + CGFloat(i) * optionWidth, y: y, width: optionWidth - 2, height: line + 6)
        }
        filterButton.frame = NSRect(x: w - 21, y: y, width: 30, height: line + 6)
        y += line + 6 + gap
        let fieldHeight = max(24, line + 6)
        if filterButton.isOn {
            whereField.frame = NSRect(x: 9, y: y, width: max(1, w - 34), height: fieldHeight)
            folderButton.frame = NSRect(x: w - 21, y: y, width: 30, height: fieldHeight)
            y += fieldHeight + gap
            for field in [includeField, excludeField] {
                field.frame = NSRect(x: 9, y: y, width: w, height: fieldHeight)
                y += fieldHeight + gap
            }
            largeFiles.frame = NSRect(x: 10, y: y, width: w - 2, height: line + 5)
            y += line + 7
        }
        scope.frame = NSRect(x: 10, y: y, width: w - 2, height: line + 2)
        y += line + 4
        let skipWidth = skipped.isHidden ? 0 : min(w * 0.48, ceil(skipped.fittingSize.width) + 7)
        let statusHeight = small ? line + 1 : min(2 * line + 5, ceil(status.cell?.cellSize(forBounds:
            NSRect(x: 0, y: 0, width: w - 2 - skipWidth, height: 100)).height ?? line) + 3)
        // Keep at least two matches visible on short windows. Only the form
        // scrolls when extra filters or multiline fields need more room.
        let top = min(y, max(0, bounds.height - statusHeight - 2 * (line + 7) - 6))
        formScroll.frame = NSRect(x: 0, y: 0, width: bounds.width, height: top)
        form.frame = NSRect(x: 0, y: 0, width: bounds.width, height: y)
        if revealFilters {
            revealFilters = false
            form.scrollToVisible(includeField.frame.union(excludeField.frame))
        }
        y = top
        status.frame = NSRect(x: 10, y: y, width: w - 2 - skipWidth, height: statusHeight)
        skipped.frame = NSRect(x: status.frame.maxX, y: y, width: skipWidth, height: statusHeight)
        y += statusHeight + 3
        results.frame = NSRect(x: 5, y: y, width: max(1, bounds.width - 8), height: max(0, bounds.height - y))
    }

    func ownsFieldEditor(_ responder: NSView) -> Bool {
        [whereField, includeField, excludeField].contains { $0.currentEditor() === responder }
    }

    func close() { onClose?() }

    func seed(_ text: String) {
        guard query.stringValue != text else { return }
        query.stringValue = text
        invalidateResults()
    }

    func setFolder(_ url: URL?) {
        if root != url { root = url }
        else { resetScope() }
    }
    private func resetScope() {
        whereField.stringValue = root == nil ? "<open files>" : "<open folders>"
        updateScope()
        invalidateResults()
        showMessage(L("Folder changed. Press Find to search."))
    }

    private func rebuildHistory() {
        queryRow.setHistory(SearchPreferences.shared.queries, title: "Find history")
        replaceRow.setHistory(SearchPreferences.shared.replacements, title: "Replacement history")
        let location = whereField.stringValue
        whereField.removeAllItems()
        var seen = Set<String>()
        whereField.addItems(withObjectValues: (["<open folders>", "<open files>", "<current file>"] + SearchPreferences.shared.locations)
            .filter { seen.insert($0).inserted })
        whereField.stringValue = location
    }

    @objc private func chooseHistory(_ sender: NSPopUpButton) {
        let row = sender === queryRow.history ? queryRow : replaceRow
        let values = row.input.history()
        guard let index = sender.selectedItem?.tag, sender.indexOfSelectedItem > 0, values.indices.contains(index) else { return }
        row.input.stringValue = values[index]
        if row === queryRow { invalidateResults() }
        row.input.focus()
        needsLayout = true
    }

    @objc private func toggleOption(_ sender: FindButton) {
        sender.isOn.toggle()
        if sender !== preserveButton { invalidateResults() }
    }

    @objc func toggleReplacement() {
        disclosure.isOn.toggle()
        updateVisibility()
        if disclosure.isOn { replacement.focus() } else { query.focus() }
    }

    private func updateVisibility() {
        disclosure.symbol = disclosure.isOn ? "chevron.down" : "chevron.right"
        for view in [replaceRow, replaceButton, preserveButton] as [NSView] { view.isHidden = !disclosure.isOn }
        for view in [whereField, folderButton, includeField, excludeField, largeFiles] as [NSView] { view.isHidden = !filterButton.isOn }
        query.textView.nextKeyView = disclosure.isOn ? replacement.textView : (filterButton.isOn ? whereField : nil)
        replacement.textView.nextKeyView = filterButton.isOn ? whereField : query.textView
        needsLayout = true
    }

    private var revealFilters = false
    @objc func toggleFilters() {
        filterButton.isOn.toggle()
        revealFilters = filterButton.isOn
        updateVisibility()
        updateFilterIndicator()
        whereField.nextKeyView = filterButton.isOn ? includeField : query.textView
        includeField.nextKeyView = excludeField
        excludeField.nextKeyView = query.textView
        needsLayout = true
    }

    private func updateFilterIndicator() {
        updateScope()
        let filtered = largeFiles.state == .on || !includeField.stringValue.isEmpty || !excludeField.stringValue.isEmpty
        filterButton.symbol = filterButton.isOn || filtered ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle"
        filterButton.contentTintColor = Theme.shared.chromeColor(filtered ? "accent" : "panelForeground")
    }

    func controlTextDidChange(_ obj: Notification) {
        updateFilterIndicator()
        invalidateResults()
    }
    @objc private func chooseFolder() { onChooseFolder?() }
    @objc private func findOrCancel() { searching ? cancelSearch() : startSearch() }

    private func invalidateResults() {
        task?.cancel()
        revision += 1
        searching = false
        searchedSignature = ""
        omissions.close()
        omissions.contentViewController = nil
        skipped.isHidden = true
        result = ProjectSearchResult()
        results.update(result)
        replaceButton.isEnabled = false
        replaceButton.alphaValue = 0.55
        queryRow.hasError = false
        showMessage(L("Search changed. Press Find to update results."))
    }

    @objc private func confirmFullSearch() {
        omissions.close()
        let alert = NSAlert()
        alert.messageText = T("Search entire large files?", "读取整个大文件进行搜索？")
        alert.informativeText = T("Regex, multiline or non-UTF-8 searches can require several times the file size in memory. This applies to this search only.",
                                  "正则、多行或非 UTF-8 搜索可能占用文件大小数倍的内存。授权仅限本次搜索。")
        alert.addButton(withTitle: L("Cancel"))
        alert.addButton(withTitle: T("Search Once", "仅本次搜索"))
        if alert.runModal() == .alertSecondButtonReturn { runSearch(allowFullSearch: true) }
    }

    @objc func startSearch() { runSearch(allowFullSearch: false) }
    private func runSearch(allowFullSearch: Bool) {
        updateFilterIndicator()
        invalidateResults()
        let current = revision
        guard !query.stringValue.isEmpty else { showMessage(L("Enter a query.")); return }
        let expression: NSRegularExpression
        let scope: SearchScope
        do {
            expression = try TextSearch(query.stringValue, options: options).expression
            var parsed = try SearchScope(whereField.stringValue, root: root)
            func patterns(_ field: NSTextField) -> [String] {
                field.stringValue.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
            }
            parsed.include += patterns(includeField)
            parsed.exclude += patterns(excludeField)
            scope = parsed
        } catch {
            queryRow.hasError = true
            showMessage(error.localizedDescription)
            return
        }
        SearchPreferences.shared.options = options
        SearchPreferences.shared.remember(query: query.stringValue, location: whereField.stringValue)
        rebuildHistory()
        let inputs = snapshots(scope), root = root, searchSignature = signature
        let excluded = PluginLibrary.shared.plugins.filter(\.enabled)
            .flatMap { $0.manifest.document?.extensions ?? [] }.map { "." + $0 }
        let includeLarge = largeFiles.state == .on
        let singleLine = !options.regex && !query.stringValue.contains(where: \.isNewline)
        searching = true
        showMessage(L("Searching…"))
        task = Task.detached(priority: .userInitiated) { [weak self] in
            let result = ProjectSearch.search(root: root, snapshots: inputs, expression: expression,
                scope: scope, excludedSuffixes: excluded, includeLarge: includeLarge, singleLine: singleLine, allowFullSearch: allowFullSearch,
                cancelled: { Task.isCancelled })
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self, self.revision == current else { return }
                self.searching = false
                self.result = result
                self.searchedSignature = searchSignature
                self.results.update(result)
                self.updateResultStatus()
                self.replaceButton.isEnabled = !result.hits.isEmpty && !result.readOnly
                self.replaceButton.alphaValue = self.replaceButton.isEnabled ? 1 : 0.55
            }
        }
    }

    private func updateResultStatus() {
        let n = result.hits.count, files = results.groupCount
        var text = T("\(n) \(n == 1 ? "match" : "matches") in \(files) \(files == 1 ? "file" : "files")",
                     "\(files) 个文件，\(n) 处匹配")
        if result.limited { text += T(" · Limit reached, narrow scope", " · 已达上限，请缩小范围") }
        else if result.readOnly { text += T(" · Read-only", " · 只读") }
        skipped.isHidden = result.skipped == 0
        skipped.title = T("\(result.skipped) skipped ›", "跳过 \(result.skipped) 个 ›")
        skipped.toolTip = T("Show skipped files and reasons", "查看跳过的文件和原因")
        showMessage(text)
        status.toolTip = text + T(" · \(result.scanned) files searched", " · 已搜索 \(result.scanned) 个文件")
    }

    @objc func replaceAll() { replace(nil, wholeFile: false) }
    private func replace(_ hit: ProjectSearchHit?, wholeFile: Bool) {
        guard disclosure.isOn else { toggleReplacement(); return }
        guard !searching, !result.readOnly, !result.hits.isEmpty, searchedSignature == signature else {
            showMessage(L("Run Find with the current query and scope before replacing."))
            return
        }
        do {
            let search = try TextSearch(query.stringValue, options: options)
            var seen = Set<String>()
            let sources = hit.map { [$0.source] } ?? result.hits.compactMap { seen.insert($0.source.id).inserted ? $0.source : nil }
            guard let onReplace else { return }
            let (matches, files) = try onReplace(sources, search, replacement.stringValue, wholeFile ? nil : hit)
            SearchPreferences.shared.remember(query: query.stringValue, replacement: replacement.stringValue, location: whereField.stringValue)
            if hit != nil { startSearch() }
            else {
                rebuildHistory()
                invalidateResults()
                showMessage(T("\(matches) replacements in \(files) modified tabs. Use Save All to write changes.",
                              "已在 \(files) 个标签中替换 \(matches) 处。点击“全部保存”写入磁盘。"))
            }
        } catch { showMessage(error.localizedDescription) }
    }

    @objc func cancelSearch() {
        invalidateResults()
        showMessage(L("Search cancelled."))
    }

    func moveResult(forward: Bool) { results.move(forward: forward) }
    func handleKey(_ event: NSEvent) -> Bool {
        let f = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if f == [.command, .option] {
            let button: FindButton
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "c": button = caseButton
            case "r": button = regexButton
            case "w": button = wordButton
            case "a": button = preserveButton
            default: return false
            }
            toggleOption(button)
            return true
        }
        if event.keyCode == 36 || event.keyCode == 76 {
            if f == [.control, .option] { replaceAll() }
            else if f.isEmpty || f == .option { startSearch() }
            else if f == .shift { moveResult(forward: false) }
            else { return false }
            return true
        }
        if event.keyCode == 53 { close(); return true }
        return false
    }
}
