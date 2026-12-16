import AppKit

/// User-tunable editor behaviour. Values are seeded from the real Sublime Text
/// preferences when present, then overridden by LightningText's own file.
struct EditorSettings: Equatable {
    var language: String = "en"
    var colors: [String: String] = [:]
    var fontFace: String = "Menlo"
    var fontSize: CGFloat = 14
    var consoleFontFace = "Menlo-Regular"
    var consoleFontSize: CGFloat = 14
    var consoleFont: NSFont {
        if let font = NSFont(name: consoleFontFace, size: consoleFontSize), font.isFixedPitch { return font }
        return .monospacedSystemFont(ofSize: consoleFontSize, weight: .regular)
    }
    static let uiFontRange: ClosedRange<Double> = 11...18
    var uiFontSize: CGFloat = 13
    var tabSize: Int = 4
    var translateTabsToSpaces: Bool = true
    var wordWrap: Bool = false
    var lineNumbers: Bool = true
    var highlightLine: Bool = true
    var drawWhiteSpace: String = "none"      // none | selection | all
    var autoCloseBrackets: Bool = true
    var autoIndent: Bool = true
    var rulers: [Int] = []
    var scrollPastEnd: Bool = true
    var showMinimap: Bool = true
    var shortcuts: [String:String] = [:]
    var previewTypes: Set<PreviewType> = []
    var showSidebar: Bool = false
    static let minSidebarWidth: CGFloat = 220
    /// A nil width uses the natural size of the current sidebar panel.
    var sidebarWidth: CGFloat?
    var sidebarWidths: [String: Double] = [:]
    mutating func setSidebarWidth(_ width: CGFloat?, root: URL?) {
        sidebarWidth = width
        guard let path = root?.path else { return }
        if width != nil, sidebarWidths[path] == nil, sidebarWidths.count >= 64, let evicted = sidebarWidths.keys.first {
            sidebarWidths.removeValue(forKey: evicted)
        }
        sidebarWidths[path] = width.map { Double($0) }
    }
    func preferredWidth(for root: URL?) -> CGFloat? {
        if let path = root?.path, let value = sidebarWidths[path] { return CGFloat(value) }
        return sidebarWidth
    }
    static let diagramKeepAliveRange = 0...3600
    var diagramKeepAliveSeconds = 60
    var showDiagramButton = false // Legacy default until DrawIO has a registry entry.
    var pluginIconOrder: [String] = []
    var highlightOccurrences: Bool = true
    var showIndentGuides: Bool = true
    var colorScheme: String = "Monokai"
    var customThemes: [String: CustomTheme] = [:]
    var linePadding: CGFloat = 2
    var caretStyle: String = "bar"           // bar | block (unfocused block)
    var animationEnabled: Bool = true
    /// Window transparency in percent: 0 is fully opaque, 90 nearly invisible.
    var opacity: Int = 0 {
        didSet { opacity = min(90, max(0, opacity)) }
    }
    var fontFaceFallbacks: [String] = ["Menlo", "SF Mono", "Monaco", "Courier New"]

    var indentUnit: String {
        translateTabsToSpaces ? String(repeating: " ", count: max(1, tabSize)) : "\t"
    }

    var font: NSFont {
        for name in [fontFace] + fontFaceFallbacks where !name.isEmpty {
            if let font = NSFont(name: name, size: fontSize) { return font }
        }
        return NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
    }

    /// Advance width of one ASCII cell.
    var charWidth: CGFloat {
        let font = self.font
        let advance = font.advancement(forGlyph: font.glyph(withName: "M")).width
        return advance > 0 ? advance : ceil(fontSize * 0.6)
    }

    var lineHeight: CGFloat {
        let font = self.font
        let ascent = ceil(font.ascender)
        let descent = ceil(-font.descender)
        let leading = ceil(font.leading)
        return ascent + descent + leading + linePadding * 2
    }

    var ascent: CGFloat { ceil(font.ascender) }

    static let defaults = EditorSettings()

    static func load() -> EditorSettings {
        var settings = EditorSettings()
        if let sublime = JSONC.object(atPath: NSString(string: "~/Library/Application Support/Sublime Text/Packages/User/Preferences.sublime-settings").expandingTildeInPath) {
            settings.apply(sublime)
        }
        let own = preferencesURL.path
        var jsonSpecifiesOpacity = false
        if let raw = JSONC.object(atPath: own) {
            let overrides = upgraded(raw)
            jsonSpecifiesOpacity = overrides["opacity"] != nil || overrides["lightningtext_opacity"] != nil
            settings.apply(overrides)
        }
        // Early versions stored opacity in UserDefaults. Explicit JSON wins.
        if !jsonSpecifiesOpacity, let stored = UserDefaults.standard.object(forKey: "opacity") as? NSNumber {
            settings.opacity = stored.intValue
        }
        settings.importLegacyColors()
        return settings
    }

    static func upgraded(_ raw: [String: Any]) -> [String: Any] {
        var json = raw
        for suffix in ["minimap", "show_sidebar", "sidebar_width", "line_padding", "opacity"] {
            if let value = json.removeValue(forKey: "sublimelite_" + suffix) {
                let key = "lightningtext_" + suffix
                if json[key] == nil { json[key] = value }
            }
        }
        return json
    }

    mutating func apply(_ json: [String: Any]) {
        if let v = json["language"] as? String { language = v }
        if let v = json["editor_colors"] as? [String: String] { colors = v }
        for key in Self.colorKeys {
            if let v = json[key] as? String { colors[key] = v }
        }
        if let v = json["font_face"] as? String, !v.isEmpty { fontFace = v }
        if let v = json["console_font_face"] as? String, !v.isEmpty { consoleFontFace = v }
        if let v = json["console_font_size"] as? NSNumber { consoleFontSize = CGFloat(v.doubleValue) }
        if let v = json["ui_font_size"] as? NSNumber { uiFontSize = CGFloat(v.doubleValue) }
        if let v = json["font_size"] as? NSNumber { fontSize = CGFloat(v.doubleValue) }
        if let v = json["tab_size"] as? NSNumber { tabSize = max(1, v.intValue) }
        if let v = json["translate_tabs_to_spaces"] as? Bool { translateTabsToSpaces = v }
        if let v = json["word_wrap"] as? Bool { wordWrap = v }
        if let v = json["line_numbers"] as? Bool { lineNumbers = v }
        if let v = json["highlight_line"] as? Bool { highlightLine = v }
        if let v = json["draw_white_space"] as? String { drawWhiteSpace = v }
        if let v = json["auto_close_brackets"] as? Bool { autoCloseBrackets = v }
        if let v = json["auto_indent"] as? Bool { autoIndent = v }
        if let v = json["rulers"] as? [NSNumber] { rulers = v.map(\.intValue) }
        if let v = json["scroll_past_end"] as? Bool { scrollPastEnd = v }
        if let v = json["show_minimap"] as? Bool { showMinimap = v }
        if let values = json["keyboard_shortcuts"] as? [String:String] { shortcuts = values }
        if let names = json["preview_file_types"] as? [String] {
            previewTypes = Set(names.compactMap(PreviewType.init(rawValue:)))
        } else if let all = json["open_in_preview"] as? Bool {
            previewTypes = all ? Set(PreviewType.allCases) : []
        }
        if let v = json["lightningtext_minimap"] as? Bool { showMinimap = v }
        if let v = json["lightningtext_show_sidebar"] as? Bool { showSidebar = v }
        if let widths = json["lightningtext_project_widths"] as? [String: Double] {
            sidebarWidths = Dictionary(uniqueKeysWithValues: widths.lazy.filter { $0.value.isFinite && $0.value >= Double(Self.minSidebarWidth) }.prefix(64).map { ($0.key, $0.value) })
        }
        if let v = json["lightningtext_sidebar_width"] as? NSNumber { sidebarWidth = CGFloat(v.doubleValue) }
        if let value = json["show_diagram_button"] as? Bool { showDiagramButton = value }
        if let order = json["plugin_icon_order"] as? [String] {
            var seen = Set<String>()
            pluginIconOrder = order.map { $0 == ":diagram" ? PluginLibrary.drawIOID : PluginLibrary.canonicalID($0) }
                .filter { seen.insert($0).inserted }
        }
        if let seconds = Self.diagramKeepAliveValue(json["diagram_keep_alive_seconds"]) {
            diagramKeepAliveSeconds = seconds
        }
        if let v = json["draw_indent_guides"] as? Bool { showIndentGuides = v }
        if let v = json["highlight_occurrences"] as? Bool { highlightOccurrences = v }
        if let raw = json["custom_themes"], let themes = CustomTheme.decode(raw) { customThemes = themes }
        if let v = json["color_scheme"] as? String {
            colorScheme = (v as NSString).lastPathComponent.replacingOccurrences(of: ".sublime-color-scheme", with: "")
        }
        if let top = json["line_padding_top"] as? NSNumber, let bottom = json["line_padding_bottom"] as? NSNumber {
            linePadding = CGFloat((top.doubleValue + bottom.doubleValue) / 2)
        }
        if let v = json["lightningtext_line_padding"] as? NSNumber { linePadding = CGFloat(v.doubleValue) }
        if let v = json["opacity"] as? NSNumber { opacity = v.intValue }
        if let v = json["lightningtext_opacity"] as? NSNumber { opacity = v.intValue }
        normalize()
    }

    static func diagramKeepAliveValue(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              let seconds = Int(exactly: number.doubleValue), diagramKeepAliveRange.contains(seconds) else { return nil }
        return seconds
    }

    static let colorKeys = ["foreground", "background", "selection", "selectionForeground", "caret",
                            "lineHighlight", "gutterForeground", "gutterBackground", "findHighlight"]

    mutating func normalize() {
        uiFontSize = uiFontSize.isFinite ? min(Self.uiFontRange.upperBound, max(Self.uiFontRange.lowerBound, uiFontSize)) : Self.defaults.uiFontSize
        consoleFontSize = consoleFontSize.isFinite ? min(72,max(6,consoleFontSize)) : Self.defaults.consoleFontSize
        fontSize = fontSize.isFinite ? min(72, max(6, fontSize)) : Self.defaults.fontSize
        linePadding = linePadding.isFinite ? min(24, max(0, linePadding)) : Self.defaults.linePadding
        if let width = sidebarWidth {
            sidebarWidth = width.isFinite && width > 0 ? max(Self.minSidebarWidth, width.rounded()) : nil
        }
        tabSize = min(16, max(1, tabSize))
        rulers = Array(Set(rulers.filter { (1...1000).contains($0) })).sorted()
        if !["none", "selection", "all"].contains(drawWhiteSpace) { drawWhiteSpace = "none" }
        if !["en", "zh-Hans"].contains(language) { language = "en" }
        if !CustomTheme.builtIns.contains(colorScheme) && customThemes[colorScheme] == nil { colorScheme = "Monokai" }
        colors = colors.filter { Self.colorKeys.contains($0.key) && NSColor(hexString: $0.value) != nil }
    }

    var json: [String: Any] {
        ["language": language, "font_face": fontFace, "font_size": Double(fontSize),
         "console_font_face": consoleFontFace, "console_font_size": Double(consoleFontSize),
         "ui_font_size": Double(uiFontSize), "tab_size": tabSize,
         "translate_tabs_to_spaces": translateTabsToSpaces, "word_wrap": wordWrap,
         "line_numbers": lineNumbers, "highlight_line": highlightLine, "draw_white_space": drawWhiteSpace,
         "auto_close_brackets": autoCloseBrackets, "auto_indent": autoIndent, "rulers": rulers,
         "scroll_past_end": scrollPastEnd, "show_minimap": showMinimap,
         "keyboard_shortcuts": shortcuts,
         "preview_file_types": previewTypes.map(\.rawValue).sorted(),
         "diagram_keep_alive_seconds": diagramKeepAliveSeconds,
         "plugin_icon_order": pluginIconOrder,
         "lightningtext_project_widths": sidebarWidths,
         "lightningtext_show_sidebar": showSidebar, "lightningtext_sidebar_width": Double(sidebarWidth ?? 0),
         "draw_indent_guides": showIndentGuides,
         "highlight_occurrences": highlightOccurrences, "color_scheme": colorScheme,
         "lightningtext_line_padding": Double(linePadding), "opacity": opacity, "editor_colors": colors,
         "custom_themes": customThemes.mapValues { $0.json }]
    }

    static var preferencesURL: URL { AppPaths.current.preferences }
    static var supportDirectory: URL { AppPaths.current.root }

    static func writeDefaultFileIfNeeded() {
        let url = preferencesURL
        guard !FileManager.default.fileExists(atPath: url.path) else { return }
        try? FileManager.default.createDirectory(at: supportDirectory, withIntermediateDirectories: true)
        if let data = try? JSONSerialization.data(withJSONObject: load().json, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: url, options: .atomic)
        }
    }
}

/// Tolerant JSON reader: strips `//` / `/* */` comments and trailing commas, as
/// used by Sublime's settings files.
enum JSONC {
    static func object(atPath path: String) -> [String: Any]? {
        guard let data = FileManager.default.contents(atPath: path),
              let text = String(data: data, encoding: .utf8) else { return nil }
        return object(from: text)
    }

    static func object(from text: String) -> [String: Any]? {
        let stripped = stripComments(text)
        let fixed = removeTrailingCommas(stripped)
        guard let data = fixed.data(using: .utf8),
              let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return value
    }

    static func stripComments(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count)
        var iterator = text.makeIterator()
        var inString = false
        var escaped = false
        var pending: Character?

        func next() -> Character? {
            if let p = pending { pending = nil; return p }
            return iterator.next()
        }

        while let c = next() {
            if inString {
                out.append(c)
                if escaped { escaped = false }
                else if c == "\\" { escaped = true }
                else if c == "\"" { inString = false }
                continue
            }
            if c == "\"" { inString = true; out.append(c); continue }
            if c == "/" {
                if let n = next() {
                    if n == "/" {
                        while let cc = next(), cc != "\n" { }
                        out.append("\n")
                        continue
                    } else if n == "*" {
                        var previous: Character = " "
                        while let cc = next() {
                            if previous == "*" && cc == "/" { break }
                            previous = cc
                        }
                        continue
                    } else {
                        out.append(c)
                        out.append(n)
                        continue
                    }
                }
                out.append(c)
                continue
            }
            out.append(c)
        }
        return out
    }

    static func removeTrailingCommas(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count)
        var inString = false
        var escaped = false
        let chars = Array(text)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if inString {
                out.append(c)
                if escaped { escaped = false }
                else if c == "\\" { escaped = true }
                else if c == "\"" { inString = false }
                i += 1
                continue
            }
            if c == "\"" { inString = true; out.append(c); i += 1; continue }
            if c == "," {
                var j = i + 1
                while j < chars.count, chars[j] == " " || chars[j] == "\n" || chars[j] == "\t" || chars[j] == "\r" { j += 1 }
                if j < chars.count, chars[j] == "}" || chars[j] == "]" {
                    i += 1
                    continue
                }
            }
            out.append(c)
            i += 1
        }
        return out
    }
}
