import AppKit
import UniformTypeIdentifiers

/// Finder associates content types, so aliases such as .yaml and .yml need
/// only one request. Resolve them on demand using this Mac's type registry.
struct TextFileAssociations {
    static let groups: [(title: String, extensions: [String])] = [
        ("Text and Markdown", ["txt", "log", "md", "markdown", "gitignore"]),
        ("Structured data", ["json", "jsonl", "ndjson", "yaml", "yml", "xml"]),
        ("Diagram", ["drawio"]),
        ("Source code", ["java", "py", "sh", "swift", "c", "h", "cpp", "cc", "cxx", "hpp"]),
        ("Web development", ["js", "mjs", "jsx", "tsx", "css", "svg"])
    ]
    static let extensions = groups.flatMap(\.extensions)

    struct Result {
        var associated = 0
        var failed: [String] = []
        var stopped = false
    }

    var applicationURL = Bundle.main.bundleURL
    var resolve: (String) -> UTType? = { UTType(filenameExtension: $0) }
    var current: (UTType) -> URL? = { NSWorkspace.shared.urlForApplication(toOpen: $0) }
    var assign: (URL, UTType) async throws -> Void = { app, type in
        try await NSWorkspace.shared.setDefaultApplication(at: app, toOpen: type)
    }

    @MainActor
    func apply(progress: (String) -> Void) async -> Result {
        var result = Result()
        var types: [UTType] = []
        var suffixes: [UTType: [String]] = [:]
        for ext in Self.extensions {
            // Only accept the specific SVG image type. Never claim all images or XML for SVG.
            guard let type = resolve(ext), type != .text, type != .sourceCode,
                  type != .plainText || ext == "txt",
                  ext == "svg" ? type == .svg :
                  (ext == "drawio" || ext == "gitignore") ? type.preferredFilenameExtension == ext :
                    type.conforms(to: .text) || (type.isDynamic && type.preferredFilenameExtension == ext) else {
                result.failed.append(ext)
                continue
            }
            if suffixes[type] == nil { types.append(type) }
            suffixes[type, default: []].append(ext)
        }
        let app = applicationURL.resolvingSymlinksInPath().standardizedFileURL
        func matches(_ type: UTType) -> Bool {
            current(type)?.resolvingSymlinksInPath().standardizedFileURL == app
        }
        // macOS may present a consent prompt. Do not queue prompts in parallel.
        for type in types {
            if Task.isCancelled { result.stopped = true; break }
            guard let extensions = suffixes[type], let first = extensions.first else { continue }
            progress(first)
            if matches(type) {
                result.associated += extensions.count
                continue
            }
            do {
                try await assign(applicationURL, type)
            } catch {
                let reason = error as NSError
                if error is CancellationError ||
                    (reason.domain == NSCocoaErrorDomain && reason.code == NSUserCancelledError) ||
                    (reason.domain == NSOSStatusErrorDomain && reason.code == -128) {
                    result.stopped = true
                    break
                }
                result.failed += extensions
                continue
            }
            if matches(type) { result.associated += extensions.count }
            else { result.failed += extensions }
        }
        return result
    }
}
