import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private(set) var editors: [MainWindowController] = []
    private weak var lastEditor: MainWindowController?
    private var lastClosedFrame: String?
    private var pendingFiles: [URL] = []
    var primarySession = MainWindowController.sessionURL
    private var otherSessions: URL {
        primarySession.deletingLastPathComponent().appendingPathComponent("windows", isDirectory: true)
    }
    private var focusedEditor: MainWindowController? {
        (NSApp.keyWindow?.windowController as? MainWindowController) ?? lastEditor ?? editors.last
    }

    func sessionFiles() -> [URL] {
        let fm = FileManager.default
        let others = (try? fm.contentsOfDirectory(at: otherSessions, includingPropertiesForKeys: nil))?
            .filter { $0.pathExtension == "json" && UUID(uuidString: $0.deletingPathExtension().lastPathComponent) != nil }
            .sorted { $0.path < $1.path } ?? []
        return others.isEmpty || fm.fileExists(atPath: primarySession.path) ? [primarySession] + others : others
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = MainMenu.build(appName: "LightningText")
        SyntaxRegistry.register(DefaultSyntaxes.all)
        EditorSettings.writeDefaultFileIfNeeded()
        SettingsStore.shared.startWatching()

        for source in sessionFiles() {
            guard createEditor(restoring: source) != nil else { return }
        }
        AIWorkspace.resumeIfRequested()
        let paths = CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("-") }
        if !pendingFiles.isEmpty {
            focusedEditor?.open(urls: pendingFiles)
            pendingFiles.removeAll()
        } else if !paths.isEmpty {
            focusedEditor?.open(urls: paths.map {
                URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath)
            })
        }
    }

    @discardableResult func createEditor(restoring source: URL? = nil) -> MainWindowController? {
        let previous = focusedEditor?.window
        let controller = MainWindowController()
        controller.editorOwner = self
        if source == nil, let frame = lastClosedFrame {
            controller.window?.setFrame(from: frame)
            lastClosedFrame = nil
        } else if let previous {
            let origin = NSPoint(x: previous.frame.minX + 24, y: previous.frame.maxY - 24)
            controller.window?.cascadeTopLeft(from: origin)
        }
        let recovery = source ?? (editors.isEmpty ? primarySession :
            otherSessions.appendingPathComponent(UUID().uuidString + ".json"))
        let manager = FileManager.default
        if let source, manager.fileExists(atPath: source.path) {
            do {
                try controller.restoreSession(from: source)
            } catch {
                let backup = source.deletingLastPathComponent().appendingPathComponent("unreadable-\(UUID().uuidString).json")
                do { try manager.moveItem(at: source, to: backup) }
                catch {
                    NSApp.presentError(error)
                    NSApp.terminate(nil)
                    return nil
                }
                let alert = NSAlert()
                alert.messageText = L("Could not restore the last session.")
                alert.informativeText = "The original recovery data was preserved at \(backup.path)."
                alert.runModal()
            }
        }
        editors.append(controller)
        controller.enableRecovery(at: recovery)
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
        controller.startWatchingFiles()
        didFocus(controller)
        return controller
    }

    func didFocus(_ controller: MainWindowController) {
        lastEditor = controller
        controller.bindRecentMenu()
    }

    func didClose(_ controller: MainWindowController) {
        // Closing one of several windows discards its tabs. Keep only its frame.
        lastClosedFrame = controller.restorableFrame
        editors.removeAll { $0 === controller }
        if lastEditor === controller { lastEditor = editors.last }
        lastEditor?.bindRecentMenu()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        focusedEditor?.checkExternalChanges()
    }

    func application(_ sender: NSApplication, openFiles filenames: [String]) {
        let urls = filenames.map { URL(fileURLWithPath: $0) }
        if let controller = focusedEditor {
            controller.showWindow(nil)
            controller.open(urls: urls)
        } else {
            pendingFiles.append(contentsOf: urls)
        }
        sender.reply(toOpenOrPrint: .success)
    }

    var pendingUpdate: PreparedUpdate?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard editors.allSatisfy({ $0.console?.confirmEnding() != false }) else {
            pendingUpdate = nil
            return .terminateCancel
        }
        if let update = pendingUpdate {
            pendingUpdate = nil
            do {
                guard !editors.contains(where: { $0.isOpeningFiles }) else { throw UpdateError.recovery }
                for editor in editors where !editor.canLeaveTables() { return .terminateCancel }
                for editor in editors {
                    do { try editor.saveSession() } catch { throw UpdateError.recovery }
                }
                try update.launchHelper()
                return .terminateNow
            } catch {
                sender.presentError(error)
                return .terminateCancel
            }
        }
        for editor in editors {
            if Self.confirmQuit(editor) == .terminateCancel { return .terminateCancel }
        }
        return .terminateNow
    }

    static func confirmQuit(_ controller: MainWindowController?) -> NSApplication.TerminateReply {
        if controller?.canLeaveTables() == false { return .terminateCancel }
        do {
            try controller?.saveSession()
            return .terminateNow
        } catch {
            let alert = NSAlert()
            alert.messageText = L("Could not save the recovery session.")
            alert.informativeText = "\(error.localizedDescription)\nYour tabs are still open. Save your changes before quitting."
            alert.addButton(withTitle: L("Cancel"))
            alert.addButton(withTitle: L("Quit Without Recovery")).hasDestructiveAction = true
            return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        for editor in editors { editor.console?.stop() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
