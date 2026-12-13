import Foundation

struct SearchSource {
    let id: String
    let url: URL?
    let title: String
    let text: String
    var isCurrent: Bool = false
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
    var skipped = 0
    var limited = false
}

enum ProjectSearch {
    static let fileLimit = 16 * 1024 * 1024
    static let resultLimit = 10_000

    static func expression(_ query: String, regex: Bool, caseSensitive: Bool, wholeWord: Bool) throws -> NSRegularExpression {
        try TextSearch(query, options: SearchOptions(regex: regex, caseSensitive: caseSensitive, wholeWord: wholeWord)).expression
    }

    static func search(root: URL?, snapshots: [SearchSource], expression: NSRegularExpression,
                       scope: SearchScope? = nil, excludedSuffixes: [String] = [], cancelled: () -> Bool) -> ProjectSearchResult {
        var result = ProjectSearchResult()
        let open = Set(snapshots.compactMap { $0.url?.standardizedFileURL.path })
        func searchSource(_ source: SearchSource) {
            guard !cancelled(), !result.limited else { return }
            result.scanned += 1
            let text = source.text as NSString
            var starts = [0]
            for (i, c) in source.text.utf16.enumerated() where c == 10 { starts.append(i + 1) }
            expression.enumerateMatches(in: source.text, options: [.reportProgress],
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
                result.hits.append(ProjectSearchHit(source: source, range: match.range, line: low + 1,
                    column: match.range.location - starts[low] + 1, preview: preview))
            }
        }
        for source in snapshots where scope?.contains(source.url, title: source.title, isOpen: true, isCurrent: source.isCurrent) ?? true {
            searchSource(source)
        }
        let files = scope?.diskFiles(cancelled: cancelled) ?? root.map { ProjectFile.scan($0, cancelled: cancelled) } ?? []
        for file in files {
            if cancelled() || result.limited { break }
            guard !open.contains(file.url.standardizedFileURL.path), !WebDocumentBuffer.recognizesDiagram(file.url) else { continue }
            if !excludedSuffixes.isEmpty {
                let name = file.url.lastPathComponent.lowercased()
                if excludedSuffixes.contains(where: { name.hasSuffix($0) }) { continue }
            }
            guard let values = try? file.url.resourceValues(forKeys: [.fileSizeKey, .isSymbolicLinkKey]),
                  values.isSymbolicLink != true, let size = values.fileSize, size <= fileLimit,
                  let bytes = try? Data(contentsOf: file.url), bytes.count <= fileLimit,
                  let doc = Document.decode(bytes, url: file.url) else {
                result.skipped += 1
                continue
            }
            searchSource(SearchSource(id: file.url.path, url: file.url, title: file.relativePath,
                                      text: doc.string(in: 0..<doc.length)))
        }
        return result
    }
}
