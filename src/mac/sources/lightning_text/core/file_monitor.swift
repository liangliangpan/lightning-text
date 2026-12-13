import Foundation
import Darwin

/// Vnode notifications for writes, plus shared parent directory watches for
/// atomic replacements, broken links and recreation. All state lives on queue.
final class FileMonitor {
    typealias Handler = (URL, DiskSnapshot) -> Void
    private let queue = DispatchQueue(label: "LightningText.FileMonitor", qos: .utility)
    private let deliver: Handler
    private var entries: [URL: Entry] = [:]
    private var visible: Set<URL> = []
    private var directories: [URL: Directory] = [:]

    private final class Entry {
        var stamp: DiskStamp?
        var file: DispatchSourceFileSystemObject?
        var parents: Set<URL> = []
        var work: DispatchWorkItem?
        var forceRead = false
        init(_ stamp: DiskStamp?) { self.stamp = stamp }
        deinit { file?.cancel(); work?.cancel() }
    }
    private final class Directory {
        var files: Set<URL> = []
        var source: DispatchSourceFileSystemObject?
        deinit { source?.cancel() }
    }

    init(deliver: @escaping Handler) { self.deliver = deliver }

    func synchronize(_ files: [(URL, DiskStamp?)]) {
        queue.async { [weak self] in
            guard let self else { return }
            let keep = Set(files.map(\.0))
            for url in entries.keys where !keep.contains(url) {
                if let entry = entries.removeValue(forKey: url) { setParents([], for: url, entry: entry) }
            }
            for (url, stamp) in files where entries[url] == nil {
                let entry = Entry(stamp)
                entries[url] = entry
                bind(url, entry)
                // Cover a write in the gap between Document.load and registration.
                if DiskStamp(url) != stamp { schedule(url) }
            }
        }
    }

    /// Focus/wake reconciliation also covers a missed event or an unavailable
    /// watch. There is no running timer when files are idle.
    func reconcile(_ url: URL? = nil, force: Bool = false) {
        queue.async { [weak self] in
            guard let self else { return }
            if let url {
                if let entry = entries[url], force || entry.stamp != DiskStamp(url) { schedule(url, force: force) }
            } else {
                for (url, entry) in entries where entry.stamp != DiskStamp(url) || entry.file == nil {
                    schedule(url)
                }
            }
        }
    }

    func setVisible(_ files: [(URL, Bool)]) {
        queue.async { [weak self] in
            guard let self else { return }
            visible = Set(files.map(\.0))
            for (url, pending) in files {
                if let entry = entries[url], pending || entry.stamp != DiskStamp(url) {
                    schedule(url, force: pending)
                }
            }
        }
    }

    private func watch(_ url: URL, directory: Bool, action: @escaping () -> Void) -> DispatchSourceFileSystemObject? {
        let fd = open(url.path, O_EVTONLY | O_CLOEXEC | (directory ? O_DIRECTORY : 0))
        guard fd >= 0 else { return nil }
        let mask: DispatchSource.FileSystemEvent = directory ? [.write, .delete, .rename, .revoke] :
            [.write, .extend, .attrib, .link, .delete, .rename, .revoke]
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: mask, queue: queue)
        source.setEventHandler(handler: action)
        source.setCancelHandler { close(fd) }
        source.activate()
        return source
    }

    private func bind(_ url: URL, _ entry: Entry) {
        let target = url.resolvingSymlinksInPath()
        var parents = Set<URL>()
        for path in [url, target] {
            var parent = path.deletingLastPathComponent()
            while parent.path != "/" && !FileManager.default.fileExists(atPath: parent.path) {
                parent.deleteLastPathComponent()
            }
            parents.insert(parent)
        }
        setParents(parents, for: url, entry: entry)
        entry.file?.cancel()
        entry.file = watch(target, directory: false) { [weak self, weak entry] in
            guard let self, let entry, entries[url] === entry else { return }
            schedule(url, force: true)
        }
    }

    private func setParents(_ wanted: Set<URL>, for url: URL, entry: Entry) {
        for parent in entry.parents.subtracting(wanted) {
            guard let dir = directories[parent] else { continue }
            dir.files.remove(url)
            if dir.files.isEmpty { directories.removeValue(forKey: parent) }
        }
        for parent in wanted {
            let dir = directories[parent] ?? Directory()
            directories[parent] = dir
            dir.files.insert(url)
            if dir.source == nil {
                dir.source = watch(parent, directory: true) { [weak self, weak dir] in
                    guard let self, let dir else { return }
                    guard let source = dir.source else { return }
                    if !source.data.intersection([.rename, .delete, .revoke]).isEmpty {
                        dir.source?.cancel()
                        dir.source = nil
                    }
                    for file in dir.files {
                        if let item = entries[file], dir.source == nil || item.file == nil || DiskStamp(file) != item.stamp {
                            schedule(file)
                        }
                    }
                }
            }
        }
        entry.parents = wanted
    }

    private func schedule(_ url: URL, force: Bool = false) {
        guard let entry = entries[url] else { return }
        entry.forceRead = entry.forceRead || force
        guard entry.work == nil else { return }
        let work = DispatchWorkItem { [weak self, weak entry] in
            guard let self, let entry, entries[url] === entry else { return }
            entry.work = nil
            let forceRead = entry.forceRead
            entry.forceRead = false
            let stamp = DiskStamp(url)
            let changed = entry.stamp != stamp
            if entry.file == nil || !stamp.sameFile(as: entry.stamp) ||
                entry.parents.contains(where: { self.directories[$0]?.source == nil }) {
                bind(url, entry)
            }
            guard changed || forceRead else { return }
            let snapshot = DiskSnapshot(url: url, stamp: stamp, retainContents: visible.contains(url))
            guard DiskStamp(url) == stamp else { schedule(url, force: true); return }
            entry.stamp = stamp
            DispatchQueue.main.async { [weak self] in self?.deliver(url, snapshot) }
        }
        entry.work = work
        queue.asyncAfter(deadline: .now() + .milliseconds(100), execute: work)
    }
}
