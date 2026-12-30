import AppKit

final class SettingsWindow: NSWindowController, NSTextFieldDelegate, NSComboBoxDelegate, NSWindowDelegate {
    private let store: SettingsStore
    var onLaunchPlugin: ((String) -> Void)?
    var onPluginProtocol: (() -> Void)?
    var onOpenJSON: (() -> Void)?
    private let pageSelector = NSSegmentedControl()
    private var tabs = NSTabView()
    private let message = NSTextField(wrappingLabelWithString: "")
    private var controls: [String: NSControl] = [:]
    private var preview = NSTextView()
    private var quickColors = NSStackView()
    private(set) var consolePreview = NSTextField(labelWithString: "")
    private var observers: [NSObjectProtocol] = []
    private var language = ""
    private var rebuilding = false
    private let pages = ["Appearance", "Editing", "File Associations", "Plug-ins", "Keyboard Shortcuts"]
    private(set) var shortcuts: ShortcutPage?
    private let intro = NSTextField(wrappingLabelWithString: "")
    var associations = TextFileAssociations()
    private var associationTask: Task<Void, Never>?
    private var associationProgress = ""
    private var associationResult: TextFileAssociations.Result?
    private var associationStatus = NSTextField(wrappingLabelWithString: "")

    init(store: SettingsStore = .shared) {
        self.store = store
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 660, height: 670),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        window.center()
        rebuild()
        for name in [Notification.Name.lightningTextSettingsChanged, .lightningTextSettingsError] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: store, queue: .main) { [weak self] _ in self?.refresh() })
        }
        observers.append(NotificationCenter.default.addObserver(forName: .lightningTextSidebarLayoutChanged,
            object: store, queue: .main) { [weak self] _ in
            guard let self, let button = self.controls["lightningtext_show_sidebar"] as? NSButton else { return }
            button.state = self.store.settings.showSidebar ? .on : .off
        })
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { for observer in observers { NotificationCenter.default.removeObserver(observer) } }

    func windowWillClose(_ notification: Notification) { associationTask?.cancel(); shortcuts?.stopRecording() }
    func windowDidResignKey(_ notification: Notification) { shortcuts?.stopRecording() }

    override func showWindow(_ sender: Any?) {
        refresh()
        super.showWindow(sender)
        window?.makeKeyAndOrderFront(nil)
    }

    private func stack(_ views: [NSView], vertical: Bool = false, spacing: CGFloat = 10) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = vertical ? .vertical : .horizontal
        stack.alignment = vertical ? .leading : .centerY
        stack.spacing = spacing
        return stack
    }
    private func label(_ text: String, width: CGFloat? = nil) -> NSTextField {
        let label = LocalizedLabel(text)
        label.font = .systemFont(ofSize: 12)
        if let width { label.widthAnchor.constraint(equalToConstant: width).isActive = true }
        return label
    }
    private func hint(_ text: String) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: L(text))
        field.font = .systemFont(ofSize: 11)
        field.textColor = .secondaryLabelColor
        return field
    }
    private func button(_ title: String, action: Selector) -> NSButton {
        let button = NSButton(title: L(title), target: self, action: action)
        button.bezelStyle = .rounded
        return button
    }
    private func register(_ control: NSControl, _ key: String) {
        controls[key] = control
        control.identifier = NSUserInterfaceItemIdentifier(key)
        control.target = self; control.action = #selector(change(_:))
    }
    private func popup(_ key: String, _ choices: [(String, String)], value: String) -> NSPopUpButton {
        let control = NSPopUpButton()
        for (id, title) in choices {
            control.addItem(withTitle: L(title))
            control.lastItem?.representedObject = id
        }
        control.select(control.itemArray.first { $0.representedObject as? String == value })
        register(control, key)
        return control
    }
    private func number(_ key: String, value: Double, min: Double, max: Double, width: CGFloat = 65) -> NSView {
        let field = NSTextField()
        field.doubleValue = value
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal; formatter.minimum = NSNumber(value: min); formatter.maximum = NSNumber(value: max)
        formatter.maximumFractionDigits = key.hasSuffix("font_size") || key == "lightningtext_line_padding" ? 1 : 0
        field.formatter = formatter
        field.delegate = self
        field.widthAnchor.constraint(equalToConstant: width).isActive = true
        register(field, key)
        let stepper = NSStepper()
        stepper.minValue = min; stepper.maxValue = max; stepper.increment = 1; stepper.doubleValue = value
        register(stepper, key + ".step")
        return stack([field, stepper, hint("\(Int(min))–\(Int(max))")], spacing: 4)
    }
    private func toggle(_ title: String, key: String, value: Bool) -> NSButton {
        let check = NSButton(checkboxWithTitle: L(title), target: self, action: #selector(change(_:)))
        check.state = value ? .on : .off
        register(check, key)
        return check
    }
    private func color(_ key: String, title: String) -> NSView {
        let well = NSColorWell()
        well.color = Theme.shared.color(key)
        well.isBordered = false
        well.widthAnchor.constraint(equalToConstant: 48).isActive = true
        well.heightAnchor.constraint(equalToConstant: 25).isActive = true
        register(well, "color." + key)
        let row = stack([label(title, width: 134), well])
        row.widthAnchor.constraint(equalToConstant: 278).isActive = true
        return row
    }

    private var themeEditor: ThemeEditor?

    @objc private func editTheme() {
        guard let window, window.attachedSheet == nil else { return }
        let editor = ThemeEditor(store: store)
        themeEditor = editor
        window.beginSheet(editor.window!) { [weak self] _ in self?.themeEditor = nil }
    }

    private func rebuild() {
        guard !rebuilding else { return }
        rebuilding = true
        defer { rebuilding = false }
        let index = tabs.indexOfTabViewItem(tabs.selectedTabViewItem ?? NSTabViewItem())
        controls.removeAll()
        language = store.settings.language
        let s = store.settings
        window?.title = L("Settings")
        let content = NSView()
        content.wantsLayer = true
        window?.contentView = content
        tabs = NSTabView()
        tabs.tabViewType = .noTabsNoBorder
        tabs.drawsBackground = false

        func fontPicker(_ key: String, _ face: String, _ names: [String], width: CGFloat) -> NSComboBox {
            let font = NSComboBox()
            font.addItems(withObjectValues: names.sorted())
            font.completes = true
            font.numberOfVisibleItems = 12
            font.stringValue = face
            font.delegate = self
            font.widthAnchor.constraint(equalToConstant: width).isActive = true
            register(font, key)
            return font
        }
        let font = fontPicker("font_face", s.fontFace, NSFontManager.shared.availableFonts, width: 430)
        let fixed = NSFontManager.shared.availableFontNames(with: .fixedPitchFontMask) ?? []
        let consoleFont = fontPicker("console_font_face", s.consoleFontFace, fixed, width: 214)
        consoleFont.setAccessibilityLabel(L("Console font"))
        let consoleSize = number("console_font_size", value: Double(s.consoleFontSize), min: 6, max: 72)
        controls["console_font_size"]?.setAccessibilityLabel(L("Console font size"))

        let configure = button("", action: #selector(editTheme))
        configure.toolTip = T("Customize theme…", "自定义主题…")
        configure.setAccessibilityLabel(configure.toolTip)
        configure.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: configure.toolTip)
        configure.imagePosition = .imageOnly
        controls["theme.configure"] = configure
        let selector = popup("color_scheme", [], value: s.colorScheme)
        selector.widthAnchor.constraint(equalToConstant: 236).isActive = true
        let reset = button("Reset Colors", action: #selector(resetColors))
        controls["theme.reset"] = reset
        let colorToggle = button(T("Quick colors", "常用颜色"), action: #selector(toggleQuickColors))
        colorToggle.setButtonType(.pushOnPushOff)
        colorToggle.bezelStyle = .roundRect
        controls["theme.quick"] = colorToggle
        quickColors = stack([
            stack([color("foreground", title: "Foreground"), color("background", title: "Background")]),
            stack([color("selection", title: "Selection background"), color("selectionForeground", title: "Selection text")]),
            stack([color("caret", title: "Caret"), color("lineHighlight", title: "Current line")]),
            stack([color("gutterForeground", title: "Line numbers"), color("gutterBackground", title: "Gutter background")]),
            stack([color("findHighlight", title: "Find highlight"), reset])
        ], vertical: true, spacing: 5)

        preview = NSTextView()
        preview.isEditable = false; preview.isSelectable = true
        preview.textContainerInset = NSSize(width: 10, height: 8)
        let previewScroll = NSScrollView()
        previewScroll.hasVerticalScroller = true
        previewScroll.documentView = preview
        preview.minSize = .zero; preview.isVerticallyResizable = true
        preview.autoresizingMask = [.width]
        preview.textContainer?.widthTracksTextView = true
        consolePreview = NSTextField(labelWithString: "  ❯  git status   ~/src")
        consolePreview.setAccessibilityLabel(L("Console font"))
        consolePreview.lineBreakMode = .byTruncatingTail
        consolePreview.drawsBackground = true
        consolePreview.widthAnchor.constraint(equalToConstant: 586).isActive = true
        consolePreview.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        previewScroll.heightAnchor.constraint(equalToConstant: 94).isActive = true
        previewScroll.widthAnchor.constraint(equalToConstant: 586).isActive = true
        let appearance = stack([
            stack([label("Interface language", width: 130), popup("language", [("en", "English"), ("zh-Hans", "简体中文")], value: s.language),
                   label("Interface font size"), number("ui_font_size", value: Double(s.uiFontSize),
                       min: EditorSettings.uiFontRange.lowerBound, max: EditorSettings.uiFontRange.upperBound)]),
            stack([label("Font", width: 130), font]),
            stack([label("Font size", width: 130), number("font_size", value: Double(s.fontSize), min: 6, max: 72),
                   label("Line padding"), number("lightningtext_line_padding", value: Double(s.linePadding), min: 0, max: 24)]),
            hint("Extra space above and below each text line, in points."),
            stack([label("Console font", width: 130), consoleFont, label(T("Size", "字号")), consoleSize]),
            consolePreview,
            stack([label("Theme", width: 130), selector, configure, colorToggle]),
            quickColors,
            stack([label("Transparency (%)", width: 150), number("opacity", value: Double(s.opacity), min: 0, max: 90)]),
            hint(T("Use the gear to duplicate a built-in theme or edit a custom palette.", "点击齿轮可复制内置主题或编辑自定义配色。")),
            label("Live preview"), previewScroll
        ], vertical: true, spacing: 8)
        let choices: [(String, String, Bool)] = [
            ("Word Wrap", "word_wrap", s.wordWrap), ("Show line numbers", "line_numbers", s.lineNumbers),
            ("Show Minimap", "show_minimap", s.showMinimap), ("Show Side Bar", "lightningtext_show_sidebar", s.showSidebar),
            ("Highlight current line", "highlight_line", s.highlightLine), ("Indent Guides", "draw_indent_guides", s.showIndentGuides),
            ("Highlight Occurrences", "highlight_occurrences", s.highlightOccurrences), ("Spaces instead of tabs", "translate_tabs_to_spaces", s.translateTabsToSpaces),
            ("Automatic indentation", "auto_indent", s.autoIndent), ("Close brackets automatically", "auto_close_brackets", s.autoCloseBrackets),
            ("Scroll past end", "scroll_past_end", s.scrollPastEnd)
        ]
        var rows: [NSView] = []
        for i in stride(from: 0, to: choices.count, by: 2) {
            var pair: [NSView] = []
            for item in choices[i..<min(i + 2, choices.count)] {
                let check = toggle(item.0, key: item.1, value: item.2)
                check.widthAnchor.constraint(equalToConstant: 278).isActive = true
                pair.append(check)
            }
            rows.append(stack(pair))
        }
        let rulers = NSTextField(string: s.rulers.map(String.init).joined(separator: ", "))
        rulers.placeholderString = "80, 120"; rulers.delegate = self
        rulers.widthAnchor.constraint(equalToConstant: 270).isActive = true
        register(rulers, "rulers")
        let keepAliveRange = EditorSettings.diagramKeepAliveRange
        let keepAlive = number("diagram_keep_alive_seconds", value: Double(s.diagramKeepAliveSeconds),
                               min: Double(keepAliveRange.lowerBound), max: Double(keepAliveRange.upperBound))
        let keepAliveHint = hint("Only the last hidden diagram or plug-in stays loaded. Set 0 to release it immediately. Reloading keeps your edits and clears undo history.")
        keepAliveHint.widthAnchor.constraint(equalToConstant: 570).isActive = true
        rows += [
            stack([label("Tab width", width: 150), number("tab_size", value: Double(s.tabSize), min: 1, max: 16)]),
            stack([label("Show whitespace", width: 150), popup("draw_white_space", [("none", "None"), ("selection", "Selected text"), ("all", "All")], value: s.drawWhiteSpace)]),
            stack([label("Ruler columns", width: 150), rulers]), hint("Example: 80, 120. Leave empty to hide rulers."),
            hint("Hex uses a monospaced font to keep byte columns aligned."),
            stack([label("Keep web editors (s)", width: 150), keepAlive]),
            keepAliveHint
        ]
        let manager = PluginManagerView()
        controls["plugin.protocol"] = manager.protocolLink
        manager.protocolLink.target = self
        manager.protocolLink.action = #selector(showProtocol)
        manager.launch = { [weak self] id in
            self?.close()
            self?.onLaunchPlugin?(id)
        }
        let keys = ShortcutPage(store: store)
        shortcuts = keys
        let views = [appearance, stack(rows, vertical: true, spacing: 14), associationPage(), manager, keys]
        for (name, view) in zip(pages, views) {
            let tab = NSTabViewItem(identifier: name)
            tab.label = L(name)
            if view === keys {
                tab.view = keys
                tabs.addTabViewItem(tab)
                continue
            }
            let container = FlippedContainer()
            let scroll = NSScrollView()
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            scroll.drawsBackground = false
            scroll.documentView = container
            container.translatesAutoresizingMaskIntoConstraints = false
            view.setContentCompressionResistancePriority(.required, for: .vertical)
            view.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(view)
            NSLayoutConstraint.activate([
                view.topAnchor.constraint(equalTo: container.topAnchor, constant: 14),
                view.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 14),
                view.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -14),
                view.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -10),
                container.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
                container.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
                container.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor)
            ])
            tab.view = scroll
            tabs.addTabViewItem(tab)
        }
        pageSelector.trackingMode = .selectOne
        pageSelector.segmentStyle = .rounded
        pageSelector.controlSize = .large
        pageSelector.segmentCount = pages.count
        for (i, tab) in tabs.tabViewItems.enumerated() {
            pageSelector.setLabel(tab.label, forSegment: i)
            pageSelector.setWidth([108, 82, 148, 90, 170][i], forSegment: i)
        }
        pageSelector.target = self
        pageSelector.action = #selector(selectPage(_:))
        pageSelector.selectedSegment = pages.indices.contains(index) ? index : 0
        tabs.selectTabViewItem(at: pageSelector.selectedSegment)
        controls["pages"] = pageSelector
        let done = button("Done", action: #selector(done))
        done.keyEquivalent = "\r"
        let buttons = stack([button("Open JSON…", action: #selector(openJSON)),
                             button("Restore Defaults…", action: #selector(resetDefaults)), NSView(), done])
        message.font = .systemFont(ofSize: 11)
        message.maximumNumberOfLines = 2
        intro.alignment = .center
        intro.font = .systemFont(ofSize: 11)
        intro.textColor = .secondaryLabelColor
        for view in [pageSelector, intro, tabs, message, buttons] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            pageSelector.topAnchor.constraint(equalTo: content.topAnchor, constant: 12),
            pageSelector.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            intro.topAnchor.constraint(equalTo: pageSelector.bottomAnchor, constant: 12),
            intro.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            intro.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            tabs.topAnchor.constraint(equalTo: intro.bottomAnchor, constant: 4),
            tabs.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            tabs.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            tabs.bottomAnchor.constraint(equalTo: message.topAnchor, constant: -8),
            message.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            message.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            message.heightAnchor.constraint(equalToConstant: 30),
            message.bottomAnchor.constraint(equalTo: buttons.topAnchor, constant: -4),
            buttons.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            buttons.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            buttons.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -14),
            buttons.heightAnchor.constraint(equalToConstant: 32)
        ])
        refresh()
    }

    private func associationPage() -> NSView {
        let heading = label("Open text files and diagrams with LightningText")
        heading.font = .systemFont(ofSize: 15, weight: .semibold)
        let note = hint("Double-clicking these file types in Finder will open them in LightningText. macOS may ask you to confirm individual changes.")
        note.widthAnchor.constraint(equalToConstant: 570).isActive = true
        let dotfile = hint("Finder may treat .gitignore as an extensionless file. If so, use Open With → LightningText.")
        dotfile.widthAnchor.constraint(equalToConstant: 570).isActive = true
        var rows: [NSView] = [heading, note]
        for group in TextFileAssociations.groups {
            let formats = NSTextField(labelWithString: group.extensions.map { "." + $0 }.joined(separator: "  "))
            formats.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
            rows.append(stack([label(group.title, width: 135), formats]))
        }
        let action = button("Set as Default Text Editor", action: #selector(changeAssociations))
        controls["fileAssociations"] = action
        associationStatus = NSTextField(wrappingLabelWithString: "")
        associationStatus.font = .systemFont(ofSize: 12)
        associationStatus.cell?.wraps = true
        associationStatus.lineBreakMode = .byWordWrapping
        associationStatus.widthAnchor.constraint(equalToConstant: 570).isActive = true
        rows += [dotfile, action, associationStatus]
        return stack(rows, vertical: true, spacing: 18)
    }

    @objc private func changeAssociations() {
        if let task = associationTask {
            task.cancel()
            refreshAssociations()
            return
        }
        guard associations.applicationURL.pathExtension == "app" else {
            associationStatus.stringValue = L("Run LightningText.app to set file associations.")
            return
        }
        associationResult = nil
        associationProgress = ""
        associationTask = Task { @MainActor [weak self, associations] in
            let result = await associations.apply { [weak self] ext in
                self?.associationProgress = ext
                self?.refreshAssociations()
            }
            self?.associationTask = nil
            self?.associationResult = result
            self?.refreshAssociations()
        }
        refreshAssociations()
    }

    private func refreshAssociations() {
        guard let action = controls["fileAssociations"] as? NSButton else { return }
        action.title = L(associationTask == nil ? "Set as Default Text Editor" : "Stop")
        action.isEnabled = associationTask?.isCancelled != true
        associationStatus.textColor = .secondaryLabelColor
        if let task = associationTask {
            associationStatus.stringValue = task.isCancelled ? L("Stopping after the current request…") :
                (associationProgress.isEmpty ? "" : T("Setting .\(associationProgress)…", "正在设置 .\(associationProgress)…"))
        } else if let result = associationResult {
            let count = result.associated
            let total = TextFileAssociations.extensions.count
            var status = result.stopped ? L("Stopped.") + " " : ""
            status += T("Confirmed \(count) of \(total) file associations.", "已确认关联 \(count) 种扩展名，共 \(total) 种。")
            if !result.failed.isEmpty {
                let list = result.failed.map { "." + $0 }.joined(separator: ", ")
                status += "\n" + T("Click again to retry these extensions:", "可再次点击按钮重试以下类型：") + "\n" + list
                associationStatus.textColor = .systemRed
            }
            associationStatus.stringValue = status
        }
    }

    @objc private func showProtocol() {
        close()
        onPluginProtocol?()
    }

    private func refreshPage() {
        let isAssociations = tabs.selectedTabViewItem?.identifier as? String == "File Associations"
        intro.stringValue = isAssociations ? L("File associations are managed by macOS. Restore Defaults only resets editor settings.") :
            L("Changes are saved automatically.")
        let isPlugins = tabs.selectedTabViewItem?.identifier as? String == "Plug-ins"
        if isPlugins {
            intro.stringValue = T("Pin a plug-in to open it from the tab bar. Its editor loads on demand.",
                                  "固定后可从标签栏打开插件。编辑器仅在使用时加载。")
        }
        if tabs.selectedTabViewItem?.identifier as? String == "Keyboard Shortcuts" {
            intro.stringValue = T("Double-click a command to change its shortcut. Changes are saved automatically.",
                                  "双击命令修改快捷键，更改将自动保存。")
            shortcuts?.refresh()
        } else { shortcuts?.stopRecording() }
        message.isHidden = (isAssociations || isPlugins) && store.errorMessage == nil
        refreshAssociations()
    }

    @objc private func toggleQuickColors(_ sender: NSButton) {
        quickColors.isHidden = sender.state != .on
    }

    private func refresh() {
        if language != store.settings.language, !rebuilding { rebuild(); return }
        refreshPage()
        window?.appearance = store.settings.windowAppearance
        window?.contentView?.layer?.backgroundColor = Theme.shared.chromeColor("sheetBackground").cgColor
        message.stringValue = store.errorMessage.map(L) ?? L("Saved")
        message.textColor = store.errorMessage == nil ? .secondaryLabelColor : .systemRed
        let editable = store.settings.customThemes[store.settings.colorScheme] != nil
        controls["theme.reset"]?.isEnabled = editable
        if let toggle = controls["theme.quick"] as? NSButton {
            toggle.isHidden = !editable
            if !editable { toggle.state = .off }
            toggleQuickColors(toggle)
        }
        consolePreview.font = store.settings.consoleFont
        consolePreview.backgroundColor = Theme.shared.color("background")
        consolePreview.textColor = Theme.shared.color("foreground")
        if let selector = controls["color_scheme"] as? NSPopUpButton {
            let names = CustomTheme.builtIns + store.settings.customThemes.keys.sorted()
            if names != selector.itemArray.compactMap({ $0.representedObject as? String }) {
                selector.removeAllItems()
                for id in names {
                    selector.addItem(withTitle: id == "Monokai" ? L("Monokai (Dark)") : id == "Light" ? L("Light") : id)
                    selector.lastItem?.representedObject = id
                }
            }
        }
        let json = store.settings.json
        for (key, control) in controls {
            if let well = control as? NSColorWell { well.isEnabled = editable; well.color = Theme.shared.color(String(key.dropFirst(6))) }
            else if key.hasSuffix(".step"), let number = json[String(key.dropLast(5))] as? NSNumber {
                control.doubleValue = number.doubleValue
            } else if let popup = control as? NSPopUpButton {
                popup.select(popup.itemArray.first { ($0.representedObject as? String) == json[key] as? String })
            } else if let toggle = control as? NSButton, let value = json[key] as? Bool {
                toggle.state = value ? .on : .off
            } else if let field = control as? NSTextField, field.currentEditor() == nil {
                if key == "rulers" { field.stringValue = store.settings.rulers.map(String.init).joined(separator: ", ") }
                else if let value = json[key] { field.stringValue = String(describing: value) }
            }
        }
        let sample = "// LightningText\nHello 世界 · Aa Bb 0123456789\n{ \"editor\": \"LightningText\", \"ready\": true }"
        preview.textStorage?.setAttributedString(NSAttributedString(string: sample, attributes: RichTextBuffer.textAttributes))
        preview.backgroundColor = Theme.shared.color("background")
        preview.selectedTextAttributes = [.backgroundColor: Theme.shared.color("selection"),
                                          .foregroundColor: Theme.shared.color("selectionForeground")]
        let range = (sample as NSString).range(of: "Hello 世界")
        preview.textStorage?.addAttributes([.backgroundColor: Theme.shared.color("selection"),
                                            .foregroundColor: Theme.shared.color("selectionForeground")], range: range)
        preview.setSelectedRange(NSRange(location: 0, length: 0))
        preview.needsDisplay = true
    }

    func selectPluginPage() { selectPage(named: "Plug-ins") }
    func selectPage(named title: String) {
        guard let index = pages.firstIndex(of: title) else { return }
        pageSelector.selectedSegment = index
        selectPage(pageSelector)
    }

    @objc private func selectPage(_ sender: NSSegmentedControl) {
        window?.makeFirstResponder(nil)
        tabs.selectTabViewItem(at: sender.selectedSegment)
        refreshPage()
    }

    @objc private func change(_ sender: NSControl) {
        guard !rebuilding, let rawKey = sender.identifier?.rawValue else { return }
        let key = rawKey.hasSuffix(".step") ? String(rawKey.dropLast(5)) : rawKey
        var value: Any
        if let color = sender as? NSColorWell { value = color.color.preferenceHex }
        else if let popup = sender as? NSPopUpButton { value = popup.selectedItem?.representedObject as? String ?? "" }
        else if let button = sender as? NSButton { value = button.state == .on }
        else if key == "console_font_face" {
            guard NSFont(name: sender.stringValue, size: 12)?.isFixedPitch == true else {
                showError("Choose an installed monospaced font.")
                return
            }
            value = sender.stringValue
        } else if key == "font_face" {
            guard NSFont(name: sender.stringValue, size: 12) != nil else { showError("Choose an installed font."); return }
            value = sender.stringValue
        } else if key == "diagram_keep_alive_seconds" {
            guard let seconds = EditorSettings.diagramKeepAliveValue(sender.doubleValue) else {
                showError("Enter a whole number of seconds from 0 to 3600 for hidden web editors.")
                return
            }
            value = seconds
        } else if key == "rulers" {
            let parts = sender.stringValue.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            let numbers = parts.compactMap(Int.init)
            guard numbers.count == parts.count, numbers.allSatisfy({ (1...1000).contains($0) }) else {
                showError("Enter comma-separated column numbers from 1 to 1000."); return
            }
            value = numbers
        } else {
            let number = sender.doubleValue
            let bounds: ClosedRange<Double>
            switch key {
            case "font_size", "console_font_size": bounds = 6...72
            case "ui_font_size": bounds = EditorSettings.uiFontRange
            case "tab_size": bounds = 1...16
            case "opacity": bounds = 0...90
            default: bounds = 0...24
            }
            guard number.isFinite, bounds.contains(number) else { showError("Enter a number within the displayed range."); return }
            value = number
        }
        // An active field editor otherwise keeps displaying the old value and
        // can write it back when focus leaves after a stepper click.
        if rawKey.hasSuffix(".step") { controls[key]?.abortEditing() }
        _ = store.update { settings in
            if key.hasPrefix("color."), let color = value as? String { settings.customThemes[settings.colorScheme]?.colors[String(key.dropFirst(6))] = color }
            else {
                if key == "color_scheme" { settings.colors.removeAll() }
                settings.apply([key: value])
            }
        }
        refresh()
    }
    func controlTextDidEndEditing(_ notification: Notification) {
        if let control = notification.object as? NSControl { change(control) }
    }
    func comboBoxSelectionDidChange(_ notification: Notification) {
        guard let combo = notification.object as? NSComboBox, combo.indexOfSelectedItem >= 0 else { return }
        combo.stringValue = combo.objectValueOfSelectedItem as? String ?? ""
        change(combo)
    }
    private func showError(_ text: String) { message.stringValue = L(text); message.textColor = .systemRed }
    @objc private func resetColors() { store.mutate { $0.customThemes[$0.colorScheme]?.colors.removeAll() }; refresh() }
    @objc private func resetDefaults() {
        let alert = NSAlert()
        alert.messageText = L("Restore all settings to defaults?")
        alert.informativeText = L("This resets appearance and editing preferences. Your documents are unchanged.")
        alert.addButton(withTitle: L("Cancel")); alert.addButton(withTitle: L("Restore Defaults"))
        if alert.runModal() == .alertSecondButtonReturn {
            store.resetToDefaults()
            rebuild()
        }
    }
    @objc private func openJSON() { window?.makeFirstResponder(nil); onOpenJSON?() }
    @objc private func done() { if window?.makeFirstResponder(nil) == true { close() } }

    // Drive the real controls and render the actual dialog in regression tests.
    var controlsForTesting: [String: NSControl] { controls }
    var messageForTesting: String { message.stringValue }
    var associationResultForTesting: TextFileAssociations.Result? { associationResult }
    func changeForTesting(_ control: NSControl) { change(control) }
}
