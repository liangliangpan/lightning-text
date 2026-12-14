import AppKit

/// Runs in its own app loop so a successful quit really terminates the process.
final class QuitTest: NSObject, NSApplicationDelegate {
    private var controller: MainWindowController!
    private var answers = 0
    private var readyToQuit = false
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    static func run() -> Never {
        let app = NSApplication.shared
        let delegate = QuitTest()
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
        exit(1)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        controller = MainWindowController()
        // A directory in place of a session file forces the recovery write
        // to fail. Cancelling that alert must leave the editor usable.
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        controller.enableRecovery(at: directory)
        controller.showWindow(nil)
        DispatchQueue.main.async { self.exerciseQuit() }
    }

    private func exerciseQuit() {
        guard let window = controller.window else { exit(1) }
        controller.activeDocument.insertText("unsaved")
        for attempt in 1...3 {
            if attempt == 2 {
                NSApp.terminate(nil)
            } else {
                window.performClose(nil)
            }
            guard answers == attempt, window.isVisible, controller.hasUnsavedChanges,
                  controller.activeDocument.lineText(0) == "unsaved" else {
                print("quit FAIL cancel \(attempt) • visible \(window.isVisible), prompts \(answers)")
                exit(1)
            }
        }
        controller.activeDocument.insertText("!")
        guard controller.activeDocument.lineText(0) == "unsaved!" else { exit(1) }
        readyToQuit = true
        controller.enableRecovery(at: directory.appendingPathComponent("session.json"))
        window.setContentSize(NSSize(width: 676, height: 473))
        window.performClose(nil)
        print("quit FAIL quit returned")
        exit(1)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let timer = Timer(timeInterval: 0.05, repeats: true) { timer in
            guard NSApp.modalWindow != nil else { return }
            timer.invalidate()
            self.answers += 1
            NSApp.stopModal(withCode: self.readyToQuit ? .alertSecondButtonReturn : .alertFirstButtonReturn)
        }
        RunLoop.main.add(timer, forMode: .modalPanel)
        defer { timer.invalidate() }
        return AppDelegate.confirmQuit(controller)
    }

    func applicationWillTerminate(_ notification: Notification) {
        defer { try? FileManager.default.removeItem(at: directory) }
        let restored = try? EditorSession.read(from: directory.appendingPathComponent("session.json"))
        guard readyToQuit, answers == 3, restored?.entries.first?.draft?.text == "unsaved!",
              let frame = restored?.windowFrame, frame == controller.window?.frameDescriptor else { exit(1) }
        print("quit PASS cancel three failed writes, edit, hot exit and recover draft and window frame")
    }
}
