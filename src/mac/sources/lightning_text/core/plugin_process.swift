import Foundation

/// Shared pipe handling for the sandboxed fixed actions and user-approved
/// host CLIs. Each request owns exactly one process and its output budget.
final class PluginProcess {
    private let lock = NSLock()
    private var cancelled = false
    private var running: Process?
    private var stdout = Data(), stderr = Data(), overflow = false

    func start(_ job: Process, input: String, reply: @escaping ([String: Any]) -> Void) {
        let stdin = Pipe(), out = Pipe(), err = Pipe()
        job.standardInput = stdin
        job.standardOutput = out
        job.standardError = err
        lock.lock()
        if cancelled { lock.unlock(); reply(["error":"CANCELLED"]); return }
        lock.unlock()
        do { try job.run() } catch { reply(["error":"TOOL_UNAVAILABLE"]); return }
        lock.lock()
        running = job
        let stop = cancelled
        lock.unlock()
        if stop { cancel() }
        let group = DispatchGroup()
        for (pipe, isError) in [(out, false), (err, true)] {
            DispatchQueue.global().async(group: group) { [self] in
                let file = pipe.fileHandleForReading
                defer { try? file.close() }
                while let chunk = try? file.read(upToCount: 32768), !chunk.isEmpty {
                    lock.lock()
                    if chunk.count > PluginLimits.response - stdout.count - stderr.count {
                        overflow = true
                        lock.unlock()
                        cancel()
                        break
                    }
                    if isError { stderr.append(chunk) } else { stdout.append(chunk) }
                    lock.unlock()
                }
            }
        }
        DispatchQueue.global().async {
            let file = stdin.fileHandleForWriting
            _ = fcntl(file.fileDescriptor, F_SETNOSIGPIPE, 1)
            try? file.write(contentsOf: Data(input.utf8))
            try? file.close()
        }
        DispatchQueue.global().async { [self] in
            job.waitUntilExit()
            group.wait()
            lock.lock()
            running = nil
            lock.unlock()
            if overflow { reply(["error":"RESPONSE_TOO_LARGE"]); return }
            reply(["exitCode":Int(job.terminationStatus), "stdout":String(decoding:stdout, as:UTF8.self),
                   "stderr":String(decoding:stderr, as:UTF8.self)])
        }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let job = running
        lock.unlock()
        guard let job, job.isRunning else { return }
        job.terminate()
        DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
            if job.isRunning { kill(job.processIdentifier, SIGKILL) }
        }
    }
}
