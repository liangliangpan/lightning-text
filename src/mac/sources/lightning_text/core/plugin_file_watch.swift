import Foundation
import CoreServices

/// One native stream per requested scope. A file watches its parent so atomic
/// replacement keeps working. FSEvents are hints, never read capabilities.
final class PluginFileWatch {
    private final class Target { weak var watch: PluginFileWatch? }
    private let root: PluginFileRoot
    private let path: String
    private let recursive: Bool
    private let directory: Bool
    private let queue: DispatchQueue
    private let publish: ([[String: String]]) -> Void
    private var stream: FSEventStreamRef?
    private let absolute: String
    private let target = Target()

    init(root: PluginFileRoot, query: PluginFileQuery, queue: DispatchQueue,
         publish: @escaping ([[String: String]]) -> Void) throws {
        self.root = root
        path = query.path
        recursive = try query.flag("recursive", default: true)
        self.queue = queue
        self.publish = publish
        let fd = try root.descriptor(path, flags: O_EVTONLY)
        defer { close(fd) }
        directory = try PluginFileRoot.info(fd).st_mode & S_IFMT == S_IFDIR
        guard let absolute = PluginFileRoot.location(fd) else { throw PluginFileError.watch }
        self.absolute = absolute
        target.watch = self
    }

    func start() throws {
        guard stream == nil else { return }
        guard root.valid else { throw PluginFileError.denied }
        let scope = directory ? absolute : (absolute as NSString).deletingLastPathComponent
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(target).toOpaque(),
            retain: { p in _ = Unmanaged<Target>.fromOpaque(p!).retain(); return p },
            release: { p in Unmanaged<Target>.fromOpaque(p!).release() }, copyDescription: nil)
        let flags = kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot
        guard let source = FSEventStreamCreate(nil, { stream, info, count, paths, flags, _ in
            guard let info, let watch = Unmanaged<Target>.fromOpaque(info).takeUnretainedValue().watch,
                  stream == watch.stream else { return }
            watch.receive(count, paths.assumingMemoryBound(to: UnsafePointer<CChar>.self), flags)
        }, &context, [scope] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.18, FSEventStreamCreateFlags(flags)) else { throw PluginFileError.watch }
        FSEventStreamSetDispatchQueue(source, queue)
        guard FSEventStreamStart(source) else {
            FSEventStreamInvalidate(source)
            FSEventStreamRelease(source)
            throw PluginFileError.watch
        }
        stream = source
    }

    func stop() {
        guard let source = stream else { return }
        stream = nil
        FSEventStreamStop(source)
        FSEventStreamInvalidate(source)
        FSEventStreamRelease(source)
    }

    deinit { stop() }

    func rescan() { publish([["type": "rescan", "path": path]]) }

    private func receive(_ count: Int, _ paths: UnsafePointer<UnsafePointer<CChar>>,
                         _ flags: UnsafePointer<FSEventStreamEventFlags>) {
        guard root.valid else { stop(); rescan(); return }
        let dropped = kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped |
            kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagRootChanged
        var changes: [String: Int] = [:]
        let prefix = absolute == "/" ? "/" : absolute + "/"
        for index in 0..<count {
            let flag = Int(flags[index])
            if flag & dropped != 0 { rescan(); return }
            guard let full = String(validatingUTF8: paths[index]) else { continue }
            let relative: String
            if full == absolute {
                relative = path
            } else {
                guard directory, full.hasPrefix(prefix) else { continue }
                let tail = String(full.dropFirst(prefix.count))
                guard !tail.isEmpty, recursive || !tail.contains("/") else { continue }
                relative = path == "." ? tail : path + "/" + tail
            }
            guard PluginFileQuery.valid(relative) else { continue }
            changes[relative, default: 0] |= flag
            if changes.count > 256 { rescan(); return }
        }

        var batch: [[String: String]] = []
        for (relative, flag) in changes {
            let type: String
            do {
                // Revalidate paths in the same scope as stat/read. Never
                // forward a sibling event or a path through a symlink.
                _ = try root.metadata(relative)
                type = flag & kFSEventStreamEventFlagItemCreated != 0 &&
                    flag & kFSEventStreamEventFlagItemRenamed == 0 ? "created" : "modified"
            } catch PluginFileError.missing {
                type = "removed"
            } catch { continue }
            batch.append(["type": type, "path": relative])
        }
        if !batch.isEmpty { publish(batch) }
    }
}
