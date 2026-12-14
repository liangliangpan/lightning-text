import Foundation
import CryptoKit

struct GitProblem: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

struct Revision {
    let hash: String
    let author: String
    let time: String
    let subject: String
    let path: String
    var short: String { String(hash.prefix(9)) }
}

struct GitChange {
    let status: String
    let path: String
}

struct Checkout {
    let head: String
    let branch: String
    let status: String
    let patch: String
    let fingerprint: Data
    var changes: [GitChange] = []
    var changed: Bool { !status.isEmpty }
    var untracked: Bool { status == "??" }
}

struct GitHistory {
    let file: URL
    let isFolder: Bool
    let directory: URL
    let path: String
    let chinese: Bool
    func t(_ en: String, _ zh: String) -> String { chinese ? zh : en }

    /// Do not invoke a shell, inherit a caller's index or let a filename act as a pathspec.
    static func run(_ args: [String], at dir: URL, accepted: Set<Int32> = [0]) throws -> Data {
        try Task.checkCancellation()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["--no-pager", "--literal-pathspecs", "-c", "color.ui=false",
                             "-c", "core.fsmonitor=false", "-C", dir.path] + args
        var env = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
        env["GIT_TERMINAL_PROMPT"] = "0"
        if ["ls-tree", "cat-file", "rev-parse", "--no-optional-locks"].contains(args.first ?? "") {
            env["GIT_NO_LAZY_FETCH"] = "1"
        }
        env["GIT_EDITOR"] = "/usr/bin/false"
        env["LC_ALL"] = "C"
        process.environment = env
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        // Git writes progress and warnings to stderr. Keep them out of NUL-delimited logs.
        let errors = Pipe()
        process.standardError = errors
        try process.run()
        let group = DispatchGroup()
        final class Diagnostic { var data = Data() }
        let diagnostic = Diagnostic()
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            defer { group.leave() }
            while let chunk = try? errors.fileHandleForReading.read(upToCount: 32768), !chunk.isEmpty {
                if diagnostic.data.count < 8192 { diagnostic.data.append(chunk.prefix(8192)) }
            }
        }
        let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 60, execute: timeout)
        defer { timeout.cancel() }
        var data = Data()
        let bound = 4 * 1024 * 1024
        while let chunk = try pipe.fileHandleForReading.read(upToCount: 65536), !chunk.isEmpty {
            if data.count <= bound { data.append(chunk) }
            if (data.count > bound || Task.isCancelled) && process.isRunning { process.terminate() }
        }
        process.waitUntilExit()
        group.wait()
        guard data.count <= bound else { throw GitProblem("Output exceeds the 4 MiB preview limit.") }
        if !accepted.contains(process.terminationStatus) {
            let details = diagnostic.data.isEmpty ? data : diagnostic.data
            let reason = String(decoding: details.prefix(1500), as: UTF8.self)
                .replacingOccurrences(of: #"(?i)(https?://)[^/@\s]+@"#, with: "$1", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            throw GitProblem(reason.isEmpty ? "Git exited with code \(process.terminationStatus)." : reason)
        }
        return data
    }

    init(file: URL, chinese: Bool, wholeRepository: Bool = false) throws {
        let pathURL = file.standardizedFileURL
        let info = try pathURL.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey])
        let folder = info.isDirectory == true
        guard folder || info.isRegularFile == true, info.isSymbolicLink != true else {
            throw GitProblem(chinese ? "请选择文件或文件夹。" : "Select a regular file or folder.")
        }
        let base = folder ? pathURL : pathURL.deletingLastPathComponent()
        let bytes = try Self.run(["rev-parse", "--show-toplevel"], at: base)
        let root = URL(fileURLWithPath: String(decoding: bytes.dropLast(), as: UTF8.self), isDirectory: true)
        let prefix = root.resolvingSymlinksInPath().pathComponents
        let components = pathURL.resolvingSymlinksInPath().pathComponents
        guard components.starts(with: prefix), folder || components.count > prefix.count else { throw GitProblem("Invalid worktree.") }
        self.isFolder = wholeRepository || folder
        self.file = wholeRepository ? root : pathURL
        self.directory = root
        self.path = wholeRepository || components == prefix ? "." : components.dropFirst(prefix.count).joined(separator: "/")
        self.chinese = chinese
    }

    func output(_ args: [String], accepted: Set<Int32> = [0]) throws -> String {
        String(decoding: try Self.run(args, at: directory, accepted: accepted), as: UTF8.self)
    }

    func revisions(limit: Int) throws -> [Revision] {
        // A directory can change many paths in a single commit. Read only the
        // metadata here and fetch paths when the user selects a revision.
        var args = ["log", "--no-ext-diff", "--no-textconv", "-n", String(limit),
                    "--format=%H%x00%an%x00%aI%x00%s", "-z"]
        args += isFolder ? ["--no-follow"] : ["--follow", "--name-only"]
        let data = try Self.run(args + ["--", path], at: directory)
        let values = data.split(separator: 0, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
        var rows: [Revision] = []
        var i = 0
        while i + 4 < values.count {
            let hash = values[i]
            guard [40, 64].contains(hash.count), hash.allSatisfy(\.isHexDigit) else { i += 1; continue }
            let name = values[i + 4]
            rows.append(Revision(hash: hash, author: values[i + 1], time: values[i + 2], subject: values[i + 3],
                                 path: isFolder ? path : (name.hasPrefix("\n") ? String(name.dropFirst()) : name)))
            i += isFolder ? 4 : 5
        }
        return rows
    }

    func changedFiles(in revision: Revision) throws -> [GitChange] {
        let data = try Self.run(["show", "--no-ext-diff", "--no-textconv", "--format=", "--first-parent",
                                 "--no-renames", "--name-status", "-z", revision.hash, "--", path], at: directory)
        let fields = data.split(separator: 0)
        return stride(from: 0, to: fields.count - fields.count % 2, by: 2).map {
            GitChange(status: String(decoding: fields[$0], as: UTF8.self),
                      path: String(decoding: fields[$0 + 1], as: UTF8.self))
        }
    }

    func detail(_ revision: Revision, snapshot: Bool, change: GitChange? = nil) throws -> String {
        let name = change?.path ?? revision.path
        let args = snapshot ? ["show", "--no-textconv", revision.hash + ":" + name]
            : ["show", "--no-ext-diff", "--no-textconv", "--format=", "--first-parent", "--no-renames", revision.hash, "--", name]
        let data = try Self.run(args, at: directory)
        if data.contains(0) { return t("Binary file", "二进制文件") }
        return String(decoding: data, as: UTF8.self)
    }

    func workingPatch(_ change: GitChange, head: String) throws -> String {
        if change.status == "??" || head.isEmpty {
            return t("Open File History to review this new file.", "打开文件历史可查看此新文件。")
        }
        return try output(["diff", "--no-ext-diff", "--no-textconv", "--no-renames", head, "--", change.path])
    }

    func localFile(_ change: GitChange) -> URL? {
        guard isFolder, path == "." || change.path.hasPrefix(path + "/") else { return nil }
        // Keep the same spelling as the project and open tabs (e.g. /var).
        let relative = path == "." ? change.path : String(change.path.dropFirst(path.count + 1))
        let url = file.appendingPathComponent(relative, isDirectory: false)
        guard url.resolvingSymlinksInPath().pathComponents.starts(with: file.resolvingSymlinksInPath().pathComponents),
              let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              info.isRegularFile == true, info.isSymbolicLink != true else { return nil }
        return url
    }

    private func fingerprint() throws -> Data {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var digest = SHA256()
        while let chunk = try handle.read(upToCount: 262144), !chunk.isEmpty { digest.update(data: chunk) }
        return Data(digest.finalize())
    }

    func checkout() throws -> Checkout {
        let head = try output(["rev-parse", "--verify", "--quiet", "HEAD"], accepted: [0, 1]).trimmingCharacters(in: .newlines)
        let branch = try output(["symbolic-ref", "--quiet", "--short", "HEAD"], accepted: [0, 1]).trimmingCharacters(in: .newlines)
        if isFolder {
            let data = try Self.run(["status", "--porcelain=v1", "--no-renames", "--untracked-files=all",
                                     "-z", "--", path], at: directory)
            let changes = data.split(separator: 0).map {
                GitChange(status: String(decoding: $0.prefix(2), as: UTF8.self),
                          path: String(decoding: $0.dropFirst(3), as: UTF8.self))
            }
            return Checkout(head: head, branch: branch.isEmpty ? String(head.prefix(9)) : branch,
                            status: changes.isEmpty ? "" : "folder", patch: "", fingerprint: Data(), changes: changes)
        }
        let result = try output(["status", "--porcelain=v1", "--no-renames", "--ignored", "-z", "--", path])
        let code = String(result.prefix(2))
        let patch: String
        var fingerprint = Data()
        if code == "!!" { throw GitProblem(t("Git ignores this file.", "Git 已忽略此文件。")) }
        if code.isEmpty {
            patch = t("No changes on disk.", "磁盘文件没有改动。")
        } else {
            let info = try file.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey])
            guard info.isRegularFile == true, info.isSymbolicLink != true else { throw GitProblem("Invalid file.") }
            if code == "??" || head.isEmpty {
                let handle = try FileHandle(forReadingFrom: file)
                defer { try? handle.close() }
                let data = try handle.read(upToCount: 1048577) ?? Data()
                if data.contains(0) || data.count > 1048576 { patch = t("New file · \(info.fileSize ?? 0) bytes", "新文件 · \(info.fileSize ?? 0) 字节") }
                else { patch = String(decoding: data, as: UTF8.self) }
            } else {
                patch = try output(["diff", "--no-ext-diff", "--no-textconv", "HEAD", "--", path])
            }
            fingerprint = try self.fingerprint()
        }
        return Checkout(head: head, branch: branch.isEmpty ? String(head.prefix(9)) : branch,
                        status: code, patch: patch, fingerprint: fingerprint)
    }

    func commit(_ message: String, reviewed: Checkout) throws -> String {
        guard !isFolder else { throw GitProblem(t("Choose a single file to commit.", "请选择单个文件提交。")) }
        let title = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, !title.contains("\0"), reviewed.changed else { throw GitProblem("Nothing to commit.") }
        let latest = try checkout()
        guard latest.head == reviewed.head, latest.branch == reviewed.branch, latest.status == reviewed.status,
              latest.patch == reviewed.patch, latest.fingerprint == reviewed.fingerprint else {
            throw GitProblem(t("The file or branch changed. Refresh and review it again.", "文件或分支已变化，请刷新后重新检查。"))
        }
        guard [" M", "M ", "A ", "??"].contains(latest.status) else {
            throw GitProblem(t("Resolve conflicts or partial staging in Git first.", "请先在 Git 中处理冲突或部分暂存的修改。"))
        }
        if latest.untracked { _ = try output(["add", "--", path]) }
        _ = try output(["commit", "--only", "-m", title, "--", path])
        return try output(["rev-parse", "--short", "HEAD"]).trimmingCharacters(in: .newlines)
    }
}

/// One status call captures both sides of partially staged files and the exact
/// index blobs being offered for commit. Paths are relative to the worktree.
struct GitStatus {
    struct Entry: Equatable {
        let path: String
        let code: String
        var indexVersion = ""
    }
    var head = ""
    var branch = ""
    var detached = false
    var upstream: String?
    var ahead: Int?
    var behind: Int?
    var staged: [Entry] = []
    var unstaged: [Entry] = []
    var conflicts: [Entry] = []
    var canCommit: Bool { !staged.isEmpty && conflicts.isEmpty }
}

extension GitHistory {
    func sourceControl() throws -> GitStatus {
        guard isFolder, path == "." else { throw GitProblem("Expected repository root.") }
        let data = try Self.run(["--no-optional-locks", "status", "--porcelain=v2", "--branch",
                                 "--ahead-behind", "--no-renames", "--untracked-files=all", "-z"], at: directory)
        var state = GitStatus()
        for bytes in data.split(separator: 0) {
            guard let line = String(bytes: bytes, encoding: .utf8) else {
                throw GitProblem(t("A file name is not valid UTF-8.", "存在非 UTF-8 文件名。"))
            }
            if line.hasPrefix("# branch.oid ") { state.head = String(line.dropFirst(13)) }
            else if line.hasPrefix("# branch.head ") { state.branch = String(line.dropFirst(14)) }
            else if line.hasPrefix("# branch.upstream ") { state.upstream = String(line.dropFirst("# branch.upstream ".count)) }
            else if line.hasPrefix("# branch.ab ") {
                let counts = line.split(separator: " ")
                if counts.count == 4 {
                    state.ahead = Int(counts[2].dropFirst())
                    state.behind = Int(counts[3].dropFirst())
                }
            } else if line.hasPrefix("? ") {
                state.unstaged.append(.init(path: String(line.dropFirst(2)), code: "U"))
            } else if line.hasPrefix("1 ") || line.hasPrefix("u ") {
                let conflict = line.hasPrefix("u ")
                let count = conflict ? 10 : 8
                let fields = line.split(separator: " ", maxSplits: count, omittingEmptySubsequences: false)
                guard fields.count == count + 1, fields[1].count == 2 else { throw GitProblem("Invalid Git status.") }
                let name = String(fields[count])
                if conflict {
                    state.conflicts.append(.init(path: name, code: "!"))
                    continue
                }
                if fields[1].first != "." {
                    state.staged.append(.init(path: name, code: String(fields[1].prefix(1)),
                                              indexVersion: fields[4] + ":" + fields[7]))
                }
                if fields[1].last != "." {
                    state.unstaged.append(.init(path: name, code: String(fields[1].suffix(1))))
                }
            } else if !line.hasPrefix("# ") { throw GitProblem("Unexpected Git status record.") }
        }
        guard !state.branch.isEmpty, !state.head.isEmpty else { throw GitProblem("Missing Git branch.") }
        if state.branch == "(detached)" {
            state.detached = true
            state.branch = String(state.head.prefix(9))
        }
        return state
    }

    func verifyIndex(_ reviewed: GitStatus) throws -> GitStatus {
        let current = try sourceControl()
        guard current.head == reviewed.head, current.branch == reviewed.branch, current.detached == reviewed.detached,
              current.staged == reviewed.staged,
              current.conflicts == reviewed.conflicts else {
            throw GitProblem(t("Branch or staged changes changed. Refresh and review.", "分支或暂存区已变化，请刷新后重新检查。"))
        }
        return current
    }

    func setStaged(_ stage: Bool, entries: [GitStatus.Entry], reviewed: GitStatus) throws {
        let current = try verifyIndex(reviewed)
        let available = stage ? current.unstaged : current.staged
        let paths = entries.map(\.path)
        guard !paths.isEmpty, (entries == available || (entries.count == 1 && available.contains(entries[0]))),
              paths.allSatisfy({ !$0.isEmpty && !$0.hasSuffix("/") }) else {
            throw GitProblem(t("Changes no longer match. Refresh the list.", "变更列表不一致，请刷新。"))
        }
        // Preserve literal filenames and avoid the process argument limit for large groups.
        let command = stage ? ["add"] : ["reset", "-q"]
        if paths.count == 1 {
            _ = try output(command + ["--", paths[0]])
        } else {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: file) }
            try Data(paths.joined(separator: "\0").utf8).write(to: file, options: .withoutOverwriting)
            _ = try output(command + ["--pathspec-from-file=" + file.path, "--pathspec-file-nul"])
        }
    }

    func commitStaged(_ message: String, reviewed: GitStatus) throws -> String {
        let title = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, !title.contains("\0"), reviewed.canCommit else {
            throw GitProblem(t("Check staged changes and the commit message.", "请检查暂存更改及提交说明。"))
        }
        _ = try verifyIndex(reviewed)
        // No path arguments: commit the index, leaving unstaged edits alone.
        _ = try output(["commit", "-m", title])
        return try output(["rev-parse", "--short", "HEAD"]).trimmingCharacters(in: .newlines)
    }
}

enum GitComparison: String { case working, staged, conflict }

struct GitVersions {
    var left = ""
    var right = ""
    var notice = ""
    var mode = ""
}

extension GitHistory {
    /// A path-limited porcelain v2 record provides both object IDs from the
    /// same index read, including stages 2 and 3 for an unresolved merge.
    func versions(_ name: String, _ group: GitComparison) throws -> GitVersions {
        let data = try Self.run(["--no-optional-locks", "status", "--porcelain=v2", "--no-renames",
                                 "--untracked-files=all", "-z", "--", name], at: directory)
        let limit = 256 * 1024
        let large = GitProblem(t("Large file · Text preview limited to 256 KiB per side.",
                                 "大文件 · 文本预览每侧限 256 KiB。"))
        let special = GitProblem(t("Links and submodules have no text preview.", "链接及子模块不提供文本预览。"))
        func decode(_ bytes: Data) throws -> String {
            guard bytes.count <= limit else { throw large }
            guard !bytes.contains(0), let value = String(data: bytes, encoding: .utf8) else {
                throw GitProblem(t("Binary or non-UTF-8 file", "二进制或非 UTF-8 文件"))
            }
            return value
        }
        func blob(_ mode: Substring, _ hash: Substring) throws -> String {
            guard mode != "000000" else { return "" }
            guard mode.hasPrefix("100"), [40, 64].contains(hash.count), hash.allSatisfy(\.isHexDigit) else { throw special }
            let size = try output(["cat-file", "-s", String(hash)]).trimmingCharacters(in: .newlines)
            guard let count = Int(size), count <= limit else { throw large }
            return try decode(Self.run(["cat-file", "blob", String(hash)], at: directory))
        }
        func disk() throws -> String {
            guard let url = localFile(.init(status: "", path: name)) else { throw special }
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            return try decode(file.read(upToCount: limit + 1) ?? Data())
        }
        for record in data.split(separator: 0) {
            let line = String(decoding: record, as: UTF8.self)
            if group == .working && line == "? " + name { return GitVersions(right: try disk()) }
            let conflict = group == .conflict
            guard line.hasPrefix(conflict ? "u " : "1 ") else { continue }
            let n = conflict ? 10 : 8
            let fields = line.split(separator: " ", maxSplits: n, omittingEmptySubsequences: false)
            guard fields.count == n + 1, fields[n] == name else { continue }
            let staged = group == .staged
            if !conflict && (staged ? fields[1].first : fields[1].last) == "." { continue }
            let a = staged ? 3 : 4
            let b = a + 1
            let offset = conflict ? 4 : 3
            let old = try blob(fields[a], fields[a + offset])
            let new = group == .working ? (fields[b] == "000000" ? "" : try disk())
                                        : try blob(fields[b], fields[b + offset])
            let mode = fields[a] == fields[b] ? "" : "\(fields[a]) → \(fields[b])"
            return GitVersions(left: old, right: new, mode: mode)
        }
        return GitVersions(notice: t("No remaining changes in this group.", "此分组中已无更改。"))
    }

    /// Capture the worktree identity before asking the user. Never follow
    /// links, discard an entire directory, or overwrite newer edits.
    func discardStamp(_ entry: GitStatus.Entry) throws -> String {
        let url = directory.appendingPathComponent(entry.path, isDirectory: false)
        let parent = url.deletingLastPathComponent()
        guard parent.resolvingSymlinksInPath().standardizedFileURL.path == parent.standardizedFileURL.path,
              parent.pathComponents.starts(with: directory.pathComponents) else { throw GitProblem("Invalid path.") }
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        if entry.code == "D", attributes == nil { return "deleted" }
        guard let attributes, attributes[.type] as? FileAttributeType == .typeRegular,
              let modified = attributes[.modificationDate] as? Date,
              let size = attributes[.size], let inode = attributes[.systemFileNumber] else {
            throw GitProblem(t("Only regular files can be discarded.", "仅可放弃普通文件的更改。"))
        }
        return "\(inode)/\(size)/\(modified.timeIntervalSince1970)"
    }

    func discard(_ entry: GitStatus.Entry, stamp: String, reviewed: GitStatus) throws {
        let current = try verifyIndex(reviewed)
        guard current.unstaged.contains(entry), try discardStamp(entry) == stamp else {
            throw GitProblem(t("The file changed. Review it again.", "文件已变化，请重新检查。"))
        }
        if entry.code == "U" {
            try FileManager.default.trashItem(at: directory.appendingPathComponent(entry.path), resultingItemURL: nil)
        } else {
            _ = try output(["restore", "--worktree", "--", entry.path])
        }
    }
}
