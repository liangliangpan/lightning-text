import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var windowController: MainWindowController?
    private var pendingFiles: [URL] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = MainMenu.build(appName: "LightningText")
        SyntaxRegistry.register(DefaultSyntaxes.all)
        EditorSettings.writeDefaultFileIfNeeded()
        SettingsStore.shared.startWatching()

        let controller = MainWindowController()
        windowController = controller
        controller.showWindow(nil)

        let manager = FileManager.default
        let source = MainWindowController.sessionURL
        if manager.fileExists(atPath: source.path) {
            do {
                try controller.restoreSession(from: source)
            } catch {
                // Never replace the only copy of an unreadable draft.
                let backup = source.deletingLastPathComponent().appendingPathComponent("unreadable-\(UUID().uuidString).json")
                do { try manager.moveItem(at: source, to: backup) }
                catch {
                    NSApp.presentError(error)
                    self.windowController = nil
                    NSApp.terminate(nil)
                    return
                }
                let alert = NSAlert()
                alert.messageText = L("Could not restore the last session.")
                alert.informativeText = "The original recovery data was preserved at \(backup.path)."
                alert.runModal()
            }
        }
        controller.enableRecovery()
        let paths = CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("-") }
        if !pendingFiles.isEmpty {
            controller.open(urls: pendingFiles)
            pendingFiles.removeAll()
        } else if !paths.isEmpty {
            controller.open(urls: paths.map {
                URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath)
            })
        }
        controller.startWatchingFiles()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        windowController?.checkExternalChanges()
    }

    func application(_ sender: NSApplication, openFiles filenames: [String]) {
        let urls = filenames.map { URL(fileURLWithPath: $0) }
        if let windowController {
            windowController.open(urls: urls)
        } else {
            // Finder can deliver openFiles before applicationDidFinishLaunching.
            pendingFiles.append(contentsOf: urls)
        }
        sender.reply(toOpenOrPrint: .success)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Self.confirmQuit(windowController)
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

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}
