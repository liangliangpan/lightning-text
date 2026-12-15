import Foundation

struct SearchSource {
    let id: String
    let url: URL?
    let title: String
    let text: String
    var isCurrent: Bool = false
    var stamp: DiskStamp?
    // Copy-on-write input for the search worker. Hits never keep large buffers alive.
    var buffer: GapBuffer?
    var generation: Int?
}

struct ProjectSearchHit {
    let source: SearchSource
    let range: NSRange
    let line: Int
    let column: Int
    let preview: String
}

struct ProjectSearchResult {
    var hits: [ProjectSearchHit] = []
    var scanned = 0
    enum Reason {
        case size, read, link, binary, changed, visual, context
        var title: String {
            switch self {
            case .context: return T("Needs full-file search (high memory use)", "需全文搜索（内存占用较高）")
            case .size: return T("Over 16 MiB", "超过 16 MiB")
            case .read: return T("Cannot read file", "无法读取")
            case .link: return T("Symbolic link", "符号链接")
            case .binary: return T("Binary or unknown encoding", "二进制或未知编码")
            case .changed: return T("Changed during search", "搜索期间已更改")
            case .visual: return T("Visual document", "可视化文档")
            }
        }
    }
    var omissions: [(url: URL, reason: Reason)] = []
    var deferredTabs: [String] = []
    var needsFullSearch: Bool { !deferredTabs.isEmpty || omissions.contains { $0.reason == .context } }
    var skipped: Int { omissions.count + deferredTabs.count }
    var readOnly: Bool { limited || hits.contains { $0.source.stamp != nil } }
    var limited = false
}

enum ProjectSearch {
    static let fileLimit = 16 * 1024 * 1024
    static let resultLimit = 10_000

    static func expression(_ query: String, regex: Bool, caseSensitive: Bool, wholeWord: Bool) throws -> NSRegularExpression {
        try TextSearch(query, options: SearchOptions(regex: regex, caseSensitive: caseSensitive, wholeWord: wholeWord)).expression
    }

    static func search(root: URL?, snapshots: [SearchSource], expression: NSRegularExpression,
                       scope: SearchScope? = nil, excludedSuffixes: [String] = [],
                       includeLarge: Bool = false, singleLine: Bool = false, allowFullSearch: Bool = false, cancelled: () -> Bool) -> ProjectSearchResult {
        var result = ProjectSearchResult()
        let open = Set(snapshots.compactMap { $0.url?.standardizedFileURL.path })
        func searchSource(_ source: SearchSource, text: String? = nil, window: inout SearchWindow, final: Bool = true) {
            let input = window.prefix + (text ?? source.text)
            let string = input as NSString
            let length = string.length
            // Retain the query, a lookaround scalar and preview space. Case
            // folding can expand a Unicode scalar, so allow more than one unit.
            let reserve = max(256, 4 * expression.pattern.utf16.count + 4)
            if !final && length <= reserve + 128 { window.prefix = input; return }
            var boundary = final ? length : length - reserve
            if !final && UTF16.isTrailSurrogate(string.character(at: boundary)) { boundary -= 1 }
            var cut = final ? 0 : boundary - 96
            if cut > 0 && UTF16.isTrailSurrogate(string.character(at: cut)) { cut -= 1 }
            var starts = [0], nextLine = window.line, nextColumn = window.column + cut
            for (i, c) in input.utf16.enumerated() {
                if i & 16383 == 0 && cancelled() { return }
                if c == 10 {
                    starts.append(i + 1)
                    if i < cut { nextLine += 1; nextColumn = cut - i }
                }
            }
            let from = max(0, window.resume - window.offset)
            var resume = window.offset + boundary
            let offset = window.offset, line = window.line, column = window.column
            expression.enumerateMatches(in: input, options: [.reportProgress, .withTransparentBounds],
                range: NSRange(location: from, length: length - from)) { match, _, stop in
                if cancelled() { stop.pointee = true; return }
                guard let match else { return }
                if !final && match.range.location >= boundary { stop.pointee = true; return }
                if result.hits.count >= resultLimit {
                    result.limited = true
                    stop.pointee = true
                    return
                }
                resume = max(resume, offset + NSMaxRange(match.range))
                var low = 0, high = starts.count
                while low + 1 < high {
                    let mid = (low + high) / 2
                    if starts[mid] <= match.range.location { low = mid } else { high = mid }
                }
                let end = low + 1 < starts.count ? starts[low + 1] - 1 : length
                var previewStart = max(starts[low], match.range.location - 80)
                if previewStart < length && UTF16.isTrailSurrogate(string.character(at: previewStart)) { previewStart -= 1 }
                var previewEnd = min(end, previewStart + 240)
                if previewEnd < length && UTF16.isTrailSurrogate(string.character(at: previewEnd)) { previewEnd -= 1 }
                let preview = string.substring(with: NSRange(location: previewStart, length: max(0, previewEnd - previewStart)))
                result.hits.append(ProjectSearchHit(source: source,
                    range: NSRange(location: match.range.location + offset, length: match.range.length), line: low + line,
                    column: match.range.location - starts[low] + (low == 0 ? column : 1), preview: preview))
            }
            if !final {
                window = SearchWindow(prefix: string.substring(from: cut), offset: offset+cut, line: nextLine,
                                      column: nextColumn, resume: resume)
            }
        }
        for snapshot in snapshots where scope?.contains(snapshot.url, title: snapshot.title, isOpen: true, isCurrent: snapshot.isCurrent) ?? true {
            if cancelled() || result.limited { break }
            var source = snapshot
            var window = SearchWindow()
            if let buffer = source.buffer {
                source.buffer = nil
                if singleLine {
                    var pos = 0
                    while pos < buffer.count && !cancelled() && !result.limited {
                        var end = min(pos + blockSize, buffer.count)
                        if end < buffer.count && UTF16.isTrailSurrogate(buffer.unit(at: end)) { end -= 1 }
                        autoreleasepool {
                            searchSource(source, text: buffer.substring(pos..<end), window: &window, final: end == buffer.count)
                        }
                        pos = end
                    }
                } else if allowFullSearch {
                    autoreleasepool { searchSource(source, text: buffer.substring(0..<buffer.count), window: &window) }
                } else {
                    result.deferredTabs.append(source.title)
                    continue
                }
            } else { searchSource(source, window: &window) }
            result.scanned += 1
        }
        let files = scope?.diskFiles(cancelled: cancelled) ?? root.map { ProjectFile.scan($0, cancelled: cancelled) } ?? []
        for file in files {
            if cancelled() || result.limited { break }
            let url = file.url
            func skip(_ reason: ProjectSearchResult.Reason) { result.omissions.append((url, reason)) }
            guard !open.contains(url.standardizedFileURL.path) else { continue }
            if WebDocumentBuffer.recognizesDiagram(url) || excludedSuffixes.contains(where: { file.name.lowercased().hasSuffix($0) }) {
                skip(.visual); continue
            }
            guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isSymbolicLinkKey]), let size = values.fileSize
            else { skip(.read); continue }
            if values.isSymbolicLink == true { skip(.link); continue }
            if size > fileLimit && !includeLarge { skip(.size); continue }
            let stamp = size > fileLimit ? DiskStamp(url) : nil
            let start = result.hits.count
            let source = SearchSource(id: url.path, url: url, title: file.relativePath, text: "", stamp: stamp)
            do {
                var streamed = false
                if stamp != nil && singleLine {
                    var window = SearchWindow()
                    streamed = try streamUTF8(url, stop: { cancelled() || result.limited }) { text, final in
                        searchSource(source, text: text, window: &window, final: final)
                    }
                }
                if !streamed {
                    // Regex and multiline patterns need the full context. Use the editor's
                    // decoder for other encodings; never retain a large file in its hits.
                    result.hits.removeSubrange(start...)
                    guard !cancelled() else { break }
                    if stamp != nil && !allowFullSearch { skip(.context); continue }
                    let bytes = try Data(contentsOf: url)
                    if bytes.count > fileLimit && stamp == nil { skip(.changed); continue }
                    guard let doc = Document.decode(bytes, url: url) else { skip(.binary); continue }
                    let text = doc.string(in: 0..<doc.length)
                    let snapshot = stamp != nil ? source : SearchSource(id: url.path, url: url, title: file.relativePath, text: text)
                    var window = SearchWindow()
                    searchSource(snapshot, text: text, window: &window)
                }
                if let stamp, stamp != DiskStamp(url) {
                    result.hits.removeSubrange(start...)
                    skip(.changed)
                } else { result.scanned += 1 }
            } catch {
                result.hits.removeSubrange(start...)
                skip(.read)
            }
        }
        return result
    }

    private struct SearchWindow {
        var prefix = ""
        var offset = 0, line = 1, column = 1, resume = 0
    }
    static let blockSize = 512 * 1024

    // Never wait for a newline. Only a split scalar and a possible CRLF
    // cross the byte boundary. SearchWindow handles the match boundary.
    private static func streamUTF8(_ url: URL, stop: () -> Bool, consume: (String, Bool) -> Void) throws -> Bool {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var pending = Data(), first = true
        while !stop() {
            let done: Bool? = try autoreleasepool {
                let block = try file.read(upToCount: blockSize) ?? Data()
                var data = pending
                data.append(block)
                if first && data.starts(with: [0xef,0xbb,0xbf]) { data.removeFirst(3) }
                first = false
                var end = data.endIndex
                if !block.isEmpty && !data.isEmpty {
                    if data.last == 13 { end -= 1 }
                    else {
                        var lead = end - 1
                        while lead > data.startIndex && end-lead < 4 && data[lead] & 0xc0 == 0x80 { lead -= 1 }
                        let b = data[lead]
                        let count = b >= 0xf0 ? 4 : (b >= 0xe0 ? 3 : (b >= 0xc0 ? 2 : 1))
                        if end-lead < count { end = lead }
                    }
                }
                let complete = data[..<end]
                // Iterate the contiguous bytes once. Data's element subscript
                // dispatch is expensive when checking every byte of a log.
                let text = complete.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> String? in
                    for byte in bytes where byte < 32 || byte == 127 {
                        if byte != 9 && byte != 10 && byte != 12 && byte != 13 { return nil }
                    }
                    return String(bytes: bytes, encoding: .utf8)
                }
                guard let text else { return false }
                pending = Data(data[end...])
                consume(Document.normalizeNewlines(text), block.isEmpty)
                return block.isEmpty ? true : nil
            }
            if let done { return done }
        }
        return true
    }
}
