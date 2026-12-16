import Foundation

// Only the host owns these pipes. A broken connection ends the helper and its child processes.
signal(SIGPIPE, SIG_IGN)
guard CommandLine.arguments.count == 2 else { exit(2) }
private var workspace: AIWorkspace?
private var stopping = false

private func stop(_ code: Int32 = 0) {
    guard !stopping else { return }
    stopping = true
    workspace?.shutdown()
    workspace = nil
    exit(code)
}

@Sendable private func writeReply(_ object: [String: Any]) {
    guard !stopping else { return }
    do {
        var line = try JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes])
        if line.count > 8 * 1024 * 1024 {
            if let id = object["request"] as? String {
                writeReply(["request": id, "error": WorkspaceError.limit.rawValue])
            }
            return
        }
        line.append(10)
        try FileHandle.standardOutput.write(contentsOf: line)
    } catch { stop(1) }
}

private func handle(_ line: Data) {
    guard let frame = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
          let id = frame["request"] as? String, id.utf8.count <= 128,
          let action = frame["action"] as? String else { return }
    if action == "shutdown" {
        writeReply(["request": id, "result": [String: String]()])
        stop()
        return
    }
    do {
        // A disabled/re-enabled plug-in can briefly overlap the previous helper's shutdown.
        // Retry opening on the next call if its exclusive SQLite lock was still held.
        if workspace == nil {
            workspace = try? AIWorkspace(directory: CommandLine.arguments[1]) { writeReply(["event": $0]) }
        }
        guard let workspace else { throw WorkspaceError.storage }
        let result = try workspace.request(action, frame["options"] as? [String: Any] ?? [:])
        writeReply(["request": id, "result": result])
    } catch {
        writeReply(["request": id, "error": error.localizedDescription])
    }
}

signal(SIGTERM, SIG_IGN)
let termination = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
termination.setEventHandler { stop() }
termination.resume()

DispatchQueue.global().async {
    var line = Data()
    while true {
        let input = autoreleasepool { FileHandle.standardInput.availableData }
        if input.isEmpty { break }
        var index = input.startIndex
        while index < input.endIndex {
            let end = input[index...].firstIndex(of: 10) ?? input.endIndex
            line.append(input[index..<end])
            guard line.count <= 4 * 1024 * 1024 else {
                DispatchQueue.main.async { stop(2) }
                return
            }
            if end < input.endIndex {
                // Limit queued requests and preserve their order even during long history searches.
                DispatchQueue.main.sync { autoreleasepool { handle(line) } }
                line.removeAll(keepingCapacity: false)
            }
            index = end + 1
        }
    }
    DispatchQueue.main.async { stop() }
}

RunLoop.main.run()
