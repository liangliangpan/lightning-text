import AppKit
import UniformTypeIdentifiers

// Only a built-in tool identifier is persisted, never the text being converted.
enum ConverterMode: String {
    case time, base64, url, hex
    static let preference = "converter.selectedMode"
    static var selected: Self {
        get { UserDefaults.standard.string(forKey: preference).flatMap(Self.init(rawValue:)) ?? .time }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: preference) }
    }
}

// Only the bundled game can exchange this fixed set of local preferences.
// Its WebKit data store stays ephemeral, like every other tool.
enum GameProgress {
    static let key = "superQ.progress"
    static var current: [String: Any] {
        UserDefaults.standard.dictionary(forKey: key) ?? ["open": 0, "done": [Int](), "muted": false, "hi": 0]
    }

    static func save(_ value: Any?) {
        guard let data = value as? [String: Any], let level = data["open"] as? Int,
              (0..<32).contains(level), let done = data["done"] as? [Int], done.count <= 32,
              done.allSatisfy({ (0...level).contains($0) }), let muted = data["muted"] as? Bool,
              let score = data["hi"] as? Int, (0...Int(Int32.max)).contains(score) else { return }
        // Each course owns three bits. Older saves lack this field, and
        // two game tabs may have collected different stars on the same course.
        let empty = Array(repeating: 0, count: 32)
        guard let stars = (data["shards"] ?? empty) as? [Int],
              stars.count == 32, stars.allSatisfy({ (0...7).contains($0) }) else { return }
        let previous = current
        let existing = previous["shards"] as? [Int] ?? empty
        let merged = existing.count == 32 ? zip(existing, stars).map { $0 | $1 } : stars
        let highest = max(level, previous["open"] as? Int ?? 0)
        let completed = Set(done + (previous["done"] as? [Int] ?? [])).sorted()
        guard let language = (data["language"] ?? previous["language"] ?? "zh") as? String,
              language == "zh" || language == "en" else { return }
        var progress: [String: Any] = ["open": highest, "done": completed, "muted": muted, "shards": merged,
                                       "language": language, "hi": max(score, previous["hi"] as? Int ?? 0)]
        // Merge the two personal bests independently. A stale or legacy tab
        // must not erase a faster time or a higher score from another window.
        var best = previous["records"] as? [[String: Int]] ?? []
        if data["records"] != nil {
            guard let incoming = data["records"] as? [[String: Int]], incoming.count == 32 else { return }
            if best.count != 32 { best = Array(repeating: ["cs": 0, "score": 0], count: 32) }
            for (i, item) in incoming.enumerated() {
                guard let cs = item["cs"], (0..<100_000_000).contains(cs),
                      let points = item["score"], (0...Int(Int32.max)).contains(points),
                      cs > 0 || points == 0 else { return }
                if cs == 0 { continue }
                let old = best[i]["cs"] ?? 0
                best[i] = ["cs": old == 0 ? cs : min(old, cs), "score": max(points, best[i]["score"] ?? 0)]
            }
        }
        if !best.isEmpty { progress["records"] = best }
        UserDefaults.standard.set(progress, forKey: key)
    }
}

/// A restored background tab owns just this container and its snapshot. Resolve
/// the plug-in only once AppKit actually puts the tab in a window.
final class WebEditorView: NSView {
    private let buffer: WebDocumentBuffer
    private let document: Document
    private weak var host: MainWindowController?
    private(set) var webView: NSView?
    private(set) var ready = false
    private(set) var presenting = false
    var canPresent: Bool { ready && buffer.plugin.isDrawIO }
    private let requests = PluginRequests()
    private struct Interface: Equatable {
        let locale = Localizer.chinese ? "zh-Hans" : "en"
        let name = SettingsStore.shared.settings.colorScheme
        let theme = SettingsStore.shared.settings.currentTheme
        let fonts: [String: CGFloat]?
        var dark: Bool { theme.base != "Light" }
        var json: [String: Any] { ["name": name, "dark": dark, "colors": theme.colors] }
    }
    private func currentInterface() -> Interface {
        let settings = SettingsStore.shared.settings
        return Interface(fonts: buffer.plugin.isAI ? ["editor":settings.fontSize, "ui":settings.uiFontSize] : nil)
    }
    private var lastInterface: Interface?
    private var environment: PluginEnvironment?
    private var previousValues: [String: PluginValue] = [:]
    private var authorized: Set<String> = []
    private var cliApprovals: [String: CLIApproval]?
    private var timeout: Timer?
    private var eviction: Timer?
    private var hiddenAt: Date?
    private var pendingFlush: String?
    private var exportingMap = false
    #if DEBUG || LIGHTNINGTEXT_TESTS
    var mapExportDestination: ((String) -> URL?)?
    #endif
    // Transient request drafts never enter document recovery or the registry.
    private var postmanSession: String?
    private var aiDraft: [String: Any]?

    var chatForRecovery: String? {
        guard buffer.plugin.isAI else { return nil }
        if let id = aiDraft?["_host"] as? String, id != "local" { return nil }
        return (aiDraft?["id"] as? String).flatMap(UUID.init(uuidString:))?.uuidString ?? ""
    }

    func restoreChat(_ id: String) {
        // The page resolves this identifier against its existing history. Never replay a prompt.
        aiDraft = ["id": UUID(uuidString: id)?.uuidString ?? ""]
    }

    func isViewingAI(_ source: String, _ id: String) -> Bool {
        NSApp.isActive && window?.isKeyWindow == true && host?.activeWebEditor === self
            && (aiDraft?["_host"] as? String ?? "local") == source && aiDraft?["id"] as? String == id
    }

    func focusAI(_ source: String, _ id: String) {
        guard buffer.plugin.isAI, let host else { return }
        host.newPlugin(PluginLibrary.aiID)
        window?.makeKeyAndOrderFront(nil)
        aiEvent(["type":"openTask","source":source,"id":id])
    }

    func aiEvent(_ event: [String: Any]) {
        guard buffer.plugin.isAI, ready, window != nil || event["type"] as? String == "visibility" else { return }
        send(["action": "aiEvent", "event": event])
    }
    private var revision = 0
    private var rejected = false
    private var releaseAfterFlush = false
    private let message = NSTextField(labelWithString: "")
    private lazy var retry = NSButton(title: L("Retry"), target: self, action: #selector(reload))
    override var acceptsFirstResponder: Bool { true }

    init(buffer: WebDocumentBuffer, document: Document, host: MainWindowController) {
        self.buffer = buffer
        self.document = document
        self.host = host
        super.init(frame: .zero)
        NotificationCenter.default.addObserver(self, selector: #selector(pluginChanged),
                                               name: .pluginsChanged, object: PluginLibrary.shared)
        NotificationCenter.default.addObserver(self, selector: #selector(syncInterface),
                                               name: .lightningTextSettingsChanged, object: SettingsStore.shared)
        message.alignment = .center
        message.lineBreakMode = .byWordWrapping
        message.maximumNumberOfLines = 3
        message.textColor = .secondaryLabelColor
        retry.isHidden = true
        addSubview(message)
        addSubview(retry)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        message.frame = NSRect(x: 8, y: bounds.midY, width: max(0, bounds.width - 16), height: 54)
        retry.frame = NSRect(x: bounds.midX - 52, y: bounds.midY - 38, width: 104, height: 32)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        eviction?.invalidate()
        hiddenAt = nil
        releaseAfterFlush = false
        if window != nil {
            if webView == nil { reload() } else {
                syncInterface()
                if buffer.plugin.isAI { aiEvent(["type": "visibility", "visible": true]) }
            }
            requests.setFilesActive(environment?.activeTab["id"] == document.pluginTabID)
        } else if webView != nil {
            if buffer.plugin.isAI { aiEvent(["type": "visibility", "visible": false]) }
            requests.setFilesActive(false)
            requests.cancel()
            host?.webEditorDidHide(self)
            guard ready else { stop(); return }
            // A quick tab switch retains the editor and its undo history.
            // Commit any label before throttling the hidden WebKit page.
            requestFlush(reason: "hide")
            hiddenAt = Date()
            updateKeepAlive()
        }
    }

    /// Changing preferences while the tab is hidden keeps the original
    /// switch time. A shorter duration may already have elapsed.
    func updateKeepAlive() {
        guard let hiddenAt, window == nil else { return }
        let seconds = SettingsStore.shared.settings.diagramKeepAliveSeconds
        let deadline = hiddenAt.addingTimeInterval(TimeInterval(seconds))
        eviction?.invalidate()
        guard deadline > Date() else { releaseIfHidden(); return }
        releaseAfterFlush = false
        let timer = Timer(fire: deadline, interval: 0, repeats: false) { [weak self] _ in
            self?.releaseIfHidden()
        }
        eviction = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func releaseIfHidden() {
        guard window == nil else { return }
        if pendingFlush != nil || buffer.pending || rejected {
            releaseAfterFlush = true
            // Inactive editors defer their next automatic checkpoint. A real
            // eviction still needs their latest content before releasing JS.
            if pendingFlush == nil && buffer.pending && !rejected { requestFlush(reason: "hide") }
            return
        }
        stop()
    }

    @objc private func reload() {
        stop()
        retry.isHidden = true
        revision = 0
        rejected = false
        message.stringValue = T("Loading plug-in…", "正在加载插件…")
        if buffer.plugin.isAI, registered?.canOpen != true {
            message.stringValue = T("AI Hub is disabled. Enable it in Settings → Plug-ins.",
                                    "AI Hub 已停用，请在设置 → 插件中启用。")
            return
        }
        let selector = NSSelectorFromString("editorWithHost:options:")
        let plugin = buffer.plugin
        guard let root = try? PluginLibrary.shared.verifiedFolder(plugin) else { failed(); return }
        var options: [String: Any] = ["pluginRoot": root.path, "entry": plugin.manifest.entry,
                                      "embeddedEditor": plugin.isDrawIO, "aiHub": plugin.isAI,
                                      "compressedScripts": plugin.isSuperQ || plugin.isAI]
        if plugin.manifest.needsApproval && !plugin.isBuiltIn {
            guard let hashes = plugin.hashes, !hashes.isEmpty else { failed(); return }
            options["hashes"] = hashes
        }
        guard let path = Bundle.main.builtInPlugInsURL?.appendingPathComponent("DiagramEditor.bundle"),
              let factory = Bundle(url: path)?.principalClass as? NSObject.Type,
              factory.responds(to: selector),
              let view = factory.perform(selector, with: self, with: options)?.takeUnretainedValue() as? NSView
        else { failed(); return }
        webView = view
        view.frame = bounds
        view.autoresizingMask = [.width, .height]
        view.isHidden = true
        addSubview(view)
        armLoadTimeout()
    }

    private func armLoadTimeout() {
        timeout?.invalidate()
        timeout = Timer.scheduledTimer(withTimeInterval: 15, repeats: false) { [weak self] _ in self?.failed() }
    }

    /// A committed close never enters the hidden-tab keepalive path.
    func discardPage() { stop() }

    private func stop() {
        if buffer.plugin.isAI && webView != nil { AIWorkspace.shared.detach(self) }
        requests.resetFiles()
        requests.cancel()
        environment = nil
        lastInterface = nil
        if ready { send(["action": "dispose"]) }
        timeout?.invalidate()
        eviction?.invalidate()
        hiddenAt = nil
        ready = false
        presenting = false
        pendingFlush = nil
        webView?.perform(NSSelectorFromString("stopLoading"))
        webView?.removeFromSuperview()
        webView = nil
    }

    private func failed() {
        stop()
        host?.updatePreviewButton(for: self)
        message.stringValue = T("Cannot load this plug-in or document. You can reopen the file as text from its tab menu.",
              "无法加载插件或文档。可通过标签页右键菜单以文本形式重新打开。")
        retry.isHidden = false
    }

    func invoke(_ action: String) {
        if ready && !presenting { send(["action": "invokeAction", "actionName": action]) }
    }

    func togglePresentation() {
        guard canPresent, host?.activeWebEditor === self, let window else { return }
        window.makeFirstResponder(webView)
        send(["action": "togglePresentation"])
    }

    private func send(_ command: [String: Any]) {
        _ = webView?.perform(NSSelectorFromString("diagramCommand:"), with: command)
    }

    func didSave() {
        if ready { send(["action": "saved", "revision": revision]) }
    }

    private func requestFlush(reason: String = "save") {
        rejected = false
        let id = UUID().uuidString
        pendingFlush = id
        var command: [String: Any] = ["action": "flush", "id": id, "reason": reason]
        if buffer.plugin.isDrawIO {
            // Only a host-initiated checkpoint precedes an external reload.
            // Finish a live label there. Automatic SDK checkpoints use cached XML.
            if reason == "checkpoint" { command["reason"] = "save" }
            if !buffer.pending { command["cachedRevision"] = revision }
        }
        send(command)
    }

    // AppKit's close and termination decisions are synchronous. Only wait
    // at a persistence boundary, never during typing or periodic recovery.
    func flush(reason: String = "save") throws {
        guard ready else {
            if buffer.pending { throw PluginError.waiting }
            return
        }
        if window != nil || rejected || buffer.pending { requestFlush(reason: reason) }
        let deadline = Date().addingTimeInterval(3)
        while ready, pendingFlush != nil, Date() < deadline {
            RunLoop.main.run(mode: .default, before: deadline)
        }
        if rejected || buffer.pending { throw PluginError.waiting }
        guard pendingFlush == nil, ready || (releaseAfterFlush && window == nil) else {
            throw NSError(domain: "PluginEditor", code: 1, userInfo: [
                NSLocalizedDescriptionKey: T("The editor did not respond. Try saving again.", "编辑器未响应，请重试保存。")
            ])
        }
    }

    var wantsEnvironment: Bool { webView != nil && environment != nil && registered?.canOpen == true }
    func updateEnvironment(_ next: PluginEnvironment) {
        guard environment != next else { return }
        if environment?.project != next.project { requests.resetFiles() }
        requests.setFilesActive(window != nil && next.activeTab["id"] == document.pluginTabID)
        environment = next
        send(["action": "environment", "environment": next.json])
    }

    private var registered: InstalledPlugin? {
        let plugin = buffer.plugin
        return PluginLibrary.shared.plugins.first { $0.id == plugin.id && $0.manifest.version == plugin.manifest.version }
    }

    // A detached page catches up once on reattachment. During open the SDK
    // queues this command behind the initial snapshot.
    @objc private func syncInterface() {
        guard window != nil, let previous = lastInterface else { return }
        let next = currentInterface()
        guard previous != next, registered?.canOpen == true else { return }
        lastInterface = next
        var update: [String: Any] = ["action": "interface", "locale": next.locale]
        if previous.name != next.name || previous.theme != next.theme { update["theme"] = next.json }
        if previous.fonts != next.fonts { update["fonts"] = next.fonts }
        send(update)
    }

    @objc private func pluginChanged() {
        if buffer.plugin.isAI {
            if registered?.canOpen != true {
                stop()
                host?.aiPending = nil
                if window != nil { reload() }
                return
            }
            if webView == nil && window != nil { reload(); return }
        }
        guard webView != nil, environment != nil else { return }
        guard let current = registered, current.canOpen else {
            requests.resetFiles()
            send(["action": "fsReset"])
            requests.cancel()
            authorized = []
            return
        }
        let next = current.grants ?? []
        if authorized.contains("filesystem.read") && !current.filesAllowed {
            requests.resetFiles()
            send(["action": "fsReset"])
        }
        if authorized != next || cliApprovals != current.cliApprovals { requests.cancel() }
        cliApprovals = current.cliApprovals
        authorized = next
        syncInterface()
        if let host { updateEnvironment(host.pluginEnvironment()) }
        if current.effectiveValues != previousValues {
            previousValues = current.effectiveValues
            send(["action": "settings", "settings": previousValues.mapValues(\.object)])
        }
    }

    private func exportMap(_ request: [String: Any], reply: @escaping (Any?, String?) -> Void) {
        guard let window, window.attachedSheet == nil, !exportingMap,
              let format = request["format"] as? String, ["md", "svg", "png", "pdf", "copy"].contains(format),
              let content = request["content"] as? String, !content.isEmpty else {
            reply(nil, "INVALID_REQUEST"); return
        }
        guard content.utf8.count <= 32 * 1024 * 1024 else { reply(nil, "REQUEST_TOO_LARGE"); return }
        let png: Data?
        if format == "copy" || format == "png" {
            guard let bytes = Data(base64Encoded: content),
                  bytes.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) else { reply(nil, "INVALID_CONTENT"); return }
            if format == "copy" {
                guard let board = host?.pasteboard else { reply(nil, "PERMISSION_DENIED"); return }
                board.clearContents()
                if board.setData(bytes, forType: .png) { reply("true", nil) }
                else { reply(nil, "COPY_FAILED") }
                return
            }
            png = bytes
        } else { png = nil }
        exportingMap = true
        let finish: (String?, String?) -> Void = { [weak self] result, error in
            self?.exportingMap = false
            reply(result, error)
        }
        let save: (URL?) -> Void = { [weak self] url in
            guard let url else { finish("false", nil); return }
            guard let self, let host = self.host, host.activeWebEditor === self,
                  !host.tabs.contains(where: { $0.document.url?.standardizedFileURL == url.standardizedFileURL }) else {
                finish(nil, "DOCUMENT_CONFLICT"); return
            }
            let write: (Data?) -> Void = { data in
                guard let data, !data.isEmpty else { finish(nil, "INVALID_CONTENT"); return }
                DispatchQueue.global(qos: .userInitiated).async {
                    let ok = (try? data.write(to: url, options: .atomic)) != nil
                    DispatchQueue.main.async { finish(ok ? "true" : nil, ok ? nil : "WRITE_FAILED") }
                }
            }
            if format == "pdf" {
                let selector = NSSelectorFromString("renderMapPDF:reply:")
                guard let view = self.webView, view.responds(to: selector) else { write(nil); return }
                let block: @convention(block) (NSData?) -> Void = { write($0 as Data?) }
                _ = view.perform(selector, with: content, with: block)
            } else {
                write(png ?? Data(content.utf8))
            }
        }
        var name = document.url?.deletingPathExtension().lastPathComponent ?? L("untitled")
        if name.lowercased().hasSuffix(".mindmap") { name.removeLast(8) }
        name += "." + format
        #if DEBUG || LIGHTNINGTEXT_TESTS
        if let mapExportDestination { save(mapExportDestination(name)); return }
        #endif
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        panel.directoryURL = document.url?.deletingLastPathComponent()
        if let type = UTType(filenameExtension: format) { panel.allowedContentTypes = [type] }
        panel.beginSheetModal(for: window) { save($0 == .OK ? panel.url : nil) }
    }

    @objc(pluginView:request:reply:)
    func pluginView(_ view: NSView, request: [String: Any], reply: @escaping (Any?, String?) -> Void) {
        if request["op"] as? String == "ai" {
            guard view === webView, environment != nil, buffer.plugin.isAI,
                  let plugin = registered, plugin.isAI, plugin.canOpen, let host,
                  let action = request["action"] as? String, let options = request["options"] as? [String: Any],
                  window != nil || action == "remember" ||
                    (action == "scratchpad" && ["cache", "sync"].contains(options["op"] as? String ?? "")) ||
                    (action == "update" && Set(options.keys).subtracting(["_host"]) == ["id", "draft"])
            else { reply(nil, "PERMISSION_DENIED"); return }
            if action == "openWebLink" {
                openWebLink(options["url"], plugin: plugin, reply: reply)
            } else if action == "remember" {
                let server = options["_host"] as? String ?? "local"
                if let id = options["id"] as? String,
                   server != aiDraft?["_host"] as? String || id != aiDraft?["id"] as? String {
                    AIWorkspace.rememberChat(id, on: server)
                }
                aiDraft = options
                if server == "local" { host.aiLastSession = options["id"] as? String }
                reply("{}", nil)
            } else if action == "recall" {
                var state = aiDraft ?? ["resume": host.aiLastSession ?? ""]
                state["lastChats"] = AIWorkspace.lastChats
                state["taskNotifications"] = AINotifications.enabled
                state["onlyCurrentHost"] = UserDefaults.standard.bool(forKey: "aihub.onlyCurrentHost")
                state["usageCollapsed"] = UserDefaults.standard.bool(forKey: "aihub.usageCollapsed")
                state["paneWidths"] = UserDefaults.standard.dictionary(forKey: "aihub.paneWidths") ?? [:]
                AIWorkspace.respond(state, reply)
            } else if action == "adjustFont" {
                guard host.activeWebEditor === self else { reply(nil, "PERMISSION_DENIED"); return }
                switch options["step"] as? String {
                case "larger": host.increaseFontSize(nil)
                case "smaller": host.decreaseFontSize(nil)
                case "reset": host.resetFontSize(nil)
                default: reply(nil, "AI_INVALID_REQUEST"); return
                }
                reply("{}", nil)
            } else if action == "taskNotifications" {
                guard let enabled = options["enabled"] as? Bool else { reply(nil, "AI_INVALID_REQUEST"); return }
                AINotifications.shared.configure(enabled, reply: reply)
            } else if action == "taskScope" {
                guard let local = options["onlyCurrentHost"] as? Bool else { reply(nil, "AI_INVALID_REQUEST"); return }
                UserDefaults.standard.set(local, forKey: "aihub.onlyCurrentHost")
                reply("{}", nil)
            } else if action == "usageCollapsed" {
                guard let collapsed = options["collapsed"] as? Bool else { reply(nil, "AI_INVALID_REQUEST"); return }
                UserDefaults.standard.set(collapsed, forKey: "aihub.usageCollapsed")
                reply("{}", nil)
            } else if action == "paneWidth" {
                guard let pane = options["pane"] as? String, pane == "sidebar" || pane == "preview",
                      let width = options["width"] as? Int, (0...65535).contains(width)
                else { reply(nil, "AI_INVALID_REQUEST"); return }
                let defaults = UserDefaults.standard
                var sizes = defaults.dictionary(forKey: "aihub.paneWidths") as? [String: Int] ?? [:]
                sizes[pane] = width == 0 ? nil : width
                defaults.set(sizes, forKey: "aihub.paneWidths")
                reply("{}", nil)
            } else {
                AIWorkspace.shared.perform(action, options, host: host, editor: self, reply: reply)
            }
            return
        }
        guard view === webView, window != nil, environment != nil, let plugin = registered, plugin.canOpen
        else { reply(nil, "PERMISSION_DENIED"); return }
        let op = request["op"] as? String
        if op == "openWebLink" {
            openWebLink(request["url"], plugin: plugin, reply: reply)
            return
        }
        guard plugin.manifest.apiVersion == 2 else { reply(nil, "PERMISSION_DENIED"); return }
        if op == "aiHubCompose" {
            guard ready, plugin.aiComposeAllowed, let host, host.activeWebEditor === self,
                  window?.attachedSheet == nil else { reply(nil, "PERMISSION_DENIED"); return }
            guard let options = request["options"] as? [String: Any] else { reply(nil, "INVALID_REQUEST"); return }
            if let error = host.composePluginDraft(options) { reply(nil, error) }
            else { reply("true", nil) }
            return
        }
        if op == "mapExport" {
            guard plugin.isMindMap, ready,
                  let host, host.activeWebEditor === self else { reply(nil, "PERMISSION_DENIED"); return }
            exportMap(request, reply: reply)
            return
        }
        if op == "copyResult" || (op == "postman" && request["action"] as? String == "copy") {
            guard (op == "copyResult" ? plugin.isConverter : plugin.isPostman),
                  let host, host.activeWebEditor === self else { reply(nil, "PERMISSION_DENIED"); return }
            guard let text = request["text"] as? String, text.utf8.count <= 16 * 1024 * 1024 else {
                reply(nil, "REQUEST_TOO_LARGE"); return
            }
            host.pasteboard.clearContents()
            reply(host.pasteboard.setString(text, forType: .string) ? "true" : "false", nil)
            return
        }
        if op == "postman" {
            guard plugin.isPostman, let host,
                  request["action"] as? String == "load" || host.activeWebEditor === self else {
                reply(nil, "PERMISSION_DENIED"); return
            }
            switch request["action"] as? String {
            case "authorize":
                if !plugin.networkAllowed { _ = PluginOptionsPanel.edit(plugin) }
                reply(registered?.networkAllowed == true ? "true" : "false", nil)
            case "load", "save":
                PostmanStore.perform(request, in: PluginLibrary.shared.directory, reply: reply)
            default: reply(nil, "INVALID_REQUEST")
            }
            return
        }
        // Time spent in the native folder picker is outside the JS startup budget.
        let choosing = !ready && plugin.filesAllowed && request["op"] as? String == "fs" &&
            request["method"] as? String == "pickDirectory" && window?.attachedSheet == nil
        if choosing { timeout?.invalidate() }
        requests.handle(request, plugin: plugin, project: host?.projectRoot, window: window,
                        send: { [weak self] in self?.send($0) }) { [weak self, weak view] response, error in
            if choosing, let self, let view, view === self.webView, !self.ready { self.armLoadTimeout() }
            reply(response, error)
        }
    }

    private func openWebLink(_ value: Any?, plugin: InstalledPlugin, reply: @escaping PluginRequests.Reply) {
        guard let window, ready, host?.activeWebEditor === self, let raw = value as? String,
              let url = PluginWebLink.parse(raw) else { reply(nil, "PERMISSION_DENIED"); return }
        PluginWebLink.request(url, from: plugin, in: window, isCurrent: { [weak self, weak webView] in
            guard let self, let webView else { return false }
            return self.webView === webView && self.window != nil && self.host?.activeWebEditor === self &&
                self.registered?.canOpen == true
        }) { error in
            reply(error == nil ? #"{"opened":true}"# : nil, error)
        }
    }

    @objc func diagramView(_ view: NSView, event: [String: Any]) {
        guard view === webView, let name = event["event"] as? String else { return }
        switch name {
        case "init":
            let plugin = buffer.plugin
            guard environment == nil, let current = registered, let host else { return }
            let context = host.pluginEnvironment()
            environment = context
            requests.setFilesActive(window != nil && context.activeTab["id"] == document.pluginTabID)
            previousValues = current.effectiveValues
            authorized = current.canOpen ? current.grants ?? [] : []
            cliApprovals = current.cliApprovals
            let interface = currentInterface()
            lastInterface = interface
            var options: [String: Any] = ["action": "load", "settings": previousValues.mapValues(\.object), "environment": context.json,
                  "tabId": document.pluginTabID, "mode": buffer.isNew ? "new" : (buffer.isDirty ? "restore" : "open"),
                  "text": postmanSession ?? buffer.content, "ai": plugin.isAI, "postman": plugin.isPostman, "converter": plugin.isConverter,
                  "embeddedEditor": plugin.isDrawIO, "tool": plugin.manifest.isTool, "locale": interface.locale,
                  "dark": interface.dark, "theme": interface.json]
            options["fonts"] = interface.fonts
            if plugin.isSuperQ { options["progress"] = GameProgress.current }
            if plugin.isConverter { options["selectedMode"] = ConverterMode.selected.rawValue }
            if plugin.isMindMap { options["mindMap"] = true }
            send(options)
        case "islandProgress":
            guard ready, buffer.plugin.isSuperQ else { return }
            GameProgress.save(event["progress"])
        case "converterMode":
            guard ready, buffer.plugin.isConverter, let value = event["mode"] as? String,
                  let mode = ConverterMode(rawValue: value) else { return }
            ConverterMode.selected = mode
        case "ready":
            guard !ready, let text = event["text"] as? String else { return }
            if !buffer.plugin.acceptsSnapshot(text) { failed(); return }
            timeout?.invalidate()
            buffer.didLoad(text)
            ready = true
            message.stringValue = ""
            view.isHidden = false
            if window?.firstResponder === self { window?.makeFirstResponder(view) }
            if canPresent {
                host?.updatePreviewButton(for: self)
                // A newly loaded canvas starts in edit mode, even after eviction.
                if host?.tabs.first(where: { $0.webEditor === self })?.previewMode == .full {
                    send(["action": "togglePresentation"])
                }
            }
        case "presentation":
            guard canPresent, let visible = event["visible"] as? Bool else { return }
            presenting = visible
            host?.presentationChanged(self)
        case "changed":
            guard ready, !buffer.plugin.manifest.isTool, let next = event["revision"] as? Int, next > revision else { return }
            revision = next
            buffer.changed()
            host?.documentDidChangeText(document)
        case "checkpoint":
            guard ready, !buffer.plugin.manifest.isTool, buffer.pending,
                  event["revision"] as? Int == revision,
                  let text = event["text"] as? String, buffer.plugin.acceptsSnapshot(text) else { return }
            buffer.edited(text)
            rejected = false
            host?.documentDidChangeText(document)
            if releaseAfterFlush { releaseIfHidden() }
        case "rejected":
            if event["id"] as? String == pendingFlush {
                pendingFlush = nil
                rejected = true
            }
        case "flushed":
            if let id = pendingFlush, event["id"] as? String == id {
                pendingFlush = nil
                if buffer.plugin.isPostman, let text = event["text"] as? String, !text.isEmpty {
                    postmanSession = text
                } else if !buffer.plugin.manifest.isTool {
                    guard event["revision"] as? Int == revision else { rejected = true; return }
                    if event["unchanged"] as? Bool == true && buffer.plugin.isDrawIO {
                        guard !buffer.pending else { rejected = true; return }
                    } else {
                        guard let text = event["text"] as? String, buffer.plugin.acceptsSnapshot(text) else {
                            rejected = true
                            return
                        }
                        if buffer.pending || revision > 0 {
                            buffer.edited(text)
                            host?.documentDidChangeText(document)
                        }
                    }
                }
                if releaseAfterFlush { releaseIfHidden() }
            }
        case "save":
            // Only the two bundled editors may request a native save.
            guard ready, buffer.plugin.isDrawIO || buffer.plugin.isMindMap,
                  !presenting, pendingFlush == nil, window != nil,
                  host?.activeDocument === document else { return }
            // Saving synchronously waits for another message from this web
            // process. Let WebKit finish delivering the request before flushing.
            RunLoop.main.perform { [weak self, weak view] in
                guard let self, let view, self.webView === view, self.ready,
                      !self.presenting, self.pendingFlush == nil, self.window != nil,
                      self.host?.activeDocument === self.document else { return }
                self.host?.saveDocument(nil)
            }
        case "error":
            failed()
        default:
            break
        }
    }

    deinit {
        timeout?.invalidate()
        eviction?.invalidate()
    }
}
