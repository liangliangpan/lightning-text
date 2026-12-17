import Foundation
import Darwin

private typealias Fields = [String: Any]

private func failure(_ message: String) -> Error {
    NSError(domain: "LightningText.AI", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
}

private func string(_ value: Any?) -> String { value as? String ?? "" }

private func unrestricted(_ session: Fields) -> Bool {
    if let child = session["childAccess"] as? String { return child == "full-access" }
    return elevatedModes.contains(string(session["mode"]))
}

// Resolving an installation is passive. Only AI Hub explicitly requests a catalog refresh.
private enum Harness: String, CaseIterable {
    case codex, dsh, qoder, antigravity

    var name: String {
        switch self {
        case .codex: return "Codex"
        case .dsh: return "DeepSeek Harness"
        case .qoder: return "Qoder"
        case .antigravity: return "Antigravity"
        }
    }
    var arguments: [String] {
        switch self {
        case .codex: return ["app-server"]
        case .dsh, .antigravity: return ["acp"]
        case .qoder: return ["--acp"]
        }
    }
    private static let home = FileManager.default.homeDirectoryForCurrentUser.path
    static let paths: [String] = {
        let paths = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":")
        return paths.filter { $0.hasPrefix("/") }.map(String.init) + [
            home + "/.local/bin", home + "/.qoder/bin", home + "/.npm-global/bin", home + "/.bun/bin",
            "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"
        ]
    }()

    // Probe only known locations, and recheck them on refresh so installing or
    // removing a desktop app doesn't require restarting the shared helper.
    private static let agyBundles: [String] = {
        [home + "/Applications", "/Applications"].flatMap { root in
            ["Antigravity", "Antigravity IDE", "Gemini"].map { root + "/" + $0 + ".app/Contents" }
        }
    }()

    private static func regular(_ path: String) -> Bool {
        var info = stat()
        return stat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG &&
            FileManager.default.isReadableFile(atPath: path)
    }

    private static func executable(_ path: String) -> Bool {
        FileManager.default.isExecutableFile(atPath: path) && regular(path)
    }

    private static func agyExecutable(_ path: String) -> URL? {
        guard executable(path) else { return nil }
        // Early Homebrew casks linked agy to the editor's file opener.
        // A standalone CLI may also be named antigravity outside the IDE.
        let url = URL(fileURLWithPath: path)
        let target = url.resolvingSymlinksInPath().path
        if target.hasSuffix(".app/Contents/Resources/app/bin/antigravity") ||
           target.hasSuffix(".app/Contents/Resources/app/bin/antigravity-ide") { return nil }
        return url
    }

    var entry: (url: URL, args: [String], electron: Bool)? {
        if self == .antigravity {
            for directory in Self.paths + [Self.home + "/.gemini/bin"] {
                if let url = Self.agyExecutable(directory + "/agy") { return (url, arguments, false) }
            }
            for root in Self.agyBundles where FileManager.default.fileExists(atPath: root) {
                for path in ["/Resources/bin/agy", "/Helpers/agy", "/Resources/app/bin/agy",
                             "/Resources/app/extensions/antigravity/bin/agy", "/Resources/app/extensions/agy/bin/agy",
                             "/MacOS/agy", "/Resources/agy"] {
                    if let url = Self.agyExecutable(root + path) { return (url, arguments, false) }
                }
            }
            return nil
        }
        let names = self == .qoder ? ["qodercli", "qoder"] : [rawValue]
        var candidates = Self.paths.flatMap { path in names.map { path + "/" + $0 } }
        switch self {
        case .codex:
            candidates += ["/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex",
                           "/Applications/Codex.app/Contents/Resources/codex"]
        case .dsh:
            // Prefer the product across both install roots before trying the
            // next distribution. A GUI alone is not an ACP installation.
            let roots = [Self.home + "/Applications/", "/Applications/"]
            for name in ["DeepSeek Harness", "DSH Desktop"] {
                for root in roots {
                    let base = root + name + ".app/Contents/"
                    let resources = base + "Resources/"
                    let wrapper = resources + "runtime/cli/bin/dsh"
                    if Self.executable(wrapper) { return (URL(fileURLWithPath: wrapper), arguments, false) }
                    guard name == "DSH Desktop" else { continue }
                    let helper = base + "Frameworks/DSH Desktop Helper.app/Contents/MacOS/DSH Desktop Helper"
                    let binary = Self.executable(helper) ? helper : base + "MacOS/DSH Desktop"
                    guard Self.executable(binary) else { continue }
                    for folder in ["host", "app", "app.asar.unpacked", "app.asar"] {
                        let package = resources + folder
                        let script = package + "/node_modules/@deepseek-ai/dsh/lib/bin.js"
                        if folder == "app.asar" ? DSHArchive.hasCLI(package) : Self.regular(script) {
                            return (URL(fileURLWithPath: binary), [script] + arguments, true)
                        }
                    }
                }
            }
        case .qoder, .antigravity: break
        }
        for path in candidates where Self.executable(path) {
            return (URL(fileURLWithPath: path), arguments, false)
        }
        if self == .qoder {
            let root = "/Applications/Qoder.app/Contents/"
            let executable = root + "MacOS/Qoder"
            let script = root + "Resources/app.asar.unpacked/node_modules/@qoder-ai/qoder-agent-sdk/dist/_worker/qoder-worker-runtime.obf.mjs"
            if FileManager.default.isExecutableFile(atPath: executable), FileManager.default.isReadableFile(atPath: script) {
                return (URL(fileURLWithPath: executable), [script] + arguments, true)
            }
        }
        return nil
    }
}

final class AIProviders {
    fileprivate let emit: (String, [String: Any]) -> Void
    private var clients: [String: HarnessClient] = [:]
    private var login: Process?
    private var googleLogin: HarnessClient?
    var signingIn: Bool { login != nil || googleLogin != nil }
    private enum Lookup: Hashable {
        case models(Harness), qoderStatus, agyUsage
        var harness: Harness {
            switch self {
            case .models(let harness): return harness
            case .qoderStatus: return .qoder
            case .agyUsage: return .antigravity
            }
        }
    }
    private var refreshed = [Lookup: TimeInterval]()
    private var pending = [Lookup]()
    private var probes = [Harness: HarnessClient]()
    private var pendingQoderModel = ""
    private var queries = [Harness: Process]()
    fileprivate lazy var desktop = DSHModels.load()
    fileprivate var details: [Harness: [String: Any]] = [.codex: ["modes": ["read-only", "workspace-write"]]]

    fileprivate let home: String
    fileprivate let delegate: (String, Object, @escaping (Object) -> Void) -> Void

    init(home: String, delegate: @escaping (String, Object, @escaping (Object) -> Void) -> Void,
         emit: @escaping (String, [String: Any]) -> Void) {
        self.home = home
        self.delegate = delegate
        self.emit = emit
    }

    func parent(for grant: String) -> String? {
        guard !grant.isEmpty else { return nil }
        return clients.first { $0.value.busy && $0.value.grant == grant }?.key
    }

    // The input capability is scoped to a single DSH client. It cannot
    // authorize delegation or read any part of a session.
    func ask(_ token: String, _ options: Object, reply: @escaping (Object) -> Void) -> (() -> Void)? {
        guard !token.isEmpty, let client = clients.values.first(where: { $0.inputGrant == token }) else {
            reply(["error":WorkspaceError.forbidden.rawValue])
            return nil
        }
        return client.ask(options, reply)
    }

    // Only an opened Hub or a manual refresh starts work. Repeated page loads
    // share a single in-flight request and normal state reads never start CLIs.
    func refresh(automatic: Bool = false) {
        for harness in Harness.allCases where harness.entry != nil {
            enqueue(harness, interval: automatic ? 60 : 2)
        }
    }

    // Qoder only describes reasoning for the selected model. Reuse the
    // bounded discovery queue, never change the user's live thread to probe.
    func discoverQoderEfforts(_ model: String) -> Bool {
        guard !model.isEmpty, !model.hasPrefix("-"), login == nil,
              probes[.qoder] == nil, !pending.contains(.models(.qoder)),
              (details[.qoder]?["modelEfforts"] as? [String: [String]])?[model] == nil else { return false }
        pendingQoderModel = model
        schedule(.models(.qoder), 0)
        emit("", ["type":"state"])
        return true
    }

    private func enqueue(_ harness: Harness, interval: TimeInterval) {
        if harness == .qoder && login != nil || harness == .antigravity && googleLogin != nil { return }
        if harness == .dsh && probes[harness] == nil { desktop = DSHModels.load() }
        if !clients.values.contains(where: { $0.harness == harness && $0.busy }) {
            schedule(.models(harness), interval)
        }
        if harness == .antigravity { schedule(.agyUsage, interval) }
        if harness == .qoder { schedule(.qoderStatus, interval) }
    }

    private func schedule(_ job: Lookup, _ interval: TimeInterval) {
        let h = job.harness
        guard !pending.contains(job),
              job == .models(h) ? probes[h] == nil : queries[h] == nil,
              ProcessInfo.processInfo.systemUptime - (refreshed[job] ?? -.infinity) >= interval else { return }
        // Start catalogs before slower account queries on a cold Hub.
        if case .models = job, let firstQuery = pending.firstIndex(where: { $0 != .models($0.harness) }) {
            pending.insert(job, at: firstQuery)
        } else { pending.append(job) }
        DispatchQueue.main.async { [weak self] in self?.pump() }
    }

    private func pump() {
        while probes.count + queries.count < 2 && !pending.isEmpty {
            let job = pending.removeFirst()
            let h = job.harness
            refreshed[job] = ProcessInfo.processInfo.systemUptime
            do {
                switch job {
                case .models:
                    let model = h == .qoder ? pendingQoderModel : ""
                    if h == .qoder { pendingQoderModel = "" }
                    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lt-catalog-" + UUID().uuidString)
                    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                    do {
                        let probe = try HarnessClient(owner: self, id: "", harness: h, cwd: dir.path, native: "", launchModel: model)
                        probes[h] = probe
                        probe.discover()
                    } catch {
                        try? FileManager.default.removeItem(at: dir)
                        throw error
                    }
                case .qoderStatus, .agyUsage: try query(h)
                }
            } catch { emit("", ["type": "state"]) }
        }
    }

    fileprivate func discovered(_ client: HarnessClient) {
        guard probes[client.harness] === client else { return }
        probes[client.harness] = nil
        client.close()
        emit("", ["type": "state"])
        pump()
    }

    private func preempt(_ harness: Harness) {
        if harness == .qoder { pendingQoderModel = "" }
        pending.removeAll { $0.harness == harness }
        probes.removeValue(forKey: harness)?.close()
        if let child = queries.removeValue(forKey: harness) { Transport.stop(child, graceful: false) }
        pump()
    }

    // Account queries return a single JSON object (possibly pretty printed).
    // Keep stdout local. Only a sign-in flag or quota windows cross the bridge.
    private func query(_ harness: Harness) throws {
        guard let launch = harness.entry else { throw WorkspaceError.unavailable }
        let child = Process(), output = Pipe()
        child.executableURL = launch.url
        child.arguments = Array(launch.args.dropLast()) + (harness == .qoder ? ["status", "-o", "json"] : ["usage", "--json"])
        child.currentDirectoryURL = URL(fileURLWithPath: "/")
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = Harness.paths.joined(separator: ":")
        env["AIHUB_GRANT"] = nil
        env["AIHUB_HOME"] = nil
        if launch.electron { env["ELECTRON_RUN_AS_NODE"] = "1" }
        child.environment = env
        child.standardInput = FileHandle.nullDevice
        child.standardOutput = output
        child.standardError = FileHandle.nullDevice
        try child.run()
        queries[harness] = child
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let pipe = output.fileHandleForReading
            let data = try? pipe.read(upToCount: 256 * 1024)
            try? pipe.close()
            let result = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? Fields }
            DispatchQueue.main.async { [weak self] in
                self?.queried(harness, child, result)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self, weak child] in
            if let child { self?.queried(harness, child, nil) }
        }
    }

    private func queried(_ harness: Harness, _ child: Process, _ result: Fields?) {
        guard queries[harness] === child else { return }
        queries[harness] = nil
        Transport.stop(child, graceful: true)
        if harness == .qoder, let signed = result?["logged_in"] as? Bool {
            details[harness, default: [:]]["signedIn"] = signed
        } else if harness == .antigravity {
            // A successful usage query also confirms a connected account.
            // A late response must not override an explicit ACP auth error.
            if details[harness]?["signedIn"] as? Bool != false {
                let quotas = result.flatMap(Self.agyQuotas)
                if quotas != nil { details[harness, default: [:]]["signedIn"] = true }
                details[harness, default: [:]]["quotas"] = quotas ?? []
            }
        }
        emit("", ["type": "state"])
        pump()
    }

    private static func agyQuotas(_ result: Fields) -> [Fields]? {
        guard result["status"] as? String == "SUCCESS", let command = result["command"] as? Fields,
              command["name"] as? String == "usage", let data = command["data"] as? Fields,
              let groups = data["groups"] as? [Fields] else { return nil }
        let iso = ISO8601DateFormatter(), fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var quotas = [Fields]()
        for group in groups {
            for bucket in group["buckets"] as? [Fields] ?? [] {
                guard bucket["disabled"] as? Bool != true, let fraction = bucket["remaining_fraction"] as? NSNumber,
                      CFGetTypeID(fraction) != CFBooleanGetTypeID(), (0...1).contains(fraction.doubleValue) else { continue }
                let id = string(bucket["id"])
                let window = string(bucket["window"])
                let name = string(group["name"])
                let label = window.isEmpty || name.isEmpty ? id : name + " · " + window
                guard !label.isEmpty else { continue }
                var entry: Fields = ["label": String(label.prefix(96)), "remaining": fraction.doubleValue * 100]
                if let raw = bucket["reset_time"] as? String, !raw.isEmpty {
                    guard let date = iso.date(from: raw) ?? fractional.date(from: raw) else { continue }
                    if date.timeIntervalSince1970 > 0 { entry["reset"] = Int(date.timeIntervalSince1970) }
                }
                quotas.append(entry)
            }
        }
        return quotas
    }

    fileprivate func refreshUsage() { schedule(.agyUsage, 0) }

    // Let the same Qoder CLI that owns ACP open its browser flow. Authorization
    // URLs, device codes and tokens never cross the plug-in bridge.
    func signIn() throws {
        guard login == nil, !clients.values.contains(where: { $0.harness == .qoder && $0.busy })
        else { throw WorkspaceError.busy }
        guard let launch = Harness.qoder.entry else { throw WorkspaceError.unavailable }
        preempt(.qoder)
        let child = Process()
        child.executableURL = launch.url
        child.arguments = Array(launch.args.dropLast()) + ["login"]
        child.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = Harness.paths.joined(separator: ":")
        if launch.electron { environment["ELECTRON_RUN_AS_NODE"] = "1" }
        child.environment = environment
        child.standardInput = FileHandle.nullDevice
        child.standardOutput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice
        child.terminationHandler = { [weak self] process in
            DispatchQueue.main.async {
                guard let self, self.login === process else { return }
                self.login = nil
                if process.terminationStatus == 0 {
                    self.details[.qoder, default: [:]]["signedIn"] = true
                    self.enqueue(.qoder, interval: 0)
                }
                self.emit("", ["type": "qoderLogin", "success": process.terminationStatus == 0])
            }
        }
        do { try child.run() } catch { throw WorkspaceError.unavailable }
        login = child
        emit("", ["type": "state"])
        DispatchQueue.main.asyncAfter(deadline: .now() + 180) { [weak self, weak child] in
            guard let self, let child, self.login === child else { return }
            Transport.stop(child, graceful: false)
        }
    }

    // Use ACP authentication only after a deliberate click. No chat, user
    // prompt, project context or memory is sent to the sign-in subprocess.
    func signInAntigravity() throws {
        guard googleLogin == nil, !clients.values.contains(where: { $0.harness == .antigravity && $0.busy })
        else { throw WorkspaceError.busy }
        guard Harness.antigravity.entry != nil else { throw WorkspaceError.unavailable }
        preempt(.antigravity)
        let client = try HarnessClient(owner: self, id: "", harness: .antigravity, cwd: "/", native: "")
        googleLogin = client
        client.authenticate()
        emit("", ["type": "state"])
        DispatchQueue.main.asyncAfter(deadline: .now() + 180) { [weak self, weak client] in
            if let client { self?.endSignIn(client, success: false) }
        }
    }

    fileprivate func endSignIn(_ client: HarnessClient, success: Bool) {
        guard googleLogin === client else { return }
        googleLogin = nil
        client.close()
        if success {
            details[.antigravity, default: [:]]["signedIn"] = true
            enqueue(.antigravity, interval: 0)
        }
        emit("", ["type": "antigravityLogin", "success": success])
    }

    func includeDesktop(in info: inout Object) {
        guard let desktop else { return }
        let live = info["models"] as? [String] ?? []
        let known = Set(live)
        info["models"] = live + desktop.models.filter { !known.contains($0) }
        let labels = info["modelLabels"] as? [String: String] ?? [:]
        info["modelLabels"] = labels.merging(desktop.labels) { _, custom in custom }
        info["modelEfforts"] = desktop.efforts
        info["preferredModel"] = desktop.preferred
        info["preferredEffort"] = desktop.reasoning
    }

    func list() -> [[String: Any]] {
        Harness.allCases.map { harness in
            var info = details[harness] ?? [:]
            if let quotas = info["quotas"] as? [Fields] {
                let now = Date().timeIntervalSince1970
                info["quotas"] = quotas.filter { ($0["reset"] as? Int ?? Int.max) > Int(now) }
            }
            info["id"] = harness.rawValue
            info["name"] = harness.name
            if harness == .codex { info["images"] = true }
            let available = harness.entry != nil
            info["available"] = available
            let discovering = probes[harness] != nil || pending.contains(.models(harness))
            info["discovering"] = discovering
            if harness == .qoder {
                info["signingIn"] = login != nil
                info["checkingLogin"] = queries[harness] != nil || pending.contains(.qoderStatus)
            }
            if harness == .antigravity {
                info["signingIn"] = googleLogin != nil
                info["checkingLogin"] = discovering || queries[harness] != nil || pending.contains(.agyUsage)
            }
            if !available { info["reason"] = harness.rawValue + " CLI not found" }
            var bytes: UInt64 = 0
            var cpu = 0.0
            if let sample = probes[harness]?.transport.sample() {
                bytes += sample.memory
                cpu += sample.cpu
            }
            for client in clients.values where client.harness == harness {
                if let sample = client.transport.sample() {
                    bytes += sample.memory
                    cpu += sample.cpu
                }
            }
            info["memory"] = bytes
            info["cpu"] = cpu
            return info
        }
    }

    func send(session: [String: Any], prompt: HubPrompt) throws {
        let id = string(session["id"])
        let cwd = string(session["cwd"])
        guard !id.isEmpty, cwd.hasPrefix("/"), let harness = Harness(rawValue: string(session["provider"])) else {
            throw failure("Invalid session")
        }
        if harness == .qoder && login != nil || harness == .antigravity && googleLogin != nil {
            throw WorkspaceError.busy
        }
        guard harness.entry != nil || clients[id] != nil else { throw WorkspaceError.unavailable }
        preempt(harness)
        let collaborating = string(session["collaboration"])
        var launchModel = ""
        if harness == .qoder, details[.qoder]?["qoderModelFlag"] as? Bool == true || harness.entry?.electron == true {
            let selected = string(session["model"])
            launchModel = selected.isEmpty ? string(details[.qoder]?["preferredModel"]) : selected
            guard !launchModel.hasPrefix("-") else { throw WorkspaceError.invalid }
        }
        let launchFull = (harness == .dsh || harness == .antigravity) && unrestricted(session)
        if let live = clients[id], live.launchFull != launchFull {
            guard !live.busy, session["resumable"] as? Bool == true else {
                throw failure("Changing permissions requires a resumable session. Start a new chat.")
            }
            close(id)
        }
        if let live = clients[id], !live.busy,
           live.launchModel != launchModel || live.collaborating != collaborating || (harness == .codex && live.guide != prompt.guidance),
           session["resumable"] as? Bool == true {
            close(id)
        }
        if let live = clients[id] {
            guard live.harness == harness, live.cwd == cwd, !live.busy else { throw failure("Session is busy or changed") }
            live.begin(session, prompt)
            return
        }
        let native = string(session["nativeId"])
        if !native.isEmpty, session["resumable"] as? Bool == false {
            throw failure("\(harness.name) cannot resume this session. Start a new chat.")
        }
        let client = try HarnessClient(owner: self, id: id, harness: harness, cwd: cwd, native: native,
                                       policy: harness == .qoder ? prompt.instructions : nil,
                                       access: session["childAccess"] as? String, collaborating: collaborating, launchFull: launchFull, launchModel: launchModel)
        clients[id] = client
        client.begin(session, prompt)
    }

    func prepareSteer(_ id: String, _ input: HubPrompt) throws -> () -> Void {
        guard let client = clients[id] else { throw WorkspaceError.busy }
        return try client.prepareSteer(input)
    }

    func cancel(_ id: String) { clients[id]?.cancel() }

    func approve(_ id: String, requestId: String, optionId: String) throws {
        guard let client = clients[id] else { throw failure("Session closed") }
        try client.approve(requestId, optionId)
    }

    func answer(_ id: String, request: String, input: Object) throws {
        guard let client = clients[id] else { throw WorkspaceError.expired }
        try client.answer(request, input)
    }

    func close(_ id: String) { clients.removeValue(forKey: id)?.close() }
    func shutdown() {
        pending.removeAll()
        for harness in Harness.allCases { preempt(harness) }
        for id in Array(clients.keys) { close(id) }
        if let login { Transport.stop(login, graceful: false); self.login = nil }
        googleLogin?.close()
        googleLogin = nil
        Transport.finishShutdown()
    }
}

// One process per live native session. Parse off the main loop and bound the
// queued batches so large tool output cannot block cancellation or flood RAM.
private final class Transport {
    private let process = Process()
    private let input = Pipe()
    private let writer = DispatchQueue(label: "ai.stdin")
    private var lastSample: (time: TimeInterval, ticks: UInt64)?
    var receive: (([Fields]) -> Void)?
    var failed: ((String) -> Void)?

    private var overlay: URL?
    func removeOverlay() {
        if let overlay { try? FileManager.default.removeItem(at: overlay); self.overlay = nil }
    }

    deinit { removeOverlay() }

    init(_ harness: Harness, _ cwd: String, desktop: DSHModels?, policy: String?, home: String, grant: String?, inputGrant: String?, readOnly: Bool, launchFull: Bool, launchModel: String, codexResume: String) throws {
        guard let launch = harness.entry else { throw failure(harness.rawValue + " CLI not found") }
        let output = Pipe()
        process.executableURL = launch.url
        var arguments = launch.args
        // The session-only flag also works when the account catalog is
        // empty. Qoder's interactive model setter can persist a global choice.
        if harness == .qoder && !launchModel.isEmpty { arguments += ["--model", launchModel] }
        if harness == .antigravity && launchFull { arguments.append("--dangerously-skip-permissions") }
        // The bundled Qoder worker supports this flag alongside --acp. Never
        // include private memory contents in process arguments.
        if harness == .qoder, launch.electron, let policy { arguments += ["--append-system-prompt", policy] }
        if let desktop {
            let file = try desktop.writeOverlay()
            overlay = file
            arguments += ["--patch", file.path]
        }
        let helpers = Bundle.main.executableURL?.deletingLastPathComponent().path ?? ""
        if !codexResume.isEmpty {
            // Pass names only. No bearer token in process arguments, prompts or settings files.
            guard helpers.hasPrefix("/") else { throw WorkspaceError.unavailable }
            let command = try jsonText([helpers+"/aihub"]).dropFirst().dropLast()
            arguments += ["-c", "mcp_servers.lightningtext_aihub={command=\(command),args=[\"--codex-tools\",\"\(codexResume)\"],env_vars=[\"AIHUB_HOME\",\"AIHUB_GRANT\"],tool_timeout_sec=7205}"]
        }
        if readOnly {
            // A project-level write guard for the CLI and its descendants. Keep
            // the harness's own state and sign-in locations outside the project usable.
            process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
            // Foundation may shorten /private/var to /var. Seatbelt matches
            // the physical path, including the system's symlink expansion.
            guard let physical = realpath(cwd, nil) else { throw WorkspaceError.directory }
            defer { free(physical) }
            arguments = ["-D", "WORK="+String(cString:physical), "-p",
                         #"(version 1)(allow default)(deny file-write* (subpath (param "WORK")))"#,
                         launch.url.path] + arguments
        }
        process.arguments = arguments
        process.currentDirectoryURL = URL(fileURLWithPath: cwd, isDirectory: true)
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = Harness.paths.joined(separator: ":")
        if launch.electron { environment["ELECTRON_RUN_AS_NODE"] = "1" }
        if harness == .dsh {
            environment["DSH_PERMISSION_MODE"] = launchFull ? "danger-full-access" : nil
        }
        environment["AIHUB_GRANT"] = grant
        environment["AIHUB_INPUT"] = inputGrant
        environment["AIHUB_HOME"] = grant == nil && inputGrant == nil ? nil : home
        if grant != nil || inputGrant != nil {
            if helpers.hasPrefix("/") { environment["PATH"] = ([helpers]+Harness.paths).joined(separator: ":") }
        }
        process.environment = environment
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try process.run()
        _ = sample()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let slots = DispatchSemaphore(value: 4)
            let error = Transport.read(output.fileHandleForReading) { batch in
                slots.wait()
                DispatchQueue.main.async { [weak self] in
                    self?.receive?(batch)
                    slots.signal()
                }
            }
            DispatchQueue.main.async { [weak self] in self?.failed?(error) }
        }
    }

    private static func read(_ pipe: FileHandle, _ dispatch: ([Fields]) -> Void) -> String {
        let limit = 16 * 1024 * 1024
        var line = Data()
        while true {
            // FileHandle.read(upToCount:) can wait for a full buffer on a pipe.
            let chunk = autoreleasepool { pipe.availableData }
            if chunk.isEmpty { break }
            var start = chunk.startIndex
            var batch: [Fields] = []
            while start < chunk.endIndex {
                let index = chunk[start...].firstIndex(of: 10) ?? chunk.endIndex
                line.append(chunk[start..<index])
                if line.count > limit { return "CLI message exceeds 16 MiB" }
                if index < chunk.endIndex {
                    if let message = autoreleasepool(invoking: { try? JSONSerialization.jsonObject(with: line) as? Fields }) {
                        batch.append(message)
                    }
                    line = Data()
                }
                start = index + 1
            }
            if !batch.isEmpty { dispatch(batch) }
        }
        return "CLI disconnected. Check its installation and sign in from Terminal."
    }

    func write(_ message: Fields) {
        let pipe = input.fileHandleForWriting
        writer.async { [weak self] in
            do {
                var data = try JSONSerialization.data(withJSONObject: message)
                data.append(10)
                try pipe.write(contentsOf: data)
            } catch {
                DispatchQueue.main.async { [weak self] in self?.failed?("CLI input closed") }
            }
        }
    }

    func stop(graceful: Bool) {
        removeOverlay()
        receive = nil
        failed = nil
        let pipe = input.fileHandleForWriting
        writer.async { try? pipe.close() }
        Self.stop(process, graceful: graceful)
    }

    static func stop(_ process: Process, graceful: Bool) {
        guard process.isRunning else { return }
        // The Electron ACP runtime may ignore EOF and SIGTERM. Track children
        // until reaped, even after an individual session has been deleted.
        let pid = process.processIdentifier
        Self.stopping[pid] = process
        if graceful {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                if let child = Self.stopping[pid], child.isRunning { child.terminate() }
            }
        } else { process.terminate() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { Self.reap(pid) }
    }

    private static var stopping: [Int32: Process] = [:]

    private static func reap(_ pid: Int32) {
        if let child = stopping.removeValue(forKey: pid), child.isRunning { kill(pid, SIGKILL) }
    }

    static func finishShutdown() {
        if stopping.values.contains(where: { $0.isRunning }) { usleep(150_000) }
        for pid in Array(stopping.keys) { reap(pid) }
    }

    func sample() -> (memory: UInt64, cpu: Double)? {
        guard process.isRunning else { return nil }
        var task = proc_taskinfo()
        let size = Int32(MemoryLayout<proc_taskinfo>.size)
        guard proc_pidinfo(process.processIdentifier, PROC_PIDTASKINFO, 0, &task, size) == size else { return nil }
        let now = ProcessInfo.processInfo.systemUptime
        let ticks = task.pti_total_user + task.pti_total_system
        let prior = lastSample
        lastSample = (now, ticks)
        guard let prior, ticks >= prior.ticks, now > prior.time else { return (task.pti_resident_size, 0) }
        var ratio = mach_timebase_info_data_t()
        mach_timebase_info(&ratio)
        let nanos = Double(ticks - prior.ticks) * Double(ratio.numer) / Double(ratio.denom)
        return (task.pti_resident_size, nanos / 10_000_000 / (now - prior.time))
    }
}

private final class HarnessClient {
    unowned let owner: AIProviders
    let id: String
    let harness: Harness
    let cwd: String
    let transport: Transport
    private var native: String
    private var resume = ""
    private var supportsClose = false
    private var discovering = false
    private var serial = 0
    private var requests: [Int: String] = [:]
    private var permissions: [String: (rpcID: Any, choices: [String: Fields], question: HubQuestion?)] = [:]
    private var tools: [String: String] = [:]
    private var session: Fields = [:]
    private var prompt: HubPrompt?
    private var generation = 0
    private var connected = false
    private var cancelled = false
    private var prompting = false
    private var supportsSteering = false
    private var supportsImages = false
    private var additions = [HubPrompt]()
    private var steeringRPC: Int?
    private var continuing = false
    private var deferredEnd: String?
    private(set) var busy = false

    // Codex
    private var turn = ""
    private var forkID = ""
    private var streamed = [String: Int]()
    private var commentary = Set<String>()
    private var lastProgress = ""
    private var outputBytes = 0
    private var nextOutputUpdate: TimeInterval = 0
    private var defaultModel = ""
    private var defaultEffort: String?
    private var defaultEfforts: [String: String] = [:]
    // ACP session config
    private var optionIDs: [String: String] = [:]
    private var values: [String: String] = [:]
    private var defaults: [String: String] = [:]
    private var choices: [String: [String]] = [:]
    private var pendingSettings: [String] = []

    let grant: String?
    let inputGrant: String?
    private var localQuestion: (id: String, send: (Fields) -> Void)?
    let collaborating: String
    let launchFull: Bool
    let launchModel: String
    private(set) var guide = ""
    init(owner: AIProviders, id: String, harness: Harness, cwd: String, native: String, policy: String? = nil,
         access: String? = nil, collaborating: String = "", launchFull: Bool = false, launchModel: String = "") throws {
        self.owner = owner
        self.id = id
        self.harness = harness
        self.cwd = cwd
        self.native = native
        // Only authorized parent turns can delegate. Children never receive
        // a delegation token. Discovery receives neither capability.
        self.collaborating = collaborating
        self.launchFull = launchFull
        self.launchModel = launchModel
        grant = access == nil && !id.isEmpty && (!collaborating.isEmpty || harness != .codex) ? UUID().uuidString + UUID().uuidString : nil
        inputGrant = harness == .dsh && !id.isEmpty ? UUID().uuidString : nil
        transport = try Transport(harness, cwd, desktop: harness == .dsh ? owner.desktop : nil, policy: policy,
                                  home: owner.home, grant: grant, inputGrant: inputGrant, readOnly: access == "read-only", launchFull: launchFull, launchModel: launchModel,
                                  codexResume: harness == .codex && !native.isEmpty ? collaborating : "")
        transport.receive = { [weak self] messages in
            for message in messages { self?.receive(message) }
        }
        transport.failed = { [weak self] reason in self?.abort(reason) }
    }

    func begin(_ session: Fields, _ input: HubPrompt) {
        generation += 1
        busy = true
        cancelled = false
        self.session = session
        guide = input.guidance
        prompt = input
        // The service must persist its turn before any events are emitted.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.busy else { return }
            if self.connected { self.start() }
            else { self.initialize() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self, generation] in
            if let self, generation == self.generation, self.busy, !self.prompting {
                self.abort("CLI setup timed out. Check sign-in and network settings.")
            }
        }
    }

    func authenticate() {
        busy = true
        initialize()
    }

    func discover() {
        discovering = true
        busy = true
        initialize()
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
            self?.abort("Model discovery timed out")
        }
    }

    private func initialize() {
        var params: Fields = ["clientInfo": ["name": "lightning_text", "version": "1"]]
        if harness != .codex {
            params["protocolVersion"] = 1
            params["clientCapabilities"] = discovering ? Fields() :
                ["elicitation": ["form": Fields()]]
        }
        // Enable typed request_user_input in ordinary chats as well as forks.
        if harness == .codex && !discovering {
            params["capabilities"] = ["experimentalApi":true]
        }
        call("initialize", params)
    }

    private func emit(_ event: Fields) { owner.emit(id, event) }

    private func call(_ method: String, _ params: Fields = [:], notify: Bool = false) {
        var message: Fields = ["jsonrpc": "2.0", "method": method, "params": params]
        if !notify {
            serial += 1
            requests[serial] = method
            message["id"] = serial
        }
        transport.write(message)
    }

    private func reply(_ rpcID: Any, _ result: Fields) {
        transport.write(["jsonrpc": "2.0", "id": rpcID, "result": result])
    }

    private func recordImageCapability(_ caps: Fields?) {
        supportsImages = (caps?["promptCapabilities"] as? Fields)?["image"] as? Bool == true
        owner.details[harness, default: [:]]["images"] = supportsImages
    }

    // No prompts, authentication, permissions, user directories or delegation
    // during discovery. Some ACP agents report models in a later update.
    private func discoverReply(_ method: String, _ result: Fields) {
        if method == "initialize" {
            transport.removeOverlay()
            if harness == .codex {
                call("initialized", notify: true)
                call("model/list")
                call("account/rateLimits/read")
            } else {
                let caps = result["agentCapabilities"] as? Fields
                recordImageCapability(caps)
                supportsClose = (caps?["sessionCapabilities"] as? Fields)?["close"] is Fields
                configure(result)
                if choices["model"]?.isEmpty == false { owner.discovered(self) }
                else { call("session/new", ["cwd": cwd, "mcpServers": []]) }
            }
        } else if method == "session/new" {
            native = string(result["sessionId"])
            connected = !native.isEmpty
            configure(result)
            if choices["model"]?.isEmpty == false || !launchModel.isEmpty { owner.discovered(self) }
            else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                    guard let self else { return }
                    self.owner.discovered(self)
                }
            }
        } else {
            if method == "model/list" { models(result) }
            if method == "account/rateLimits/read" { quota(result) }
            if requests.isEmpty { owner.discovered(self) }
        }
    }

    private func receive(_ message: Fields) {
        if discovering && !busy { return }
        if let method = message["method"] as? String {
            let params = message["params"] as? Fields ?? [:]
            if discovering {
                if let rpcID = message["id"] {
                    transport.write(["jsonrpc":"2.0", "id":rpcID, "error":["code":-32601, "message":"Unsupported in discovery"]])
                } else if method == "session/update", connected, string(params["sessionId"]) == native,
                          let update = params["update"] as? Fields, string(update["sessionUpdate"]) == "config_option_update" {
                    configure(update)
                    if choices["model"]?.isEmpty == false { owner.discovered(self) }
                }
                return
            }
            if let rpcID = message["id"] {
                if harness == .codex, method == "item/tool/call", string(params["tool"]) == "aihub" {
                    handleDelegation(params, rpcID)
                } else { permission(method, params, rpcID) }
            } else if harness == .codex {
                codexUpdate(method, params)
            } else if method == "session/update", string(params["sessionId"]) == native,
                      let update = params["update"] as? Fields {
                acpUpdate(update)
            }
            return
        }
        guard let number = message["id"] as? Int, let method = requests.removeValue(forKey: number) else { return }
        let result = message["result"] as? Fields ?? [:]
        if method == "turn/steer" || method == "_session/steering" {
            guard busy, !cancelled, steeringRPC == number else { return }
            steeringReply(result, message["error"] as? Fields)
            return
        }
        if method == "session/prompt", continuing || cancelled {
            // A cancelled ACP prompt may return an error instead of a stop
            // reason. Authentication and other real failures must still surface.
            let error = message["error"] as? Fields
            let detail = string(error?["message"]).lowercased()
            if cancelled || error == nil || error?["code"] as? Int == -32800 ||
                detail.contains("cancel") || detail.contains("abort") || detail.contains("interrupt") {
                settled("interrupted")
                return
            }
        }
        if harness == .qoder || harness == .antigravity, let error = message["error"] as? Fields {
            let reason = string(error["message"]).lowercased()
            let code = error["code"] as? Int
            if code == -32000 || code == 401 || reason.contains("unauthorized")
                || reason.contains("not logged in") || reason.contains("authentication required")
                || (harness == .qoder && reason.contains("401")) {
                owner.details[harness, default: [:]]["signedIn"] = false
                if harness == .antigravity { owner.details[harness, default: [:]]["quotas"] = nil }
            }
        } else if harness == .antigravity, method == "session/new", !string(result["sessionId"]).isEmpty {
            // agy advertises authMethods even when signed in. Opening an ACP
            // session checks cached credentials, including during discovery.
            owner.details[harness, default: [:]]["signedIn"] = true
        }
        if harness == .qoder, method == "initialize", let info = result["agentInfo"] as? Fields {
            owner.details[harness, default: [:]]["qoderModelFlag"] = info["name"] as? String == "qoder-cli"
        }
        if discovering {
            if message["error"] != nil && (method == "initialize" || method == "session/new") { owner.discovered(self) }
            else { discoverReply(method, result) }
            return
        }
        // Optional discovery must never block the user's first turn.
        if method == "model/list" || method == "account/rateLimits/read" {
            if method == "model/list" { models(result) } else { quota(result) }
            return
        }
        if method == "turn/interrupt" || !busy { return }
        if harness == .antigravity, id.isEmpty {
            if method == "initialize", message["error"] == nil,
               let methods = result["authMethods"] as? [Fields],
               methods.contains(where: { $0["id"] as? String == "oauth-personal" }) {
                call("authenticate", ["methodId": "oauth-personal"])
            } else {
                owner.endSignIn(self, success: method == "authenticate" && message["error"] == nil && message["result"] != nil)
            }
            return
        }
        if message["error"] != nil && (method == "thread/fork" || method == "thread/turns/list") {
            startWithHistory()
            return
        }
        if let error = message["error"] as? Fields {
            let reason = string(error["message"])
            var hint = ""
            if harness == .antigravity && error["code"] as? Int == -32000 {
                abort("Antigravity requires sign-in. Connect Antigravity in AI Hub or run agy acp --login in Terminal.")
                return
            }
            if harness == .qoder {
                let lower = reason.lowercased()
                if lower.contains("403") || lower.contains("pricing") || lower.contains("no available model") {
                    hint = " Check model access and quota in Qoder."
                } else if error["code"] as? Int == -32000 || lower.contains("auth") || lower.contains("401") {
                    hint = " Use the Qoder sign-in button in AI Hub."
                }
            }
            abort("\(harness.name) \(method) · \(reason.prefix(1200))" + hint)
            return
        }
        switch method {
        case "initialize":
            transport.removeOverlay()
            if harness == .codex {
                owner.details[harness, default: [:]]["reason"] = nil
                call("initialized", notify: true)
                call("model/list")
                call("account/rateLimits/read")
                resume = "thread/resume"
                var options = threadOptions()
                if let source = session["sourceNative"], let boundary = session["sourceTurn"], native.isEmpty {
                    options["threadId"] = source
                    options["lastTurnId"] = boundary
                    options["excludeTurns"] = true
                    options["deferGoalContinuation"] = true
                    call("thread/fork",options)
                } else {
                    if !native.isEmpty { options["threadId"] = native; options["excludeTurns"] = true }
                    call(native.isEmpty ? "thread/start" : resume, options)
                }
            } else {
                let caps = result["agentCapabilities"] as? Fields ?? [:]
                let sessions = caps["sessionCapabilities"] as? Fields
                recordImageCapability(caps)
                supportsClose = sessions?["close"] is Fields
                let meta = result["_meta"] as? Fields
                let steering = meta?["steering"] as? Fields
                supportsSteering = steering?["supported"] as? Bool == true
                owner.details[harness, default: [:]]["steering"] = supportsSteering
                if sessions?["resume"] is Fields { resume = "session/resume" }
                else if caps["loadSession"] as? Bool == true { resume = "session/load" }
                var options: Fields = ["cwd": cwd, "mcpServers": []]
                if !native.isEmpty {
                    guard !resume.isEmpty else { abort("Agent cannot resume this session."); return }
                    options["sessionId"] = native
                }
                call(native.isEmpty ? "session/new" : resume, options)
            }
        case "thread/turns/list":
            // An older CLI might silently ignore lastTurnId. Never submit a
            // prompt until the fork's actual last completed turn is verified.
            guard let last = (result["data"] as? [Fields])?.first,
                  string(last["id"]) == string(session["sourceTurn"]), string(last["status"]) == "completed"
            else { startWithHistory(); return }
            bind(forkID)
        case "thread/start", "thread/resume", "thread/fork":
            let thread = result["thread"] as? Fields
            // The thread reflects local configuration. The public catalog's
            // default may differ and can arrive before or after this reply.
            defaultModel = string(result["model"])
            defaultEffort = result["reasoningEffort"] as? String
            let threadID = string(thread?["id"])
            if method == "thread/fork" {
                guard !threadID.isEmpty && threadID != string(session["sourceNative"]) else { startWithHistory(); return }
                forkID = threadID
                call("thread/turns/list", ["threadId":threadID, "sortDirection":"desc", "limit":1, "itemsView":"notLoaded"])
            } else {
                bind(threadID)
            }
        case "session/new", "session/resume", "session/load":
            configure(result)
            bind(result["sessionId"] as? String ?? native)
        case "session/set_config_option", "session/set_mode", "session/set_model":
            configure(result)
            nextSetting()
        case "turn/start":
            turn = string((result["turn"] as? Fields)?["id"])
            if turn.isEmpty { abort("Missing turn ID") }
            else if cancelled { interrupt() }
            else { steerNext() }
        case "session/prompt":
            settled(string(result["stopReason"]) == "cancelled" ? "interrupted" : "idle")
        default: break
        }
    }

    private func threadOptions() -> Fields {
        var options: Fields = ["cwd": cwd, "sandbox": unrestricted(session) ? "danger-full-access" : "read-only",
                               "approvalPolicy": unrestricted(session) ? "never" : "on-request", "approvalsReviewer": "user"]
        if let prompt { options["developerInstructions"] = prompt.instructions + prompt.guidance }
        if native.isEmpty && grant != nil && prompt?.guidance.isEmpty == false {
            options["dynamicTools"] = [collaborationTool(collaborating)]
        }
        return options
    }

    private func startWithHistory() {
        guard var input = prompt, let history = input.fallback, !cancelled else { abort("Cannot fork this thread."); return }
        do { input.branch = try history() }
        catch { abort(error.localizedDescription); return }
        input.fallback = nil
        prompt = input
        forkID = ""
        call("thread/start", threadOptions())
    }

    private func bind(_ key: String) {
        if let source = session["sourceNative"] as? String, key == source {
            abort("The harness did not create an independent session.")
            return
        }
        guard !key.isEmpty, native.isEmpty || key == native else { abort("Invalid native session ID"); return }
        connected = true
        native = key
        emit(["type": "bound", "nativeId": key, "resumable": !resume.isEmpty])
        start()
    }

    private func start() {
        if harness == .codex { startCodex() }
        else {
            pendingSettings = ["mode", "model", "effort"]
            nextSetting()
        }
    }

    private func delta(_ text: String, _ role: String = "assistant", item: String = "") {
        guard !text.isEmpty else { return }
        if role != "tool" { lastProgress = "" }
        emit(["type": "delta", "role": role, "text": text, "item": item])
    }

    // Keep raw thought blocks, tool output and arguments out of history.
    // Only public summaries and a bounded, transient activity signal reach the UI.
    private func progress(_ stage: String, bytes: Int = 0) {
        if bytes > 0 {
            outputBytes += bytes
            let now = ProcessInfo.processInfo.systemUptime
            guard now >= nextOutputUpdate else { return }
            nextOutputUpdate = now + 0.25
        } else if stage == lastProgress { return }
        lastProgress = stage
        emit(["type": "activity", "stage": stage, "bytes": outputBytes])
    }

    private func plan(_ entries: Any?) {
        guard let rows = entries as? [Fields] else { return }
        let steps = rows.prefix(64).compactMap { row -> String? in
            let step = string(row["step"] ?? row["content"])
            guard !step.isEmpty else { return nil }
            let status = string(row["status"])
            let mark = status == "completed" ? "✓" : ["inProgress","in_progress"].contains(status) ? "›" : "○"
            return mark + " " + step.prefix(500).split(whereSeparator: \.isNewline).joined(separator: " ")
        }
        delta(steps.joined(separator: "\n"), "plan")
    }

    private func usage(_ used: Any?, _ size: Any?) {
        if let used = used as? Int, let size = size as? Int, used >= 0, size > 0 {
            emit(["type": "usage", "used": used, "size": size])
        }
    }

    private func finish(_ status: String, _ error: String? = nil) {
        guard busy else { return }
        busy = false
        additions.removeAll()
        continuing = false
        deferredEnd = nil
        steeringRPC = nil
        if (harness == .qoder || harness == .antigravity) && status == "idle" && !cancelled {
            owner.details[harness, default: [:]]["signedIn"] = true
        }
        if harness == .antigravity && prompting && owner.details[harness]?["signedIn"] as? Bool != false {
            owner.refreshUsage()
        }
        prompting = false
        var point = ["model":string(session["model"]), "effort":string(session["effort"]), "mode":string(session["mode"])]
        if !native.isEmpty { point["thread"] = native }
        if harness == .codex && !turn.isEmpty { point["turn"] = turn }
        self.prompt = nil
        session = [:]
        turn = ""
        streamed.removeAll()
        commentary.removeAll()
        lastProgress = ""
        outputBytes = 0
        nextOutputUpdate = 0
        cancelLocalQuestion()
        permissions.removeAll()
        tools.removeAll()
        var event: Fields = ["type": "done", "status": cancelled ? "interrupted" : status]
        if !cancelled { event["error"] = error }
        if !cancelled && status == "idle" { event["reply"] = point }
        emit(event)
        if !resume.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 90) { [weak self, generation] in
                if let self, !self.busy, self.generation == generation {
                    self.owner.close(self.id)
                    self.emit(["type": "state"])
                }
            }
        }
    }

    private func abort(_ reason: String) {
        if discovering { owner.discovered(self); return }
        if harness == .antigravity, id.isEmpty {
            owner.endSignIn(self, success: false)
            return
        }
        owner.close(id)
        if busy { finish("error", reason) }
        else { emit(["type": "state"]) }
    }

    func close() {
        cancelLocalQuestion()
        // Finish an idle ACP session on the serial writer before sending EOF.
        // This releases the process's handle without deleting native history.
        if discovering {
            busy = false
            try? FileManager.default.removeItem(atPath: cwd)
        }
        let graceful = !busy && connected && supportsClose
        if graceful { call("session/close", ["sessionId": native]) }
        transport.stop(graceful: graceful)
    }

    func cancel() {
        guard busy, !cancelled else { return }
        cancelled = true
        if !prompting { abort(""); return }
        if !continuing && deferredEnd == nil { interrupt() }
        if deferredEnd != nil { finish("interrupted"); return }
        cancelLocalQuestion()
        for pending in permissions.values {
            if let question = pending.question { reply(pending.rpcID, question.cancelled) }
            else if harness != .codex { reply(pending.rpcID, ["outcome": ["outcome": "cancelled"]]) }
            else if let rejection = pending.choices["decline"] { reply(pending.rpcID, rejection) }
        }
        permissions.removeAll()
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self, generation] in
            if let self, self.busy, generation == self.generation { self.abort("") }
        }
    }

    private func interrupt() {
        if harness != .codex { call("session/cancel", ["sessionId": native], notify: true) }
        else if !turn.isEmpty { call("turn/interrupt", ["threadId": native, "turnId": turn]) }
    }

    // Current DSH ACP builds have no native ask_user_question bridge.
    // The short-lived CLI waits on its existing local socket only when asked.
    func ask(_ options: Fields, _ send: @escaping (Fields) -> Void) -> (() -> Void)? {
        guard busy, prompting, !cancelled, !continuing, localQuestion == nil, permissions.count < 16 else {
            send(["error":WorkspaceError.busy.rawValue])
            return nil
        }
        guard let text = options["question"] as? String, !text.isEmpty,
              let choices = options["choices"] as? [String], choices.count <= 20,
              let question = HubQuestion(.message, ["questions":[["title":text,"options":choices] as Fields]], from:harness.name),
              let id = question.card["id"] as? String else { send(["error":WorkspaceError.invalid.rawValue]); return nil }
        var card = question.card
        card["message"] = false
        card["blocking"] = true
        localQuestion = (id,send)
        permissions[id] = (NSNull(), [:], question)
        emit(["type":"permission","permission":card])
        return { [weak self] in
            guard let self, self.localQuestion?.id == id else { return }
            self.localQuestion = nil
            self.permissions.removeValue(forKey: id)
            self.emit(["type":"resolved","requestId":id])
        }
    }

    private func cancelLocalQuestion() {
        guard let local = localQuestion else { return }
        localQuestion = nil
        permissions.removeValue(forKey: local.id)
        local.send(["error":WorkspaceError.expired.rawValue])
    }

    func answer(_ requestID: String, _ input: Fields) throws {
        guard let pending = permissions[requestID], let question = pending.question else { throw WorkspaceError.expired }
        let result = try question.response(input)
        permissions.removeValue(forKey: requestID)
        if let local = localQuestion, local.id == requestID {
            localQuestion = nil
            let values = ((result["answers"] as? Fields)?["0"] as? Fields)?["answers"] as? [String]
            local.send(["result":values.map { ["text":$0.joined(separator:"\n")] } ?? ["status":"skipped"]])
        } else { reply(pending.rpcID, result) }
    }

    func approve(_ requestID: String, _ option: String) throws {
        guard let pending = permissions[requestID], let result = pending.choices[option] else {
            throw failure("Invalid or expired approval")
        }
        permissions.removeValue(forKey: requestID)
        reply(pending.rpcID, result)
    }
}

// One outstanding steering request per native session. The workspace owns
// the logical turn (including its permissions, delegation and unread state).
private extension HarnessClient {
    func prepareSteer(_ input: HubPrompt) throws -> () -> Void {
        guard busy, !cancelled, !permissions.values.contains(where: { $0.question?.card["blocking"] as? Bool != false })
        else { throw WorkspaceError.busy }
        guard additions.count < 8,
              additions.reduce(input.text.utf8.count, { $0 + $1.text.utf8.count }) <= 2 << 20,
              additions.reduce(input.imageBytes, { $0 + $1.imageBytes }) <= 2 << 20
        else { throw WorkspaceError.limit }
        return {
            var next = input
            next.guidance = self.guide
            self.additions.append(next)
            self.steerNext()
        }
    }

    // Inputs received during setup travel with the first request. Never
    // cancel an agent that hasn't even received its original prompt.
    func initialBlocks(_ first: HubPrompt) -> [[String: String]] {
        var first = first
        if inputGrant != nil {
            first.guidance += "\nIf you need a non-sensitive user decision, run aihub ask 'Question' 'Choice A' 'Choice B' in the shell, omitting choices for free text. Wait for the reply. Never request credentials or use it for tool permissions. If unavailable, ask in chat.\n"
        }
        if additions.isEmpty { return first.blocks(codex: harness == .codex, vision: supportsImages) }
        defer { additions.removeAll() }
        return ([first] + additions).flatMap { $0.blocks(codex: harness == .codex, vision: supportsImages) }
    }

    func steerNext() {
        guard prompting, !cancelled, !continuing, steeringRPC == nil, let input = additions.first else { return }
        if harness == .codex {
            guard !turn.isEmpty else { return } // turn/start hasn't replied yet
            call("turn/steer", ["threadId": native, "expectedTurnId": turn, "input": input.blocks(codex: true)])
        } else if supportsSteering {
            call("_session/steering", ["sessionId": native, "prompt": input.blocks(codex: false, vision: supportsImages),
                                       "_meta": ["steering": ["idleBehavior": "promptRequired"]]])
        } else {
            interruptForInput()
            return
        }
        steeringRPC = serial
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self, serial] in
            guard let self, self.steeringRPC == serial, !self.cancelled else { return }
            // Unknown delivery is not safe to retry automatically.
            self.abort("The agent did not confirm the added message. Check the session before retrying.")
        }
    }

    func steeringReply(_ result: Fields, _ error: Fields?) {
        steeringRPC = nil
        let injected = harness == .codex ? string(result["turnId"]) == turn : string(result["outcome"]) == "injected"
        if error == nil && injected {
            additions.removeFirst()
        } else if error == nil && string(result["outcome"]) != "promptRequired" {
            abort("The agent returned an unknown steering response. Check the session before retrying.")
            return
        } else if deferredEnd == nil {
            // Explicit rejection, including older CLIs without turn/steer.
            // Never run parallel prompts or switch to a different thread.
            interruptForInput()
            return
        }
        if let status = deferredEnd {
            deferredEnd = nil
            settled(status)
        } else {
            steerNext()
        }
    }

    func interruptForInput() {
        continuing = true
        interrupt()
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self, generation] in
            guard let self, self.generation == generation, self.continuing else { return }
            self.abort("The agent did not stop the previous response. The added message was not sent.")
        }
    }

    func settled(_ status: String) {
        if cancelled { finish("interrupted"); return }
        // A final notification can race the response to turn/steer. Resolve
        // delivery before deciding whether a follow-up is still necessary.
        if steeringRPC != nil { deferredEnd = status; return }
        guard !additions.isEmpty else { finish(status); return }
        continuing = false
        generation += 1
        turn = ""
        streamed.removeAll()
        commentary.removeAll()
        tools.removeAll()
        lastProgress = ""
        var next = additions.removeFirst()
        next.guidance += "\nThe user added guidance during this task. Continue in this session, respecting the latest request. Check earlier progress before repeating any operations.\n"
        prompt = next
        if harness == .codex { startCodex() }
        else {
            call("session/prompt", ["sessionId": native, "prompt": initialBlocks(next)])
            prompt = nil
        }
    }
}

private extension HarnessClient {
    func models(_ result: Fields) {
        guard let data = result["data"] as? [Fields], !data.isEmpty else { return }
        var models: [String] = []
        var efforts: [String: [String]] = [:]
        var catalogDefault = ""
        for model in data where model["hidden"] as? Bool != true {
            let key = string(model["model"])
            guard !key.isEmpty else { continue }
            models.append(key)
            if model["isDefault"] as? Bool == true { catalogDefault = key }
            defaultEfforts[key] = model["defaultReasoningEffort"] as? String
            let levels = model["supportedReasoningEfforts"] as? [Fields] ?? []
            efforts[key] = levels.compactMap { $0["reasoningEffort"] as? String }
        }
        guard !models.isEmpty else { return }
        owner.details[harness, default: [:]]["models"] = models
        owner.details[harness, default: [:]]["modelEfforts"] = efforts
        owner.details[harness, default: [:]]["efforts"] = efforts[defaultModel] ?? efforts[catalogDefault] ?? efforts[models.first ?? ""]
        emit(["type": "state", "capabilities": harness.rawValue])
    }

    func quota(_ result: Fields) {
        guard let limits = result["rateLimits"] as? Fields else { return }
        var quotas: [Fields] = []
        for key in ["primary", "secondary"] {
            guard let window = limits[key] as? Fields, let used = window["usedPercent"] as? Int else { continue }
            var label = key
            if let n = window["windowDurationMins"] as? Int, n > 0 {
                label = n % 1440 == 0 ? "\(n / 1440)d" : n % 60 == 0 ? "\(n / 60)h" : "\(n)m"
            }
            var quota: Fields = ["label": label, "remaining": 100 - max(0, min(100, used))]
            quota["reset"] = window["resetsAt"] as? Int
            quotas.append(quota)
        }
        owner.details[harness, default: [:]]["quotas"] = quotas
        emit(["type": "state"])
    }

    func handleDelegation(_ params: Fields, _ rpcID: Any) {
        guard grant != nil, prompting, !cancelled, string(params["threadId"]) == native,
              turn.isEmpty || string(params["turnId"]) == turn, let o = params["arguments"] as? Fields else {
            reply(rpcID,["success":false,"contentItems":[]]); return
        }
        owner.delegate(id,o) { [weak self] frame in
            let output = frame["result"] ?? frame
            let text = (try? jsonText(output)) ?? "AI_LIMIT"
            self?.reply(rpcID,["success":frame["error"] == nil,"contentItems":[["type":"inputText","text":text]]])
        }
    }

    func startCodex() {
        guard let prompt = self.prompt else { return }
        let writable = string(session["mode"]) == "workspace-write"
        var params: Fields = [
            "threadId": native, "input": initialBlocks(prompt),
            "sandboxPolicy": ["type": writable ? "workspaceWrite" : "readOnly", "networkAccess": false],
            "approvalPolicy": "on-request", "approvalsReviewer": "user"
        ]
        if unrestricted(session) {
            params["sandboxPolicy"] = ["type":"dangerFullAccess"]
            params["approvalPolicy"] = "never"
        }
        var model = string(session["model"])
        if model.isEmpty { model = defaultModel }
        if !model.isEmpty { params["model"] = model }
        let effort = string(session["effort"])
        let configured = model == defaultModel ? defaultEffort : nil
        params["effort"] = effort.isEmpty ? configured ?? defaultEfforts[model] : effort
        if !model.isEmpty { session["model"] = model }
        if let effort = params["effort"] { session["effort"] = effort }
        prompting = true
        call("turn/start", params)
        self.prompt = nil
    }

    func codexUpdate(_ method: String, _ params: Fields) {
        if method == "account/rateLimits/updated" { quota(params); return }
        guard prompting, string(params["threadId"]) == native else { return }
        let eventTurn = params["turn"] as? Fields
        let reported = params["turnId"] as? String ?? string(eventTurn?["id"])
        if !reported.isEmpty && !turn.isEmpty && reported != turn { return }
        switch method {
        case "serverRequest/resolved":
            // An unanswered non-blocking prompt may expire while the turn streams.
            guard let rpcID = params["requestId"] as? NSObject,
                  let key = permissions.first(where: { rpcID.isEqual($0.value.rpcID) })?.key else { return }
            permissions.removeValue(forKey: key)
            emit(["type":"resolved","requestId":key])
        case "turn/plan/updated": plan(params["plan"])
        case "item/commandExecution/outputDelta", "item/fileChange/outputDelta":
            progress("output", bytes: string(params["delta"]).utf8.count)
        case "item/mcpToolCall/progress":
            let message = string(params["message"])
            if !message.isEmpty { delta("↳ \(message.prefix(300))\n", "tool") }
        case "item/reasoning/summaryTextDelta":
            delta(string(params["delta"]), "summary", item: string(params["itemId"]) + "-" + String(params["summaryIndex"] as? Int ?? 0))
        case "item/agentMessage/delta", "item/plan/delta":
            let key = string(params["itemId"])
            let text = string(params["delta"])
            streamed[key, default: 0] += text.utf8.count
            delta(text, commentary.contains(key) ? "commentary" : "assistant", item: key)
        case "item/started", "item/completed":
            guard let item = params["item"] as? Fields else { return }
            let key = string(item["id"])
            let type = string(item["type"])
            if type == "reasoning" {
                if method == "item/started" { progress("thinking") }
                return
            }
            if type == "agentMessage" || type == "plan" {
                if string(item["phase"]) == "commentary" { commentary.insert(key) }
                if method == "item/completed" {
                    // Some servers only stream a prefix, or only send the completed item.
                    if type == "agentMessage", item["questions"] is [Fields],
                       let question = HubQuestion(.message, item, from: harness.name) {
                        // This notification has no JSON-RPC id. Its answers must
                        // arrive as a new user message on the current thread.
                        emit(["type":"questionMessage", "question":question])
                    }
                    let text = string(item["text"])
                    let offset = streamed[key] ?? streamed[""] ?? 0
                    if text.utf8.count > offset, let tail = String(bytes: text.utf8.dropFirst(offset), encoding: .utf8) {
                        delta(tail, commentary.contains(key) ? "commentary" : "assistant", item: key)
                    }
                }
                return
            }
            let done = method == "item/completed"
            let failed = ["failed", "declined"].contains(string(item["status"]))
            if done, let title = tools.removeValue(forKey: key) {
                if failed { delta("✕ \(type) · \(title.prefix(120))\n", "tool") }
                if tools.isEmpty { progress("working") }
                return
            }
            var summary: String
            switch type {
            case "commandExecution": summary = string(item["command"])
            case "fileChange":
                let paths = (item["changes"] as? [Fields] ?? []).compactMap { $0["path"] as? String }
                summary = paths.joined(separator: "\n")
            case "mcpToolCall": summary = string(item["server"]) + "/" + string(item["tool"])
            case "webSearch": summary = string(item["query"])
            case "dynamicToolCall": summary = string(item["tool"])
            default: return
            }
            if !done { tools[key] = summary; progress("tool") }
            let title = summary.prefix(500).split(whereSeparator: \.isNewline).joined(separator: " ")
            delta((failed ? "✕ " : "") + "\(type) · \(title)\n", "tool")
        case "thread/tokenUsage/updated":
            if let stats = params["tokenUsage"] as? Fields {
                usage((stats["last"] as? Fields)?["totalTokens"], stats["modelContextWindow"])
            }
        case "turn/completed":
            switch string(eventTurn?["status"]) {
            case "completed": settled("idle")
            case "interrupted": settled("interrupted")
            default:
                let detail = (eventTurn?["error"] as? Fields)?["message"] as? String
                finish("error", detail ?? "Codex turn failed")
            }
        default: break
        }
    }
}

private extension HarnessClient {
    // ACP v1 agents expose either category-based configOptions (potentially
    // grouped) or the older session modes/models. IDs are opaque, even if
    // the displayed names match. Apply the model before its reasoning level.
    func configure(_ result: Fields) {
        guard result["models"] != nil || result["modes"] != nil || result["configOptions"] != nil else { return }
        var labels: [String: String] = [:]
        func set(_ key: String, _ current: Any?, _ options: [String], _ optionID: String?) {
            values[key] = current as? String
            if defaults[key] == nil { defaults[key] = values[key] }
            choices[key] = options
            optionIDs[key] = optionID
        }
        if let models = result["models"] as? Fields, let options = models["availableModels"] as? [Fields] {
            set("model", models["currentModelId"], options.compactMap { $0["modelId"] as? String }, nil)
            for entry in options {
                if let key = entry["modelId"] as? String { labels[key] = entry["name"] as? String }
            }
        }
        if let modes = result["modes"] as? Fields, let options = modes["availableModes"] as? [Fields] {
            set("mode", modes["currentModeId"], options.compactMap { $0["id"] as? String }, nil)
        }
        if let config = result["configOptions"] as? [Fields] {
            for key in Array(optionIDs.keys) {
                optionIDs[key] = nil
                choices[key] = nil
                values[key] = nil
            }
            for item in config {
                guard let optionID = item["id"] as? String, let entries = item["options"] as? [Fields] else { continue }
                let key: String
                switch item["category"] as? String ?? optionID {
                case "mode", "model": key = string(item["category"] ?? optionID)
                case "thought_level", "reasoning_effort", "effort": key = "effort"
                default: continue
                }
                let options = entries.flatMap { $0["options"] as? [Fields] ?? [$0] }
                if key == "model" {
                    for group in entries {
                        let nested = group["options"] as? [Fields]
                        let prefix = nested == nil ? "" : string(group["name"] ?? group["group"])
                        for model in nested ?? [group] {
                            guard let id = model["value"] as? String, let name = model["name"] as? String else { continue }
                            labels[id] = prefix.isEmpty ? name : prefix + " · " + name
                        }
                    }
                }
                if key == "model", options.isEmpty, choices[key]?.isEmpty == false { continue }
                set(key, item["currentValue"], options.compactMap { $0["value"] as? String }, optionID)
            }
        }
        if harness == .qoder, let model = values["model"], !model.isEmpty {
            // An auto-only response can still carry the full effort selector
            // for a model chosen with --model. Do not discard it or apply
            // another model's levels to the whole provider.
            var levels = owner.details[harness]?["modelEfforts"] as? [String: [String]] ?? [:]
            let order = ["none","low","medium","high","xhigh","max"]
            let offered = (choices["effort"] ?? []).filter { !$0.isEmpty }
            levels[model] = order.filter(offered.contains) + offered.filter { !order.contains($0) }
            owner.details[harness, default: [:]]["modelEfforts"] = levels
            owner.details[harness, default: [:]]["efforts"] = [String]()
            if discovering && launchModel.isEmpty && owner.details[harness]?["qoderModelFlag"] as? Bool == true {
                owner.details[harness, default: [:]]["preferredModel"] = model
            }
            if discovering && !launchModel.isEmpty {
                emit(["type":"state","capabilities":harness.rawValue])
                return
            }
        }
        // A signed-in Qoder account can advertise only the current "auto"
        // model. Preserve any complete catalog from an earlier request.
        if choices["model"]?.contains(where: { !$0.isEmpty }) != true, discovering || harness == .qoder {
            if let current = values["model"], !current.isEmpty, launchModel.isEmpty {
                owner.details[harness, default: [:]]["currentModel"] = current
            }
            if let modes = choices["mode"], !modes.isEmpty { owner.details[harness, default: [:]]["modes"] = modes }
            return
        }
        for (key, field) in [("mode", "modes"), ("model", "models"), ("effort", "efforts")] {
            if harness == .qoder && key == "effort" { continue }
            owner.details[harness, default: [:]][field] = choices[key]?.filter { !$0.isEmpty }
        }
        if !labels.isEmpty { owner.details[harness, default: [:]]["modelLabels"] = labels }
        emit(["type": "state", "capabilities": harness.rawValue])
    }

    func nextSetting() {
        while !pendingSettings.isEmpty {
            let key = pendingSettings.removeFirst()
            var value = string(session[key])
            if key == "mode" {
                if unrestricted(session) {
                    if launchFull { continue }
                    guard let mode = choices[key]?.first(where: elevatedModes.contains) else {
                        finish("error", "\(harness.name) does not offer Full Access for this session.")
                        return
                    }
                    value = mode
                } else if elevatedModes.contains(value) {
                    finish("error", "Full Access is not allowed by the task policy.")
                    return
                } else if value.isEmpty && elevatedModes.contains(defaults[key] ?? "") {
                    // A resumed native session may report the previous YOLO
                    // mode as current. Never treat that as the safe default.
                    value = "default"
                }
            }
            if value.isEmpty, harness == .dsh, let desktop = owner.desktop, let preferred = desktop.preferred {
                if key == "model" { value = preferred }
                if key == "effort", values["model"] == preferred, let effort = desktop.reasoning,
                   choices["effort"]?.contains(effort) == true { value = effort }
            }
            if value.isEmpty {
                guard let initial = defaults[key], let options = choices[key] else { continue }
                value = options.contains("") ? "" : initial
                if !options.contains(value) { continue }
            }
            if values[key] == value { continue }
            if harness == .qoder && key == "model" && !launchModel.isEmpty {
                finish("error", "Qoder did not activate the requested model. Refresh models and try again.")
                return
            }
            guard choices[key]?.contains(value) == true else {
                finish("error", "\(harness.name) does not offer \(key) ‘\(value)’ for this session.")
                return
            }
            values[key] = value
            if let optionID = optionIDs[key] {
                call("session/set_config_option", ["sessionId": native, "configId": optionID, "value": value])
            } else {
                call("session/set_" + key, ["sessionId": native, key + "Id": value])
            }
            return
        }
        if harness == .qoder {
            let requested = string(session["effort"])
            if !requested.isEmpty && values["effort"] != requested {
                finish("error", "Qoder did not apply reasoning effort ‘\(requested)’. Refresh models and try again.")
                return
            }
        }
        // A model change can refresh configOptions and reset the mode.
        // Never send the prompt if the agent reported a different permission level.
        if !launchFull && unrestricted(session) != elevatedModes.contains(values["mode"] ?? "") {
            finish("error", "\(harness.name) did not apply the requested permissions.")
            return
        }
        guard let prompt = self.prompt else { return }
        for key in ["model","effort"] where string(session[key]).isEmpty {
            if let value = values[key], !value.isEmpty && value.utf8.count <= 256 { session[key] = value }
        }
        prompting = true
        call("session/prompt", ["sessionId": native, "prompt": initialBlocks(prompt)])
        self.prompt = nil
    }

    func acpUpdate(_ update: Fields) {
        if harness == .qoder, string(update["sessionUpdate"]) == "config_option_update" {
            configure(update)
            return
        }
        // session/load may stream a full replay while this client is attaching.
        guard prompting else { return }
        let key = string(update["toolCallId"])
        switch string(update["sessionUpdate"]) {
        case "agent_message_chunk":
            if let block = update["content"] as? Fields, string(block["type"]) == "text" {
                delta(string(block["text"]), item: string(update["messageId"]))
            }
        case "agent_thought_chunk": progress("thinking")
        case "plan": plan(update["entries"])
        case "tool_call", "tool_call_update":
            let title = string(update["title"] ?? update["kind"])
            if !title.isEmpty && tools[key]?.components(separatedBy: "\n").first != title {
                progress("tool")
                delta(String(title.prefix(500)) + "\n", "tool")
                tools[key] = title
            }
            if let args = update["rawInput"] {
                tools[key] = string(update["title"] ?? tools[key]) + "\n" + describe(args)
            }
            switch string(update["status"]) {
            case "failed":
                delta("✕ " + string(update["title"] ?? update["kind"]) + "\n", "tool")
                tools[key] = nil
            case "completed": tools[key] = nil
            default: break
            }
            if tools.isEmpty { progress("working") }
        case "usage_update": usage(update["used"], update["size"])
        case "config_option_update": configure(update)
        case "current_mode_update": values["mode"] = update["currentModeId"] as? String
        default: break
        }
    }

    func describe(_ value: Any?) -> String {
        guard let value else { return "" }
        if let text = value as? String { return text }
        guard let json = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys, .withoutEscapingSlashes])
            else { return "" }
        return String(decoding: json, as: UTF8.self)
    }

    func permission(_ method: String, _ params: Fields, _ rpcID: Any) {
        func reject() {
            if harness != .codex && method == "session/request_permission" {
                reply(rpcID, ["outcome": ["outcome": "cancelled"]])
            } else {
                transport.write(["jsonrpc": "2.0", "id": rpcID, "error": ["code": -32601, "message": "Unsupported request"]])
            }
        }
        guard prompting, !cancelled, !continuing, permissions.count < 16 else { reject(); return }
        func ask(_ kind: HubQuestion.Kind, source: String? = nil) {
            guard let question = HubQuestion(kind, params, from: source ?? harness.name),
                  let key = question.card["id"] as? String else {
                if kind == .form { reply(rpcID, ["action":"cancel"]) }
                else { reject() }
                return
            }
            permissions[key] = (rpcID, [:], question)
            emit(["type":"permission", "permission":question.card])
        }
        var text: [String] = [cwd]
        var responses: [String: Fields] = [:]
        var options: [[String: String]] = []
        if harness != .codex {
            guard string(params["sessionId"]) == native else { reject(); return }
            if method == "elicitation/create" { ask(.form); return }
            guard method == "session/request_permission",
                  let tool = params["toolCall"] as? Fields, let list = params["options"] as? [Fields],
                  list.count <= 100 else {
                reject(); return
            }
            if harness == .antigravity && string(tool["toolCallId"]).hasPrefix("interaction_") {
                ask(.choice)
                return
            }
            let previous = tools[string(tool["toolCallId"])]
            text += [string(tool["title"]), describe(tool["rawInput"]), string(previous)]
            for item in list {
                guard let key = item["optionId"] as? String, !key.isEmpty, key.utf8.count <= 256,
                      let label = item["name"] as? String, !label.isEmpty, label.utf8.count <= 1024,
                      responses[key] == nil else { reject(); return }
                responses[key] = ["outcome": ["outcome": "selected", "optionId": key]]
                options.append(["id": key, "label": label])
            }
        } else {
            let elicitation = method == "mcpServer/elicitation/request"
            guard string(params["threadId"]) == native, turn.isEmpty || string(params["turnId"]) == turn ||
                    (elicitation && string(params["turnId"]).isEmpty) else {
                reject(); return
            }
            let key = string(params["itemId"])
            text += [string(params["reason"]), string(params["cwd"])]
            switch method {
            case "item/tool/requestUserInput":
                ask(.codex)
                return
            case "mcpServer/elicitation/request":
                let server = string(params["serverName"])
                ask(.form, source: server.isEmpty ? "Codex · MCP" : "Codex · MCP · " + server)
                return
            case "item/commandExecution/requestApproval":
                text += [string(params["command"] ?? tools[key]), describe(params["networkApprovalContext"])]
            case "item/fileChange/requestApproval":
                text += ["File changes", string(tools[key]), string(params["grantRoot"])]
            case "item/permissions/requestApproval":
                text.append(describe(params["permissions"]))
                responses["accept"] = ["scope": "turn", "permissions": params["permissions"] ?? Fields()]
                responses["decline"] = ["scope": "turn", "permissions": Fields()]
            default: reject(); return
            }
            if responses.isEmpty {
                responses = ["accept": ["decision": "accept"], "decline": ["decision": "decline"]]
            }
            options = [["id": "decline", "label": "Decline"], ["id": "accept", "label": "Allow"]]
        }
        let detail = text.filter { !$0.isEmpty }.joined(separator: "\n")
        // Do not allow an action whose details would be hidden by truncation.
        guard !options.isEmpty, detail != cwd, detail.utf8.count <= 64 * 1024 else { reject(); return }
        let key = UUID().uuidString
        permissions[key] = (rpcID, responses, nil)
        let permission: Fields = ["id": key, "text": detail, "options": options]
        emit(["type": "permission", "permission": permission])
    }
}

// Codex can call this tool directly even when its command sandbox
// blocks Unix sockets. It has the same restricted API as the CLI.
func collaborationTool(_ kind: String) -> Object {
    var fields: Object = [
        "op":["type":"string","enum":["run","agents","status","tasks","wait","result","cancel"]] as Object,
        "query":["type":"string"], "title":["type":"string"], "id":["type":"string"], "async":["type":"boolean"],
        "timeout":["type":"integer"], "cwd":["type":"string"]
    ]
    var choices = ["resumeSessionId for the same conversation"]
    fields["resumeSessionId"] = ["type":"string"]
    if kind.contains("named") {
        fields["agent"] = ["type":"string"]
        choices.append("agent")
    }
    if kind.contains("temporary") {
        for key in ["temp","harness","model","effort"] { fields[key] = ["type":"string"] }
        choices += ["temp", "harness with exact model/effort (omit defaults)"]
    }
    return [
        "name":"aihub", "type":"function",
        "description":"For run provide query and one selector: \(choices.joined(separator: " or ")). wait, result, status and cancel require id.",
        "inputSchema": ["type":"object","required":["op"],"additionalProperties":false,"properties":fields] as Object
    ]
}
