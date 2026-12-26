import AppKit
import CryptoKit

struct TextPluginCommand: Codable, Equatable {
    static let scriptLimit = 256 * 1024
    static let unitLimit = 2 * 1024 * 1024
    let id, title: String
    let titleZh, scope, shortcut: String?
    let contextMenu: Bool?
    var label: String { Localizer.chinese ? titleZh ?? title : title }
    var whole: Bool { scope == "document" }
    var valid: Bool {
        PluginManifest.identifier(id) && (scope == nil || scope == "selection" || whole) &&
        (shortcut == nil || binding != nil) && [title, titleZh].compactMap { $0 }.allSatisfy {
            (1...80).contains($0.count) && !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                $0.rangeOfCharacter(from: .controlCharacters) == nil
        }
    }

    var binding: (String, NSEvent.ModifierFlags)? {
        guard let shortcut else { return nil }
        var pieces = shortcut.components(separatedBy: "+")
        guard let key = pieces.popLast(), key.range(of: #"^[a-z]\z"#, options: .regularExpression) != nil,
              pieces.contains("cmd"), pieces.count >= 2, Set(pieces).count == pieces.count else { return nil }
        var flags: NSEvent.ModifierFlags = []
        for piece in pieces {
            switch piece {
            case "cmd": flags.insert(.command)
            case "ctrl": flags.insert(.control)
            case "alt": flags.insert(.option)
            case "shift": flags.insert(.shift)
            default: return nil
            }
        }
        return (flags.contains(.shift) ? key.uppercased() : key, flags)
    }
}

struct TextCommandRun {
    struct Edit: Decodable {
        let start, end: Int
        let text: String
    }
    let command: TextPluginCommand
    let plugin: InstalledPlugin
    let folder: URL
    let language: String
    let selections: SelectionSet

    enum Failure: Error { case limit, invalid, script, timeout }
    struct Output: Decodable {
        let edits: [Edit]
        let webLink: String?
    }
    typealias Response = Result<(edits: [Document.EditRequest], webLink: URL?), Error>

    // Store only the requested text in the outgoing message. The buffer is
    // a COW snapshot, released before waiting for JavaScript to finish.
    func start(_ document: Document, reply: @escaping (Response) -> Void) {
        let buffer = document.buffer
        // Share the editor's existing index only while encoding the snapshot.
        // Never scan the document to locate a small selection in a large file.
        let lines = plugin.manifest.apiVersion == 4 ? document.lineIndex : nil
        let ending = document.lineEnding, untitled = document.url == nil
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let input = try request(buffer, lines: lines, ending: ending, untitled: untitled)
                let size = buffer.count
                let job = Process()
                job.executableURL = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/PluginText")
                job.environment = [:]
                let worker = PluginProcess()
                DispatchQueue.global().asyncAfter(deadline: .now() + 4) { [weak worker] in worker?.cancel() }
                worker.start(job, input: input) { output in
                    guard let code = output["exitCode"] as? Int, code == 0,
                          let result = output["stdout"] as? String else {
                        reply(.failure(output["exitCode"] as? Int == Int(SIGALRM) ? Failure.timeout : Failure.script))
                        return
                    }
                    reply(Result { try changes(Data(result.utf8), size: size) })
                }
            } catch { reply(.failure(error)) }
        }
    }

    private func request(_ buffer: GapBuffer, lines: LineIndex?, ending: String, untitled: Bool) throws -> String {
        let size = buffer.count
        guard selections.count <= 1024,
              (command.whole ? size : selections.items.reduce(0) { $0 + $1.length }) <= TextPluginCommand.unitLimit
        else { throw Failure.limit }
        let entry = plugin.manifest.entry
        let url = folder.appendingPathComponent(entry)
        guard url.resolvingSymlinksInPath().path.hasPrefix(folder.resolvingSymlinksInPath().path + "/"),
              try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true,
              let file = try? FileHandle(forReadingFrom: url) else { throw Failure.invalid }
        defer { try? file.close() }
        guard let data = try file.read(upToCount: TextPluginCommand.scriptLimit + 1),
              data.count <= TextPluginCommand.scriptLimit,
              plugin.isBuiltIn || Data(SHA256.hash(data: data)) == plugin.hashes?[entry],
              let source = String(data: data, encoding: .utf8) else { throw Failure.invalid }
        let ranges: [[String: Any]] = try selections.items.map { s in
            guard s.start >= 0, s.end <= size, Self.boundary(s.start, buffer), Self.boundary(s.end, buffer)
            else { throw Failure.invalid }
            var item: [String: Any] = ["start":s.start, "end":s.end, "anchor":s.anchor, "head":s.head]
            if let lines {
                func position(_ offset: Int) -> [String: Int] {
                    let line = lines.lineIndex(for: offset)
                    return ["line": line + 1, "column": offset - lines.start(ofLine: line) + 1]
                }
                item["startPosition"] = position(s.start)
                item["endPosition"] = position(s.end)
            }
            if !command.whole { item["text"] = buffer.substring(s.start..<s.end) }
            return item
        }
        var view: [String: Any] = ["selections":ranges, "primaryIndex":selections.primaryIndex,
                                   "size":size, "syntax":language, "text":NSNull(),
                                   "settings":plugin.effectiveValues.mapValues(\.object)]
        if command.whole { view["text"] = buffer.substring(0..<size) }
        if let lines {
            view["scope"] = command.whole ? "document" : "selection"
            view["lineCount"] = lines.lineCount
            view["lineEnding"] = ending
            view["isUntitled"] = untitled
        }
        let payload = try JSONSerialization.data(withJSONObject: ["source":source, "view":view, "id":command.id])
        guard payload.count <= PluginLimits.request else { throw Failure.limit }
        return String(decoding: payload, as: UTF8.self)
    }

    static func boundary(_ offset: Int, _ buffer: GapBuffer) -> Bool {
        offset == 0 || offset == buffer.count || !(0xDC00...0xDFFF).contains(buffer.unit(at: offset))
    }

    // Recheck every range and the granted scope outside the JS process.
    func changes(_ data: Data, size: Int) throws -> (edits: [Document.EditRequest], webLink: URL?) {
        let output = try JSONDecoder().decode(Output.self, from: data)
        let link = try output.webLink.map { raw in
            guard let url = PluginWebLink.parse(raw) else { throw Failure.invalid }
            return url
        }
        let edits = output.edits
        guard edits.count <= 1024 else { throw Failure.limit }
        var previous = -1, end = 0, units = 0
        let requests = try edits.sorted { $0.start < $1.start }.map { edit in
            guard edit.start >= end, edit.start > previous, edit.start <= edit.end, edit.end <= size,
                  command.whole || selections.items.contains(where: { $0.start <= edit.start && edit.end <= $0.end })
            else { throw Failure.invalid }
            previous = edit.start
            end = edit.end
            units += edit.text.utf16.count
            guard units <= TextPluginCommand.unitLimit else { throw Failure.limit }
            return Document.EditRequest(range: edit.start..<end, units: Array(Document.normalizeNewlines(edit.text).utf16))
        }
        return (requests, link)
    }
}
