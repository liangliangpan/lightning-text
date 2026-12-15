import Foundation
import Darwin

struct LineFilter {
    let query: String
    let regex: NSRegularExpression?
    let invert: Bool
    private let sensitive: Bool
    private let ascii: [UInt8]
    init(_ query: String, regex: Bool, invert: Bool, sensitive: Bool = false) throws {
        self.sensitive = sensitive
        self.query = query
        let simple = !regex && query.utf8.count <= 64 && query.utf8.allSatisfy { $0 < 128 }
        ascii = simple ? Array((sensitive ? query : query.lowercased()).utf8) : []
        self.invert = invert
        self.regex = regex && !query.isEmpty ? try NSRegularExpression(pattern: query, options: sensitive ? [] : .caseInsensitive) : nil
    }
    // Avoid Foundation bridging on every row of a large ASCII log. Keep
    // Unicode matching, regular expressions and long queries on the normal path.
    private func asciiMatch(_ bytes: UnsafeBufferPointer<UInt8>) -> Bool? {
        guard bytes.allSatisfy({ $0 < 128 }) else { return nil }
        guard bytes.count >= ascii.count else { return false }
        func fold(_ b: UInt8) -> UInt8 {
            !sensitive && (65...90).contains(b) ? b + 32 : b
        }
        for i in 0...(bytes.count - ascii.count) where fold(bytes[i]) == ascii[0] {
            var j = 1
            while j < ascii.count && fold(bytes[i+j]) == ascii[j] { j += 1 }
            if j == ascii.count { return true }
        }
        return false
    }
    func accepts(_ line: String) -> Bool {
        if query.isEmpty { return true }
        let hit: Bool
        if let regex {
            hit = regex.firstMatch(in: line, range: NSRange(location: 0, length: line.utf16.count)) != nil
        } else if !ascii.isEmpty, let match = line.utf8.withContiguousStorageIfAvailable(asciiMatch) ?? nil {
            hit = match
        } else {
            hit = line.range(of: query, options: sensitive ? [] : .caseInsensitive) != nil
        }
        return hit != invert
    }
}

/// The reader retains the final partial
/// line in bytes, so a write may split a UTF-8 scalar or CRLF at any offset.
struct LogChunk {
    struct Row {
        let number: Int
        let text: String
        var offset: UInt64 = 0
    }
    let from: Int
    let total: Int
    let rows: [Row]
    var stamp: DiskStamp?
    var fileSize: UInt64 = 0
    var initialRead: Int = 0
}

struct LogReader {
    let filter: LineFilter?
    // A writer may never finish a line. Bound live partial lines independently
    // of the rolling result list. Snapshot mode keeps its original semantics.
    var live = false
    private var tail = Data()
    private var clipped = false
    static let prefixLimit = 256 * 1024
    private mutating func extend(_ data: Data) {
        let count = live ? min(data.count, Self.prefixLimit - tail.count) : data.count
        tail.append(data.prefix(count))
        if count < data.count { clipped = true }
    }
    private var number = 1
    private var lineOffset: UInt64 = 0
    private var nextOffset: UInt64 = 0
    init(filter: LineFilter? = nil) { self.filter = filter }
    mutating func append(_ bytes: Data, reset: Bool, start: UInt64 = 0) -> LogChunk {
        if reset {
            tail = Data()
            clipped = false
            number = 1
            lineOffset = start
            nextOffset = start
        }
        let first = number
        var rows: [LogChunk.Row] = []
        func emit(_ data: Data, truncated: Bool = false) {
            let payload = data.last == 13 ? data.dropLast() : data
            let line = String(decoding: payload, as: UTF8.self) + (truncated ? " …" : "")
            if filter?.accepts(line) != false { rows.append(.init(number: number, text: line, offset: lineOffset)) }
        }
        var start = bytes.startIndex
        // Scan the contiguous storage once. Data slices can have a nonzero
        // startIndex, while the buffer always starts at zero.
        bytes.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            for j in raw.indices where raw[j] == 10 {
                let i = bytes.startIndex + j
                if !tail.isEmpty || (live && i - start > Self.prefixLimit) {
                    extend(bytes[start..<i])
                    emit(tail, truncated: clipped)
                    tail = Data()
                    clipped = false
                } else { emit(bytes[start..<i]) }
                number += 1
                lineOffset = nextOffset + UInt64(j + 1)
                start = i + 1
            }
        }
        nextOffset += UInt64(bytes.count)
        extend(bytes[start...])
        if !tail.isEmpty { emit(tail, truncated: clipped) }
        return LogChunk(from: first, total: number - (tail.isEmpty ? 1 : 0), rows: rows)
    }
}

/// Event-driven tail -F. The directory watch also catches rotation/recreation.
/// No idle polling. Dropping the feed cancels both dispatch sources.
final class LogFeed {
    private let queue = DispatchQueue(label: "LightningText.tail", qos: .utility)
    private var reader: LogReader
    private var limits: LogTail.Limits?
    func updateLimits(_ next: LogTail.Limits) {
        queue.async { [weak self] in self?.limits = next }
    }
    private let slots = DispatchSemaphore(value: 2)
    private let lifetime = DispatchWorkItem {}
    func cancel() { lifetime.cancel() }
    private var file: DispatchSourceFileSystemObject?
    private var parent: DispatchSourceFileSystemObject?
    private var previous: DiskStamp?
    private var offset: UInt64 = 0
    private var pending = false
    private var suffix = Data()
    private let url: URL
    private let ssh: SSHSession?
    private let deliver: (Result<LogChunk, Error>) -> Void

    init(url: URL, tail: LogTail.Limits? = nil, ssh: SSHSession? = nil, deliver: @escaping (Result<LogChunk, Error>) -> Void) {
        reader = LogReader()
        self.ssh = ssh
        self.limits = tail
        self.url = url
        reader.live = true
        self.deliver = deliver
        queue.async { [weak self] in
            guard let self else { return }
            if self.ssh != nil { self.pollRemote(); return }
            self.parent = self.watch(url.deletingLastPathComponent())
            self.read()
        }
    }
    deinit { file?.cancel(); parent?.cancel() }

    private func watch(_ url: URL) -> DispatchSourceFileSystemObject? {
        let fd = Darwin.open(url.path, O_EVTONLY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd,
                  eventMask: [.write, .delete, .rename, .extend, .revoke, .attrib], queue: queue)
        source.setCancelHandler { Darwin.close(fd) }
        source.setEventHandler { [weak self] in
            guard let self, !self.pending else { return }
            self.pending = true
            self.queue.asyncAfter(deadline: .now() + 0.12) { [weak self] in
                self?.pending = false
                self?.read()
            }
        }
        source.resume()
        return source
    }
    private func send(_ result: Result<LogChunk, Error>) {
        // Backpressure also bounds queued chunks if AppKit is busy or the
        // producer is reading a large historical log faster than it can draw.
        slots.wait()
        DispatchQueue.main.async { [weak self, slots] in
            defer { slots.signal() }
            if let self, !self.lifetime.isCancelled { self.deliver(result) }
        }
    }
    private var remoteInfo: SFTP.Attributes?
    private var remoteDelay: Double = 1
    private var quietChecks = 0
    private func pollRemote() {
        guard !lifetime.isCancelled, let ssh else { return }
        do {
            try ssh.sync { server in
                guard !lifetime.isCancelled else { return }
                let info = try server.info(url.path)
                guard info.regular else { throw SFTP.changed }
                // SFTP v3 has no inode and only second-resolution timestamps.
                // Occasionally verify the boundary even when metadata matches.
                let same = info == remoteInfo && info.size == offset
                if same {
                    quietChecks += 1
                    if quietChecks < 5 || offset == 0 { return }
                }
                quietChecks = 0
                try server.reading(url.path) { h, end in
                    if same, end == offset, !suffix.isEmpty,
                       try server.read(h, offset: offset-UInt64(suffix.count), count: suffix.count) == suffix { return }
                    try consume(end: end, replaced: remoteInfo == nil, stamp: nil) { position, count in
                        try server.read(h, offset: position, count: count)
                    }
                }
                remoteInfo = info
            }
            remoteDelay = 1
        } catch {
            remoteInfo = nil
            remoteDelay = min(15, remoteDelay * 2)
            if !lifetime.isCancelled { send(.failure(error)) }
        }
        queue.asyncAfter(deadline: .now() + remoteDelay) { [weak self] in self?.pollRemote() }
    }
    private func read() {
        guard !lifetime.isCancelled else { return }
        let stamp = DiskStamp(url)
        if stamp == previous { return }
        do {
            guard stamp.isRegularFile else { throw CocoaError(.fileReadUnknown) }
            let replaced = !stamp.sameFile(as: previous)
            if replaced || file == nil {
                file?.cancel()
                file = watch(url)
            }
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            let end = try handle.seekToEnd()
            try consume(end: end, replaced: replaced, stamp: stamp) { position, count in
                try handle.seek(toOffset: position)
                return try handle.read(upToCount: count) ?? Data()
            }
            previous = stamp
        } catch {
            previous = nil
            send(.failure(error))
        }
    }
    private func consume(end: UInt64, replaced: Bool, stamp: DiskStamp?,
                         read: (UInt64, Int) throws -> Data) throws {
        var reset = replaced
        // A changed stamp at equal length can be a rewrite with the
        // same suffix. Large bursts only need the latest bounded window.
        if end <= offset { reset = true }
        else if let limits, end - offset >= UInt64(limits.bytes) { reset = true }
        if !reset && !suffix.isEmpty {
            if try read(offset - UInt64(suffix.count), suffix.count) != suffix { reset = true }
        }
        var initial: LogTail?
        if reset {
            if let limits {
                initial = try LogTail(end: end, limits: limits, cancelled: { lifetime.isCancelled }, read: read)
            }
            offset = initial?.start ?? 0
            suffix.removeAll()
        }
        // Combine small tail blocks into bounded UI updates. A line may
        // still be incomplete at a block boundary and needs replacing.
        var batch: [LogChunk.Row] = []
        var batchStart = offset
        var initialRead = initial?.bytesRead ?? 0
        repeat {
            guard !lifetime.isCancelled else { return }
            let data: Data
            if initial != nil { data = initial?.next() ?? Data() }
            else { data = offset == end ? Data() : try read(offset, Int(min(end-offset, 512*1024))) }
            if data.isEmpty && offset < end { throw CocoaError(.fileReadUnknown) }
            let bom = offset == 0 && data.starts(with: [0xef,0xbb,0xbf]) ? 3 : 0
            var chunk = reader.append(data.dropFirst(bom), reset: reset, start: offset + UInt64(bom))
            reset = false
            offset += UInt64(data.count)
            suffix = Data((suffix + data.suffix(128)).suffix(128))
            if limits != nil && (offset < end || !batch.isEmpty) {
                if batch.last?.number == chunk.from { batch.removeLast() }
                batch.append(contentsOf: chunk.rows)
                if offset < end && batch.count < 50_000 && offset - batchStart < 8 * 1024 * 1024 { continue }
                chunk = LogChunk(from: batch.first?.number ?? chunk.from, total: chunk.total, rows: batch)
                batch = []
                batchStart = offset
            }
            chunk.stamp = stamp
            chunk.fileSize = end
            chunk.initialRead = initialRead
            initialRead = 0
            send(.success(chunk))
        } while offset < end && !lifetime.isCancelled
    }
}
