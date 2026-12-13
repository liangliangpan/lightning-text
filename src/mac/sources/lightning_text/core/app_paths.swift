import Foundation

struct AppPaths {
    static let current = AppPaths(home: FileManager.default.homeDirectoryForCurrentUser)
    let home: URL
    var root: URL { home.appendingPathComponent(".lightning-text", isDirectory: true) }
    var preferences: URL { root.appendingPathComponent("Preferences.json") }
    var session: URL { root.appendingPathComponent("session.json") }
    var plugins: URL { root.appendingPathComponent("plugins", isDirectory: true) }

    /// Called before the first read of settings. Keep source files for rollback.
    /// A completed migration must never resurrect a discarded session.
    func prepare() throws {
        let fm = FileManager.default
        let marker = root.appendingPathComponent(".migration-v1")
        if fm.fileExists(atPath: marker.path) { return }
        try fm.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let previous = home.appendingPathComponent(".sublime-lite", isDirectory: true)
        let oldest = home.appendingPathComponent("Library/Application Support/SublimeLite")
        func migrate(from old: URL, _ names: [String], to target: URL, directory: Bool = false) throws {
            guard !fm.fileExists(atPath: target.path) else { return }
            for name in names {
                let source = old.appendingPathComponent(name)
                guard fm.fileExists(atPath: source.path) else { continue }
                let staging = root.appendingPathComponent(".import-\(UUID().uuidString)")
                defer { try? fm.removeItem(at: staging) }
                let values = try source.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey])
                guard (directory ? values.isDirectory : values.isRegularFile) == true else {
                    throw CocoaError(.fileReadInvalidFileName)
                }
                try fm.copyItem(at: source, to: staging)
                try fm.setAttributes([.posixPermissions: directory ? 0o700 : 0o600], ofItemAtPath: staging.path)
                try fm.moveItem(at: staging, to: target)
                return
            }
        }
        try migrate(from: previous, ["Preferences.json"], to: preferences)
        try migrate(from: previous, ["session.json"], to: session)
        try migrate(from: previous, ["plugins"], to: plugins, directory: true)
        // Once the previous version completed its own import, a missing session
        // means the user discarded it. Never bring back a still older draft.
        if !fm.fileExists(atPath: previous.appendingPathComponent(".migration-v1").path) {
            try migrate(from: oldest, ["Preferences.json"], to: preferences)
            try migrate(from: oldest, ["Recovery/session.json", "session.json"], to: session)
        }
        if home == Self.current.home {
            let defaults = UserDefaults.standard
            let legacy = defaults.persistentDomain(forName: "com.local.sublimelite")
            for key in ["opacity", "find.queries", "find.replacements", "find.locations", "find.options"] {
                if defaults.object(forKey: key) == nil, let value = legacy?[key] {
                    defaults.set(value, forKey: key)
                }
            }
        }
        try Data().write(to: marker, options: .atomic)
    }
}
