import AppKit

enum RecoveryTest {
    static func run() -> Int32 {
        NSApplication.shared.setActivationPolicy(.accessory)
        SyntaxRegistry.register(DefaultSyntaxes.all)
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let session = directory.appendingPathComponent("Recovery/session.json")
        let file = directory.appendingPathComponent("note.txt")
        var checks = 0, failures = 0
        func check(_ ok: Bool, _ name: String) {
            checks += 1
            if !ok { failures += 1; print("recovery FAIL \(name)") }
        }
        func answer(_ result: NSApplication.ModalResponse, _ action: () -> Void) {
            var shown = false
            let timer = Timer(timeInterval: 0.05, repeats: true) { timer in
                guard NSApp.modalWindow != nil else { return }
                timer.invalidate()
                shown = true
                NSApp.stopModal(withCode: result)
            }
            RunLoop.main.add(timer, forMode: .modalPanel)
            action()
            timer.invalidate()
            check(shown, "conflict alert shown")
        }
        do {
            if let path = ProcessInfo.processInfo.environment["LT_TEST_CRASH_SESSION"] {
                // The parent ends this isolated process without a quit callback.
                let location = URL(fileURLWithPath: path)
                let editor = MainWindowController()
                editor.enableRecovery(at: location)
                editor.open(urls: [location.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("note.txt")])
                editor.activeDocument.insertPastedText("local ")
                editor.documentDidChangeText(editor.activeDocument)
                editor.newDocument()
                editor.activeDocument.insertPastedText("草稿😀")
                editor.activeDocument.selections.setPrimary(Selection(0, 2))
                editor.documentDidChangeText(editor.activeDocument)
                withExtendedLifetime(editor) { RunLoop.main.run(until: Date().addingTimeInterval(15)) }
                return 1
            }
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: directory) }
            try Data("original".utf8).write(to: file)
            let child = Process()
            child.executableURL = Bundle.main.executableURL
            child.arguments = ["--recoverytest"]
            var environment = ProcessInfo.processInfo.environment
            environment["LT_TEST_CRASH_SESSION"] = session.path
            child.environment = environment
            try child.run()
            let deadline = Date().addingTimeInterval(10)
            while !fm.fileExists(atPath: session.path) && child.isRunning && Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            }
            if child.isRunning { child.terminate() }
            child.waitUntilExit()
            check(child.terminationReason == .uncaughtSignal, "abrupt child exit")
            check(try Data(contentsOf: file) == Data("original".utf8), "checkpoint leaves source alone")
            let permissions = try fm.attributesOfItem(atPath: session.path)[.posixPermissions] as? NSNumber
            check(permissions?.intValue == 0o600, "private recovery file")
            let periodic = directory.appendingPathComponent("periodic.json")
            let store = RecoveryStore(url: periodic)
            var state = try EditorSession.read(from: session)
            try store.flush(state)
            let baseline = DiskStamp(periodic)
            try store.flush(state)
            try RecoveryStore(url: periodic).flush(state)
            check(DiskStamp(periodic) == baseline, "unchanged flush and restart skip disk writes")
            var captured = 0
            let started = Date()
            for _ in 0..<12 {
                store.schedule(snapshot: {
                    captured += 1
                    return state
                }, onError: { _ in check(false, "periodic snapshot error") })
            }
            RunLoop.main.run(until: started.addingTimeInterval(1.5))
            check(captured == 0, "no early recovery at one second")
            RunLoop.main.run(until: started.addingTimeInterval(2.3))
            check(captured == 1 && DiskStamp(periodic) == baseline, "two seconds coalesces events and skips unchanged data")
            state.active = 0
            try store.flush(state)
            check(try EditorSession.read(from: periodic).active == 0 && DiskStamp(periodic) != baseline,
                  "session metadata changes are persisted")
            try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: periodic.path)
            try RecoveryStore(url: periodic).flush(state)
            let repaired = try fm.attributesOfItem(atPath: periodic.path)[.posixPermissions] as? NSNumber
            check(repaired?.intValue == 0o600, "replace an existing non-private checkpoint")
            let blocked = directory.appendingPathComponent("blocked")
            try fm.createDirectory(at: blocked, withIntermediateDirectories: false)
            do {
                try RecoveryStore(url: blocked).flush(state)
                check(false, "reject a directory as a checkpoint")
            } catch {
                let names = try fm.contentsOfDirectory(atPath: directory.path)
                check(names.contains("blocked") && !names.contains { $0.hasPrefix(".recovery-") },
                      "failed replacement preserves destination and removes staging file")
            }
            try fm.removeItem(at: periodic)
            try store.flush(state)
            check(fm.fileExists(atPath: periodic.path), "missing recovery file is recreated")
            try Data("other app".utf8).write(to: file, options: .atomic)
            let win = MainWindowController()
            win.enableRecovery(at: session)
            try win.restoreSession(from: session)
            check(win.tabs.count == 2 && win.activeDocument.url == nil && win.activeDocument.isDirty,
                  "recover untitled tab and active index")
            check(win.activeDocument.lineText(0) == "草稿😀" && win.activeDocument.selections.primary == Selection(0, 2),
                  "recover Unicode text and selection")
            answer(.alertThirdButtonReturn) { win.closeTab() }
            check(try EditorSession.read(from: session).entries.count == 1, "discarded draft stays closed")
            check(win.activeDocument.lineText(0) == "local original" && win.activeDocument.isDirty, "restore modified file")
            answer(.alertFirstButtonReturn) { win.checkExternalChanges() }
            answer(.alertFirstButtonReturn) { win.saveDocument(nil) }
            check(try Data(contentsOf: file) == Data("other app".utf8) && win.activeDocument.isDirty, "keep and cancel protect both versions")
            answer(.alertThirdButtonReturn) { win.saveDocument(nil) }
            check(try Data(contentsOf: file) == Data("local original".utf8) && !win.activeDocument.isDirty, "explicit overwrite")
            check(try EditorSession.read(from: session).entries.first?.draft == nil, "save drops recovery content")
            try Data("new".utf8).write(to: file, options: .atomic)
            win.checkExternalChanges()
            check(win.activeDocument.lineText(0) == "new" && !win.activeDocument.isDirty, "reload clean document")
            win.activeDocument.insertPastedText("replace me")
            try Data("latest".utf8).write(to: file, options: .atomic)
            answer(.alertThirdButtonReturn) { win.checkExternalChanges() }
            check(win.activeDocument.lineText(0) == "latest" && !win.activeDocument.isDirty, "explicit reload of dirty tab")
            try fm.removeItem(at: file)
            answer(.alertFirstButtonReturn) { win.checkExternalChanges() }
            check(win.activeDocument.isDirty, "deleted file can be recovered")
            do { try win.activeDocument.save(); check(false, "deleted file recreated silently") }
            catch DiskVersion.Change.missing { check(!fm.fileExists(atPath: file.path), "protect deletion") }
            let copy = directory.appendingPathComponent("copy.txt")
            try win.activeDocument.save(to: copy)
            check(try Data(contentsOf: copy) == Data("latest".utf8), "save as preserves local copy")

            let gbk = Data([0xD6, 0xD0, 0xCE, 0xC4, 13, 10])
            try gbk.write(to: file)
            let chinese = try Document.load(url: file)
            check(chinese.encoding == Document.gb18030 && chinese.lineText(0) == "中文", "detect GBK")
            chinese.insertPastedText("中文")
            try chinese.save()
            check(try Data(contentsOf: file) == gbk.prefix(4) + gbk, "GBK edits preserve bytes and CRLF")
            let latin = try Document.load(url: file, encoding: .isoLatin1)
            check(latin.lineText(0) == "ÖÐÎÄÖÐÎÄ", "manual Latin-1 override")
            let menu = MainMenu.build(appName: "LightningText")
            let encodingMenu = menu.items.compactMap(\.submenu).first { $0.title == "File" }?
                .item(withTitle: "Reopen with Encoding")?.submenu
            let menuController = MainWindowController()
            menuController.open(urls: [file])
            if let western = encodingMenu?.item(withTitle: "Western (ISO 8859-1)"),
               let chineseItem = encodingMenu?.item(withTitle: "Chinese (GB18030 / GBK)") {
                menuController.reopenWithEncoding(western)
                check(menuController.activeDocument.encoding == .isoLatin1, "reopen from encoding menu")
                menuController.reopenWithEncoding(chineseItem)
                check(menuController.activeDocument.lineText(0) == "中文中文", "recover GBK from encoding menu")
                menuController.activeDocument.insertPastedText("local ")
                menuController.reopenWithEncoding(western)
                check(!menuController.validateMenuItem(western) && menuController.activeDocument.isDirty,
                      "encoding menu cannot discard unsaved edits")
            } else { check(false, "encoding menu exists") }
            let extended = "中文𠀀"
            try extended.data(using: Document.gb18030)!.write(to: file)
            check(try Document.load(url: file).lineText(0) == extended, "four-byte GB18030")
            let hex = try Document.load(url: file, asHex: true)
            hex.binary?.write(Data([0x42]))
            let originalDate = try fm.attributesOfItem(atPath: file.path)[.modificationDate] as! Date
            try Data(repeating: 65, count: hex.binary!.data.count).write(to: file)
            try fm.setAttributes([.modificationDate: originalDate], ofItemAtPath: file.path)
            do { try hex.save(); check(false, "same-size external change overwritten") }
            catch DiskVersion.Change.modified { check(hex.isDirty, "hex save verifies bytes even with matching timestamp") }

            let target = directory.appendingPathComponent("target.txt")
            let link = directory.appendingPathComponent("pointer.txt")
            try Data("old".utf8).write(to: target)
            try fm.createSymbolicLink(atPath: link.path, withDestinationPath: target.lastPathComponent)
            let linked = try Document.load(url: link)
            linked.insertPastedText("new-")
            try linked.save()
            check(try Data(contentsOf: target) == Data("new-old".utf8) && linked.url == link && !linked.isDirty,
                  "saving a relative link writes its target and keeps the tab URL")
            check((try? fm.destinationOfSymbolicLink(atPath: link.path)) == target.lastPathComponent, "preserve symlink")
            linked.insertPastedText("more")
            try Data("external".utf8).write(to: target, options: .atomic)
            do { try linked.save(); check(false, "symlink target changed externally") }
            catch DiskVersion.Change.modified { check(linked.isDirty, "protect linked file against external changes") }
            try linked.save(to: link, overwriteExternalChanges: true)
            check(try Data(contentsOf: target) == linked.encodedText(), "confirmed overwrite still follows the link")
            linked.insertPastedText("unsaved")
            guard let draft = try linked.draft() else { return 1 }
            let restoredLink = try Document(draft: draft, url: link, preferred: nil)
            let other = directory.appendingPathComponent("other.txt")
            try fm.copyItem(at: target, to: other)
            try fm.removeItem(at: link)
            try fm.createSymbolicLink(at: link, withDestinationURL: other)
            check(restoredLink.externalChange(beforeSaving: true) == .modified, "recovered draft remembers its original target")
            do { try linked.save(); check(false, "link silently redirected to equal-content file") }
            catch DiskVersion.Change.modified { check(linked.isDirty, "detect retargeting even when contents match") }
            try fm.removeItem(at: other)
            do { try linked.save(to: link, overwriteExternalChanges: true); check(false, "replaced dangling link") }
            catch {
                check(linked.isDirty && (try? fm.destinationOfSymbolicLink(atPath: link.path)) == other.path,
                      "failed save keeps draft and dangling link intact")
            }
            try fm.createSymbolicLink(at: other, withDestinationURL: target)
            let linkedHex = try Document.load(url: link, asHex: true)
            linkedHex.binary?.write(Data([0x41]))
            try linkedHex.save()
            check(try Data(contentsOf: target).first == 0x41 && fm.destinationOfSymbolicLink(atPath: link.path) == other.path &&
                  fm.destinationOfSymbolicLink(atPath: other.path) == target.path, "hex edit follows a chain of links")
        } catch {
            print("recovery FAIL \(error)")
            return 1
        }
        print("recovery: \(checks - failures)/\(checks) passed")
        return failures == 0 ? 0 : 1
    }
}
