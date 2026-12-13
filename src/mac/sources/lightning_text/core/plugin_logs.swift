import Foundation
import Darwin

/// One serial writer per library. No directory, timer or open file is needed
/// until a plug-in explicitly logs something. All tabs share the same budget.
final class PluginLogs {
    static let fileLimit = 1024 * 1024
    static let lineLimit = 16 * 1024
    private let root: URL
    private let queue = DispatchQueue(label: "LightningText.PluginLogs", qos: .utility)
    private lazy var clock: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private var pending = 0
    private var rates: [String: (start: TimeInterval, count: Int)] = [:]

    init(root: URL) { self.root = root }

    func file(for plugin: InstalledPlugin) -> URL {
        root.appendingPathComponent("logs/plugins/\(plugin.id)/plugin.log")
    }

    /// The WebView supplies no file name, identity, version or timestamp.
    /// Main-thread admission bounds memory before work reaches the I/O queue.
    func record(_ request: [String: Any], from plugin: InstalledPlugin, completion: @escaping (Bool) -> Void) {
        guard let level = request["level"] as? String, ["debug", "info", "warn", "error"].contains(level),
              let message = request["message"] as? String, !message.isEmpty,
              let context = request["context"] as? String,
              message.utf8.count + context.utf8.count <= Self.lineLimit, pending < 128 else {
            completion(false)
            return
        }
        let id = plugin.id, version = plugin.manifest.version
        let now = ProcessInfo.processInfo.systemUptime
        var rate = rates[id] ?? (now, 0)
        if now - rate.start >= 1 { rate = (now, 0) }
        guard rate.count < 100 else { completion(false); return }
        rates[id] = (rate.start, rate.count + 1)
        pending += 1
        let date = Date()
        queue.async { [self] in
            let success: Bool
            do {
                var entry: [String: Any] = ["time": clock.string(from: date), "level": level,
                                            "version": version, "message": message]
                if !context.isEmpty {
                    entry["context"] = try JSONSerialization.jsonObject(with: Data(context.utf8), options: .fragmentsAllowed)
                }
                var line = try JSONSerialization.data(withJSONObject: entry, options: [.withoutEscapingSlashes, .sortedKeys])
                line.append(10)
                guard line.count <= Self.lineLimit else { throw PluginError.unsafe }
                try append(line, id: id)
                success = true
            } catch { success = false }
            DispatchQueue.main.async { [self] in
                pending -= 1
                completion(success)
            }
        }
    }

    private func append(_ line: Data, id: String) throws {
        // The manifest already requires a reverse-domain ID. Keep filesystem
        // operations relative to directory descriptors and never follow links.
        guard !id.isEmpty, id != ".", id != "..", !id.contains("/"), !id.contains("\0") else { throw PluginError.unsafe }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        var directory = open(root.path, flags)
        guard directory >= 0 else { throw PluginError.unsafe }
        defer { close(directory) }
        for part in ["logs", "plugins", id] {
            guard mkdirat(directory, part, 0o700) == 0 || errno == EEXIST else { throw PluginError.unsafe }
            let next = openat(directory, part, flags)
            guard next >= 0 else { throw PluginError.unsafe }
            close(directory)
            directory = next
        }
        func current() throws -> Int32 {
            let fd = openat(directory, "plugin.log", O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, 0o600)
            guard fd >= 0 else { throw PluginError.unsafe }
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else {
                close(fd)
                throw PluginError.unsafe
            }
            return fd
        }
        var handle = try FileHandle(fileDescriptor: current(), closeOnDealloc: true)
        if try handle.seekToEnd() + UInt64(line.count) > UInt64(Self.fileLimit) {
            try handle.close()
            if renameat(directory, "plugin.1.log", directory, "plugin.2.log") != 0 && errno != ENOENT {
                throw PluginError.unsafe
            }
            guard renameat(directory, "plugin.log", directory, "plugin.1.log") == 0 else { throw PluginError.unsafe }
            handle = try FileHandle(fileDescriptor: current(), closeOnDealloc: true)
        }
        try handle.write(contentsOf: line)
        try handle.close()
    }
}
