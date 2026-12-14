import AppKit

extension NSApplication {
    @objc func checkForLightningTextUpdates(_ sender: Any?) {
        UpdateWindow.present()
    }
}

@MainActor
final class UpdateWindow: NSWindowController, NSWindowDelegate {
    private static var active: UpdateWindow?
    private let heading = NSTextField(wrappingLabelWithString: "")
    private let detail = NSTextField(wrappingLabelWithString: "")
    private let progress = NSProgressIndicator()
    private let primary = NSButton(title: "", target: nil, action: nil)
    private let dismiss = NSButton(title: "", target: nil, action: nil)
    private var operation: Task<Void, Never>?
    private var offered: GitHubUpdate?
    private let check: () async throws -> GitHubUpdate

    static func present() {
        if let active { active.showWindow(nil); return }
        let panel = UpdateWindow()
        active = panel
        panel.start()
    }

    init(check: @escaping () async throws -> GitHubUpdate = GitHubUpdate.check) {
        self.check = check
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 478, height: 205),
                            styleMask: [.titled, .closable], backing: .buffered, defer: true)
        super.init(window: panel)
        panel.title = T("Software Update", "软件更新")
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.delegate = self
        panel.appearance = SettingsStore.shared.settings.windowAppearance
        let icon = NSImageView(frame: NSRect(x: 20, y: 108, width: 68, height: 68))
        icon.image = NSApp.applicationIconImage
        icon.imageScaling = .scaleProportionallyUpOrDown
        heading.frame = NSRect(x: 101, y: 153, width: 355, height: 24)
        heading.font = .systemFont(ofSize: 16, weight: .semibold)
        detail.frame = NSRect(x: 101, y: 86, width: 355, height: 60)
        detail.textColor = .secondaryLabelColor
        detail.maximumNumberOfLines = 3
        detail.lineBreakMode = .byTruncatingTail
        let version = NSTextField(labelWithString: "LightningText  " + AppVersion.current.label)
        version.frame = NSRect(x: 101, y: 69, width: 330, height: 17)
        version.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        version.textColor = .secondaryLabelColor
        progress.style = .spinning
        progress.controlSize = .small
        progress.isDisplayedWhenStopped = false
        progress.frame = NSRect(x: 427, y: 70, width: 16, height: 16)
        dismiss.keyEquivalent = "\u{1b}"
        primary.keyEquivalent = "\r"
        dismiss.target = self
        dismiss.action = #selector(closePanel)
        primary.target = self
        primary.action = #selector(proceed)
        for view in [icon, heading, detail, version, progress, primary, dismiss] as [NSView] {
            panel.contentView?.addSubview(view)
        }
        panel.center()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func display(_ title: String, _ text: String, action: String? = nil, busy: Bool = false) {
        heading.stringValue = title
        detail.stringValue = text
        detail.toolTip = text
        if busy { progress.startAnimation(nil) } else { progress.stopAnimation(nil) }
        primary.isHidden = action == nil
        primary.title = action ?? ""
        dismiss.title = busy || offered != nil ? L("Cancel") : T("Close", "关闭")
        dismiss.keyEquivalent = busy || action != nil ? "\u{1b}" : "\r"
        var right: CGFloat = 461
        for button in [primary, dismiss] where !button.isHidden {
            let width = max(94, ceil(button.fittingSize.width) + 8)
            right -= width
            button.frame = NSRect(x: right, y: 16, width: width, height: 32)
            right -= 4
        }
    }

    func start() {
        offered = nil
        display(T("Checking for updates…", "正在检查更新…"),
                T("Looking for the latest release on GitHub.", "正在从 GitHub 获取最新正式版本。"), busy: true)
        showWindow(nil)
        operation = Task { [weak self, check] in
            do {
                let release = try await check()
                guard !Task.isCancelled, let self else { return }
                if release.newer(than: .current) {
                    self.offered = release
                    let size = ByteCountFormatter.string(fromByteCount: Int64(release.bytes), countStyle: .file)
                    self.display(T("An update is available", "发现新版本"),
                                 T("LightningText \(release.version.label) · \(size)\nYour windows will reopen after the update.",
                                   "LightningText \(release.version.label) · \(size)\n更新完成后将自动重新打开当前窗口。"),
                                 action: T("Update and Restart", "更新并重启"))
                } else {
                    self.display(T("You’re up to date", "已是最新版本"),
                                 T("GitHub has no newer build for this Mac.", "GitHub 上没有适用于此 Mac 的更新构建。"))
                }
            } catch { if !Task.isCancelled { self?.failed(error) } }
        }
    }

    private func failed(_ error: Error) {
        offered = nil
        display(T("Update failed", "更新失败"), error.localizedDescription, action: T("Try Again", "重试"))
    }

    @objc private func proceed() {
        guard let offered else { start(); return }
        display(T("Preparing update…", "正在准备更新…"),
                T("Downloading and verifying LightningText \(offered.version.label).",
                  "正在下载并验证 LightningText \(offered.version.label)。"), busy: true)
        operation = Task { [weak self] in
            do {
                let prepared = try await offered.download()
                guard !Task.isCancelled, let self, let app = NSApp.delegate as? AppDelegate else { return }
                app.pendingUpdate = prepared
                NSApp.terminate(nil)
                // Termination returned because a window vetoed the restart.
                app.pendingUpdate = nil
                self.close()
            } catch { if !Task.isCancelled { self?.failed(error) } }
        }
    }

    @objc private func closePanel() { close() }
    func windowWillClose(_ notification: Notification) {
        operation?.cancel()
        if Self.active === self { Self.active = nil }
    }
}
