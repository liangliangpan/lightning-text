import Foundation

struct FolderComparison {
    enum State { case same, changed, left, right, skipped }
    struct Entry {
        let path: String
        let left: URL?
        let right: URL?
        let state: State
        let reason: String
        let directory: Bool
    }
    private static func equal(_ a: URL, _ b: URL) throws -> Bool {
        let first = DiskStamp(a), second = DiskStamp(b)
        let lhs = try FileHandle(forReadingFrom: a)
        defer { try? lhs.close() }
        let rhs = try FileHandle(forReadingFrom: b)
        defer { try? rhs.close() }
        var same = try lhs.seekToEnd() == rhs.seekToEnd()
        try lhs.seek(toOffset: 0)
        try rhs.seek(toOffset: 0)
        while same {
            try Task.checkCancellation()
            let bytes = try lhs.read(upToCount: 256 * 1024)
            same = try bytes == rhs.read(upToCount: 256 * 1024)
            if bytes?.isEmpty != false { break }
        }
        guard first == DiskStamp(a), second == DiskStamp(b) else {
            throw ToolError(T("File changed during comparison", "对比期间文件发生了变化"))
        }
        return same
    }

    static func scan(_ left: URL, _ right: URL) throws -> [Entry] {
        let keys: Set<URLResourceKey> = [.isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey]
        func list(_ url: URL?) throws -> [String: URL] {
            guard let url else { return [:] }
            let contents = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: Array(keys))
            var names: [String: URL] = [:]
            for file in contents where ![".git", ".DS_Store"].contains(file.lastPathComponent) {
                guard names.updateValue(file, forKey: file.lastPathComponent) == nil else {
                    throw ToolError(T("Ambiguous file names", "文件名无法唯一匹配"))
                }
            }
            return names
        }
        var work: [(String, URL?, URL?)] = [("",left,right)]
        var result: [Entry] = []
        while let (prefix, a, b) = work.popLast() {
            try Task.checkCancellation()
            let lhs, rhs: [String: URL]
            do { lhs = try list(a); rhs = try list(b) }
            catch {
                result.append(Entry(path: prefix.isEmpty ? "/" : prefix, left: a, right: b, state: .skipped,
                                    reason: error.localizedDescription, directory: true))
                continue
            }
            if lhs.isEmpty && rhs.isEmpty && (a == nil || b == nil) {
                result.append(Entry(path: prefix, left: a, right: b, state: a == nil ? .right : .left, reason: "", directory: true))
            }
            for name in Set(lhs.keys).union(rhs.keys) {
                try Task.checkCancellation()
                let x = lhs[name], y = rhs[name], path = prefix + name
                func append(_ state: State, _ message: String = "", directory: Bool = false) {
                    result.append(Entry(path: path, left: x, right: y, state: state, reason: message, directory: directory))
                }
                do {
                    let metadata = try [x,y].compactMap { try $0?.resourceValues(forKeys: keys) }
                    if metadata.contains(where: { $0.isSymbolicLink == true || ($0.isRegularFile != true && $0.isDirectory != true) }) {
                        append(.skipped, T("Link or special file", "链接或特殊文件"))
                    } else if metadata.allSatisfy({ $0.isDirectory == true }) {
                        work.append((path + "/", x, y))
                    } else if metadata.contains(where: { $0.isDirectory == true }) {
                        append(.changed, T("File vs folder", "文件与文件夹类型不同"), directory: true)
                    } else if let x, let y {
                        append(try equal(x,y) ? .same : .changed)
                    } else { append(x == nil ? .right : .left) }
                } catch is CancellationError { throw CancellationError() }
                catch { append(.skipped, error.localizedDescription) }
            }
        }
        return result.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }
}
