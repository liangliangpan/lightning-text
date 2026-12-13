import AppKit

/// Shares the persisted View-menu setting; closing a panel never toggles it back on.
final class PanelCloseButton: NSButton {
    private let label: String
    private let setting: WritableKeyPath<EditorSettings, Bool>

    init(label: String, setting: WritableKeyPath<EditorSettings, Bool>) {
        self.label = label
        self.setting = setting
        super.init(frame: .zero)
        image = NSImage(systemSymbolName: "xmark", accessibilityDescription: nil)
        symbolConfiguration = .init(pointSize: 11, weight: .medium)
        title = ""
        imagePosition = .imageOnly
        isBordered = false
        refusesFirstResponder = true
        target = self
        action = #selector(closePanel)
        updateAppearance()
        NotificationCenter.default.addObserver(self, selector: #selector(updateAppearance),
                                               name: .lightningTextSettingsChanged, object: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit { NotificationCenter.default.removeObserver(self) }

    @objc private func closePanel() {
        SettingsStore.shared.mutate { $0[keyPath: setting] = false }
    }

    @objc private func updateAppearance() {
        contentTintColor = Theme.shared.chromeColor("tabActiveForeground")
        toolTip = L(label)
        setAccessibilityLabel(L(label))
    }
}
