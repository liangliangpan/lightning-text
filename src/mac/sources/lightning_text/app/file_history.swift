import Foundation

/// History is part of the private recovery session. Never retain discarded edits.
struct FileHistory: Codable {
    struct Recent: Codable {
        let path: String
        let hex: Bool
        let encoding: UInt?

        init?(_ document: Document) {
            guard let path = document.url?.path else { return nil }
            self.path = path
            hex = document.binary != nil
            encoding = document.explicitEncoding?.rawValue
        }
    }

    struct Closed: Codable {
        let entry: EditorSession.Entry
        let index: Int
    }

    private static let limit = 20
    private(set) var recent: [Recent] = []
    private(set) var closed: [Closed] = []

    mutating func opened(_ document: Document) {
        guard let file = Recent(document) else { return }
        closed.removeAll { $0.entry.path == file.path }
        recent.removeAll { $0.path == file.path }
        recent.insert(file, at: 0)
        if recent.count > Self.limit { recent.removeLast() }
    }

    mutating func updateMode(_ document: Document) {
        guard let file = Recent(document), let index = recent.firstIndex(where: { $0.path == file.path }) else { return }
        recent[index] = file
    }

    mutating func recordClose(_ tab: EditorTab, at index: Int) {
        guard let path = tab.document.url?.path else { return }
        closed.removeAll { $0.entry.path == path }
        closed.append(Closed(entry: .capture(tab), index: index))
        if closed.count > Self.limit { closed.removeFirst() }
    }

    mutating func removeReferences(under url: URL) {
        recent.removeAll { SidebarFiles.includes(url, URL(fileURLWithPath: $0.path)) }
        closed.removeAll { entry in
            guard let path = entry.entry.path else { return false }
            return SidebarFiles.includes(url, URL(fileURLWithPath: path))
        }
    }

    mutating func popClosed() -> Closed? { closed.popLast() }
}
