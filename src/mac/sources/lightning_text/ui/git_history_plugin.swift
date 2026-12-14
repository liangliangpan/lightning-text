import AppKit

/// Only this signed, bundled panel can receive the native file context.
final class GitHistoryPlugin {
    static var enabled: Bool {
        get { !UserDefaults.standard.bool(forKey: "DisableBundledGitHistory") }
        set {
            UserDefaults.standard.set(!newValue, forKey: "DisableBundledGitHistory")
            NotificationCenter.default.post(name: settingChanged, object: nil)
        }
    }
    static let settingChanged = Notification.Name("LightningTextGitHistorySettingChanged")
    private(set) var panels: [URL: NSWindowController] = [:]

    init() {
        NotificationCenter.default.addObserver(self, selector: #selector(updateEnabledState), name: Self.settingChanged, object: nil)
    }

    @objc private func updateEnabledState() {
        if !Self.enabled { closePanels() }
    }

    func closePanels() {
        for panel in Array(panels.values) { panel.close() }
    }

    func dismiss(under path: URL) {
        for (url, panel) in panels where SidebarFiles.includes(path, url) { panel.close() }
    }

    @objc private func didClose(_ note: Notification) {
        guard let window = note.object as? NSWindow else { return }
        panels = panels.filter { $0.value.window !== window }
        NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: window)
    }

    static var factory: NSObject.Type? {
        guard let path = Bundle.main.builtInPlugInsURL?.appendingPathComponent("GitHistory.bundle") else { return nil }
        return Bundle(url: path)?.principalClass as? NSObject.Type
    }

    func open(_ url: URL, host: MainWindowController) {
        guard Self.enabled else { return }
        let path = url.standardizedFileURL
        if let panel = panels[path] { panel.showWindow(nil); return }
        let selector = NSSelectorFromString("panelWithOptions:")
        let options: [String: Any] = ["file": path, "host": host, "chinese": Localizer.chinese]
        guard let factory = Self.factory, factory.responds(to: selector),
              let panel = factory.perform(selector, with: options)?.takeUnretainedValue() as? NSWindowController,
              let window = panel.window else {
            host.toolStatus(T("Could not load Git History.", "无法加载 Git 历史插件。"))
            return
        }
        panels[path] = panel
        window.appearance = host.window?.appearance
        NotificationCenter.default.addObserver(self, selector: #selector(didClose(_:)),
                                               name: NSWindow.willCloseNotification, object: window)
        panel.showWindow(nil)
    }
}

extension MainWindowController {
    @objc func showGitHistory(_ url: URL) { gitHistory.open(url, host: self) }

    @objc func canCommitGitFile(_ url: URL) -> NSNumber {
        let blocked = siblingEditors.flatMap { $0.tabs }.contains {
            guard let file = $0.document.url, file.resolvingSymlinksInPath() == url.resolvingSymlinksInPath() else { return false }
            return $0.document.needsRecovery || $0.document.webDocument?.pending == true
        }
        return NSNumber(value: GitHistoryPlugin.enabled && !blocked)
    }

    @objc func showCurrentGitHistory(_ sender: Any?) {
        if let url = activeDocument.url { showGitHistory(url) }
    }
}
