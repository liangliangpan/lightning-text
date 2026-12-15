import AppKit

extension EditorSettings {
    var windowAppearance: NSAppearance? {
        NSAppearance(named: currentTheme.base == "Light" ? .aqua : .darkAqua)
    }
}

extension Notification.Name {
    static let lightningTextSettingsError = Notification.Name("LightningTextSettingsError")
    static let lightningTextSettingsChanged = Notification.Name("LightningTextSettingsChanged")
    static let pluginIconOrderChanged = Notification.Name("LightningTextPluginIconOrderChanged")
    static let lightningTextSidebarLayoutChanged = Notification.Name("LightningTextSidebarLayoutChanged")
    static let lightningTextDocumentChanged = Notification.Name("LightningTextDocumentChanged")
    static let lightningTextSelectionsChanged = Notification.Name("LightningTextSelectionsChanged")
}

/// Colours resolved from Sublime Text's own Monokai colour scheme and Adaptive
/// theme, shipped as JSON so they can be tuned without recompiling.
final class Theme {
    static let shared = Theme()

    private var editor: [String: NSColor] = [:]
    private var chrome: [String: NSColor] = [:]

    private(set) var font: NSFont
    private(set) var boldFont: NSFont
    private(set) var italicFont: NSFont
    private(set) var boldItalicFont: NSFont
    private(set) var uiFont: NSFont
    private(set) var uiFontSmall: NSFont
    var uiLineHeight: CGFloat { ceil(uiFont.pointSize * 1.3) }

    init(preview: CustomTheme? = nil) {
        let settings = SettingsStore.shared.settings
        font = settings.font
        boldFont = font
        italicFont = font
        boldItalicFont = font
        uiFont = .systemFont(ofSize: settings.uiFontSize)
        uiFontSmall = .systemFont(ofSize: settings.uiFontSize - 1)
        rebuild(preview: preview)
    }

    private static let palette: [String: [String: String]] = {
        var json: [String: Any] = [:]
        // In a packaged app the SwiftPM bundle lives under Contents/Resources.
        let bundle = Bundle.main.url(forResource: "LightningText_LightningText", withExtension: "bundle")
            .flatMap(Bundle.init(url:)) ?? .module
        if let url = bundle.url(forResource: "palette", withExtension: "json", subdirectory: "resources"),
           let data = try? Data(contentsOf: url),
           let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            json = parsed
        } else if let url = bundle.url(forResource: "palette", withExtension: "json"),
                  let data = try? Data(contentsOf: url),
                  let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            json = parsed
        }
        return json as? [String: [String: String]] ?? [:]
    }()

    // The upstream palette also contains legacy keys with no drawing code.
    static let paletteKeys = Set(palette.values.flatMap { $0.keys })
        .subtracting(["selectionBorder", "bracketForeground", "invalidForeground", "tabDivider",
                      "tabCloseForeground", "statusBarDivider", "panelSelection", "sheetForeground",
                      "panelButtonActiveBackground", "panelButtonHoverBackground"])
        .union(["selectionForeground", "minimapBorder", "findCurrentForeground", "findCurrentBackground"])

    private func loadPalette() {
        if let e = Self.palette["editor"] {
            for (key, value) in e { editor[key] = NSColor(hexString: value) }
        }
        if let c = Self.palette["chrome"] {
            for (key, value) in c { chrome[key] = NSColor(hexString: value) }
        }
        if editor.isEmpty { editor = Theme.fallbackEditor }
        if chrome.isEmpty { chrome = Theme.fallbackChrome }
    }

    func rebuild(preview: CustomTheme? = nil) {
        editor.removeAll(); chrome.removeAll()
        loadPalette()
        let settings = SettingsStore.shared.settings
        let active = preview ?? settings.currentTheme
        if active.base == "Light" {
            for key in chrome.keys {
                chrome[key] = NSColor(hexString: key.lowercased().contains("background") ? "#F3F4F6" :
                    (key.lowercased().contains("border") || key.lowercased().contains("divider") ? "#D1D5DB" : "#374151"))
            }
            for (key, value) in ["panelSelection": "#DBEAFE", "sidebarSelection": "#DBEAFE", "accent": "#2563EB",
                                 "tabActiveBackground": "#FFFFFF", "panelBackground": "#FFFFFF",
                                 "minimapBackground": "#FFFFFF", "minimapViewport": "#33415525",
                                 "scrollbarThumb": "#64748B80", "scrollbarTrack": "#64748B15"] {
                chrome[key] = NSColor(hexString: value)
            }
            for (key, value) in [
                "background": "#FFFFFF", "foreground": "#1F2937", "caret": "#111827",
                "lineHighlight": "#F3F4F6", "selection": "#BFDBFE", "selectionBorder": "#60A5FA",
                "invisibles": "#94A3B8", "findHighlight": "#FDE68A", "findHighlightForeground": "#111827",
                "bracketForeground": "#475569", "gutterForeground": "#64748B", "gutterBackground": "#FFFFFF",
                "gutterDivider": "#E5E7EB", "comment": "#64748B", "string": "#166534", "stringKey": "#9A3412",
                "number": "#7E22CE", "constant": "#7E22CE", "keyword": "#BE185D", "storageType": "#0369A1",
                "type": "#0369A1", "function": "#2563EB", "functionCall": "#2563EB", "tag": "#BE185D",
                "attribute": "#9A3412", "variable": "#1F2937", "parameter": "#9A3412", "operator": "#BE185D",
                "punctuation": "#374151", "invalid": "#DC2626", "invalidForeground": "#FFFFFF",
                "markupHeading": "#1D4ED8", "markupBold": "#1F2937", "markupItalic": "#1F2937",
                "markupLink": "#0369A1", "markupCode": "#166534", "markupList": "#7E22CE",
                "diffAdded": "#15803D", "diffDeleted": "#B91C1C", "diffChanged": "#A16207"
            ] { editor[key] = NSColor(hexString: value) }
        }
        for (key, value) in active.colors where editor[key] != nil || key == "selectionForeground" {
            editor[key] = NSColor(hexString: value)
        }
        if active.colors["selectionForeground"] == nil { editor["selectionForeground"] = editor["foreground"] }
        if let background = active.colors["background"].flatMap(NSColor.init(hexString:)) {
            if active.colors["gutterBackground"] == nil { editor["gutterBackground"] = background }
            chrome["tabActiveBackground"] = background
            chrome["minimapBackground"] = background
        }
        for (key, value) in active.colors where chrome[key] != nil {
            chrome[key] = NSColor(hexString: value)
        }
        chrome["minimapBorder"] = active.colors["minimapBorder"].flatMap(NSColor.init(hexString:)) ?? chromeColor("minimapBackground").contrastingText.withAlphaComponent(0.24)
        // Resolve translucent custom highlights against the page, independently of selection.
        let highlight = color("findHighlight")
        let fill = color("background").blended(withFraction: highlight.alphaComponent,
                                               of: highlight.withAlphaComponent(1)) ?? highlight
        editor["findMatchBackground"] = fill
        if active.colors["findHighlight"] != nil && active.colors["findHighlightForeground"] == nil {
            editor["findHighlightForeground"] = fill.contrastingText
        }
        editor["findCurrentBackground"] = active.colors["findCurrentBackground"].flatMap(NSColor.init(hexString:)) ?? chromeColor("accent")
        editor["findCurrentForeground"] = active.colors["findCurrentForeground"].flatMap(NSColor.init(hexString:)) ?? color("findCurrentBackground").contrastingText
        if preview == nil { rebuildFonts() }
    }

    func rebuildFonts() {
        let settings = SettingsStore.shared.settings
        let base = settings.font
        let manager = NSFontManager.shared
        font = base
        boldFont = manager.convert(base, toHaveTrait: .boldFontMask)
        italicFont = manager.convert(base, toHaveTrait: .italicFontMask)
        boldItalicFont = manager.convert(manager.convert(base, toHaveTrait: .boldFontMask), toHaveTrait: .italicFontMask)
        uiFont = .systemFont(ofSize: settings.uiFontSize)
        uiFontSmall = .systemFont(ofSize: settings.uiFontSize - 1)
    }

    func swatch(_ key: String) -> NSColor {
        editor[key] ?? chromeColor(key)
    }

    func color(_ key: String) -> NSColor {
        editor[key] ?? NSColor.magenta
    }

    func chromeColor(_ key: String) -> NSColor {
        chrome[key] ?? NSColor.magenta
    }

    func color(for role: TokenRole) -> NSColor {
        switch role {
        case .plain: return color("foreground")
        case .comment: return color("comment")
        case .string: return color("string")
        case .stringKey: return color("stringKey")
        case .number: return color("number")
        case .constant: return color("constant")
        case .keyword: return color("keyword")
        case .storageType: return color("storageType")
        case .type: return color("type")
        case .function: return color("function")
        case .functionCall: return color("functionCall")
        case .tag: return color("tag")
        case .attribute: return color("attribute")
        case .variable: return color("variable")
        case .parameter: return color("parameter")
        case .operatorTok: return color("operator")
        case .punctuation: return color("punctuation")
        case .invalid: return color("invalid")
        case .markupHeading: return color("markupHeading")
        case .markupBold: return color("markupBold")
        case .markupItalic: return color("markupItalic")
        case .markupLink: return color("markupLink")
        case .markupCode: return color("markupCode")
        case .markupList: return color("markupList")
        case .diffAdded: return color("diffAdded")
        case .diffDeleted: return color("diffDeleted")
        case .diffChanged: return color("diffChanged")
        }
    }

    /// Font traits a role renders with, mirroring Monokai's font_style rules.
    func italic(for role: TokenRole) -> Bool {
        switch role {
        case .storageType, .parameter, .markupItalic: return true
        default: return false
        }
    }

    func bold(for role: TokenRole) -> Bool {
        switch role {
        case .markupHeading, .markupBold: return true
        default: return false
        }
    }

    func font(for role: TokenRole) -> NSFont {
        let italic = self.italic(for: role)
        let bold = self.bold(for: role)
        if italic && bold { return boldItalicFont }
        if italic { return italicFont }
        if bold { return boldFont }
        return font
    }

    private static let fallbackEditor: [String: NSColor] = [
        "background": NSColor(hexString: "#282923")!,
        "foreground": NSColor(hexString: "#F8F8F2")!,
    ]
    private static let fallbackChrome: [String: NSColor] = [
        "sheetBackground": NSColor(hexString: "#3C3D37")!,
        "tabBarBackground": NSColor(hexString: "#3C3D37")!,
        "tabActiveBackground": NSColor(hexString: "#282923")!,
        "statusBarBackground": NSColor(hexString: "#383933")!,
    ]
}

extension NSColor {
    /// Choose the higher contrast of black and white using relative sRGB luminance.
    fileprivate var contrastingText: NSColor {
        guard let rgb = usingColorSpace(.sRGB) else { return .black }
        func linear(_ c: CGFloat) -> CGFloat {
            c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        let luminance = 0.2126 * linear(rgb.redComponent) + 0.7152 * linear(rgb.greenComponent)
            + 0.0722 * linear(rgb.blueComponent)
        return luminance > 0.179 ? .black : .white
    }

    var preferenceHex: String {
        let rgb = usingColorSpace(.sRGB) ?? self
        // The system picker can return wide-gamut colors outside the sRGB range.
        func byte(_ value: CGFloat) -> Int { Int((min(1, max(0, value)) * 255).rounded()) }
        return String(format: "#%02X%02X%02X%02X", byte(rgb.redComponent), byte(rgb.greenComponent),
                      byte(rgb.blueComponent), byte(rgb.alphaComponent))
    }

    convenience init?(hexString: String) {
        var text = hexString.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("#") { text.removeFirst() }
        guard text.allSatisfy({ $0.isHexDigit }) else { return nil }
        var alpha: CGFloat = 1
        if text.count == 8 {
            let a = text.suffix(2)
            alpha = CGFloat(Int(a, radix: 16) ?? 255) / 255
            text = String(text.prefix(6))
        }
        guard text.count == 6, let value = Int(text, radix: 16) else { return nil }
        self.init(srgbRed: CGFloat((value >> 16) & 0xFF) / 255,
                  green: CGFloat((value >> 8) & 0xFF) / 255,
                  blue: CGFloat(value & 0xFF) / 255,
                  alpha: alpha)
    }
}
