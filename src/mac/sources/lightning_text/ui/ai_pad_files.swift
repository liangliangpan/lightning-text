import AppKit
import CryptoKit
import ImageIO

/// Local half of the scratchpad transfer. No client-supplied path is ever
/// opened. Picker capabilities and staged drops live only in this process.
final class AIPadFiles {
    typealias Object = AIWorkspace.Object
    private let io = DispatchQueue(label: "LightningText.pad.files", qos: .utility)
    private let cache: URL
    private let fm = FileManager.default
    private let chunk = 256 << 10
    private let maximum = 200 << 20
    private var sources = [String: URL]()
    private var temporary = Set<String>()
    private var preview: Process?

    init(directory: URL) { cache = directory.appendingPathComponent("attachment-cache", isDirectory: true) }

    private func folder(_ url: URL) throws {
        try fm.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard try fm.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType == .typeDirectory
            else { throw PluginFileError.denied }
    }

    private func openFile(_ url: URL, writing: Bool = false) throws -> (FileHandle, Int) {
        let flags = writing ? O_RDWR | O_CREAT : O_RDONLY
        let fd = open(url.path, flags | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw PluginFileError.unavailable }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, !writing || info.st_nlink == 1
            else { throw PluginFileError.denied }
        guard info.st_size <= maximum else { throw PluginFileError.tooLarge }
        return (file, Int(info.st_size))
    }

    private func fingerprint(_ file: FileHandle) throws -> String {
        try file.seek(toOffset: 0)
        var hash = SHA256()
        while let part = try file.read(upToCount: chunk), !part.isEmpty { hash.update(data: part) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func thumbnail(_ url: URL, name: String) -> String? {
        let ext = (name as NSString).pathExtension.lowercased()
        guard ["png","jpg","jpeg","webp","gif","heic","heif","avif"].contains(ext),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int,
              h > 0, w > 0, w <= 64_000_000 / h else { return nil }
        for edge in [800, 480, 320] {
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: edge]
            if let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
               let jpeg = NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.78]),
               jpeg.count <= 128 << 10 { return jpeg.base64EncodedString() }
        }
        return nil
    }

    func picked(_ urls: [URL], _ result: @escaping AIContext.Result) {
        io.async {
            guard self.sources.count + urls.count <= 128 else {
                DispatchQueue.main.async { result(nil, "ATTACHMENT_LIMIT") }
                return
            }
            let files = urls.map { url -> Object in
                let id = UUID().uuidString
                self.sources[id] = url
                return ["token": id, "name": url.lastPathComponent]
            }
            DispatchQueue.main.async { result(["files": files], nil) }
        }
    }

    private func clean(_ clear: Bool, keeping: URL? = nil) throws -> Int {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey]
        guard let files = fm.enumerator(at: cache, includingPropertiesForKeys: Array(keys)) else { throw PluginFileError.unavailable }
        var items = [(URL, Date, Int)](), total = 0
        for case let url as URL in files {
            let v = try url.resourceValues(forKeys: keys)
            guard v.isRegularFile == true, v.isSymbolicLink != true else { continue }
            let size = v.fileSize ?? 0
            total += size
            if url.path != keeping?.path && !sources.values.contains(url) {
                items.append((url, v.contentModificationDate ?? .distantPast, size))
            }
        }
        for (url, date, size) in items.sorted(by: { $0.1 < $1.1 }) {
            if !clear && total <= maximum && date.timeIntervalSinceNow > -604800 { break }
            try fm.removeItem(at: url)
            total -= size
            let parent = url.deletingLastPathComponent()
            if parent.path != cache.path { _ = rmdir(parent.path) }
        }
        return total
    }

    private func handle(_ o: Object, op: String) throws -> (Object, URL?) {
        let denied = PluginFileError.denied
        let token = o["token"] as? String ?? ""
        let offset = o["offset"] as? Int ?? 0
        guard offset >= 0, offset <= maximum else { throw denied }
        if op == "release" {
            if let url = sources.removeValue(forKey: token), temporary.remove(token) != nil { try? fm.removeItem(at: url) }
            return ([:], nil)
        }
        if op == "read" || op == "prepare" {
            guard let url = sources[token] else { throw denied }
            let (file, size) = try openFile(url)
            defer { try? file.close() }
            if op == "read" {
                guard offset < size else { throw denied }
                try file.seek(toOffset: UInt64(offset))
                guard let data = try file.read(upToCount: chunk), !data.isEmpty else { throw denied }
                return (["data": data.base64EncodedString()], nil)
            }
            let name = o["name"] as? String ?? url.lastPathComponent
            var response: Object = ["digest": try fingerprint(file), "bytes": size]
            response["thumb"] = thumbnail(url, name: name)
            return (response, nil)
        }
        try folder(cache)
        if op == "cache" { return (["bytes": try clean(o["clear"] as? Bool == true)], nil) }
        if op == "start" {
            guard sources.count < 128 else { throw denied }
            let id = UUID().uuidString
            sources[id] = cache.appendingPathComponent(id + ".part")
            temporary.insert(id)
            return (["token": id], nil)
        }
        if op == "stage" {
            guard temporary.contains(token), let url = sources[token] else { throw denied }
            let (file, size) = try openFile(url, writing: true)
            defer { try? file.close() }
            guard offset == size else { throw denied }
            try append(file, o, size, maximum)
            return ([:], nil)
        }

        guard let hash = o["digest"] as? String, hash.utf8.count == 64,
              hash.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              let size = o["bytes"] as? Int, (0...maximum).contains(size),
              let name = o["name"] as? String, name.utf8.count <= 240, !name.isEmpty,
              !name.hasPrefix("."), name.rangeOfCharacter(from: .controlCharacters.union(CharacterSet(charactersIn: "/\\:"))) == nil
        else { throw denied }
        let dir = cache.appendingPathComponent(hash, isDirectory: true)
        try folder(dir)
        let url = dir.appendingPathComponent(name)
        let partial = cache.appendingPathComponent(hash + ".part")
        if op == "download" {
            if o["data"] == nil, let (existing, length) = try? openFile(url), length == size, try fingerprint(existing) == hash {
                try fm.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
                return (["offset": size, "ready": true], nil)
            }
            let (file, length) = try openFile(partial, writing: true)
            defer { try? file.close() }
            if o["data"] != nil && offset == length { try append(file, o, length, size) }
            let next = try file.seekToEnd()
            if next < size {
                if length == 0 { _ = try clean(false, keeping: partial) }
                return (["offset": next], nil)
            }
            guard next == size, try fingerprint(file) == hash else {
                try fm.removeItem(at: partial)
                throw denied
            }
            guard rename(partial.path, url.path) == 0 else { throw denied }
            _ = try clean(false, keeping: url)
            return (["offset": size, "ready": true], nil)
        }
        let (file, length) = try openFile(url)
        guard length == size, try fingerprint(file) == hash else { throw denied }
        return ([:], url)
    }

    private func append(_ file: FileHandle, _ o: Object, _ offset: Int, _ limit: Int) throws {
        guard let base64 = o["data"] as? String, base64.utf8.count <= 350000,
              let block = Data(base64Encoded: base64), block.count <= chunk, offset + block.count <= limit
        else { throw PluginFileError.denied }
        try file.seekToEnd()
        try file.write(contentsOf: block)
    }

    func perform(_ o: Object, _ result: @escaping AIContext.Result, save: @escaping (URL) -> Void) {
        let op = o["op"] as? String ?? ""
        io.async {
            do {
                let (response, file) = try self.handle(o, op: op)
                DispatchQueue.main.async {
                    guard let file else { result(response, nil); return }
                    switch op {
                    case "save": save(file); return
                    case "context": AIContext.attachments([file], result: result); return
                    case "copy":
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.writeObjects([file as NSURL])
                    case "preview":
                        let task = Process()
                        task.executableURL = URL(fileURLWithPath: "/usr/bin/qlmanage")
                        task.arguments = ["-p", file.path]
                        task.standardOutput = FileHandle.nullDevice
                        task.standardError = FileHandle.nullDevice
                        if self.preview?.isRunning == true { self.preview?.terminate() }
                        do { try task.run(); self.preview = task }
                        catch { result(nil, "READ_FAILED"); return }
                    default: result(nil, "PERMISSION_DENIED"); return
                    }
                    result([:], nil)
                }
            } catch {
                let code = error as? PluginFileError == .tooLarge ? "AI_FILE_SIZE" : "READ_FAILED"
                DispatchQueue.main.async { result(nil, code) }
            }
        }
    }
}
