import AppKit

enum UpdateTest {
    @MainActor static func run() -> Int32 {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        var checks = 0, failed = 0
        func check(_ ok: Bool, _ name: String) {
            checks += 1
            if !ok { failed += 1; print("update FAIL \(name)") }
        }
        let version = AppVersion.current
        let arch = GitHubUpdate.architecture
        let hash = "sha256:" + String(repeating: "a", count: 64)
        func asset(_ suffix: String, arch: String = GitHubUpdate.architecture) -> [String: Any] {
            let name = "LightningText-\(version.version)\(suffix)-macOS-\(arch).dmg"
            let url = "https://github.com/\(GitHubUpdate.repository)/releases/download/v\(version.version)/\(name)"
            return ["name": name, "size": 1234, "browser_download_url": url, "digest": hash]
        }
        func parse(_ files: [[String: Any]], beta: Bool = false) -> GitHubUpdate? {
            let input: [String: Any] = ["tag_name": "v" + version.version, "assets": files, "draft": false, "prerelease": beta]
            return try? GitHubUpdate.parse(JSONSerialization.data(withJSONObject: input))
        }
        let next = asset("-build\(version.build + 1)")
        let old = asset("")
        let other = asset("-build9999", arch: arch == "arm64" ? "x86_64" : "arm64")
        guard let offer = parse([next, old, other]), let existing = parse([asset("-build\(version.build)")]) else { return 1 }
        check(offer.newer(than: version) && offer.version.build == version.build + 1, "new build of same release and correct CPU")
        check(!existing.newer(than: version), "no upgrade to same build")
        if version.version == "1.0" {
            check(parse([old])?.newer(than: version) == false, "do not downgrade to legacy build")
        }
        check(!offer.newer(than: .init(version: "99.0", build: 1)), "no downgrade across versions")
        check(parse([other]) == nil && parse([next], beta: true) == nil, "wrong CPU and pre-release")
        var invalid = next
        invalid["browser_download_url"] = "https://example.org/update.dmg"
        check(parse([invalid]) == nil, "foreign download")
        invalid = next
        invalid["digest"] = nil
        check(parse([invalid]) == nil, "no digest")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        do {
            try Data(repeating: 1, count: offer.bytes).write(to: file)
            try offer.verify(file)
            check(false, "digest mismatch")
        } catch UpdateError.download { check(true, "digest mismatch") }
        catch { check(false, "unexpected file error") }

        let menu = MainMenu.build(appName: "LightningText")
        let action = #selector(NSApplication.checkForLightningTextUpdates(_:))
        let entry = menu.items.first?.submenu?.items.first { $0.action == action }
        check(entry?.target === app, "manual check command")
        var requests = 0
        let panel = UpdateWindow {
            requests += 1
            if requests == 1 { throw UpdateError.service(403) }
            return requests == 2 ? offer : existing
        }
        func status(_ title: String) -> Bool {
            panel.window?.contentView?.subviews.contains { ($0 as? NSTextField)?.stringValue == title } == true
        }
        func button(_ label: String) -> NSButton? {
            panel.window?.contentView?.subviews.compactMap { $0 as? NSButton }.first { $0.title == label && !$0.isHidden }
        }
        func wait(_ title: String) -> Bool {
            let end = Date().addingTimeInterval(3)
            while !status(title), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
            return status(title)
        }
        check(requests == 0, "no automatic check")
        panel.start()
        check(status("Checking for updates…"), "checking status is synchronous")
        check(wait("Update failed") && button("Try Again") != nil, "failure and retry")
        button("Try Again")?.performClick(nil)
        check(wait("An update is available") && button("Update and Restart") != nil, "manual install offered")
        panel.start()
        check(wait("You’re up to date") && button("Update and Restart") == nil, "current version")
        panel.close()
        var cancelled = false
        let slow = UpdateWindow {
            do { try await Task.sleep(nanoseconds: 2_000_000_000) }
            catch { cancelled = true; throw error }
            return offer
        }
        slow.start()
        slow.close()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        check(cancelled && slow.window?.isVisible == false, "close cancels check")
        print("updates \(checks) checks, \(failed) failures")
        return failed == 0 ? 0 : 1
    }
}
