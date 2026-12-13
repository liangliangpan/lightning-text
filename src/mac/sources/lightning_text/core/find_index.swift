import Foundation

/// Preserve every hit, including zero-length regex hits. Long runs of regularly
/// spaced matches in logs use a single entry, even for a one-byte search.
struct FindIndex {
    private struct Run {
        let first: Int, offset: Int, length: Int
        var step: Int
    }
    private var runs: [Run] = []
    private(set) var count = 0
    var isEmpty: Bool { count == 0 }
    var runCount: Int { runs.count }
    mutating func append(_ range: NSRange) {
        defer { count += 1 }
        if let r = runs.last, r.length == range.length {
            let n = count - r.first
            if n == 1 { runs[runs.count-1].step = range.location - r.offset; return }
            if range.location - r.offset == n * r.step { return }
        }
        runs.append(Run(first: count, offset: range.location, length: range.length, step: 0))
    }
    subscript(_ index: Int) -> Range<Int> {
        var lo = 0, hi = runs.count
        while lo + 1 < hi {
            let mid = (lo + hi) / 2
            if runs[mid].first <= index { lo = mid } else { hi = mid }
        }
        let r = runs[lo]
        let start = r.offset + (index - r.first) * r.step
        return start..<(start + r.length)
    }
    func range(_ index: Int) -> NSRange { NSRange(self[index]) }
    func lowerBound(_ start: Int) -> Int {
        var lo = 0, hi = count
        while lo < hi {
            let m = (lo + hi) / 2
            if self[m].lowerBound < start { lo = m + 1 } else { hi = m }
        }
        return lo
    }
    func next(_ selection: NSRange, forward: Bool, skipEmpty: Bool, wrap: Bool) -> NSRange? {
        guard !isEmpty else { return nil }
        if forward {
            var i = lowerBound(NSMaxRange(selection))
            if skipEmpty && i < count && range(i) == selection { i += 1 }
            return i < count ? range(i) : wrap ? range(0) : nil
        }
        var i = lowerBound(selection.location + 1) - 1
        while i >= 0 && (self[i].upperBound > selection.location || skipEmpty && range(i) == selection) { i -= 1 }
        return i >= 0 ? range(i) : wrap ? range(count-1) : nil
    }

    static func scan(buffer: GapBuffer, query: String, search: TextSearch, scopes: [NSRange]?,
                     cancelled: @escaping () -> Bool, preview: @escaping (FindIndex) -> Void) -> FindIndex {
        var result = FindIndex(), sent = false
        func record(_ range: NSRange) {
            guard scopes?.contains(where: { range.location >= $0.location && NSMaxRange(range) <= NSMaxRange($0) }) ?? true else { return }
            result.append(range)
            if !sent { sent = true; preview(result) }
        }
        let options = search.options
        if buffer.compactASCII && !options.regex && !options.wholeWord && !query.isEmpty &&
            query.utf8.count <= 1024 && query.utf8.allSatisfy({ $0 < 128 }) {
            func fold(_ c: UInt8) -> UInt8 { !options.caseSensitive && (65...90).contains(c) ? c + 32 : c }
            let needle = query.utf8.map(fold)
            var cursor = 0
            // Read ahead across page boundaries but never report a hit twice.
            while cursor <= buffer.count - needle.count && !cancelled() {
                let start = cursor, stop = min(buffer.count - needle.count + 1, start + 262144)
                let part = buffer.substring(start..<(stop + needle.count - 1))
                part.utf8.withContiguousStorageIfAvailable { bytes in
                    while cursor < stop {
                        let i = cursor - start
                        if fold(bytes[i]) == needle[0] {
                            var j = 1
                            while j < needle.count && fold(bytes[i+j]) == needle[j] { j += 1 }
                            if j == needle.count {
                                record(NSRange(location: cursor, length: j))
                                cursor += j
                                continue
                            }
                        }
                        cursor += 1
                    }
                }
                if cursor == start { break }
            }
        } else {
            let text = buffer.substring(0..<buffer.count)
            guard !cancelled() else { return result }
            search.expression.enumerateMatches(in: text, options: .reportProgress, range: NSRange(location: 0, length: buffer.count)) { match, _, stop in
                if cancelled() { stop.pointee = true }
                else if let match { record(match.range) }
            }
        }
        return result
    }
}

/// A single active snapshot bounds memory across tabs. Workers never access
/// live documents, views or a mutable selection.
final class FindWorker {
    struct Key: Equatable {
        let mode: UUID, generation: Int, query: String, options: SearchOptions, scopes: [NSRange]?
    }
    private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        return queue
    }()
    private(set) var key: Key?
    private(set) var result: FindIndex?
    private(set) var scans = 0
    var pendingStep: Bool?
    var incrementalStart: Int?
    var selectAll = false
    func cancel() {
        queue.cancelAllOperations()
        key = nil
        result = nil
        pendingStep = nil
        incrementalStart = nil
        selectAll = false
    }
    deinit { queue.cancelAllOperations() }
    func start(_ key: Key, buffer: GapBuffer, search: TextSearch, incremental: Int? = nil,
               receive: @escaping (FindIndex, Bool) -> Void) {
        guard self.key != key else {
            if let incremental { incrementalStart = incremental }
            if let result { receive(result, true) }
            return
        }
        cancel()
        self.key = key
        incrementalStart = incremental
        scans += 1
        let operation = BlockOperation()
        operation.addExecutionBlock { [weak operation, weak self] in
            guard let operation, !operation.isCancelled else { return }
            func send(_ index: FindIndex, complete: Bool) {
                DispatchQueue.main.async { [weak self] in
                    guard let self, !operation.isCancelled, self.key == key else { return }
                    if complete { self.result = index }
                    receive(index, complete)
                }
            }
            let index = FindIndex.scan(buffer: buffer, query: key.query, search: search, scopes: key.scopes,
                                       cancelled: { operation.isCancelled }, preview: { send($0, complete: false) })
            if !operation.isCancelled { send(index, complete: true) }
        }
        queue.addOperation(operation)
    }
}
