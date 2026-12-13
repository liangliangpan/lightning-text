import AppKit
import CryptoKit

struct DiffSnapshot {
    let title: String
    let detail: String
    let text: String
    let mode: String

    func canonicalJSON() throws -> DiffSnapshot {
        do {
            let tree = try JSONNode.parse(text)
            return DiffSnapshot(title: title, detail: detail, text: tree.canonical(), mode: "JSON")
        } catch { throw ToolError(title + " · " + error.localizedDescription) }
    }

    static func capture(_ document: Document, tabNumber: Int, asHex: Bool) throws -> DiffSnapshot {
        let text: String
        let mode: String
        if (asHex || document.binary != nil), document.richText == nil {
            let bytes: Data
            if let binary = document.binary { bytes = binary.data }
            else { bytes = try document.encodedText() }
            text = stride(from: 0, to: bytes.count, by: 16).map { start in
                let part = bytes[start..<min(bytes.count, start + 16)]
                let hex = part.map { String(format: "%02X", $0) }.joined(separator: " ")
                let ascii = String(part.map { (32...126).contains($0) ? Character(UnicodeScalar($0)) : "." })
                return String(format: "%08llX  ", Int64(start)) + hex.padding(toLength: 47, withPad: " ", startingAt: 0) + "  " + ascii
            }.joined(separator: "\n")
            mode = "Hex bytes"
        } else if let diagram = document.webDocument {
            text = diagram.content
            mode = diagram.plugin.title
        } else if document.richText != nil {
            text = try markdownText(document)
            mode = "Markdown and image fingerprints"
        } else {
            text = document.string(in: 0..<document.length)
            mode = "Text"
        }
        return DiffSnapshot(title: document.displayName + (document.isDirty ? " •" : ""),
            detail: document.url?.path ?? "Untitled tab \(tabNumber)", text: text,
            mode: mode + " · " + document.encodingName + " · " + document.lineEndingName)
    }

    /// No saving or asset creation is needed to compare embedded images.
    private static func markdownText(_ document: Document) throws -> String {
        guard let rich = document.richText else { return document.string(in: 0..<document.length) }
        let text = NSMutableString(string: rich.storage.string)
        for image in try rich.imageDrafts().reversed() {
            let digest = SHA256.hash(data: image.data).map { String(format: "%02x", $0) }.joined()
            let reference = (image.prefix ?? "![image](assets/") + image.filename + ")"
            text.replaceCharacters(in: NSRange(location: image.offset, length: 1), with: reference + " [SHA256 " + digest + "]")
        }
        return text as String
    }
}
