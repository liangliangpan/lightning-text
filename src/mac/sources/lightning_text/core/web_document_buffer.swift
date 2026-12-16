import Foundation

/// The native snapshot survives WebView eviction.
final class WebDocumentBuffer {
    let plugin: InstalledPlugin
    private(set) var content: String
    private(set) var isNew: Bool
    private(set) var pending = false
    private var savedContent: String?
    private(set) var isDirty: Bool

    static func recognizesDiagram(_ url: URL) -> Bool {
        let name = url.lastPathComponent.lowercased()
        return name.hasSuffix(".drawio") || name.hasSuffix(".drawio.xml")
    }

    init(content: String, dirty: Bool = false, plugin: InstalledPlugin, isNew: Bool = false) {
        self.plugin = plugin
        self.content = content
        self.isNew = isNew
        savedContent = dirty ? nil : content
        isDirty = dirty
        PluginLibrary.shared.retainVersion(for: self)
    }

    static func open(_ data: Data, plugin: InstalledPlugin) -> WebDocumentBuffer? {
        guard (plugin.isDrawIO || data.count <= PluginArchive.fileLimit),
              let source = String(data: data, encoding: .utf8),
              !Document.hasBinaryControls(source),
              !plugin.isDrawIO || validDiagram(data, source) else { return nil }
        return WebDocumentBuffer(content: source, plugin: plugin)
    }

    // Validate the envelope before dispatching to the visual editor. Keep
    // unrelated XML and malformed files accessible as ordinary source text.
    private static func validDiagram(_ data: Data, _ source: String) -> Bool {
        guard !source.contains("<!DOCTYPE"), !source.contains("<!ENTITY"),
              let tree = try? XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever]),
              let root = tree.rootElement() else { return false }
        if root.name == "mxfile" {
            let pages = root.elements(forName: "diagram")
            guard !pages.isEmpty, pages.allSatisfy({ page in
                if let model = page.elements(forName: "mxGraphModel").first {
                    return !model.elements(forName: "root").isEmpty
                }
                return !(page.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }) else { return false }
        } else if root.name != "mxGraphModel" || root.elements(forName: "root").isEmpty {
            return false
        }
        return true
    }

    // The embed protocol expands compressed pages and normalizes XML on
    // load. Use that representation for undo comparisons, preserving the
    // original file bytes until a real edit occurs.
    func didLoad(_ canonical: String) {
        if isNew { content = canonical; isNew = false }
        if !isDirty { savedContent = canonical }
    }

    func changed() {
        pending = true
        isDirty = true
    }

    func edited(_ snapshot: String) {
        pending = false
        content = snapshot
        isDirty = snapshot != savedContent
    }

    func markSaved() {
        guard isDirty else { return }
        savedContent = content
        isDirty = false
    }
}
