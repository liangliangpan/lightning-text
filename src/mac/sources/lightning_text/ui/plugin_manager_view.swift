import AppKit
import UniformTypeIdentifiers

/// The settings page only handles metadata. Opening the page never starts a web view.
final class PluginManagerView: NSStackView {
    private let library = PluginLibrary.shared
    private let status = NSTextField(wrappingLabelWithString: "")
    private var working = false
    var launch: ((String) -> Void)?
    let protocolLink = NSButton()

    init() {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 12
        widthAnchor.constraint(equalToConstant: 586).isActive = true
        NotificationCenter.default.addObserver(self, selector: #selector(refresh),
                                               name: .pluginsChanged, object: library)
        NotificationCenter.default.addObserver(self, selector: #selector(refresh),
                                               name: GitHistoryPlugin.settingChanged, object: nil)
        refresh()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func row(_ views: [NSView]) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.spacing = 10
        stack.alignment = .centerY
        stack.widthAnchor.constraint(equalToConstant: 586).isActive = true
        return stack
    }
    private func label(_ title: String, secondary: Bool = false) -> NSTextField {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: secondary ? 11 : 13, weight: secondary ? .regular : .medium)
        label.textColor = secondary ? .secondaryLabelColor : .labelColor
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }
    private func button(_ text: String, _ action: Selector, id: String = "") -> NSButton {
        let button = NSButton(title: text, target: self, action: action)
        button.identifier = .init(id)
        button.isEnabled = !working
        return button
    }
    private func toggle(_ text: String, id: String, on: Bool, action: Selector) -> NSButton {
        let control = NSButton(checkboxWithTitle: text, target: self, action: action)
        control.identifier = .init(id)
        control.state = on ? .on : .off
        control.isEnabled = !working
        return control
    }
    @objc private func toggleGitHistory(_ sender: NSButton) {
        GitHistoryPlugin.enabled = sender.state == .on
    }

    @objc func refresh() {
        for view in arrangedSubviews { removeArrangedSubview(view); view.removeFromSuperview() }
        let title = label(T("Plug-ins", "插件"))
        title.font = .systemFont(ofSize: 16, weight: .semibold)
        let link = T("View plug-in protocol", "查看插件协议")
        protocolLink.isBordered = false
        protocolLink.attributedTitle = NSAttributedString(string: link, attributes: [
            .font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.linkColor,
            .underlineStyle: NSUnderlineStyle.single.rawValue
        ])
        protocolLink.setAccessibilityLabel(link)
        protocolLink.setAccessibilityRole(.link)
        addArrangedSubview(row([title, protocolLink, NSView(), button(T("Show Folder", "打开目录"), #selector(showFolder)),
                                button(T("Install ZIP…", "安装 ZIP…"), #selector(chooseZIP))]))
        addArrangedSubview(label("~/.lightning-text/plugins/", secondary: true))
        let note = label(T("Trust only known plug-ins. They see the project path, tab titles and documents you open with them.",
                           "仅安装可信插件。插件可获取项目路径和标签标题，并可读写用它打开的文档。"), secondary: true)
        addArrangedSubview(note)
        let git = toggle(T("Git History", "Git 历史"), id: "org.lightningtext.git-history",
                         on: GitHistoryPlugin.enabled, action: #selector(toggleGitHistory(_:)))
        addArrangedSubview(row([git, label(T("Built-in · Right-click a file to view history or commit",
                                              "内置 · 右键点击文件即可查看历史或提交"), secondary: true)]))
        let list = library.plugins
        addArrangedSubview(label(T("Installed (\(list.count))", "已安装（\(list.count)）")))
        for plugin in list {
            let line = NSBox()
            line.boxType = .separator
            line.widthAnchor.constraint(equalToConstant: 586).isActive = true
            addArrangedSubview(line)
            let icon = NSImageView()
            icon.image = library.image(plugin)
            icon.symbolConfiguration = .init(pointSize: 18, weight: .medium)
            icon.widthAnchor.constraint(equalToConstant: 24).isActive = true
            icon.heightAnchor.constraint(equalToConstant: 24).isActive = true
            let formats = plugin.manifest.isText ? T("Text commands", "文本命令") :
                plugin.manifest.document?.extensions.map { "." + $0 }.joined(separator: ", ") ?? T("Tool", "工具")
            let detail = plugin.isBuiltIn ? T("Built-in", "内置") : formats
            let info = NSStackView(views: [label(plugin.title), label(plugin.manifest.version + "  ·  " + detail, secondary: true)])
            info.toolTip = plugin.id + "\n" + formats
            info.orientation = .vertical
            info.alignment = .leading
            info.spacing = 4
            info.widthAnchor.constraint(equalToConstant: plugin.isBuiltIn ? 178 : 134).isActive = true
            let open = button(T("Open", "打开"), #selector(openPlugin), id: plugin.id)
            open.isEnabled = plugin.enabled && !working
            let config = button(T("Settings…", "配置…"), #selector(configure(_:)), id: plugin.id)
            let actions: [NSView]
            let pinned = toggle(T("Pin", "固定"), id: plugin.id, on: plugin.pinned, action: #selector(pin(_:)))
            pinned.isEnabled = open.isEnabled
            if plugin.isBuiltIn {
                let menu = NSPopUpButton()
                menu.identifier = .init(plugin.id)
                menu.target = self
                menu.action = #selector(builtInMode(_:))
                menu.isEnabled = !working
                let automatic = plugin.manifest.defaultEnabled == true ? T("Default · On", "默认 · 启用") : T("Default · Off", "默认 · 停用")
                menu.addItems(withTitles: [automatic, T("Enabled", "启用"), T("Disabled", "停用")])
                menu.selectItem(at: plugin.enabledOverride.map { $0 ? 1 : 2 } ?? 0)
                actions = [menu, pinned, config, open]
            } else {
                let enabled = toggle(T("Enabled", "启用"), id: plugin.id, on: plugin.enabled, action: #selector(enable(_:)))
                let remove = button(T("Uninstall", "卸载"), #selector(uninstall(_:)), id: plugin.id)
                actions = [enabled, pinned, config, open, remove]
            }
            if plugin.manifest.isText {
                let hasContext = plugin.manifest.textCommands?.contains { $0.contextMenu == true } == true
                let menus = hasContext ? T("Tools + right-click", "工具和右键菜单") : T("Tools menu", "工具菜单")
                let location = label(plugin.configured ? menus :
                                     T("Needs access", "需配置授权"), secondary: true)
                location.toolTip = plugin.manifest.textCommands?.map(\.label).joined(separator: "\n")
                addArrangedSubview(row([info, location, NSView()] + actions.filter { $0 !== pinned && $0 !== open }))
            } else {
                addArrangedSubview(row([icon, info, NSView()] + actions))
            }
        }
        status.font = .systemFont(ofSize: 12)
        status.preferredMaxLayoutWidth = 570
        if library.indexError { report(PluginError.unsafe) }
        addArrangedSubview(status)
    }
    private func report(_ error: Error? = nil, text: String = "") {
        status.stringValue = error?.localizedDescription ?? text
        status.textColor = error == nil ? .secondaryLabelColor : .systemRed
    }
    @objc private func showFolder() {
        do {
            try FileManager.default.createDirectory(at: library.directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            NSWorkspace.shared.open(library.directory)
        } catch { report(error) }
    }
    @objc private func chooseZIP() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.zip]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        install(url)
    }

    func install(_ url: URL) {
        guard !working else { return }
        working = true
        report(text: T("Checking package…", "正在校验插件包…"))
        refresh()
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try PluginLibrary.Package(url: url) }
            DispatchQueue.main.async {
                self.working = false
                defer { self.refresh() }
                do {
                    let package = try result.get()
                    let name = package.manifest.title
                    if package.manifest.needsApproval {
                        var proposed = InstalledPlugin(manifest: package.manifest)
                        if let old = self.library.plugins.first(where: { $0.id == proposed.id }) {
                            proposed.values = old.values
                        }
                        let panel = PluginOptionsPanel(plugin: proposed, installing: true)
                        guard panel.review() else { self.report(); return }
                        try self.library.install(package, grants: panel.grants, values: panel.values, cliApprovals: panel.cliApprovals)
                    } else {
                        try self.library.install(package)
                    }
                    self.report(text: T("Installed \(name).", "已安装 \(name)。"))
                } catch { self.report(error) }
            }
        }
    }
    @objc private func configure(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue, let plugin = library.plugins.first(where: { $0.id == id }) else { return }
        PluginOptionsPanel.edit(plugin)
    }
    @objc private func builtInMode(_ sender: NSPopUpButton) {
        guard let id = sender.identifier?.rawValue else { return }
        let choice = sender.indexOfSelectedItem
        do { try library.update(id) { $0.enabledOverride = choice == 0 ? nil : choice == 1 }; report() }
        catch { report(error); refresh() }
    }
    @objc private func openPlugin(_ sender: NSButton) {
        if let id = sender.identifier?.rawValue { window?.close(); launch?(id) }
    }
    @objc private func enable(_ sender: NSButton) {
        do { try library.update(sender.identifier!.rawValue) { $0.enabled = sender.state == .on }; report() }
        catch { report(error); refresh() }
    }
    @objc private func pin(_ sender: NSButton) {
        do { try library.update(sender.identifier!.rawValue) { $0.pinned = sender.state == .on }; report() }
        catch { report(error); refresh() }
    }
    @objc private func uninstall(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue, let plugin = library.plugins.first(where: { $0.id == id }) else { return }
        let alert = NSAlert()
        alert.messageText = T("Uninstall \(plugin.title)?", "卸载 \(plugin.title)？")
        alert.informativeText = T("Your documents will be kept.", "你的文档将会保留。")
        alert.addButton(withTitle: L("Cancel"))
        alert.addButton(withTitle: T("Uninstall", "卸载")).hasDestructiveAction = true
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        do { try library.uninstall(id); report(text: T("Uninstalled.", "已卸载。")) } catch { report(error) }
    }
}
