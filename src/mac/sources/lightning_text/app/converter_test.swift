import AppKit

enum ConverterTest {
    static func run() -> Int32 {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.mainMenu = MainMenu.build(appName: "LightningText")
        SyntaxRegistry.register(DefaultSyntaxes.all)
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let lib = PluginLibrary(directory: root.appendingPathComponent("plugins"))
        PluginLibrary.shared = lib
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); try? fm.removeItem(at: root) }
        let controller = MainWindowController(pasteboard: board)
        controller.showWindow(nil)
        let id = PluginLibrary.converterID
        let defaults = UserDefaults.standard
        let previousMode = defaults.object(forKey: ConverterMode.preference)
        defer { defaults.set(previousMode, forKey: ConverterMode.preference) }
        defaults.removeObject(forKey: ConverterMode.preference)
        var checks = 0, failures = 0
        func check(_ ok: Bool, _ label: String) {
            checks += 1
            if !ok { failures += 1; print("converter FAIL", label) }
        }
        func spin(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
        func wait(_ condition: () -> Bool) -> Bool {
            let end = Date().addingTimeInterval(5)
            while Date() < end { if condition() { return true }; spin(0.025) }
            return condition()
        }
        @discardableResult func js(_ code: String) -> String {
            guard let view = controller.activeWebEditor?.webView else { return "no page" }
            var answer: String?
            let block: @convention(block) (AnyObject?, NSError?) -> Void = { value, error in
                answer = value as? String ?? error?.localizedDescription ?? "nil"
            }
            _ = view.perform(NSSelectorFromString("evaluateJavaScript:completionHandler:"), with: code, with: block)
            _ = wait { answer != nil }
            return answer ?? "timeout"
        }
        func test(_ code: String, _ label: String) {
            let result = js("String((()=>{\(code)})())")
            check(result == "true", label + " · " + result)
        }
        func capture(_ suffix: String) {
            if let path = ProcessInfo.processInfo.environment["LT_CONVERTER_PREVIEW"], let window = controller.window {
                spin(0.25)
                Preview.snapshot(window: window, to: path, suffix: "-" + suffix)
            }
        }
        guard let plugin = lib.enabled(id) else { print("converter FAIL registration"); return 1 }
        check(plugin.isBuiltIn && plugin.manifest.isTool && plugin.manifest.permissions?.isEmpty == true &&
              !plugin.pinned && !controller.tabBarForPreview.creationButtons.contains { $0.identifier?.rawValue == id },
              "enabled tool with no permissions and no icon by default")
        check(NSClassFromString("LTDiagramEditor") == nil, "lazy web runtime")
        controller.newPlugin(id)
        controller.newPlugin(id)
        guard wait({ controller.activeWebEditor?.ready == true }) else {
            print("converter FAIL loading", js("document.body.innerText.slice(0,100)")); return 1
        }
        check(controller.tabs.count == 2, "one tool tab per window")
        js("""
          window.fill = (id, text) => { $(id).value=text; $(id).dispatchEvent(new Event('input')) }
          window.tool = name => document.querySelector('[data-mode='+name+']').click()
          window.variant = name => { $('variant').value=name; $('variant').dispatchEvent(new Event('change')) }
          window.pickZone = name => { $('timezone').value=name; $('timezone').dispatchEvent(new Event('change')) }
          'ok'
          """)
        test("return !$('time').hidden && !!$('millis').value && !document.body.hidden && !!$('iso').value", "initial current time")
        test("fill('stamp','0');return $('iso').value==='1970-01-01T00:00:00.000Z'", "epoch")
        test("return $('timezone').value==='Asia/Shanghai' && $('local').value==='1970-01-01 08:00:00.000' && $('timeHint').textContent.includes('UTC+08:00')", "Shanghai default")
        test("pickZone('UTC');return $('millis').value==='0' && $('local').value===$('utc').value", "switch zone without moving epoch")
        test("fill('stamp','2024-07-01 12:30:00.456');pickZone('America/New_York');return $('iso').value==='2024-07-01T16:30:00.456Z'", "reinterpret wall time using summer offset")
        test("fill('stamp','2024-01-01 12:30:00');return $('iso').value==='2024-01-01T17:30:00.000Z'", "winter offset")
        test("fill('stamp','2024-03-10 02:30:00');return !$('millis').value && $('timeHint').classList.contains('error')", "nonexistent spring time")
        test("fill('stamp','2024-11-03 01:30:00');return $('iso').value==='2024-11-03T05:30:00.000Z'", "earlier occurrence during fall overlap")
        test("fill('stamp','2024-07-01T12:30:00+08:00');return $('local').value==='2024-07-01 00:30:00.000' && $('iso').value==='2024-07-01T04:30:00.000Z'", "explicit offset wins")
        test("pickZone('Asia/Kolkata');return $('local').value==='2024-07-01 10:00:00.000' && $('iso').value==='2024-07-01T04:30:00.000Z'", "half-hour zone")
        test("pickZone('Asia/Shanghai');fill('stamp','1970-01-01 08:00');return $('millis').value==='0'", "Shanghai to timestamp")
        test("fill('stamp','-0.001');return $('millis').value==='-1'", "negative fraction")
        test("fill('stamp','1700000000123');return $('seconds').value==='1700000000.123'", "auto milliseconds")
        test("fill('stamp','2024-02-29T10:20:30.001+08:00');return $('iso').value==='2024-02-29T02:20:30.001Z'", "leap day and offset")
        test("fill('stamp','2023-02-29');return !$('iso').value && $('timeHint').classList.contains('error')", "invalid calendar date")
        test("$('unit').value='ms';fill('stamp','123');return $('seconds').value==='0.123'", "explicit milliseconds")
        test("$('unit').value='utc';fill('stamp','1970-01-01 00:00:00');return $('seconds').value==='0' && $('local').value==='1970-01-01 08:00:00.000'", "UTC input")
        test("$('unit').value='local';fill('stamp','2026-01-01 15:20:30');return $('local').value==='2026-01-01 15:20:30.000'", "local roundtrip")
        test("$('clearTime').click();return !$('stamp').value && !$('millis').value", "clear")
        js("$('now').click();$('stamp').blur()")
        capture("time")
        test("tool('base64');fill('plain','你好 😀');return $('encoded').value==='5L2g5aW9IPCfmIA='", "Base64 UTF-8")
        js("$('encoded').parentElement.querySelector('.copy').click()")
        check(wait { board.string(forType: .string) == "5L2g5aW9IPCfmIA=" }, "copy to isolated clipboard")
        test("fill('encoded','aGVs bG8=');return $('plain').value==='hello'", "Base64 decode with spaces")
        test("fill('encoded','/w==');return !$('plain').value && $('codecHint').classList.contains('error')", "invalid UTF-8")
        test("fill('encoded','!');return !$('plain').value && $('codecHint').classList.contains('error')", "invalid Base64")
        test("variant('safe');fill('plain','😀');return $('encoded').value==='8J-YgA'", "URL-safe encoding")
        test("fill('encoded','8J-YgA');return $('plain').value==='😀'", "URL-safe decoding")
        test("tool('url');fill('plain','a +/中');return $('encoded').value==='a%20%2B%2F%E4%B8%AD'", "URL component")
        test("variant('form');return $('encoded').value==='a+%2B%2F%E4%B8%AD'", "form spaces")
        test("fill('plain','!~*');return $('encoded').value==='%21%7E*'", "form punctuation")
        test("fill('encoded','x+y%2B');return $('plain').value==='x y+'", "literal plus")
        test("fill('encoded','%FF');return $('codecHint').classList.contains('error') && !$('plain').value", "bad URL")
        test("tool('hex');fill('plain','你');return $('encoded').value==='e4 bd a0'", "spaced hex")
        test("variant('compact');return $('encoded').value==='e4bda0'", "compact hex")
        test("fill('encoded','41 42 43');return $('plain').value==='ABC'", "hex decode")
        test("fill('encoded','a');return !$('plain').value && $('codecHint').classList.contains('error')", "odd hex")
        test("fill('plain','A'.repeat(32768));return $('encoded').value.length===65536", "large paste")
        test("fill('plain','B'.repeat(1048577));return !$('encoded').value && $('codecHint').classList.contains('error')", "limit large inputs")
        js("$('clearText').click()")
        test("tool('base64');return $('plain').value==='😀' && $('variant').value==='safe'", "separate in-memory inputs")
        test("$('clearText').click();return !$('plain').value && !$('encoded').value", "clear both panes")
        js("$('example').click();$('plain').blur()")
        capture("codec")
        controller.window?.setContentSize(NSSize(width: 520, height: 565))
        spin(0.2)
        test("return document.body.scrollWidth<=innerWidth && $('encoded').getBoundingClientRect().top>$('plain').getBoundingClientRect().top", "compact stacked panes")
        capture("narrow")
        test("tool('time');pickZone('America/Los_Angeles');$('now').click();$('stamp').blur();return $('timezone').value==='America/Los_Angeles' && document.body.scrollWidth<=innerWidth", "compact time zone control and Now")
        capture("narrow-time")
        js("tool('base64')")
        js("fill('plain','transient-value-42')")
        check(wait { ConverterMode.selected == .base64 }, "remember the selected tool only")
        let save = NSMenuItem(title: "", action: #selector(MainWindowController.saveDocument(_:)), keyEquivalent: "")
        check(!controller.validateMenuItem(save) && !controller.activeDocument.isDirty, "tool has no save or dirty state")
        do {
            let session = root.appendingPathComponent("session.json")
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            try controller.saveSession(to: session)
            let data = try String(contentsOf: session, encoding: .utf8)
            check(!data.contains("transient-value-42") && controller.activeDocument.webDocument?.content == "",
                  "no input in document or recovery")
            check(!fm.fileExists(atPath: lib.directory.path), "no settings or history created")
        } catch { print("converter FAIL", error); return 1 }
        let converter = controller.activeWebEditor
        controller.selectTab(at: 0)
        converter?.releaseIfHidden()
        check(wait { converter?.webView == nil }, "evict hidden converter page")
        controller.selectTab(at: 1)
        guard wait({ controller.activeWebEditor?.ready == true }) else { return 1 }
        test("return document.querySelector('[aria-pressed=true]').dataset.mode==='base64' && !$('codec').hidden && !$('plain').value && !$('encoded').value",
             "restore Base64 after switching through a text tab without restoring inputs")
        controller.closeTab()
        SettingsStore.shared.mutate { $0.language = "zh-Hans"; $0.colorScheme = "Light" }
        controller.window?.setContentSize(NSSize(width: 900, height: 655))
        controller.newPlugin(id)
        guard wait({ controller.activeWebEditor?.ready == true }) else { return 1 }
        test("return document.querySelector('[aria-pressed=true]').dataset.mode==='base64' && $('kind').textContent==='Base64'",
             "reopen on Base64 after closing the tool")
        test("return document.documentElement.lang==='zh-Hans' && !document.documentElement.classList.contains('dark') && !$('plain').value && !$('encoded').value", "localized clean reopen")
        test("return $('timezone').value==='Asia/Shanghai' && $('timezone').selectedOptions[0].text.includes('上海') && $('timezone').labels[0].textContent==='时区'", "localized Shanghai restored on reopen")
        js("document.querySelector('[data-mode=time]').click();$('stamp').blur()")
        check(wait { ConverterMode.selected == .time }, "remember returning to time")
        capture("light")
        js("document.querySelector('[data-mode=url]').click();$('example').click()")
        capture("url")
        controller.closeTab()
        controller.newPlugin(id)
        guard wait({ controller.activeWebEditor?.ready == true }) else { return 1 }
        test("return document.querySelector('[aria-pressed=true]').dataset.mode==='url' && !$('plain').value", "reopen on URL")
        js("document.querySelector('[data-mode=hex]').click()")
        check(wait { ConverterMode.selected == .hex }, "remember hex")
        controller.closeTab()
        defaults.set("unknown", forKey: ConverterMode.preference)
        controller.newPlugin(id)
        guard wait({ controller.activeWebEditor?.ready == true }) else { return 1 }
        test("return !$('time').hidden && $('timezone').value==='Asia/Shanghai'", "unsupported saved mode falls back to time")
        controller.closeTab()
        print("converter \(checks) checks, \(failures) failures")
        return failures == 0 ? 0 : 1
    }
}
