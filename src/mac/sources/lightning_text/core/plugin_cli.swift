import Foundation
import CryptoKit

/// A native user choice. A manifest can supply a basename, never a path,
/// an environment, a working directory or a stored approval.
struct CLIProgram: Codable, Equatable {
    let path: String
    let target: String
    private let identity: String

    static var searchPath: [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let current = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        let extra = ["/opt/homebrew/bin", "/usr/local/bin", home + "/.local/bin", home + "/bin",
                     home + "/.cargo/bin", home + "/go/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        var seen = Set<String>()
        return (current + extra).filter { $0.hasPrefix("/") && seen.insert($0).inserted }
    }

    static func find(_ name: String) -> Self? {
        for directory in searchPath {
            let url = URL(fileURLWithPath: directory, isDirectory: true).appendingPathComponent(name)
            if let result = Self(name: name, url: url) { return result }
        }
        return nil
    }

    init?(name: String, url: URL) {
        guard url.isFileURL, name == url.lastPathComponent, PluginCommand.allowsProgram(name),
              !url.path.contains("\0"), url.path.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        path = url.standardizedFileURL.path
        let resolved = url.resolvingSymlinksInPath()
        target = resolved.path
        guard PluginCommand.allowsProgram(resolved.lastPathComponent),
              target.rangeOfCharacter(from: .controlCharacters) == nil,
              FileManager.default.isExecutableFile(atPath: target) else { return nil }
        var s = stat()
        guard lstat(target, &s) == 0, (s.st_mode & S_IFMT) == S_IFREG, (s.st_mode & (S_ISUID | S_ISGID)) == 0
        else { return nil }
        identity = "\(s.st_dev):\(s.st_ino):\(s.st_size):\(s.st_ctimespec.tv_sec):\(s.st_ctimespec.tv_nsec)"
    }

    func unchanged(_ name: String) -> Bool {
        Self(name: name, url: URL(fileURLWithPath: path)) == self
    }

    func approval(for name: String) throws -> CLIApproval {
        guard unchanged(name) else { throw PluginError.unsafe }
        let file = try FileHandle(forReadingFrom: URL(fileURLWithPath: target))
        defer { try? file.close() }
        var hash = SHA256()
        while let block = try file.read(upToCount: 256 * 1024), !block.isEmpty { hash.update(data: block) }
        guard unchanged(name) else { throw PluginError.unsafe }
        return CLIApproval(program: self, digest: Data(hash.finalize()))
    }
}

struct CLIApproval: Codable, Equatable {
    let program: CLIProgram
    let digest: Data

    func launch(name: String, arguments: [String], input: String, project: URL?,
                runner: PluginProcess, reply: @escaping ([String: Any]) -> Void) {
        // Hashing and process creation stay off the main thread, including
        // for multi-megabyte standalone executables.
        DispatchQueue.global(qos: .userInitiated).async {
            guard (try? program.approval(for: name)) == self else { reply(["error":"CLI_CHANGED"]); return }
            let job = Process()
            job.executableURL = URL(fileURLWithPath: program.target)
            job.arguments = arguments
            job.currentDirectoryURL = project ?? FileManager.default.temporaryDirectory
            var environment = ProcessInfo.processInfo.environment
            environment["PATH"] = CLIProgram.searchPath.joined(separator: ":")
            environment["PWD"] = job.currentDirectoryURL?.path
            job.environment = environment
            runner.start(job, input: input, reply: reply)
        }
    }
}
