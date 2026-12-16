import Foundation
import Darwin

/// Keep the socket in the OS-provided private per-user directory. Device and
/// inode identify the profile regardless of path length or /var aliases.
struct HubSocket {
    let path: String
    private var address = sockaddr_un()

    init(root: Int32) throws {
        var info = stat()
        var temp = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        let count = confstr(_CS_DARWIN_USER_TEMP_DIR, &temp, temp.count)
        guard count > 0, count <= temp.count, fstat(root, &info) == 0,
              info.st_uid == getuid(), info.st_mode & S_IFMT == S_IFDIR else { throw CocoaError(.fileReadNoPermission) }
        path = String(cString: temp) + "lt-hub-\(info.st_dev)-\(info.st_ino).sock"
        let bytes = Array(path.utf8) + [0]
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { throw CocoaError(.fileReadInvalidFileName) }
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
    }

    static func trusted(_ fd: Int32, peer: pid_t, executable: String) -> Bool {
        var uid: uid_t = 0, group: gid_t = 0
        var name = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        guard getpeereid(fd, &uid, &group) == 0, uid == getuid(), peer > 0,
              proc_pidpath(peer, &name, UInt32(name.count)) > 0 else { return false }
        let process = URL(fileURLWithPath: String(cString: name))
        guard process.lastPathComponent == executable,
              proc_pidpath(getpid(), &name, UInt32(name.count)) > 0 else { return false }
        let folder = executable == "LightningText" ? "MacOS" : "Helpers"
        let expected = URL(fileURLWithPath: String(cString: name)).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent(folder).appendingPathComponent(executable)
        // Also allow identical installed copies, never a process matched only by name.
        return expected.path == process.path || FileManager.default.contentsEqual(atPath: expected.path, andPath: process.path)
    }

    private func create(server: Bool) throws -> FileHandle? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw CocoaError(.fileReadUnknown) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        _ = fcntl(fd, F_SETNOSIGPIPE, 1)
        var addr = address
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let result = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                server ? Darwin.bind(fd, $0, size) : Darwin.connect(fd, $0, size)
            }
        }
        if result == 0 { return handle }
        if !server && (errno == ENOENT || errno == ECONNREFUSED || errno == ECONNRESET) { return nil }
        throw CocoaError(.fileReadUnknown)
    }

    func client() throws -> FileHandle? { try create(server: false) }

    func listenSocket() throws -> FileHandle {
        // Only the lock holder can remove an endpoint left behind by a crash.
        var info = stat()
        if lstat(path, &info) == 0 {
            guard info.st_mode & S_IFMT == S_IFSOCK, info.st_uid == getuid(), unlink(path) == 0
                else { throw CocoaError(.fileWriteNoPermission) }
        }
        guard let server = try create(server: true), chmod(path, 0o600) == 0,
              listen(server.fileDescriptor, 16) == 0, fcntl(server.fileDescriptor, F_SETFL, O_NONBLOCK) == 0
        else { throw CocoaError(.fileWriteUnknown) }
        return server
    }

    static func read(_ handle: FileHandle, limit: Int, receive: (Data) -> Void) {
        var line = Data()
        var bytes = [UInt8](repeating: 0, count: 32768)
        while true {
            let count = Darwin.read(handle.fileDescriptor, &bytes, bytes.count)
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { return }
            var start = 0
            while start < count {
                let end = bytes[start..<count].firstIndex(of: 10) ?? count
                guard line.count + end - start <= limit else { return }
                line.append(contentsOf: bytes[start..<end])
                if end < count {
                    receive(line)
                    line = Data()
                }
                start = end + 1
            }
        }
    }
}
