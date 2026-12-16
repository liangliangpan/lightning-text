import AppKit

/// One lazily launched service per application. Web pages can be discarded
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
    var chooseForTest: ((String, NSSavePanel) -> URL?)?
    #endif
    private var service: Process?
    private var input: FileHandle?
    private var replies: [String: (Object?, String?) -> Void] = [:]
    private var running = Set<String>()
    private var waiting = Set<String>()

    private init() {
        NotificationCenter.default.addObserver(self, selector: #selector(pluginsChanged),
                                               name: .pluginsChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(stop),
                                               name: NSApplication.willTerminateNotification, object: nil)
    }

    @objc private func pluginsChanged() {
        if PluginLibrary.shared.enabled(PluginLibrary.aiID)?.isAI != true { stop() }
    }

    func detach(_ editor: WebEditorView) {
        pages.remove(editor)
        releaseIfUnused()
    }

    private func releaseIfUnused() {
        guard let service, pages.allObjects.isEmpty, running.isEmpty else { return }
        // Allow pending draft writes and a quick page reload to finish first.
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self, weak service] in
            guard let self, let service, self.service === service, self.pages.allObjects.isEmpty,
                  self.running.isEmpty, self.replies.isEmpty else { return }
            self.stop()
        }
    }

    @objc func stop() {
        guard let process = service else { return }
        let pipe = input
        service = nil
        input = nil
        // EOF flushes pending text, marks interrupted turns and stops children.
        writer.async { try? pipe?.close() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 4) {
            if process.isRunning { process.terminate() }
        }
        let pending = replies
        replies.removeAll()
        running.removeAll()
        waiting.removeAll()
        updateActivity()
        for reply in pending.values { reply(nil, "SERVICE_CLOSED") }
    }

    private func start() throws {
        guard service == nil else { return }
        let process = Process(), incoming = Pipe(), outgoing = Pipe()
        process.executableURL = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/LightningTextAI")
        process.arguments = [PluginLibrary.shared.directory.deletingLastPathComponent().appendingPathComponent("ai").path]
        process.standardInput = outgoing
        process.standardOutput = incoming
        process.standardError = FileHandle.nullDevice
        try process.run()
        service = process
        input = outgoing.fileHandleForWriting
        _ = fcntl(outgoing.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        let reader = incoming.fileHandleForReading
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let slots = DispatchSemaphore(value: 8)
            var buffer = Data()
            readLoop: while true {
                let data = autoreleasepool { reader.availableData }
                if data.isEmpty { break }
                buffer.append(data)
                while let end = buffer.firstIndex(of: 10) {
                    guard end - buffer.startIndex <= 8 << 20,
                          let result = try? JSONSerialization.jsonObject(with: buffer[..<end]) as? Object
                    else { break readLoop }
                    buffer.removeSubrange(...end)
                    slots.wait()
                    DispatchQueue.main.async { [weak self] in
                        defer { slots.signal() }
                        guard let self, self.service === process else { return }
                        self.receive(result)
                    }
                }
                if buffer.count > 8 << 20 { break }
            }
            try? reader.close()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.service === process else { return }
                let ids = self.running
                self.stop()
                for id in ids { self.broadcast(["type": "done", "id": id, "status": "interrupted"]) }
            }
        }
    }

    private func request(_ action: String, _ options: Object, completion: @escaping (Object?, String?) -> Void) {
        let key = UUID().uuidString
        guard replies.count < 128, let data = try? JSONSerialization.data(withJSONObject:
            ["action": action, "options": options, "request": key]), data.count <= 4 << 20 else {
            completion(nil, "REQUEST_TOO_LARGE")
            return
        }
        do { try start() } catch { completion(nil, "SERVICE_UNAVAILABLE"); return }
        guard let input, let process = service else { completion(nil, "SERVICE_CLOSED"); return }
        replies[key] = completion
        writer.async {
            do { try input.write(contentsOf: data + [10]) }
            catch {
                DispatchQueue.main.async { if self.service === process { self.stop() } }
            }
        }
    }

    private func receive(_ packet: Object) {
        if let key = packet["request"] as? String {
            replies.removeValue(forKey: key)?(packet["result"] as? Object, packet["error"] as? String)
        } else if let event = packet["event"] as? Object {
            if let id = event["id"] as? String {
                switch event["type"] as? String {
                case "permission": waiting.insert(id); updateActivity()
                case "done": running.remove(id); waiting.remove(id); updateActivity()
                default: break
                }
            }
            broadcast(event)
            if event["type"] as? String == "done" { releaseIfUnused() }
        }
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
        pages.add(editor)
        let result: (Object?, String?) -> Void = { value, error in
            if let value { Self.respond(value, reply) } else { reply(nil, error ?? "INVALID_RESPONSE") }
        }
        var fields = options
        fields.removeValue(forKey: "project")
        let text = options["text"] as? String ?? ""
        guard text.utf8.count <= 2 << 20 else { reply(nil, "REQUEST_TOO_LARGE"); return }
        switch action {
        case "state", "create", "history", "send", "cancel", "approve", "update", "delete", "group", "deleteGroup", "stats":
            if action == "state" { fields["project"] = host.projectRoot?.path }
            request(action, fields) { value, error in
                if value != nil, let id = options["id"] as? String {
                    if action == "send" { self.running.insert(id); self.updateActivity() }
                    if action == "approve" { self.waiting.remove(id); self.updateActivity() }
                }
                result(value, error)
            }
        case "pending":
            Self.respond(host.aiPending ?? [:], reply)
            host.aiPending = nil
        case "copy":
            host.pasteboard.clearContents()
            if host.pasteboard.setString(text, forType: .string) { reply("{}", nil) }
            else { reply(nil, "COPY_FAILED") }
        case "insert":
            let document = Document(string: "")
            document.insertPastedText(text)
            document.selectSyntax(named: "Markdown")
            reply("{}", nil)
            host.addTab(document: document)
        case "pickDirectory", "export":
            panel(action, text, host, editor, result)
        case "preview", "context", "diff":
            let source = options["source"] as? String
            if action == "context" && source == "pick" {
                panel("pick", text, host, editor, result)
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

    private func panel(_ action: String, _ text: String, _ host: MainWindowController, _ editor: WebEditorView,
                       _ result: @escaping (Object?, String?) -> Void) {
        guard let window = editor.window, window.attachedSheet == nil else { result(nil, "BUSY"); return }
        let panel: NSSavePanel
        if action == "export" {
            panel = NSSavePanel()
            panel.nameFieldStringValue = "Conversation.md"
        } else {
            let open = NSOpenPanel()
            open.canChooseDirectories = action == "pickDirectory"
            open.canChooseFiles = !open.canChooseDirectories
            open.allowsMultipleSelection = false
            panel = open
        }
        panel.directoryURL = host.projectRoot ?? host.aiSource?.url?.deletingLastPathComponent()
        let complete: (URL?) -> Void = { [weak editor] choice in
            guard let url = choice else { result([:], nil); return }
            guard let editor, editor.window != nil, PluginLibrary.shared.enabled(PluginLibrary.aiID)?.isAI == true
                else { result(nil, "CANCELLED"); return }
            switch action {
            case "pickDirectory": self.request("addDirectory", ["path": url.path], completion: result)
            case "pick": AIContext.read(path: url.path, in: nil, result: result)
            default:
                guard !host.tabs.contains(where: { $0.document.url?.standardizedFileURL == url.standardizedFileURL })
                else { result(nil, "DOCUMENT_CONFLICT"); return }
                DispatchQueue.global().async {
                    let ok = (try? Data(text.utf8).write(to: url, options: .atomic)) != nil
                    DispatchQueue.main.async { result(ok ? ["path": url.path] : nil, ok ? nil : "WRITE_FAILED") }
                }
            }
        }
        #if DEBUG || LIGHTNINGTEXT_TESTS
        if let chooseForTest { complete(chooseForTest(action, panel)); return }
        #endif
        panel.beginSheetModal(for: window) { complete($0 == .OK ? panel.url : nil) }
    }
}
