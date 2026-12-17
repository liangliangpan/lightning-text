import AppKit

/// Paths in the repository and their packaged counterparts.
enum HelpPage: String, CaseIterable {
    case readme = "README.md"
    case chinese = "readme_cn.md"
    case guide = "GUIDE.md"
    case comparisonEnglish = "report/sublime_text_comparison.en.md"
    case protocolEnglish = "plugins/README.en.md"
    case protocolGuide = "plugins/README.md"
    case comparison = "report/sublime_text_comparison.md"

    // Resolve links as if every guide were in its repository location,
    // including the Chinese protocol stored at the bundle root.
    var previewURL: URL? {
        Bundle.main.resourceURL?.appendingPathComponent("help/" + rawValue)
    }

    var url: URL? {
        self == .protocolGuide ? Bundle.main.resourceURL?.appendingPathComponent("Plugin-Protocol.md") : previewURL
    }

    static func matching(_ url: URL?) -> HelpPage? {
        guard let url, url.pathExtension == "md" else { return nil }
        return allCases.first { $0.url == url }
    }

    static func relativePath(for target: URL, from source: URL?) -> String? {
        guard matching(source) != nil, let root = readme.url?.deletingLastPathComponent() else { return nil }
        let prefix = root.path + "/"
        guard target.path.hasPrefix(prefix) else { return nil }
        return String(target.path.dropFirst(prefix.count))
    }
}

enum PreviewType: String, CaseIterable {
    case markdown, html, svg

    var title: String {
        switch self {
        case .markdown: return "Markdown"
        case .html: return "HTML"
        case .svg: return "SVG"
        }
    }

    init?(url: URL) {
        if MarkdownAssets.isMarkdown(url) { self = .markdown; return }
        switch url.pathExtension.lowercased() {
        case "html", "htm", "xhtml", "shtml": self = .html
        case "svg": self = .svg
        default: return nil
        }
    }
}

/// The editor never links WebKit. Only opening a preview resolves the
/// plug-in class, snapshots the buffer and creates a web view.
final class DocumentPreview {
    let view: NSView
    let url: URL?
    private(set) weak var document: Document?
    private var escapeMonitor: Any?
    private var pendingUpdate: DispatchWorkItem?
    var hasFocus: Bool {
        guard let focus = view.window?.firstResponder as? NSView else { return false }
        return focus === view || focus.isDescendant(of: view)
    }

    static func available(for document: Document) -> Bool {
        guard document.binary == nil, document.webDocument == nil else { return false }
        guard let url = document.url else {
            return document.richText != nil || ["Markdown", "HTML"].contains(document.syntax.name)
        }
        return PreviewType(url: url) != nil
    }

    private static func options(for document: Document) throws -> [String: Any] {
        let url = document.url
        var images: [String: Data] = [:]
        let source: String
        if let rich = document.richText {
            let string = NSMutableString(string: rich.storage.string)
            // Virtual paths preserve alt text and avoid saving pasted images
            // or accidentally reusing an older file with the same name.
            let prefix = UUID().uuidString
            for draft in try rich.imageDrafts().reversed() {
                let name = "\(prefix)-\(draft.offset)." + (draft.filename as NSString).pathExtension
                let directory = url?.deletingLastPathComponent() ?? URL(fileURLWithPath: "/")
                images[directory.appendingPathComponent("assets/" + name).path] = draft.data
                let link = (draft.prefix ?? "![image](assets/") + name + ")"
                string.replaceCharacters(in: NSRange(location: draft.offset, length: 1), with: link)
            }
            source = string as String
        } else {
            source = document.string(in: 0..<document.length)
        }
        var options: [String: Any] = [
            "source": source, "images": images, "error": L("Could not display the preview."),
            "markdown": document.richText != nil || (url.map(MarkdownAssets.isMarkdown) ?? (document.syntax.name == "Markdown"))
        ]
        options["documentURL"] = HelpPage.matching(url)?.previewURL ?? url
        return options
    }

    private static var controlLabels: [String] {
        [T("Use Full Width", "使用全宽"), T("Restore Reading Width", "恢复阅读宽度"),
         T("View Table Full Screen", "全屏查看表格"), T("Restore Table", "收起表格"), T("Table", "表格"),
         T("Drag to resize column, double-click to reset", "拖动调整列宽，双击恢复默认宽度")]
    }

    func updateLanguage() {
        _ = view.perform(NSSelectorFromString("updateControlLabels:"), with: Self.controlLabels)
    }

    init(document: Document, target: MainWindowController, onEscape: @escaping () -> Void) throws {
        self.document = document
        url = document.url
        var options = try Self.options(for: document)
        options["previewTarget"] = target
        if options["markdown"] as? Bool == true { options["controlLabels"] = Self.controlLabels }
        let selector = NSSelectorFromString("previewWithOptions:")
        guard let path = Bundle.main.builtInPlugInsURL?.appendingPathComponent("DocumentPreview.bundle"),
              let factory = Bundle(url: path)?.principalClass as? NSObject.Type,
              factory.responds(to: selector),
              let result = factory.perform(selector, with: options)?.takeUnretainedValue() as? NSView else {
            throw NSError(domain: "DocumentPreview", code: 1, userInfo: [
                NSLocalizedDescriptionKey: L("The preview module could not be loaded. Rebuild the app with ./src/build.sh.")
            ])
        }
        view = result
        // WebKit moves its view to a separate window for element fullscreen.
        view.appearance = SettingsStore.shared.settings.windowAppearance
        escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53, let self, event.window === view.window, hasFocus else { return event }
            if view.perform(NSSelectorFromString("dismissTable")) != nil { return nil }
            onEscape()
            return nil
        }
    }

    func scrollToHeading(_ index: Int) {
        _ = view.perform(NSSelectorFromString("scrollToFragment:"), with: NSNumber(value: index))
    }

    func scrollToFragment(_ fragment: String) {
        guard !fragment.isEmpty else { return }
        _ = view.perform(NSSelectorFromString("scrollToFragment:"), with: fragment)
    }

    // Coalesce before making any copy of the buffer or its attachments.
    func scheduleUpdate(for document: Document) {
        self.document = document
        pendingUpdate?.cancel()
        let update = DispatchWorkItem { [weak self, weak document] in
            guard let self, let document else { return }
            let options = try? Self.options(for: document)
            _ = view.perform(NSSelectorFromString("updatePreview:"), with: options)
        }
        pendingUpdate = update
        DispatchQueue.main.asyncAfter(deadline: .now() + (document.length > 1_000_000 ? 0.6 : 0.22), execute: update)
    }

    deinit {
        pendingUpdate?.cancel()
        if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
        view.perform(NSSelectorFromString("stopLoading"))
        view.removeFromSuperview()
    }
}
