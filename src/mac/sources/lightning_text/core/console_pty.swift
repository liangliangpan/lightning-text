import Foundation
import Darwin
import TerminalSpawn

enum ConsoleTarget: Equatable {
    case local(URL)
    case remote(SSHProfile, String)

    var label: String {
        switch self {
        case .local(let url): return url.path
        case .remote(let profile, let path): return profile.label + ":" + path
        }
    }
    var shortLabel: String {
        switch self {
        case .local(let url): return T("Local", "本地") + " · " + url.lastPathComponent
        case .remote(let profile, let path): return profile.label + " · " + (path as NSString).lastPathComponent
        }
    }
    var profile: SSHProfile? {
        if case .remote(let profile, _) = self { return profile }
        return nil
    }
    // Use the user's SSH config and keys. A failed connection must never
    // drop the user into a local shell with a remote title.
    var command: [String] {
        switch self {
        case .local:
            return ["/bin/zsh", "-i"]
        case .remote(let profile, let path):
            let quoted = "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
            return ["/usr/bin/ssh", "-tt"] + profile.arguments + ["--", profile.host,
                "cd " + quoted + " && exec \"$SHELL\" -i"]
        }
    }
}

final class ConsolePTY {
    private(set) var pid: pid_t = -1
    private var master: Int32 = -1
    private var tty: dev_t = -1
    private var source: DispatchSourceRead?
    private var writer: DispatchSourceWrite?
    private var pending = Data()
    var output: ((Data) -> Void)?
    var ended: (() -> Void)?

    init(_ target: ConsoleTarget, cols: Int, rows: Int, command: [String]? = nil) throws {
        var size = winsize(ws_row: UInt16(rows), ws_col: UInt16(cols), ws_xpixel: 0, ws_ypixel: 0)
        var cwd = "/"
        var environment = ProcessInfo.processInfo.environment
        environment["TERM"] = "xterm-256color"
        environment["TERM_PROGRAM"] = "LightningText"
        if case .local(let url) = target {
            cwd = url.path
            environment["PWD"] = url.path
            environment["SHELL"] = "/bin/zsh"
        }
        let args = command ?? target.command
        var argv = args.map { strdup($0) } + [nil]
        var env = environment.map { strdup($0.key + "=" + $0.value) } + [nil]
        defer { argv.forEach { free($0) }; env.forEach { free($0) } }
        let child = lt_spawn_terminal(&master, &tty, &size, cwd, &argv, &env)
        guard child > 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        _ = fcntl(master, F_SETFD, FD_CLOEXEC)
        _ = fcntl(master, F_SETFL, O_NONBLOCK)
        pid = child
        let input = DispatchSource.makeReadSource(fileDescriptor: master, queue: .main)
        input.setEventHandler { [weak self] in self?.drain() }
        let descriptor = master
        input.setCancelHandler { Darwin.close(descriptor) }
        source = input
        input.resume()
        // A blocked waitpid worker per idle tab would exhaust the thread pool.
        // Keep the exit source alive through close so the child is always reaped.
        let exit = DispatchSource.makeProcessSource(identifier: child, eventMask: .exit, queue: .main)
        exit.setEventHandler { [weak self] in
            exit.cancel()
            while waitpid(child, nil, WNOHANG) < 0 && errno == EINTR {}
            guard let self else { return }
            self.pid = -1
            self.drain()
            self.stop()
            self.ended?()
        }
        exit.resume()
    }
    deinit { stop() }

    func resize(cols: Int, rows: Int) {
        guard master >= 0 else { return }
        var size = winsize(ws_row: UInt16(rows), ws_col: UInt16(cols), ws_xpixel: 0, ws_ypixel: 0)
        _ = ioctl(master, TIOCSWINSZ, &size)
    }
    // Query zsh only on a local click, including after the user runs cd.
    var currentDirectory: URL? {
        guard pid > 1 else { return nil }
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout.size(ofValue: info))
        guard lt_proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: &info.pvi_cdir.vip_path) {
            String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
        return path.hasPrefix("/") ? URL(fileURLWithPath: path, isDirectory: true) : nil
    }

    // Inspect jobs only when leaving a session. Never poll idle shells.
    var hasJobs: Bool {
        guard pid > 1, master >= 0 else { return false }
        let foreground = tcgetpgrp(master)
        if foreground > 1 && foreground != pid { return true }
        var child: pid_t = 0
        return lt_proc_listchildpids(pid, &child, Int32(MemoryLayout<pid_t>.size)) > 0
    }
    func stop() {
        guard master >= 0 else { return }
        if pid > 1, getsid(pid) == pid { terminateSession(pid) }
        writer?.cancel()
        writer = nil
        if let source { source.cancel() } else { Darwin.close(master) }
        source = nil
        master = -1
        pid = -1
    }
    // Interactive shells give each pipeline its own process group. Look up
    // this PTY only on close and verify the session before signaling any PID.
    private func terminateSession(_ session: pid_t) {
        var members = [session]
        if tty != -1 {
            let dev = UInt32(bitPattern: tty)
            let bytes = lt_proc_listpids(UInt32(PROC_TTY_ONLY), dev, nil, 0)
            let stride = MemoryLayout<pid_t>.stride
            var ids = [pid_t](repeating: 0, count: max(32,Int(bytes)/stride+8))
            let n = ids.withUnsafeMutableBytes { lt_proc_listpids(UInt32(PROC_TTY_ONLY), dev, $0.baseAddress, Int32($0.count)) }
            for p in ids.prefix(max(0,Int(n)/stride)) where p > 1 && p != session && getsid(p) == session {
                members.append(p)
                Darwin.kill(p, SIGTERM)
            }
        }
        Darwin.kill(session, SIGHUP)
        // Give normal teardown a chance, then finish jobs that ignore HUP/TERM.
        DispatchQueue.main.asyncAfter(deadline: .now()+0.4) { [members] in
            for p in members where getsid(p) == session { Darwin.kill(p, SIGKILL) }
        }
    }
    private func drain() {
        guard master >= 0 else { return }
        var bytes = Data(count: 16384)
        let n = bytes.withUnsafeMutableBytes { Darwin.read(master, $0.baseAddress, $0.count) }
        if n > 0 {
            bytes.count = n
            output?(bytes)
        } else if n == 0 || (errno != EAGAIN && errno != EINTR) {
            stop()
        }
    }
    func send(_ text: String) {
        guard master >= 0, text.utf8.count + pending.count <= 1024 * 1024 else { return }
        pending.append(contentsOf: text.utf8)
        flush()
    }
    private func flush() {
        while !pending.isEmpty, master >= 0 {
            let n = pending.withUnsafeBytes { Darwin.write(master, $0.baseAddress, $0.count) }
            if n > 0 { pending.removeFirst(n); continue }
            if n < 0 && errno == EINTR { continue }
            if n < 0 && errno == EAGAIN && writer == nil {
                let event = DispatchSource.makeWriteSource(fileDescriptor: master, queue: .main)
                event.setEventHandler { [weak self] in self?.flush() }
                writer = event
                event.resume()
            }
            return
        }
        writer?.cancel()
        writer = nil
    }
}
