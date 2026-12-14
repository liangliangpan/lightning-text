import AppKit

/// Positions in the current buffer. A deletion belongs to a boundary, so
/// the following line can still have its own addition or edit indicator.
struct GitLineMarks {
    var changed = IndexSet()
    var added = IndexSet()
    var deleted = IndexSet()
    var isEmpty: Bool { changed.isEmpty && added.isEmpty && deleted.isEmpty }

    static func compare(_ base: String, _ buffer: String) -> GitLineMarks {
        var marks = GitLineMarks()
        if base == buffer || Task.isCancelled { return marks }
        guard base.utf8.count <= 262144, buffer.utf8.count <= 262144,
              base.utf8.lazy.filter({ $0 == 10 }).prefix(8192).count < 8192 else { return marks }
        if base.isEmpty {
            let breaks = buffer.utf8.reduce(0) { $0 + ($1 == 10 ? 1 : 0) }
            marks.added = IndexSet(integersIn: 0..<(breaks + (buffer.hasSuffix("\n") ? 0 : 1)))
            return marks
        }
        if buffer.isEmpty { marks.deleted.insert(0); return marks }
        guard let diff = TabDiff.compare(base, buffer, cancelled: { Task.isCancelled }) else { return marks }
        var next = 0
        for row in diff.rows {
            if let line = row.right {
                if row.kind == .changed { marks.changed.insert(line) }
                if row.kind == .added { marks.added.insert(line) }
                next = line + 1
            } else { marks.deleted.insert(next) }
        }
        return marks
    }

    func draw(line: Int, last: Bool, firstRow: Bool, x: CGFloat, y: CGFloat, height: CGFloat) {
        if isEmpty { return }
        if changed.contains(line) || added.contains(line) {
            (changed.contains(line) ? NSColor.systemBlue : NSColor.systemGreen).setFill()
            NSRect(x: x, y: y, width: 3, height: height + 0.25).fill()
        }
        let above = firstRow && deleted.contains(line)
        guard above || (last && deleted.contains(line + 1)) else { return }
        let mid = above ? (line == 0 ? max(y + 3, 3) : y) : y + height - 2
        let triangle = NSBezierPath()
        triangle.move(to: NSPoint(x: x - 1, y: mid - 3.5))
        triangle.line(to: NSPoint(x: x + 5, y: mid))
        triangle.line(to: NSPoint(x: x - 1, y: mid + 3.5))
        triangle.close()
        NSColor.systemRed.setFill()
        triangle.fill()
    }
}

/// Keep a baseline only while this view is attached. Debounce before taking
/// a buffer snapshot. Keystrokes reuse HEAD and never spawn Git processes.
final class GitLineTracker {
    private let url: URL
    private var task: Task<Void, Never>?
    private var generation = -1
    private var loaded = false
    private var baseline: String?
    private(set) var marks = GitLineMarks()

    init(url: URL) { self.url = url }
    deinit { task?.cancel() }

    private static func inWorktree(_ url: URL) -> Bool {
        var folder = url.deletingLastPathComponent()
        while folder.path.count > 1 && !Task.isCancelled {
            if folder.lastPathComponent == ".git" { return false }
            if FileManager.default.fileExists(atPath: folder.appendingPathComponent(".git").path) { return true }
            folder.deleteLastPathComponent()
        }
        return false
    }

    private static func readHead(_ url: URL) async -> String? {
        guard inWorktree(url), !Task.isCancelled else { return nil }
        let selector = NSSelectorFromString("gutterBase:")
        guard let factory = await MainActor.run(body: { GitHistoryPlugin.factory }),
              factory.responds(to: selector), !Task.isCancelled,
              let text = factory.perform(selector, with: url)?.takeUnretainedValue() as? String else { return nil }
        let source = text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
        return Document.normalizeNewlines(source)
    }

    @MainActor func schedule(_ editor: EditorView, reload: Bool) {
        let revision = editor.document.generation
        guard reload || revision != generation else { return }
        generation = revision
        task?.cancel()
        if reload { loaded = false; baseline = nil }
        let cached = baseline, needsHead = !loaded, path = url
        if !needsHead && cached == nil { return }
        task = Task.detached(priority: .utility) { [weak self, weak editor] in
            do { try await Task.sleep(nanoseconds: 240_000_000) } catch { return }
            let base = needsHead ? await Self.readHead(path) : cached
            guard !Task.isCancelled else { return }
            let snapshot: GapBuffer? = await MainActor.run { [weak editor] in
                guard base != nil, let editor, editor.window != nil, editor.document.generation == revision,
                      editor.document.url == path, !Task.isCancelled else { return nil }
                return editor.document.buffer
            }
            let value: GitLineMarks
            if let base, let snapshot {
                value = GitLineMarks.compare(base, snapshot.substring(0..<snapshot.count))
            } else { value = GitLineMarks() }
            await MainActor.run { [weak self, weak editor] in
                guard let self, let editor, !Task.isCancelled, editor.document.generation == revision,
                      editor.document.url == path else { return }
                self.baseline = base
                self.loaded = true
                self.task = nil
                let draw = !self.marks.isEmpty || !value.isEmpty
                self.marks = value
                if draw { editor.setNeedsDisplay(NSRect(x: 0, y: 0, width: editor.gutterWidth, height: editor.bounds.height)) }
            }
        }
    }

    func tracks(_ file: URL) -> Bool { url == file }
}
