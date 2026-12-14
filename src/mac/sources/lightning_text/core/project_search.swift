import Foundation

struct SearchSource {
    let id: String
    let url: URL?
    let title: String
    let text: String
    var isCurrent: Bool = false
    var stamp: DiskStamp?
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
        case size, read, link, binary, changed, visual
        var title: String {
            switch self {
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
    var skipped: Int { omissions.count }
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
                       includeLarge: Bool = false, singleLine: Bool = false, cancelled: () -> Bool) -> ProjectSearchResult {
        var result = ProjectSearchResult()
        let open = Set(snapshots.compactMap { $0.url?.standardizedFileURL.path })
        func searchSource(_ source: SearchSource, text chunk: String? = nil, offset: Int = 0, firstLine: Int = 1) -> Int {
            guard !cancelled(), !result.limited else { return 0 }
            let input = chunk ?? source.text
            let text = input as NSString
            var starts = [0]
            for (i, c) in input.utf16.enumerated() where c == 10 {
                if cancelled() { return 0 }
                starts.append(i + 1)
            }
            expression.enumerateMatches(in: input, options: [.reportProgress],
                range: NSRange(location: 0, length: text.length)) { match, _, stop in
                if cancelled() { stop.pointee = true; return }
                guard let match else { return }
                if result.hits.count >= resultLimit {
                    result.limited = true
                    stop.pointee = true
                    return
                }
                var low = 0, high = starts.count
                while low + 1 < high {
                    let mid = (low + high) / 2
                    if starts[mid] <= match.range.location { low = mid } else { high = mid }
                }
                let end = low + 1 < starts.count ? starts[low + 1] - 1 : text.length
                let previewStart = max(starts[low], match.range.location - 80)
                let preview = text.substring(with: NSRange(location: previewStart, length: min(240, max(0, end - previewStart))))
                result.hits.append(ProjectSearchHit(source: source,
                    range: NSRange(location: match.range.location + offset, length: match.range.length), line: low + firstLine,
                    column: match.range.location - starts[low] + 1, preview: preview))
            }
            return starts.count - 1
        }
        for source in snapshots where scope?.contains(source.url, title: source.title, isOpen: true, isCurrent: source.isCurrent) ?? true {
            result.scanned += 1
            _ = searchSource(source)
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
                    var offset = 0, line = 1
                    streamed = try streamUTF8(url, stop: { cancelled() || result.limited }) { text in
                        line += searchSource(source, text: text, offset: offset, firstLine: line)
                        offset += text.utf16.count
                    }
                }
                if !streamed {
                    // Regex and multiline patterns need the full context. Use the editor's
                    // decoder for other encodings; never retain a large file in its hits.
                    result.hits.removeSubrange(start...)
                    guard !cancelled() else { break }
                    let bytes = try Data(contentsOf: url)
                    if bytes.count > fileLimit && stamp == nil { skip(.changed); continue }
                    guard let doc = Document.decode(bytes, url: url) else { skip(.binary); continue }
                    let text = doc.string(in: 0..<doc.length)
                    let snapshot = stamp != nil ? source : SearchSource(id: url.path, url: url, title: file.relativePath, text: text)
                    _ = searchSource(snapshot, text: text)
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

    // Cut only after complete LF/CRLF lines so Unicode scalars and matches stay intact.
    private static func streamUTF8(_ url: URL, stop: () -> Bool, consume: (String) -> Void) throws -> Bool {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var pending = Data(), first = true
        while !stop() {
            let block = try file.read(upToCount: 512 * 1024) ?? Data()
            pending.append(block)
            if first && pending.starts(with: [0xef, 0xbb, 0xbf]) { pending.removeFirst(3) }
            first = false
            if block.isEmpty && pending.isEmpty { break }
            if !block.isEmpty && !block.contains(10) { continue }
            let end = block.isEmpty ? pending.endIndex : pending.lastIndex(of: 10)! + 1
            let data = pending[..<end]
            guard !data.contains(where: { ($0 < 32 && ![9, 10, 12, 13].contains($0)) || $0 == 127 }),
                  let text = String(data: data, encoding: .utf8) else { return false }
            consume(Document.normalizeNewlines(text))
            pending = Data(pending[end...])
            if block.isEmpty { break }
        }
        return true
    }
}
