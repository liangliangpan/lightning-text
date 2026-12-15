import AppKit
import CryptoKit

// Run the native SFTP subsystem over private pipes in routine regressions.
// Integration runs can point at a disposable loopback sshd sharing this test directory.
enum SSHTest {
    @MainActor static func run() -> Int32 {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.mainMenu = MainMenu.build(appName: "LightningText")
        SyntaxRegistry.register(DefaultSyntaxes.all)
        let board = NSPasteboard.withUniqueName()
        let controller = MainWindowController(pasteboard: board)
        controller.showWindow(nil)
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { controller.disconnectSSH(); board.releaseGlobally(); try? fm.removeItem(at: root) }
        var passed = 0
        func check(_ value: Bool, _ label: String) throws {
            guard value else { throw FileActionError(label) }
            passed += 1
        }
        func wait(_ ready: () -> Bool) -> Bool {
            let limit = Date().addingTimeInterval(12)
            while !ready() && Date() < limit { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
            return ready()
        }
        do {
            try check((try? SSHProfile("-V")) == nil && (try? SSHProfile("me@host", port: "65536")) == nil &&
                      (try? SSHProfile("me@host x")) == nil, "invalid endpoints")
            try check(SFTP.validName("a $'中文 #%.txt") && !SFTP.validName("../x") &&
                      !SFTP.validName("..") && !SFTP.validName(""), "names")
            let config = ProcessInfo.processInfo.environment["LT_TEST_SSH_CONFIG"]
            // A supplied loopback config owns its user and port. Exercise the
            // percent-encoded profile label with the local SFTP fixture.
            let profile = try config == nil ? SSHProfile("dev@test-lightning", port: "2222") : SSHProfile("test-lightning")
            let session = SSHSession(profile) { job in
                if let config { job.arguments = ["-F", config] + (job.arguments ?? []) }
                else {
                    job.executableURL = URL(fileURLWithPath: "/usr/libexec/sftp-server")
                    job.arguments = ["-d",root.path]
                }
            }
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            let name = "a $'中文 #%.swift"
            let source = root.appendingPathComponent(name)
            let log = root.appendingPathComponent("events.log")
            let sub = root.appendingPathComponent("new", isDirectory: true)
            try fm.createDirectory(at: sub, withIntermediateDirectories: true)
            try fm.createSymbolicLink(at: root.appendingPathComponent("link"), withDestinationURL: source)
            try Data("let a = 1\r\n".utf8).write(to: source)
            try fm.setAttributes([.posixPermissions: 0o640], ofItemAtPath: source.path)
            let line = String(repeating: "a", count: 127) + "\n"
            try Data((String(repeating: line, count: 60_000) + "WARN 中文").utf8).write(to: log)
            let history = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            defer { try? fm.removeItem(at: history) }
            let store = SSHConnections(url: history.appendingPathComponent("SSHConnections.json"))
            let manager = SSHManager(store: store)
            guard let window = controller.window else { return 1 }
            window.beginSheet(manager)
            try check(manager.entries.isEmpty && window.attachedSheet === manager, "empty manager sheet")
            manager.host.stringValue = "user:password@example.com"
            manager.saveEntry()
            try check(try store.load().isEmpty, "reject inline credentials")
            manager.host.stringValue = "dev@build"
            manager.path.stringValue = "/srv/site/"
            manager.alias.stringValue = "Web server"
            manager.pin.state = .on
            manager.saveEntry()
            manager.saveEntry()
            let pinned = try store.load()
            try check(pinned.count == 1 && pinned.first?.path == "/srv/site" && pinned.first?.pinned == true, "pin and deduplicate")
            manager.create()
            manager.host.stringValue = "dev@build"
            manager.path.stringValue = "/var/log"
            manager.saveEntry()
            try check(manager.entries.count == 2 && manager.entries[0].name == "Web server", "independent folders and pin order")
            if let path = ProcessInfo.processInfo.environment["LT_SSH_PREVIEW"] {
                RunLoop.main.run(until: Date().addingTimeInterval(0.32))
                Preview.snapshot(window: manager, to: path, suffix: "")
            }
            manager.removeEntry()
            try check(try store.load() == pinned, "forget only selected folder")
            let modeBits = try fm.attributesOfItem(atPath: store.url.path)[.posixPermissions] as? Int
            try check(modeBits == 0o600, "private SSH profile file")
            var reconnect: SSHConnection?
            manager.onConnect = { _, item in reconnect = item }
            manager.reconnect(row: 0)
            try check(reconnect == pinned.first && wait { window.attachedSheet == nil }, "quick reconnect")
            for i in 0..<14 { try store.update(SSHConnection(profile, path: "/tmp/\(i)")) }
            try check(try store.load().count == 13 && store.load().first == pinned.first, "twelve recent entries plus pinned")
            let entry = try SSHConnection(profile, path: root.path)
            controller.open(urls: [root])
            controller.connectSSH(session, path: root.path, remember: entry, store: store)
            try check(wait { controller.sshFolder != nil }, "connect")
            try check(try store.load()[1] == entry, "successful connection recorded")
            guard let folder = controller.sshFolder, let files = folder.children[folder.root],
                  let url = files.first(where: { $0.lastPathComponent == name }),
                  let dir = files.first(where: { $0.hasDirectoryPath }),
                  let tail = files.first(where: { $0.pathExtension == "log" }) else { return 1 }
            try check(files.count == 3 && folder.children.count == 1 && folder.children[dir] == nil,
                      "lazy list and no symlink traversal")
            controller.sidebarAction(.closeFolder, at: root)
            try check(controller.projectRoot == nil && controller.sshFolder === folder &&
                      controller.sidebar.list.ssh === folder, "closing local folder keeps SSH connected")
            folder.toggle(dir)
            try check(wait { folder.children[dir]?.isEmpty == true }, "expand")
            folder.toggle(dir)
            try check(!folder.expanded.contains(dir), "collapse")
            let link = ConsoleDiagnostic(path: name, location: SourceLocation(line: 1, column: 5), range: .init())
            let console = ConsolePanel(owner: controller)
            console.openDiagnostic(link, target: .remote(try SSHProfile("other-host"), folder.root.path))
            let outside = ConsoleDiagnostic(path: "../outside.swift", location: link.location, range: .init())
            console.openDiagnostic(outside, target: .remote(session.profile, folder.root.path))
            try check(folder.opening.isEmpty && controller.activeDocument.remote == nil, "refuse wrong host and paths above root")
            console.openDiagnostic(link, target: .remote(session.profile, folder.root.path))
            try check(wait { controller.activeDocument.remote?.url == url }, "open")
            let doc = controller.activeDocument
            try check(doc.selections.primary == .caret(4), "remote Console jump")
            try check(doc.url == nil && doc.syntax.name == "Swift" && !doc.isDirty, "remote text tab")
            controller.sidebarAction(.open, at: url)
            try check(controller.tabs.filter { $0.document.remote != nil }.count == 1, "no duplicate tabs")
            controller.activeEditorForPreview.insertText("// edit\n", replacementRange: NSRange(location: 0, length: 0))
            let snapshot = try controller.snapshot()
            try check(snapshot.entries.contains { $0.path == nil && $0.draft != nil }, "unbound draft")
            let roundTrip = try JSONDecoder().decode(EditorSession.self, from: JSONEncoder().encode(snapshot))
            let draft = try roundTrip.entries.first(where: { $0.origin != nil })?.restore()
            try check(draft?.remote?.url == url && draft?.remote?.digest == doc.remote?.digest && draft?.isDirty == true,
                      "offline recovery preserves SSH origin and conflict baseline")
            controller.saveDocument(nil)
            try check(doc.savingRemote && NSApp.modalWindow == nil, "background save")
            doc.insertText("pending")
            try check(wait { !doc.savingRemote } && doc.isDirty, "later edits remain unsaved")
            doc.undoLast()
            try check(!doc.isDirty && (try? Data(contentsOf: source)) == Data("// edit\r\nlet a = 1\r\n".utf8), "save CRLF")
            let mode = try fm.attributesOfItem(atPath: source.path)[.posixPermissions] as? Int
            try check(mode == 0o640, "mode preserved")
            controller.toggleLogMonitor(nil)
            try check(wait { controller.activeLogMonitor?.rows.count == 2 }, "monitor from active remote tab")
            controller.toggleLogMonitor(nil)
            try check(controller.activeLogMonitor == nil, "stop monitor")
            let external = Data("// EDIT\r\nlet a = 1\r\n".utf8)
            try external.write(to: source)
            guard let file = doc.remote else { return 1 }
            let rejected = (try? session.sync { try $0.save(Data(), to: url, expecting: file.digest) }) == nil
            try check(rejected && (try? Data(contentsOf: source)) == external, "same-size external change")
            let created = dir.appendingPathComponent("space a")
            let moved = dir.appendingPathComponent("space b")
            let payload = Data(repeating: 83, count: 1_300_001)
            try session.sync { ssh in
                try ssh.create(created)
                try check((try? ssh.create(created)) == nil, "exclusive create")
                try ssh.save(payload, to: created, expecting: Data(SHA256.hash(data: Data())))
                try check(try ssh.load(created) == payload, "pipelined round trip")
                try ssh.rename(created, to: moved)
                try check((try? ssh.remove(dir)) == nil, "non-empty folder protected")
                try ssh.remove(moved)
                try ssh.remove(dir)
                try ssh.create(dir)
                try check(try ssh.list(dir).isEmpty, "create and delete")
            }
            let local = root.appendingPathComponent("upload # % 中文", isDirectory: true)
            let nest = local.appendingPathComponent("deep", isDirectory: true)
            let size = min(512,max(2,Int(ProcessInfo.processInfo.environment["LT_TEST_UPLOAD_MIB"] ?? "") ?? 2))
            let big = local.appendingPathComponent("payload.bin")
            try fm.createDirectory(at: nest.appendingPathComponent("empty"), withIntermediateDirectories: true)
            try Data().write(to: nest.appendingPathComponent(".zero"))
            try external.write(to: nest.appendingPathComponent("a.txt"))
            try fm.createSymbolicLink(at: local.appendingPathComponent("skipped"), withDestinationURL: source)
            try Data().write(to: big)
            let chunk = Data(repeating: 99, count: 1048576)
            let handle = try FileHandle(forWritingTo: big)
            for _ in 0..<size { try handle.write(contentsOf: chunk) }
            try handle.close()
            let interrupted = FolderUpload()
            do {
                _ = try interrupted.run(local, into: dir, session: session) { if $0.sent > 0 { interrupted.cancel() } }
                throw FileActionError("cancel ignored")
            } catch is CancellationError {}
            try check(try fm.contentsOfDirectory(atPath: sub.path).isEmpty, "cancel removes only staging files")
            if size >= 256 {
                controller.uploadFolder(local, to: dir, folder: folder)
                try check(wait { controller.statusBar.uploadFraction > 0 && controller.statusBar.uploadFraction < 1 }, "byte count visible")
                controller.statusBar.cancelUploadButton?.performClick(nil)
                try check(wait { controller.upload == nil } && (try? fm.contentsOfDirectory(atPath: sub.path))?.isEmpty == true,
                          "cancel button cleans staged content")
            }
            let uploadStart = ProcessInfo.processInfo.systemUptime
            controller.uploadFolder(local, to: dir, folder: folder)
            try check(controller.statusBar.cancelUploadButton?.isEnabled == true, "cancel control")
            var browsed = false, heartbeats = 0, maxGap = 0.0, concurrent = false
            var previous = uploadStart
            session.submit({ try $0.list(folder.root) }) { reply in
                browsed = (try? reply.get())?.isEmpty == false
                concurrent = controller.upload != nil
            }
            let deadline = Date().addingTimeInterval(45)
            while controller.upload != nil && Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
                let now = ProcessInfo.processInfo.systemUptime
                maxGap = max(maxGap, now-previous)
                previous = now
                heartbeats += 1
            }
            print("upload MiB",size,"ms",(previous-uploadStart)*1000,"ticks",heartbeats,"maxGap",maxGap*1000,"browsed",browsed,"concurrent",concurrent)
            let uploaded = sub.appendingPathComponent(local.lastPathComponent)
            try check(controller.statusBar.cancelUploadButton == nil && wait { browsed && folder.loading.isEmpty },
                      "transfer finished and browser stays connected")
            try check(try Data(contentsOf: uploaded.appendingPathComponent("deep/a.txt")) == external &&
                      fm.fileExists(atPath: uploaded.appendingPathComponent("deep/empty").path) &&
                      fm.fileExists(atPath: uploaded.appendingPathComponent("deep/.zero").path) &&
                      !fm.fileExists(atPath: uploaded.appendingPathComponent("skipped").path), "nested, hidden, empty and link")
            let remote = try FileHandle(forReadingFrom: uploaded.appendingPathComponent("payload.bin"))
            try check(try remote.seekToEnd() == UInt64(size)*1048576, "streamed size")
            try remote.seek(toOffset: UInt64(size-1)*1048576)
            try check(try remote.read(upToCount: 1048576) == chunk, "streamed data")
            try remote.close()
            let collision = try? FolderUpload().run(local, into: dir, session: session) { _ in }
            try check(collision == nil && (try? fm.contentsOfDirectory(atPath: sub.path))?.count == 1, "no overwrite or partial folder")
            let start = ProcessInfo.processInfo.systemUptime
            controller.sidebarAction(.monitorTail, at: tail)
            guard let view = controller.dataWindows.values.first as? LogWindow else { return 1 }
            try check(wait { view.rows.last?.text == "WARN 中文" } && view.rows.count == 50000 &&
                      view.initialRead < 7_000_000 && controller.activeDocument === doc, "remote bounded tail")
            print("remote tail", view.initialRead, view.rows.count, (ProcessInfo.processInfo.systemUptime-start)*1000)
            view.filter.stringValue = "warn"; view.rebuild()
            try check(wait { view.rows.count == 1 }, "filter")
            let writer = try FileHandle(forWritingTo: log)
            try writer.seekToEnd()
            try writer.write(contentsOf: Data(" ok\nwarn 2\n".utf8))
            try writer.close()
            try check(wait { view.rows.count == 2 && view.rows[0].text == "WARN 中文 ok" }, "append")
            view.inspect(1)
            try check(wait { view.contextPopover?.isShown == true }, "remote context")
            view.contextPopover?.close()
            view.follow.state = .off; view.rebuild()
            try Data("WARN 3\n".utf8).write(to: log)
            try check(!view.monitoring && wait { view.rows.count == 2 }, "pause")
            view.follow.state = .on; view.rebuild()
            try check(wait { view.rows.last?.text == "WARN 3" }, "resume")
            try Data().write(to: log)
            try check(wait { view.rows.isEmpty && view.fileSize == 0 }, "truncate")
            try Data("WARN rotated\n".utf8).write(to: log, options: .atomic)
            try check(wait { view.rows.last?.text == "WARN rotated" }, "rotation")
            controller.disconnectSSH()
            try check(!view.monitoring && controller.sshFolder == nil && controller.activeDocument === doc,
                      "disconnect keeps edits and closes monitors")
            print("SSH \(passed) checks, 0 failures")
            return 0
        } catch { print("SSH FAIL", passed, error); return 1 }
    }
}
