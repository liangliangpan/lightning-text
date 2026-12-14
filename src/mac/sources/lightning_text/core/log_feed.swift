import Foundation
import Darwin

struct LineFilter {
    let query: String
    let regex: NSRegularExpression?
    let invert: Bool
    private let sensitive: Bool
    init(_ query: String, regex: Bool, invert: Bool, sensitive: Bool = false) throws {
        self.sensitive = sensitive
        self.query = query
        self.invert = invert
        self.regex = regex && !query.isEmpty ? try NSRegularExpression(pattern: query, options: sensitive ? [] : .caseInsensitive) : nil
    }
    func accepts(_ line: String) -> Bool {
        if query.isEmpty { return true }
        let hit: Bool
        if let regex {
            hit = regex.firstMatch(in: line, range: NSRange(location: 0, length: line.utf16.count)) != nil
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
    }
    let from: Int
    let total: Int
    let rows: [Row]
}

struct LogReader {
    let filter: LineFilter?
    // A writer may never finish a line. Bound live partial lines independently
    // of the rolling result list. Snapshot mode keeps its original semantics.
    var live = false
    private var tail = Data()
    private var clipped = false
    private static let prefixLimit = 256 * 1024
    private mutating func extend(_ data: Data) {
        let count = live ? min(data.count, Self.prefixLimit - tail.count) : data.count
        tail.append(data.prefix(count))
        if count < data.count { clipped = true }
    }
    private var number = 1
    init(filter: LineFilter? = nil) { self.filter = filter }
    mutating func append(_ bytes: Data, reset: Bool) -> LogChunk {
        if reset { tail = Data(); clipped = false; number = 1 }
        let first = number
        var rows: [LogChunk.Row] = []
        func emit(_ data: Data, truncated: Bool = false) {
            let payload = data.last == 13 ? data.dropLast() : data
            let line = String(decoding: payload, as: UTF8.self) + (truncated ? " …" : "")
            if filter?.accepts(line) != false { rows.append(.init(number: number, text: line)) }
        }
        var start = bytes.startIndex
        for i in bytes.indices where bytes[i] == 10 {
            if !tail.isEmpty || (live && i - start > Self.prefixLimit) {
                extend(bytes[start..<i])
                emit(tail, truncated: clipped)
                tail = Data()
                clipped = false
            } else { emit(bytes[start..<i]) }
            number += 1
            start = i + 1
        }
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
    private let deliver: (Result<LogChunk, Error>) -> Void

    init(url: URL, deliver: @escaping (Result<LogChunk, Error>) -> Void) {
        reader = LogReader()
        self.url = url
        reader.live = true
        self.deliver = deliver
        queue.async { [weak self] in
            guard let self else { return }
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
    private func read() {
        guard !lifetime.isCancelled else { return }
        let stamp = DiskStamp(url)
        if stamp == previous { return }
        do {
            var reset = !stamp.sameFile(as: previous)
            if reset || file == nil {
                file?.cancel()
                file = watch(url)
            }
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            let end = try handle.seekToEnd()
            if end <= offset { reset = true }
            if !reset && !suffix.isEmpty {
                try handle.seek(toOffset: offset - UInt64(suffix.count))
                if try handle.read(upToCount: suffix.count) != suffix { reset = true }
            }
            if reset { offset = 0; suffix.removeAll() }
            try handle.seek(toOffset: offset)
            repeat {
                let data = try handle.read(upToCount: Int(min(end-offset, 512*1024))) ?? Data()
                if offset == 0 && data.starts(with: [0xef,0xbb,0xbf]) {
                    send(.success(reader.append(data.dropFirst(3), reset: reset)))
                } else { send(.success(reader.append(data, reset: reset))) }
                reset = false
                if data.isEmpty { break }
                offset += UInt64(data.count)
                suffix = Data((suffix + data.suffix(128)).suffix(128))
            } while offset < end && !lifetime.isCancelled
            previous = stamp
        } catch {
            previous = nil
            send(.failure(error))
        }
    }
}
