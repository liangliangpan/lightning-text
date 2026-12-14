import AppKit
import Security

/// Stage the new app beside the running copy so the helper can swap both atomically.
final class PreparedUpdate {
    private let target: URL
    private let fileNumber: UInt64
    private let directory: URL
    private let token = UUID()
    private var handedOff = false
    var candidate: URL { directory.appendingPathComponent("LightningText.app") }

    private init(target: URL) throws {
        self.target = target
        guard let id = try FileManager.default.attributesOfItem(atPath: target.path)[.systemFileNumber] as? NSNumber
        else { throw UpdateError.location }
        fileNumber = id.uint64Value
        directory = target.deletingLastPathComponent().appendingPathComponent(".LightningText-\(token.uuidString)")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
        } catch { throw UpdateError.location }
    }

    deinit {
        if !handedOff { try? FileManager.default.removeItem(at: directory) }
    }

    private static func run(_ executable: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw UpdateError.verification }
    }

    private static func signingTeam(_ app: URL) throws -> String? {
        var code: SecStaticCode?
        var info: CFDictionary?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let fields = info as? [String: Any] else { throw UpdateError.verification }
        return fields[kSecCodeInfoTeamIdentifier as String] as? String
    }

    private func validate(_ expected: AppVersion) throws {
        let resolved = candidate.resolvingSymlinksInPath()
        let executable = resolved.appendingPathComponent("Contents/MacOS/LightningText")
        guard let bundle = Bundle(url: candidate),
              bundle.bundleIdentifier == "com.local.lightningtext",
              bundle.executableURL?.resolvingSymlinksInPath().path == executable.path,
              FileManager.default.isExecutableFile(atPath: executable.path),
              bundle.infoDictionary?["CFBundleShortVersionString"] as? String == expected.version,
              bundle.infoDictionary?["CFBundleVersion"] as? String == String(expected.build)
        else { throw UpdateError.verification }
        let cpu = GitHubUpdate.architecture == "arm64" ? CPU_TYPE_ARM64 : CPU_TYPE_X86_64
        guard bundle.executableArchitectures?.contains(NSNumber(value: cpu)) == true,
              let min = bundle.infoDictionary?["LSMinimumSystemVersion"] as? String,
              Self.supports(min) else { throw UpdateError.incompatible }

        // Ad hoc releases rely on GitHub's HTTPS asset digest for provenance. Once
        // Developer ID signed, also require the current Apple signing team.
        var rule = #"identifier "com.local.lightningtext""#
        if let team = try Self.signingTeam(target) {
            rule += " and anchor apple generic and certificate leaf[subject.OU] = \"\(team)\""
        }
        try Self.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", "-R=" + rule, candidate.path])
    }

    private static func supports(_ minimum: String) -> Bool {
        let parts = minimum.split(separator: ".")
        let numbers = parts.compactMap { Int($0) }
        guard (1...3).contains(parts.count), parts.count == numbers.count else { return false }
        let os = OperatingSystemVersion(majorVersion: numbers[0], minorVersion: numbers.count > 1 ? numbers[1] : 0,
                                        patchVersion: numbers.count > 2 ? numbers[2] : 0)
        return ProcessInfo.processInfo.isOperatingSystemAtLeast(os)
    }

    static func prepare(image: URL, release: GitHubUpdate, target: URL) throws -> PreparedUpdate {
        guard release.newer(than: .current) else { throw UpdateError.release }
        try release.verify(image)
        try Task.checkCancellation()
        let update = try PreparedUpdate(target: target)
        let mount = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try run("/usr/bin/hdiutil", ["attach", image.path, "-readonly", "-nobrowse", "-noautoopen", "-mountpoint", mount.path])
        defer { try? run("/usr/bin/hdiutil", ["detach", mount.path]) }
        let source = mount.appendingPathComponent("LightningText.app")
        guard try source.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]).isDirectory == true,
              source.resolvingSymlinksInPath().path == mount.resolvingSymlinksInPath().appendingPathComponent("LightningText.app").path
        else { throw UpdateError.verification }
        try Task.checkCancellation()
        try FileManager.default.copyItem(at: source, to: update.candidate)
        try update.validate(release.version)
        try Task.checkCancellation()
        return update
    }

    /// Called only after every window has saved its recovery session.
    @MainActor func launchHelper() throws {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: "com.local.lightningtext")
        let path = target.resolvingSymlinksInPath().path
        let duplicate = running.contains {
            !$0.isTerminated && $0.processIdentifier != getpid() && $0.bundleURL?.resolvingSymlinksInPath().path == path
        }
        guard !duplicate,
              let id = try FileManager.default.attributesOfItem(atPath: target.path)[.systemFileNumber] as? NSNumber,
              id.uint64Value == fileNumber else { throw UpdateError.location }
        let helper = Process()
        helper.executableURL = target.appendingPathComponent("Contents/Helpers/LightningTextUpdate")
        helper.arguments = [String(getpid()), token.uuidString, String(fileNumber)]
        do { try helper.run() } catch { throw UpdateError.restart }
        handedOff = true
    }
}
