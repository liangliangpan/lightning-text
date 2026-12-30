import AppKit
import CoreText

/// The text surface: Core Text rendering, carat/selection model, keyboard and
/// mouse handling, and a full NSTextInputClient for IME input.
final class EditorView: NSView, NSTextInputClient, EditorLayout {
    var document: Document {
        didSet {
            clearComposition()
            document.layout = self
            foldedLines.removeAll()
            syntaxDidChange()
            refreshGitLines(reload: true)
        }
    }

    weak var host: EditorHost?
    private(set) var gitLines: GitLineTracker?

    func refreshGitLines(reload: Bool = false) {
        guard window != nil, !isHiddenOrHasHiddenAncestor, settings.lineNumbers,
              let url = document.url, url.isFileURL, document.binary == nil, document.richText == nil,
              document.webDocument == nil, document.length <= 262144, document.lineCount <= 8192 else {
            if gitLines != nil { gitLines = nil; needsDisplay = true }
            return
        }
        if gitLines?.tracks(url) != true { gitLines = GitLineTracker(url: url) }
        gitLines?.schedule(self, reload: reload)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        refreshGitLines(reload: true)
    }

    override func viewDidHide() {
        super.viewDidHide()
        gitLines = nil
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        refreshGitLines(reload: true)
    }

    var scrollY: CGFloat = 0
    var caretAlwaysVisible = false
    private(set) var foldedLines: [Int: Range<Int>] = [:]
    private var foldGeneration = -1
    private var foldCandidates: [Int: Range<Int>] = [:]
    private var foldTask: Task<Void, Never>?
    private var foldDelay: DispatchWorkItem?
    private var foldCandidateGeneration = -1
    private var foldRequestGeneration = -1
    private var columnAnchor: (row: Int, x: CGFloat)?
    var showIndentGuides: Bool { settings.showIndentGuides }
    var highlightOccurrences: Bool { settings.highlightOccurrences }

    func prepareFolds() {
        foldTask?.cancel()
        foldDelay?.cancel()
        foldCandidates = Folding.ranges(in: document, tabSize: settings.tabSize)
        foldCandidateGeneration = document.generation
        foldRequestGeneration = document.generation
    }

    private func requestFolds() {
        guard foldRequestGeneration != document.generation else { return }
        foldTask?.cancel()
        foldDelay?.cancel()
        let generation = document.generation
        let identity = ObjectIdentifier(document)
        foldRequestGeneration = generation
        let work = DispatchWorkItem { [weak self] in
            guard let self, ObjectIdentifier(self.document) == identity, self.document.generation == generation else { return }
            let buffer = self.document.buffer, lines = self.document.lineIndex
            let syntax = self.document.syntax, size = self.settings.tabSize
            self.foldTask = Task.detached(priority: .utility) { [weak self] in
                let ranges = Folding.ranges(buffer: buffer, lines: lines, syntax: syntax,
                                            tabSize: size, cancelled: { Task.isCancelled })
                guard !Task.isCancelled else { return }
                await MainActor.run { [weak self] in
                    guard let self, !Task.isCancelled, ObjectIdentifier(self.document) == identity,
                          self.document.generation == generation else { return }
                    self.foldCandidates = ranges
                    self.foldCandidateGeneration = generation
                    self.needsDisplay = true
                }
            }
        }
        foldDelay = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    func fold(at line: Int? = nil, all: Bool = false) {
        guard !hasMarkedText() else { return }
        if foldCandidateGeneration != document.generation { prepareFolds() }
        let caretLine = line ?? document.lineIndex(for: document.selections.primary.head)
        let candidates = foldCandidates.filter { !foldedLines.keys.contains($0.key) &&
            (all || $0.key == caretLine || $0.value.contains(caretLine)) }
        let chosen = all ? candidates : candidates.filter { $0.key == candidates.keys.max() }
        guard !chosen.isEmpty else { return }
        for (start, range) in chosen { foldedLines[start] = range }
        foldGeneration = document.generation
        let head = document.selections.primary.head
        let hidden = foldedLines.filter { $0.value.contains(document.lineIndex(for: head)) }.keys.min()
        document.selections.setPrimary(.caret(hidden.map { document.lineContentEnd($0) } ?? head))
        wrapSignature = nil
        clampScroll()
        needsDisplay = true
        host?.documentDidChangeSelection(document)
    }

    func unfold(all: Bool = false) {
        let line = document.lineIndex(for: document.selections.primary.head)
        if all { foldedLines.removeAll() }
        else if let start = foldedLines.filter({ $0.key == line || $0.value.contains(line) }).keys.max() {
            foldedLines.removeValue(forKey: start)
        }
        wrapSignature = nil
        needsDisplay = true
    }

    private var mappedRows: Bool { isWrapping || !foldedLines.isEmpty }

    private func revealSelections() {
        let lines = document.selections.items.flatMap {
            [document.lineIndex(for: $0.start), document.lineIndex(for: $0.end)]
        }
        let previous = foldedLines.count
        foldedLines = foldedLines.filter { entry in !lines.contains(where: entry.value.contains) }
        if previous != foldedLines.count { wrapSignature = nil }
    }


    /// Benchmark helpers.
    func forceTokenizeAll() {
        for line in 0..<document.lineIndex.lineCount {
            _ = document.tokens(forLine: line)
        }
    }

    /// Test hooks: hit testing and scrollbar state without synthesizing events.
    func offsetAtPoint(_ point: NSPoint) -> Int { offsetAt(point: point) }

    struct ScrollbarState {
        var vertical: Bool
        var horizontal: Bool
        var verticalKnob: NSRect
        var horizontalKnob: NSRect
    }

    var scrollbarState: ScrollbarState {
        ScrollbarState(vertical: verticalScrollbarVisible,
                       horizontal: horizontalScrollbarVisible,
                       verticalKnob: verticalKnobRect(),
                       horizontalKnob: horizontalKnobRect())
    }

    func beginScrollbarDragForTesting(at point: NSPoint) -> Bool { beginScrollbarDrag(at: point) }
    func scrollToTopForTesting() {
        scrollY = 0
        scrollX = 0
        needsDisplay = true
    }
    func continueScrollbarDragForTesting(to point: NSPoint) { continueScrollbarDrag(to: point) }
    func endScrollbarDragForTesting() { scrollbarDrag = nil }

    /// Test helper: the point (in view space) at a line/column.
    func pointFor(line: Int, column: Int) -> NSPoint {
        let clamped = min(column, document.lineContentRange(line).count)
        let offset = document.offset(line: line, column: clamped)
        let rowIndex = row(forOffset: offset)
        let row = visualRow(rowIndex)
        return NSPoint(x: textOriginX + xInRow(line: line, column: clamped, row: row) - scrollX,
                       y: CGFloat(rowIndex) * lineHeight - scrollY + lineHeight / 2)
    }

    func layoutForBench() {
        for rowIndex in firstVisibleRow...lastVisibleRow {
            let row = visualRow(rowIndex)
            let columns = visibleColumns(row)
            _ = renderedSegment(line: row.line, start: columns.lowerBound, end: columns.upperBound)
        }
    }
    private(set) var scrollX: CGFloat = 0
    private var caretVisible = true
    private var blinkTimer: Timer?
    private var pendingChord: Character?
    private var chordTimestamp: TimeInterval = 0

    // Selection drag state
    private var dragAnchor: Int?
    private var dragMoved = false

    // IME
    private var markedText: NSAttributedString?
    private var markedTextRange: NSRange = NSRange(location: NSNotFound, length: 0)
    private var markedSelection = NSRange(location: NSNotFound, length: 0)
    private var markedReplacements: SelectionSet?
    private var markedGeneration = -1
    private var keyWasHandled = false

    // Finding
    var findQuery: String = ""
    var findMatches = FindIndex()

    private var lineCacheGeneration = -1
    private struct SegmentKey: Hashable {
        var line: Int
        var start: Int
        var end: Int
    }
    private var segmentCache: [SegmentKey: RenderedLine] = [:]
    private(set) var maximumShapedRunForTesting = 0
    var foldAnalysisGenerationForTesting: Int { foldCandidateGeneration }
    private var xCache: [Int: SparseLineLayout] = [:]
    private var xCacheGeneration = -1

    private struct RenderedLine {
        var runs: [(line: CTLine, x: CGFloat, color: CGColor)]
        var width: CGFloat
    }

    let minimapCloseButton = PanelCloseButton(label: "Close Minimap", setting: \.showMinimap)

    init(document: Document) {
        self.document = document
        super.init(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        document.layout = self
        // A full redraw can include the other pane and the split divider.
        applyBoundsClipping()
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        addSubview(minimapCloseButton)
        layoutMinimapButton()
        NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged), name: .lightningTextSettingsChanged, object: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        blinkTimer?.invalidate()
        foldTask?.cancel()
        foldDelay?.cancel()
        NotificationCenter.default.removeObserver(self)
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { true }
    override func becomeFirstResponder() -> Bool {
        restartBlink()
        return true
    }
    override func resignFirstResponder() -> Bool {
        unmarkText()
        inputContext?.discardMarkedText()
        blinkTimer?.invalidate()
        blinkTimer = nil
        caretVisible = true
        needsDisplay = true
        return true
    }

    @objc private func settingsChanged() {
        refreshGitLines()
        layoutMinimapButton()
        invalidateAll()
        clampScroll()
        scrollToCaret()
        needsLayout = true
        needsDisplay = true
    }

    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = abs(newSize.width - bounds.width) > 0.5
        super.setFrameSize(newSize)
        layoutMinimapButton()
        if widthChanged {
            clampScroll()
            needsDisplay = true
        }
    }

    private func layoutMinimapButton() {
        minimapCloseButton.isHidden = minimapWidth == 0 || bounds.height < minimapTop
        minimapCloseButton.frame = NSRect(x: max(0, bounds.width - scrollbarThickness - 26),
                                          y: 3, width: 22, height: 22)
    }

    // A syntax switch changes token colors and folding rules without
    // advancing the document's text generation.
    func syntaxDidChange() {
        foldTask?.cancel()
        foldDelay?.cancel()
        foldRequestGeneration = -1
        foldCandidateGeneration = -1
        invalidateAll()
    }

    func invalidateAll() {
        widestGeneration = -1
        segmentCache.removeAll(keepingCapacity: true)
        xCache.removeAll(keepingCapacity: true)
        lineCacheGeneration = -1
        xCacheGeneration = -1
        wrapSignature = nil
        needsDisplay = true
    }

    // MARK: - Metrics

    private var settings: EditorSettings { SettingsStore.shared.settings }

    // Resolving a font and its glyph advances costs far more than the
    // arithmetic around it, so the metrics are cached until the face, size or
    // padding changes.
    private var cachedFace = ""
    private var cachedSize: CGFloat = -1
    private var cachedPadding: CGFloat = -1
    private var cachedFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    private var cachedCharWidth: CGFloat = 0
    private var cachedLineHeight: CGFloat = 0

    private func refreshMetricsIfNeeded() {
        let face = settings.fontFace
        let size = settings.fontSize
        let padding = settings.linePadding
        guard face != cachedFace || size != cachedSize || padding != cachedPadding || cachedCharWidth == 0 else { return }
        cachedFace = face
        cachedSize = size
        cachedPadding = padding
        cachedFont = settings.font
        cachedCharWidth = settings.charWidth
        cachedLineHeight = settings.lineHeight
    }

    private var font: NSFont {
        refreshMetricsIfNeeded()
        return cachedFont
    }

    private var lineHeight: CGFloat {
        refreshMetricsIfNeeded()
        return cachedLineHeight
    }

    var lineHeightForPreview: CGFloat { lineHeight }

    private var charWidth: CGFloat {
        refreshMetricsIfNeeded()
        return cachedCharWidth
    }

    var gutterWidth: CGFloat {
        let digits = max(2, String(document.lineCount).count)
        return ceil(CGFloat(digits) * charWidth) + 32
    }

    var textOriginX: CGFloat { settings.lineNumbers ? gutterWidth + 4 : 6 }

    private var minimapWidth: CGFloat { settings.showMinimap && bounds.width > 260 ? 78 : 0 }
    private var minimapLeft: CGFloat { bounds.width - minimapWidth }
    private var minimapLineHeight: CGFloat { 2.6 }
    private var minimapCharWidth: CGFloat { 0.9 }
    private var minimapTop: CGFloat { 28 }
    private var minimapFrame: NSRect {
        NSRect(x: minimapLeft, y: 2, width: minimapWidth - scrollbarThickness, height: verticalTrack.height - 4)
    }

    // Move the map only by the rows that don't fit. Pin the last page while
    // scrolling past the end so the extra editor space never displaces text.
    private func minimapRows(in frame: NSRect) -> Range<Int> {
        let capacity = max(0, Int((frame.maxY - 1 - minimapTop) / minimapLineHeight))
        let count = rowCount
        guard count > capacity else { return 0..<count }
        let travel = max(1, CGFloat(count) * lineHeight - bounds.height)
        let progress = min(1, max(0, scrollY / travel))
        let first = Int((CGFloat(count - capacity) * progress).rounded())
        return first..<(first + capacity)
    }

    var visibleLineCount: Int { max(1, Int(bounds.height / lineHeight)) }

    // MARK: - Visual rows (word wrap)

    /// One screen row: either a whole document line, or one wrapped piece of it.
    struct VisualRow {
        var line: Int
        var startColumn: Int
        var endColumn: Int
    }

    /// Cache only column ranges. Inserting or deleting a preceding newline
    /// moves an unchanged line to a new index without remeasuring its rows.
    /// A nil entry means the whole line fits on one row.
    private typealias WrappedColumns = ContiguousArray<Range<Int>>
    private var lineRows: [WrappedColumns?] = []
    /// Prefix sums of row counts: index `line` is the first screen row of that
    /// line, with a sentinel at `lineCount`.
    private var lineRowStart: [Int] = []
    private var totalRows: Int = 0
    private var wrapSignature: (generation: Int, width: CGFloat, lineCount: Int)?

    /// Width available for text; the minimap and the scrollbar gutter are not
    /// part of it, and a wrapped row never spills over them.
    private var bodyWrapWidth: CGFloat {
        let reserved = max(minimapWidth, scrollbarThickness + 2)
        let right = bounds.width - reserved - 4
        return max(charWidth * 8, right - textOriginX)
    }

    private var isWrapping: Bool {
        settings.wordWrap && bounds.width > charWidth * 16
    }

    private func ensureRows() {
        if foldGeneration != document.generation, !foldedLines.isEmpty {
            foldedLines.removeAll()
            wrapSignature = nil
        }
        guard mappedRows else {
            if !lineRows.isEmpty {
                lineRows.removeAll(keepingCapacity: true)
                lineRowStart.removeAll(keepingCapacity: true)
                totalRows = 0
            }
            wrapSignature = nil
            return
        }
        let width = isWrapping ? bodyWrapWidth : 1_000_000_000
        let lineCount = document.lineCount
        if let signature = wrapSignature,
           signature.generation == document.generation,
           signature.lineCount == lineCount,
           abs(signature.width - width) < 0.5 {
            return
        }

        // Typing inside a wrapped document only changes one line; splice the
        // recomputed rows into the cached array instead of re-measuring every
        // line, which keeps keystrokes O(lines) instead of O(characters).
        let previous = wrapSignature
        let canSplice = foldedLines.isEmpty && previous != nil
            && abs(previous!.width - width) < 0.5
            && document.generation == previous!.generation + 1
            && previous!.lineCount == lineRows.count
            && lineRowStart.count == lineRows.count + 1
            && document.lastEditOldLines != nil
            && document.lastEditNewLines != nil

        if canSplice,
           let oldRange = document.lastEditOldLines,
           let newRange = document.lastEditNewLines,
           oldRange.lowerBound >= 0, oldRange.upperBound <= lineRows.count,
           newRange.lowerBound >= 0, newRange.upperBound <= lineCount {
            var rows = Array(lineRows[0..<oldRange.lowerBound])
            rows.reserveCapacity(lineCount)
            for line in newRange { rows.append(measureRows(line: line, width: width)) }
            if oldRange.upperBound < lineRows.count {
                rows.append(contentsOf: lineRows[oldRange.upperBound...])
            }
            if rows.count < lineCount {
                rows.append(contentsOf: Array(repeating: nil, count: lineCount - rows.count))
            } else if rows.count > lineCount {
                rows.removeLast(rows.count - lineCount)
            }
            lineRows = rows
            rebuildRowStarts(from: max(0, newRange.lowerBound))
        } else {
            var rows: [WrappedColumns?] = []
            rows.reserveCapacity(lineCount)
            var hidden = IndexSet()
            for range in foldedLines.values { hidden.insert(integersIn: range) }
            for line in 0..<lineCount {
                rows.append(hidden.contains(line) ? [] : (isWrapping ? measureRows(line: line, width: width) : nil))
            }
            lineRows = rows
            rebuildRowStarts(from: 0)
        }
        wrapSignature = (document.generation, width, lineCount)
    }

    private func rowCount(ofLine line: Int) -> Int {
        guard line >= 0, line < lineRows.count, let rows = lineRows[line] else { return 1 }
        return rows.count
    }

    /// Recompute the row prefix sums from `line` on; lines before it are
    /// unchanged, so their sums are reused.
    private func rebuildRowStarts(from line: Int) {
        var from = line
        if lineRowStart.count != lineRows.count + 1 {
            lineRowStart = Array(repeating: 0, count: lineRows.count + 1)
            // A size change invalidates everything after the first line.
            from = 0
        }
        from = max(0, min(from, lineRows.count))
        var index = from
        var running = from == 0 ? 0 : lineRowStart[from]
        while index < lineRows.count {
            lineRowStart[index] = running
            running += rowCount(ofLine: index)
            index += 1
        }
        lineRowStart[lineRows.count] = running
        totalRows = running
    }

    /// Split one line into screen rows, or `nil` when it fits on a single row.
    private func measureRows(line: Int, width: CGFloat) -> WrappedColumns? {
        let length = document.lineContentRange(line).count
        if length == 0 { return nil }
        // Short fixed-width ASCII lines need no coordinate cache.
        if font.isFixedPitch, CGFloat(length) * charWidth <= width {
            let start = document.lineStart(line)
            if document.buffer.simpleColumns(start..<(start + length)) { return nil }
        }
        let geometry = lineGeometry(line)
        var rows: WrappedColumns = []
        let lineStart = document.lineStart(line)
        var start = 0
        while start < length {
            var end = max(start + 1, geometry.column(at: geometry.x(at: start) + width, nearest: false))
            end = min(length, end)
            if end < length {
                var index = end
                while index > start + 1 {
                    let unit = document.buffer.unit(at: lineStart + index - 1)
                    if unit == 32 || unit == 9 { end = index; break }
                    index -= 1
                }
                let cluster = geometry.graphemeRange(end)
                if end > cluster.lowerBound {
                    end = cluster.lowerBound > start ? cluster.lowerBound : cluster.upperBound
                }
            }
            rows.append(start..<end)
            start = end
        }
        return rows.count > 1 ? rows : nil
    }

    /// Number of screen rows in the document.
    var rowCount: Int {
        ensureRows()
        return mappedRows ? totalRows : document.lineCount
    }

    private func visualRow(_ index: Int) -> VisualRow {
        ensureRows()
        guard mappedRows else {
            let line = min(max(index, 0), max(0, document.lineCount - 1))
            return VisualRow(line: line, startColumn: 0, endColumn: document.lineContentRange(line).count)
        }
        guard totalRows > 0, !lineRows.isEmpty else { return VisualRow(line: 0, startColumn: 0, endColumn: 0) }
        let row = min(max(index, 0), totalRows - 1)
        // Last line whose first row is at or before `row`.
        var low = 0
        var high = lineRows.count - 1
        var line = 0
        while low <= high {
            let mid = (low + high) / 2
            if lineRowStart[mid] <= row {
                line = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        if let rows = lineRows[line] {
            let offset = row - lineRowStart[line]
            let columns = rows[min(max(offset, 0), rows.count - 1)]
            return VisualRow(line: line, startColumn: columns.lowerBound, endColumn: columns.upperBound)
        }
        return VisualRow(line: line, startColumn: 0, endColumn: document.lineContentRange(line).count)
    }

    /// Screen rows occupied by one document line.
    private func rowRange(forLine line: Int) -> Range<Int> {
        ensureRows()
        guard mappedRows, lineRowStart.count == lineRows.count + 1, !lineRows.isEmpty else {
            return line..<(line + 1)
        }
        let clamped = min(max(line, 0), lineRows.count - 1)
        let start = lineRowStart[clamped]
        return start..<lineRowStart[clamped + 1]
    }

    /// The screen row holding `offset`.
    func row(forOffset offset: Int) -> Int {
        ensureRows()
        guard mappedRows else { return document.lineIndex(for: offset) }
        let line = document.lineIndex(for: offset)
        let column = offset - document.lineStart(line)
        let rows = rowRange(forLine: line)
        guard line >= 0, line < lineRows.count, let stored = lineRows[line] else { return rows.lowerBound }
        var result = rows.lowerBound
        for (index, row) in stored.enumerated() where column >= row.lowerBound {
            result = rows.lowerBound + index
        }
        return result
    }

    /// X offset of a column relative to the start of its screen row.
    private func xInRow(line: Int, column: Int, row: VisualRow) -> CGFloat {
        let geometry = lineGeometry(line)
        return geometry.x(at: column) - geometry.x(at: row.startColumn)
    }

    var contentHeight: CGFloat {
        let base = CGFloat(rowCount) * lineHeight
        let slack = settings.scrollPastEnd ? max(0, bounds.height - lineHeight * 2) : 0
        return base + slack
    }

    private var firstVisibleRow: Int { max(0, Int(floor(scrollY / lineHeight))) }
    private var lastVisibleRow: Int {
        min(rowCount - 1, Int(ceil((scrollY + bounds.height) / lineHeight)) + 1)
    }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric) }

    // MARK: - Geometry helpers (EditorLayout)

    func xForOffset(_ offset: Int) -> CGFloat {
        let line = document.lineIndex(for: offset)
        let column = offset - document.lineStart(line)
        return xForColumn(line: line, column: column) - scrollX
    }

    func offset(forX x: CGFloat, line: Int) -> Int {
        column(forX: x + scrollX, line: line).map { document.offset(line: line, column: $0) } ?? document.lineStart(line)
    }

    func xForColumn(line: Int, column: Int) -> CGFloat {
        textOriginX + lineGeometry(line).x(at: column)
    }

    private func lineGeometry(_ line: Int) -> SparseLineLayout {
        if xCacheGeneration != document.generation {
            xCache.removeAll(keepingCapacity: true)
            xCacheGeneration = document.generation
        }
        if let cached = xCache[line] { return cached }
        let start = document.lineStart(line), length = document.lineContentRange(line).count
        let font = self.font, cell = charWidth, tabWidth = charWidth * CGFloat(max(1, settings.tabSize))
        let fixed = font.isFixedPitch
        var advances: [String: CGFloat] = [:]
        // Only Unicode lines need a composed-character map. ASCII giant lines
        // keep the allocation-free path and sparse checkpoints.
        var unicodeLine: NSString?
        var cachedCluster: Range<Int>?
        let clusterAt: (Int) -> Range<Int> = { [document] index in
            guard index < length else { return length..<length }
            if let cachedCluster, cachedCluster.contains(index) { return cachedCluster }
            let unit = document.buffer.unit(at: start + index)
            if unit < 128, (index == 0 || document.buffer.unit(at: start + index - 1) < 128),
               (index + 1 == length || document.buffer.unit(at: start + index + 1) < 128) {
                return index..<(index + 1)
            }
            if unicodeLine == nil { unicodeLine = document.lineText(line) as NSString }
            let cluster = unicodeLine!.rangeOfComposedCharacterSequence(at: index)
            let result = cluster.location..<NSMaxRange(cluster)
            cachedCluster = result
            return result
        }
        let geometry = SparseLineLayout(length: length, graphemeRange: clusterAt) { [document] range, base in
            var offsets = [base]
            offsets.reserveCapacity(range.count + 1)
            var x = base
            for index in range {
                let unit = document.buffer.unit(at: start + index)
                let cluster = clusterAt(index)
                if index + 1 == cluster.upperBound {
                    if unit == 9 { x = (floor(x / tabWidth) + 1) * tabWidth }
                    else if cluster.count == 1 && unit <= 127 && fixed { x += cell }
                    else if cluster.count > 8192 { x += cell }
                    else {
                        let character = document.string(in: (start + cluster.lowerBound)..<(start + cluster.upperBound))
                        let advance = advances[character] ?? (character as NSString).size(withAttributes: [.font: font]).width
                        advances[character] = advance
                        x += advance
                    }
                }
                offsets.append(x)
            }
            return offsets
        }
        if xCache.count >= 128 { xCache.removeAll(keepingCapacity: true) }
        xCache[line] = geometry
        return geometry
    }

    private func column(forX x: CGFloat, line: Int) -> Int? {
        let geometry = lineGeometry(line), target = x - textOriginX
        let column = geometry.column(at: target)
        guard column < geometry.length else { return column }
        let range = geometry.graphemeRange(column)
        let lower = range.lowerBound, upper = range.upperBound
        guard column > lower else { return column }
        return abs(geometry.x(at: lower) - target) <= abs(geometry.x(at: upper) - target) ? lower : upper
    }

    /// Bound shaping to the visible horizontal range, including a small
    /// overscan. The full line remains available to selection/search/save.
    private func visibleColumns(_ row: VisualRow) -> Range<Int> {
        let geometry = lineGeometry(row.line)
        let base = geometry.x(at: row.startColumn)
        var lower = max(row.startColumn, geometry.column(at: base + max(0, scrollX - 64), nearest: false))
        var upper = min(row.endColumn, geometry.column(at: base + scrollX + max(0, bounds.width - textOriginX) + 64) + 1)
        lower = min(lower, row.endColumn)
        upper = min(row.endColumn, max(lower, min(upper, lower + 8192)))
        if lower < row.endColumn { lower = max(row.startColumn, geometry.graphemeRange(lower).lowerBound) }
        if upper < row.endColumn {
            let cluster = geometry.graphemeRange(upper)
            if upper > cluster.lowerBound { upper = min(row.endColumn, cluster.upperBound) }
        }
        return lower..<min(upper, lower + 8192)
    }

    var cachedPositionsForTesting: Int { xCache.values.reduce(0) { $0 + $1.cachedPositions } }

    // Search results are ordered and non-overlapping. Skip offscreen hits, including
    // those on the same long line, before asking the layout for glyph positions.
    private func findRects(in row: VisualRow, columns: Range<Int>, bottom: CGFloat)
        -> (others: [CGRect], current: CGRect?) {
        let base = document.lineStart(row.line)
        let first = base + columns.lowerBound, last = base + columns.upperBound
        var i = 0, end = findMatches.count
        while i < end {
            let mid = (i + end) / 2
            if findMatches[mid].upperBound < first { i = mid + 1 } else { end = mid }
        }
        let selection = document.selections.primary
        var others: [CGRect] = []
        var current: CGRect?
        while i < findMatches.count, findMatches[i].lowerBound <= last {
            let hit = findMatches[i]
            i += 1
            let a = max(first, hit.lowerBound), b = min(last, hit.upperBound)
            // A zero-width hit or a matched newline gets one marker, never two at a wrap.
            if a == b {
                guard (hit.isEmpty || hit.contains(a)), a < last || a == document.lineContentEnd(row.line) else { continue }
            }
            let left = textOriginX + xInRow(line: row.line, column: a - base, row: row) - scrollX
            let right = textOriginX + xInRow(line: row.line, column: b - base, row: row) - scrollX
            let rect = CGRect(x: left, y: bottom, width: max(2, right - left), height: lineHeight)
            if hit == selection.start..<selection.end { current = rect }
            else { others.append(rect) }
        }
        return (others, current)
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        discardStaleComposition()
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.clip(to: dirtyRect)
        requestFolds()
        let theme = Theme.shared
        theme.color("background").setFill()
        dirtyRect.fill()

        if lineCacheGeneration != document.generation {
            segmentCache.removeAll(keepingCapacity: true)
            lineCacheGeneration = document.generation
        }

        _ = rowCount
        let firstRow = max(firstVisibleRow, Int(floor((max(0, dirtyRect.minY) + scrollY) / lineHeight)))
        let lastRow = min(lastVisibleRow, Int(floor((dirtyRect.maxY + scrollY) / lineHeight)))
        guard document.lineCount > 0, firstRow <= lastRow else {
            return
        }
        let firstLine = visualRow(firstRow).line
        let lastLine = visualRow(lastRow).line

        let caretLines = Set(document.selections.items.map { document.lineIndex(for: $0.head) })
        let bodyRight = bounds.width

        // Current line highlight
        if settings.highlightLine {
            theme.color("lineHighlight").setFill()
            for rowIndex in firstRow...lastRow where caretLines.contains(visualRow(rowIndex).line) {
                let y = CGFloat(rowIndex) * lineHeight - scrollY
                NSRect(x: textOriginX - 2, y: y, width: max(0, bodyRight - textOriginX + 2), height: lineHeight).fill()
            }
        }

        if findQuery.isEmpty { drawOccurrences(firstRow: firstRow, lastRow: lastRow) }

        // Selections
        for selection in document.selections.items where !selection.isEmpty {
            let startLine = document.lineIndex(for: selection.start)
            let endLine = document.lineIndex(for: selection.end)
            guard startLine <= lastLine, endLine >= firstLine else { continue }
            theme.color("selection").setFill()
            for line in max(firstLine, startLine)...min(lastLine, endLine) {
                let lineStart = document.lineStart(line)
                let lineEnd = document.lineContentEnd(line)
                let from = max(selection.start, lineStart) - lineStart
                let to = min(selection.end, lineEnd) - lineStart
                if to < from { continue }
                for rowIndex in rowRange(forLine: line).clamped(to: firstRow..<(lastRow + 1)) {
                    let row = visualRow(rowIndex)
                    let a = max(from, row.startColumn)
                    let b = min(to, row.endColumn)
                    guard b >= a else { continue }
                    let x1 = textOriginX + xInRow(line: line, column: a, row: row) - scrollX
                    let x2: CGFloat
                    if selection.end > lineEnd && b >= row.endColumn {
                        x2 = bodyRight
                    } else {
                        x2 = textOriginX + xInRow(line: line, column: b, row: row) - scrollX
                    }
                    let y = CGFloat(rowIndex) * lineHeight - scrollY
                    NSRect(x: x1, y: y, width: max(1, x2 - x1), height: lineHeight).fill()
                }
            }
        }

        // Guides use visual tab stops and the current horizontal scroll.
        if showIndentGuides {
            theme.color("invisibles").withAlphaComponent(0.35).setStroke()
            let path = NSBezierPath()
            for rowIndex in firstRow...lastRow {
                let row = visualRow(rowIndex)
                guard row.startColumn == 0 else { continue }
                for x in indentGuidePositions(line: row.line) where x >= textOriginX && x < minimapLeft {
                    let y = CGFloat(rowIndex) * lineHeight - scrollY
                    path.move(to: NSPoint(x: x, y: y))
                    path.line(to: NSPoint(x: x, y: y + lineHeight))
                }
            }
            path.lineWidth = 1
            path.stroke()
        }

        // Text
        ctx.saveGState()
        ctx.textMatrix = .identity
        ctx.translateBy(x: 0, y: bounds.height)
        ctx.scaleBy(x: 1, y: -1)

        let ascent = ceil(font.ascender) + settings.linePadding
        let hasSelectionInk = settings.currentTheme.colors["selectionForeground"] != nil
        for rowIndex in firstRow...lastRow {
            let row = visualRow(rowIndex)
            let columns = visibleColumns(row)
            let rendered = renderedSegment(line: row.line, start: columns.lowerBound, end: columns.upperBound)
            let rowBase = lineGeometry(row.line).x(at: row.startColumn)
            guard !rendered.runs.isEmpty || !findMatches.isEmpty else { continue }
            let top = CGFloat(rowIndex) * lineHeight - scrollY
            let baselineFromTop = top + ascent
            let baseline = bounds.height - baselineFromTop
            let bottom = bounds.height - top - lineHeight
            func drawRuns(ink: CGColor? = nil) {
                for run in rendered.runs {
                    let x = textOriginX + run.x - rowBase - scrollX
                    if x > bounds.width { break }
                    ctx.setFillColor(ink ?? run.color)
                    ctx.textPosition = CGPoint(x: x, y: baseline)
                    CTLineDraw(run.line, ctx)
                }
            }
            drawRuns()
            if hasSelectionInk {
                let start = document.lineStart(row.line)
                let rects = document.selections.items.compactMap { selection -> CGRect? in
                    let from = max(row.startColumn, selection.start - start)
                    let to = min(row.endColumn, selection.end - start)
                    guard to > from else { return nil }
                    let left = textOriginX + xInRow(line: row.line, column: from, row: row) - scrollX
                    let right = textOriginX + xInRow(line: row.line, column: to, row: row) - scrollX
                    return CGRect(x: left, y: bottom, width: right - left, height: lineHeight)
                }
                if !rects.isEmpty {
                    ctx.saveGState()
                    ctx.clip(to: rects)
                    drawRuns(ink: theme.color("selectionForeground").cgColor)
                    ctx.restoreGState()
                }
            }
            if !findMatches.isEmpty {
                let hits = findRects(in: row, columns: columns, bottom: bottom)
                func paint(_ rects: [CGRect], background: String, foreground: String) {
                    guard !rects.isEmpty else { return }
                    ctx.saveGState()
                    ctx.setFillColor(theme.color(background).cgColor)
                    ctx.fill(rects)
                    ctx.clip(to: rects)
                    drawRuns(ink: theme.color(foreground).cgColor)
                    ctx.restoreGState()
                }
                paint(hits.others, background: "findMatchBackground", foreground: "findHighlightForeground")
                if let current = hits.current {
                    paint([current], background: "findCurrentBackground", foreground: "findCurrentForeground")
                    ctx.setFillColor(theme.color("findCurrentForeground").cgColor)
                    ctx.fill(CGRect(x: current.minX, y: bottom, width: current.width, height: 1.5))
                }
            }
        }
        ctx.restoreGState()

        for rowIndex in firstRow...lastRow {
            let row = visualRow(rowIndex)
            if row.endColumn == document.lineContentRange(row.line).count,
               let range = foldedLines[row.line] {
                let x = textOriginX + xInRow(line: row.line, column: row.endColumn, row: row) - scrollX + 8
                (" ⋯ " + String(range.count) + " lines" as NSString).draw(at: NSPoint(x: x, y: CGFloat(rowIndex) * lineHeight - scrollY),
                    withAttributes: [.font: font, .foregroundColor: theme.chromeColor("accent")])
            }
        }

        // Carets
        if markedText == nil, caretVisible || caretAlwaysVisible || document.selections.count > 1 {
            theme.color("caret").setFill()
            for selection in document.selections.items {
                let head = selection.head
                let rowIndex = row(forOffset: head)
                guard rowIndex >= firstRow - 1 && rowIndex <= lastRow + 1 else { continue }
                let row = visualRow(rowIndex)
                let line = document.lineIndex(for: head)
                let x = textOriginX + xInRow(line: line, column: head - document.lineStart(line), row: row) - scrollX
                let y = CGFloat(rowIndex) * lineHeight - scrollY
                NSRect(x: x, y: y + 1, width: 2, height: lineHeight - 2).fill()
            }
        }

        // IME marked text
        if let markedText {
            drawMarkedText(markedText, ctx: ctx)
        }

        // The gutter stays fixed when carets and fold labels scroll off the left edge.
        if settings.lineNumbers, dirtyRect.minX < gutterWidth {
            drawGutter(ctx: ctx, firstRow: firstRow, lastRow: lastRow)
        }
        if dirtyRect.maxX >= minimapLeft { drawMinimap() }
        if dirtyRect.maxX >= bounds.width - scrollbarThickness || dirtyRect.maxY >= bounds.height - scrollbarThickness {
            drawScrollbars()
        }
    }

    private func drawEmptyState() {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12),
            .foregroundColor: Theme.shared.color("comment"),
        ]
        let message = NSAttributedString(string: "Open a file with ⌘O, or drop one here.", attributes: attributes)
        message.draw(at: NSPoint(x: 24, y: 24))
    }

    private func drawGutter(ctx: CGContext, firstRow: Int, lastRow: Int) {
        let theme = Theme.shared
        let gutterRect = NSRect(x: 0, y: 0, width: gutterWidth, height: bounds.height)
        theme.color("gutterBackground").setFill()
        gutterRect.fill()
        theme.color("gutterDivider").setFill()
        NSRect(x: gutterWidth - 1, y: 0, width: 1, height: bounds.height).fill()

        let font = self.font
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: theme.color("gutterForeground"),
        ]
        let current = Set(document.selections.items.map { document.lineIndex(for: $0.head) })
        for rowIndex in firstRow...lastRow {
            let row = visualRow(rowIndex)
            gitLines?.marks.draw(line: row.line, last: rowIndex == rowCount - 1, firstRow: row.startColumn == 0,
                                 x: gutterWidth - 5, y: CGFloat(rowIndex) * lineHeight - scrollY, height: lineHeight)
            // Wrapped continuations keep an empty gutter, like Sublime.
            guard row.startColumn == 0 else { continue }
            let line = row.line
            let number = "\(line + 1)"
            let attributed = NSAttributedString(string: number, attributes: attributes)
            let size = attributed.size()
            let y = CGFloat(rowIndex) * lineHeight - scrollY + (lineHeight - size.height) / 2
            let x = gutterWidth - 22 - size.width
            var attrs = attributes
            if current.contains(line) {
                attrs[.foregroundColor] = theme.color("foreground").withAlphaComponent(0.85)
            }
            NSAttributedString(string: number, attributes: attrs).draw(at: NSPoint(x: x, y: y))
            if foldCandidateGeneration == document.generation, foldCandidates[line] != nil {
                let collapsed = foldedLines[line] != nil
                let symbol = collapsed ? "▸" : "▾"
                NSAttributedString(string: symbol, attributes: [
                    .font: NSFont.systemFont(ofSize: 12),
                    .foregroundColor: collapsed ? theme.chromeColor("accent") : theme.color("gutterForeground")
                ]).draw(at: NSPoint(x: gutterWidth - 16, y: y))
            }
        }
    }

    private func drawMarkedText(_ text: NSAttributedString, ctx: CGContext) {
        guard let selection = markedReplacements?.primary else { return }
        let line = document.lineIndex(for: selection.start)
        let rowIndex = row(forOffset: selection.start)
        let row = visualRow(rowIndex)
        let x = textOriginX + xInRow(line: line, column: selection.start - document.lineStart(line), row: row) - scrollX
        let y = CGFloat(rowIndex) * lineHeight - scrollY
        let mutable = NSMutableAttributedString(attributedString: text)
        let range = NSRange(location: 0, length: mutable.length)
        mutable.addAttributes([
            .font: font,
            .foregroundColor: Theme.shared.color("foreground"),
        ], range: range)
        let marked = NSRange(location: markedTextRange.location - selection.start, length: markedTextRange.length)
        mutable.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: marked)
        if markedSelection.length > 0 {
            mutable.addAttribute(.backgroundColor, value: Theme.shared.color("selection"),
                range: NSRange(location: markedSelection.location - selection.start, length: markedSelection.length))
        }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.clip(to: CGRect(x: textOriginX, y: 0, width: max(0, minimapLeft - textOriginX), height: bounds.height))
        Theme.shared.color("background").setFill()
        let pendingWidth = mutable.size().width
        NSRect(x: x, y: y, width: max(0, minimapLeft - x), height: lineHeight).fill()
        // While the document remains unchanged, move the visible suffix after
        // the preedit instead of painting pinyin on top of existing characters.
        if self.row(forOffset: selection.end) == rowIndex {
            let column = selection.end - document.lineStart(line)
            let geometry = lineGeometry(line)
            let suffixBase = geometry.x(at: column)
            let end = min(row.endColumn, column + 8192,
                          geometry.column(at: suffixBase + max(0, minimapLeft - x - pendingWidth) + 64) + 1)
            let suffix = renderedSegment(line: line, start: column, end: max(column, end))
            ctx.saveGState()
            ctx.textMatrix = .identity
            ctx.translateBy(x: 0, y: bounds.height)
            ctx.scaleBy(x: 1, y: -1)
            for run in suffix.runs {
                ctx.setFillColor(run.color)
                ctx.textPosition = CGPoint(x: x + pendingWidth + run.x - suffixBase,
                    y: bounds.height - y - ceil(font.ascender) - settings.linePadding)
                CTLineDraw(run.line, ctx)
            }
            ctx.restoreGState()
        }
        mutable.draw(at: NSPoint(x: x, y: y + 2))
        let caret = markedSelection.location - selection.start
        let caretX = x + mutable.attributedSubstring(from: NSRange(location: 0, length: caret)).size().width
        Theme.shared.color("caret").setFill()
        NSRect(x: caretX, y: y + 1, width: 2, height: lineHeight - 2).fill()
    }

    private func drawMinimap() {
        guard minimapWidth > 0 else { return }
        let theme = Theme.shared
        let width = minimapWidth
        let left = minimapLeft

        theme.chromeColor("minimapBackground").setFill()
        NSRect(x: left, y: 0, width: width, height: bounds.height).fill()
        // Frame the map and its close button together, clear of the scrollbar tracks.
        let frame = minimapFrame
        guard frame.size.height > 1 else { return }
        let outline = NSBezierPath(roundedRect: frame.insetBy(dx: 0.5, dy: 0.5), xRadius: 5, yRadius: 5)
        theme.chromeColor("minimapBorder").setStroke()
        outline.lineWidth = 1
        outline.stroke()

        // Keep the fixed close button clear of both the map and the scrollbar.
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: frame.insetBy(dx: 1, dy: 1), xRadius: 4, yRadius: 4).addClip()
        let rows = minimapRows(in: frame)
        NSBezierPath(rect: NSRect(x: left, y: minimapTop, width: width,
                                  height: CGFloat(rows.count) * minimapLineHeight)).addClip()
        defer { NSGraphicsContext.restoreGraphicsState() }
        let maxX = frame.maxX - 3
        for index in rows {
            let y = minimapTop + CGFloat(index - rows.lowerBound) * minimapLineHeight
            let row = visualRow(index)
            let tokens = document.tokens(forLine: row.line).tokens
            if tokens.isEmpty {
                // Plain text and unknown extensions produce no tokens, so map
                // the row's visible columns with a single muted bar instead of
                // leaving the strip blank.
                let width = CGFloat(row.endColumn - row.startColumn) * minimapCharWidth
                if width > 0 {
                    theme.color("foreground").withAlphaComponent(0.4).setFill()
                    NSRect(x: left + 3, y: y, width: min(width, maxX - left - 3), height: 1.4).fill()
                }
            } else {
                for token in tokens {
                    let start = max(row.startColumn, token.start)
                    let end = min(row.endColumn, token.end)
                    guard end > start else { continue }
                    let x = left + 3 + CGFloat(start - row.startColumn) * minimapCharWidth
                    if x > maxX { break }
                    let w = max(1, CGFloat(end - start) * minimapCharWidth)
                    theme.color(for: token.role).withAlphaComponent(0.8).setFill()
                    NSRect(x: x, y: y, width: min(w, maxX - x), height: 1.4).fill()
                }
            }
        }

        theme.chromeColor("minimapViewport").setFill()
        let indicatorY = minimapTop + (scrollY / lineHeight - CGFloat(rows.lowerBound)) * minimapLineHeight
        let indicatorHeight = bounds.height / lineHeight * minimapLineHeight
        NSRect(x: left + 1, y: indicatorY, width: frame.width - 2, height: indicatorHeight).fill()
    }

    // MARK: - Scrollbars

    private enum ScrollbarAxis { case vertical, horizontal }

    private var scrollbarDrag: (axis: ScrollbarAxis, origin: CGFloat, value: CGFloat)?
    private let scrollbarThickness: CGFloat = 11
    private let scrollbarKnobThickness: CGFloat = 7
    private let scrollbarMinimumKnob: CGFloat = 28

    private var verticalScrollbarVisible: Bool {
        contentHeight > bounds.height + 0.5 && bounds.height > 40
    }

    private var horizontalScrollbarVisible: Bool {
        !isWrapping && horizontalOverflow > 0.5 && bounds.width > 80
    }

    private var horizontalOverflow: CGFloat {
        guard !isWrapping else { return 0 }
        return max(0, widestLine + textOriginX + 24 - minimapLeft)
    }

    private var verticalTrack: NSRect {
        let height = bounds.height - (horizontalScrollbarVisible ? scrollbarThickness : 0)
        return NSRect(x: bounds.width - scrollbarThickness, y: 0, width: scrollbarThickness, height: height)
    }

    private var horizontalTrack: NSRect {
        let right = bounds.width - (verticalScrollbarVisible ? scrollbarThickness : 0)
        return NSRect(x: 0, y: bounds.height - scrollbarThickness, width: right, height: scrollbarThickness)
    }

    private var maximumScrollY: CGFloat { max(0, contentHeight - bounds.height) }
    private var maximumScrollX: CGFloat { max(0, horizontalOverflow) }

    private func verticalKnobRect() -> NSRect {
        let track = verticalTrack
        let visibleFraction = bounds.height / max(bounds.height, contentHeight)
        let knobHeight = max(scrollbarMinimumKnob, track.height * min(1, visibleFraction))
        let travel = max(0, track.height - knobHeight)
        let progress = maximumScrollY > 0 ? min(1, max(0, scrollY / maximumScrollY)) : 0
        return NSRect(x: track.maxX - scrollbarKnobThickness,
                      y: track.minY + travel * progress,
                      width: scrollbarKnobThickness,
                      height: knobHeight)
    }

    private func horizontalKnobRect() -> NSRect {
        let track = horizontalTrack
        let contentWidth = bounds.width + maximumScrollX
        let visibleFraction = bounds.width / max(bounds.width, contentWidth)
        let knobWidth = max(scrollbarMinimumKnob, track.width * min(1, visibleFraction))
        let travel = max(0, track.width - knobWidth)
        let progress = maximumScrollX > 0 ? min(1, max(0, scrollX / maximumScrollX)) : 0
        return NSRect(x: track.minX + travel * progress,
                      y: track.maxY - scrollbarKnobThickness,
                      width: knobWidth,
                      height: scrollbarKnobThickness)
    }

    private func drawScrollbars() {
        let theme = Theme.shared
        let active = scrollbarDrag != nil

        if verticalScrollbarVisible {
            let track = verticalTrack
            theme.chromeColor("scrollbarTrack").setFill()
            NSRect(x: track.maxX - scrollbarKnobThickness, y: track.minY,
                   width: scrollbarKnobThickness, height: track.height).fill()
            let knob = verticalKnobRect()
            theme.chromeColor(active ? "scrollbarThumbActive" : "scrollbarThumb").setFill()
            NSBezierPath(roundedRect: knob, xRadius: knob.width / 2, yRadius: knob.width / 2).fill()
        }

        if horizontalScrollbarVisible {
            let track = horizontalTrack
            theme.chromeColor("scrollbarTrack").setFill()
            NSRect(x: track.minX, y: track.maxY - scrollbarKnobThickness,
                   width: track.width, height: scrollbarKnobThickness).fill()
            let knob = horizontalKnobRect()
            theme.chromeColor(active ? "scrollbarThumbActive" : "scrollbarThumb").setFill()
            NSBezierPath(roundedRect: knob, xRadius: knob.height / 2, yRadius: knob.height / 2).fill()
        }
    }

    /// Returns true when the event was consumed by a scrollbar.
    private func beginScrollbarDrag(at point: NSPoint) -> Bool {
        if verticalScrollbarVisible, point.x >= bounds.width - scrollbarThickness {
            let knob = verticalKnobRect()
            let track = verticalTrack
            if knob.insetBy(dx: -3, dy: -3).contains(point) {
                scrollbarDrag = (.vertical, point.y, scrollY)
            } else if track.contains(point) {
                let travel = max(1, track.height - knob.height)
                let progress = min(1, max(0, (point.y - track.minY - knob.height / 2) / travel))
                scrollY = progress * maximumScrollY
                scrollbarDrag = (.vertical, point.y, scrollY)
            } else {
                return false
            }
            needsDisplay = true
            return true
        }
        if horizontalScrollbarVisible, point.y >= bounds.height - scrollbarThickness,
           point.x < bounds.width - (verticalScrollbarVisible ? scrollbarThickness : 0) {
            let knob = horizontalKnobRect()
            let track = horizontalTrack
            if knob.insetBy(dx: -3, dy: -3).contains(point) {
                scrollbarDrag = (.horizontal, point.x, scrollX)
            } else if track.contains(point) {
                let travel = max(1, track.width - knob.width)
                let progress = min(1, max(0, (point.x - track.minX - knob.width / 2) / travel))
                scrollX = progress * maximumScrollX
                scrollbarDrag = (.horizontal, point.x, scrollX)
            } else {
                return false
            }
            needsDisplay = true
            return true
        }
        return false
    }

    private func continueScrollbarDrag(to point: NSPoint) {
        guard let drag = scrollbarDrag else { return }
        switch drag.axis {
        case .vertical:
            let knob = verticalKnobRect()
            let travel = max(1, verticalTrack.height - knob.height)
            let delta = point.y - drag.origin
            scrollY = drag.value + delta / travel * maximumScrollY
        case .horizontal:
            let knob = horizontalKnobRect()
            let travel = max(1, horizontalTrack.width - knob.width)
            let delta = point.x - drag.origin
            scrollX = drag.value + delta / travel * maximumScrollX
        }
        clampScroll()
        needsDisplay = true
    }

    private func scrollbarAxis(at point: NSPoint) -> ScrollbarAxis? {
        if verticalScrollbarVisible, point.x >= bounds.width - scrollbarThickness { return .vertical }
        if horizontalScrollbarVisible, point.y >= bounds.height - scrollbarThickness { return .horizontal }
        return nil
    }

    private func scrollMinimap(to point: NSPoint) {
        guard point.y >= minimapTop else { return }
        let rows = minimapRows(in: minimapFrame)
        let row = CGFloat(rows.lowerBound) + (point.y - minimapTop) / minimapLineHeight
        let target = max(0, row * lineHeight - bounds.height * 0.45)
        setScroll(y: target)
        needsDisplay = true
    }

    private func renderedSegment(line: Int, start: Int, end: Int) -> RenderedLine {
        let key = SegmentKey(line: line, start: start, end: end)
        if let cached = segmentCache[key] { return cached }
        let tokens = document.tokens(forLine: line)
        let geometry = lineGeometry(line)
        let lineStart = document.lineStart(line)
        let theme = Theme.shared
        var runs: [(line: CTLine, x: CGFloat, color: CGColor)] = []
        var width: CGFloat = 0

        func makeRun(_ range: Range<Int>, _ role: TokenRole) {
            let lower = max(range.lowerBound, start)
            let upper = min(range.upperBound, min(end, geometry.length))
            guard upper > lower else { return }
            let substring = document.string(in: (lineStart + lower)..<(lineStart + upper))
            maximumShapedRunForTesting = max(maximumShapedRunForTesting, upper - lower)
            // A single shaped line serves syntax, selection and both search styles.
            let attributes: [NSAttributedString.Key: Any] = [
                .font: theme.font(for: role), .kern: 0,
                NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
            ]
            let attributed = NSAttributedString(string: substring, attributes: attributes)
            let ctLine = CTLineCreateWithAttributedString(attributed)
            runs.append((ctLine, geometry.x(at: lower), theme.color(for: role).cgColor))
            width = max(width, geometry.x(at: upper))
        }

        var cursor = start
        for token in tokens.tokens {
            guard token.end > start, token.start < end else { continue }
            let runStart = max(cursor, max(start, min(token.start, end)))
            let runEnd = max(runStart, min(token.end, end))
            if runStart > cursor { makeRun(cursor..<runStart, .plain) }
            if runEnd > runStart { makeRun(runStart..<runEnd, token.role) }
            cursor = max(cursor, runEnd)
        }
        if cursor < end { makeRun(cursor..<end, .plain) }

        let rendered = RenderedLine(runs: runs, width: width)
        if segmentCache.count > 256 { segmentCache.removeAll(keepingCapacity: true) }
        segmentCache[key] = rendered
        return rendered
    }

    // MARK: - EditorLayout vertical navigation

    func verticalNeighbor(from offset: Int, rowDelta: Int, goalX: CGFloat?) -> (offset: Int, goalX: CGFloat)? {
        ensureRows()
        guard rowCount > 0 else { return nil }
        let startRow = row(forOffset: offset)
        let targetRow = min(max(0, startRow + rowDelta), rowCount - 1)
        let line = document.lineIndex(for: offset)
        let startRowInfo = visualRow(startRow)
        let goal = goalX ?? (textOriginX + xInRow(line: line,
                                                  column: offset - document.lineStart(line),
                                                  row: startRowInfo) - scrollX)
        let row = visualRow(targetRow)
        let base = lineGeometry(row.line).x(at: row.startColumn)
        let absoluteX = goal - textOriginX + scrollX + base
        var column = self.column(forX: absoluteX + textOriginX, line: row.line) ?? row.startColumn
        column = min(max(column, row.startColumn), row.endColumn)
        return (document.offset(line: row.line, column: column), goal)
    }

    func visualLineStart(_ offset: Int) -> Int? {
        ensureRows()
        guard isWrapping else { return nil }
        let row = visualRow(row(forOffset: offset))
        guard row.startColumn > 0 else { return nil }
        let lineStart = document.lineStart(row.line)
        let rowStart = lineStart + row.startColumn
        return offset == rowStart ? lineStart : rowStart
    }

    func visualLineEnd(_ offset: Int) -> Int? {
        ensureRows()
        guard isWrapping else { return nil }
        let row = visualRow(row(forOffset: offset))
        let lineStart = document.lineStart(row.line)
        let rowEnd = lineStart + row.endColumn
        if offset >= rowEnd, row.endColumn < document.lineContentRange(row.line).count {
            return lineStart + document.lineContentRange(row.line).count
        }
        return rowEnd
    }

    // MARK: - Scrolling

    func scrollToCaret() {
        revealSelections()
        let head = document.selections.primary.head
        let rowIndex = row(forOffset: head)
        let top = CGFloat(rowIndex) * lineHeight
        let bottom = top + lineHeight
        if top - lineHeight < scrollY {
            scrollY = max(0, top - lineHeight)
        } else if bottom + lineHeight > scrollY + bounds.height {
            scrollY = bottom + lineHeight - bounds.height
        }
        if isWrapping {
            scrollX = 0
        } else {
            let line = document.lineIndex(for: head)
            let row = visualRow(rowIndex)
            let x = textOriginX + xInRow(line: line, column: head - document.lineStart(line), row: row)
            if x - scrollX < textOriginX {
                scrollX = max(0, x - textOriginX - charWidth * 4)
            } else if x - scrollX > minimapLeft - charWidth * 2 {
                scrollX = max(0, x - minimapLeft + charWidth * 4)
            }
        }
        clampScroll()
        needsDisplay = true
    }

    private func clampScroll() {
        let maxY = max(0, contentHeight - bounds.height)
        scrollY = min(max(0, scrollY), maxY)
        if isWrapping {
            scrollX = 0
            return
        }
        scrollX = min(max(0, scrollX), maximumScrollX)
    }

    // A formatted JSON file may have hundreds of thousands of short lines.
    // Compute the width estimate once per edit, not on every scroll or blink.
    private var widestGeneration = -1
    private var widestColumns = 0
    private var widestLine: CGFloat {
        if widestGeneration != document.generation {
            var start = 0
            widestColumns = 0
            for next in document.lineIndex.starts.dropFirst() {
                widestColumns = max(widestColumns, next - start - 1)
                start = next
            }
            widestColumns = max(widestColumns, document.length - start)
            widestGeneration = document.generation
        }
        return CGFloat(widestColumns) * charWidth
    }

    func setScroll(y: CGFloat, x: CGFloat? = nil) {
        if let x { scrollX = x }
        scrollY = y
        clampScroll()
        needsDisplay = true
    }

    override func scrollWheel(with event: NSEvent) {
        let multiplier: CGFloat = event.hasPreciseScrollingDeltas ? 1 : lineHeight * 2
        if event.modifierFlags.contains(.shift) {
            scrollX -= event.scrollingDeltaY * multiplier
        } else {
            scrollY -= event.scrollingDeltaY * multiplier
            if abs(event.scrollingDeltaX) > 0.01 {
                scrollX -= event.scrollingDeltaX * multiplier
            }
        }
        clampScroll()
        needsDisplay = true
    }

    // MARK: - Caret blink

    private func restartBlink() {
        blinkTimer?.invalidate()
        caretVisible = true
        blinkTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self else { return }
            guard let window = self.window, window.isKeyWindow, NSApp.isActive,
                  window.occlusionState.contains(.visible), window.firstResponder === self,
                  !self.hasMarkedText(),
                  !self.caretAlwaysVisible, self.document.selections.count == 1 else { return }
            self.caretVisible.toggle()
            let head = self.document.selections.primary.head
            let rowIndex = self.row(forOffset: head)
            let row = self.visualRow(rowIndex)
            let x = self.textOriginX + self.xInRow(line: row.line,
                column: head - self.document.lineStart(row.line), row: row) - self.scrollX
            let rect = NSRect(x: x - 2, y: CGFloat(rowIndex) * self.lineHeight - self.scrollY,
                              width: 6, height: self.lineHeight).intersection(self.bounds)
            if !rect.isEmpty { self.setNeedsDisplay(rect) }
        }
    }

    private func pokeCaret() {
        caretVisible = true
        restartBlink()
    }

    // MARK: - Mouse

    // MARK: - Context menu

    /// Right-click keeps an existing selection when the click lands inside it;
    /// anywhere else it moves the caret first, like Sublime.
    override func menu(for event: NSEvent) -> NSMenu? {
        window?.makeFirstResponder(self)
        if markedText != nil { unmarkText(); inputContext?.discardMarkedText() }
        let point = convert(event.locationInWindow, from: nil)
        // Right-clicking the minimap or the gutter shows the menu without
        // moving the caret.
        guard point.x < minimapLeft else { return buildContextMenu() }
        let offset = offsetAt(point: point)
        if !document.selections.items.contains(where: { $0.start <= offset && offset <= $0.end }) {
            document.selections.setPrimary(Selection.caret(offset))
            host?.documentDidChangeSelection(document)
            needsDisplay = true
        }
        return buildContextMenu()
    }

    private func buildContextMenu() -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector) {
            menu.addItem(withTitle: L(title), action: action, keyEquivalent: "")
        }
        add("Undo", #selector(MainWindowController.undo(_:)))
        add("Redo", #selector(MainWindowController.redo(_:)))
        menu.addItem(.separator())
        add("Cut", #selector(MainWindowController.cut(_:)))
        add("Copy", #selector(MainWindowController.copy(_:)))
        add("Paste", #selector(MainWindowController.paste(_:)))
        menu.addItem(.separator())
        add("Select All", #selector(NSStandardKeyBindingResponding.selectAll(_:)))
        add("Format JSON", #selector(MainWindowController.formatJSON(_:)))
        add("Format XML", #selector(MainWindowController.formatXML(_:)))
        let sql = menu.addItem(withTitle: L(DataTool.sql.rawValue),
                               action: #selector(MainWindowController.performTool(_:)), keyEquivalent: "")
        sql.representedObject = DataTool.sql.rawValue
        sql.target = host as? MainWindowController
        menu.addItem(.separator())
        add("Duplicate Line", #selector(MainWindowController.duplicateLine(_:)))
        add("Delete Line", #selector(MainWindowController.deleteLine(_:)))
        add("Toggle Comment", #selector(MainWindowController.toggleComment(_:)))
        if let controller = host as? MainWindowController, controller.activeEditorForPreview === self {
            if document.url != nil {
                menu.addItem(.separator())
                let item = menu.addItem(withTitle: L("Show Git History"),
                                        action: #selector(MainWindowController.showCurrentGitHistory(_:)), keyEquivalent: "")
                item.target = controller
            }
            controller.appendAIMenu(to: menu)
            TextCommandMenu.appendContextGroups(to: menu, target: controller)
        }
        menu.addItem(.separator())
        add("Find…", #selector(MainWindowController.showFind(_:)))
        add("Command Palette…", #selector(MainWindowController.showCommandPalette(_:)))
        return menu
    }

    override func mouseDown(with event: NSEvent) {
        document.endUndoGroup()
        // Control-click is the trackpad-friendly way to open the context menu.
        if event.modifierFlags.contains(.control) {
            if let menu = menu(for: event) {
                NSMenu.popUpContextMenu(menu, with: event, for: self)
            }
            return
        }
        window?.makeFirstResponder(self)
        // Clicking ends any composition, like Sublime and native text views.
        if markedText != nil {
            unmarkText()
            inputContext?.discardMarkedText()
        }
        let point = convert(event.locationInWindow, from: nil)
        if beginScrollbarDrag(at: point) {
            return
        }
        if minimapWidth > 0, point.x >= minimapLeft {
            scrollMinimap(to: point)
            return
        }
        columnAnchor = nil
        let clickedRow = max(0, min(rowCount - 1, Int((point.y + scrollY) / lineHeight)))
        let clickedLine = visualRow(clickedRow).line
        if settings.lineNumbers, point.x >= gutterWidth - 19, point.x < gutterWidth {
            if foldedLines.removeValue(forKey: clickedLine) != nil {
                wrapSignature = nil
                needsDisplay = true
            } else {
                if foldCandidateGeneration != document.generation { prepareFolds() }
                if foldCandidates[clickedLine] != nil { fold(at: clickedLine) }
            }
            return
        }
        if event.modifierFlags.contains(.option) {
            columnAnchor = (clickedRow, point.x + scrollX)
            selectRectangle(to: point)
            return
        }
        let offset = offsetAt(point: point)
        let clicks = event.clickCount

        if event.modifierFlags.contains(.command) {
            document.selections.add(Selection.caret(offset))
            host?.documentDidChangeSelection(document)
            needsDisplay = true
            return
        }

        if clicks >= 3 {
            document.selections.setPrimary(Selection.caret(offset))
            document.selectLine()
            // Keep the gesture alive so dragging after a triple-click extends.
            dragAnchor = document.selections.primary.anchor
        } else if clicks == 2 {
            document.selections.setPrimary(Selection.caret(offset))
            document.selectWord()
            dragAnchor = document.selections.primary.anchor
        } else if event.modifierFlags.contains(.shift) {
            // Extend from the existing anchor; re-anchoring at the head would
            // collapse a selection made by dragging.
            var primary = document.selections.primary
            primary.head = offset
            primary.goalX = nil
            document.selections.setPrimary(primary)
            dragAnchor = primary.anchor
        } else {
            document.selections.setPrimary(Selection.caret(offset))
            dragAnchor = offset
        }
        dragMoved = false
        document.endUndoGroup()
        pokeCaret()
        host?.documentDidChangeSelection(document)
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if scrollbarDrag != nil {
            continueScrollbarDrag(to: point)
            return
        }
        if columnAnchor != nil {
            if point.y < 0 || point.y > bounds.height {
                scrollY += point.y < 0 ? -lineHeight : lineHeight
                clampScroll()
            }
            selectRectangle(to: point)
            return
        }
        guard let anchor = dragAnchor else { return }
        let offset = offsetAt(point: point)
        if offset != anchor { dragMoved = true }
        document.selections.setPrimary(Selection(anchor, offset))
        if point.y < 0 || point.y > bounds.height {
            scrollY += point.y < 0 ? -lineHeight : lineHeight
            clampScroll()
        }
        pokeCaret()
        host?.documentDidChangeSelection(document)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        if scrollbarDrag != nil {
            scrollbarDrag = nil
            needsDisplay = true
            return
        }
        dragAnchor = nil
        columnAnchor = nil
        if !dragMoved {
            host?.documentDidChangeSelection(document)
        }
    }

    func indentGuidePositions(line: Int) -> [CGFloat] {
        let size = max(1, settings.tabSize)
        var width = 0
        let visibleLimit = Int(ceil((scrollX + bounds.width) / charWidth)) + size
        for offset in document.lineContentRange(line) {
            let unit = document.buffer.unit(at: offset)
            if unit == 32 { width += 1 }
            else if unit == 9 { width += size - width % size }
            else { break }
            if width >= visibleLimit { break }
        }
        let first = max(size, Int(scrollX / charWidth) / size * size)
        return stride(from: first, through: width, by: size).map {
            textOriginX + CGFloat($0) * charWidth - scrollX - 0.5
        }
    }

    func occurrenceRanges(in range: Range<Int>) -> [Range<Int>] {
        guard highlightOccurrences, document.selections.count == 1 else { return [] }
        let selected = document.selections.primary
        // A menu action can flush a redraw while an edit is replacing the selection.
        guard selected.start >= 0, selected.end <= document.length,
              !selected.isEmpty, selected.length <= 512 else { return [] }
        let needle = document.string(in: selected.start..<selected.end)
        guard !needle.contains("\n"), !needle.trimmingCharacters(in: .whitespaces).isEmpty else { return [] }
        let source = document.string(in: range) as NSString
        var offset = 0
        var matches: [Range<Int>] = []
        while offset < source.length, matches.count < 2000 {
            let found = source.range(of: needle, options: .literal, range: NSRange(location: offset, length: source.length - offset))
            guard found.location != NSNotFound else { break }
            let match = (range.lowerBound + found.location)..<(range.lowerBound + NSMaxRange(found))
            if match != selected.start..<selected.end { matches.append(match) }
            offset = NSMaxRange(found)
        }
        return matches
    }

    private func drawOccurrences(firstRow: Int, lastRow: Int) {
        for rowIndex in firstRow...lastRow {
            let row = visualRow(rowIndex)
            let base = document.lineStart(row.line)
            let visible = visibleColumns(row)
            let range = (base + max(0, visible.lowerBound - 512))..<min(document.lineContentEnd(row.line), base + visible.upperBound + 512)
            for found in occurrenceRanges(in: range) {
                let lower = max(found.lowerBound, base + row.startColumn)
                let upper = min(found.upperBound, base + row.endColumn)
                guard upper > lower else { continue }
                let match = lower..<upper
                let x1 = textOriginX + xInRow(line: row.line, column: match.lowerBound - base, row: row) - scrollX
                let x2 = textOriginX + xInRow(line: row.line, column: match.upperBound - base, row: row) - scrollX
                Theme.shared.color("findHighlight").withAlphaComponent(0.5).setFill()
                NSRect(x: x1, y: CGFloat(rowIndex) * lineHeight - scrollY, width: x2 - x1, height: lineHeight).fill()
            }
        }
    }

    private func selectRectangle(to point: NSPoint) {
        guard let anchor = columnAnchor else { return }
        let last = max(0, min(rowCount - 1, Int((point.y + scrollY) / lineHeight)))
        var selections: [Selection] = []
        for row in min(anchor.row, last)...max(anchor.row, last) {
            let y = CGFloat(row) * lineHeight - scrollY + lineHeight / 2
            let start = offsetAt(point: NSPoint(x: anchor.x - scrollX, y: y))
            let end = offsetAt(point: NSPoint(x: point.x, y: y))
            selections.append(Selection(start, end))
        }
        document.selections.setMany(selections, primary: last < anchor.row ? 0 : selections.count - 1)
        pokeCaret()
        host?.documentDidChangeSelection(document)
        needsDisplay = true
    }

    private func offsetAt(point: NSPoint) -> Int {
        let rowIndex = max(0, min(rowCount - 1, Int(floor((point.y + scrollY) / lineHeight))))
        let row = visualRow(rowIndex)
        let base = lineGeometry(row.line).x(at: row.startColumn)
        let absoluteX = (point.x - textOriginX) + base + scrollX
        var column = self.column(forX: absoluteX + textOriginX, line: row.line) ?? row.startColumn
        column = min(max(column, row.startColumn), row.endColumn)
        return document.offset(line: row.line, column: column)
    }

    // MARK: - Keyboard

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        // Two-stroke chords (⌘K, then ⌘B …)
        if let chord = pendingChord, Date().timeIntervalSince1970 - chordTimestamp < 1.5 {
            pendingChord = nil
            if handleChord(chord, event: event) { return }
        }

        if modifiers.contains(.command), let characters = event.charactersIgnoringModifiers?.lowercased(), characters == "k" {
            pendingChord = "k"
            chordTimestamp = Date().timeIntervalSince1970
            return
        }

        // While the input method owns a composition, every key belongs to it:
        // backspace edits the pinyin buffer, arrows move inside the candidate
        // list, digits pick a candidate.
        if hasMarkedText() {
            // Editing commands the input method declines must not fall through
            // to the document; `doCommand` guards the destructive ones.
            let handled = inputContext?.handleEvent(event) ?? false
            if !handled, event.keyCode == 53 { cancelComposition() }
            return
        }

        // AppKit can deliver Option-Shift-F as a printable character instead
        // of a menu equivalent, depending on the current keyboard layout.
        if modifiers.intersection([.command, .control, .option, .shift]) == [.option, .shift],
           event.charactersIgnoringModifiers?.lowercased() == "f" {
            host?.formatJSON(self)
            return
        }
        if event.keyCode == 48 { // Tab
            if modifiers.contains(.shift) {
                document.indentSelection(outdent: true)
            } else if !document.selections.items.contains(where: { !$0.isEmpty }) {
                document.insertText(settings.indentUnit)
            } else {
                document.indentSelection()
            }
            afterEdit()
            return
        }
        if event.keyCode == 53 { // Escape
            if markedText != nil {
                inputContext?.discardMarkedText()
            } else if document.selections.count > 1 {
                document.singleSelection()
                afterEdit()
            } else {
                host?.escapePressed()
            }
            return
        }
        if event.keyCode == 51 { // Delete / Backspace
            if modifiers.contains(.option) {
                document.deleteBackward(.word)
            } else if modifiers.contains(.command) {
                document.deleteBackward(.line)
            } else {
                document.smartBackspace()
            }
            afterEdit()
            return
        }
        if event.keyCode == 117 { // Forward delete
            document.deleteForward(modifiers.contains(.option) ? .word : .character)
            afterEdit()
            return
        }
        if event.keyCode == 36 || event.keyCode == 76 { // Return / Enter
            document.insertNewline()
            afterEdit()
            return
        }

        if let direction = arrowMotion(for: event) {
            document.moveCaret(direction.motion, extend: direction.extend)
            afterEdit(scroll: true)
            return
        }

        // Everything else goes through the input manager (IME aware). The
        // context gets first refusal so pinyin never leaks into the document
        // as raw latin text.
        if let context = inputContext, context.handleEvent(event) {
            keyWasHandled = true
            return
        }
        keyWasHandled = false
        interpretKeyEvents([event])
        if !keyWasHandled, let characters = event.characters, !characters.isEmpty,
           !characters.unicodeScalars.allSatisfy({ $0.value < 0x20 }) {
            document.insertText(characters)
            afterEdit()
        }
    }

    // AppKit resolves menu shortcuts before keyDown. Preserve the second
    // stroke of the case conversion chords when ⌘U and ⌘L are menu items.
    func finishCaseChord(uppercase: Bool) -> Bool {
        guard pendingChord == "k", Date().timeIntervalSince1970 - chordTimestamp < 1.5 else { return false }
        pendingChord = nil
        changeCase(uppercase: uppercase)
        return true
    }

    private func handleChord(_ chord: Character, event: NSEvent) -> Bool {
        guard chord == "k" else { return false }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "b":
            host?.toggleSidebar()
            return true
        case "u", "l":
            changeCase(uppercase: event.charactersIgnoringModifiers?.lowercased() == "u")
            return true
        case "w":
            host?.closeTab()
            return true
        default:
            return false
        }
    }

    private func changeCase(uppercase: Bool) {
        var requests: [Document.EditRequest] = []
        for selection in document.selections.items where !selection.isEmpty {
            let source = document.string(in: selection.start..<selection.end)
            let text = uppercase ? source.uppercased() : source.lowercased()
            requests.append(Document.EditRequest(range: selection.start..<selection.end, units: Array(text.utf16)))
        }
        guard !requests.isEmpty else { return }
        document.perform(requests)
        afterEdit()
    }

    private func arrowMotion(for event: NSEvent) -> (motion: Document.Motion, extend: Bool)? {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let extend = modifiers.contains(.shift)
        let word = modifiers.contains(.option) || modifiers.contains(.control)
        let line = modifiers.contains(.command)
        switch event.keyCode {
        case 123:
            return (word ? .wordLeft : (line ? .lineStart : .left), extend)
        case 124:
            return (word ? .wordRight : (line ? .lineEnd : .right), extend)
        case 125:
            if line { return (.documentEnd, extend) }
            return (.down, extend)
        case 126:
            if line { return (.documentStart, extend) }
            return (.up, extend)
        case 116: return (.pageUp, extend)
        case 121: return (.pageDown, extend)
        case 115: return (.documentStart, extend)
        case 119: return (.documentEnd, extend)
        default: return nil
        }
    }

    func afterEdit(scroll: Bool = true) {
        discardStaleComposition()
        host?.documentDidChangeText(document)
        if scroll { scrollToCaret() }
        pokeCaret()
        needsDisplay = true
    }

    // MARK: - NSTextInputClient

    private func clearComposition() {
        markedText = nil
        markedTextRange = NSRange(location: NSNotFound, length: 0)
        markedSelection = markedTextRange
        markedReplacements = nil
        markedGeneration = -1
    }

    private func discardStaleComposition() {
        if markedText != nil, markedGeneration != document.generation { clearComposition() }
    }

    private func cancelComposition() {
        clearComposition()
        inputContext?.discardMarkedText()
        needsDisplay = true
    }

    private var inputLength: Int {
        document.length - (markedReplacements?.primary.length ?? 0) + (markedText?.length ?? 0)
    }

    private func validInputRange(_ range: NSRange) -> Bool {
        range.location != NSNotFound && range.location >= 0 && range.length >= 0
            && range.location <= inputLength && range.length <= inputLength - range.location
    }

    /// Query only the requested slice of the virtual input text. Preedit stays
    /// out of recovery/undo buffers until accepted, but IMEs see normal document
    /// coordinates, including text surrounding the composition.
    private func inputSubstring(_ range: NSRange) -> String {
        guard let pending = markedText, let original = markedReplacements?.primary else {
            return document.string(in: range.location..<NSMaxRange(range))
        }
        let start = range.location, end = NSMaxRange(range), pendingEnd = original.start + pending.length
        var result = ""
        if start < original.start {
            result += document.string(in: start..<min(end, original.start))
        }
        let a = max(start, original.start), b = min(end, pendingEnd)
        if a < b { result += (pending.string as NSString).substring(with: NSRange(location: a - original.start, length: b - a)) }
        if end > pendingEnd {
            let shift = original.end - pendingEnd
            result += document.string(in: (max(start, pendingEnd) + shift)..<(end + shift))
        }
        return result
    }

    /// Expand an input edit around any pending preedit so that one atomic
    /// document edit can preserve partial conversions and their surrounding text.
    private func pendingEdit(_ text: String, replacing range: NSRange) -> (SelectionSet, String, Int) {
        guard let pending = markedText, let originals = markedReplacements else {
            let selections = SelectionSet([Selection(range.location, NSMaxRange(range))])
            return (selections, text, range.location + text.utf16.count)
        }
        let original = originals.primary, pendingEnd = original.start + pending.length
        let lower = min(original.start, range.location), upper = max(pendingEnd, NSMaxRange(range))
        let prefix = inputSubstring(NSRange(location: lower, length: range.location - lower))
        let suffix = inputSubstring(NSRange(location: NSMaxRange(range), length: upper - NSMaxRange(range)))
        let originalEnd = upper + original.end - pendingEnd
        let selections = lower == original.start && originalEnd == original.end ? originals
            : SelectionSet([Selection(lower, originalEnd)])
        return (selections, prefix + text + suffix, range.location + text.utf16.count)
    }

    private func acceptInput(_ selections: SelectionSet, text: String, caret: Int, selectedLength: Int = 0) {
        let units = Array(Document.normalizeNewlines(text).utf16)
        let relativeCaret = max(0, min(units.count, caret - selections.primary.start))
        var shift = 0
        let after = selections.items.map { selection -> Selection in
            defer { shift += units.count - selection.length }
            let start = selection.start + shift + relativeCaret
            return Selection(start, start + min(selectedLength, units.count - relativeCaret))
        }
        clearComposition()
        document.endUndoGroup()
        document.perform(selections.items.map { .init(range: $0.start..<$0.end, units: units) },
                         selectionAfter: SelectionSet(after, primary: selections.primaryIndex))
        document.endUndoGroup()
        afterEdit()
    }

    func insertText(_ string: Any, replacementRange: NSRange) {
        discardStaleComposition()
        keyWasHandled = true
        let text: String
        if let attributed = string as? NSAttributedString { text = attributed.string }
        else if let plain = string as? String { text = plain }
        else { return }
        if markedText != nil || replacementRange.location != NSNotFound {
            let range = replacementRange.location == NSNotFound ? markedTextRange : replacementRange
            guard validInputRange(range) else { return }
            let (selections, replacement, caret) = pendingEdit(text, replacing: range)
            acceptInput(selections, text: replacement, caret: caret)
            return
        }
        guard !text.isEmpty else { return }
        document.insertText(text)
        afterEdit()
    }

    override func doCommand(by selector: Selector) {
        keyWasHandled = true
        if hasMarkedText() {
            if selector == #selector(NSResponder.cancelOperation(_:)) { cancelComposition() }
            return
        }
        switch selector {
        case #selector(NSResponder.moveLeft(_:)):
            document.moveCaret(.left, extend: false)
        case #selector(NSResponder.moveRight(_:)):
            document.moveCaret(.right, extend: false)
        case #selector(NSResponder.moveUp(_:)):
            document.moveCaret(.up, extend: false)
        case #selector(NSResponder.moveDown(_:)):
            document.moveCaret(.down, extend: false)
        case #selector(NSResponder.moveLeftAndModifySelection(_:)):
            document.moveCaret(.left, extend: true)
        case #selector(NSResponder.moveRightAndModifySelection(_:)):
            document.moveCaret(.right, extend: true)
        case #selector(NSResponder.moveUpAndModifySelection(_:)):
            document.moveCaret(.up, extend: true)
        case #selector(NSResponder.moveDownAndModifySelection(_:)):
            document.moveCaret(.down, extend: true)
        case #selector(NSResponder.moveToBeginningOfLine(_:)):
            document.moveCaret(.lineStart, extend: false)
        case #selector(NSResponder.moveToEndOfLine(_:)):
            document.moveCaret(.lineEnd, extend: false)
        case #selector(NSResponder.moveToBeginningOfDocument(_:)):
            document.moveCaret(.documentStart, extend: false)
        case #selector(NSResponder.moveToEndOfDocument(_:)):
            document.moveCaret(.documentEnd, extend: false)
        case #selector(NSResponder.deleteBackward(_:)):
            // While a composition is live the input method owns Backspace;
            // deleting document text here is what used to eat real characters.
            guard markedText == nil else { return }
            document.smartBackspace()
        case #selector(NSResponder.deleteForward(_:)):
            guard markedText == nil else { return }
            document.deleteForward(.character)
        case #selector(NSResponder.insertNewline(_:)):
            guard markedText == nil else { return }
            document.insertNewline()
        case #selector(NSResponder.cancelOperation(_:)):
            return
        case #selector(NSResponder.pageUp(_:)):
            document.moveCaret(.pageUp, extend: false)
        case #selector(NSResponder.pageDown(_:)):
            document.moveCaret(.pageDown, extend: false)
        default:
            keyWasHandled = false
            return
        }
        afterEdit(scroll: true)
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        discardStaleComposition()
        let attributed: NSAttributedString
        if let value = string as? NSAttributedString {
            attributed = value
        } else if let value = string as? String {
            attributed = NSAttributedString(string: value)
        } else {
            return
        }
        keyWasHandled = true
        // Some IMEs clear the composition by marking an empty string and never
        // calling unmarkText; treat that as "no composition" so keys are not
        // swallowed forever.
        guard attributed.length > 0 else {
            clearComposition()
            needsDisplay = true
            return
        }
        let range = replacementRange.location != NSNotFound ? replacementRange
            : (markedText != nil ? markedTextRange : self.selectedRange())
        guard validInputRange(range) else { return }
        let hadComposition = markedText != nil
        var (selections, replacement, _) = pendingEdit(attributed.string, replacing: range)
        if !hadComposition, replacementRange.location == NSNotFound { selections = document.selections }
        markedReplacements = selections
        markedText = NSAttributedString(string: replacement)
        markedTextRange = NSRange(location: range.location, length: attributed.length)
        let selectedStart = min(attributed.length, max(0, selectedRange.location == NSNotFound ? attributed.length : selectedRange.location))
        markedSelection = NSRange(location: range.location + selectedStart,
            length: min(attributed.length - selectedStart, max(0, selectedRange.length)))
        markedGeneration = document.generation
        needsDisplay = true
    }

    func unmarkText() {
        discardStaleComposition()
        guard let pending = markedText, let replacements = markedReplacements else { return }
        acceptInput(replacements, text: pending.string, caret: markedSelection.location, selectedLength: markedSelection.length)
    }

    func selectedRange() -> NSRange {
        discardStaleComposition()
        if markedText != nil { return markedSelection }
        let selection = document.selections.primary
        return NSRange(location: selection.start, length: selection.length)
    }

    func hasMarkedText() -> Bool { discardStaleComposition(); return markedText != nil }

    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        discardStaleComposition()
        guard range.location != NSNotFound, range.location >= 0, range.location <= inputLength, range.length >= 0 else {
            actualRange?.pointee = NSRange(location: NSNotFound, length: 0)
            return nil
        }
        let clipped = NSRange(location: range.location, length: min(range.length, inputLength - range.location))
        let text = inputSubstring(clipped)
        actualRange?.pointee = clipped
        return NSAttributedString(string: text, attributes: [.font: settings.font])
    }

    func validAttributesForMarkedText() -> [NSAttributedString.Key] {
        [.font, .foregroundColor, .underlineStyle]
    }

    /// Anchor candidate panels on the current insertion point. During preedit,
    /// its origin comes from the replaced document range and its horizontal
    /// advance follows the selection within the pending text.
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        guard let window else { return .zero }
        discardStaleComposition()
        let caret = min(markedReplacements?.primary.start ?? document.selections.primary.head, document.length)
        let line = document.lineIndex(for: caret)
        let column = min(caret - document.lineStart(line), document.lineContentRange(line).count)
        let rowIndex = row(forOffset: caret)
        let row = visualRow(rowIndex)
        var markedAdvance: CGFloat = 0
        if let pending = markedText, let replacement = markedReplacements?.primary {
            let prefix = (pending.string as NSString).substring(to: markedSelection.location - replacement.start)
            markedAdvance = (prefix as NSString).size(withAttributes: [.font: font]).width
        }
        let rectInView = NSRect(x: textOriginX + xInRow(line: line, column: column, row: row) - scrollX + markedAdvance,
                                y: CGFloat(rowIndex) * lineHeight - scrollY,
                                width: max(1, charWidth * 0.25),
                                height: lineHeight)
        actualRange?.pointee = NSRange(location: markedText == nil ? caret : markedSelection.location, length: 0)
        return window.convertToScreen(convert(rectInView, to: nil))
    }

    func characterIndex(for point: NSPoint) -> Int {
        // AppKit hands us this point in screen coordinates.
        guard let window else { return 0 }
        return offsetAt(point: convert(window.convertPoint(fromScreen: point), from: nil))
    }

    func markedRange() -> NSRange { discardStaleComposition(); return markedTextRange }
}

protocol EditorHost: AnyObject {
    func undo(_ sender: Any?)
    func redo(_ sender: Any?)
    func formatJSON(_ sender: Any?)
    func documentDidChangeText(_ document: Document)
    func documentDidChangeSelection(_ document: Document)
    func escapePressed()
    func toggleSidebar()
    func closeTab()
}
