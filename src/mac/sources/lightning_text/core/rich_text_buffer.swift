import AppKit
import UniformTypeIdentifiers

/// Inline images occupy one UTF-16 unit in the editor. On disk each is a
/// normal Markdown image reference backed by a file in the adjacent assets/.
final class RichTextBuffer {
    let storage: NSTextStorage
    let history = EditorUndoManager()
    private(set) var contentVersion = 0
    private var saved: NSAttributedString?
    private var cachedCount: TextStatistics.RichCount?
    private var countObserver: NSObjectProtocol?

    init(content: NSAttributedString, dirty: Bool = false) {
        storage = NSTextStorage(attributedString: content)
        countObserver = NotificationCenter.default.addObserver(forName: NSTextStorage.didProcessEditingNotification,
            object: storage, queue: nil) { [weak self] _ in
                self?.cachedCount = nil
                self?.contentVersion += 1
            }
        if !dirty { markSaved() }
    }

    deinit {
        if let countObserver { NotificationCenter.default.removeObserver(countObserver) }
    }

    func count(in range: NSRange? = nil) -> TextStatistics.RichCount {
        if range == nil, let cachedCount { return cachedCount }
        let full = NSRange(location: 0, length: storage.length)
        let selected = range.map { NSIntersectionRange($0, full) } ?? full
        var result = TextStatistics.RichCount()
        var cursor = selected.location
        let string = storage.string as NSString
        storage.enumerateAttribute(.attachment, in: selected) { value, range, _ in
            guard value is NSTextAttachment else { return }
            result.characters += string.substring(with: NSRange(location: cursor, length: range.location - cursor)).count
            result.images += range.length
            cursor = NSMaxRange(range)
        }
        result.characters += string.substring(with: NSRange(location: cursor, length: NSMaxRange(selected) - cursor)).count
        if range == nil { cachedCount = result }
        return result
    }

    var isDirty: Bool {
        guard let saved else { return true }
        return !Self.sameContent(storage, saved)
    }

    /// Font, color and spacing are editor preferences, never document edits.
    static func sameContent(_ lhs: NSAttributedString, _ rhs: NSAttributedString) -> Bool {
        func content(_ value: NSAttributedString) -> NSAttributedString {
            let copy = NSMutableAttributedString(attributedString: value)
            for key in [NSAttributedString.Key.font, .foregroundColor, .paragraphStyle] {
                copy.removeAttribute(key, range: NSRange(location: 0, length: copy.length))
            }
            return copy
        }
        return content(lhs).isEqual(to: content(rhs))
    }

    func markSaved() {
        saved = NSAttributedString(attributedString: storage)
    }

    // Recovery must not create assets next to the original file. Keep image
    // bytes, their source spelling and UTF-16 positions in the private draft.
    struct ImageDraft: Codable {
        let offset: Int
        let filename: String
        let data: Data
        let prefix: String?
    }

    func imageDrafts() throws -> [ImageDraft] {
        var result: [ImageDraft] = []
        var offset = 0
        while offset < storage.length {
            var range = NSRange()
            if let image = storage.attribute(.attachment, at: offset, effectiveRange: &range) as? NSTextAttachment {
                guard let file = image.fileWrapper, file.isRegularFile, let bytes = file.regularFileContents,
                      let name = file.preferredFilename else { throw CocoaError(.fileWriteUnknown) }
                result.append(ImageDraft(offset: offset, filename: name, data: bytes,
                    prefix: storage.attribute(.markdownPrefix, at: offset, effectiveRange: nil) as? String))
                offset += 1
            } else {
                offset = NSMaxRange(range)
            }
        }
        return result
    }

    convenience init(text: String, images: [ImageDraft]) throws {
        let content = NSMutableAttributedString(string: text, attributes: Self.textAttributes)
        for image in images {
            guard (0..<content.length).contains(image.offset),
                  (text as NSString).character(at: image.offset) == 0xfffc,
                  NSBitmapImageRep(data: image.data) != nil else { throw CocoaError(.fileReadCorruptFile) }
            let run = Self.attachment(image.data, named: image.filename)
            if let prefix = image.prefix {
                run.addAttribute(.markdownPrefix, value: prefix, range: NSRange(location: 0, length: 1))
            }
            content.replaceCharacters(in: NSRange(location: image.offset, length: 1), with: run)
        }
        self.init(content: content, dirty: true)
    }

    static var textAttributes: [NSAttributedString.Key: Any] {
        {
            let paragraph = NSMutableParagraphStyle()
            paragraph.minimumLineHeight = SettingsStore.shared.settings.lineHeight
            paragraph.tabStops = []
            paragraph.defaultTabInterval = SettingsStore.shared.settings.charWidth * CGFloat(SettingsStore.shared.settings.tabSize)
            return [.font: SettingsStore.shared.settings.font, .foregroundColor: Theme.shared.color("foreground"),
                    .paragraphStyle: paragraph]
        }()
    }

    private(set) var markdownImageRanges: [NSRange] = []

    func displayedRange(for source: NSRange) -> NSRange {
        func position(_ offset: Int, end: Bool) -> Int {
            var removed = 0
            for range in markdownImageRanges {
                if offset >= NSMaxRange(range) { removed += range.length - 1 }
                else if offset > range.location { return range.location - removed + (end ? 1 : 0) }
                else { break }
            }
            return offset - removed
        }
        let start = position(source.location, end: false)
        let end = position(NSMaxRange(source), end: true)
        return NSRange(location: start, length: max(0, end - start))
    }

    static func open(markdown: String, url: URL) -> RichTextBuffer? {
        guard markdown.contains("assets/") else { return nil }
        let assets = MarkdownAssets(document: url)
        let source = markdown as NSString
        let content = NSMutableAttributedString()
        var cursor = 0
        var imageRanges: [NSRange] = []
        // Leave fenced and inline code, escaped markup, missing images and
        // external links as editable source. Only resolve local asset names.
        let fence = #"^ {0,3}(\x60{3,}|~{3,})[^\n]*\n.*?(?:^ {0,3}\1[ \t]*$|\z)"#
        let inlineCode = #"(\x60+)[^\n]*?\2"#
        let link = #"(?<!\\)(!\[[^\]\n]*\]\((?:\./)?assets/)([\p{L}\p{N}_.-]+\.(?:png|jpg|jpeg|gif|webp|heic))\)"#
        let regex = try! NSRegularExpression(pattern: [fence, inlineCode, link].joined(separator: "|"),
                                             options: [.caseInsensitive, .anchorsMatchLines, .dotMatchesLineSeparators])
        func appendText(until end: Int) {
            let text = source.substring(with: NSRange(location: cursor, length: end - cursor))
            content.append(NSAttributedString(string: text, attributes: textAttributes))
        }
        regex.enumerateMatches(in: markdown, range: NSRange(location: 0, length: source.length)) { match, _, _ in
            guard let match, match.range(at: 4).location != NSNotFound else { return }
            let name = source.substring(with: match.range(at: 4))
            guard let data = assets.read(name), NSBitmapImageRep(data: data) != nil else { return }
            imageRanges.append(match.range)
            appendText(until: match.range.location)
            let run = attachment(data, named: name)
            run.addAttribute(.markdownPrefix, value: source.substring(with: match.range(at: 3)),
                             range: NSRange(location: 0, length: 1))
            content.append(run)
            cursor = NSMaxRange(match.range)
        }
        guard cursor > 0 else { return nil }
        appendText(until: source.length)
        let buffer = RichTextBuffer(content: content)
        buffer.markdownImageRanges = imageRanges
        return buffer
    }

    func save(to url: URL, target: URL, encode: (String) throws -> Data) throws -> Data {
        guard MarkdownAssets.isMarkdown(url) else {
            throw NSError(domain: "LightningText", code: 4, userInfo: [
                NSLocalizedDescriptionKey: "Choose a Markdown (.md) file to save images and text."
            ])
        }
        var assets = MarkdownAssets(document: target)
        do {
            let source = storage.string as NSString
            var markdown = ""
            var index = 0
            while index < storage.length {
                var range = NSRange()
                if let image = storage.attribute(.attachment, at: index, effectiveRange: &range) as? NSTextAttachment {
                    let prefix = storage.attribute(.markdownPrefix, at: index, effectiveRange: nil) as? String
                    let filename = try assets.store(image)
                    markdown += (prefix ?? "![image](assets/") + filename + ")"
                    index += 1
                } else {
                    let end = NSMaxRange(range)
                    markdown += source.substring(with: NSRange(location: index, length: end - index))
                    index = end
                }
            }
            let data = try encode(markdown)
            try data.write(to: target, options: .atomic)
            markSaved()
            return data
        } catch {
            assets.rollback()
            throw error
        }
    }

    static func plainText(from board: NSPasteboard) -> String? {
        if let text = board.string(forType: .string) { return text }
        if let rtf = board.data(forType: .rtf),
           let attributed = NSAttributedString(rtf: rtf, documentAttributes: nil) {
            return attributed.string
        }
        if let html = board.data(forType: .html) {
            return NSAttributedString(html: html, documentAttributes: nil)?.string
        }
        return nil
    }

    private static func attachment(_ data: Data, named name: String) -> NSMutableAttributedString {
        let file = FileWrapper(regularFileWithContents: data)
        file.preferredFilename = name
        let run = NSMutableAttributedString(attachment: NSTextAttachment(fileWrapper: file))
        run.addAttributes(textAttributes, range: NSRange(location: 0, length: 1))
        return run
    }

    private static func inlineImage(_ data: Data) -> NSAttributedString? {
        guard let bitmap = NSBitmapImageRep(data: data), bitmap.pixelsWide > 0, bitmap.pixelsHigh > 0,
              let png = data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10])
                  ? data : bitmap.representation(using: .png, properties: [:]) else { return nil }
        return attachment(png, named: MarkdownAssets.pngName(for: png))
    }

    private static let imageTypes: [NSPasteboard.PasteboardType] = [
        .png, .tiff, .init(UTType.jpeg.identifier), .init(UTType.heic.identifier), .init(UTType.gif.identifier)
    ]
    static let pasteTypes = imageTypes + [.rtfd, .fileURL, .string, .rtf, .html]

    static func image(from board: NSPasteboard) -> NSAttributedString? {
        // Finder may supply only the local file URL when copying an image.
        if let path = board.string(forType: .fileURL), let url = URL(string: path), url.isFileURL,
           url.host?.isEmpty != false, let type = UTType(filenameExtension: url.pathExtension),
           type.conforms(to: .image), (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
           let data = try? Data(contentsOf: url), let image = inlineImage(data) { return image }
        // AppKit copies a selection containing text and images as flat RTFD.
        // Keep their order while stripping formatting that Markdown can't store.
        if let data = board.data(forType: .rtfd),
           let selection = NSAttributedString(rtfd: data, documentAttributes: nil),
           selection.containsAttachments {
            let content = NSMutableAttributedString()
            var valid = true
            selection.enumerateAttribute(.attachment, in: NSRange(location: 0, length: selection.length)) { value, range, stop in
                if let attachment = value as? NSTextAttachment {
                    guard let file = attachment.fileWrapper, file.isRegularFile, let data = file.regularFileContents,
                          let image = inlineImage(data) else {
                        valid = false
                        stop.pointee = true
                        return
                    }
                    for _ in 0..<range.length { content.append(image) }
                } else {
                    let text = (selection.string as NSString).substring(with: range)
                    content.append(NSAttributedString(string: Document.normalizeNewlines(text), attributes: textAttributes))
                }
            }
            if valid { return content }
        }
        for type in imageTypes {
            if let data = board.data(forType: type), let image = inlineImage(data) { return image }
        }
        return nil
    }
}

private extension NSAttributedString.Key {
    static let markdownPrefix = NSAttributedString.Key("LightningTextMarkdownImagePrefix")
}
