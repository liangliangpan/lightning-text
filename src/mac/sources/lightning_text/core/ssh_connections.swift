import Foundation

struct SSHConnection: Codable, Equatable {
    let host: String
    let port: String
    let path: String
    let name: String
    let pinned: Bool

    var label: String { port.isEmpty ? host : "\(host):\(port)" }
    var title: String { name.isEmpty ? label : name }
    func matches(_ other: Self) -> Bool { host == other.host && port == other.port && path == other.path }

    init(_ profile: SSHProfile, path: String, name: String = "", pinned: Bool = false) throws {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard path.utf8.count <= 4096, name.count <= 80,
              path.rangeOfCharacter(from: .controlCharacters) == nil,
              name.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw FileActionError(T("Check the name and folder path.", "请检查连接名称和目录路径。"))
        }
        host = profile.host
        port = profile.port
        var folder = path.isEmpty || path == "." ? "~" : path
        while folder.count > 1, folder.hasSuffix("/") { folder.removeLast() }
        self.path = folder
        self.name = name
        self.pinned = pinned
    }
}

/// Read only on demand. Re-read before changing the list so two open windows
/// can save different connections without replacing each other's history.
struct SSHConnections {
    var url = AppPaths.current.root.appendingPathComponent("SSHConnections.json")

    func load() throws -> [SSHConnection] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let entries = try JSONDecoder().decode([SSHConnection].self, from: Data(contentsOf: url))
        return try entries.map {
            try SSHConnection(SSHProfile($0.host, port: $0.port), path: $0.path, name: $0.name, pinned: $0.pinned)
        }
    }

    @discardableResult func update(_ item: SSHConnection, remove: Bool = false) throws -> [SSHConnection] {
        var entries = try load().filter { !$0.matches(item) }
        if !remove { entries.insert(item, at: 0) }
        entries = entries.filter(\.pinned) + entries.lazy.filter { !$0.pinned }.prefix(12)
        let fm = FileManager.default, directory = url.deletingLastPathComponent()
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let tmp = directory.appendingPathComponent(".ssh-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: tmp) }
        guard fm.createFile(atPath: tmp.path, contents: try JSONEncoder().encode(entries), attributes: [.posixPermissions: 0o600]),
              rename(tmp.path, url.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        return entries
    }
}
