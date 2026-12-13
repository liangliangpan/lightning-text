// Copied into an isolated source tree by src/mac/tools/benchmark.py; not shipped in the app.
import AppKit
import Darwin

enum BenchmarkProbe {
    static var controller: MainWindowController?
    static var frame: NSBitmapImageRep?
    static func render(_ c: MainWindowController) {
        guard let view = c.window?.contentView else { return }
        view.layoutSubtreeIfNeeded()
        if frame == nil { frame = view.bitmapImageRepForCachingDisplay(in: view.bounds) }
        if let frame { view.cacheDisplay(in: view.bounds, to: frame) }
    }
    static func cpu() -> Double {
        var r = rusage(); getrusage(RUSAGE_SELF, &r)
        return Double(r.ru_utime.tv_sec + r.ru_stime.tv_sec) + Double(r.ru_utime.tv_usec + r.ru_stime.tv_usec) / 1_000_000
    }
    static func memory() -> [String: Any] {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        var r = rusage(); getrusage(RUSAGE_SELF, &r)
        return ["rss_mib": Double(info.resident_size) / 1048576,
                "footprint_mib": Double(info.phys_footprint) / 1048576,
                "peak_rss_mib": Double(r.ru_maxrss) / 1048576, "task_info_result": result]
    }
    static func emit(_ event: String, _ fields: [String: Any] = [:]) {
        var out = fields; out["event"] = event; out["uptime"] = ProcessInfo.processInfo.systemUptime
        out["cpu_seconds"] = cpu(); out.merge(memory()) { old, _ in old }
        let data = try! JSONSerialization.data(withJSONObject: out, options: [.sortedKeys])
        FileHandle.standardOutput.write(data); FileHandle.standardOutput.write(Data([10]))
    }
    static func finished(_ windowController: MainWindowController) {
        guard ProcessInfo.processInfo.environment["LT_AUDIT_PROBE"] == "1" else { return }
        controller = windowController
        DispatchQueue.main.async {
            let c = windowController
            c.window?.setFrame(NSRect(x: 0, y: 0, width: 1240, height: 780), display: true)
            c.window?.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            render(c)
            emit("ready", ["active": NSApp.isActive, "tabs": c.tabs.count])
            if ProcessInfo.processInfo.environment["LT_AUDIT_STARTUP_ONLY"] == "1" { exit(0) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { openAndMeasure(c) }
        }
    }
    static func openAndMeasure(_ c: MainWindowController) {
        if let file = ProcessInfo.processInfo.environment["LT_AUDIT_FILE"] {
            emit("before_open")
            let start = ProcessInfo.processInfo.systemUptime, cpuStart = cpu()
            c.open(urls: [URL(fileURLWithPath: file)])
            let submitted = ProcessInfo.processInfo.systemUptime
            // Yield the main queue so the loader can publish its result.
            func afterOpen() {
                if c.isOpeningFiles {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.001) { afterOpen() }
                    return
                }
                guard c.activeDocument.url?.path == file else { exit(2) }
                let opened = ProcessInfo.processInfo.systemUptime
                render(c)
                let drawn = ProcessInfo.processInfo.systemUptime
                emit("opened", ["submit_ms": (submitted-start)*1000, "open_ms": (opened-start)*1000, "first_draw_ms": (drawn-opened)*1000,
                                "open_draw_ms": (drawn-start)*1000, "open_cpu_seconds": cpu()-cpuStart,
                                "lines": c.activeDocument.lineIndex.lineCount, "hex": c.activeDocument.binary != nil])
                observeIdle(c)
            }
            afterOpen()
        } else { observeIdle(c) }
    }
    static func observeIdle(_ c: MainWindowController) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            emit("settled", ["active": NSApp.isActive])
            let wall = ProcessInfo.processInfo.systemUptime, used = cpu()
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                let elapsed = ProcessInfo.processInfo.systemUptime-wall
                emit("idle", ["interval_seconds": elapsed, "cpu_percent": (cpu()-used)/elapsed*100,
                              "active": NSApp.isActive])
                if ProcessInfo.processInfo.environment["LT_AUDIT_EDIT"] == "1", c.activeDocument.binary == nil {
                    editAndScroll(c)
                }
                exit(0)
            }
        }
    }
    static func editAndScroll(_ c: MainWindowController) {
        let doc = c.activeDocument, editor = c.activeEditorForPreview
        var samples: [Double] = []; let used = cpu(), wall = ProcessInfo.processInfo.systemUptime
        doc.selections.setPrimary(Selection.caret(0))
        for _ in 0..<100 {
            let start = ProcessInfo.processInfo.systemUptime
            editor.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0))
            render(c)
            samples.append((ProcessInfo.processInfo.systemUptime-start)*1000)
        }
        samples.sort()
        emit("typing", ["count": samples.count, "median_ms": samples[50], "p95_ms": samples[95],
                        "max_ms": samples.last!, "cpu_percent": (cpu()-used)/(ProcessInfo.processInfo.systemUptime-wall)*100])
        let start = ProcessInfo.processInfo.systemUptime
        editor.setScroll(y: CGFloat.greatestFiniteMagnitude)
        render(c)
        emit("scroll_end", ["elapsed_ms": (ProcessInfo.processInfo.systemUptime-start)*1000])
    }
}
