import Foundation

/// Compile alongside git_history/repository.swift. All commits and index changes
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

        let file = root.appendingPathComponent("Notes [1].swift")
        let other = root.appendingPathComponent("Notes 1.swift")
        try "let answer = 1\n".write(to: file, atomically: true, encoding: .utf8)
        try rejected("outside repository") { _ = try GitHistory(file: file, chinese: false) }
        try git("init", "-q")
        try git("config", "user.name", "Test Author")
        try git("config", "user.email", "test@example.invalid")
        try git("config", "commit.gpgSign", "false")
        let repo = try GitHistory(file: file, chinese: false)
        let initial = try repo.checkout()
        try check(initial.untracked && initial.head.isEmpty, "untracked on unborn branch")
        _ = try repo.commit("Initial notes", reviewed: initial)
        try check(try !repo.checkout().changed, "clean after initial commit")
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
        print("Git history: \(count) checks passed")
    }
}
