import AppKit

/// Native UI only. No plug-in JS runs while the user reviews permissions.
final class PluginOptionsPanel: NSPanel, NSWindowDelegate {
    let plugin: InstalledPlugin
    let installing: Bool
    private let stack = NSStackView()
    private let status = NSTextField(labelWithString: "")
    private(set) var controls: [String: NSControl] = [:]
    private(set) var boxes: [String: NSButton] = [:]
    private(set) var values: [String: PluginValue] = [:]
    private(set) var cliApprovals: [String: CLIApproval] = [:]
    private var programs: [String: CLIProgram] = [:]
    private var paths: [String: NSTextField] = [:]
    private var checking = false
    var grants: Set<String> { Set(boxes.compactMap { $0.value.state == .on && $0.value.isEnabled ? $0.key : nil }) }
    private let width: CGFloat = 514

    @objc private func applySettings() {
        appearance = SettingsStore.shared.settings.windowAppearance
        contentView?.layer?.backgroundColor = Theme.shared.chromeColor("sheetBackground").cgColor
    }

    init(plugin: InstalledPlugin, installing: Bool = false) {
        self.plugin = plugin
        self.installing = installing
        super.init(contentRect: NSRect(x: 0, y: 0, width: 580, height: 500),
                   styleMask: [.titled, .closable], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        delegate = self
        contentView?.wantsLayer = true
        applySettings()
        NotificationCenter.default.addObserver(self, selector: #selector(applySettings),
                                               name: .lightningTextSettingsChanged, object: SettingsStore.shared)
        title = installing ? T("Review plug-in permissions", "审核插件权限") : T("Plug-in settings", "插件设置")
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.widthAnchor.constraint(equalToConstant: width).isActive = true
        let manifest = plugin.manifest
        label(plugin.title, size: 19, bold: true)
        label(plugin.id + "   ·   " + manifest.version, size: 11, color: .secondaryLabelColor)
        if plugin.isBuiltIn {
            label(T("Included with LightningText", "随 LightningText 提供"), color: .secondaryLabelColor)
        }
        if manifest.needsApproval {
            section(T("Permissions", "权限"))
            if manifest.usesAICompose {
                permission("aihub.compose", T("Create drafts in AI Hub", "在 AI Hub 中创建草稿"),
                           T("Can draft a message and suggest a folder, harness and model in AI Hub. Only you can send it.",
                             "可在 AI Hub 创建草稿并预选目录、Harness 和模型。请核对后手动发送。"), caution: false)
            }
            if manifest.usesFiles {
                permission("filesystem.read", T("Read project files", "读取项目文件"),
                           T("Can list, read and monitor files in each current project and folders you select. Opening a single file may make its parent folder the project.",
                             "可列出、读取和监听当前项目及你另行选择的目录中的文件。切换项目后仍然生效。单独打开文件时，其所在目录可能成为项目目录。"), caution: true)
                if manifest.usesHTTP {
                    label(T("Granting both file and network access allows sending local file contents to any server.",
                            "同时授权文件读取和网络访问后，插件可将本地文件内容发送到任意服务器。"), color: .systemOrange)
                }
            }
            if manifest.usesHTTP {
                permission("network", T("HTTP and HTTPS · All addresses", "HTTP 和 HTTPS · 所有地址"),
                           T("Can send data to any server, including local and internal services. Plain HTTP is unencrypted.",
                             "可向任意服务器发送数据，包括本机及内网服务。明文 HTTP 不加密。"), caution: true)
            }
            let programs = manifest.tools.filter(\.isHostCLI)
            if !programs.isEmpty {
                label(T("Only trust plug-ins you know. Each checked program runs outside the sandbox as you. The plug-in controls its arguments and can use files, credentials and the network even when HTTP is off.",
                        "仅向可信插件授权。勾选的程序会以你的身份在沙箱外运行。插件可传入任意参数，使用本地文件、登录凭据和网络，即使未授权 HTTP 也可以联网。"),
                      color: .systemOrange)
                for command in programs { addProgram(command) }
            }
            for command in manifest.tools where !command.isHostCLI {
                let text = ([command.executable] + command.arguments).joined(separator: " ")
                let scope = command.workspace ? T("Current Git project", "当前 Git 项目") : T("Isolated", "隔离目录")
                let rules = (command.parameters ?? [:]).sorted { $0.key < $1.key }
                    .map { "\($0.key): \($0.value.min)…\($0.value.max)" }.joined(separator: ", ")
                let detail = command.supported ? [scope, rules, command.name].filter { !$0.isEmpty }.joined(separator: "  ·  ") :
                    T("High risk or unsupported. Execution blocked.", "高风险或未支持的命令，已禁止执行。")
                permission(command.grant, text + (command.required == true ? " *" : ""), detail,
                           caution: command.workspace, blocked: !command.supported)
            }
            if manifest.usesHTTP && manifest.tools.contains(where: { !$0.isHostCLI }) {
                label(T("Granting both allows sending command output over the network.",
                        "同时授权后，插件可以通过网络发送命令输出。"), color: .systemOrange)
            }
            if manifest.isText {
                permission("text.edit", T("Read and edit the current text", "读取和修改当前文本"),
                           T("Only when you run a command. No network, file or shell access.",
                             "只在你执行命令时生效，不能访问网络、文件或终端。"), caution: true)
                for command in manifest.textCommands ?? [] {
                    let scope = command.whole ? T("Document", "全文") : T("Selections", "选区")
                    let location = command.contextMenu == true ? T("Context menu", "右键菜单") : nil
                    label([scope, command.label, location, command.shortcut].compactMap { $0 }.joined(separator: "  ·  "),
                          color: .secondaryLabelColor)
                }
            } else if !manifest.isTool {
                label(T("This plug-in receives documents opened with it.", "插件可读取用它打开的文档。"), color: .secondaryLabelColor)
            }
            if !manifest.isText { label(T("Plug-ins receive the project path and tab titles, which may include the first line of unsaved documents.",
                    "插件会收到项目路径和标签标题。标题可能包含临时文档的首行文字。"),
                  color: .secondaryLabelColor) }
        }
        if !manifest.fields.isEmpty {
            section(T("Settings", "配置项"))
            for field in manifest.fields { addField(field) }
        } else if !manifest.needsApproval {
            label(T("No additional settings or permissions.", "此插件没有额外配置或权限。"), color: .secondaryLabelColor)
        }
        if manifest.tools.contains(where: { $0.required == true }) || manifest.fields.contains(where: { $0.required == true }) {
            label(T("* Required to open this plug-in.", "* 为启动插件所必需。"), size: 11, color: .secondaryLabelColor)
        }

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.documentView = stack
        let height = min(418, max(146, ceil(stack.fittingSize.height) + 12))
        setContentSize(NSSize(width: 580, height: height + 106))
        scroll.frame = NSRect(x: 24, y: 84, width: 546, height: height)
        stack.frame = NSRect(origin: .zero, size: NSSize(width: width, height: ceil(stack.fittingSize.height)))
        contentView?.addSubview(scroll)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: stack.isFlipped ? 0 : max(0, stack.frame.height - height)))
        status.frame = NSRect(x: 24, y: 53, width: 536, height: 22)
        status.textColor = .systemRed
        status.font = .systemFont(ofSize: 12)
        contentView?.addSubview(status)
        func action(_ text: String, _ selector: Selector, x: CGFloat, key: String = "") {
            let button = NSButton(title: text, target: self, action: selector)
            button.frame = NSRect(x: x, y: 13, width: 116, height: 32)
            button.keyEquivalent = key
            contentView?.addSubview(button)
        }
        action(T("Reset", "恢复默认"), #selector(resetFields), x: 16)
        if !installing && manifest.apiVersion == 2 {
            action(T("Show Log", "显示日志"), #selector(showLog), x: 140)
        }
        action(L("Cancel"), #selector(cancelOperation(_:)), x: 330, key: "\u{1b}")
        action(installing ? T("Install", "安装") : T("Save", "保存"), #selector(submit), x: 448, key: "\r")
        populate(defaults: false)
    }

    @objc private func showLog() {
        let file = PluginLibrary.shared.logs.file(for: plugin)
        guard FileManager.default.fileExists(atPath: file.path) else {
            status.stringValue = T("This plug-in has not written a log yet.", "此插件尚未写入日志。")
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([file])
    }

    private func section(_ text: String) {
        let line = NSBox()
        line.boxType = .separator
        line.widthAnchor.constraint(equalToConstant: width).isActive = true
        stack.addArrangedSubview(line)
        label(text, size: 14, bold: true)
    }
    private func label(_ text: String, size: CGFloat = 12, bold: Bool = false, color: NSColor = .labelColor) {
        let field = NSTextField(wrappingLabelWithString: text)
        field.font = .systemFont(ofSize: size, weight: bold ? .semibold : .regular)
        field.textColor = color
        field.preferredMaxLayoutWidth = width
        field.widthAnchor.constraint(equalToConstant: width).isActive = true
        stack.addArrangedSubview(field)
    }
    private func permission(_ id: String, _ title: String, _ detail: String, caution: Bool, blocked: Bool = false) {
        let check = NSButton(checkboxWithTitle: title, target: nil, action: nil)
        check.isEnabled = !blocked
        check.toolTip = title
        check.lineBreakMode = .byTruncatingTail
        check.widthAnchor.constraint(equalToConstant: width).isActive = true
        boxes[id] = check
        stack.addArrangedSubview(check)
        label(detail, size: 12, color: blocked ? .systemRed : caution ? .systemOrange : .secondaryLabelColor)
    }
    private func addProgram(_ command: PluginCommand) {
        let name = command.executable
        let title = name + (command.required == true ? " *" : "") + (command.description.map { "  ·  " + $0 } ?? "")
        guard command.supported else {
            permission(command.grant, title, T("This program is blocked.", "该程序已被禁止执行。"), caution: true, blocked: true)
            return
        }
        let box = NSButton(checkboxWithTitle: title, target: nil, action: nil)
        box.toolTip = title
        box.lineBreakMode = .byTruncatingTail
        boxes[command.grant] = box
        let choose = NSButton(title: T("Choose…", "选择程序…"), target: self, action: #selector(chooseProgram(_:)))
        choose.identifier = NSUserInterfaceItemIdentifier(name)
        let row = NSStackView(views: [box, choose])
        row.alignment = .centerY
        row.distribution = .fill
        row.widthAnchor.constraint(equalToConstant: width).isActive = true
        box.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        box.setContentHuggingPriority(.defaultLow, for: .horizontal)
        stack.addArrangedSubview(row)
        stack.setCustomSpacing(2, after: row)
        let path = NSTextField(labelWithString: "")
        path.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        path.lineBreakMode = .byTruncatingMiddle
        path.widthAnchor.constraint(equalToConstant: width).isActive = true
        paths[name] = path
        stack.addArrangedSubview(path)
        let previous = plugin.cliApprovals?[name]?.program
        let program = previous.flatMap { CLIProgram(name: name, url: URL(fileURLWithPath: $0.path)) } ?? CLIProgram.find(name)
        showProgram(name, program)
        if let previous, previous != program {
            label(T("Program changed. Review the path and grant access again.",
                    "程序已变更，请核对路径并重新勾选。"), color: .systemOrange)
        }
    }
    func showProgram(_ name: String, _ program: CLIProgram?) {
        programs[name] = program
        let path = paths[name]
        path?.stringValue = program?.target ?? T("Program not found. Choose the executable.", "没有找到程序，请手动选择可执行文件。")
        path?.toolTip = program.map { $0.path == $0.target ? $0.path : $0.path + " → " + $0.target }
        path?.textColor = program == nil ? .systemRed : .secondaryLabelColor
        boxes["cli:" + name]?.isEnabled = program != nil
        boxes["cli:" + name]?.state = .off
    }
    @objc private func chooseProgram(_ sender: NSButton) {
        guard let name = sender.identifier?.rawValue else { return }
        let picker = NSOpenPanel()
        picker.resolvesAliases = false
        picker.message = T("Choose the executable named \(name).", "请选择名为 \(name) 的可执行文件。")
        guard picker.runModal() == .OK, let url = picker.url else { return }
        guard let program = CLIProgram(name: name, url: url) else { status.stringValue = picker.message; return }
        showProgram(name, program)
        status.stringValue = ""
    }

    private func addField(_ field: PluginField) {
        let control: NSControl
        switch field.type {
        case .boolean:
            control = NSButton(checkboxWithTitle: T("On", "开启"), target: nil, action: nil)
        case .enum:
            let popup = NSPopUpButton()
            popup.addItem(withTitle: "—")
            for item in field.options ?? [] { popup.menu?.addItem(withTitle: item, action: nil, keyEquivalent: "") }
            control = popup
        default:
            let input = NSTextField()
            input.placeholderString = field.default?.display ?? field.type.rawValue
            if let low = field.min, let high = field.max {
                input.placeholderString = "\(PluginValue.number(low).display) – \(PluginValue.number(high).display)"
            }
            control = input
        }
        controls[field.key] = control
        control.setAccessibilityLabel(field.title)
        let title = NSTextField(labelWithString: field.title + (field.required == true ? " *" : ""))
        title.toolTip = field.title
        title.lineBreakMode = .byTruncatingTail
        title.widthAnchor.constraint(equalToConstant: 191).isActive = true
        control.widthAnchor.constraint(equalToConstant: 305).isActive = true
        let row = NSStackView(views: [title, control])
        row.spacing = 14
        row.alignment = .centerY
        stack.addArrangedSubview(row)
    }
    private func populate(defaults: Bool) {
        let current = plugin.effectiveValues
        for (id, box) in boxes {
            box.state = .off
            guard !defaults, !installing, box.isEnabled, plugin.grants?.contains(id) == true else { continue }
            if id.hasPrefix("cli:") {
                let name = String(id.dropFirst("cli:".count))
                guard let program = programs[name], program == plugin.cliApprovals?[name]?.program else { continue }
            }
            box.state = .on
        }
        for field in plugin.manifest.fields {
            let value = defaults ? field.default : current[field.key]
            let control = controls[field.key]
            if let popup = control as? NSPopUpButton {
                popup.selectItem(at: (field.options?.firstIndex(of: value?.display ?? "") ?? -1) + 1)
            } else if let button = control as? NSButton { button.state = value == .flag(true) ? .on : .off }
            else { control?.stringValue = value?.display ?? "" }
        }
        status.stringValue = ""
    }
    @objc func resetFields() { makeFirstResponder(nil); populate(defaults: true) }

    func validateFields() -> Bool {
        values = [:]
        for field in plugin.manifest.fields {
            guard let control = controls[field.key] else { return false }
            let value: PluginValue?
            let input = control.stringValue
            switch field.type {
            case .boolean: value = .flag((control as? NSButton)?.state == .on)
            case .enum:
                let popup = control as! NSPopUpButton
                value = popup.indexOfSelectedItem > 0 ? .text(popup.titleOfSelectedItem ?? "") : (field.required == true ? nil : field.default)
            case .integer, .number:
                let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
                value = trimmed.isEmpty && field.required != true ? field.default :
                    (Double(trimmed).map(PluginValue.number) ?? .text(input))
            case .string: value = .text(input)
            }
            guard field.accepts(value) else {
                let range = [field.min.map { "≥ " + PluginValue.number($0).display },
                             field.max.map { "≤ " + PluginValue.number($0).display }].compactMap { $0 }.joined(separator: ", ")
                status.stringValue = T("Check \(field.title) · \(field.type.rawValue) \(range)",
                                       "请检查「\(field.title)」· \(field.type.rawValue) \(range)")
                control.scrollToVisible(control.bounds)
                makeFirstResponder(control)
                return false
            }
            if value != field.default { values[field.key] = value }
        }
        return true
    }
    private var selection: [String: CLIProgram] {
        let selected = grants
        return programs.filter { selected.contains("cli:" + $0.key) }
    }
    private func prepareApprovals(_ done: @escaping (Bool) -> Void) {
        guard !checking else { return }
        let selected = selection
        cliApprovals = [:]
        guard !selected.isEmpty else { done(true); return }
        checking = true
        status.stringValue = T("Checking programs…", "正在检查程序…")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let approved = try? Dictionary(uniqueKeysWithValues: selected.map { name, program in
                (name, try program.approval(for: name))
            })
            RunLoop.main.perform(inModes: [.modalPanel, .default]) { [weak self] in
                guard let self else { return }
                self.checking = false
                guard let approved, self.selection == selected else {
                    self.status.stringValue = T("Program or selection changed. Check it again.", "程序或选择已变更，请重新检查。")
                    done(false)
                    return
                }
                self.status.stringValue = ""
                self.cliApprovals = approved
                done(true)
            }
        }
    }
    @objc func submit() {
        makeFirstResponder(nil)
        guard validateFields() else { return }
        prepareApprovals { [weak self] success in
            guard let self, success, NSApp.modalWindow === self, self.validateFields() else { return }
            NSApp.stopModal(withCode: .OK)
        }
    }
    override func cancelOperation(_ sender: Any?) { NSApp.stopModal(withCode: .cancel) }
    func windowShouldClose(_ sender: NSWindow) -> Bool { cancelOperation(nil); return false }
    func review() -> Bool {
        center()
        defer { orderOut(nil) }
        return NSApp.runModal(for: self) == .OK
    }
    @discardableResult static func edit(_ plugin: InstalledPlugin) -> Bool {
        let panel = PluginOptionsPanel(plugin: plugin)
        guard panel.review() else { return false }
        do {
            try PluginLibrary.shared.update(plugin.id) {
                $0.values = panel.values
                $0.grants = panel.grants
                $0.cliApprovals = panel.cliApprovals.isEmpty ? nil : panel.cliApprovals
            }
            return true
        } catch { NSAlert(error: error).runModal(); return false }
    }
}
