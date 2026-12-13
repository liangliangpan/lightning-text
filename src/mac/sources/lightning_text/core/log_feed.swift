import Foundation
import Darwin

struct LineFilter {
    let query: String
    let regex: NSRegularExpression?
    let invert: Bool
    init(_ query: String, regex: Bool, invert: Bool) throws {
        self.query = query
        self.invert = invert
        self.regex = regex && !query.isEmpty ? try NSRegularExpression(pattern: query, options: .caseInsensitive) : nil
    }
    func accepts(_ line: String) -> Bool {
        if query.isEmpty { return true }
        let hit: Bool
        if let regex {
            hit = regex.firstMatch(in: line, range: NSRange(location: 0, length: line.utf16.count)) != nil
        } else {
            hit = line.range(of: query, options: .caseInsensitive) != nil
        }
        return hit != invert
    }
}

/// Only matching lines cross to the UI. The reader retains the final partial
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
    let filter: LineFilter
    private var tail = Data()
    private var number = 1
    init(filter: LineFilter) { self.filter = filter }
    mutating func append(_ bytes: Data, reset: Bool) -> LogChunk {
        if reset { tail = Data(); number = 1 }
        let first = number
        var rows: [LogChunk.Row] = []
        func emit(_ data: Data) {
            let payload = data.last == 13 ? data.dropLast() : data
            let line = String(decoding: payload, as: UTF8.self)
            if filter.accepts(line) { rows.append(.init(number: number, text: line)) }
        }
        var start = bytes.startIndex
        for i in bytes.indices where bytes[i] == 10 {
            if !tail.isEmpty {
                tail.append(bytes[start..<i])
                emit(tail)
                tail = Data()
            } else { emit(bytes[start..<i]) }
            number += 1
            start = i + 1
        }
        tail.append(bytes[start...])
        if !tail.isEmpty { emit(tail) }
        return LogChunk(from: first, total: number - (tail.isEmpty ? 1 : 0), rows: rows)
    }
}

/// Event-driven tail -F. The directory watch also catches rotation/recreation.
/// No idle polling. Dropping the feed cancels both dispatch sources.
final class LogFeed {
    private let queue = DispatchQueue(label: "LightningText.tail", qos: .utility)
    private var reader: LogReader
    private var file: DispatchSourceFileSystemObject?
    private var parent: DispatchSourceFileSystemObject?
    private var previous: DiskStamp?
    private var offset: UInt64 = 0
    private var pending = false
    private var suffix = Data()
    private let url: URL
    private let deliver: (Result<LogChunk, Error>) -> Void

    init(url: URL, filter: LineFilter, deliver: @escaping (Result<LogChunk, Error>) -> Void) {
        reader = LogReader(filter: filter)
        self.url = url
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
        DispatchQueue.main.async { [weak self] in self?.deliver(result) }
    }
    private func read() {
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
            } while offset < end
            previous = stamp
        } catch {
            previous = nil
            send(.failure(error))
        }
    }
}
