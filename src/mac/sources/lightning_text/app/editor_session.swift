import AppKit
import CryptoKit

/// Clean documents are reopened from their files. Dirty documents carry their
/// own contents and the digest of the version on which the edits were based.
struct EditorSession: Codable {
    // Restore only unsaved buffers. Never reconnect or transmit on launch.
    struct RemoteOrigin: Codable {
        let host: String
        let port: String
        let url: URL
        let digest: Data

        init(_ file: RemoteFile) {
            host = file.profile.host
            port = file.profile.port
            url = file.url
            digest = file.digest
        }
        var file: RemoteFile? {
            guard let profile = try? SSHProfile(host, port: port), url.scheme == "sftp",
                  url.host == "remote", !url.hasDirectoryPath,
                  URLComponents(url: url, resolvingAgainstBaseURL: false)?.user == profile.label,
                  url.path.hasPrefix("/"), !url.path.contains("\0"), digest.count == 32 else { return nil }
            return RemoteFile(profile: profile, url: url, digest: digest)
        }
    }

    struct Entry: Codable {
        let path: String?
        let hex: Bool
        let syntax: String
        let explicitEncoding: UInt?
        let draft: Document.Draft?
        let selections: [Selection]
        let primary: Int
        let scrollY: CGFloat
        // Sessions written before per-tab previews omit this field.
        var previewMode: EditorTab.PreviewMode?
        var origin: RemoteOrigin?
        var explicitSyntax: Bool?
        // nil for ordinary tabs, empty for AI Hub's new-chat page. Chat contents stay in AI Hub.
        var aiChatID: String?

        static func capture(_ tab: EditorTab, draft: Document.Draft? = nil) -> Entry {
            let doc = tab.document
            let selections: [Selection]
            if let binary = doc.binary {
                selections = [binary.selection]
            } else if let rich = tab.richEditor {
                let range = rich.selectedRange()
                selections = [Selection(range.location, NSMaxRange(range))]
            } else {
                selections = doc.selections.items
            }
            return Entry(path: doc.url?.path, hex: doc.binary != nil, syntax: doc.syntax.name,
                         explicitEncoding: doc.explicitEncoding?.rawValue, draft: draft, selections: selections,
                         primary: doc.selections.primaryIndex,
                         scrollY: tab.pendingScrollY ?? tab.scrollView?.contentView.bounds.minY ?? tab.loadedEditor?.scrollY ?? tab.scrollY,
                         previewMode: tab.previewMode, origin: draft == nil ? nil : doc.remote.map(RemoteOrigin.init),
                         explicitSyntax: doc.hasExplicitSyntax ? true : nil,
                         aiChatID: tab.webEditor?.chatForRecovery)
        }

        func makeTab(host: MainWindowController, loaded: Document? = nil) throws -> EditorTab? {
            guard let document = try restore(loaded: loaded) else { return nil }
            let tab = EditorTab(document: document, host: host)
            if let aiChatID, document.webDocument?.plugin.isAI == true {
                tab.webEditor?.restoreChat(aiChatID)
            }
            tab.restorePreviewMode(previewMode)
            tab.scrollY = max(0, scrollY)
            if tab.scrollView != nil { tab.pendingScrollY = tab.scrollY }
            if let rich = tab.richEditor, let range = selections.first {
                let length = rich.string.utf16.count
                let start = min(length, max(0, range.start))
                let end = min(length, max(start, range.end))
                rich.setSelectedRange(NSRange(location: start, length: end - start))
            }
            return tab
        }

        func restore(loaded: Document? = nil) throws -> Document? {
            if aiChatID != nil, path == nil, draft == nil {
                guard let plugin = PluginLibrary.shared.enabled(PluginLibrary.aiID),
                      plugin.isAI, plugin.canOpen else { return nil }
                return Document(webDocument: WebDocumentBuffer(content: "", plugin: plugin, isNew: true))
            }
            let url = path.map { URL(fileURLWithPath: $0) }
            let preferred = explicitEncoding.map(String.Encoding.init(rawValue:))
            let doc: Document
            if let draft {
                doc = try Document(draft: draft, url: url, preferred: preferred)
                if url == nil { doc.remote = origin?.file }
            } else if let loaded { doc = loaded }
            else if let url {
                guard let loaded = try? Document.load(url: url, asHex: hex, encoding: preferred) else { return nil }
                doc = loaded
            } else {
                return nil
            }
            if explicitSyntax == true {
                doc.selectSyntax(named: syntax)
            } else if draft != nil {
                doc.syntax = SyntaxRegistry.syntax(named: syntax)
            }
            if let binary = doc.binary {
                binary.select(selections.first ?? .caret(0))
            } else if doc.richText == nil, !selections.isEmpty {
                let valid = selections.map { selection in
                    Selection(min(doc.length, max(0, selection.anchor)), min(doc.length, max(0, selection.head)))
                }
                doc.selections.setMany(valid, primary: min(valid.count - 1, max(0, primary)))
            }
            return doc
        }
    }

    var entries: [Entry] = []
    var active = 0
    let projectRoot: String?
    var folderClosed: Bool? // Absent in older sessions, which infer a root from the first file.
    var history: FileHistory?
    var workspace: String?
    // AppKit includes the display bounds so it can adapt to screen changes.
    var windowFrame: String?

    init(tabs: [EditorTab], activeIndex: Int, root: URL?) throws {
        projectRoot = root?.path
        for (index, tab) in tabs.enumerated() {
            let doc = tab.document
            guard doc.url != nil || doc.isDirty || doc.webDocument?.plugin.isAI == true else { continue }
            if index == activeIndex { active = entries.count }
            entries.append(try Entry.capture(tab, draft: doc.draft()))
        }
    }

    private struct Legacy: Decodable {
        let files: [String]
        let active: Int?
        let hexFiles: [String]?
    }

    static func read(from url: URL) throws -> EditorSession {
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        if let old = try? decoder.decode(Legacy.self, from: data) {
            var session = try EditorSession(tabs: [], activeIndex: 0, root: nil)
            session.active = old.active ?? 0
            session.entries = old.files.map { path in
                Entry(path: path, hex: old.hexFiles?.contains(path) == true, syntax: "", explicitEncoding: nil,
                      draft: nil, selections: [], primary: 0, scrollY: 0)
            }
            return session
        }
        return try decoder.decode(EditorSession.self, from: data)
    }
}

/// Bound the time to the next checkpoint even during continuous typing.
/// Capture editor state on the main thread and serialize it on one writer.
final class RecoveryStore {
    let url: URL
    private let writer = DispatchQueue(label: "LightningText.recovery", qos: .utility)
    private var timer: Timer?
    private var writing = false
    // Accessed on writer only. Do not retain a second copy of large drafts.
    private var lastWrite: (stamp: DiskStamp, digest: Data)?

    init(url: URL) { self.url = url }

    deinit { timer?.invalidate() }

    private func persist(_ session: EditorSession) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(session)
        let digest = Data(SHA256.hash(data: data))
        let stamp = DiskStamp(url)
        if let lastWrite, stamp == lastWrite.stamp, digest == lastWrite.digest { return }

        let manager = FileManager.default
        // An existing recovery file can already match on the first launch
        // after a restart. Also repair a missing or externally replaced file.
        if lastWrite?.stamp != stamp,
           (try? manager.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue == 0o600,
           DiskSnapshot(url: url, stamp: stamp, retainContents: false).digest == digest {
            lastWrite = (stamp, digest)
            return
        }
        try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: 0o700])
        // A crash immediately after publication must still leave a private checkpoint.
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".recovery-\(UUID().uuidString)")
        let fd = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        do {
            let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            try file.write(contentsOf: data)
            guard fsync(fd) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            try file.close()
            guard rename(temporary.path, url.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        } catch {
            try? manager.removeItem(at: temporary)
            throw error
        }
        lastWrite = (DiskStamp(url), digest)
    }

    func schedule(snapshot: @escaping () throws -> EditorSession?, onError: @escaping (Error) -> Void) {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 2, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.timer = nil
            if self.writing {
                self.schedule(snapshot: snapshot, onError: onError)
                return
            }
            do {
                guard let session = try snapshot() else { return }
                self.writing = true
                self.writer.async {
                    let result = Result { try self.persist(session) }
                    DispatchQueue.main.async {
                        self.writing = false
                        if case .failure(let error) = result { onError(error) }
                    }
                }
            } catch {
                onError(error)
            }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func discard() throws {
        timer?.invalidate()
        timer = nil
        try writer.sync {
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        }
    }

    func flush(_ session: EditorSession) throws {
        timer?.invalidate()
        timer = nil
        try writer.sync { try persist(session) }
    }
}
