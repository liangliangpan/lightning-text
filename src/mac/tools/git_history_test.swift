import Foundation

/// Compile with repository.swift and sync.swift. All commits and index changes
/// are made inside a temporary repository with its own author and configuration.
@main enum GitHistoryTest {
    static func main() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: root) }
        @discardableResult func git(_ args: String...) throws -> String {
            String(decoding: try GitHistory.run(args, at: root), as: UTF8.self)
        }
        var count = 0
        func check(_ ok: Bool, _ message: String) throws {
            guard ok else { throw GitProblem(message) }
            count += 1
        }
        func rejected(_ message: String, _ action: () throws -> Void) throws {
            do { try action() } catch { count += 1; return }
            throw GitProblem(message)
        }

        func testSync() throws {
            let area = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try manager.createDirectory(at: area, withIntermediateDirectories: true)
            defer { try? manager.removeItem(at: area) }
            let remote = area.appendingPathComponent("remote.git")
            let local = area.appendingPathComponent("local")
            let peer = area.appendingPathComponent("peer")
            func run(_ at: URL, _ args: String...) throws { _ = try GitHistory.run(args, at: at) }
            try run(area, "init", "-q", "--bare", "-b", "main", remote.path)
            for work in [local, peer] {
                try run(area, "init", "-q", "-b", "main", work.path)
                try run(work, "config", "user.name", "Test Author")
                try run(work, "config", "user.email", "example@example.invalid")
                try run(work, "config", "commit.gpgSign", "false")
                try run(work, "remote", "add", "origin", remote.path)
            }
            func save(_ work: URL, _ value: String) throws {
                try value.write(to: work.appendingPathComponent("a"), atomically: true, encoding: .utf8)
                try run(work, "add", "a")
            }
            let repo = try GitHistory(file: local, chinese: false)
            try save(local, "first")
            let initial = try repo.sourceControl()
            let destination = try repo.target(for: .commitAndPush, reviewed: initial)
            try check(destination.publish && destination.label == "origin/main", "first push selects origin")
            let first = try repo.commitAndPush("initial", target: destination, reviewed: initial)
            let clean = try repo.sourceControl()
            try check(first.failure == nil && clean.upstream == "origin/main" && clean.ahead == 0 && clean.behind == 0, "publish and track")
            try run(peer, "pull", "-q", "origin", "main")
            try save(peer, "second")
            try run(peer, "commit", "-qm", "incoming")
            try run(peer, "push", "-q", "origin", "main")
            let target = try repo.target(for: .fetch, reviewed: clean)
            try repo.fetch(target, reviewed: clean)
            let behind = try repo.sourceControl()
            try check(behind.head == clean.head && behind.behind == 1 && behind.ahead == 0, "fetch counts without editing file")
            try repo.pull(target, reviewed: behind)
            try check(try String(contentsOf: local.appendingPathComponent("a"), encoding: .utf8) == "second", "fast-forward pull")
            try rejected("stale push") { try repo.push(target, reviewed: behind) }
            try save(local, "third")
            try run(local, "commit", "-qm", "outgoing")
            let ahead = try repo.sourceControl()
            try check(ahead.ahead == 1 && ahead.behind == 0, "outgoing count")
            try repo.push(target, reviewed: ahead)
            try check(try repo.sourceControl().ahead == 0, "push one branch")
            try save(peer, "diverge")
            try run(peer, "commit", "-qm", "diverge")
            try run(peer, "push", "-q", "origin", "HEAD:refs/heads/other")
            try run(local, "fetch", "-q", "origin")
            try run(local, "branch", "--set-upstream-to=origin/other")
            try save(local, "local")
            let state = try repo.sourceControl()
            let other = try repo.target(for: .push, reviewed: state)
            try check(other.label == "origin/other" && state.ahead == 1 && state.behind == 1, "diverged, differently named upstream")
            let partial = try repo.commitAndPush("kept", target: other, reviewed: state)
            let kept = try repo.sourceControl()
            try check(partial.failure != nil && kept.head.hasPrefix(partial.hash) && kept.ahead == 2 && kept.staged.isEmpty,
                      "rejected push retains successful local commit")
            try rejected("never merge diverged branches") { try repo.pull(other, reviewed: kept) }
            try check(try repo.sourceControl().head == kept.head, "pull leaves diverged HEAD alone")
            let list = try repo.branches()
            let main = GitBranch(name: "main", kind: .local)
            let tracking = GitBranch(name: "origin/other", kind: .remote)
            try check(list.contains(main) && list.contains(tracking), "list local and remote branches")
            for invalid in ["--force", "foo..bar", "@{-1}", "bad name"] {
                try rejected("invalid branch name") { try repo.switchBranch(.init(name: invalid, kind: .create), reviewed: kept) }
            }
            try repo.switchBranch(.init(name: "feature/示例", kind: .create), reviewed: kept)
            let created = try repo.sourceControl()
            try check(created.branch == "feature/示例" && created.head == kept.head, "create and switch")
            try rejected("stale branch selection") { try repo.switchBranch(main, reviewed: kept) }
            try repo.switchBranch(tracking, reviewed: created)
            let tracked = try repo.sourceControl()
            try check(tracked.branch == "other" && tracked.upstream == "origin/other", "track remote branch")
            try "unsaved on disk".write(to: local.appendingPathComponent("a"), atomically: true, encoding: .utf8)
            try rejected("do not overwrite local changes") { try repo.switchBranch(main, reviewed: tracked) }
            try run(local, "restore", "a")
            try repo.switchBranch(main, reviewed: tracked)
            try check(try repo.sourceControl().branch == "main", "switch local branch")
        }
        try testSync()

        let file = root.appendingPathComponent("Notes [1].swift")
        let other = root.appendingPathComponent("Notes 1.swift")
        try "let answer = 1\n".write(to: file, atomically: true, encoding: .utf8)
        try rejected("outside repository") { _ = try GitHistory(file: file, chinese: false) }
        try git("init", "-q")
        try git("config", "user.name", "Test Author")
        try git("config", "user.email", "test@example.invalid")
        try git("config", "commit.gpgSign", "false")
        let repo = try GitHistory(file: file, chinese: false)
        try check(try repo.gutterBase() == "", "unborn gutter baseline")
        let initial = try repo.checkout()
        try check(initial.untracked && initial.head.isEmpty, "untracked on unborn branch")
        let project = try GitHistory(file: root, chinese: false)
        let unborn = try project.checkout()
        let beforeFirst = try project.sourceControl()
        try check(beforeFirst.head == "(initial)" && beforeFirst.unstaged.first?.code == "U", "unborn branch lists new file")
        try project.setStaged(true, entries: beforeFirst.unstaged, reviewed: beforeFirst)
        let stagedFirst = try project.sourceControl()
        let added = try project.versions(file.lastPathComponent, .staged)
        try check(added.left.isEmpty && added.right == "let answer = 1\n", "unborn staged diff")
        try check(stagedFirst.staged.first?.path == file.lastPathComponent, "literal path staged on unborn branch")
        try project.setStaged(false, entries: stagedFirst.staged, reviewed: stagedFirst)
        try check(try project.sourceControl().unstaged == beforeFirst.unstaged, "unstage leaves new file on disk")
        try check(project.isFolder && project.path == "." && unborn.head.isEmpty &&
                  unborn.changes.map(\.path) == [file.lastPathComponent], "root before initial commit")
        try rejected("never commit an entire folder") { _ = try project.commit("all", reviewed: unborn) }
        _ = try repo.commit("Initial notes", reviewed: initial)
        try check(try !repo.checkout().changed, "clean after initial commit")
        try check(try repo.gutterBase() == "let answer = 1\n", "read committed gutter text")
        let ignoredURL = root.appendingPathComponent("excluded.txt")
        try "excluded.txt\n".write(to: root.appendingPathComponent(".git/info/exclude"), atomically: true, encoding: .utf8)
        try "ignored".write(to: ignoredURL, atomically: true, encoding: .utf8)
        try check(try GitHistory(file: ignoredURL, chinese: false).gutterBase() == nil, "no gutter for ignored files")
        try manager.removeItem(at: ignoredURL)
        try "unrelated\n".write(to: other, atomically: true, encoding: .utf8)
        try git("add", "--", other.lastPathComponent)
        try "let answer = 42\n".write(to: file, atomically: true, encoding: .utf8)
        let changed = try repo.checkout()
        try check(changed.patch.contains("-let answer = 1") && changed.patch.contains("+let answer = 42"), "working diff")
        _ = try repo.commit("Revise the answer", reviewed: changed)
        try check(try git("diff", "--cached", "--name-only") == other.lastPathComponent + "\n", "other staged file remains")
        try check(try git("show", "--format=", "--name-only", "HEAD") == file.lastPathComponent + "\n", "single path commit")
        try git("commit", "-qm", "Separate work")
        try manager.createDirectory(at: root.appendingPathComponent("Sources"), withIntermediateDirectories: false)
        let name = "Sources/-测试 main.swift"
        try git("mv", "--", file.lastPathComponent, name)
        try git("commit", "-qm", "Move notes")
        let moved = root.appendingPathComponent(name)
        let renamed = try GitHistory(file: moved, chinese: true)
        let history = try renamed.revisions(limit: 20)
        try check(history.count == 3 && history.first?.path == name && history.last?.path == file.lastPathComponent,
                  "renames and Unicode path")
        try check(try renamed.revisions(limit: 1).count == 1, "history page size")
        try check(try renamed.detail(history[2], snapshot: true) == "let answer = 1\n", "read original revision")
        try check(try renamed.detail(history[1], snapshot: false).contains("+let answer = 42"), "prior path patch")
        try "version 2\n".write(to: moved, atomically: true, encoding: .utf8)
        let reviewed = try renamed.checkout()
        try "version 3\n".write(to: moved, atomically: true, encoding: .utf8)
        try rejected("commit stale file") { _ = try renamed.commit("stale", reviewed: reviewed) }
        try git("add", "--", name)
        try "version 4\n".write(to: moved, atomically: true, encoding: .utf8)
        try rejected("partial staging") { _ = try renamed.commit("partial", reviewed: renamed.checkout()) }
        try check(try git("show", ":" + name) == "version 3\n", "partial stage preserved")
        try check(try git("log", "-1", "--format=%s") == "Move notes\n", "failed commits leave HEAD unchanged")
        let sources = try GitHistory(file: moved.deletingLastPathComponent(), chinese: false)
        let scoped = try sources.revisions(limit: 20)
        try check(scoped.count == 1 && scoped.first?.subject == "Move notes", "folder history excludes sibling commits")
        try check(try project.revisions(limit: 20).count == 4, "root has all commits")
        let draft = try sources.checkout()
        try check(draft.changes.count == 1 && draft.changes[0].status == "MM" &&
                  draft.changes[0].path == name, "staged and unstaged changes in nested folder")
        try check(try sources.workingPatch(draft.changes[0], head: draft.head).contains("+version 4"),
                  "working tree change preview")
        let nested = root.appendingPathComponent("Sources/[v1] 中文", isDirectory: true)
        try manager.createDirectory(at: nested, withIntermediateDirectories: true)
        let child = nested.appendingPathComponent("a b.txt")
        try "new line\n".write(to: child, atomically: true, encoding: .utf8)
        try "elsewhere\n".write(to: other, atomically: true, encoding: .utf8)
        try check(try sources.checkout().changes.count == 2, "untracked descendant without sibling")
        try git("add", "-A")
        try git("commit", "-qm", "Mixed folders")
        let latest = try sources.revisions(limit: 1)
        let paths = try sources.changedFiles(in: latest[0])
        try check(paths.count == 2 && paths.allSatisfy { $0.path.hasPrefix("Sources/") },
                  "one history row per commit with only paths under folder")
        let sub = try GitHistory(file: nested, chinese: false)
        let one = try sub.changedFiles(in: latest[0])
        try check(one.count == 1 && one[0].status == "A" && sub.localFile(one[0]) == child, "literal folder name")
        try check(sub.localFile(GitChange(status: "M", path: other.lastPathComponent)) == nil,
                  "cannot open a sibling through folder history")
        try check(try sub.detail(latest[0], snapshot: true, change: one[0]) == "new line\n", "folder snapshot")
        try check(try sub.detail(latest[0], snapshot: false, change: one[0]).contains("+new line"), "folder patch")
        try manager.removeItem(at: child)
        let deletion = try sub.checkout()
        try check(deletion.changes.first?.status == " D" && sub.localFile(one[0]) == nil, "deleted path stays in diff only")
        try check(try sub.workingPatch(deletion.changes[0], head: deletion.head).contains("-new line"), "deletion patch")
        try git("add", "-A")
        try git("commit", "-qm", "Remove nested file")
        let deleted = try sub.revisions(limit: 20)
        try check(deleted.count == 2 && deleted[0].subject == "Remove nested file" &&
                  deleted[1].subject == "Mixed folders", "directory history after deletion")
        try check(try sub.changedFiles(in: deleted[0]).first?.status == "D", "historical deletion")
        let sidebar = try GitHistory(file: nested.deletingLastPathComponent(), chinese: false, wholeRepository: true)
        let odd = root.appendingPathComponent(" [a]\n测试.txt")
        try "new".write(to: odd, atomically: true, encoding: .utf8)
        try "staged".write(to: moved, atomically: true, encoding: .utf8)
        try manager.removeItem(at: other)
        let working = try sidebar.sourceControl()
        try check(working.unstaged.count == 3 && working.unstaged.contains { $0.path == odd.lastPathComponent },
                  "nested project lists whole repository with literal paths")
        try sidebar.setStaged(true, entries: working.unstaged, reviewed: working)
        let all = try sidebar.sourceControl()
        try check(all.staged.count == 3 && all.unstaged.isEmpty, "stage all including deletion")
        try sidebar.setStaged(false, entries: all.staged.filter { $0.code == "D" }, reviewed: all)
        let selected = try sidebar.sourceControl()
        try check(selected.staged.count == 2 && selected.unstaged.first?.code == "D", "unstage just deletion")
        try rejected("reject stale staged list") { _ = try sidebar.commitStaged("stale", reviewed: all) }
        try rejected("reject empty commit message") { _ = try sidebar.commitStaged("  ", reviewed: selected) }
        try "working".write(to: moved, atomically: true, encoding: .utf8)
        try git("add", "--", name)
        try rejected("reject changed blob for same staged paths") { _ = try sidebar.commitStaged("stale", reviewed: selected) }
        try "latest".write(to: moved, atomically: true, encoding: .utf8)
        let partial = try sidebar.sourceControl()
        try check(partial.staged.count == 2 && partial.unstaged.count == 2, "partial paths in both groups")
        let stagedDiff = try sidebar.versions(name, .staged)
        let workingDiff = try sidebar.versions(name, .working)
        try check(try GitHistory(file: moved, chinese: false).gutterBase() == stagedDiff.left, "gutter includes staged changes")
        try check(try stagedDiff.left == git("show", "HEAD:" + name) && stagedDiff.right == "working", "HEAD to index")
        try check(workingDiff.left == "working" && workingDiff.right == "latest", "index to disk")
        let missing = try sidebar.versions(other.lastPathComponent, .working)
        try check(!missing.left.isEmpty && missing.right.isEmpty, "deleted worktree diff")
        let edit = partial.unstaged.first { $0.path == name }!
        let stamp = try sidebar.discardStamp(edit)
        try "even newer".write(to: moved, atomically: true, encoding: .utf8)
        try rejected("refuse to discard newer data") { try sidebar.discard(edit, stamp: stamp, reviewed: partial) }
        try sidebar.discard(edit, stamp: sidebar.discardStamp(edit), reviewed: partial)
        try check(try String(contentsOf: moved, encoding: .utf8) == "working", "restore index not HEAD")
        try "latest".write(to: moved, atomically: true, encoding: .utf8)
        _ = try sidebar.commitStaged("Two selected files", reviewed: partial)
        try check(try git("show", "HEAD:" + name) == "working" && git("show", "HEAD:" + odd.lastPathComponent) == "new",
                  "commit includes only the reviewed staged versions")
        let after = try sidebar.sourceControl()
        try check(after.staged.isEmpty && after.unstaged.count == 2, "commit preserves unstaged edits and deletion")
        try sidebar.setStaged(true, entries: after.unstaged, reviewed: after)
        let batch = try sidebar.sourceControl()
        try sidebar.setStaged(false, entries: batch.staged, reviewed: batch)
        try check(try sidebar.sourceControl().unstaged == after.unstaged, "bulk unstage keeps working changes")
        let extra = root.appendingPathComponent("extra")
        try Data([0, 1]).write(to: extra)
        try rejected("binary") { _ = try sidebar.versions("extra", .working) }
        try Data(repeating: 32, count: 262145).write(to: extra)
        try rejected("large") { _ = try sidebar.versions("extra", .working) }
        try manager.removeItem(at: extra)
        try manager.createSymbolicLink(at: extra, withDestinationURL: moved)
        try rejected("symlink") { _ = try sidebar.versions("extra", .working) }
        try manager.removeItem(at: extra)
        try git("checkout", "-qb", "ours")
        try git("commit", "-qam", "ours")
        try git("checkout", "-qb", "theirs", "HEAD~")
        try "incoming".write(to: moved, atomically: true, encoding: .utf8)
        try git("commit", "-qam", "theirs")
        try git("checkout", "-q", "ours")
        try rejected("expected conflict") { try git("merge", "theirs") }
        let merge = try sidebar.versions(name, .conflict)
        try check(merge.left == "latest" && merge.right == "incoming", "ours vs theirs")
        print("Git history: \(count) checks passed")
    }
}
