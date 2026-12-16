import AppKit
import CryptoKit

/// A text buffer plus everything that hangs off it: line index, selections,
/// undo history, syntax definition and its incremental token cache.
final class Document {
    // Keep restored background drafts as their decoded strings until first use.
    private var deferredText: String?
    private var deferredTitle: String?
    var deferredDraft: String? { deferredText }
    private(set) lazy var buffer: GapBuffer = {
        let text = deferredText ?? ""
        deferredText = nil
        return GapBuffer(string: text)
    }()
    private(set) lazy var lineIndex = LineIndex(units: buffer.units)
    private(set) var generation: Int = 0 {
        didSet { selectionHistory.removeAll(); selectionFuture.removeAll() }
    }
    /// Line ranges touched by the most recent mutation, in the numbering
    /// before and after it, so layouts can refresh only the rows that changed.
    private(set) var lastEditOldLines: Range<Int>?
    private(set) var lastEditNewLines: Range<Int>?
    /// In application order, with offsets valid at each individual edit.
    private(set) var lastAppliedEdits: [EditRequest] = []

    var url: URL?
    // A remote path must never be passed to local watchers, plug-ins or recovery.
    var remote: RemoteFile?
    private var savedRevision = 0
    private(set) var binary: BinaryBuffer?
    private(set) var richText: RichTextBuffer?
    private(set) var webDocument: WebDocumentBuffer?
    // Keep the original byte representation for unedited text (including
    // mixed line endings) when switching modes or saving a copy.
    private var originalBytes: Data?
    private(set) var diskVersion: DiskVersion?
    var pendingDiskChange: DiskVersion.Change?
    var handledDiskStamp: DiskStamp?
    private(set) var explicitEncoding: String.Encoding?
    var keepLocalCopy = false
    var isDirty: Bool {
        if keepLocalCopy { return true }
        if let webDocument { return webDocument.isDirty }
        return usesModeHistory ? modeContentIsDirty : (richText?.isDirty ?? binary?.isDirty ?? (undo.revision != savedRevision))
    }
    var needsRichSaveAs: Bool { richText != nil && url.map(MarkdownAssets.isMarkdown) != true }
    var lineEnding: String = "\n"
    var encoding: String.Encoding = .utf8
    var hasByteOrderMark: Bool = false
    var syntax: SyntaxDefinition {
        didSet { invalidateTokens(fromLine: 0) }
    }
    private(set) var hasExplicitSyntax = false
    var canInferSyntax: Bool { url == nil && !hasExplicitSyntax && syntax.name == SyntaxRegistry.plainText.name }

    func selectSyntax(named name: String) {
        syntax = SyntaxRegistry.syntax(named: name)
        hasExplicitSyntax = true
    }

    // Offsets only apply to this revision. Keep selection undo independent
    // from the text undo log and bound the cost of large multi-selections.
    private var selectionHistory: [SelectionSet] = []
    private var selectionFuture: [SelectionSet] = []
    private var restoringSelection = false
    var selections = SelectionSet() {
        didSet {
            guard !restoringSelection, oldValue.items != selections.items ||
                oldValue.primaryIndex != selections.primaryIndex else { return }
            selectionFuture.removeAll()
            selectionHistory.append(oldValue)
            if selectionHistory.count > 32 { selectionHistory.removeFirst() }
            if oldValue.count > 512 { selectionHistory = [oldValue] }
        }
    }

    func undoSelection() {
        guard let previous = selectionHistory.popLast() else { return }
        selectionFuture.append(selections)
        restoringSelection = true
        selections = previous
        restoringSelection = false
    }

    var canUndoSelection: Bool { !selectionHistory.isEmpty }
    var canRedoSelection: Bool { !selectionFuture.isEmpty }
    func redoSelection() {
        guard let next = selectionFuture.popLast() else { return }
        selectionHistory.append(selections)
        restoringSelection = true
        selections = next
        restoringSelection = false
    }

    private(set) var undo = UndoLog()
    private(set) var modeID = UUID()
    // Stable across renames and editor-mode changes, never a filesystem path.
    lazy var pluginTabID = UUID().uuidString
    private var previousModes: [ModeState] = []
    private var futureModes: [ModeState] = []
    private var usesModeHistory = false
    private var replayingModes = false
    private enum SavedContent {
        case text(String)
        case bytes(Data)
        case digest(Data)
        case rich(NSAttributedString)
    }
    private var savedContent: SavedContent?
    private var dirtyKey = ""
    private var dirtyValue = false

    private struct ModeState {
        let id: UUID
        let buffer: GapBuffer
        let lines: LineIndex
        let undo: UndoLog
        let selections: SelectionSet
        let binary: BinaryBuffer?
        let rich: RichTextBuffer?
        let encoding: String.Encoding
        let bom: Bool
        let ending: String
        let original: Data?
        let savedRevision: Int
        var canUndo: Bool { rich?.history.localCanUndo ?? binary?.canUndo ?? undo.canUndo }
        var canRedo: Bool { rich?.history.localCanRedo ?? binary?.canRedo ?? undo.canRedo }
    }
    private let statistics = TextStatistics()
    var characterCount: Int { statistics.total(in: self) }
    var selectedCharacterCount: Int { statistics.selected(in: self) }

    weak var layout: EditorLayout?

    /// Tokens are cacheable per line as long as the parser state entering the
    /// line is unchanged; `tokenFloor` is the first line that must be redone.
    private var tokenCache: [Int: LineTokens] = [:]
    private var cachedTokenCount = 0
    /// Bound regex work and layout allocations for minified/pathological lines.
    static let syntaxLineLimit = 32_768
    var cachedTokenCountForTesting: Int { cachedTokenCount }
    private var lineStates: [Int32] = []
    private var computedStates: Int = 0

    init(string: String, url: URL? = nil) {
        let normalized = Document.normalizeNewlines(string)
        savedContent = .text(normalized)
        deferredText = normalized
        self.url = url
        syntax = url.map { SyntaxRegistry.syntax(forURL: $0) } ?? SyntaxRegistry.plainText
    }

    convenience init(webDocument: WebDocumentBuffer, url: URL? = nil) {
        self.init(string: "", url: url)
        self.webDocument = webDocument
    }

    // MARK: - Loading & saving

    static let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
        CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))

    static func load(url: URL, asHex: Bool = false, encoding: String.Encoding? = nil,
                     renderMarkdown: Bool = true, snapshot: DiskSnapshot? = nil, allowPlugin: Bool = true) throws -> Document {
        let target = snapshot?.target ?? url.resolvingSymlinksInPath()
        let stamp = snapshot?.stamp ?? DiskStamp(target)
        let data = try snapshot?.bytes ?? Data(contentsOf: target)
        let doc: Document
        if allowPlugin, !asHex, encoding == nil, let plugin = PluginLibrary.shared.match(url),
           let webDocument = WebDocumentBuffer.open(data, plugin: plugin) {
            doc = Document(webDocument: webDocument, url: url)
        } else if !asHex, encoding != nil || !["bin", "dat", "exe", "dylib", "o", "class", "wasm", "rom"].contains(url.pathExtension.lowercased()),
           let text = decode(data, url: url, preferred: encoding) {
            if renderMarkdown && MarkdownAssets.isMarkdown(url) {
                text.richText = RichTextBuffer.open(markdown: text.string(in: 0..<text.length), url: target)
            }
            doc = text
        } else if !asHex && encoding != nil {
            throw CocoaError(.fileReadInapplicableStringEncoding)
        } else {
            doc = Document(string: "", url: url)
            doc.binary = BinaryBuffer(data: data)
        }
        if doc.webDocument == nil {
            doc.savedContent = doc.richText.map { .rich(NSAttributedString(attributedString: $0.storage)) } ?? .bytes(data)
        }
        if let snapshot, snapshot.bytes != nil, let digest = snapshot.digest {
            doc.diskVersion = DiskVersion(snapshot: snapshot, digest: digest)
        } else {
            doc.diskVersion = DiskVersion(data: data, target: target, stamp: stamp)
        }
        // Lossless UTF-8 with LF endings can be reconstructed from the buffer.
        // Avoid pinning the entire input a second time after opening a Unicode file.
        if data.count >= 524288, doc.webDocument == nil, doc.richText == nil, doc.binary == nil,
           doc.encoding == .utf8, !doc.buffer.compactASCII, !data.contains(13),
           let digest = doc.diskVersion?.digest {
            doc.originalBytes = nil
            doc.savedContent = .digest(digest)
        }
        doc.explicitEncoding = encoding
        doc.binary?.onEdit = { [weak doc] in doc?.contentWasEdited() }
        return doc
    }

    // AppKit attachments and plug-in registration must stay on the main thread.
    func finishMarkdown() {
        guard let url, MarkdownAssets.isMarkdown(url), binary == nil, webDocument == nil,
              let rich = RichTextBuffer.open(markdown: string(in: 0..<length), url: url.resolvingSymlinksInPath()) else { return }
        richText = rich
        savedContent = .rich(NSAttributedString(attributedString: rich.storage))
    }

    // Some binary files decode losslessly as UTF-8. Apply the same control
    // character rule before handing a document to a text-based plug-in.
    static func hasBinaryControls(_ text: String) -> Bool {
        text.utf8.contains { $0 < 0x20 && ![9, 10, 12, 13].contains($0) || $0 == 0x7F }
    }

    static func decode(_ data: Data, url: URL?, preferred: String.Encoding? = nil) -> Document? {
        let encoding: String.Encoding
        let prefix: Int
        if data.starts(with: [0xEF, 0xBB, 0xBF]) {
            encoding = .utf8
            prefix = 3
        } else if data.starts(with: [0xFF, 0xFE]) {
            encoding = .utf16LittleEndian
            prefix = 2
        } else if data.starts(with: [0xFE, 0xFF]) {
            encoding = .utf16BigEndian
            prefix = 2
        } else {
            encoding = preferred ?? .utf8
            prefix = 0
        }
        if let preferred, preferred != encoding { return nil }
        let payload = data.dropFirst(prefix)
        if encoding == .utf8 && payload.count >= 512 * 1024, let lines = LineIndex(plainASCII: payload) {
            let doc = Document(string: "", url: url)
            doc.deferredText = nil
            doc.buffer = GapBuffer(ascii: payload)
            doc.lineIndex = lines
            doc.hasByteOrderMark = prefix > 0
            doc.originalBytes = data
            doc.savedContent = .bytes(data)
            return doc
        }
        if encoding == .utf16LittleEndian || encoding == .utf16BigEndian {
            if payload.count % 2 != 0 { return nil }
        } else if payload.contains(0) { return nil }
        var actual = encoding
        var decoded = String(data: payload, encoding: encoding)
        if decoded == nil, prefix == 0, preferred == nil {
            // GB18030 includes GBK. Reject lossy guesses and prefer Latin-1
            // when there is no evidence of Chinese text.
            if let chinese = String(data: payload, encoding: gb18030),
               chinese.unicodeScalars.contains(where: { (0x3400...0x9FFF).contains($0.value) || (0x20000...0x323AF).contains($0.value) }),
               chinese.data(using: gb18030) == payload {
                actual = gb18030
                decoded = chinese
            } else if !payload.contains(where: { (0x80...0x9F).contains($0) }) {
                actual = .isoLatin1
                decoded = String(data: payload, encoding: actual)
            }
        }
        guard let text = decoded, !hasBinaryControls(text) else { return nil }
        let doc = Document(string: text, url: url)
        // Build the UTF-16 buffer and line table on the loader's queue.
        _ = doc.lineIndex
        doc.encoding = actual
        doc.hasByteOrderMark = prefix > 0
        doc.lineEnding = detectLineEnding(text)
        doc.originalBytes = data
        doc.savedContent = .bytes(data)
        return doc
    }

    func enterHex() throws {
        guard binary == nil, richText == nil, webDocument == nil else { return }
        let bytes = try encodedText()
        beginModeChange()
        binary = BinaryBuffer(data: bytes, dirty: modeContentIsDirty)
        binary?.onEdit = { [weak self] in self?.contentWasEdited() }
    }

    func enterRichText() {
        guard binary == nil, richText == nil, webDocument == nil else { return }
        let content = NSAttributedString(string: string(in: 0..<length), attributes: RichTextBuffer.textAttributes)
        let dirty = isDirty
        beginModeChange()
        richText = RichTextBuffer(content: content, dirty: dirty)
    }

    /// The document identity stays stable for diff, recovery and search tabs.
    /// Earlier mode buffers retain their own grouped edits in memory.
    func textDocument() throws -> Document {
        guard let binary else { return self }
        guard let decoded = Self.decode(binary.data, url: url) else {
            throw NSError(domain: "LightningText", code: 3, userInfo: [
                NSLocalizedDescriptionKey: "These bytes contain binary or invalid text. Continue editing in Hex Mode."
            ])
        }
        // A read-only Hex peek should leave the text undo/redo stacks untouched.
        if !binary.canUndo, !binary.canRedo, let previous = previousModes.last,
           previous.binary == nil, previous.rich == nil, try encodedText() == binary.data {
            previousModes.removeLast()
            restoreMode(previous)
            return self
        }
        beginModeChange()
        self.binary = nil
        deferredText = nil
        buffer = decoded.buffer
        lineIndex = decoded.lineIndex
        undo = UndoLog()
        originalBytes = decoded.originalBytes
        encoding = decoded.encoding
        hasByteOrderMark = decoded.hasByteOrderMark
        lineEnding = decoded.lineEnding
        selections = SelectionSet()
        savedRevision = decoded.savedRevision
        resetAfterModeChange()
        return self
    }

    private func captureMode() -> ModeState {
        ModeState(id: modeID, buffer: buffer, lines: lineIndex, undo: undo, selections: selections,
                  binary: binary, rich: richText, encoding: encoding, bom: hasByteOrderMark,
                  ending: lineEnding, original: originalBytes, savedRevision: savedRevision)
    }

    private func beginModeChange() {
        endUndoGroup()
        usesModeHistory = true
        previousModes.append(captureMode())
        if previousModes.count > 500 { previousModes.removeFirst() }
        modeID = UUID()
        dirtyKey = ""
    }

    private func restoreMode(_ mode: ModeState) {
        modeID = mode.id
        deferredText = nil
        buffer = mode.buffer; lineIndex = mode.lines; undo = mode.undo
        binary = mode.binary; richText = mode.rich
        encoding = mode.encoding; hasByteOrderMark = mode.bom; lineEnding = mode.ending
        originalBytes = mode.original; savedRevision = mode.savedRevision
        selections = mode.selections
        resetAfterModeChange()
    }

    private func resetAfterModeChange() {
        generation += 1
        lastEditOldLines = nil; lastEditNewLines = nil; lastAppliedEdits = []
        tokenCache.removeAll(); cachedTokenCount = 0; lineStates.removeAll(); computedStates = 0
        invalidateTokens(fromLine: 0)
        dirtyKey = ""
    }

    var retainedModeIDs: Set<UUID> {
        Set(previousModes.map(\.id) + futureModes.map(\.id) + [modeID])
    }
    private var localCanUndo: Bool { richText?.history.localCanUndo ?? binary?.canUndo ?? undo.canUndo }
    private var localCanRedo: Bool { richText?.history.localCanRedo ?? binary?.canRedo ?? undo.canRedo }
    var canUndoContent: Bool { localCanUndo || previousModes.contains(where: \.canUndo) }
    private var redoBehindPeek: Bool {
        guard !localCanUndo, !localCanRedo else { return false }
        for mode in previousModes.reversed() {
            if mode.canRedo { return true }
            if mode.canUndo { return false }
        }
        return false
    }
    var canRedoContent: Bool { localCanRedo || futureModes.contains(where: \.canRedo) || redoBehindPeek }

    func undoContent() {
        guard canUndoContent else { return }
        replayingModes = true
        defer { replayingModes = false; dirtyKey = "" }
        while !localCanUndo, let mode = previousModes.popLast() {
            futureModes.append(captureMode())
            restoreMode(mode)
        }
        if let rich = richText { rich.history.undoLocal() }
        else if let binary { binary.undo() }
        else { undoLast() }
    }

    func redoContent() {
        guard canRedoContent else { return }
        replayingModes = true
        defer { replayingModes = false; dirtyKey = "" }
        // Merely peeking in another mode must not hide an existing redo branch.
        while redoBehindPeek, let mode = previousModes.popLast() {
            futureModes.append(captureMode())
            restoreMode(mode)
        }
        while !localCanRedo, let mode = futureModes.popLast() {
            previousModes.append(captureMode())
            restoreMode(mode)
        }
        if let rich = richText { rich.history.redoLocal() }
        else if let binary { binary.redo() }
        else { redoLast() }
    }

    func contentWasEdited() {
        dirtyKey = ""
        guard !replayingModes else { return }
        futureModes.removeAll()
        for mode in previousModes {
            mode.undo.discardRedo()
            mode.binary?.discardRedo()
        }
    }

    private func rememberSavedContent(_ bytes: Data? = nil) {
        if let richText { savedContent = .rich(NSAttributedString(attributedString: richText.storage)) }
        else if let bytes { savedContent = .bytes(bytes) }
        else if let binary { savedContent = .bytes(binary.data) }
        else { savedContent = (try? encodedText()).map { .bytes($0) } ?? .text(string(in: 0..<length)) }
        dirtyKey = ""
    }

    /// Saved content belongs to the document, not to one mode's revision counter.
    /// Compare once per revision when a document has crossed editing modes.
    private var modeContentIsDirty: Bool {
        let key = "\(modeID):\(generation):\(binary?.historyRevision ?? -1):\(richText?.contentVersion ?? -1)"
        if key == dirtyKey { return dirtyValue }
        var equal = false
        if let savedContent {
            switch savedContent {
            case .rich(let saved):
                if let richText { equal = RichTextBuffer.sameContent(richText.storage, saved) }
                else if !Self.hasAttachment(saved) {
                    equal = binary.map { (try? encode(saved.string)) == $0.data } ??
                        (string(in: 0..<length) == saved.string)
                }
            case .bytes(let saved):
                if let richText, !Self.hasAttachment(richText.storage), let plain = Self.decode(saved, url: url) {
                    equal = richText.storage.string == plain.string(in: 0..<plain.length)
                } else if let binary { equal = binary.data == saved }
                else if richText == nil { equal = (try? encodedText()) == saved }
            case .digest(let digest):
                let bytes: Data?
                if let binary { bytes = binary.data }
                else if let richText {
                    bytes = Self.hasAttachment(richText.storage) ? nil : try? encode(richText.storage.string)
                } else { bytes = try? encodedText() }
                equal = bytes.map { Data(SHA256.hash(data: $0)) == digest } ?? false
            case .text(let saved):
                if let richText { equal = !Self.hasAttachment(richText.storage) && richText.storage.string == saved }
                else if let binary { equal = (try? encode(saved)) == binary.data }
                else { equal = string(in: 0..<length) == saved }
            }
        }
        dirtyKey = key; dirtyValue = !equal
        return !equal
    }

    private static func hasAttachment(_ text: NSAttributedString) -> Bool {
        var found = false
        text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length)) { value, _, stop in
            if value != nil { found = true; stop.pointee = true }
        }
        return found
    }

    static func detectLineEnding(_ text: String) -> String {
        var crlf = 0
        var lf = 0
        var previousWasCR = false
        for byte in text.utf8.prefix(200_000) {
            if byte == 0x0A {
                if previousWasCR { crlf += 1 } else { lf += 1 }
                previousWasCR = false
            } else {
                previousWasCR = byte == 0x0D
            }
        }
        // The sample may end before the first newline, even between CR and LF.
        // Inspect the first complete delimiter without copying the long line.
        if crlf + lf == 0, let cr = text.utf8.firstIndex(of: 13) {
            if text.utf8[..<cr].contains(10) { return "\n" }
            let next = text.utf8.index(after: cr)
            return next != text.utf8.endIndex && text.utf8[next] == 10 ? "\r\n" : "\r"
        }
        return crlf > lf ? "\r\n" : "\n"
    }

    static func normalizeNewlines(_ text: String) -> String {
        guard text.utf8.contains(0x0D) else { return text }
        return text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }

    func save() throws {
        guard let url else { throw NSError(domain: "LightningText", code: 1) }
        try save(to: url)
    }

    func encodedText() throws -> Data {
        if let webDocument { return Data(webDocument.content.utf8) }
        if undo.revision == 0, let originalBytes { return originalBytes }
        return try encode(string(in: 0..<length))
    }

    private func encode(_ source: String) throws -> Data {
        var text = source
        if lineEnding != "\n" {
            text = text.replacingOccurrences(of: "\n", with: lineEnding)
        }
        guard var data = text.data(using: encoding) else {
            throw NSError(domain: "LightningText", code: 2)
        }
        if hasByteOrderMark {
            switch encoding {
            case .utf8: data.insert(contentsOf: [0xEF, 0xBB, 0xBF], at: 0)
            case .utf16LittleEndian: data.insert(contentsOf: [0xFF, 0xFE], at: 0)
            case .utf16BigEndian: data.insert(contentsOf: [0xFE, 0xFF], at: 0)
            default: break
            }
        }
        return data
    }

    func relocated(to destination: URL) {
        url = destination
        if !hasExplicitSyntax { syntax = SyntaxRegistry.syntax(forURL: destination) }
        if let version = diskVersion {
            diskVersion = DiskVersion(restoredDigest: version.digest, targetPath: destination.resolvingSymlinksInPath().path)
        }
        handledDiskStamp = nil
    }

    func externalChange(beforeSaving: Bool = false) -> DiskVersion.Change? {
        guard let url else { return nil }
        return diskVersion?.change(at: url.resolvingSymlinksInPath(), beforeSaving: beforeSaving)
    }

    var savingRemote = false
    var saveAgain = false
    func markRemoteSnapshot(_ bytes: Data, revision: Int, mode: UUID) {
        if mode == modeID { savedRevision = revision }
        keepLocalCopy = false
        savedContent = .bytes(bytes)
        dirtyKey = ""
    }

    func markRemoteSaved(_ bytes: Data) {
        if let binary { binary.markSaved() }
        else { savedRevision = undo.revision; undo.finishGroup(with: selections) }
        keepLocalCopy = false
        rememberSavedContent(bytes)
    }

    func save(to newURL: URL, overwriteExternalChanges: Bool = false) throws {
        if let webDocument, webDocument.plugin.manifest.isTool || webDocument.pending || webDocument.isNew {
            throw PluginError.waiting
        }
        // Keep the tab's URL, but compare and replace the same physical file.
        let target = try DiskVersion.writeTarget(for: newURL)
        if !overwriteExternalChanges,
           newURL.standardizedFileURL == url?.standardizedFileURL || target.path == diskVersion?.targetPath,
           let change = diskVersion?.change(at: target, beforeSaving: true) { throw change }
        let data: Data
        if let richText {
            data = try richText.save(to: newURL, target: target, encode: encode)
        } else {
            data = try binary?.data ?? encodedText()
            try data.write(to: target, options: .atomic)
            if let webDocument { webDocument.markSaved() }
            else if let binary { binary.markSaved() }
            else { savedRevision = undo.revision; undo.finishGroup(with: selections) }
        }
        if webDocument == nil { rememberSavedContent(data) }
        url = newURL
        remote = nil
        diskVersion = DiskVersion(data: data, target: target)
        if data.count >= 524288, binary == nil, richText == nil, webDocument == nil, let digest = diskVersion?.digest {
            savedContent = .digest(digest)
        }
        pendingDiskChange = nil
        handledDiskStamp = nil
        keepLocalCopy = false
        if !hasExplicitSyntax { syntax = SyntaxRegistry.syntax(forURL: newURL) }
    }

    // MARK: - Recovery

    struct Draft: Codable {
        let diagram: String? // Original draw.io draft key
        let pluginID: String?
        let text: String?
        let images: [RichTextBuffer.ImageDraft]?
        let bytes: Data?
        let digest: Data?
        let targetPath: String?
        let encoding: UInt
        let bom: Bool
        let lineEnding: String
    }

    // A background tab can be the only remaining copy after a deletion.
    var needsRecovery: Bool {
        isDirty || pendingDiskChange == .missing || pendingDiskChange == .unreadable
    }

    func draft() throws -> Draft? {
        guard needsRecovery else { return nil }
        let text = binary == nil && webDocument == nil ? (richText?.storage.string ?? deferredText ?? string(in: 0..<length)) : nil
        let plugin = webDocument?.plugin
        return try Draft(diagram: nil, pluginID: plugin?.id,
                         text: webDocument?.content ?? text, images: richText?.imageDrafts(), bytes: binary?.data,
                         digest: diskVersion?.digest, targetPath: diskVersion?.targetPath, encoding: encoding.rawValue,
                         bom: hasByteOrderMark, lineEnding: lineEnding)
    }

    convenience init(draft: Draft, url: URL?, preferred: String.Encoding?) throws {
        let id = draft.diagram == nil ? draft.pluginID.map(PluginLibrary.canonicalID) : PluginLibrary.drawIOID
        let plugin = id.flatMap { PluginLibrary.shared.availableEditor($0) }
        // Old sessions hold XML in diagram. Keep the source editable when disabled.
        let source = draft.diagram ?? draft.text
        self.init(string: draft.images == nil && plugin == nil ? (source ?? "") : "", url: url)
        savedContent = nil
        if let plugin, let content = source {
            webDocument = WebDocumentBuffer(content: content, dirty: true, plugin: plugin)
        } else if let bytes = draft.bytes {
            binary = BinaryBuffer(data: bytes, dirty: true)
        } else if let images = draft.images, let text = draft.text {
            richText = try RichTextBuffer(text: text, images: images)
        } else if source != nil {
            savedRevision = -1
        } else {
            throw CocoaError(.fileReadCorruptFile)
        }
        diskVersion = draft.digest.map { DiskVersion(restoredDigest: $0, targetPath: draft.targetPath) }
        encoding = String.Encoding(rawValue: draft.encoding)
        explicitEncoding = preferred
        hasByteOrderMark = draft.bom
        lineEnding = draft.lineEnding
        binary?.onEdit = { [weak self] in self?.contentWasEdited() }
    }

    // MARK: - Geometry

    var length: Int { deferredText?.utf16.count ?? buffer.count }
    var lineCount: Int { lineIndex.lineCount }

    func lineIndex(for offset: Int) -> Int {
        lineIndex.lineIndex(for: max(0, min(offset, length)))
    }

    func lineStart(_ line: Int) -> Int { lineIndex.start(ofLine: line) }

    func lineContentEnd(_ line: Int) -> Int {
        if line + 1 < lineIndex.lineCount {
            return lineIndex.start(ofLine: line + 1) - 1
        }
        return length
    }

    func lineEndWithNewline(_ line: Int) -> Int {
        if line + 1 < lineIndex.lineCount { return lineIndex.start(ofLine: line + 1) }
        return length
    }

    func lineContentRange(_ line: Int) -> Range<Int> {
        let start = lineStart(line)
        return start..<max(start, lineContentEnd(line))
    }

    func lineText(_ line: Int) -> String {
        buffer.substring(lineContentRange(line))
    }

    func string(in range: Range<Int>) -> String { buffer.substring(range) }

    /// Column (UTF-16 units) of `offset` inside its line.
    func column(of offset: Int) -> Int {
        offset - lineStart(lineIndex(for: offset))
    }

    func offset(line: Int, column: Int) -> Int {
        let start = lineStart(line)
        let end = lineContentEnd(line)
        return min(end, start + max(0, column))
    }

    // MARK: - Editing

    struct EditRequest {
        var range: Range<Int>
        var units: [UInt16]
    }

    /// Apply several edits as one undoable step. Ranges must not overlap.
    func perform(_ requests: [EditRequest], kind: UndoGroup.Kind = .other, selectionAfter: SelectionSet? = nil) {
        let sorted = requests.filter { !$0.range.isEmpty || !$0.units.isEmpty }
            .sorted { $0.range.lowerBound > $1.range.lowerBound }
        guard let first = sorted.first else { return }
        var boundary = length
        for request in sorted {
            guard request.range.lowerBound >= 0, request.range.upperBound <= boundary else { return }
            boundary = request.range.lowerBound
        }
        contentWasEdited()
        lastAppliedEdits = sorted
        undo.beginGroup(selection: selections, kind: sorted.count == 1 ? kind : .other,
                        range: sorted.count == 1 ? first.range : nil)

        var oldLines: Range<Int>?
        var newLines: Range<Int>?
        for request in sorted {
            let oldStart = lineIndex(for: request.range.lowerBound)
            let oldEnd = lineIndex(for: request.range.upperBound) + 1
            let removed = buffer.remove(request.range)
            if !request.units.isEmpty {
                buffer.insert(request.units, at: request.range.lowerBound)
            }
            lineIndex.adjust(offset: request.range.lowerBound, removed: request.range.count, inserted: request.units)
            undo.append(TextEdit(offset: request.range.lowerBound, removed: removed, inserted: request.units))
            invalidateTokens(fromLine: lineIndex(for: request.range.lowerBound))
            let newStart = lineIndex(for: request.range.lowerBound)
            let newEnd = lineIndex(for: request.range.lowerBound + request.units.count) + 1
            oldLines = oldLines.map { min($0.lowerBound, oldStart)..<max($0.upperBound, oldEnd) } ?? (oldStart..<oldEnd)
            newLines = newLines.map { min($0.lowerBound, newStart)..<max($0.upperBound, newEnd) } ?? (newStart..<newEnd)
        }

        lastEditOldLines = sorted.count == 1 ? oldLines : nil
        lastEditNewLines = sorted.count == 1 ? newLines : nil
        if let selectionAfter {
            selections.setMany(selectionAfter.items, primary: selectionAfter.primaryIndex)
        } else {
            // Edits such as cut and replace can remove the current caret's line.
            selections.setMany(selections.items.map { Selection(min($0.anchor, length), min($0.head, length)) })
        }
        generation += 1
    }

    func insertTransient(_ text: String, at offset: Int) {
        perform([EditRequest(range: offset..<offset, units: Array(text.utf16))])
    }

    func undoLast() {
        undo.finishGroup(with: selections)
        guard let group = undo.popUndo() else { return }
        applyUndoGroup(group, inverse: true)
        selections.setMany(group.selectionBefore.items, primary: group.selectionBefore.primaryIndex)
        generation += 1
    }

    func redoLast() {
        undo.finishGroup(with: selections)
        guard let group = undo.popRedo() else { return }
        applyUndoGroup(group, inverse: false)
        selections.setMany(group.selectionAfter.items, primary: group.selectionAfter.primaryIndex)
        generation += 1
    }

    private func applyUndoGroup(_ group: UndoGroup, inverse: Bool) {
        lastAppliedEdits = []
        var oldLines: Range<Int>?
        var newLines: Range<Int>?
        // Edits use offsets at the moment they were applied. Replay in
        // original order, then reverse that order only when undoing.
        for index in group.edits.indices {
            let edit = group.edits[inverse ? group.edits.count - 1 - index : index]
            let range: Range<Int>
            let replacement: [UInt16]
            if inverse {
                range = edit.offset..<(edit.offset + edit.insertedLength)
                replacement = edit.removed
            } else {
                range = edit.offset..<(edit.offset + edit.removedLength)
                replacement = edit.inserted
            }
            guard range.lowerBound >= 0, range.upperBound <= length else { continue }
            lastAppliedEdits.append(EditRequest(range: range, units: replacement))
            let oldStart = lineIndex(for: range.lowerBound)
            let oldEnd = lineIndex(for: range.upperBound) + 1
            buffer.remove(range)
            if !replacement.isEmpty { buffer.insert(replacement, at: range.lowerBound) }
            lineIndex.adjust(offset: range.lowerBound, removed: range.count, inserted: replacement)
            invalidateTokens(fromLine: lineIndex(for: range.lowerBound))
            let newStart = lineIndex(for: range.lowerBound)
            let newEnd = lineIndex(for: range.lowerBound + replacement.count) + 1
            oldLines = oldLines.map { min($0.lowerBound, oldStart)..<max($0.upperBound, oldEnd) } ?? (oldStart..<oldEnd)
            newLines = newLines.map { min($0.lowerBound, newStart)..<max($0.upperBound, newEnd) } ?? (newStart..<newEnd)
        }
        lastEditOldLines = group.edits.count == 1 ? oldLines : nil
        lastEditNewLines = group.edits.count == 1 ? newLines : nil
    }

    func endUndoGroup() {
        undo.finishGroup(with: selections)
    }

    func markSaved() {
        savedRevision = undo.revision
        undo.finishGroup(with: selections)
        rememberSavedContent()
    }

    // MARK: - Token cache

    private func invalidateTokens(fromLine line: Int) {
        let floor = max(0, line - 1)
        if !tokenCache.isEmpty {
            for key in tokenCache.keys where key >= floor {
                cachedTokenCount -= tokenCache.removeValue(forKey: key)?.tokens.count ?? 0
            }
        }
        if computedStates > floor { computedStates = floor }
    }

    func tokens(forLine line: Int) -> LineTokens {
        if let cached = tokenCache[line] { return cached }
        let state = stateBefore(line: line)
        let result = tokenizeLine(line, state: state)
        if tokenCache.count >= 512 || cachedTokenCount + result.tokens.count > 32_768 {
            tokenCache.removeAll(keepingCapacity: true)
            cachedTokenCount = 0
        }
        tokenCache[line] = result
        cachedTokenCount += result.tokens.count
        if line >= computedStates {
            storeState(result.endState, at: line)
        }
        return result
    }

    private func tokenizeLine(_ line: Int, state: Int32) -> LineTokens {
        guard lineContentRange(line).count <= Self.syntaxLineLimit else {
            return LineTokens(tokens: [], endState: 0)
        }
        return syntax.tokenize(line: lineText(line), startState: state)
    }

    private func storeState(_ state: Int32, at line: Int) {
        if lineStates.count <= line {
            lineStates.append(contentsOf: repeatElement(0, count: line - lineStates.count + 256))
        }
        lineStates[line] = state
        computedStates = max(computedStates, line + 1)
    }

    private func stateBefore(line: Int) -> Int32 {
        if line <= 0 { return 0 }
        if computedStates >= line { return lineStates[line - 1] }

        var start = computedStates
        if line - start > 4096 {
            // Very long jump (Go To Line on a huge file): restart from a nearby
            // point rather than re-parsing megabytes.
            start = max(0, line - 256)
            computedStates = start
            ensureStateCapacity(line)
            if start < line { for i in start..<line { lineStates[i] = 0 } }
        }
        ensureStateCapacity(line)

        var state: Int32 = start == 0 ? 0 : lineStates[start - 1]
        var i = start
        while i < line {
            let result = autoreleasepool { tokenizeLine(i, state: state) }
            state = result.endState
            storeState(state, at: i)
            i += 1
        }
        return lineStates[line - 1]
    }

    private func ensureStateCapacity(_ line: Int) {
        if lineStates.count <= line {
            lineStates.append(contentsOf: repeatElement(0, count: line - lineStates.count + 256))
        }
    }

    // MARK: - Display metadata

    var displayName: String { url?.lastPathComponent ?? remote?.url.lastPathComponent ?? webDocument?.plugin.title ?? L("untitled") }

    var tabTitle: String {
        if remote != nil { return "↗ " + displayName }
        if let url { return url.lastPathComponent }
        if webDocument != nil { return displayName }
        guard binary == nil else { return L("untitled") }
        if let richText {
            let title = String(richText.storage.string.lazy.prefix { !$0.isNewline }.prefix(15))
                .replacingOccurrences(of: "\u{fffc}", with: "🖼")
            return title.isEmpty ? L("untitled") : title
        }
        if let deferredText {
            // A tab switch asks every draft for its title. Cache only the
            // literal prefix while this draft is still an immutable string.
            if deferredTitle == nil {
                deferredTitle = String(deferredText.prefix(15).prefix { $0 != "\n" })
            }
            if let title = deferredTitle, !title.isEmpty { return title }
            return L("untitled")
        }
        let end = lineContentEnd(0)
        guard end > 0 else { return L("untitled") }
        // Include the next grapheme so a truncated UTF-16 chunk cannot split
        // the fifteenth displayed character, including long emoji sequences.
        var length = min(end, 64)
        var text = string(in: 0..<length)
        while length < end && text.prefix(16).count <= 15 {
            length = min(end, length * 2)
            text = string(in: 0..<length)
        }
        return String(text.prefix(15))
    }

    var displayPath: String {
        guard let url else { return L("untitled") }
        return url.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
    }

    var encodingName: String {
        switch encoding {
        case .utf16LittleEndian, .utf16BigEndian, .utf16: return "UTF-16"
        case Self.gb18030: return "GB18030 (GBK)"
        case .isoLatin1: return "Western (ISO 8859-1)"
        default: return hasByteOrderMark ? "UTF-8 with BOM" : "UTF-8"
        }
    }

    var lineEndingName: String {
        switch lineEnding {
        case "\r\n": return "Windows"
        case "\r": return "Mac CR"
        default: return "Unix"
        }
    }

    var rulerColumn: CGFloat { layout?.xForOffset(selections.primary.head) ?? 0 }
}

protocol EditorLayout: AnyObject {
    func xForOffset(_ offset: Int) -> CGFloat
    func offset(forX x: CGFloat, line: Int) -> Int
    var visibleLineCount: Int { get }

    /// Move `rowDelta` screen rows from `offset` (word wrap makes one document
    /// line span several rows). Returning nil falls back to line arithmetic.
    func verticalNeighbor(from offset: Int, rowDelta: Int, goalX: CGFloat?) -> (offset: Int, goalX: CGFloat)?
    /// Start of the screen row containing `offset`; nil means "use the line".
    func visualLineStart(_ offset: Int) -> Int?
    /// End of the screen row containing `offset`; nil means "use the line".
    func visualLineEnd(_ offset: Int) -> Int?
}

extension EditorLayout {
    func verticalNeighbor(from offset: Int, rowDelta: Int, goalX: CGFloat?) -> (offset: Int, goalX: CGFloat)? { nil }
    func visualLineStart(_ offset: Int) -> Int? { nil }
    func visualLineEnd(_ offset: Int) -> Int? { nil }
}
