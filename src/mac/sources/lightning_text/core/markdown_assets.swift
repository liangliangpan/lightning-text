import AppKit
import CryptoKit

/// One save operation. Several notes may reference the same asset, so existing
/// files are never replaced or garbage-collected when an image is removed.
struct MarkdownAssets {
    private let directory: URL
    private var created: [URL] = []
    private var createdDirectory = false

    init(document: URL) {
        directory = document.deletingLastPathComponent().appendingPathComponent("assets", isDirectory: true)
    }

    static func isMarkdown(_ url: URL) -> Bool {
        ["md", "markdown", "mdown", "mdx"].contains(url.pathExtension.lowercased())
    }

    static func pngName(for bytes: Data) -> String {
        let digest = SHA256.hash(data: bytes).prefix(10).map { String(format: "%02x", $0) }.joined()
        return "image-\(digest).png"
    }

    private func fileType(_ url: URL) -> FileAttributeType? {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return attributes?[.type] as? FileAttributeType
    }

    func read(_ name: String) -> Data? {
        guard fileType(directory) == .typeDirectory else { return nil }
        let url = directory.appendingPathComponent(name)
        guard fileType(url) == .typeRegular else { return nil }
        return try? Data(contentsOf: url)
    }

    mutating func store(_ image: NSTextAttachment) throws -> String {
        guard let file = image.fileWrapper, file.isRegularFile, let data = file.regularFileContents,
              let name = file.preferredFilename,
              name.range(of: #"^[\p{L}\p{N}_.-]+\.(?:png|jpg|jpeg|gif|webp|heic)$"#,
                         options: [.regularExpression, .caseInsensitive]) != nil else {
            throw NSError(domain: "LightningText", code: 5, userInfo: [
                NSLocalizedDescriptionKey: "An attachment could not be saved as a Markdown image."
            ])
        }
        if fileType(directory) == nil {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            createdDirectory = true
        }
        guard fileType(directory) == .typeDirectory else {
            throw NSError(domain: "LightningText", code: 6, userInfo: [
                NSLocalizedDescriptionKey: "Choose a folder where assets can be created as a local directory."
            ])
        }

        let stem = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var candidate = name
        var suffix = 1
        while true {
            let url = directory.appendingPathComponent(candidate)
            if fileType(url) == nil {
                try data.write(to: url, options: .withoutOverwriting)
                created.append(url)
                return candidate
            }
            if read(candidate) == data { return candidate }
            suffix += 1
            candidate = "\(stem)-\(suffix).\(ext)"
        }
    }

    mutating func rollback() {
        for url in created { try? FileManager.default.removeItem(at: url) }
        if createdDirectory {
            // rmdir only removes an empty directory, even if another save raced us.
            _ = rmdir(directory.path)
        }
    }
}
