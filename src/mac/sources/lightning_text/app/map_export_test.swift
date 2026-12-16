#if DEBUG || LIGHTNINGTEXT_TESTS
import AppKit

enum MapExportTest {
    static func run() -> Int32 {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.mainMenu = MainMenu.build(appName: "LightningText")
        SyntaxRegistry.register(DefaultSyntaxes.all)
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        PluginLibrary.shared = PluginLibrary(directory: root.appendingPathComponent("plugins"))
        let board = NSPasteboard.withUniqueName()
        let controller = MainWindowController(pasteboard: board)
        controller.showWindow(nil)
        defer { board.releaseGlobally(); try? fm.removeItem(at: root) }
        var checks = 0, failures = 0
        func check(_ ok: Bool, _ label: String) {
            checks += 1
            if !ok { failures += 1; print("map export FAIL", label) }
        }
        func spin(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
        func wait(_ condition: () -> Bool) -> Bool {
            let end = Date().addingTimeInterval(8)
            while Date() < end { if condition() { return true }; spin(0.02) }
            return condition()
        }
        @discardableResult func js(_ code: String) -> String {
            guard let view = controller.activeWebEditor?.webView else { return "no view" }
            var answer: String?
            let block: @convention(block) (AnyObject?, NSError?) -> Void = { value, error in
                answer = value as? String ?? error?.localizedDescription ?? "nil"
            }
            _ = view.perform(NSSelectorFromString("evaluateJavaScript:completionHandler:"), with: code, with: block)
            _ = wait { answer != nil }
            return answer ?? "timeout"
        }
        let preview = ProcessInfo.processInfo.environment["LT_MAP_PREVIEW"]
        func capture(_ suffix: String) {
            if let preview, let window = controller.window {
                spin(0.2)
                Preview.snapshot(window: window, to: preview, suffix: "-" + suffix)
            }
        }
        do {
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            let url = root.appendingPathComponent("计划.mindmap.json")
            let children: [[String: Any]] = (1...8).map { i in
                ["id":"a\(i)", "topic":"阶段 \(i)", "children":[
                    ["id":"b\(i)", "topic":"Research & design"],
                    ["id":"c\(i)", "topic":"Review <\(i)>"],
                    ["id":"d\(i)", "topic":"交付 \(i)"]]]
            }
            let tree: [String: Any] = ["id":"root", "topic":"路线图", "children":children]
            let source = try JSONSerialization.data(withJSONObject: ["format":"lightning-text.mindmap", "version":1,
                                                                     "data":["direction":1, "nodeData":tree]])
            try source.write(to: url)
            controller.open(urls:[url])
            guard wait({ controller.activeWebEditor?.ready == true }), let web = controller.activeWebEditor else {
                print("map export FAIL loading", js("document.body.innerText")); return 1
            }
            var names = [String]()
            web.mapExportDestination = { name in names.append(name); return root.appendingPathComponent(name) }
            js("window.byID = id => document.getElementById(id); byID('export').click()")
            check(js("String(byID('formats').open && byID('formats').querySelectorAll('button').length===5)") == "true", "export menu")
            capture("menu")
            func choose(_ format: String) {
                js("if(!byID('formats').open) byID('export').click(); document.querySelector('[data-format=\(format)]').click()")
            }
            func file(_ ext: String) throws -> Data {
                let url = root.appendingPathComponent("计划." + ext)
                guard wait({ fm.fileExists(atPath: url.path) && js("String(!byID('export').disabled)") == "true" }) else {
                    print("map export FAIL", ext, names, js("byID('notice').textContent")); throw CocoaError(.fileReadUnknown)
                }
                let data = try Data(contentsOf: url)
                if let preview { try data.write(to: URL(fileURLWithPath: preview + "." + ext)) }
                try fm.removeItem(at: url)
                return data
            }
            choose("md")
            let md = String(decoding: try file("md"), as: UTF8.self)
            check(md.hasPrefix("# 路线图\n\n- 阶段 1\n  - Research & design") && md.hasSuffix("  - 交付 8\n"),
                  "Markdown hierarchy and full tree")
            check(md.contains(#"Review \<8\>"#), "Markdown escapes markup")
            choose("svg")
            let svg = String(decoding: try file("svg"), as: UTF8.self)
            check(svg.contains("<svg") && svg.contains("<path") && svg.contains("交付 8") &&
                  svg.contains("Review &lt;1&gt;") && !svg.contains("foreignObject") && !svg.contains("add-child"),
                  "portable vector shapes and offscreen labels")
            js("byID('smaller').click();byID('smaller').click()")
            spin(0.35)
            choose("svg")
            let zoomed = String(decoding: try file("svg"), as: UTF8.self)
            check(svg.prefix(90) == zoomed.prefix(90), "export dimensions independent of zoom")
            func openPNG() -> Bool {
                choose("png")
                return wait { js("String(byID('png').open)") == "true" }
            }
            guard openPNG() else { print("map export FAIL PNG dialog", js("byID('notice').textContent")); return 1 }
            check(js("document.querySelector('#scales input:checked').value") == "2", "default 2x scale")
            capture("png")
            let language = SettingsStore.shared.settings.language
            js("byID('background').value='white'")
            SettingsStore.shared.mutate { $0.language = language == "en" ? "zh-Hans" : "en" }
            check(wait { js("byID('png-title').textContent") == (language == "en" ? "导出 PNG 图片" : "Export PNG") },
                  "language follows settings in an open export dialog")
            check(js("byID('background').value") == "white", "language switch retains export choices")
            SettingsStore.shared.mutate { $0.language = language }
            js("byID('png-cancel').click()")
            check(wait { js("String(!byID('export').disabled)") == "true" } && !names.contains("计划.png"),
                  "PNG cancel before save")
            var baseWidth = 0, baseHeight = 0
            for scale in 1...4 {
                guard openPNG() else { print("map export FAIL reopen PNG dialog"); return 1 }
                js("document.querySelector('#scales input[value=\"\(scale)\"]').click()")
                if scale == 3 { js("byID('background').value='none';byID('margin').click()") }
                if scale == 4 { js("byID('background').value='white';byID('background').dispatchEvent(new Event('change',{bubbles:true}))") }
                let size = js("byID('size').textContent")
                js("byID('png-confirm').click()")
                guard let bitmap = NSBitmapImageRep(data: try file("png")) else { print("map export FAIL decode PNG"); return 1 }
                if scale == 1 { baseWidth = bitmap.pixelsWide; baseHeight = bitmap.pixelsHigh }
                let crop = scale == 3 ? 48 : 0
                check(bitmap.pixelsWide == (baseWidth-crop)*scale && bitmap.pixelsHigh == (baseHeight-crop)*scale &&
                      size == "\(bitmap.pixelsWide) × \(bitmap.pixelsHigh) px", "dimensions at \(scale)x")
                let corner = bitmap.colorAt(x: 0, y: 0)
                if scale == 3 { check(corner?.alphaComponent == 0, "transparent PNG") }
                if scale == 4 { check(corner?.brightnessComponent == 1, "white PNG") }
                if scale == 2, let preview { try bitmap.representation(using:.png, properties:[:])?.write(to:URL(fileURLWithPath: preview+"-2x.png")) }
            }
            choose("copy")
            check(wait { board.data(forType:.png) != nil && js("String(!byID('export').disabled)") == "true" }, "copy PNG")
            if let bytes = board.data(forType:.png), let image = NSBitmapImageRep(data:bytes) {
                check(image.pixelsWide == baseWidth*2 && image.pixelsHigh == baseHeight*2, "clipboard uses full 2x map")
            } else { check(false, "clipboard decodes") }
            choose("pdf")
            let pdf = try file("pdf")
            guard let provider = CGDataProvider(data: pdf as CFData), let document = CGPDFDocument(provider),
                  let page = document.page(at: 1) else { print("map export FAIL decode PDF"); return 1 }
            let bounds = page.getBoxRect(.mediaBox)
            check(document.numberOfPages == 1 && bounds.width == CGFloat(baseWidth) && bounds.height == CGFloat(baseHeight),
                  "single page spans whole map \(bounds)")
            web.mapExportDestination = { _ in nil }
            choose("md")
            check(wait { js("String(!byID('export').disabled)") == "true" } &&
                  !fm.fileExists(atPath: root.appendingPathComponent("计划.md").path), "cancel export")
            try web.flush()
            check(!controller.activeDocument.isDirty && (try? Data(contentsOf: url)) == source, "original untouched")
            web.mapExportDestination = { _ in url }
            choose("md")
            check(wait { js("String(!byID('export').disabled)") == "true" } && (try? Data(contentsOf: url)) == source,
                  "cannot export over an open document")
            web.mapExportDestination = { root.appendingPathComponent($0) }
            js("document.querySelector('.me-main .me-epd').click()")
            spin(0.1)
            let visible = js("String(document.querySelectorAll('.me-tpc').length)")
            choose("svg")
            let full = String(decoding: try file("svg"), as: UTF8.self)
            check(visible == "30" && full.contains("交付 1") && js("String(document.querySelectorAll('.me-tpc').length)") == visible,
                  "folded branch exported without expanding the editor")
            js("document.querySelector('.me-main .me-epd').click()")
            js("""
              window.topFold = () => document.querySelector('.me-root .me-epd')
              window.hittable = b => {
                const r = b.getBoundingClientRect()
                return getComputedStyle(b).opacity==='1' && document.elementFromPoint(r.x+r.width/2,r.y+r.height/2)===b
              }
              window.visibleCount = () => document.querySelectorAll('.me-tpc').length
              window.expandAll = () => topFold().dispatchEvent(new MouseEvent('click', {bubbles:true, metaKey:true}))
              byID('center').click()
            """)
            spin(0.35)
            js("topFold().click()")
            check(js("String(visibleCount()===1 && topFold().dataset.count==='8' && !byID('add-child').hidden)") == "true",
                  "collapsed root shows direct count and distinct add button")
            capture("folded")
            choose("svg")
            let collapsed = String(decoding: try file("svg"), as: UTF8.self)
            check(collapsed.contains("交付 8") && js("String(visibleCount())") == "1", "export collapsed root")
            js("byID('undo').click()")
            check(js("String(visibleCount())") == "33", "undo fold")
            js("byID('redo').click()")
            check(js("String(visibleCount())") == "1", "redo fold")
            js("topFold().click()")
            check(js("String(visibleCount()===9 && [...document.querySelectorAll('.me-main .me-epd')].filter(b=>b.dataset.count==='3').length===8 && topFold().previousElementSibling.classList.contains('selected'))") == "true", "one level and selected minus")
            check(js("String(hittable(topFold()) && hittable(byID('add-child')))") == "true", "root stays in view after undo and redo")
            capture("one-level")
            js("document.querySelector('.me-main .me-epd').click()")
            check(js("String(visibleCount()===12 && hittable(document.querySelector('.me-main .me-epd.minus')))") == "true",
                  "selected branch minus is visible and clickable")
            capture("branch")
            js("byID('undo').click()")
            check(js("String(visibleCount())") == "9", "undo opening one branch")
            js("byID('redo').click()")
            check(js("String(visibleCount())") == "12", "redo opening one branch")
            js("topFold().click(); expandAll()")
            check(js("String(visibleCount()===33 && !document.querySelector('.me-epd:not(.minus)'))") == "true", "command expands subtree")
            for layout in ["left", "compact", "balanced", "down"] {
                js("document.querySelector('#layouts [data-layout=\(layout)]').click()")
                choose("svg")
                let vector = String(decoding: try file("svg"), as: UTF8.self)
                check(vector.components(separatedBy: "<text ").count == 34 && vector.contains("交付 8") &&
                      !vector.contains("NaN") && !vector.contains("Infinity"), "full map in \(layout)")
            }
            js("topFold().click();topFold().click()")
            check(js("String(hittable(topFold()) && hittable(document.querySelector('.me-main .me-epd')))") == "true", "vertical controls")
            capture("down")
            js("topFold().click()")
            try web.flush()
            controller.saveDocument(nil)
            controller.closeTabAction(nil)
            controller.open(urls:[url])
            check(wait { controller.activeWebEditor?.ready == true && js("String(document.querySelectorAll('.me-tpc').length)") == "1" },
                  "root fold survives save and reopen")
            js("document.querySelector('.me-root .me-epd').click()")
            check(js("String(document.querySelectorAll('.me-tpc').length)") == "9", "one level after reopen")
            js("document.querySelector('.me-root .me-epd').click();document.getElementById('add-child').click()")
            check(wait { js("String(document.querySelectorAll('.me-tpc').length)") == "10" }, "add remains a separate action")
            controller.newPlugin(PluginLibrary.converterID)
            guard wait({ controller.activeWebEditor?.ready == true }), let other = controller.activeWebEditor,
                  let view = other.webView else { return 1 }
            var errorCode: String?
            other.pluginView(view, request: ["op":"mapExport", "format":"copy", "content":"invalid"]) { _, error in errorCode = error }
            check(errorCode == "PERMISSION_DENIED", "other tools cannot invoke the map export bridge")
        } catch { print("map export FAIL", error); return 1 }
        print("map export \(checks) checks, \(failures) failures")
        return failures == 0 ? 0 : 1
    }
}
#endif
