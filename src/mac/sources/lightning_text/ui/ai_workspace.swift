import AppKit

/// One client per application connects to the shared helper. Pages can be discarded
/// between turns. The helper owns SQLite and the lifetime of active requests.
final class AIWorkspace {
    typealias Object = [String: Any]
    typealias Reply = (Any?, String?) -> Void
    static let shared = AIWorkspace()
    static let activityChanged = Notification.Name("LightningTextAIActivity")
    private(set) static var activity: NSColor?
    private let pages = NSHashTable<WebEditorView>.weakObjects()
    private let writer = DispatchQueue(label: "LightningText.AI.input")
    #if DEBUG || LIGHTNINGTEXT_TESTS
    struct PanelTestConfiguration {
        let isSave: Bool
        let canChooseDirectories: Bool
        let canChooseFiles: Bool
        let allowsMultipleSelection: Bool
        let nameFieldStringValue: String
        let directoryURL: URL?
    }
    var pidForTest: pid_t { service?.pid ?? 0 }
    var chooseForTest: ((String, PanelTestConfiguration) -> URL?)?
    var revealForTest: ((URL) -> Void)?
    #endif
    var openInBrowser: (URL, @escaping (Bool) -> Void) -> Void = { url, completion in
        // Resolve the browser for HTTPS, regardless of the user's .html file association.
        let workspace = NSWorkspace.shared
        guard let scheme = URL(string: "https://example.com/"),
              let browser = workspace.urlForApplication(toOpen: scheme) else { completion(false); return }
        workspace.open([url], withApplicationAt: browser, configuration: .init()) { _, error in
            DispatchQueue.main.async { completion(error == nil) }
        }
    }
    private static let scratchpadDevice = ProcessInfo.processInfo.hostName
    private lazy var padFiles = AIPadFiles(directory: hubDirectory)
    private var service: AIConnection?
    private var disconnected = false
    private var replies: [String: (Object?, String?) -> Void] = [:]
    private var running = Set<String>()
    private var waiting = Set<String>()
    private var logins = Set<String>()
    private var releaseWork: DispatchWorkItem?

    // Store only opaque identifiers. Drafts and attachments stay in the editor.
    static var lastChats: [String: String] {
        UserDefaults.standard.dictionary(forKey: "aihub.lastChats") as? [String: String] ?? [:]
    }

    static func rememberChat(_ id: String?, on server: String) {
        guard !server.isEmpty, server.utf8.count <= 256, (id?.utf8.count ?? 0) <= 1024 else { return }
        var chats = lastChats
        guard chats[server] != id else { return }
        chats[server] = id
        UserDefaults.standard.set(chats, forKey: "aihub.lastChats")
    }

    private init() {
        NotificationCenter.default.addObserver(self, selector: #selector(pluginsChanged),
                                               name: .pluginsChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(stop),
                                               name: NSApplication.willTerminateNotification, object: nil)
    }

    // Check launch hints off-main. Only the helper can validate the saved grant.
    static func resumeIfRequested() {
        let directory = PluginLibrary.shared.directory.deletingLastPathComponent()
            .appendingPathComponent("aihub", isDirectory: true)
        DispatchQueue.global(qos: .utility).async {
            let requested = ["keep-alive.enabled", "paseo-server.enabled"].contains { name in
                let file = directory.appendingPathComponent(name)
                let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey])
                return values?.isRegularFile == true && values?.isSymbolicLink != true && values?.fileSize == 0
            }
            guard requested else { return }
            DispatchQueue.main.async {
                guard PluginLibrary.shared.enabled(PluginLibrary.aiID)?.isAI == true,
                      shared.service == nil else { return }
                shared.request("serviceSettings", [:]) { _, _ in }
            }
        }
    }

    @objc private func pluginsChanged() {
        if PluginLibrary.shared.enabled(PluginLibrary.aiID)?.isAI != true { stop() }
    }

    func detach(_ editor: WebEditorView) {
        pages.remove(editor)
        releaseIfUnused()
    }

    // A detached view may still have a send or draft in flight. Recheck after
    // its reply, and again when the last live turn or login finishes.
    private var unused: Bool {
        running.isEmpty && logins.isEmpty && replies.isEmpty && pages.allObjects.isEmpty
    }

    private func releaseIfUnused() {
        guard let service, unused, releaseWork == nil else { return }
        let work = DispatchWorkItem { [weak self, weak service] in
            guard let self, let service, self.service === service else { return }
            self.releaseWork = nil
            if self.unused { self.stop() }
        }
        releaseWork = work
        // Coalesce a synchronous WebKit reload without polling in the background.
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(250), execute: work)
    }

    @objc func stop() {
        guard let connection = service else { return }
        releaseWork?.cancel()
        releaseWork = nil
        logins.removeAll()
        service = nil
        // Disconnect this editor only. The helper tracks other clients and tasks.
        writer.async { connection.disconnect() }
        let pending = replies
        replies.removeAll()
        running.removeAll()
        waiting.removeAll()
        updateActivity()
        for reply in pending.values { reply(nil, "SERVICE_CLOSED") }
    }

    private var hubDirectory: URL {
        PluginLibrary.shared.directory.deletingLastPathComponent().appendingPathComponent("aihub", isDirectory: true)
    }

    private func read(_ connection: AIConnection, _ stream: FileHandle) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let slots = DispatchSemaphore(value: 8)
            HubSocket.read(stream, limit: 8 << 20) { data in
                guard let result = try? JSONSerialization.jsonObject(with: data) as? Object else { return }
                slots.wait()
                DispatchQueue.main.async { [weak self] in
                    defer { slots.signal() }
                    if let self, self.service === connection { self.receive(result) }
                }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.service === connection else { return }
                self.serviceLost(connection)
            }
        }
    }

    private func serviceLost(_ connection: AIConnection) {
        guard service === connection else { return }
        disconnected = true
        let ids = running
        stop()
        for id in ids { broadcast(["type": "done", "id": id, "status": "interrupted"]) }
        broadcast(["type": "serviceClosed"])
    }

    private func request(_ action: String, _ options: Object, completion: @escaping (Object?, String?) -> Void) {
        // A pending refresh can arrive after EOF. Only page initialization
        // (hostList) or an explicit reconnect should create a new connection.
        if disconnected {
            guard action == "hostList" || action == "hostReconnect" else {
                completion(nil, "SERVICE_CLOSED")
                return
            }
            disconnected = false
        }
        let key = UUID().uuidString
        guard replies.count < 128, let data = try? JSONSerialization.data(withJSONObject:
            ["action": action, "options": options, "request": key], options: .withoutEscapingSlashes), data.count <= 4 << 20 else {
            completion(nil, "REQUEST_TOO_LARGE")
            return
        }
        let connection = service ?? AIConnection(directory: hubDirectory)
        service = connection
        replies[key] = completion
        writer.async {
            do {
                let stream: FileHandle
                if let connected = connection.stream { stream = connected }
                else {
                    stream = try connection.connect()
                    self.read(connection, stream)
                }
                try stream.write(contentsOf: data + [10])
            } catch {
                DispatchQueue.main.async { self.serviceLost(connection) }
            }
        }
    }

    private func receive(_ packet: Object) {
        if let key = packet["request"] as? String {
            replies.removeValue(forKey: key)?(packet["result"] as? Object, packet["error"] as? String)
            if replies.isEmpty { releaseIfUnused() }
        } else if let event = packet["event"] as? Object {
            if event["_host"] == nil, let id = event["id"] as? String {
                switch event["type"] as? String {
                case "task": running.insert(id); updateActivity()
                case "permission": waiting.insert(id); updateActivity()
                case "resolved": waiting.remove(id); updateActivity()
                case "done": running.remove(id); waiting.remove(id); updateActivity()
                default: break
                }
            }
            let type = event["type"] as? String
            let loginFinished = type.map { logins.remove($0) != nil } ?? false
            if let kind = AINotifications.kind(event), AINotifications.enabled,
               let id = event["id"] as? String {
                let source = event["_host"] as? String ?? "local"
                if !pages.allObjects.contains(where: { $0.isViewingAI(source, id) }) {
                    AINotifications.shared.deliver(kind, host: source, id: id)
                }
            }
            if type == "taskAlert" { return }
            broadcast(event)
            if type == "done" || loginFinished { releaseIfUnused() }
        }
    }

    func openNotice(_ source: String, _ id: String) {
        guard let editor = pages.allObjects.first(where: { $0.window?.isKeyWindow == true }) ?? pages.allObjects.first else { return }
        editor.focusAI(source, id)
    }

    private func broadcast(_ event: Object) {
        for page in pages.allObjects { page.aiEvent(event) }
    }

    private func updateActivity() {
        let color: NSColor? = !waiting.isEmpty ? .systemOrange : !running.isEmpty ? .systemGreen : nil
        guard color != Self.activity else { return }
        Self.activity = color
        NotificationCenter.default.post(name: Self.activityChanged, object: self)
    }

    static func respond(_ object: Object, _ reply: Reply) {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else {
            reply(nil, "INVALID_RESPONSE"); return
        }
        reply(String(decoding: data, as: UTF8.self), nil)
    }

    func perform(_ action: String, _ options: Object, host: MainWindowController,
                 editor: WebEditorView, reply: @escaping Reply) {
        releaseWork?.cancel()
        releaseWork = nil
        pages.add(editor)
        let result: (Object?, String?) -> Void = { value, error in
            if let value { Self.respond(value, reply) } else { reply(nil, error ?? "INVALID_RESPONSE") }
        }
        var fields = options
        fields.removeValue(forKey: "project")
        let text = options["text"] as? String ?? ""
        guard text.utf8.count <= 2 << 20 else { reply(nil, "REQUEST_TOO_LARGE"); return }
        let remote = (fields["_host"] as? String ?? "local") != "local"
        // Drafts are delivered within this window, never over the remote
        // connection. Native editor excerpts remain local-only.
        if action == "padLocal" || action == "padPick" {
            guard !remote, host.activeWebEditor === editor else { reply(nil, "PERMISSION_DENIED"); return }
            if action == "padPick" { panel(action, "", "", host, editor, result) }
            else {
                padFiles.perform(options, result) { [weak host, weak editor] url in
                    guard let host, let editor, host.activeWebEditor === editor else { result(nil, "CANCELLED"); return }
                    self.panel("export", "", url.lastPathComponent, host, editor, result, source: url)
                }
            }
            return
        }
        if action == "scratchpad" {
            fields["name"] = Self.scratchpadDevice
            request(action, fields, completion: result)
            return
        }
        if action == "pending" {
            if remote && host.aiPending?["newChat"] as? Bool != true && host.aiPending?["appendScratchpad"] as? Bool != true { reply("{}", nil); return }
            let pending = host.aiPending
            host.aiPending = nil
            Self.respond(pending ?? [:], reply)
            return
        }
        if !remote && action == "addDirectory" { reply(nil, "PERMISSION_DENIED"); return }
        if remote {
            // Never resolve a remote workspace path against this Mac.
            switch action {
            case "movePin", "harnessSettings", "schedule", "state", "stats", "create", "history", "markRead", "send", "cancel", "approve", "answer",
                 "update", "delete", "addDirectory", "workspaceArchives", "restoreWorkspace", "agentList", "agentSave", "agentDelete",
                 "copy", "insert", "export", "openWebLink", "tokenUsage",
                 "fileList", "fileSearch", "fileRead", "fileWatch", "fileUnwatch", "fileSave": break
            default: reply(nil, "AI_HOST_UNSUPPORTED"); return
            }
        }
        switch action {
        case "externalSchedules", "movePin", "harnessSettings", "schedule", "hostList", "hostTasks", "hostAdd", "hostEdit", "hostRename", "hostReconnect", "hostDelete", "hostSwitch", "addDirectory",
             "agentList", "agentSave", "agentDelete", "agentLimits", "team", "agentRun", "taskList", "promoteTask",
             "workspaceArchives", "restoreWorkspace", "deleteWorkspace",
             "serviceSettings", "remoteStart", "remoteStatus", "remoteStop", "remoteForget",
             "state", "create", "fork", "history", "markRead", "send", "cancel", "approve", "answer", "update", "delete", "group", "deleteGroup", "stats", "tokenUsage", "qoderLogin", "antigravityLogin":
            if !remote, action == "state" { fields["project"] = host.projectRoot?.path }
            request(action, fields) { value, error in
                if value != nil, action == "hostDelete", let id = options["id"] as? String {
                    Self.rememberChat(nil, on: id)
                }
                if value != nil, action == "qoderLogin" || action == "antigravityLogin" { self.logins.insert(action) }
                if !remote, value != nil, let id = options["id"] as? String {
                    if action == "send" { self.running.insert(id); self.updateActivity() }
                    if action == "answer", value?["started"] as? Bool == true { self.running.insert(id); self.updateActivity() }
                }
                result(value, error)
            }
        case "fileList", "fileSearch", "fileRead", "fileWatch", "fileUnwatch", "memoryTree", "readMemory":
            request(action, fields, completion: result)
        case "openMemory":
            request("memoryFile", fields) { [weak host, weak editor] value, error in
                guard let key = value?["key"] as? String else { result(nil, error); return }
                guard let host, editor?.window != nil, PluginLibrary.shared.enabled(PluginLibrary.aiID)?.isAI == true
                else { result(nil, "CANCELLED"); return }
                result([:], nil)
                host.open(urls: [self.hubDirectory.appendingPathComponent(key)], allowPreview: false)
            }
        case "saveMemory":
            confirmMemory(text, options["kind"] as? String ?? "", host, editor, result)
        case "copy":
            host.pasteboard.clearContents()
            if host.pasteboard.setString(text, forType: .string) { reply("{}", nil) }
            else { reply(nil, "COPY_FAILED") }
        case "insert":
            let document = Document(string: "")
            document.insertPastedText(text)
            document.selectSyntax(named: "Markdown")
            let tab = EditorTab(document: document, host: host)
            if options["preview"] as? Bool == true { tab.previewMode = .full }
            reply("{}", nil)
            host.insertTab(tab, at: host.tabs.count, replacePlaceholder: false)
        case "revealFile":
            guard host.activeWebEditor === editor, let path = options["path"] as? String,
                  path.hasPrefix("/"), !path.hasPrefix("//"), path.utf8.count <= 8192,
                  !path.unicodeScalars.contains(where: { $0.value < 32 }) else {
                result(nil, "PERMISSION_DENIED"); return
            }
            // Finder takes a local file URL. Never interpret a link as a scheme or run a shell.
            DispatchQueue.global(qos: .userInitiated).async { [weak host, weak editor] in
                let target = URL(fileURLWithPath: path, isDirectory: false).standardizedFileURL
                let exists = FileManager.default.fileExists(atPath: target.path)
                DispatchQueue.main.async {
                    guard let host, let editor, host.activeWebEditor === editor, editor.window != nil
                    else { result(nil, "CANCELLED"); return }
                    guard exists else { result(nil, "READ_FAILED"); return }
                    #if DEBUG || LIGHTNINGTEXT_TESTS
                    if let reveal = self.revealForTest { reveal(target); result([:], nil); return }
                    #endif
                    NSWorkspace.shared.activateFileViewerSelecting([target])
                    result([:], nil)
                }
            }
        case "fileSave":
            guard host.activeWebEditor === editor, let path = options["path"] as? String else {
                result(nil, "PERMISSION_DENIED"); return
            }
            // Re-read through the selected Host. Never accept a destination path from a peer.
            request("fileRead", fields) { [weak editor] value, error in
                guard let file = value?["file"] as? Object,
                      let content = file["content"] as? String, let size = file["size"] as? Int,
                      (0...(4 << 20)).contains(size) else { result(nil, error ?? "AI_FILE_LIMIT"); return }
                if let expected = options["revision"] as? String, expected != file["revision"] as? String {
                    result(nil, "AI_FILE_CHANGED"); return
                }
                DispatchQueue.global(qos: .userInitiated).async {
                    let bytes: Data?
                    switch file["encoding"] as? String {
                    case "utf-8": bytes = Data(content.utf8)
                    case "base64": bytes = Data(base64Encoded: content)
                    default: bytes = nil
                    }
                    DispatchQueue.main.async {
                        guard let bytes, bytes.count == size else { result(nil, "AI_FILE_CHANGED"); return }
                        guard let editor, host.activeWebEditor === editor else { result(nil, "CANCELLED"); return }
                        self.panel("export", "", (path as NSString).lastPathComponent, host, editor, result, bytes: bytes)
                    }
                }
            }
        case "pickDirectory", "pickAttachments", "export":
            panel(action, text, options["filename"] as? String ?? "", host, editor, result)
        case "openWebLink":
            // This is a browser handoff only. Never read a URL as a local
            // document or allow the plug-in WebView to navigate to it.
            guard host.activeWebEditor === editor, let raw = options["url"] as? String,
                  raw.utf8.count <= 8192, !raw.contains("\\"),
                  raw.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil,
                  let url = URL(string: raw), let scheme = url.scheme?.lowercased(),
                  scheme == "https" || scheme == "http", url.host?.isEmpty == false,
                  url.user == nil, url.password == nil else { reply(nil, "PERMISSION_DENIED"); return }
            openInBrowser(url) { ok in
                if ok { result(["opened": true], nil) } else { result(nil, "OPEN_FAILED") }
            }
        case "preview", "openDocument", "context", "diff":
            let source = options["source"] as? String
            if action == "context" && source == "pick" {
                panel("pick", text, "", host, editor, result)
            } else if (action == "context" && source != "git") || (action == "diff" && options["path"] == nil) {
                host.aiContext(source: action == "diff" ? "diff" : source, suggestion: text, result: result)
            } else {
                request("directory", options) { [weak host, weak editor] value, error in
                    guard let path = value?["path"] as? String, let host, let editor, editor.window != nil else {
                        result(nil, error ?? "NO_DIRECTORY"); return
                    }
                    let base = URL(fileURLWithPath: path, isDirectory: true)
                    if action == "context" {
                        AIContext.git(base, result: result)
                    } else {
                        let path = options["path"] as? String ?? ""
                        if action == "openDocument" {
                            self.openDocument(path, base, options["preferPanel"] as? Bool == true, host, editor, result)
                            return
                        }
                        AIContext.read(path: path, in: base) { item, error in
                            if action == "diff", let item, let original = item["text"] as? String {
                                host.showAIComparison(original: DiffSnapshot(title: path, detail: "", text: original,
                                                                             mode: "Text"), suggestion: text)
                                result([:], nil)
                            } else { result(item, error) }
                        }
                    }
                }
            }
        default: reply(nil, "INVALID_REQUEST")
        }
    }

    private func openDocument(_ path: String, _ base: URL, _ preferPanel: Bool, _ host: MainWindowController,
                              _ editor: WebEditorView, _ result: @escaping (Object?, String?) -> Void) {
        guard !path.isEmpty, path.utf8.count <= 8192, !path.hasPrefix("//"), !path.contains("\\"),
              !path.unicodeScalars.contains(where: { $0.value < 32 }),
              URLComponents(string: path)?.scheme == nil else { result(nil, "PERMISSION_DENIED"); return }
        DispatchQueue.global(qos: .userInitiated).async { [weak host, weak editor] in
            let local = path.hasPrefix("~/") ? (path as NSString).expandingTildeInPath : path
            let url = URL(fileURLWithPath: local, isDirectory: false, relativeTo: base)
                .absoluteURL.resolvingSymlinksInPath()
            let regular = (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
            let root = base.resolvingSymlinksInPath().path
            let inside = url.path.hasPrefix(root == "/" ? root : root + "/")
            let image = regular && ["png", "jpg", "jpeg", "gif", "webp", "bmp", "avif", "ico", "heic", "heif", "tif", "tiff"]
                .contains(url.pathExtension.lowercased())
            let rendition = image ? AIContext.imagePreview(url) : nil
            DispatchQueue.main.async {
                guard let host, let editor, host.activeWebEditor === editor, editor.window != nil,
                      regular else { result(nil, "READ_FAILED"); return }
                let type = PreviewType(url: url)
                let opened: (Bool) -> Void = { ok in
                    if ok { result(["opened": true], nil) } else { result(nil, "OPEN_FAILED") }
                }
                if image {
                    if let rendition { result(rendition, nil) } else { result(nil, "READ_FAILED") }
                } else if type == .html {
                    self.openInBrowser(url, opened)
                } else if inside && (type != .markdown || preferPanel) {
                    AIContext.read(path: path, in: base, result: result)
                } else {
                    // Do not return external file contents to the web page or to the harness.
                    opened(host.openAIHubDocument(url, markdown: type == .markdown))
                }
            }
        }
    }

    private func confirmMemory(_ text: String, _ kind: String, _ host: MainWindowController, _ editor: WebEditorView,
                               _ result: @escaping (Object?, String?) -> Void) {
        guard let window = editor.window, window.attachedSheet == nil else { result(nil, "BUSY"); return }
        guard ["memory", "note", "forget"].contains(kind) else { result(nil, "INVALID_REQUEST"); return }
        guard !text.isEmpty, text.utf8.count <= (kind == "note" ? 16384 : 4096) else { result(nil, "AI_LIMIT"); return }
        let alert = NSAlert()
        alert.messageText = T("Add to AI Hub global memory?", "添加到 AI Hub 全局记忆？")
        alert.informativeText = T("Each message shares Agents.md with the selected agent, across all projects. Remove sensitive information before saving.",
                                  "每次发送消息都会将 Agents.md 共享给所选智能体，对所有项目生效。保存前请移除敏感信息。")
        if kind == "forget" {
            alert.messageText = T("Remove this line from Agents.md?", "从 Agents.md 移除这一行？")
            alert.informativeText = T("Removing the last reference moves the linked note to the Trash.",
                                      "移除最后一个引用后，对应的记忆文档会被移到废纸篓。")
        } else if kind == "note" {
            alert.messageText = T("Append to a shared Markdown note?", "追加到共享记忆文档？")
            alert.informativeText = T("The first line links the file in Agents.md. The rest is appended to the note. Remove sensitive information.",
                                      "首行链接会写入 Agents.md，其余内容追加到对应的文档。请移除敏感信息。")
        }
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 360, height: 122))
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let field = NSTextView(frame: NSRect(origin: .zero, size: scroll.contentSize))
        field.isRichText = false
        field.isEditable = kind != "forget"
        field.font = .systemFont(ofSize: 13)
        field.textContainerInset = NSSize(width: 6, height: 5)
        field.string = text
        scroll.documentView = field
        alert.accessoryView = scroll
        alert.addButton(withTitle: kind == "forget" ? T("Remove", "移除") : T("Save", "保存"))
        alert.addButton(withTitle: T("Cancel", "取消"))
        alert.beginSheetModal(for: window) { [weak editor, weak host] response in
            guard response == .alertFirstButtonReturn else { result([:], nil); return }
            guard let host, editor?.window != nil, PluginLibrary.shared.enabled(PluginLibrary.aiID)?.isAI == true
            else { result(nil, "CANCELLED"); return }
            let root = self.hubDirectory.resolvingSymlinksInPath().path + "/"
            guard !host.siblingEditors.contains(where: { controller in
                controller.tabs.contains { $0.document.isDirty && $0.document.url?.resolvingSymlinksInPath().path.hasPrefix(root) == true }
            }) else { result(nil, "MEMORY_CONFLICT"); return }
            self.request("memorySave", ["text": field.string, "kind": kind], completion: result)
        }
    }

    private func panel(_ action: String, _ text: String, _ suggestedName: String, _ host: MainWindowController,
                       _ editor: WebEditorView, _ result: @escaping (Object?, String?) -> Void, bytes: Data? = nil, source: URL? = nil) {
        guard let window = editor.window, window.attachedSheet == nil else { result(nil, "BUSY"); return }
        var exportName = ""
        if action == "export" {
            let name = suggestedName.trimmingCharacters(in: .whitespacesAndNewlines)
            let control = name.unicodeScalars.contains { $0.value < 32 || $0.value == 127 }
            let safe = !name.isEmpty && name.count <= 80 && !name.contains("/") && !name.contains("\\")
                && !name.contains(":") && !control
            exportName = safe && name != "." && name != ".." ? name : (bytes == nil ? "Conversation.md" : "Download")
        }
        // A draft may suggest a new local folder. Only the user's selection
        // in this panel can register it with the service.
        let directory = action == "pickDirectory" && text.hasPrefix("/") && !text.hasPrefix("//")
            ? URL(fileURLWithPath: text, isDirectory: true)
            : host.projectRoot ?? host.aiSource?.url?.deletingLastPathComponent()
        let complete: ([URL]) -> Void = { [weak editor] urls in
            guard let url = urls.first else { result([:], nil); return }
            guard let editor, editor.window != nil, PluginLibrary.shared.enabled(PluginLibrary.aiID)?.isAI == true
                else { result(nil, "CANCELLED"); return }
            switch action {
            case "pickDirectory": self.request("addDirectory", ["path": url.path], completion: result)
            case "padPick": self.padFiles.picked(urls, result)
            case "pickAttachments": AIContext.attachments(urls, result: result)
            case "pick": AIContext.read(path: url.path, in: nil, result: result)
            default:
                guard !host.tabs.contains(where: { $0.document.url?.standardizedFileURL == url.standardizedFileURL })
                else { result(nil, "DOCUMENT_CONFLICT"); return }
                DispatchQueue.global().async {
                    let ok: Bool
                    do {
                        let contents = try source.map { try Data(contentsOf: $0, options: .mappedIfSafe) }
                        try (contents ?? bytes ?? Data(text.utf8)).write(to: url, options: .atomic)
                        ok = true
                    } catch { ok = false }
                    DispatchQueue.main.async { result(ok ? ["path": url.path] : nil, ok ? nil : "WRITE_FAILED") }
                }
            }
        }
        #if DEBUG || LIGHTNINGTEXT_TESTS
        if let chooseForTest {
            let configuration = PanelTestConfiguration(
                isSave: action == "export",
                canChooseDirectories: action == "pickDirectory",
                canChooseFiles: action != "export" && action != "pickDirectory",
                allowsMultipleSelection: action == "pickAttachments" || action == "padPick",
                nameFieldStringValue: exportName,
                directoryURL: directory)
            complete([chooseForTest(action, configuration)].compactMap { $0 })
            return
        }
        #endif
        let panel: NSSavePanel
        if action == "export" {
            panel = NSSavePanel()
            panel.nameFieldStringValue = exportName
        } else {
            let open = NSOpenPanel()
            open.canChooseDirectories = action == "pickDirectory"
            open.canChooseFiles = !open.canChooseDirectories
            open.allowsMultipleSelection = action == "pickAttachments" || action == "padPick"
            panel = open
        }
        panel.directoryURL = directory
        panel.beginSheetModal(for: window) { response in
            guard response == .OK else { complete([]); return }
            complete((panel as? NSOpenPanel)?.urls ?? [panel.url].compactMap { $0 })
        }
    }
}
