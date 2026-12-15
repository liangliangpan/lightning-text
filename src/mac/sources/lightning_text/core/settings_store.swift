import AppKit

/// A single validated, atomic preferences store shared by every editor mode.
/// Tests and previews never write to the user's preferences.
final class SettingsStore {
    static var isTestRun: Bool {
        CommandLine.arguments.contains { $0.hasSuffix("test") && $0.hasPrefix("--") || $0 == "--preview" }
    }
    static let shared = SettingsStore(url: isTestRun ? nil : EditorSettings.preferencesURL,
                                      initial: isTestRun ? .defaults : EditorSettings.load())
    private(set) var settings: EditorSettings
    private(set) var errorMessage: String?
    let url: URL?
    private var lastData: Data?
    private var timer: Timer?
    private var initializing = true
    private let legacyOpacity: Int?

    init(url: URL?, initial: EditorSettings = .defaults, legacyOpacity: Int? = nil) {
        self.url = url
        self.legacyOpacity = legacyOpacity ?? (url == EditorSettings.preferencesURL
            ? (UserDefaults.standard.object(forKey: "opacity") as? NSNumber)?.intValue : nil)
        settings = initial
        if let url, FileManager.default.fileExists(atPath: url.path) { reload() }
        initializing = false
    }

    deinit { timer?.invalidate() }

    enum Failure: LocalizedError {
        case invalid(String)
        var errorDescription: String? {
            if case .invalid(let message) = self { return message }
            return nil
        }
    }

    static func parse(_ data: Data) throws -> [String: Any] {
        guard let text = String(data: data, encoding: .utf8), let raw = JSONC.object(from: text) else {
            throw Failure.invalid("Invalid preferences JSON. The previous settings are still active.")
        }
        let json = EditorSettings.upgraded(raw)
        let booleans = ["translate_tabs_to_spaces", "word_wrap", "line_numbers", "highlight_line",
                        "auto_close_brackets", "auto_indent", "scroll_past_end", "show_minimap", "open_in_preview",
                        "lightningtext_minimap", "lightningtext_show_sidebar", "show_diagram_button", "draw_indent_guides", "highlight_occurrences"]
        for key in booleans where json[key] != nil {
            guard let value = json[key] as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else {
                throw Failure.invalid("Expected true or false: " + key)
            }
        }
        for key in ["font_size", "console_font_size", "ui_font_size", "tab_size", "lightningtext_sidebar_width",
                    "lightningtext_line_padding", "line_padding_top", "line_padding_bottom", "opacity", "lightningtext_opacity"] where json[key] != nil {
            guard let value = json[key] as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(), value.doubleValue.isFinite else {
                throw Failure.invalid("Expected a finite number: " + key)
            }
        }
        if let value = json["keyboard_shortcuts"] {
            guard let bindings = value as? [String:String], bindings.values.allSatisfy({ Shortcut(stored: $0) != nil }) else {
                throw Failure.invalid("Invalid keyboard shortcuts")
            }
        }
        if let value = json["preview_file_types"] {
            guard let types = value as? [String], types.allSatisfy({ PreviewType(rawValue: $0) != nil }) else {
                throw Failure.invalid("Invalid preview file types.")
            }
        }
        if let value = json["plugin_icon_order"] {
            guard let ids = value as? [String], ids.allSatisfy({ !$0.isEmpty }), Set(ids).count == ids.count else {
                throw Failure.invalid("Expected unique icon IDs: plugin_icon_order")
            }
        }
        if let value = json["diagram_keep_alive_seconds"], EditorSettings.diagramKeepAliveValue(value) == nil {
            throw Failure.invalid("Enter a whole number of seconds from 0 to 3600 for hidden diagrams.")
        }
        for key in ["font_face", "console_font_face", "language", "color_scheme", "draw_white_space"] where json[key] != nil {
            guard let value = json[key] as? String, !value.isEmpty else {
                throw Failure.invalid("Expected nonempty text: " + key)
            }
        }
        if let language = json["language"] as? String, !["en", "zh-Hans"].contains(language) {
            throw Failure.invalid("Language must be en or zh-Hans.")
        }
        if let font = json["font_face"] as? String, NSFont(name: font, size: 12) == nil {
            throw Failure.invalid("Font is not installed: " + font)
        }
        if let font = json["console_font_face"] as? String, NSFont(name: font, size: 12)?.isFixedPitch != true {
            throw Failure.invalid("Choose an installed monospaced font.")
        }
        guard let themes = CustomTheme.decode(json["custom_themes"] ?? [String: Any]()) else {
            throw Failure.invalid("Invalid custom theme.")
        }
        if let theme = json["color_scheme"] as? String, !CustomTheme.builtIns.contains(theme), themes[theme] == nil {
            throw Failure.invalid("Unknown theme.")
        }
        if let colors = json["editor_colors"] {
            guard let colors = colors as? [String: String] else { throw Failure.invalid("Expected a color dictionary: editor_colors") }
            for (key, value) in colors where !EditorSettings.colorKeys.contains(key) || NSColor(hexString: value) == nil {
                throw Failure.invalid("Invalid editor color: " + key)
            }
        }
        for key in EditorSettings.colorKeys where json[key] != nil {
            guard let value = json[key] as? String, NSColor(hexString: value) != nil else {
                throw Failure.invalid("Invalid editor color: " + key)
            }
        }
        if let value = json["rulers"], !(value is [Int]) { throw Failure.invalid("Expected column numbers: rulers") }
        return json
    }

    func startWatching() {
        guard url != nil, timer == nil else { return }
        let timer = Timer(timeInterval: 0.75, repeats: true) { [weak self] _ in self?.reloadIfChanged() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func reloadIfChanged() {
        guard let url else { return }
        let data = try? Data(contentsOf: url)
        if data != lastData { reload() }
    }

    func reload() {
        guard let url else { return }
        do {
            let data = try Data(contentsOf: url)
            lastData = data
            let json = try Self.parse(data)
            var next = EditorSettings()
            if let base = JSONC.object(atPath: NSString(string: "~/Library/Application Support/Sublime Text/Packages/User/Preferences.sublime-settings").expandingTildeInPath) {
                next.apply(base)
            }
            next.apply(json)
            next.importLegacyColors()
            if json["opacity"] == nil, json["lightningtext_opacity"] == nil, let legacyOpacity {
                next.opacity = legacyOpacity
            }
            if next != settings || errorMessage != nil { install(next) }
        } catch {
            errorMessage = error.localizedDescription
            if !initializing { NotificationCenter.default.post(name: .lightningTextSettingsError, object: self) }
        }
    }

    @discardableResult
    func update(_ body: (inout EditorSettings) -> Void) -> Bool {
        // Merge a valid external edit even if the watcher has not fired yet.
        reloadIfChanged()
        var next = settings
        body(&next)
        next.normalize()
        do {
            if let url {
                var json: [String: Any] = [:]
                if FileManager.default.fileExists(atPath: url.path) {
                    json = try Self.parse(Data(contentsOf: url))
                }
                // Keep unrelated advanced keys; remove aliases that would override our choices.
                for key in EditorSettings.colorKeys + ["lightningtext_opacity", "lightningtext_minimap", "line_padding_top", "line_padding_bottom"] {
                    json.removeValue(forKey: key)
                }
                json.removeValue(forKey: "open_in_preview")
                json.merge(next.json) { _, new in new }
                let data = try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys])
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: url, options: .atomic)
                lastData = data
            }
            install(next)
            return true
        } catch {
            errorMessage = error.localizedDescription
            NotificationCenter.default.post(name: .lightningTextSettingsError, object: self)
            return false
        }
    }

    @discardableResult
    func resetToDefaults() -> Bool {
        var next = EditorSettings.defaults
        next.language = settings.language
        next.customThemes = settings.customThemes
        do {
            if let url, FileManager.default.fileExists(atPath: url.path) {
                let data = try Data(contentsOf: url)
                if (try? Self.parse(data)) == nil {
                    try data.write(to: url.appendingPathExtension("invalid-" + UUID().uuidString), options: .atomic)
                    let replacement = try JSONSerialization.data(withJSONObject: next.json, options: [.prettyPrinted, .sortedKeys])
                    try replacement.write(to: url, options: .atomic)
                    lastData = replacement
                }
            }
            return update { $0 = next }
        } catch {
            errorMessage = error.localizedDescription
            NotificationCenter.default.post(name: .lightningTextSettingsError, object: self)
            return false
        }
    }

    func mutate(_ body: (inout EditorSettings) -> Void) { _ = update(body) }

    private func install(_ next: EditorSettings) {
        var previous = settings
        settings = next
        errorMessage = nil
        guard !initializing, self === Self.shared else { return }
        if previous.shortcuts != next.shortcuts, let menu = NSApp.mainMenu as? ShortcutMenu {
            menu.apply(next.shortcuts)
            TextCommandMenu.update(menu)
        }
        if previous.pluginIconOrder != next.pluginIconOrder {
            var reordered = previous
            reordered.pluginIconOrder = next.pluginIconOrder
            if reordered == next {
                NotificationCenter.default.post(name: .pluginIconOrderChanged, object: self)
                return
            }
        }
        // A sidebar layout change must not invalidate every tab or scroll to the caret.
        if previous.showSidebar != next.showSidebar || previous.sidebarWidth != next.sidebarWidth ||
            previous.sidebarWidths != next.sidebarWidths {
            previous.showSidebar = next.showSidebar
            previous.sidebarWidths = next.sidebarWidths
            previous.sidebarWidth = next.sidebarWidth
            if previous == next {
                NotificationCenter.default.post(name: .lightningTextSidebarLayoutChanged, object: self)
                return
            }
        }
        Theme.shared.rebuild()
        NotificationCenter.default.post(name: .lightningTextSettingsChanged, object: self)
    }
}
