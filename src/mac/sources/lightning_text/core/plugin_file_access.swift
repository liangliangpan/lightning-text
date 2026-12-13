import Foundation
import Darwin

enum PluginFileError: String, Error {
    case invalid = "INVALID_PARAMETER", denied = "PERMISSION_DENIED", missing = "NOT_FOUND"
    case notFile = "NOT_FILE", notDirectory = "NOT_DIRECTORY", unavailable = "READ_FAILED"
    case tooLarge = "FILE_TOO_LARGE", encoding = "INVALID_UTF8", cursor = "INVALID_CURSOR"
    case depth = "TOO_DEEP"
    case busy = "BUSY", cancelled = "CANCELLED", noProject = "NO_PROJECT", watch = "WATCH_FAILED"

    static func posix(_ code: Int32 = errno) -> Self {
        switch code {
        case ENOENT: return .missing
        case ENOTDIR: return .notDirectory
        case ELOOP, EACCES, EPERM: return .denied
        default: return .unavailable
        }
    }
}

struct PluginFileQuery {
    let args: [String: Any]
    let path: String
    let root: String
    typealias Failure = PluginFileError

    init(_ args: [String: Any]) throws {
        self.args = args
        guard let path = args["path"] as? String, Self.valid(path),
              let root = (args["root"] ?? "") as? String, root.utf8.count <= 64 else { throw Failure.invalid }
        self.path = path
        self.root = root
    }

    static func valid(_ path: String) -> Bool {
        if path == "." { return true }
        guard !path.isEmpty, path.utf8.count < MAXPATHLEN, !path.utf8.contains(0) else { return false }
        return path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy {
            !$0.isEmpty && $0 != "." && $0 != ".." && $0.utf8.count <= NAME_MAX
        }
    }

    func number(_ key: String, default fallback: Int, range: ClosedRange<Int>) throws -> Int {
        guard let value = args[key] else { return fallback }
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
              let result = Int(exactly: n.doubleValue), range.contains(result) else { throw Failure.invalid }
        return result
    }

    func flag(_ key: String, default fallback: Bool = false) throws -> Bool {
        guard let value = args[key] else { return fallback }
        guard let n = value as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { throw Failure.invalid }
        return n.boolValue
    }

    func extensions() throws -> Set<String> {
        guard let values = (args["extensions"] ?? []) as? [String], values.count <= 64,
              values.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 64 && !$0.contains("/") }) else {
            throw Failure.invalid
        }
        return Set(values.map { "." + $0.lowercased() })
    }
}

/// Each authorized directory is pinned for the lifetime of its page. All lookups
/// are relative to its descriptor. O_NOFOLLOW_ANY checks every component in the
/// kernel, including when a different process swaps a directory during a read.
final class PluginFileRoot {
    typealias Failure = PluginFileError
    private let fd: Int32
    let path: String
    let name: String
    static let maxBytes = 8 * 1024 * 1024

    init(_ url: URL) throws {
        var location = url.path
        // macOS exposes these standard aliases for directories under /private.
        if ["/var", "/tmp", "/etc"].contains(where: { location == $0 || location.hasPrefix($0 + "/") }) {
            location = "/private" + location
        }
        let handle = open(location, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard handle >= 0 else { throw Failure.posix() }
        guard let path = Self.location(handle) else { close(handle); throw Failure.unavailable }
        self.path = path
        name = url.lastPathComponent
        fd = handle
    }

    deinit { close(fd) }

    static func location(_ descriptor: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(descriptor, F_GETPATH, &buffer) == 0 else { return nil }
        return String(validatingUTF8: buffer)
    }

    var valid: Bool { Self.location(fd) == path }

    func descriptor(_ relative: String, flags: Int32) throws -> Int32 {
        guard valid, PluginFileQuery.valid(relative) else { throw Failure.denied }
        let handle = openat(fd, relative, flags | O_NONBLOCK | O_NOFOLLOW_ANY | O_CLOEXEC | O_NOCTTY)
        guard handle >= 0 else { throw Failure.posix() }
        return handle
    }

    static func info(_ handle: Int32) throws -> stat {
        var info = stat()
        guard fstat(handle, &info) == 0 else { throw Failure.posix() }
        let type = info.st_mode & S_IFMT
        guard type == S_IFDIR || type == S_IFREG else { throw Failure.notFile }
        return info
    }

    static func metadata(_ info: stat, path: String, name: String) -> [String: Any] {
        let modified = info.st_mtimespec
        return ["path": path, "name": name, "type": info.st_mode & S_IFMT == S_IFDIR ? "directory" : "file",
                "size": info.st_size, "modifiedAt": modified.tv_sec * 1000 + modified.tv_nsec / 1_000_000]
    }

    func metadata(_ relative: String) throws -> [String: Any] {
        let handle = try descriptor(relative, flags: O_EVTONLY)
        defer { close(handle) }
        let item = try Self.info(handle)
        let label = relative == "." ? name : (relative as NSString).lastPathComponent
        return Self.metadata(item, path: relative, name: label)
    }

    func read(_ query: PluginFileQuery, bytes: Bool, cancelled: () -> Bool) throws -> String {
        let offset = try query.number("offset", default: 0, range: 0...9_007_199_254_740_991)
        let handle = try descriptor(query.path, flags: O_RDONLY)
        defer { close(handle) }
        let item = try Self.info(handle)
        guard item.st_mode & S_IFMT == S_IFREG else { throw Failure.notFile }
        let available = max(0, Int(item.st_size) - offset)
        let length = try query.number("length", default: available, range: 0...Self.maxBytes)
        guard length <= Self.maxBytes else { throw Failure.tooLarge }
        var data = Data(count: min(length, available))
        let count = try data.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) -> Int in
            var done = 0
            while done < buffer.count {
                if cancelled() { throw Failure.cancelled }
                let n = pread(handle, buffer.baseAddress!.advanced(by: done),
                              min(buffer.count - done, 256 * 1024), off_t(offset + done))
                if n == 0 { break }
                if n < 0 {
                    if errno == EINTR { continue }
                    throw Failure.posix()
                }
                done += n
            }
            return done
        }
        data.count = count
        if bytes { return data.base64EncodedString() }
        guard let text = String(data: data, encoding: .utf8) else { throw Failure.encoding }
        return text
    }
}

/// A depth-first cursor retains directory streams, never file contents or a
/// full tree. Both the output count and work on sparse filters are bounded.
final class PluginFileCursor {
    typealias Failure = PluginFileError
    private final class Folder {
        let stream: UnsafeMutablePointer<DIR>
        let path: String
        let location: String
        init(root: PluginFileRoot, path: String) throws {
            let fd = try root.descriptor(path, flags: O_RDONLY | O_DIRECTORY)
            guard let location = PluginFileRoot.location(fd), let stream = fdopendir(fd) else {
                let error = Failure.posix()
                close(fd)
                throw error
            }
            self.location = location
            self.path = path
            self.stream = stream
        }
        deinit { closedir(stream) }
    }
    private let root: PluginFileRoot
    private let recursive: Bool
    private let hidden: Bool
    private let extensions: Set<String>
    private var stack: [Folder]
    let path: String
    let rootID: String
    var more: Bool { !stack.isEmpty }
    var expires: DispatchTime = .distantFuture

    init(root: PluginFileRoot, query: PluginFileQuery) throws {
        self.root = root
        path = query.path
        rootID = query.root
        recursive = try query.flag("recursive")
        hidden = try query.flag("includeHidden")
        extensions = try query.extensions()
        stack = [try Folder(root: root, path: path)]
    }

    func page(limit: Int, cancelled: () -> Bool) throws -> [[String: Any]] {
        var result: [[String: Any]] = []
        var scanned = 0
        var current: Folder?
        while let folder = stack.last, result.count < limit, scanned < 4096 {
            if cancelled() { throw Failure.cancelled }
            if current !== folder {
                guard root.valid, PluginFileRoot.location(dirfd(folder.stream)) == folder.location else { throw Failure.cursor }
                current = folder
            }
            errno = 0
            guard let entry = readdir(folder.stream) else {
                if errno != 0 { throw Failure.posix() }
                stack.removeLast()
                continue
            }
            scanned += 1
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                String(validatingUTF8: UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self))
            }
            guard let name, name != ".", name != "..", hidden || !name.hasPrefix(".") else { continue }
            let relative = folder.path == "." ? name : folder.path + "/" + name
            guard relative.utf8.count < MAXPATHLEN else { continue }
            var info = stat()
            guard fstatat(dirfd(folder.stream), name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { continue }
            switch info.st_mode & S_IFMT {
            case S_IFDIR:
                if recursive {
                    guard stack.count < 32 else { throw Failure.depth }
                    if let child = try? Folder(root: root, path: relative) { stack.append(child) }
                }
                if !extensions.isEmpty { continue }
            case S_IFREG:
                if !extensions.isEmpty {
                    let lower = name.lowercased()
                    if !extensions.contains(where: { lower.hasSuffix($0) }) { continue }
                }
            default: continue
            }
            result.append(PluginFileRoot.metadata(info, path: relative, name: name))
        }
        return result
    }
}
