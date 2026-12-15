import Foundation

struct ProjectFile {
    let url: URL
    let directory: String
    let name: String

    var relativePath: String { directory.isEmpty ? name : directory + "/" + name }

    static func scan(_ root: URL, directory: ((String, String) -> Void)? = nil, cancelled: () -> Bool) -> [ProjectFile] {
        var files: [ProjectFile] = []
        walk(root, directory: directory, cancelled: cancelled) { files.append($0) }
        return cancelled() ? [] : files.sorted { $0.url.path < $1.url.path }
    }

    // Allow one-shot consumers to visit fresh files without building another tree.
    static func walk(_ root: URL, directory: ((String, String) -> Void)? = nil, cancelled: () -> Bool,
                     visit: (ProjectFile) -> Void) {
        let skip: Set<String> = [".git", "node_modules", ".build", "build", "dist", "Pods", ".venv",
                                 "venv", "__pycache__", "DerivedData", ".next", "target"]
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey]
        // The enumerator may canonicalize /var to /private/var (or resolve
        // a symlinked project root). Keep the spelling used by open tabs.
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return }
        while let url = enumerator.nextObject() as? URL {
            if cancelled() { return }
            guard let values = try? url.resourceValues(forKeys: keys) else { continue }
            if values.isDirectory == true {
                if skip.contains(url.lastPathComponent) { enumerator.skipDescendants(); continue }
                if let directory {
                    let name = url.lastPathComponent
                    let parent = url.pathComponents.dropLast().suffix(enumerator.level - 1).joined(separator: "/")
                    directory(parent, name)
                }
                continue
            }
            guard values.isRegularFile == true else { continue }
            let relative = url.pathComponents.suffix(enumerator.level).joined(separator: "/")
            let original = root.appendingPathComponent(relative, isDirectory: false)
            visit(ProjectFile(url: original, directory: (relative as NSString).deletingLastPathComponent,
                              name: url.lastPathComponent))
        }
    }
}

/// The file picker and sidebar share the sorted file array. Build the folder
/// index in the scan task, including empty folders, without a second disk walk.
final class ProjectTree {
    final class Folder {
        let url: URL
        let depth: Int
        fileprivate(set) var folders: [Folder] = []
        fileprivate(set) var files: [Int] = []

        init(url: URL, depth: Int) {
            self.url = url
            self.depth = depth
        }
    }

    let root: Folder
    let files: [ProjectFile]

    // Use the scan's path order. Opening a tab menu never walks the disk or
    // allocates an additional path index for a large project.
    func fileIndex(for url: URL) -> Int? {
        let path = url.path
        var lower = 0, upper = files.count
        while lower < upper {
            let mid = lower + (upper - lower) / 2
            let candidate = files[mid].url.path
            if candidate == path { return mid }
            if candidate < path { lower = mid + 1 } else { upper = mid }
        }
        return nil
    }

    init(root url: URL, cancelled: () -> Bool) {
        let top = Folder(url: url, depth: 0)
        root = top
        var folders = ["": top]
        files = ProjectFile.scan(url, directory: { path, name in
            guard let parent = folders[path] else { return }
            let child = Folder(url: parent.url.appendingPathComponent(name, isDirectory: true), depth: parent.depth + 1)
            parent.folders.append(child)
            folders[path.isEmpty ? name : path + "/" + name] = child
        }, cancelled: cancelled)
        for (index, file) in files.enumerated() {
            if cancelled() { return }
            folders[file.directory]?.files.append(index)
        }
        for folder in folders.values where folder.folders.count > 1 {
            folder.folders.sort { $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending }
        }
    }
}
