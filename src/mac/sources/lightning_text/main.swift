import AppKit

let arguments = CommandLine.arguments
#if DEBUG || LIGHTNINGTEXT_TESTS
// Top-level code is not main-actor isolated on Swift 5.9. `assumeIsolated` is
// also unavailable before macOS 14, so older systems enter synchronously on
// the main thread without a runtime check.
@MainActor(unsafe) func runMainActorTest(_ body: @MainActor () -> Int32) -> Int32 {
    precondition(Thread.isMainThread)
    if #available(macOS 14.0, *) {
        return MainActor.assumeIsolated(body)
    }
    return body()
}
if arguments.contains("--aitest") { exit(AIWorkspaceTest.run()) }
if arguments.contains("--updatetest") { exit(runMainActorTest { UpdateTest.run() }) }
if arguments.contains("--newwindowtest") { exit(NewWindowTest.run()) }
if arguments.contains("--fileactiontest") { exit(FileActionTest.run()) }
if arguments.contains("--consoletest") { exit(runMainActorTest { ConsoleTest.run() }) }
if arguments.contains("--sshtest") { exit(runMainActorTest { SSHTest.run() }) }
if arguments.contains("--tailtest") { exit(LogTailTest.run()) }
if arguments.contains("--tooltest") { exit(ToolTest.run()) }
if arguments.contains("--stresstest") { exit(StressTest.run()) }

if arguments.contains("--sidebartest") {
    exit(SidebarTest.run())
}

if arguments.contains("--pluginfiletest") {
    exit(PluginFileTest.run())
}

if arguments.contains("--textplugintest") { exit(TextPluginTest.run()) }
if arguments.contains("--pluginv2test") {
    exit(PluginV2Test.run())
}

if arguments.contains("--postmantest") {
    exit(PostmanTest.run())
}

if arguments.contains("--mapexporttest") { exit(MapExportTest.run()) }
if arguments.contains("--superqtest") { exit(SuperQTest.run()) }
if arguments.contains("--convertertest") {
    exit(ConverterTest.run())
}

if arguments.contains("--plugintest") {
    exit(PluginTest.run())
}

if arguments.contains("--diagramtest") {
    exit(DiagramTest.run())
}

if arguments.contains("--splittest") {
    exit(SplitTest.run())
}

if arguments.contains("--previewtest") {
    exit(DocumentPreviewTest.run())
}

if arguments.contains("--basiceditingtest") {
    exit(BasicEditingTest.run())
}

if arguments.contains("--performancetest") {
    exit(PerformanceTest.run())
}

if arguments.contains("--settingstest") {
    exit(SettingsTest.run())
}

if arguments.contains("--undotest") {
    exit(UndoTest.run())
}

if arguments.contains("--findtest") {
    exit(FindTest.run())
}

if arguments.contains("--statustest") {
    exit(StatusTest.run())
}

if arguments.contains("--difftest") {
    exit(DiffTest.run())
}

if arguments.contains("--advancedtest") {
    exit(AdvancedEditingTest.run())
}

if arguments.contains("--tabtest") {
    exit(TabTest.run())
}

if arguments.contains("--filewatchtest") {
    exit(FileWatchTest.run())
}

if arguments.contains("--recoverytest") {
    exit(RecoveryTest.run())
}

if arguments.contains("--navigationtest") {
    exit(NavigationTest.run())
}

if arguments.contains("--imagetest") {
    exit(ImagePasteTest.run())
}

if arguments.contains("--jsontest") {
    exit(JSONTest.run())
}

if arguments.contains("--quittest") {
    QuitTest.run()
}

if arguments.contains("--hextest") {
    exit(HexTest.run())
}

if arguments.contains("--selftest") {
    SelfTest.run()
    exit(0)
}

if arguments.contains("--pastetest") {
    PasteTest.run()
    exit(0)
}

if arguments.contains("--imetest") {
    IMETest.run()
    exit(0)
}

if arguments.contains("--mousetest") {
    MouseTest.run()
    exit(0)
}

if arguments.contains("--typetest") {
    TypeTest.run()
    exit(0)
}

if arguments.contains("--wraptest") {
    exit(WrapTest.run())
}

if arguments.contains("--chrometest") {
    exit(ChromeTest.run())
}

if arguments.contains("--minimaptest") {
    exit(MinimapTest.run())
}

if arguments.contains("--menutest") {
    MenuTest.run()
    exit(0)
}

#else
// A stale test command must fail, never launch the GUI and look like a pass.
if arguments.dropFirst().first.map({ $0.hasPrefix("--") && $0.hasSuffix("test") }) == true {
    fputs("Use python3 src/mac/tools/regression.py or a debug build for self-tests.\n", stderr)
    exit(2)
}
#endif

if let index = arguments.firstIndex(of: "--bench"), index + 1 < arguments.count {
    Bench.run(path: arguments[index + 1])
    exit(0)
}

if let index = arguments.firstIndex(of: "--preview"), index + 1 < arguments.count {
    Preview.run(outputPath: arguments[index + 1])
    exit(0)
}

let app = NSApplication.shared
do {
    try AppPaths.current.prepare()
} catch {
    NSAlert(error: error).runModal()
    exit(1)
}
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
