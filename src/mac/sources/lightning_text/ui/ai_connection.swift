import Foundation
import Darwin

/// One client per editor process. Connect and write only on the serial writer.
/// The first client passes the locked directory descriptor to the helper. The
/// kernel keeps the lock until the helper exits, even if that editor quits.
final class AIConnection {
    private let directory: URL
    private(set) var stream: FileHandle?
    private(set) var pid: pid_t = 0

    init(directory: URL) { self.directory = directory }

    func connect() throws -> FileHandle {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let root = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard root >= 0 else { throw CocoaError(.fileReadNoPermission) }
        let lock = FileHandle(fileDescriptor: root, closeOnDealloc: true)
        defer { try? lock.close() }
        let endpoint = try HubSocket(root: root)
        var launched = false
        for _ in 0..<150 {
            if !launched && flock(root, LOCK_EX | LOCK_NB) == 0 {
                let process = Process()
                process.executableURL = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/LightningTextAI")
                process.arguments = [directory.path, "--serve"]
                process.standardInput = lock
                process.standardOutput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice
                try process.run()
                launched = true
            }
            if let handle = try endpoint.client() {
                var peer: pid_t = 0
                var size = socklen_t(MemoryLayout.size(ofValue: peer))
                guard getsockopt(handle.fileDescriptor, SOL_LOCAL, LOCAL_PEERPID, &peer, &size) == 0,
                      HubSocket.trusted(handle.fileDescriptor, peer: peer, executable: "LightningTextAI") else {
                    throw CocoaError(.fileReadNoPermission)
                }
                stream = handle
                pid = peer
                return handle
            }
            usleep(20_000)
        }
        throw CocoaError(.fileReadUnknown)
    }

    func disconnect() {
        if let stream { shutdown(stream.fileDescriptor, SHUT_WR) }
    }
}
