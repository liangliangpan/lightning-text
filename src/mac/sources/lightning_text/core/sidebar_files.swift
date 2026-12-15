import AppKit

/// All paths originate in the visible tree except for Finder paste sources.
enum SidebarAction {
    case upload, disconnect, closeFolder, open, monitorTail, newFile, newFolder, rename, copy, paste, copyPath, reveal, trash, git, refresh
    case changeName(String), move(URL)
}

struct FileActionError: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

enum SidebarFiles {
    static func includes(_ parent: URL, _ child: URL) -> Bool {
        let p = parent.standardizedFileURL.path
        let c = child.standardizedFileURL.path
        return c == p || c.hasPrefix(p == "/" ? p : p + "/")
    }

    static func relocated(_ url: URL, from: URL, to: URL) -> URL {
        let rest = url.pathComponents.dropFirst(from.pathComponents.count)
        return rest.isEmpty ? to : to.appendingPathComponent(rest.joined(separator: "/"), isDirectory: url.hasDirectoryPath)
    }

    static func validate(_ url: URL, root: URL, allowRoot: Bool = false) throws {
        let real = url.resolvingSymlinksInPath()
        let base = root.resolvingSymlinksInPath()
        guard url.isFileURL, includes(root, url), includes(base, real),
              allowRoot || (real.path != base.path && url.path != root.path),
              !url.pathComponents.dropFirst(root.pathComponents.count).contains(where: { $0.lowercased() == ".git" }),
              (try url.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink != true else {
            throw FileActionError(T("Choose an item inside the project.", "请选择项目中的文件或文件夹。"))
        }
    }

    static func destination(_ name: String, folder: URL, directory: Bool) throws -> URL {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              ![".", "..", ".git"].contains(name.lowercased()),
              !name.contains("/"), !name.contains("\0"), name.utf8.count <= 255 else {
            throw FileActionError(T("Enter a valid name without a slash.", "请输入有效名称，不能含有斜杠。"))
        }
        return folder.appendingPathComponent(name, isDirectory: directory)
    }

    static func available(_ target: URL) -> Bool {
        var info = stat()
        return lstat(target.path, &info) != 0 && errno == ENOENT
    }

    static func move(_ source: URL, to target: URL, root: URL) throws {
        try validate(source, root: root)
        let parent = target.deletingLastPathComponent()
        try validate(parent, root: root, allowRoot: true)
        guard !includes(source.resolvingSymlinksInPath(), parent.resolvingSymlinksInPath()) else {
            throw FileActionError(T("A folder cannot contain itself.", "不能将文件夹移入其自身。"))
        }
        if source.path == target.path { return }
        // On a case-insensitive volume, changing letter case addresses the same entry.
        let caseOnly = source.deletingLastPathComponent() == parent &&
            source.lastPathComponent.caseInsensitiveCompare(target.lastPathComponent) == .orderedSame &&
            (try? FileManager.default.contentsOfDirectory(atPath: parent.path).contains(target.lastPathComponent)) == false
        guard available(target) || caseOnly else {
            throw FileActionError(T("An item with this name already exists.", "已存在同名项目，请换一个名称。"))
        }
        if caseOnly && !available(target) {
            var a = stat(), b = stat()
            guard lstat(source.path, &a) == 0, lstat(target.path, &b) == 0,
                  a.st_dev == b.st_dev, a.st_ino == b.st_ino else { throw CocoaError(.fileWriteFileExists) }
            guard Darwin.rename(source.path, target.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        } else {
            try FileManager.default.moveItem(at: source, to: target)
        }
    }

    static func copy(_ source: URL, into folder: URL, root: URL) throws -> URL {
        try validate(folder, root: root, allowRoot: true)
        let info = try source.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey])
        let directory = info.isDirectory == true
        guard source.isFileURL, info.isSymbolicLink != true, directory || info.isRegularFile == true,
              !includes(source.resolvingSymlinksInPath(), folder.resolvingSymlinksInPath()) else {
            throw FileActionError(T("Choose a different source or destination.", "请选择其他来源或目标文件夹。"))
        }
        let ext = directory || source.pathExtension.isEmpty ? "" : "." + source.pathExtension
        let stem = String(source.lastPathComponent.dropLast(ext.count))
        var name = source.lastPathComponent
        for number in 1...10000 {
            let url = try destination(name, folder: folder, directory: directory)
            if available(url) {
                try FileManager.default.copyItem(at: source, to: url)
                return url
            }
            name = stem + (number == 1 ? " copy" : " copy \(number)") + ext
        }
        throw FileActionError(T("No available copy name.", "找不到可用的副本名称。"))
    }
}
