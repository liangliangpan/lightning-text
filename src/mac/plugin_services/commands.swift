import Foundation

/// This XPC service has App Sandbox but no network entitlement. Input and
/// output use pipes. Only Git receives a bookmark for the current project.
final class Worker {
    struct Request: Decodable {
        let command: PluginCommand
        let parameters: [String: Int]
        let stdin: String
        let project: Data?
    }
    private let runner = PluginProcess()

    func start(_ payload: Data, reply: @escaping ([String: Any]) -> Void) {
        guard let spec = try? JSONDecoder().decode(Request.self, from: payload),
              spec.stdin.utf8.count <= 1024 * 1024,
              var args = try? spec.command.resolve(spec.parameters) else {
            reply(["error":"INVALID_COMMAND"]); return
        }
        let job = Process()
        var executable = "/usr/bin/" + spec.command.executable
        let fm = FileManager.default
        if spec.command.workspace {
            var stale = false
            guard let bookmark = spec.project,
                  let root = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI], relativeTo: nil,
                                      bookmarkDataIsStale: &stale), !stale, root.isFileURL,
                  safeRepository(root) else { reply(["error":"UNSUPPORTED_REPOSITORY"]); return }
            // /usr/bin/git is an xcrun shim, which doesn't run in App Sandbox.
            let candidates = ["/Library/Developer/CommandLineTools/usr/bin/git",
                              "/Applications/Xcode.app/Contents/Developer/usr/bin/git"]
            guard let git = candidates.first(where: { fm.isExecutableFile(atPath: $0) }) else {
                reply(["error":"TOOL_UNAVAILABLE"]); return
            }
            executable = git
            job.currentDirectoryURL = root
            let subcommand = args.removeFirst()
            if subcommand == "log", !args.contains("-n") { args += ["-n", "100"] }
            let safeOptions = subcommand == "status" ? ["--ignore-submodules=all"] :
                ["--no-ext-diff", "--no-textconv", "--ignore-submodules=all"]
            args = ["--no-optional-locks", "--no-pager", "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null",
                    "-c", "log.showSignature=false", "-c", "core.untrackedCache=false", subcommand] + safeOptions + args + ["--"]
        } else {
            job.currentDirectoryURL = fm.temporaryDirectory
        }
        job.environment = ["PATH":"/usr/bin:/bin", "LC_ALL":"C", "HOME":NSHomeDirectory(),
                           "TMPDIR":NSTemporaryDirectory(), "GIT_CONFIG_NOSYSTEM":"1", "GIT_CONFIG_GLOBAL":"/dev/null",
                           "GIT_ATTR_NOSYSTEM":"1", "GIT_TERMINAL_PROMPT":"0", "GIT_ALLOW_PROTOCOL":"", "GIT_NO_LAZY_FETCH":"1"]
        job.executableURL = URL(fileURLWithPath: executable)
        job.arguments = args
        runner.start(job, input: spec.stdin, reply: reply)
    }

    // Never follow repository indirection or run project-supplied filters,
    // includes, filesystem monitors, external diff drivers or hooks.
    private func safeRepository(_ root: URL) -> Bool {
        let git = root.appendingPathComponent(".git", isDirectory: true)
        let config = git.appendingPathComponent("config")
        let fm = FileManager.default
        guard (try? fm.attributesOfItem(atPath: git.path)[.type] as? FileAttributeType) == .typeDirectory,
              (try? fm.attributesOfItem(atPath: config.path)[.type] as? FileAttributeType) == .typeRegular,
              let handle = try? FileHandle(forReadingFrom: config) else { return false }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 262145), data.count <= 262144,
              let text = String(data: data, encoding: .utf8), !text.contains("\\\n"),
              !fm.fileExists(atPath: git.appendingPathComponent("config.worktree").path) else { return false }
        return text.range(of: #"(?i)\[\s*(include|filter|diff|gpg|submodule|credential|alias|maintenance|gc|extensions|protocol|tar|pager)|\b(worktree|fsmonitor|hookspath|sshcommand|alternateRefsCommand|attributesfile|promisor)\s*="#,
                          options: .regularExpression) == nil
    }

    func cancel() { runner.cancel() }
}
