import Foundation

/// One worker and an independent SFTP process per active upload. Keep only
/// relative names and sizes, never the contents of a directory in memory.
final class FolderUpload {
    struct Progress {
        var files = 0, completed = 0, skipped = 0
        var bytes: Int64 = 0, sent: Int64 = 0
    }
    private struct Entry {
        let path: String
        let size: Int64? // nil for a directory
    }
    private let cancellation = DispatchWorkItem {}
    var cancelled: Bool { cancellation.isCancelled }
    func cancel() { cancellation.cancel() }
    private func check() throws { if cancelled { throw CancellationError() } }

    func run(_ source: URL, into parent: URL, session: SSHSession,
             report: (Progress) -> Void) throws -> Progress {
        try check()
        let name = source.lastPathComponent
        guard source.isFileURL, parent.hasDirectoryPath, SFTP.validName(name) else { throw CocoaError(.fileReadInvalidFileName) }
        let dest = parent.appendingPathComponent(name, isDirectory: true)
        let server = try session.transferClient()
        defer { server.stop() }
        try server.requireUnused(dest)
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey]
        var failure: Error?
        let root = source.resolvingSymlinksInPath()
        guard try root.resourceValues(forKeys: keys).isDirectory == true,
              let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys),
                  errorHandler: { _, error in failure = error; return false }) else { throw CocoaError(.fileReadUnknown) }
        var entries = [Entry](), progress = Progress()
        while let url = walk.nextObject() as? URL {
            try check()
            try autoreleasepool {
                let attr = try url.resourceValues(forKeys: keys)
                if attr.isSymbolicLink == true || (attr.isDirectory != true && attr.isRegularFile != true) {
                    // The enumerator does not follow symbolic links. Calling
                    // skipDescendants on a non-directory can skip its sibling.
                    if attr.isDirectory == true { walk.skipDescendants() }
                    progress.skipped += 1
                    return
                }
                let path = url.pathComponents.suffix(walk.level).joined(separator: "/")
                var size: Int64?
                if attr.isRegularFile == true {
                    guard let length = attr.fileSize else { throw CocoaError(.fileReadUnknown) }
                    size = Int64(length)
                    progress.files += 1
                    progress.bytes += Int64(length)
                }
                entries.append(Entry(path: path, size: size))
            }
        }
        if let failure { throw failure }
        try check()
        report(progress)
        let temporary = parent.appendingPathComponent(".lt-upload-" + UUID().uuidString, isDirectory: true)
        try server.makePrivateFolder(temporary)
        var created = 0
        var last = ProcessInfo.processInfo.systemUptime
        func notify() throws {
            try check()
            let now = ProcessInfo.processInfo.systemUptime
            if now-last >= 0.12 { report(progress); last = now }
        }
        do {
            for entry in entries {
                try check()
                try autoreleasepool {
                    let target = temporary.appendingPathComponent(entry.path, isDirectory: entry.size == nil)
                    if let size = entry.size {
                        try server.upload(root.appendingPathComponent(entry.path), to: target, size: size) { count in
                            progress.sent += Int64(count)
                            try notify()
                        }
                        progress.completed += 1
                    } else { try server.makePrivateFolder(target) }
                    created += 1
                    try notify()
                }
            }
            report(progress)
            try server.requireUnused(dest)
            try check()
            // Publish only a complete tree. Never merge into an existing folder.
            try server.rename(temporary, to: dest)
            return progress
        } catch {
            // Remove only the entries we created, children before parents.
            if server.usable {
                for entry in entries.prefix(created).reversed() {
                    try? server.remove(temporary.appendingPathComponent(entry.path, isDirectory: entry.size == nil))
                    if !server.usable { break }
                }
            }
            guard server.usable, (try? server.remove(temporary)) != nil else {
                throw FileActionError(error.localizedDescription + "\n" +
                    T("Could not verify cleanup. Check the temporary folder on the server.",
                      "未能确认清理结果，请检查服务器上的临时目录。") + "\n" + temporary.path)
            }
            throw error
        }
    }
}
