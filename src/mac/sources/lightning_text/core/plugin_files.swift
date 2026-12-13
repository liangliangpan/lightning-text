import Foundation

/// Created on the first authorized LT.fs call. All file I/O, enumeration and
/// watcher state are serialized off the main thread, per WebView generation.
final class PluginFiles {
    private let queue = DispatchQueue(label: "LightningText.PluginFiles", qos: .utility)
    private let project: URL?
    private var roots: [String: PluginFileRoot] = [:]
    private var cursors: [String: PluginFileCursor] = [:]
    private var expiry: DispatchSourceTimer?
    private var watches: [String: PluginFileWatch] = [:]
    private var active: Bool
    private let send: (String, [[String: String]]) -> Void
    private typealias Failure = PluginFileError

    init(project: URL?, active: Bool, send: @escaping (String, [[String: String]]) -> Void) {
        self.project = project
        self.active = active
        self.send = send
    }

    func setActive(_ value: Bool) {
        queue.async { [weak self] in
            guard let self, active != value else { return }
            active = value
            for watch in watches.values {
                if value {
                    try? watch.start()
                    watch.rescan()
                } else { watch.stop() }
            }
        }
    }

    func invalidate() {
        queue.async {
            self.watches.removeAll()
            self.expiry?.cancel()
            self.expiry = nil
            self.cursors.removeAll()
            self.roots.removeAll()
        }
    }

    func perform(_ args: [String: Any], selected: URL?, cancellation: Progress,
                 reply: @escaping (Any?, String?) -> Void) {
        queue.async { [weak self] in
            guard let self, !cancellation.isCancelled else { return }
            do {
                let value = try execute(args, selected: selected, cancelled: { cancellation.isCancelled })
                if args["method"] as? String == "watch", let id = value as? String, let watch = watches[id] {
                    // An abort can race the reply after native registration.
                    cancellation.cancellationHandler = { [weak self, weak watch] in
                        self?.queue.async { [weak self, weak watch] in
                            if self?.watches[id] === watch { self?.watches[id] = nil }
                        }
                    }
                }
                guard !cancellation.isCancelled else { return }
                // WebKit accepts plain objects and strings. Avoid JSON-escaping
                // and parsing a second copy of the entire file on each read.
                reply(value, nil)
            } catch let error as Failure { reply(nil, error.rawValue) }
            catch { reply(nil, Failure.unavailable.rawValue) }
        }
    }

    // Scanning many pages must not enqueue a delayed task per page.
    private func scheduleExpiry() {
        guard let next = cursors.values.map(\.expires).min() else {
            expiry?.cancel()
            expiry = nil
            return
        }
        if expiry == nil {
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.setEventHandler { [weak self] in
                guard let self else { return }
                let now = DispatchTime.now()
                cursors = cursors.filter { $0.value.expires > now }
                scheduleExpiry()
            }
            timer.activate()
            expiry = timer
        }
        expiry?.schedule(deadline: next)
    }

    private func directory(_ id: String) throws -> PluginFileRoot {
        if let root = roots[id] { return root }
        guard id.isEmpty else { throw Failure.denied }
        guard let project else { throw Failure.noProject }
        let root = try PluginFileRoot(project)
        roots[id] = root
        return root
    }

    private func execute(_ args: [String: Any], selected: URL?, cancelled: () -> Bool) throws -> Any {
        guard let method = args["method"] as? String else { throw Failure.invalid }
        if method == "pickDirectory" {
            guard let selected else { throw Failure.cancelled }
            let root = try PluginFileRoot(selected)
            if let known = roots.first(where: { !$0.key.isEmpty && $0.value.path == root.path && $0.value.valid }) {
                return ["id": known.key, "name": root.name]
            }
            guard roots.keys.filter({ !$0.isEmpty }).count < 8 else { throw Failure.busy }
            let key = UUID().uuidString
            roots[key] = root
            return ["id": key, "name": root.name]
        }
        if method == "unwatch" {
            guard let id = args["watchID"] as? String else { throw Failure.invalid }
            return watches.removeValue(forKey: id) != nil
        }
        let query = try PluginFileQuery(args)
        let root = try directory(query.root)
        switch method {
        case "stat": return try root.metadata(query.path)
        case "readText", "readBytes":
            return try root.read(query, bytes: method == "readBytes", cancelled: cancelled)
        case "list":
            let limit = try query.number("limit", default: 500, range: 1...1000)
            defer { scheduleExpiry() }
            let cursor: PluginFileCursor
            if let supplied = args["cursor"] {
                guard let id = supplied as? String, let existing = cursors[id],
                      existing.expires > .now(), existing.path == query.path, existing.rootID == query.root else { throw Failure.cursor }
                cursors[id] = nil
                cursor = existing
            } else {
                guard cursors.count < 4 else { throw Failure.busy }
                cursor = try PluginFileCursor(root: root, query: query)
            }
            let items = try cursor.page(limit: limit, cancelled: cancelled)
            var result: [String: Any] = ["items": items]
            if cursor.more && !cancelled() {
                let key = UUID().uuidString
                cursor.expires = .now() + 30
                cursors[key] = cursor
                result["nextCursor"] = key
            }
            return result
        case "watch":
            guard let id = args["watchID"] as? String, (1...64).contains(id.utf8.count),
                  watches[id] == nil else { throw Failure.invalid }
            guard watches.count < 8 else { throw Failure.busy }
            let watch = try PluginFileWatch(root: root, query: query, queue: queue) { [weak self] changes in
                self?.send(id, changes)
            }
            if active { try watch.start() }
            if cancelled() { throw Failure.cancelled }
            watches[id] = watch
            return id
        default: throw Failure.invalid
        }
    }
}
