import Foundation
import CryptoKit

/// Include inode and ctime so an atomic replacement or an in-place write
/// preserving size and mtime can still be recognized after a missed event.
struct DiskStamp: Equatable {
    private let device: dev_t
    private let inode: ino_t
    private let seconds: Int
    private let nanos: Int
    private let modified: Int
    private let modifiedNanos: Int
    private let size: off_t
    fileprivate let status: Int32

    init(_ url: URL) {
        var info = stat()
        if stat(url.path, &info) != 0 { status = errno }
        else { status = info.st_mode & S_IFMT == S_IFREG ? 0 : EINVAL }
        device = info.st_dev
        inode = info.st_ino
        size = info.st_size
        seconds = info.st_ctimespec.tv_sec
        nanos = info.st_ctimespec.tv_nsec
        modified = info.st_mtimespec.tv_sec
        modifiedNanos = info.st_mtimespec.tv_nsec
    }

    var isRegularFile: Bool { status == 0 }

    func sameFile(as other: DiskStamp?) -> Bool {
        status == 0 && other?.status == 0 && other?.device == device && other?.inode == inode
    }
}

/// A single read supplies both the hash and, when necessary, the new buffer.
struct DiskSnapshot {
    let stamp: DiskStamp
    let target: URL
    let bytes: Data?
    let digest: Data?
    let failure: DiskVersion.Change?

    init(url: URL, stamp: DiskStamp, retainContents: Bool = true) {
        self.stamp = stamp
        target = url.resolvingSymlinksInPath()
        guard stamp.status == 0 else {
            bytes = nil
            digest = nil
            failure = stamp.status == ENOENT || stamp.status == ENOTDIR ? .missing : .unreadable
            return
        }
        do {
            if retainContents {
                let data = try Data(contentsOf: target)
                bytes = data
                digest = Data(SHA256.hash(data: data))
            } else {
                // Hidden tabs and save checks only need the hash. Bound peak
                // memory even when a checkout changes many large files at once.
                let file = try FileHandle(forReadingFrom: target)
                defer { try? file.close() }
                var hash = SHA256()
                while let chunk = try file.read(upToCount: 512 * 1024), !chunk.isEmpty {
                    hash.update(data: chunk)
                }
                bytes = nil
                digest = Data(hash.finalize())
            }
            failure = nil
        } catch {
            bytes = nil
            digest = nil
            failure = (error as? CocoaError)?.code == .fileReadNoSuchFile ? .missing : .unreadable
        }
    }
}

struct DiskVersion {
    enum Change: Error, Equatable {
        case modified, missing, unreadable
    }

    let digest: Data
    let targetPath: String?
    private(set) var lastChecked: DiskStamp?

    init(data: Data, target: URL, stamp: DiskStamp? = nil) {
        digest = Data(SHA256.hash(data: data))
        targetPath = target.resolvingSymlinksInPath().path
        lastChecked = stamp ?? DiskStamp(target)
    }

    init(snapshot: DiskSnapshot, digest: Data) {
        self.digest = digest
        targetPath = snapshot.target.path
        lastChecked = snapshot.stamp
    }

    init(restoredDigest: Data, targetPath: String?) {
        digest = restoredDigest
        self.targetPath = targetPath
    }

    /// Atomic writes replace the last path component. Foundation can leave an
    /// unresolved link in place when its target is missing or forms a cycle.
    static func writeTarget(for url: URL) throws -> URL {
        let target = url.resolvingSymlinksInPath()
        var info = stat()
        if lstat(target.path, &info) == 0 {
            guard info.st_mode & S_IFMT != S_IFLNK else { throw Change.unreadable }
        } else if errno != ENOENT {
            throw Change.unreadable
        }
        return target
    }

    func difference(from snapshot: DiskSnapshot) -> Change? {
        if let failure = snapshot.failure { return failure }
        if let targetPath, targetPath != snapshot.target.path { return .modified }
        return snapshot.digest == digest ? nil : .modified
    }

    mutating func change(at target: URL, beforeSaving: Bool) -> Change? {
        let stamp = DiskStamp(target)
        guard beforeSaving || stamp != lastChecked else { return nil }
        let change = difference(from: DiskSnapshot(url: target, stamp: stamp, retainContents: false))
        if !beforeSaving || change == nil { lastChecked = stamp }
        return change
    }
}
