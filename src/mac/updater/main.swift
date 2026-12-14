import AppKit
import Darwin

// This helper runs only after an explicit Install and Restart. Both locations
// are derived from the helper's own app. Never accept an arbitrary target path.
let arguments = CommandLine.arguments
guard arguments.count == 4, let parent = pid_t(arguments[1]), parent > 1, let fileNumber = UInt64(arguments[3]),
      let token = UUID(uuidString: arguments[2]) else { exit(1) }
let executable = URL(fileURLWithPath: arguments[0]).standardizedFileURL
let target = executable.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
let folder = target.deletingLastPathComponent().appendingPathComponent(".LightningText-\(token.uuidString)")
let candidate = folder.appendingPathComponent("LightningText.app")
let fm = FileManager.default
guard target.pathExtension == "app",
      (try? folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
      (try? candidate.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false
else { exit(1) }

func launch() -> Bool {
    let config = NSWorkspace.OpenConfiguration()
    config.createsNewApplicationInstance = true
    var result: Bool?
    NSWorkspace.shared.openApplication(at: target, configuration: config) { app, error in
        result = app != nil && error == nil
    }
    while result == nil { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
    return result == true
}

func reportFailure(_ details: String) -> Never {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    app.activate(ignoringOtherApps: true)
    let alert = NSAlert()
    alert.messageText = Locale.preferredLanguages.first?.hasPrefix("zh") == true
        ? "LightningText 更新失败" : "LightningText could not update"
    alert.informativeText = details
    alert.runModal()
    exit(1)
}

for _ in 0..<600 {
    if kill(parent, 0) != 0 { break }
    usleep(50_000)
}
guard kill(parent, 0) != 0,
      let id = (try? fm.attributesOfItem(atPath: target.path))?[.systemFileNumber] as? NSNumber,
      id.uint64Value == fileNumber else {
    try? fm.removeItem(at: folder)
    reportFailure(target.path)
}
func swap() -> Bool {
    renamex_np(target.path, candidate.path, UInt32(RENAME_SWAP)) == 0
}
guard swap() else {
    let reason = String(cString: strerror(errno))
    try? fm.removeItem(at: folder)
    _ = launch()
    reportFailure(reason)
}
if launch() {
    try? fm.removeItem(at: folder)
    exit(0)
}
// Launch Services rejected the new copy. Preserve the backup even if the
// filesystem no longer permits restoring it in place.
guard swap() else { reportFailure(candidate.path) }
try? fm.removeItem(at: folder)
_ = launch()
reportFailure(target.path)
