import Foundation

/// Each item is an independent, atomic recovery document. Listing names and
/// dates does not deserialize any session or load a plug-in.
struct SessionLibrary {
    let folder: URL
    struct Item {
        let name: String
        let modified: Date
    }
    func file(_ name: String) throws -> URL {
        guard name == name.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty, !name.hasPrefix("."), name.utf8.count <= 230,
              name.rangeOfCharacter(from: CharacterSet(charactersIn: "/:").union(.controlCharacters)) == nil else {
            throw ToolError(T("Choose a short name without / or :","请输入不含斜杠、冒号的简短名称"))
        }
        return folder.appendingPathComponent(name + ".json")
    }
    func items() throws -> [Item] {
        guard FileManager.default.fileExists(atPath: folder.path) else { return [] }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .contentModificationDateKey, .isSymbolicLinkKey]
        return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)
            .compactMap { url -> Item? in
                guard url.pathExtension == "json", let attributes = try? url.resourceValues(forKeys: keys),
                      attributes.isRegularFile == true, attributes.isSymbolicLink != true else { return nil }
                return Item(name: url.deletingPathExtension().lastPathComponent, modified: attributes.contentModificationDate ?? .distantPast)
            }.sorted { $0.modified > $1.modified }
    }
    func save(_ session: EditorSession, as name: String, replace: Bool = false) throws {
        let url = try file(name)
        if !replace && FileManager.default.fileExists(atPath: url.path) { throw CocoaError(.fileWriteFileExists) }
        try RecoveryStore(url: url).flush(session)
    }
    func rename(_ name: String, to new: String) throws {
        try FileManager.default.moveItem(at: file(name), to: file(new))
    }
    func remove(_ name: String) throws { try FileManager.default.removeItem(at: file(name)) }
    func uniqueName(_ title: String) -> String {
        let clean = title.components(separatedBy: CharacterSet(charactersIn: "/:").union(.controlCharacters)).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        let base = clean.isEmpty || clean.utf8.count > 180 ? "Draft" : clean
        var name = base
        var n = 1
        while let url = try? file(name), FileManager.default.fileExists(atPath: url.path) {
            n += 1
            name = "\(base) (\(n))"
        }
        return name
    }
}
