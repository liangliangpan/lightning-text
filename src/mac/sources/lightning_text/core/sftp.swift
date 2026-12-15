import AppKit
import CryptoKit
import Darwin

struct SSHProfile: Equatable {
    let host: String
    let port: String
    var label: String { port.isEmpty ? host : "\(host):\(port)" }

    var arguments: [String] {
        var args = ["-oBatchMode=yes", "-oStrictHostKeyChecking=yes", "-oConnectTimeout=10",
                    "-oLogLevel=ERROR", "-oClearAllForwardings=yes", "-oForwardAgent=no",
                    "-oControlMaster=no", "-oControlPath=none"]
        if !port.isEmpty { args += ["-p", port] }
        return args
    }
    init(_ host: String, port: String = "") throws {
        let parts = host.split(separator: "@", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), !(parts.count == 2 && parts[0].contains(":")),
              parts.allSatisfy({ !$0.isEmpty && $0.first != "-" }),
              host.utf8.count <= 255, host.allSatisfy({ $0.isLetter || $0.isNumber || "@-._:".contains($0) }),
              port.isEmpty || (UInt16(port) ?? 0) > 0 else {
            throw FileActionError(T("Enter an SSH alias or [user@]host and an optional port (1–65535).",
                                    "请输入 SSH 别名或 [用户名@]主机。端口可留空，范围为 1–65535。"))
        }
        self.host = host
        self.port = port
    }
}

// Only the serial connection queue touches the wire. Names are length-prefixed
// UTF-8 data, never shell commands or lines in an interactive sftp session.
private struct Packet {
    var data = Data()
    var index = 0
    static var malformed: FileActionError { FileActionError(T("Invalid SFTP response.", "SFTP 响应无效。")) }
    mutating func put(_ value: UInt32) {
        withUnsafeBytes(of: value.bigEndian) { data.append(contentsOf: $0) }
    }
    mutating func blob(_ bytes: Data) { put(UInt32(bytes.count)); data.append(bytes) }
    mutating func string(_ text: String) { blob(Data(text.utf8)) }
    mutating func number() throws -> UInt32 {
        guard index <= data.count - 4 else { throw Self.malformed }
        defer { index += 4 }
        return data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: index, as: UInt32.self).bigEndian }
    }
    mutating func bytes() throws -> Data {
        let count = Int(try number())
        guard count <= data.count - index else { throw Self.malformed }
        defer { index += count }
        return data.subdata(in: index..<(index+count))
    }
    mutating func attributes() throws -> SFTP.Attributes {
        let flags = try number()
        var info = SFTP.Attributes()
        if flags & 1 != 0 { info.size = try (UInt64(number()) << 32) | UInt64(number()) }
        if flags & 2 != 0 { info.owner = try number(); info.group = try number() }
        if flags & 4 != 0 { info.mode = try number() }
        if flags & 8 != 0 { _ = try number(); info.modified = try number() }
        if flags & 0x80000000 != 0 {
            for _ in 0..<(try number()) { _ = try bytes(); _ = try bytes() }
        }
        return info
    }
}

final class SFTP {
    struct Attributes: Equatable {
        var size: UInt64?
        var mode: UInt32 = 0
        var owner: UInt32?
        var group: UInt32?
        var modified: UInt32?
        var directory: Bool { mode & 0o170000 == 0o040000 }
        var regular: Bool { mode & 0o170000 == 0o100000 }
    }
    static let editLimit = 16 * 1024 * 1024
    static var changed: FileActionError {
        FileActionError(T("The remote file changed. Your edits are still open. Save a local copy before reopening the remote file.",
                          "远程文件已变化，编辑内容已保留。请先另存本地副本，再重新打开远程文件。"))
    }
    static var tooLarge: FileActionError {
        FileActionError(T("Remote editing supports text files up to 16 MiB. Use Monitor from End for large logs.",
                          "远程编辑支持最大 16 MiB 的文本文件。大日志可使用“从尾部监控”。"))
    }

    private let process = Process()
    private let input = Pipe(), output = Pipe(), errors = Pipe()
    private var seq: UInt32 = 0
    private var atomicRename = false
    private(set) var usable = true
    var connected: Bool { usable && process.isRunning }
    private struct Status: LocalizedError {
        let code: UInt32
        let text: String
        var errorDescription: String? { "SFTP (\(code))  " + text }
    }
    private enum Code: UInt8 {
        case open = 3, close, read, write, lstat, fstat, setstat, fsetstat, opendir, readdir, remove, mkdir, rmdir, realpath
        case rename = 18, status = 101, handle, data, name, attrs, extended = 200
    }

    init(_ profile: SSHProfile, configure: ((Process) -> Void)? = nil) throws {
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        process.arguments = ["-T"] + profile.arguments + ["-s", "--", profile.host, "sftp"]
        configure?(process)
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        try process.run()
        let fd = input.fileHandleForWriting.fileDescriptor
        _ = fcntl(fd, F_SETNOSIGPIPE, 1)
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        do {
            try send(Data([0,0,0,5,1,0,0,0,3]))
            var version = try receive()
            guard version.data.first == 2, try version.number() == 3 else { throw Packet.malformed }
            while version.index < version.data.count {
                let name = try version.bytes(), value = try version.bytes()
                if name == Data("posix-rename@openssh.com".utf8) && value == Data("1".utf8) { atomicRename = true }
            }
        } catch {
            stop()
            var p = pollfd(fd: errors.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
            var detail = ""
            if poll(&p, 1, 150) > 0, let msg = try? errors.fileHandleForReading.read(upToCount: 1024) {
                detail = String(decoding: msg, as: UTF8.self)
            }
            throw FileActionError(detail + T("Check the host, key and SSH configuration. Verify a new host in Terminal first.",
                                             "请检查主机、密钥及 SSH 配置。首次连接请先在终端核对主机指纹。"))
        }
    }
    deinit { stop() }
    func stop() {
        usable = false
        if process.isRunning { process.terminate() }
        try? input.fileHandleForWriting.close()
    }

    private func transfer(_ fd: Int32, _ buffer: UnsafeMutableRawBufferPointer, writing: Bool) throws {
        var p = pollfd(fd: fd, events: Int16(writing ? POLLOUT : POLLIN), revents: 0)
        var pos = 0
        while pos < buffer.count {
            let wait = poll(&p, 1, 20_000)
            if wait < 0 && errno == EINTR { continue }
            if wait > 0 {
                let address = buffer.baseAddress! + pos
                let n = writing ? Darwin.write(fd, address, buffer.count-pos) : Darwin.read(fd, address, buffer.count-pos)
                if n > 0 { pos += n; continue }
                if n < 0 && (errno == EINTR || errno == EAGAIN) { continue }
            }
            stop()
            throw FileActionError(T("SSH disconnected or timed out. Reconnect to retry.", "SSH 连接中断或超时，请重新连接后重试。"))
        }
    }

    private func send(_ data: Data) throws {
        try data.withUnsafeBytes {
            try transfer(input.fileHandleForWriting.fileDescriptor, UnsafeMutableRawBufferPointer(mutating: $0), writing: true)
        }
    }
    private func receive() throws -> Packet {
        let fd = output.fileHandleForReading.fileDescriptor
        var length: UInt32 = 0
        try withUnsafeMutableBytes(of: &length) { try transfer(fd, $0, writing: false) }
        let count = Int(length.bigEndian)
        guard (5...1_048_576).contains(count) else { stop(); throw Packet.malformed }
        var body = Data(count: count)
        try body.withUnsafeMutableBytes { try transfer(fd, $0, writing: false) }
        return Packet(data: body, index: 1)
    }
    private func request(_ code: Code, _ body: (inout Packet) -> Void) throws -> UInt32 {
        seq &+= 1
        var p = Packet()
        p.put(0); p.data.append(code.rawValue); p.put(seq)
        body(&p)
        let length = UInt32(p.data.count-4).bigEndian
        withUnsafeBytes(of: length) { p.data.replaceSubrange(0..<4, with: $0) }
        try send(p.data)
        return seq
    }
    private func reply(_ expected: Code, eof: Bool = false) throws -> (UInt32,Packet) {
        var p = try receive()
        let id = try p.number()
        if p.data.first == Code.status.rawValue {
            let status = try p.number()
            if eof && status == 1 { return (id, Packet()) }
            guard status == 0 && expected == .status else {
                let text = String(decoding: try p.bytes(), as: UTF8.self)
                throw Status(code: status, text: String(text.prefix(256)))
            }
        } else if p.data.first != expected.rawValue { stop(); throw Packet.malformed }
        return (id,p)
    }
    @discardableResult
    private func call(_ code: Code, _ expected: Code = .status, eof: Bool = false,
                      _ body: (inout Packet) -> Void) throws -> Packet {
        let id = try request(code, body)
        let (response, packet) = try reply(expected, eof: eof)
        guard id == response else { stop(); throw Packet.malformed }
        return packet
    }

    func resolve(_ path: String) throws -> String {
        var p = try call(.realpath, .name) { $0.string(path) }
        guard try p.number() == 1, let text = String(data: try p.bytes(), encoding: .utf8),
              text.hasPrefix("/"), !text.utf8.contains(0) else { throw Packet.malformed }
        return text
    }
    func info(_ path: String) throws -> Attributes {
        var p = try call(.lstat, .attrs) { $0.string(path) }
        return try p.attributes()
    }
    private func close(_ handle: Data) throws {
        try call(.close) { $0.blob(handle) }
    }
    func list(_ folder: URL) throws -> [URL] {
        var p = try call(.opendir, .handle) { $0.string(folder.path) }
        let h = try p.bytes()
        defer { if usable { _ = try? close(h) } }
        var dirs = [URL](), files = [URL]()
        while true {
            var block = try call(.readdir, .name, eof: true) { $0.blob(h) }
            if block.data.isEmpty { break }
            let count = try block.number()
            guard count > 0 else { throw Packet.malformed }
            for _ in 0..<count {
                let raw = try block.bytes()
                _ = try block.bytes()
                let attrs = try block.attributes()
                guard attrs.directory || attrs.regular, let name = String(data: raw, encoding: .utf8),
                      Self.validName(name) else { continue }
                let child = folder.appendingPathComponent(name, isDirectory: attrs.directory)
                if attrs.directory { dirs.append(child) } else { files.append(child) }
            }
        }
        return dirs.sorted { $0.path < $1.path } + files.sorted { $0.path < $1.path }
    }
    static func validName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.utf8.contains(47) && !name.utf8.contains(0)
    }
}

extension SFTP {
    func create(_ url: URL) throws {
        if url.hasDirectoryPath {
            try call(.mkdir) { $0.string(url.path); $0.put(0) }
        } else {
            let h = try newFile(url.path)
            try close(h)
        }
    }
    func remove(_ url: URL) throws {
        try call(url.hasDirectoryPath ? .rmdir : .remove) { $0.string(url.path) }
    }
    func rename(_ url: URL, to target: URL) throws {
        try call(.rename) { $0.string(url.path); $0.string(target.path) }
    }
    private func newFile(_ path: String, permissions: UInt32 = 0o600) throws -> Data {
        var p = try call(.open, .handle) {
            $0.string(path); $0.put(2 | 8 | 32) // WRITE | CREAT | EXCL
            $0.put(4); $0.put(permissions)
        }
        return try p.bytes()
    }
    func reading<R>(_ path: String, _ body: (Data, UInt64) throws -> R) throws -> R {
        guard try info(path).regular else { throw Self.changed }
        var p = try call(.open, .handle) { $0.string(path); $0.put(1); $0.put(0) }
        let h = try p.bytes()
        defer { if usable { _ = try? close(h) } }
        var meta = try call(.fstat, .attrs) { $0.blob(h) }
        let attrs = try meta.attributes()
        guard attrs.regular, let size = attrs.size else { throw Self.changed }
        return try body(h, size)
    }

    // Bound the number of outstanding requests while hiding network latency.
    // Drain the whole batch on a server error before reusing this connection.
    private func stream(_ h: Data, offset: UInt64, count: Int, source: Data?) throws -> Data {
        let write = source != nil
        var result = Data(count: write ? 0 : count)
        var cursor = 0
        while cursor < count {
            var outstanding = [UInt32: Range<Int>]()
            while cursor < count && outstanding.count < 16 {
                let end = min(cursor + 32768, count)
                let at = offset + UInt64(cursor)
                let id = try request(write ? .write : .read) {
                    $0.blob(h); $0.put(UInt32(at >> 32)); $0.put(UInt32(truncatingIfNeeded: at))
                    if let source { $0.blob(source[cursor..<end]) }
                    else { $0.put(UInt32(end-cursor)) }
                }
                outstanding[id] = cursor..<end
                cursor = end
            }
            var failure: Error?
            for _ in 0..<outstanding.count {
                do {
                    let (id, packet) = try reply(write ? .status : .data)
                    guard let range = outstanding.removeValue(forKey: id) else { stop(); throw Packet.malformed }
                    if !write {
                        var p = packet
                        let bytes = try p.bytes()
                        guard bytes.count == range.count else { throw Self.changed }
                        result.replaceSubrange(range, with: bytes)
                    }
                } catch {
                    if !usable { throw error }
                    failure = error
                }
            }
            if let failure { throw failure }
        }
        return result
    }
    func read(_ handle: Data, offset: UInt64, count: Int) throws -> Data {
        try stream(handle, offset: offset, count: count, source: nil)
    }
    func load(_ url: URL) throws -> Data {
        try reading(url.path) { handle, size in
            guard size <= Self.editLimit else { throw Self.tooLarge }
            return try read(handle, offset: 0, count: Int(size))
        }
    }
    func save(_ bytes: Data, to url: URL, expecting digest: Data) throws {
        guard bytes.count <= Self.editLimit else { throw Self.tooLarge }
        guard atomicRename else {
            throw FileActionError(T("This server does not support atomic replacement. Use Save As for a local copy.",
                                    "服务器不支持原子替换。请用“另存为”保存本地副本。"))
        }
        let attrs = try info(url.path)
        guard attrs.regular, attrs.mode & 0o222 != 0, attrs.mode & 0o7000 == 0 else {
            throw FileActionError(T("This file cannot be safely replaced.", "无法安全替换此文件。"))
        }
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".lt-" + UUID().uuidString)
        let h = try newFile(tmp.path)
        var closed = false
        do {
            _ = try stream(h, offset: 0, count: bytes.count, source: bytes)
            var meta = try call(.fstat, .attrs) { $0.blob(h) }
            let temp = try meta.attributes()
            guard temp.owner == attrs.owner, temp.group == attrs.group else {
                throw FileActionError(T("Replacement would change ownership. Save a local copy instead.", "替换会改变文件属主或属组，请先另存本地副本。"))
            }
            try call(.fsetstat) { $0.blob(h); $0.put(4); $0.put(attrs.mode & 0o777) }
            closed = true
            try close(h)
            // A v3 modification timestamp alone misses same-second rewrites.
            let current = try reading(url.path) { handle, size -> SHA256.Digest in
                guard size <= Self.editLimit else { throw Self.changed }
                var hash = SHA256(), offset: UInt64 = 0
                while offset < size {
                    let count = Int(min(512 * 1024, size-offset))
                    hash.update(data: try read(handle, offset: offset, count: count))
                    offset += UInt64(count)
                }
                return hash.finalize()
            }
            guard Data(current) == digest, try info(url.path) == attrs else { throw Self.changed }
            try call(.extended) { $0.string("posix-rename@openssh.com"); $0.string(tmp.path); $0.string(url.path) }
        } catch {
            if usable {
                if !closed { try? close(h) }
                try? remove(tmp)
            }
            throw error
        }
    }
}


// Each window has one lazy transport. Log monitors and editor requests share
// the queue, so a socket never has two readers, including during reconnects.
final class SSHSession {
    let profile: SSHProfile
    private let configure: ((Process) -> Void)?
    private let queue = DispatchQueue(label: "LightningText.SFTP", qos: .userInitiated)
    private var client: SFTP?
    private var closed = false

    init(_ profile: SSHProfile, configure: ((Process) -> Void)? = nil) {
        self.profile = profile
        self.configure = configure
    }
    func disconnect() {
        queue.async { [self] in
            closed = true
            client?.stop()
            client = nil
        }
    }
    func transferClient() throws -> SFTP { try SFTP(profile, configure: configure) }
    func sync<R>(_ work: (SFTP) throws -> R) throws -> R {
        try queue.sync { try run(work) }
    }
    private func run<R>(_ work: (SFTP) throws -> R) throws -> R {
        guard !closed else { throw CancellationError() }
        if client?.connected != true { client = try transferClient() }
        return try work(client!)
    }
    func submit<R>(_ work: @escaping (SFTP) throws -> R, done: @escaping (Result<R,Error>) -> Void) {
        queue.async { [self] in
            let result = Result { try run(work) }
            RunLoop.main.perform(inModes: [.default, .modalPanel]) { done(result) }
            CFRunLoopWakeUp(CFRunLoopGetMain())
        }
    }
}

struct RemoteFile {
    let profile: SSHProfile
    var url: URL
    var digest: Data
    var title: String { url.lastPathComponent + " — SSH · " + profile.label }
    var location: String { profile.label + ":" + url.path }
}


extension SFTP {
    func requireUnused(_ url: URL) throws {
        do { _ = try info(url.path) }
        catch let error as Status where error.code == 2 { return }
        throw FileActionError(T("Already exists. Nothing was overwritten.", "远端存在同名项目，未覆盖。") + "\n" + url.path)
    }
    func makePrivateFolder(_ url: URL) throws {
        try call(.mkdir) { $0.string(url.path); $0.put(4); $0.put(0o700) }
    }
    func upload(_ source: URL, to destination: URL, size: Int64,
                progress: (Int) throws -> Void) throws {
        let fd = Darwin.open(source.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw CocoaError(.fileReadUnknown) }
        defer { Darwin.close(fd) }
        var before = stat()
        guard fstat(fd, &before) == 0, before.st_mode & S_IFMT == S_IFREG,
              before.st_size == size else { throw CocoaError(.fileReadUnknown) }
        let h = try newFile(destination.path, permissions: before.st_mode & 0o111 != 0 ? 0o700 : 0o600)
        do {
            var offset: Int64 = 0
            // Reuse a fixed buffer, including when the file spans many GiB.
            var bytes = Data(count: Int(min(size, 512 * 1024)))
            while offset < size {
                let wanted = Int(min(size-offset, Int64(bytes.count)))
                let n = bytes.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, wanted) }
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw CocoaError(.fileReadUnknown) }
                try autoreleasepool {
                    _ = try stream(h, offset: UInt64(offset), count: n, source: bytes)
                }
                offset += Int64(n)
                try progress(n)
            }
            var after = stat()
            guard fstat(fd, &after) == 0, after.st_size == size,
                  after.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec,
                  after.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec else {
                throw FileActionError(T("Local file changed during upload.", "上传期间本地文件发生变化。") + "\n" + source.path)
            }
        } catch {
            if usable { try? close(h); try? remove(destination) }
            throw error
        }
        do { try close(h) }
        catch { if usable { try? remove(destination) }; throw error }
    }
}
