import Foundation

enum GitOperation {
    case fetch, pull, push, commitAndPush
}

struct GitTarget: Equatable {
    let remote: String
    let branch: String
    let publish: Bool
    var label: String { remote + "/" + branch }
}

extension GitHistory {
    /// Resolve both halves of a tracking ref through Git. Neither the remote
    /// nor the branch can safely be inferred by splitting "origin/foo/bar".
    func target(for operation: GitOperation, reviewed: GitStatus) throws -> GitTarget {
        if operation != .fetch && reviewed.detached {
            throw GitProblem(t("Check out a branch first.", "请先切换到分支。"))
        }
        let remotes = try output(["remote"]).split(separator: "\n").map(String.init)
        let remote: String
        var branch = reviewed.branch
        if reviewed.upstream != nil {
            let ref = "refs/heads/" + branch
            let data = try output(["for-each-ref", "--format=%(refname)%00%(upstream:remotename)%00%(upstream:remoteref)", ref])
            let parts = data.split(separator: "\n").map { $0.components(separatedBy: "\0") }
            guard let match = parts.first(where: { $0.count == 3 && $0[0] == ref }),
                  match[2].hasPrefix("refs/heads/") else { throw GitProblem(t("Refresh the branch first.", "请先刷新分支。")) }
            remote = match[1]
            branch = String(match[2].dropFirst("refs/heads/".count))
        } else {
            guard operation != .pull else { throw GitProblem(t("No upstream. Publish this branch first.", "尚未跟踪远端分支，请先发布此分支。")) }
            remote = remotes.count == 1 ? remotes[0] : "origin"
        }
        guard !remote.hasPrefix("-"), remotes.contains(remote) else {
            throw GitProblem(t("Set up a remote or tracking branch in Git first.", "请先在 Git 中配置远端或跟踪分支。"))
        }
        return GitTarget(remote: remote, branch: branch, publish: reviewed.upstream == nil)
    }

    private func checkTarget(_ target: GitTarget, _ operation: GitOperation, _ reviewed: GitStatus) throws {
        let current = try sourceControl()
        guard current.branch == reviewed.branch, current.head == reviewed.head,
              current.detached == reviewed.detached, current.upstream == reviewed.upstream,
              try self.target(for: operation, reviewed: current) == target else {
            throw GitProblem(t("Branch or upstream changed. Refresh and try again.", "分支或远端已变更，请刷新后重试。"))
        }
    }

    func fetch(_ target: GitTarget, reviewed: GitStatus) throws {
        try checkTarget(target, .fetch, reviewed)
        _ = try output(["fetch", "--no-recurse-submodules", "--", target.remote])
    }

    func pull(_ target: GitTarget, reviewed: GitStatus) throws {
        try checkTarget(target, .pull, reviewed)
        guard reviewed.conflicts.isEmpty else { throw GitProblem(t("Resolve conflicts first.", "请先解决冲突。")) }
        // Keep local edits intact and never create a merge commit or rebase.
        _ = try output(["pull", "--ff-only", "--no-rebase", "--no-autostash", "--no-recurse-submodules",
                        "--", target.remote, "refs/heads/" + target.branch])
    }

    func push(_ target: GitTarget, reviewed: GitStatus) throws {
        try checkTarget(target, .push, reviewed)
        guard reviewed.head != "(initial)" else { throw GitProblem(t("Commit before pushing.", "请先提交。")) }
        // Use an explicit refspec even when push.default is matching. Reject
        // mirror configuration, which can update or remove unrelated refs.
        let mirror = try output(["config", "--bool", "--get", "remote." + target.remote + ".mirror"], accepted: [0, 1])
        guard !mirror.hasPrefix("true") else { throw GitProblem(t("Mirror push is not supported.", "不支持镜像推送。")) }
        var args = ["push", "--no-follow-tags", "--recurse-submodules=no"]
        if target.publish { args.append("--set-upstream") }
        args += ["--", target.remote, "refs/heads/" + reviewed.branch + ":refs/heads/" + target.branch]
        _ = try output(args)
    }

    /// A failed push never retries the successful commit or restores the draft.
    func commitAndPush(_ message: String, target: GitTarget, reviewed: GitStatus) throws -> (hash: String, failure: String?) {
        try checkTarget(target, .commitAndPush, reviewed)
        let hash = try commitStaged(message, reviewed: reviewed)
        do {
            let committed = try sourceControl()
            guard committed.head.hasPrefix(hash), committed.branch == reviewed.branch else {
                throw GitProblem(t("Branch changed after commit.", "提交后分支已变化。"))
            }
            try push(target, reviewed: committed)
            return (hash, nil)
        } catch { return (hash, error.localizedDescription) }
    }
}

struct GitBranch: Equatable {
    enum Kind { case local, remote, create }
    let name: String
    let kind: Kind
}

extension GitHistory {
    func branches() throws -> [GitBranch] {
        let refs = try output(["for-each-ref", "--sort=-committerdate", "--format=%(refname)%00%(symref)",
                               "refs/heads/", "refs/remotes/"])
        var local = [GitBranch](), remote = [GitBranch]()
        for line in refs.split(separator: "\n") where line.last == "\0" {
            let ref = line.dropLast()
            if ref.hasPrefix("refs/heads/") {
                local.append(GitBranch(name: String(ref.dropFirst(11)), kind: .local))
            } else if ref.hasPrefix("refs/remotes/") {
                remote.append(GitBranch(name: String(ref.dropFirst(13)), kind: .remote))
            }
        }
        return local + remote
    }

    func switchBranch(_ branch: GitBranch, reviewed: GitStatus) throws {
        let current = try verifyIndex(reviewed)
        guard current.conflicts.isEmpty else { throw GitProblem(t("Resolve conflicts first.", "请先解决冲突。")) }
        let name = branch.name
        guard !name.isEmpty, !name.hasPrefix("-"), !name.contains("\0") else {
            throw GitProblem(t("Invalid branch name.", "分支名称无效。"))
        }
        var args = ["switch", "--no-overwrite-ignore", "--no-recurse-submodules"]
        if branch.kind == .create {
            // check-ref-format expands shortcuts such as @{-1}. Require the literal input.
            guard try output(["check-ref-format", "--branch", name]) == name + "\n" else {
                throw GitProblem(t("Invalid branch name.", "分支名称无效。"))
            }
            args += ["-c", name]
        } else {
            guard try branches().contains(branch) else { throw GitProblem(t("Branch no longer exists.", "分支已不存在。")) }
            args += branch.kind == .local ? ["--no-guess", "--", name] : ["--track", "--", "refs/remotes/" + name]
        }
        _ = try output(args)
    }
}

extension GitHistory {
    /// Read only the committed blob. No worktree status scan, filters or
    /// network access is needed to decorate a single editor.
    func gutterBase() throws -> String? {
        guard !isFolder else { return nil }
        let ref = try output(["rev-parse", "--verify", "--quiet", "HEAD"], accepted: [0, 1])
            .trimmingCharacters(in: .newlines)
        let tree = ref.isEmpty ? "" : try output(["ls-tree", "-lz", ref, "--", path])
        if tree.isEmpty {
            // Untracked files start with an empty baseline. An ignored path
            // should never light up as a newly added file.
            let listed = try Self.run(["--no-optional-locks", "ls-files", "-z", "--cached", "--others",
                                       "--exclude-standard", "--", path], at: directory)
            return listed.isEmpty ? nil : ""
        }
        let fields = tree.prefix(while: { $0 != "\t" }).split(separator: " ")
        guard fields.count == 4, fields[0].hasPrefix("100"), fields[1] == "blob",
              let size = Int(fields[3]), size <= 256 * 1024 else { return nil }
        let data = try Self.run(["cat-file", "blob", String(fields[2])], at: directory)
        guard !data.contains(0) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
