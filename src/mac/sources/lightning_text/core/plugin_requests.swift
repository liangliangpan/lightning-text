import AppKit

struct PluginEnvironment: Equatable {
    let tabs: [[String: String]]
    let activeTab: [String: String]
    let project: [String: String]?
    var json: [String: Any] {
        ["tabs": tabs, "activeTab": activeTab, "project": (project as Any?) ?? NSNull()]
    }
}

/// Main-thread owner of all outstanding promises for one WebView generation.
/// The JS caller cannot supply a plug-in identity, executable path, cwd or grant.
final class PluginRequests {
    typealias Reply = (Any?, String?) -> Void
    private struct Pending {
        let token: UUID
        let cancel: () -> Void
        let reply: Reply
        let key: String
        let timeout: DispatchWorkItem
    }
    private static var counts: [String: Int] = [:]
    private var pending: [String: Pending] = [:]

    private var files: PluginFiles?
    private var fileGeneration = 0
    private var filesActive = false

    func setFilesActive(_ active: Bool) {
        guard filesActive != active else { return }
        filesActive = active
        files?.setActive(active)
    }

    func resetFiles() {
        fileGeneration += 1
        files?.invalidate()
        files = nil
        for id in pending.compactMap({ $0.value.key.hasSuffix(":fs") ? $0.key : nil }) {
            finish(id, error: "CANCELLED")
        }
    }

    private func fileRequest(_ id: String, _ request: [String: Any], plugin: InstalledPlugin,
                             project: URL?, window: NSWindow?, send: @escaping ([String: Any]) -> Void,
                             reply: @escaping Reply) {
        guard plugin.filesAllowed else { reply(nil, "PERMISSION_DENIED"); return }
        let key = plugin.id + ":fs"
        guard Self.counts[key, default: 0] < 4 else { reply(nil, "BUSY"); return }
        let pick = request["method"] as? String == "pickDirectory"
        if pick && (!filesActive || window == nil || window?.attachedSheet != nil) { reply(nil, "BUSY"); return }
        if files == nil {
            let generation = fileGeneration
            files = PluginFiles(project: project, active: filesActive) { [weak self] watch, events in
                DispatchQueue.main.async { [weak self] in
                    guard let self, fileGeneration == generation, filesActive else { return }
                    send(["action": "fsEvents", "watchID": watch, "events": events])
                }
            }
        }
        guard let files else { reply(nil, "CANCELLED"); return }
        let progress = Progress(totalUnitCount: 1)
        let panel = pick ? NSOpenPanel() : nil
        let token = track(id, key: key, reply: reply, timeoutSeconds: pick ? 300 : PluginLimits.timeout) { [weak panel] in
            progress.cancel()
            if panel?.sheetParent != nil { panel?.cancel(nil) }
        }
        let run: (URL?) -> Void = { [weak self, weak files] selection in
            files?.perform(request, selected: selection, cancellation: progress) { [weak self] result, error in
                self?.complete(id, token: token, response: result, error: error)
            }
        }
        if let panel, let window {
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.canCreateDirectories = false
            panel.allowsMultipleSelection = false
            panel.prompt = T("Allow Reading", "允许读取")
            panel.message = T("Allow \(plugin.title) (\(plugin.id)) to read and monitor this folder and its contents.",
                              "允许 \(plugin.title)（\(plugin.id)）读取并监听所选目录和其中的文件。")
            panel.beginSheetModal(for: window) { result in run(result == .OK ? panel.url : nil) }
        } else { run(nil) }
    }

    func handle(_ request: [String: Any], plugin: InstalledPlugin, project: URL?, window: NSWindow?,
                send: @escaping ([String: Any]) -> Void, reply: @escaping Reply) {
        guard let id = request["id"] as? String, (1...80).contains(id.utf8.count),
              let op = request["op"] as? String else { reply(nil, "INVALID_REQUEST"); return }
        if op == "cancel" {
            finish(id, error: "CANCELLED")
            reply(true, nil)
            return
        }
        guard pending[id] == nil else { reply(nil, "DUPLICATE_ID"); return }
        if op == "fs" {
            fileRequest(id, request, plugin: plugin, project: project, window: window, send: send, reply: reply)
            return
        }
        if op == "log" {
            PluginLibrary.shared.logs.record(request, from: plugin) { ok in reply(ok ? "true" : "false", nil) }
            return
        }
        let http = op == "http"
        let key = plugin.id + (http ? ":http" : ":cli")
        guard Self.counts[key, default: 0] < (http ? 4 : 2) else { reply(nil, "BUSY"); return }
        let payload: Data
        do {
            switch op {
            case "http" where plugin.networkAllowed:
                guard let spec = request["request"] as? [String: Any], JSONSerialization.isValidJSONObject(spec)
                else { reply(nil, "INVALID_REQUEST"); return }
                payload = try JSONSerialization.data(withJSONObject: spec)
            case "command":
                guard let name = request["command"] as? String,
                      let tool = plugin.manifest.tools.first(where: { $0.id == name }), plugin.allowed(tool) else {
                    reply(nil, "PERMISSION_DENIED"); return
                }
                guard let input = request["stdin"] as? String, input.utf8.count <= 1024 * 1024 else {
                    reply(nil, "INVALID_PARAMETER"); return
                }
                if tool.isHostCLI {
                    guard let binding = plugin.cliApprovals?[name] else { reply(nil, "PERMISSION_DENIED"); return }
                    let omitted = (request["parameters"] as? [String: Any])?.isEmpty == true
                    guard let args = omitted ? [] : request["parameters"] as? [String], args.count <= 1024,
                          args.allSatisfy({ !$0.contains("\0") }), args.reduce(0, { $0 + $1.utf8.count }) <= 128 * 1024 else {
                        reply(nil, "INVALID_PARAMETER"); return
                    }
                    let runner = PluginProcess()
                    let token = track(id, key: key, reply: reply, cancel: runner.cancel)
                    binding.launch(name: name, arguments: args, input: input, project: project, runner: runner) { [weak self] result in
                        let response = (try? JSONSerialization.data(withJSONObject: result)).flatMap { String(data: $0, encoding: .utf8) }
                        self?.complete(id, token: token, response: response)
                    }
                    return
                }
                guard let params = request["parameters"] as? [String: NSNumber],
                      params.values.allSatisfy({ CFGetTypeID($0) != CFBooleanGetTypeID() && Int(exactly: $0.doubleValue) != nil })
                else { reply(nil, "INVALID_PARAMETER"); return }
                let integers = params.mapValues(\.intValue)
                _ = try tool.resolve(integers)
                struct Invocation: Encodable {
                    let command: PluginCommand
                    let parameters: [String: Int]
                    let stdin: String
                    let project: Data?
                }
                guard !tool.workspace || project != nil else { reply(nil, "NO_PROJECT"); return }
                let bookmark = tool.workspace ? try project?.bookmarkData() : nil
                payload = try JSONEncoder().encode(Invocation(command: tool, parameters: integers, stdin: input, project: bookmark))
            default: reply(nil, "PERMISSION_DENIED"); return
            }
        } catch { reply(nil, "INVALID_PARAMETER"); return }
        guard payload.count <= PluginLimits.request + 65536 else { reply(nil, "REQUEST_TOO_LARGE"); return }

        let connection = NSXPCConnection(serviceName: "com.local.lightningtext.Plugin" + (http ? "HTTP" : "Commands"))
        connection.remoteObjectInterface = NSXPCInterface(with: PluginService.self)
        let token = track(id, key: key, reply: reply, cancel: connection.invalidate)
        connection.resume()
        let proxy = connection.remoteObjectProxyWithErrorHandler { [weak self] _ in
            self?.complete(id, token: token, response: nil, error: "SERVICE_UNAVAILABLE")
        }
        guard let service = proxy as? PluginService else { finish(id, error: "SERVICE_UNAVAILABLE"); return }
        service.perform(payload) { [weak self] data in
            self?.complete(id, token: token, response: String(data: data, encoding: .utf8))
        }
    }

    private func track(_ id: String, key: String, reply: @escaping Reply,
                       timeoutSeconds: TimeInterval = PluginLimits.timeout, cancel: @escaping () -> Void) -> UUID {
        let token = UUID()
        let timeout = DispatchWorkItem { [weak self] in
            guard self?.pending[id]?.token == token else { return }
            self?.finish(id, error: "TIMEOUT")
        }
        pending[id] = Pending(token: token, cancel: cancel, reply: reply, key: key, timeout: timeout)
        Self.counts[key, default: 0] += 1
        DispatchQueue.main.asyncAfter(deadline: .now() + timeoutSeconds, execute: timeout)
        return token
    }

    private func complete(_ id: String, token: UUID, response: Any?, error: String? = nil) {
        DispatchQueue.main.async { [weak self] in
            guard self?.pending[id]?.token == token else { return }
            self?.finish(id, response: response, error: response == nil ? error ?? "INVALID_RESPONSE" : nil)
        }
    }

    private func finish(_ id: String, response: Any? = nil, error: String? = nil) {
        guard let job = pending.removeValue(forKey: id) else { return }
        Self.counts[job.key, default: 1] -= 1
        if Self.counts[job.key] == 0 { Self.counts.removeValue(forKey: job.key) }
        job.timeout.cancel()
        // A successful watch remains owned by its page after the reply.
        if error != nil || !job.key.hasSuffix(":fs") { job.cancel() }
        job.reply(response, error)
    }
    func cancel() {
        for id in Array(pending.keys) { finish(id, error: "CANCELLED") }
    }
    deinit { files?.invalidate(); cancel() }
}
