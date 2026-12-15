import Foundation

/// Read just the suffix needed to display a live log. Never seek to the
/// beginning to determine line numbers. Blocks are consumed in file order.
struct LogTail {
    struct Limits {
        let rows: Int
        let bytes: Int
        static let defaults = Limits(rows: 50_000, bytes: 16 * 1024 * 1024)
    }

    struct Context {
        let text: String
        let highlight: NSRange
        let bytesRead: Int
    }

    /// Read at most 64 KiB on either side of the record. Validate the file
    /// identity and content so a delayed click cannot silently show a new log.
    static func context(at url: URL, stamp: DiskStamp, row: LogChunk.Row) throws -> Context {
        let changed = ToolError(T("Log changed. Select a current row.", "日志已变化，请重新选择一行。"))
        guard stamp.sameFile(as: DiskStamp(url)) else { throw changed }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        return try context(row: row) { start, count in
            try file.seek(toOffset: start)
            guard let data = try file.read(upToCount: count), stamp.sameFile(as: DiskStamp(url)) else { throw changed }
            return data
        }
    }

    static func context(row: LogChunk.Row, read: (UInt64, Int) throws -> Data) throws -> Context {
        let changed = ToolError(T("Log changed. Select a current row.", "日志已变化，请重新选择一行。"))
        let span: UInt64 = 64 * 1024
        let start = row.offset - min(row.offset, span)
        let data = try read(start, Int(row.offset - start + span) + row.text.utf8.count)
        let i = Int(row.offset - start)
        guard i < data.count else { throw changed }
        let end = data[i...].firstIndex(of: 10) ?? data.endIndex
        let current = data[i..<end]
        let text = String(decoding: current.last == 13 ? current.dropLast() : current, as: UTF8.self)
        let prefix = row.text.utf8.count > LogReader.prefixLimit && row.text.hasSuffix(" …")
            ? String(row.text.dropLast(2)) : row.text
        guard text.hasPrefix(prefix), !prefix.isEmpty || text.isEmpty else { throw changed }
        func clip(_ line: Substring) -> String {
            let short = line.prefix(4096)
            return String(short) + (short.endIndex == line.endIndex ? "" : " …")
        }
        // Split on LF bytes rather than graphemes so CRLF and UTF-8 boundaries
        // map to the same offsets as the live reader.
        func lines(_ slice: Data) -> [Data] { slice.split(separator: 10, omittingEmptySubsequences: false) }
        func display(_ bytes: Data) -> String {
            let raw = bytes.last == 13 ? bytes.dropLast() : bytes
            return clip(String(decoding: raw, as: UTF8.self)[...])
        }
        let above = lines(data[..<i]).dropLast().suffix(12).map(display)
        let below = end < data.endIndex ? lines(data[(end+1)...]).prefix(12).map(display) : []
        let before = above.isEmpty ? "" : above.joined(separator: "\n") + "\n"
        let target = clip(text[...])
        return Context(text: before + target + "\n" + below.joined(separator: "\n"),
                       highlight: NSRange(location: before.utf16.count, length: max(1, target.utf16.count)),
                       bytesRead: data.count)
    }

    private(set) var start: UInt64
    private(set) var bytesRead = 0
    private var blocks: [Data] = []
    mutating func next() -> Data? { blocks.popLast() }

    init(_ file: FileHandle, end: UInt64, limits: Limits, cancelled: () -> Bool) throws {
        try self.init(end: end, limits: limits, cancelled: cancelled) { offset, count in
            try file.seek(toOffset: offset)
            return try file.read(upToCount: count) ?? Data()
        }
    }

    init(end: UInt64, limits: Limits, cancelled: () -> Bool, read: (UInt64, Int) throws -> Data) throws {
        start = end
        let floor = end - min(end, UInt64(limits.bytes))
        var remaining = limits.rows
        while start > floor {
            if cancelled() { throw CancellationError() }
            let count = Int(min(start - floor, 256 * 1024))
            let last = start == end
            start -= UInt64(count)
            let data = try read(start, count)
            guard data.count == count else {
                throw CocoaError(.fileReadUnknown)
            }
            bytesRead += count
            // A trailing LF completes the final record. It does not introduce
            // a new, empty record at EOF.
            let cut: Int? = data.withUnsafeBytes { raw in
                let bytes = raw.bindMemory(to: UInt8.self)
                for i in (0..<count).reversed() where bytes[i] == 10 {
                    if last && i == count - 1 { continue }
                    remaining -= 1
                    if remaining == 0 { return i + 1 }
                }
                return nil
            }
            if let cut {
                start += UInt64(cut)
                if cut < count { blocks.append(data.dropFirst(cut)) }
                return
            }
            blocks.append(data)
        }
        guard start > 0 else { return }
        // Check the boundary only when the byte limit wins. Drop a partial
        // first record unless it is the only record in the entire window.
        let previous = try read(start - 1, 1).first
        bytesRead += 1
        if previous == 10 { return }
        if remaining < limits.rows {
            while let block = blocks.popLast() {
                if let newline = block.firstIndex(of: 10) {
                    let rest = block[(newline+1)...]
                    start += UInt64(block.count - rest.count)
                    if !rest.isEmpty { blocks.append(rest) }
                    break
                }
                start += UInt64(block.count)
            }
        } else {
            // An exceptionally long line may exceed the whole budget. Keep
            // the newest fragment, aligned to the start of a UTF-8 scalar.
            if let block = blocks.first {
                let fragment = block.drop(while: { ($0 & 0xc0) == 0x80 })
                start = end - UInt64(fragment.count)
                blocks = [fragment]
            }
        }
    }
}
