import Foundation
import zlib

/// Accept ordinary single-disk ZIPs with stored or deflated assets. We only
/// materialize regular files under a fresh directory and never apply archive
/// permissions, link metadata or paths supplied by an external extractor.
enum PluginArchive {
    static let packageLimit = 32 * 1024 * 1024
    static let fileLimit = 16 * 1024 * 1024

    static func read(_ url: URL) throws -> [String: Data] {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let bytes = try handle.read(upToCount: packageLimit + 1) ?? Data()
        guard (22...packageLimit).contains(bytes.count) else { throw PluginError.archive }
        // All offsets below are bounded before reading a fixed-length header.
        func u16(_ i: Int) -> Int { Int(bytes[i]) | Int(bytes[i + 1]) << 8 }
        func u32(_ i: Int) -> Int { u16(i) | (u16(i + 2) << 16) }
        let start = bytes.count - 22
        guard let end = stride(from: start, through: max(0, start - 65535), by: -1).first(where: {
            u32($0) == 0x06054b50 && $0 + 22 + u16($0 + 20) == bytes.count
        }), u32(end + 4) == 0, u16(end + 8) == u16(end + 10),
            (1...2048).contains(u16(end + 10)) else { throw PluginError.archive }
        let directory = u32(end + 16)
        guard directory + u32(end + 12) == end else { throw PluginError.archive }
        var cursor = directory, total = 0
        var seen = Set<String>(), files = [String: Data]()
        for _ in 0..<u16(end + 10) {
            let c = cursor
            guard c + 46 <= end, u32(c) == 0x02014b50 else { throw PluginError.archive }
            let length = u16(c + 28), compressed = u32(c + 20), size = u32(c + 24)
            let local = u32(c + 42), method = u16(c + 10), mode = u16(c + 40) & 0xf000
            cursor += 46 + length + u16(c + 30) + u16(c + 32)
            total += size
            guard cursor <= end, length <= 512, total <= packageLimit, size <= fileLimit,
                  u16(c + 8) & 1 == 0, method == 0 || method == 8,
                  local + 30 + length <= directory, u32(local) == 0x04034b50,
                  u16(local + 8) == method, u16(local + 26) == length else { throw PluginError.archive }
            let offset = local + 30 + length + u16(local + 28)
            let name = bytes[c + 46..<c + 46 + length]
            guard offset + compressed <= directory, name.elementsEqual(bytes[local + 30..<local + 30 + length]),
                  let path = String(data: name, encoding: .utf8) else { throw PluginError.archive }
            let folder = path.hasSuffix("/")
            let relative = folder ? String(path.dropLast()) : path
            guard mode == 0 || mode == (folder ? 0x4000 : 0x8000),
                  PluginManifest.validPath(relative), seen.insert(relative.lowercased()).inserted else {
                throw PluginError.archive
            }
            if folder || relative.hasPrefix("__MACOSX/") || (relative as NSString).lastPathComponent == ".DS_Store" { continue }
            let ext = (path as NSString).pathExtension.lowercased()
            guard ["html","js","mjs","css","txt","json","svg","png","gif","jpeg","jpg","webp","woff","woff2","md"].contains(ext)
                || (path as NSString).lastPathComponent == "LICENSE" else { throw PluginError.archive }
            let input = bytes.subdata(in: offset..<offset + compressed)
            let data = try method == 0 ? input : inflateFile(input, size: size)
            let crc = data.withUnsafeBytes { crc32(0, $0.bindMemory(to: Bytef.self).baseAddress, uInt(data.count)) }
            guard data.count == size, crc == u32(c + 16) else { throw PluginError.archive }
            files[path] = data
        }
        guard cursor == end else { throw PluginError.archive }
        return files
    }

    private static func inflateFile(_ input: Data, size: Int) throws -> Data {
        var stream = z_stream()
        guard inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            throw PluginError.archive
        }
        defer { inflateEnd(&stream) }
        var output = Data(count: size + 1)
        try input.withUnsafeBytes { source in
            try output.withUnsafeMutableBytes { target in
                stream.next_in = UnsafeMutablePointer(mutating: source.bindMemory(to: Bytef.self).baseAddress)
                stream.avail_in = uInt(source.count)
                stream.next_out = target.bindMemory(to: Bytef.self).baseAddress
                stream.avail_out = uInt(target.count)
                guard inflate(&stream, Z_FINISH) == Z_STREAM_END, stream.total_out == size,
                      stream.avail_in == 0 else { throw PluginError.archive }
            }
        }
        output.removeLast()
        return output
    }
}
