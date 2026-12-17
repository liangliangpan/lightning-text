import Foundation
import Darwin

signal(SIGPIPE, SIG_IGN)
let arguments = CommandLine.arguments
if (arguments[0] as NSString).lastPathComponent == "aihub" ||
    (arguments.count > 1 && !arguments[1].hasPrefix("/")) {
    AgentCLI.run(Array(arguments.dropFirst()))
}
private let shared = arguments.count == 3 && arguments[2] == "--serve"
guard shared || arguments.count == 2 else { exit(2) }
private var workspace: AIWorkspace?
private var peers = [Int32: Peer]()
private var endpoint: HubSocket?
private var source: DispatchSourceRead?
private var stopping = false
private var idle: DispatchWorkItem?

private func stop(_ code: Int32 = 0) {
    guard !stopping else { return }
    stopping = true
    if let endpoint { unlink(endpoint.path) }
    workspace?.shutdown()
    workspace = nil
    exit(code)
}

private func checkIdle(after delay: Double = 0.35) {
    guard shared, peers.isEmpty, workspace?.busy != true, idle == nil else { return }
    let work = DispatchWorkItem {
        idle = nil
        if peers.isEmpty && workspace?.busy != true { stop() }
    }
    idle = work
    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
}

private func packet(_ object: [String: Any]) -> Data? {
    guard var data = try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes]) else { return nil }
    if data.count > 8 * 1024 * 1024 {
        guard let id = object["request"] as? String else { return nil }
        return packet(["request": id, "error": WorkspaceError.limit.rawValue])
    }
    data.append(10)
    return data
}

private func publish(_ event: [String: Any]) {
    guard !stopping else { return }
    if !peers.isEmpty, let data = packet(["event": event]) {
        for peer in peers.values where !peer.cli { peer.write(data) }
    }
    if let type = event["type"] as? String, ["done", "qoderLogin", "antigravityLogin"].contains(type) { checkIdle() }
}

/// Request IDs are local to a client. Broadcast events only, and never let a
/// slow or disconnected editor block another editor's approvals or streams.
private final class Peer {
    let input: FileHandle
    private let writer = DispatchQueue(label: "ai.output")
    private var queued = 0

    let cli: Bool
    private var called = false
    private var endQuestion: (() -> Void)?
    init(_ handle: FileHandle, cli: Bool = false) { input = handle; self.cli = cli }

    func start() {
        let fd = input.fileDescriptor
        peers[fd] = self
        idle?.cancel()
        idle = nil
        DispatchQueue.global(qos: .userInitiated).async {
            HubSocket.read(self.input, limit: 4 << 20) { line in
                DispatchQueue.main.sync { autoreleasepool { self.handle(line) } }
            }
            DispatchQueue.main.async {
                self.endQuestion?()
                peers[fd] = nil
                if !shared { stop() }
                checkIdle()
            }
        }
    }

    func write(_ data: Data) {
        if !shared {
            do { try FileHandle.standardOutput.write(contentsOf: data) } catch { stop(1) }
            return
        }
        guard queued + data.count <= 24 << 20 else { shutdown(input.fileDescriptor, SHUT_RDWR); return }
        queued += data.count
        writer.async {
            do { try self.input.write(contentsOf: data) }
            catch { shutdown(self.input.fileDescriptor, SHUT_RDWR) }
            DispatchQueue.main.async { self.queued -= data.count }
        }
    }

    private func handle(_ line: Data) {
        guard let frame = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let id = frame["request"] as? String, id.utf8.count <= 128,
              let action = frame["action"] as? String else { return }
        // No subscription, history, settings or arbitrary workspace calls for CLI peers.
        if cli {
            guard !called else { return }
            called = true
            if action == "ask", let workspace, let grant = frame["grant"] as? String {
                endQuestion = workspace.providers.ask(grant, frame["options"] as? Object ?? [:]) { [weak self] response in
                    if let data = packet(response.merging(["request":id]) { _, new in new }) { self?.write(data) }
                }
                return
            }
            guard let workspace, action == "delegate", let grant = frame["grant"] as? String,
                  let parent = workspace.providers.parent(for: grant) else {
                if let data = packet(["request":id,"error":WorkspaceError.forbidden.rawValue]) { write(data) }
                return
            }
            workspace.delegate(parent, frame["options"] as? Object ?? [:]) { [weak self] response in
                if let data = packet(response.merging(["request":id]) { _, new in new }) { self?.write(data) }
            }
            return
        }
        if !shared, action == "shutdown" {
            if let data = packet(["request": id, "result": [String: String]()]) { write(data) }
            stop()
            return
        }
        do {
            if workspace == nil { workspace = try? AIWorkspace(directory: arguments[1], notify: publish) }
            guard let workspace else { throw WorkspaceError.storage }
            let result = try workspace.request(action, frame["options"] as? [String: Any] ?? [:])
            if let data = packet(["request": id, "result": result]) { write(data) }
        } catch {
            if let data = packet(["request": id, "error": error.localizedDescription]) { write(data) }
        }
    }
}

signal(SIGTERM, SIG_IGN)
let termination = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
termination.setEventHandler { stop() }
termination.resume()

if shared {
    // The editor transfers its locked directory descriptor through stdin.
    // Check identity before removing a stale socket, and never pass it to a CLI.
    var root = stat(), requested = stat()
    guard fstat(STDIN_FILENO, &root) == 0, lstat(arguments[1], &requested) == 0,
          requested.st_dev == root.st_dev, requested.st_ino == root.st_ino,
          flock(STDIN_FILENO, LOCK_EX | LOCK_NB) == 0,
          let socket = try? HubSocket(root: STDIN_FILENO), let server = try? socket.listenSocket() else { exit(1) }
    _ = fcntl(STDIN_FILENO, F_SETFD, FD_CLOEXEC)
    endpoint = socket
    let events = DispatchSource.makeReadSource(fileDescriptor: server.fileDescriptor, queue: .main)
    events.setEventHandler {
        while true {
            let fd = accept(server.fileDescriptor, nil, nil)
            guard fd >= 0 else { return }
            var pid: pid_t = 0
            var length = socklen_t(MemoryLayout.size(ofValue: pid))
            guard peers.count < 32, getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &length) == 0 else { close(fd); continue }
            let cli = HubSocket.trusted(fd, peer: pid, executable: "LightningTextAI")
            guard cli || HubSocket.trusted(fd, peer: pid, executable: "LightningText") else { close(fd); continue }
            _ = fcntl(fd, F_SETFL, 0)
            _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
            _ = fcntl(fd, F_SETNOSIGPIPE, 1)
            Peer(FileHandle(fileDescriptor: fd, closeOnDealloc: true), cli: cli).start()
        }
    }
    source = events
    events.resume()
    checkIdle(after: 5)
} else {
    Peer(.standardInput).start()
}
RunLoop.main.run()
