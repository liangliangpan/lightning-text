import AppKit

/// Copies always inherit one of the two shipped palettes. A copy of a copy
/// takes its own overrides, so renaming the original cannot break it.
struct CustomTheme: Equatable {
    static let builtIns = ["Monokai", "Light"]
    var base: String
    var colors: [String: String] = [:]

    static func validName(_ name: String, excluding names: [String]) -> Bool {
        !name.isEmpty && name.count <= 48 &&
        name == name.trimmingCharacters(in: .whitespacesAndNewlines) &&
        name.rangeOfCharacter(from: .controlCharacters) == nil &&
        !name.contains("/") && !name.contains(".sublime-color-scheme") &&
        !(builtIns + ["Monokai (Dark)", "Monokai（深色）", "浅色"] + names)
            .contains { $0.caseInsensitiveCompare(name) == .orderedSame }
    }

    var json: [String: Any] { ["base": base, "colors": colors] }

    static func decode(_ value: Any) -> [String: CustomTheme]? {
        guard let entries = value as? [String: [String: Any]] else { return nil }
        var themes: [String: CustomTheme] = [:]
        for (name, item) in entries {
            guard validName(name, excluding: Array(themes.keys)),
                  let base = item["base"] as? String, builtIns.contains(base),
                  let colors = item["colors"] as? [String: String],
                  colors.allSatisfy({ Theme.paletteKeys.contains($0.key) && NSColor(hexString: $0.value) != nil })
            else { return nil }
            themes[name] = CustomTheme(base: base, colors: colors)
        }
        return themes
    }
}

extension EditorSettings {
    var currentTheme: CustomTheme {
        customThemes[colorScheme] ?? CustomTheme(base: colorScheme, colors: colors)
    }

    func copyName(for name: String) -> String {
        let stem = String(name.prefix(36)) + (language == "zh-Hans" ? " 副本" : " Copy")
        var candidate = stem
        var suffix = 2
        while !CustomTheme.validName(candidate, excluding: Array(customThemes.keys)) {
            candidate = stem + " \(suffix)"
            suffix += 1
        }
        return candidate
    }

    /// Keep old editor_colors preferences without making the shipped choices editable.
    mutating func importLegacyColors() {
        guard !colors.isEmpty, customThemes[colorScheme] == nil else { return }
        let name = copyName(for: colorScheme)
        customThemes[name] = currentTheme
        colorScheme = name
        colors = [:]
    }
}
