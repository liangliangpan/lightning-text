import Foundation
import Darwin

/// Lives only for one Goto panel. No index files, watchers or startup work.
struct ProjectSymbols {
    final class File {
        let url: URL
        let path: String
        let folded: String
        let stamp: DiskStamp?
        let generation: Int?

        init(_ file: ProjectFile, stamp: DiskStamp?, generation: Int?) {
            url = file.url
            path = file.relativePath
            folded = path.lowercased()
            self.stamp = stamp
            self.generation = generation
        }
    }
    struct Hit {
        let file: File
        let name: String
        let folded: String
        let kind: String
        let line: Int
        let column: Int
    }
    static let fileLimit = 2 * 1024 * 1024
    private static let hitLimit = 20_000
    private(set) var hits: [Hit] = []
    private(set) var skipped = 0
    private(set) var truncated = false
    private var budget = 128 * 1024 * 1024
    typealias Snapshot = (buffer: GapBuffer?, generation: Int)

    // Anchored, single-line declarations. Keep the common cases cheap even on
    // generated sources, and ignore whole comment blocks starting on their own line.
    private static let rules: [String:NSRegularExpression] = {
        var rules: [String:NSRegularExpression] = [:]
        func add(_ types: String, _ declaration: String, _ suffix: String = "") {
            let pattern = #"(?m)^[\t ]*+(?:/\*(?s:.*?)\*/|"# + declaration +
                #"[ \t]++\x60?([\p{L}_$][\w$]{0,255})\b"# + suffix + ")"
            let rule = try! NSRegularExpression(pattern: pattern)
            for ext in types.split(separator: " ") { rules[String(ext)] = rule }
        }
        add("swift", #"(?:@[\w.]+(?:\([^\r\n)]*\))?[ \t]+|(?:open|public|private|fileprivate|internal|package|final|static|override|mutating|nonisolated|indirect|required|convenience|class)[ \t]+)*(func|class|enum|struct|protocol|actor|extension|typealias|let|var)"#)
        add("py pyw pyi", #"(?:async[ \t]+)?(def|class)"#)
        add("js ts jsx tsx mjs cjs mts cts", #"(?:(?:export|default|declare|abstract|async)[ \t]+)*(function\*?|class|const|let|var|interface|type|enum|namespace)"#)
        add("go", #"(func|type|var|const)(?:[ \t]+\([^)\r\n]+\))?"#)
        add("rs", #"(?:(?:pub(?:\([^\r\n)]*\))?|async|unsafe)[ \t]+)*(fn|struct|trait|enum|type|impl|mod|const|static)"#)
        add("rb", #"(def|class|module)"#)
        add("kt kts php scala", #"(?:(?:public|private|protected|final|static|open|abstract|data|suspend|override)[ \t]+)*(class|object|interface|fun|function|trait|def|enum|typealias)"#)
        add("c cc cpp cxx h hh hpp hxx m mm java cs", #"(?:(?:public|private|protected|internal|final|static|inline|virtual|abstract|override|async|const|unsigned|extern)[ \t]+)*+((?!(?:return|new|throw|else|case)\b)[\w:<>*?]{1,96})"#, #"(?=[ \t]*\(|[^\r\n(;=]*[{:])"#)
        return rules
    }()

    init(root: URL, edited: [URL:Snapshot]) {
        var remaining = 20_000
        ProjectFile.walk(root, cancelled: { Task.isCancelled || truncated }) { file in
            guard let rule = Self.rules[file.url.pathExtension.lowercased()] else { return }
            guard remaining > 0 else { truncated = true; return }
            remaining -= 1
            autoreleasepool {
                let snapshot = edited[file.url]
                let text: String
                var stamp: DiskStamp?
                if let snapshot {
                    guard let buffer = snapshot.buffer else { skipped += 1; return }
                    budget -= buffer.count * 2
                    guard budget >= 0 else { truncated = true; return }
                    text = buffer.substring(0..<buffer.count)
                } else {
                    stamp = DiskStamp(file.url)
                    guard stamp?.isRegularFile == true, let source = read(file.url) else { skipped += 1; return }
                    text = source
                }
                let source = File(file, stamp: stamp, generation: snapshot?.generation)
                collect(text, source, rule)
            }
        }
    }

    private mutating func read(_ url: URL) -> String? {
        let fd = Darwin.open(url.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size <= Self.fileLimit else { return nil }
        guard info.st_size <= budget else { truncated = true; return nil }
        if info.st_size == 0 { return "" }
        guard var bytes = try? handle.read(upToCount: Int(info.st_size) + 1) else { return nil }
        budget -= bytes.count
        guard bytes.count == info.st_size, !bytes.contains(0) else { return nil }
        if bytes.starts(with: [0xef, 0xbb, 0xbf]) { bytes.removeFirst(3) }
        guard let text = String(data: bytes, encoding: .utf8) else { return nil }
        return bytes.contains(13) ? Document.normalizeNewlines(text) : text
    }

    private mutating func collect(_ text: String, _ file: File, _ rule: NSRegularExpression) {
        let string = text as NSString
        var lines: LineIndex?
        var matches = [Hit]()
        let remaining = Self.hitLimit - hits.count
        rule.enumerateMatches(in: text, range: NSRange(location: 0, length: string.length)) { result, _, stop in
            if Task.isCancelled { stop.pointee = true; return }
            guard let result, result.range(at: 2).location != NSNotFound else { return }
            let range = result.range(at: 2)
            if lines == nil { lines = LineIndex(units: Array(text.utf16)) }
            guard let lines else { return }
            let row = lines.lineIndex(for: range.location)
            let name = string.substring(with: range)
            let kind = string.substring(with: result.range(at: 1))
            matches.append(Hit(file: file, name: name, folded: name.lowercased(), kind: kind,
                               line: row + 1, column: range.location - lines.start(ofLine: row) + 1))
            if matches.count >= remaining { stop.pointee = true }
        }
        hits += matches
        if hits.count >= Self.hitLimit { truncated = true }
    }

    func filter(_ query: String) -> (rows: [Hit], total: Int) {
        let keys = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        let limit = 200
        if keys.isEmpty { return (Array(hits.prefix(limit)), hits.count) }
        var groups = [[Hit]](repeating: [], count: 4), total = 0
        for hit in hits {
            if Task.isCancelled { break }
            var rank = 3
            var matched = true
            for key in keys {
                if hit.folded == key { rank = 0 }
                else if hit.folded.hasPrefix(key) { rank = min(rank, 1) }
                else if hit.folded.contains(key) { rank = min(rank, 2) }
                else if !hit.file.folded.contains(key) { matched = false; break }
            }
            if !matched { continue }
            if groups[rank].count < limit { groups[rank].append(hit) }
            total += 1
        }
        return (Array(groups.joined().prefix(limit)), total)
    }
}
