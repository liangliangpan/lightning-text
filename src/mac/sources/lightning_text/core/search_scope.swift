import Foundation

/// Find in Files "Where": comma-separated paths, globs and symbolic locations.
/// Quote a path containing a comma. Relative paths resolve from the project.
struct SearchScope {
    let root: URL?
    var roots: [URL] = []
    var files: [URL] = []
    var include: [String] = []
    var exclude: [String] = []
    var openFiles = false
    var currentFile = false

    init(_ input: String, root: URL?) throws {
        self.root = root?.standardizedFileURL
        var token = "", quote: Character?
        var tokens: [String] = []
        for character in input {
            if let q = quote {
                if character == q { quote = nil } else { token.append(character) }
            } else if character == "\"" || character == "'" { quote = character }
            else if character == "," { tokens.append(token); token = "" }
            else { token.append(character) }
        }
        guard quote == nil else { throw SearchFailure(message: "Unclosed quote in Where.") }
        tokens.append(token)
        for raw in tokens {
            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { continue }
            switch value.lowercased() {
            case "<open files>": openFiles = true
            case "<current file>": currentFile = true
            case "<open folders>", "<project>":
                guard let root = self.root else { throw SearchFailure(message: L("Choose Folder…")) }
                roots.append(root)
            default:
                if value.hasPrefix("-") { exclude.append(String(value.dropFirst())); continue }
                if value.contains("*") || value.contains("?") || value.hasPrefix("//") {
                    include.append(value); continue
                }
                let expanded = (value as NSString).expandingTildeInPath
                guard let url = expanded.hasPrefix("/") ? URL(fileURLWithPath: expanded) : root?.appendingPathComponent(expanded)
                else { throw SearchFailure(message: L("Choose Folder…")) }
                var directory: ObjCBool = false
                if FileManager.default.fileExists(atPath: url.path, isDirectory: &directory) {
                    if directory.boolValue { roots.append(url.standardizedFileURL) }
                    else { files.append(url.standardizedFileURL) }
                } else if value.hasPrefix("<") || value.contains("/") {
                    throw SearchFailure(message: "Search location does not exist: \(value)")
                } else { include.append(value) }
            }
        }
        if roots.isEmpty && files.isEmpty && !openFiles && !currentFile {
            if let root = self.root { roots = [root] }
            else { openFiles = true }
        }
    }

    func contains(_ url: URL?, title: String, isOpen: Bool, isCurrent: Bool) -> Bool {
        let location = (openFiles && isOpen) || (currentFile && isCurrent) || url.map { url in
            let path = url.standardizedFileURL.path
            return files.contains { $0.path == path } || roots.contains { path.hasPrefix($0.path.hasSuffix("/") ? $0.path : $0.path + "/") }
        } ?? false
        guard location else { return false }
        let path = url?.standardizedFileURL.path ?? title
        return (include.isEmpty || include.contains { matches($0, path: path) }) && !exclude.contains { matches($0, path: path) }
    }

    private func matches(_ pattern: String, path: String) -> Bool {
        var pattern = pattern
        if pattern.hasPrefix("//") {
            guard let root else { return false }
            pattern = root.path + "/" + pattern.dropFirst(2)
        }
        let absolute = pattern.hasPrefix("/")
        let hasSlash = pattern.contains("/")
        let directory = pattern.hasSuffix("/")
        if directory { pattern.removeLast() }
        var regex = ""
        for character in pattern {
            switch character {
            case "*": regex += hasSlash ? ".*" : "[^/]*"
            case "?": regex += hasSlash ? "." : "[^/]"
            default: regex += NSRegularExpression.escapedPattern(for: String(character))
            }
        }
        regex = (absolute ? "^" : "(?:^|/)") + regex + (directory ? "(?:/.*)?$" : "$")
        return path.range(of: regex, options: .regularExpression) != nil
    }

    func diskFiles(cancelled: () -> Bool) -> [ProjectFile] {
        var found: [String: ProjectFile] = [:]
        for file in files {
            found[file.path] = ProjectFile(url: file, directory: "", name: file.lastPathComponent)
        }
        for directory in roots {
            for file in ProjectFile.scan(directory, cancelled: cancelled) { found[file.url.standardizedFileURL.path] = file }
            if cancelled() { return [] }
        }
        return found.values.filter { contains($0.url, title: $0.name, isOpen: false, isCurrent: false) }
            .sorted { $0.url.path < $1.url.path }
    }
}
