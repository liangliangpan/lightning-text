import Foundation
import Darwin
import TerminalSpawn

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

    static func trusted(_ fd: Int32, peer: pid_t) -> Bool {
        var uid: uid_t = 0, group: gid_t = 0
        var name = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        guard getpeereid(fd, &uid, &group) == 0, uid == getuid(), peer > 0,
              lt_proc_pidpath(peer, &name, UInt32(name.count)) > 0 else { return false }
        let process = URL(fileURLWithPath: String(cString: name))
        guard process.lastPathComponent == "LightningTextAI",
              lt_proc_pidpath(getpid(), &name, UInt32(name.count)) > 0 else { return false }
        let expected = URL(fileURLWithPath: String(cString: name)).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Helpers/LightningTextAI")
        // Also allow identical installed copies, never a process matched only by name.
        return expected.path == process.path || FileManager.default.contentsEqual(atPath: expected.path, andPath: process.path)
    }

    func client() throws -> FileHandle? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw CocoaError(.fileReadUnknown) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        _ = fcntl(fd, F_SETNOSIGPIPE, 1)
        var addr = address
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let result = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, size)
            }
        }
        if result == 0 { return handle }
        if errno == ENOENT || errno == ECONNREFUSED || errno == ECONNRESET { return nil }
        throw CocoaError(.fileReadUnknown)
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
