import AppKit

private final class ThemeCanvas: NSView {
    override var isFlipped: Bool { true }
    var palette: Theme? { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        guard let palette else { return }
        func fill(_ key: String, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) {
            palette.swatch(key).setFill()
            NSRect(x: x, y: y, width: w, height: h).fill()
        }
        @discardableResult func text(_ s: String, _ key: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat = 12) -> CGFloat {
            let label = NSAttributedString(string: s, attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: size, weight: .regular),
                .foregroundColor: palette.swatch(key)])
            label.draw(at: NSPoint(x: x, y: y))
            return x + label.size().width
        }
        let w = bounds.width
        fill("background", 0, 0, w, bounds.height)
        fill("tabBarBackground", 0, 0, w, 34)
        fill("tabActiveBackground", 0, 0, 130, 34)
        fill("accent", 0, 0, 130, 2)
        text("Store.swift", "tabActiveForeground", 18, 10)
        text("Notes.md", "tabInactiveForeground", 149, 10)
        fill("gutterBackground", 0, 34, 36, 180)
        fill("gutterDivider", 35, 34, 1, 180)
        fill("lineHighlight", 36, 92, w - 68, 23)
        let lines: [[(String, String)]] = [
            [("// Local cache", "comment")],
            [("let ", "keyword"), ("limit", "variable"), (" = ", "operator"), ("512", "number")],
            [("let ", "keyword"), ("name", "variable"), (" = ", "operator"), ("\"Notes\"", "string")],
            [],
            [("func ", "storageType"), ("load", "function"), ("() -> ", "punctuation"), ("Int", "type"), (" {", "foreground")],
            [("  return ", "keyword"), ("limit", "selectionForeground")],
            [("}", "foreground")]
        ]
        fill("minimapBackground", w - 32, 34, 32, 180)
        fill("minimapBorder", w - 32, 34, 1, 180)
        for (i, tokens) in lines.enumerated() {
            let y = 50 + CGFloat(i) * 23
            text(String(i + 1), "gutterForeground", 15, y)
            var x: CGFloat = 48
            for (token, role) in tokens {
                if role == "selectionForeground" { fill("selection", x, y - 1, 37, 17) }
                x = text(token, role, x, y)
            }
            fill("foreground", w - 27, 48 + CGFloat(i) * 4, (x - 48) / 6, 1.4)
        }
        fill("caret", 180, 95, 2, 17)
        fill("minimapViewport", w - 31, 44, 31, 19)
        fill("statusBarBackground", 0, 214, w, 28)
        text("Ln 3, Col 19           Swift", "statusBarForeground", 12, 221, 11)
    }
}

private final class ThemeList: NSView {
    override var isFlipped: Bool { true }
}

/// All edits stay local until Save. Only the active category needs color controls.
final class ThemeEditor: NSWindowController, NSTextFieldDelegate {
    private let store: SettingsStore
    private let source: String
    private let original: CustomTheme?
    private var copying = false
    private var editable: Bool { copying || original != nil }
    private var draft: CustomTheme
    private let palette: Theme
    private let canvas = ThemeCanvas()
    private let name = NSTextField()
    private let category = NSPopUpButton()
    private let list = NSScrollView()
    private let note = NSTextField(wrappingLabelWithString: "")
    private let message = NSTextField(wrappingLabelWithString: "")
    private let saveButton = NSButton()
    private let deleteButton = NSButton()
    private let copyButton = NSButton()
    private var fields: [String: NSTextField] = [:]
    private var wells: [String: NSColorWell] = [:]
    private var resets: [String: NSButton] = [:]
    private var invalid = Set<String>()

    private var groups: [(String, [String])] {
        let fixed: [(String, [String])] = [
            (T("Editor", "编辑区"), ["background", "foreground", "caret", "lineHighlight", "selection",
                                    "selectionForeground", "invisibles", "gutterBackground", "gutterForeground", "gutterDivider"]),
            (T("Find", "查找"), ["findHighlight", "findHighlightForeground", "findCurrentBackground", "findCurrentForeground"])
        ]
        let prefixes = [(T("Tabs", "标签栏"), "tab"), (T("Sidebar", "侧边栏"), "sidebar"),
                        (T("Status bar", "状态栏"), "statusBar"), (T("Minimap", "小地图"), "minimap"),
                        (T("Scrollbars", "滚动条"), "scrollbar"), (T("Panels", "面板"), "panel"),
                        (T("Markdown", "Markdown"), "markup"), (T("Diff", "差异"), "diff")]
        var remaining = Theme.paletteKeys.subtracting(fixed.flatMap { $0.1 })
        var other: [(String, [String])] = []
        for (label, prefix) in prefixes {
            let keys = remaining.filter { $0.hasPrefix(prefix) }.sorted()
            remaining.subtract(keys)
            other.append((label, keys))
        }
        let interface = remaining.filter { $0 == "accent" || $0.hasPrefix("overlay") || $0.hasPrefix("sheet") }.sorted()
        remaining.subtract(interface)
        return fixed + [(T("Syntax", "语法高亮"), remaining.sorted()), (T("Interface", "界面"), interface)] + other
    }

    init(store: SettingsStore) {
        self.store = store
        let s = store.settings
        source = s.colorScheme
        original = s.customThemes[source]
        draft = s.currentTheme
        palette = Theme(preview: draft)
        let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 748, height: 546),
                             styleMask: [.titled], backing: .buffered, defer: false)
        sheet.isReleasedWhenClosed = false
        sheet.appearance = s.windowAppearance
        super.init(window: sheet)
        sheet.title = T("Theme Editor", "主题配置器")
        let root = sheet.contentView!
        root.wantsLayer = true
        root.layer?.backgroundColor = Theme.shared.chromeColor("sheetBackground").cgColor
        func put(_ view: NSView, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) {
            view.frame = NSRect(x: x, y: y, width: w, height: h)
            root.addSubview(view)
        }
        func heading(_ title: String, _ x: CGFloat, _ y: CGFloat) {
            let field = NSTextField(labelWithString: title)
            field.font = .systemFont(ofSize: 13, weight: .semibold)
            put(field, x, y, 275, 20)
        }
        heading(T("Theme name", "主题名称"), 22, 505)
        name.stringValue = source
        name.delegate = self
        name.font = .systemFont(ofSize: 14)
        name.bezelStyle = .roundedBezel
        put(name, 22, 469, 272, 30)
        copyButton.title = T("Duplicate", "复制为新主题")
        copyButton.image = NSImage(systemSymbolName: "plus.square.on.square", accessibilityDescription: nil)
        copyButton.imagePosition = .imageLeading
        copyButton.bezelStyle = .rounded
        copyButton.target = self
        copyButton.action = #selector(duplicate)
        put(copyButton, 16, 428, 152, 34)
        note.font = .systemFont(ofSize: 12)
        note.textColor = .secondaryLabelColor
        put(note, 22, 367, 272, 54)
        heading(L("Live preview"), 22, 337)
        canvas.wantsLayer = true
        canvas.layer?.cornerRadius = 10
        canvas.layer?.masksToBounds = true
        put(canvas, 22, 86, 272, 242)
        heading(T("Colors", "颜色"), 320, 505)
        category.addItems(withTitles: groups.map { $0.0 })
        category.target = self
        category.action = #selector(loadGroup)
        put(category, 316, 466, 412, 34)
        list.hasVerticalScroller = true
        list.autohidesScrollers = true
        list.drawsBackground = false
        put(list, 320, 82, 406, 372)
        message.font = .systemFont(ofSize: 12)
        message.textColor = .systemRed
        put(message, 22, 13, 335, 46)
        let cancel = NSButton(title: L("Cancel"), target: self, action: #selector(cancelEdits))
        cancel.keyEquivalent = "\u{1b}"
        put(cancel, 359, 18, 106, 34)
        saveButton.bezelStyle = .rounded
        saveButton.title = T("Save & Apply", "保存并应用")
        saveButton.target = self
        saveButton.action = #selector(save)
        saveButton.keyEquivalent = "\r"
        put(saveButton, 466, 18, 159, 34)
        deleteButton.bezelStyle = .rounded
        deleteButton.title = T("Delete…", "删除…")
        deleteButton.contentTintColor = .systemRed
        deleteButton.target = self
        deleteButton.action = #selector(deleteTheme)
        put(deleteButton, 626, 18, 106, 34)
        loadGroup()
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc func duplicate() {
        guard !copying else { return }
        copying = true
        name.stringValue = store.settings.copyName(for: source)
        loadGroup()
        name.selectText(nil)
    }

    @objc private func loadGroup() {
        for well in wells.values { well.deactivate() }
        fields.removeAll()
        wells.removeAll()
        resets.removeAll()
        let keys = groups[category.indexOfSelectedItem].1
        let doc = ThemeList(frame: NSRect(x: 0, y: 0, width: 384, height: CGFloat(keys.count) * 37))
        for (i, key) in keys.enumerated() {
            let y = CGFloat(i) * 37
            let title = Self.label(key)
            let label = NSTextField(labelWithString: title)
            label.toolTip = key
            label.font = .systemFont(ofSize: 12)
            label.frame = NSRect(x: 0, y: y + 8, width: 190, height: 20)
            label.lineBreakMode = .byTruncatingTail
            let well = NSColorWell(frame: NSRect(x: 194, y: y + 3, width: 42, height: 28))
            well.target = self
            well.action = #selector(pick(_:))
            well.isEnabled = editable
            let field = NSTextField(frame: NSRect(x: 244, y: y + 5, width: 101, height: 24))
            field.delegate = self
            field.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
            field.isEditable = editable
            field.toolTip = "#RRGGBB / #RRGGBBAA"
            let reset = NSButton(image: NSImage(systemSymbolName: "arrow.uturn.backward", accessibilityDescription: nil)!,
                                 target: self, action: #selector(clear(_:)))
            reset.isBordered = false
            reset.frame = NSRect(x: 351, y: y + 4, width: 28, height: 26)
            reset.toolTip = T("Restore inherited color", "恢复基础主题颜色")
            for control in [well as NSControl, field, reset] {
                control.identifier = .init(key)
                control.setAccessibilityLabel(control === reset ? L("Reset Colors") + " " + title : title)
                doc.addSubview(control)
            }
            doc.addSubview(label)
            fields[key] = field
            wells[key] = well
            resets[key] = reset
        }
        list.documentView = doc
        doc.scroll(.zero)
        refresh()
    }

    private static func label(_ key: String) -> String {
        var words = [String]()
        var word = ""
        for c in key {
            if c.isUppercase { words.append(word); word = "" }
            word.append(c.lowercased())
        }
        words.append(word)
        if Localizer.chinese { return words.map { translations[$0] ?? $0 }.joined() }
        return words.joined(separator: " ").capitalized
    }

    private static let translations: [String: String] = [
        "background":"背景","foreground":"前景","caret":"光标","line":"行","highlight":"高亮","selection":"选区",
        "invisibles":"不可见字符","gutter":"行号栏","divider":"分隔线","find":"查找","current":"当前匹配",
        "comment":"注释","string":"字符串","key":"键","number":"数字","constant":"常量","keyword":"关键字",
        "storage":"存储","type":"类型","function":"函数","call":"调用","tag":"标签","attribute":"属性",
        "variable":"变量","parameter":"参数","operator":"运算符","punctuation":"标点","invalid":"无效内容",
        "bracket":"括号","markup":"标记","heading":"标题","bold":"粗体","italic":"斜体","link":"链接",
        "code":"代码","list":"列表","diff":"差异","added":"新增","deleted":"删除","changed":"修改",
        "tab":"标签","active":"选中","inactive":"未选中","bar":"栏","close":"关闭","status":"状态",
        "sidebar":"侧边栏","panel":"面板","minimap":"小地图","viewport":"视口","scrollbar":"滚动条",
        "track":"轨道","thumb":"滑块","accent":"强调色","sheet":"设置页","hover":"悬停","border":"边框",
        "separator":"分隔线","muted":"次要","button":"按钮","overlay":"浮层","field":"输入框"
    ]

    private func refresh() {
        palette.rebuild(preview: draft)
        canvas.palette = palette
        name.isEditable = editable
        copyButton.isEnabled = !copying && invalid.isEmpty
        deleteButton.isEnabled = original != nil && !copying
        note.stringValue = editable
            ? T("Based on \(draft.base). Pick a color or enter #RRGGBB or #RRGGBBAA. Changes stay here until you save.",
                "基于 \(draft.base)。点选颜色或输入 #RRGGBB 或 #RRGGBBAA。保存前仅在此预览。")
            : T("Built-in theme · Read only. Duplicate this theme to customize its colors.", "内置主题只读。请先复制，再修改名称和颜色。")
        for (key, field) in fields {
            let color = palette.swatch(key)
            wells[key]?.color = color
            resets[key]?.isEnabled = editable && (draft.colors[key] != nil || invalid.contains(key))
            if !invalid.contains(key) && field.currentEditor() == nil { field.stringValue = color.preferenceHex }
        }
        category.isEnabled = invalid.isEmpty
        let valid = CustomTheme.validName(trimmed, excluding: store.settings.customThemes.keys.filter { copying || $0 != source })
        message.stringValue = !invalid.isEmpty ? T("Use six or eight hexadecimal digits.", "请输入六位或八位十六进制颜色。") :
            editable && !valid ? T("Choose a unique name (1–48 characters).", "请使用未被占用的名称（1 至 48 个字符）。") : ""
        saveButton.isEnabled = editable && valid && invalid.isEmpty
    }

    private var trimmed: String { name.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }

    func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSTextField else { return }
        if field !== name, let key = field.identifier?.rawValue, editable {
            if let color = NSColor(hexString: field.stringValue) {
                draft.colors[key] = color.preferenceHex
                invalid.remove(key)
            } else { invalid.insert(key) }
        }
        refresh()
    }

    @objc private func pick(_ well: NSColorWell) {
        guard editable, let key = well.identifier?.rawValue else { return }
        invalid.remove(key)
        draft.colors[key] = well.color.preferenceHex
        fields[key]?.stringValue = well.color.preferenceHex
        refresh()
    }

    @objc private func clear(_ button: NSButton) {
        guard editable, let key = button.identifier?.rawValue else { return }
        draft.colors.removeValue(forKey: key)
        invalid.remove(key)
        fields[key]?.abortEditing()
        refresh()
        fields[key]?.stringValue = palette.swatch(key).preferenceHex
    }

    private func applyChange(_ change: (inout EditorSettings) -> Void) {
        if !copying && store.settings.customThemes[source] != original {
            message.stringValue = T("Theme changed on disk. Reopen to edit.", "主题已在磁盘上更改，请重新打开。")
            return
        }
        if store.update(change) {
            cancelEdits()
        } else { message.stringValue = store.errorMessage ?? "" }
    }

    @objc func save() {
        store.reloadIfChanged()
        refresh()
        guard saveButton.isEnabled else { return }
        let target = trimmed
        applyChange { s in
            if !copying { s.customThemes.removeValue(forKey: source) }
            s.customThemes[target] = draft
            s.colorScheme = target
            s.colors = [:]
        }
    }

    @objc private func deleteTheme() {
        guard let original, !copying else { return }
        let alert = NSAlert()
        alert.messageText = T("Delete theme “\(source)”?", "删除主题“\(source)”？")
        alert.informativeText = T("This action cannot be undone.", "此操作无法撤销。")
        alert.addButton(withTitle: L("Cancel"))
        alert.addButton(withTitle: T("Delete", "删除")).hasDestructiveAction = true
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        store.reloadIfChanged()
        applyChange { s in
            s.customThemes.removeValue(forKey: source)
            if s.colorScheme == source {
                s.colorScheme = original.base
                s.colors = [:]
            }
        }
    }

    @objc func cancelEdits() {
        wells.values.forEach { $0.deactivate() }
        if let sheet = window { sheet.sheetParent?.endSheet(sheet) }
    }

    var nameForTesting: NSTextField { name }
    var deleteButtonForTesting: NSButton { deleteButton }
    var fieldsForTesting: [String: NSTextField] { fields }
}
