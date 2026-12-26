#if DEBUG || LIGHTNINGTEXT_TESTS
import AppKit

enum DocumentPreviewTest {
    static func run() -> Int32 {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.mainMenu = MainMenu.build(appName: "LightningText")
        SyntaxRegistry.register(DefaultSyntaxes.all)
        let board = NSPasteboard.withUniqueName()
        let controller = MainWindowController(pasteboard: board)
        controller.showWindow(nil)
        let bar = controller.tabBarForPreview
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { board.releaseGlobally(); try? manager.removeItem(at: root) }
        var checks = 0, failures = 0
        func check(_ ok: Bool, _ message: String) {
            checks += 1
            if !ok { print("preview FAIL \(message)"); failures += 1 }
        }
        func spin(_ seconds: Double) {
            RunLoop.main.run(until: Date().addingTimeInterval(seconds))
        }
        func stage(_ name: String) {
            guard CommandLine.arguments.contains("--profile-preview") else { return }
            print("preview \(name)")
            fflush(stdout)
            spin(8)
        }
        func click() {
            autoreleasepool { bar.previewButton?.performClick(nil) }
        }
        // Use the public WebKit selector dynamically so the test itself does
        // not introduce a WebKit dependency into the editor.
        func rendered(_ condition: String, in target: MainWindowController? = nil) -> Bool {
            let controller = target ?? controller
            let until = Date().addingTimeInterval(5)
            while Date() < until {
                spin(0.05)
                guard controller.preview != nil || controller.split?.live != nil else { return false }
                var done = false, ok = false
                let block: @convention(block) (AnyObject?, NSError?) -> Void = { value, error in
                    done = true
                    ok = (value as? Bool) == true
                }
                autoreleasepool {
                    _ = (controller.preview ?? controller.split?.live)?.view.perform(NSSelectorFromString("evaluateJavaScript:completionHandler:"),
                        with: "Boolean(\(condition))", with: block)
                }
                while !done && Date() < until { spin(0.01) }
                if ok { return true }
            }
            return false
        }
        func snapshot(_ suffix: String) {
            guard let prefix = ProcessInfo.processInfo.environment["LT_MD_PREVIEW"], let view = controller.preview?.view else { return }
            var done = false
            let block: @convention(block) (NSImage?, NSError?) -> Void = { image, _ in
                defer { done = true }
                guard let data = image?.tiffRepresentation, let bytes = NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:]) else { return }
                try? bytes.write(to: URL(fileURLWithPath: prefix+suffix+".png"))
            }
            _ = view.perform(NSSelectorFromString("takeSnapshotWithConfiguration:completionHandler:"), with: nil, with: block)
            let limit = Date().addingTimeInterval(4)
            while !done && Date() < limit { spin(0.01) }
        }
        func followLink(_ selector: String, until condition: () -> Bool) -> Bool {
            let link = "document.querySelector('\(selector)')"
            guard rendered("!!\(link)") else { return false }
            _ = (controller.preview ?? controller.split?.live)?.view.perform(
                NSSelectorFromString("evaluateJavaScript:completionHandler:"), with: "\(link).click()", with: nil)
            let deadline = Date().addingTimeInterval(5)
            while !condition() && Date() < deadline { spin(0.025) }
            return condition()
        }
        // Optional local profiling path. Exercise the actual window and
        // preview with the same drag and input in both builds.
        if let path = ProcessInfo.processInfo.environment["LT_PREVIEW_RESIZE_FILE"],
           let window = controller.window {
            if ProcessInfo.processInfo.environment["LT_PREVIEW_WRAP"] == "1" {
                SettingsStore.shared.mutate { $0.wordWrap = true }
            }
            controller.open(urls: [URL(fileURLWithPath: path)])
            if controller.preview == nil { click() }
            guard let view = controller.preview?.view,
                  rendered("document.body.classList.contains('markdown-body')") else { return 1 }
            spin(0.5)
            let start = ProcessInfo.processInfo.systemUptime
            for (lo, hi) in [(620, 980), (1000, 1360)] {
                window.setContentSize(NSSize(width: lo, height: 580))
                spin(0.2)
                var latencies = [Double]()
                let now = { ProcessInfo.processInfo.systemUptime }
                let begin = now()
                view.viewWillStartLiveResize()
                for i in 0..<90 {
                    let tick = now()
                    let x = i < 45 ? lo + (i+1)*8 : hi - (i-44)*8
                    autoreleasepool {
                        window.setContentSize(NSSize(width: x, height: 580))
                        window.displayIfNeeded()
                    }
                    latencies.append((now() - tick) * 1000)
                    spin(0.008)
                }
                view.viewDidEndLiveResize()
                let elapsed = now() - begin
                latencies.sort()
                print(String(format: "resize %d–%d rich=%d median=%.2f p95=%.2f max=%.2f total=%.2fs",
                             lo, hi, controller.activeRich == nil ? 0 : 1, latencies[45], latencies[85], latencies[89], elapsed))
                fflush(stdout)
                guard rendered("innerWidth === \(Int(view.bounds.width))") else { return 1 }
            }
            print("elapsed \(ProcessInfo.processInfo.systemUptime - start)")
            return 0
        }
        do {
            let sample = GapBuffer(string: "# 初始 😀 ###\n~~~txt\n# ignored\n~~~\n## Middle\n    # code\nTitle\n===\n\nLast\n---\n## Middle\n#tag")
            let outline = MarkdownHeading.scan(sample, LineIndex(units: sample.units))
            check(outline.map(\.level) == [1,2,1,2,2] && outline.map(\.title) == ["初始 😀","Middle","Title","Last","Middle"] &&
                  outline.map(\.line) == [0,4,6,9,11], "Markdown ATX, Setext, fences, repeated titles and Unicode")
            func openOutline() {
                controller.showSymbolPanel(nil)
                let end = Date().addingTimeInterval(3)
                while controller.overlayItems.first?.payload as? MarkdownHeading == nil && Date() < end { spin(0.01) }
            }
            let folder = root.appendingPathComponent("docs")
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            let md = folder.appendingPathComponent("笔记.MD")
            let html = folder.appendingPathComponent("index.html")
            let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
            try png.write(to: folder.appendingPathComponent("例 图.png"))
            func table(_ columns: Int, rows: Int) -> String {
                let headers = (1...columns).map { "Benchmark\($0)" }.joined(separator: "|")
                let data = (1...rows).map { row in
                    (1...columns).map { col in "\(row * 100 + col) ms" }.joined(separator: "|")
                }.joined(separator: "\n")
                return "|\(headers)|\n" + String(repeating: "|---:", count: columns) + "|\n\(data)\n\n"
            }
            let original = "|A|B|\n|---|---|\n|1|2|\n\n![ok](例%20图.png)\n\n" + String(repeating: "Markdown preview can keep a comfortable reading width or use the full pane. A wide table and long paragraphs should stay easy to read.\n\n", count: 120)
                + table(18, rows: 64) + table(8, rows: 1)
            try original.write(to: md, atomically: true, encoding: .utf8)
            check(bar.previewButton == nil, "plain text has no eye")
            controller.open(urls: [md])
            let document = controller.activeDocument
            document.insertPastedText("# 未保存 😀\n\n")
            controller.activeEditorForPreview.afterEdit()
            openOutline()
            controller.overlayDidChangeQuery("未保存")
            check(controller.overlayItems.first?.keyHint == "H1", "filter current unsaved headings")
            if let first = controller.overlayItems.first { controller.overlayDidChoose(first, index: 0) }
            check(document.selections.primary.start == 0, "outline navigates source")
            document.insertPastedText("## Added\n")
            openOutline()
            check(controller.overlayItems.count == 2, "reopening outline reindexes edits")
            controller.overlayDidCancel()
            document.undoLast()
            document.selections.setPrimary(Selection(5, 8))
            controller.activeEditorForPreview.setScroll(y: 300)
            let editor = controller.activeEditorForPreview
            let scroll = editor.scrollY, selection = document.selections
            check(NSClassFromString("LTDocumentPreview") == nil, "lazy loading")
            guard let eye = bar.previewButton else { return 1 }
            check(eye.frame.minX >= bar.windowDragView.frame.maxX && bar.windowDragView.frame.width >= 60 &&
                  bar.hitTest(eye.frame.center) === eye, "eye hit area and drag space")
            stage("before")
            weak var webView: NSView?
            autoreleasepool {
                click()
                webView = controller.preview?.view
                check(editor.isHidden && webView?.window === controller.window, "preview replaces editor")
                check(rendered("document.querySelector('h1')?.textContent === '未保存 😀' && document.querySelector('table')?.querySelectorAll('td').length === 2 && document.images[0]?.naturalWidth === 1 && document.body.classList.contains('markdown-body')"), "live Markdown, table, local image and CSS")
                openOutline()
                if let first = controller.overlayItems.first { controller.overlayDidChoose(first, index: 0) }
                check(controller.preview?.view === webView && document.selections.primary.start == selection.primary.start, "outline keeps full preview and source selection")
                stage("active")
                let sourceSize = editor.frame.size
                func resize(_ width: CGFloat) {
                    controller.window?.setContentSize(NSSize(width: width, height: 540))
                    controller.layoutChrome()
                }
                // A non-overlay vertical scrollbar occupies space outside
                // the CSS viewport. Measure it rather than assuming its width.
                var gutter: CGFloat?
                let measure: @convention(block) (AnyObject?, NSError?) -> Void = { value, _ in
                    gutter = (value as? NSNumber).map { CGFloat($0.doubleValue) }
                }
                _ = webView?.perform(NSSelectorFromString("evaluateJavaScript:completionHandler:"),
                                     with: "innerWidth-document.documentElement.clientWidth", with: measure)
                let limit = Date().addingTimeInterval(2)
                while gutter == nil && Date() < limit { spin(0.01) }
                resize(980 + (gutter ?? 0))
                check(rendered("document.documentElement.clientWidth===980 && document.querySelector('.lt-width')?.offsetWidth===0"), "no control when there are no margins")
                resize(981 + (gutter ?? 0))
                check(rendered("document.documentElement.clientWidth===981 && document.querySelector('.lt-width')?.offsetWidth===32"), "show width control as soon as space is available")
                resize(1210)
                check(rendered("""
                    innerWidth===1210 && document.body.offsetWidth===980 && (() => {
                      window.toggle=document.querySelector('.lt-width')
                      window.firstHeading=document.querySelector('h1')
                      window.iconPath=toggle.querySelector('path').getAttribute('d')
                      return getComputedStyle(toggle).position==='fixed' && toggle.title==='Use Full Width'
                    })()
                    """), "centered default with accessible expand control")
                snapshot("-reading")
                check(rendered("""
                    (() => {
                      window.targetLine=document.querySelectorAll('p')[42]
                      targetLine.scrollIntoView()
                      return scrollY>0 && toggle.getBoundingClientRect().top===12
                    })()
                    """), "width control stays in view while scrolled")
                check(rendered("""
                    (() => {
                      if (document.body.offsetWidth===980) toggle.click()
                      return document.body.offsetWidth===document.documentElement.clientWidth &&
                        firstHeading===document.querySelector('h1') && toggle.title==='Restore Reading Width' &&
                        toggle.querySelector('path').getAttribute('d')!==iconPath &&
                        Math.abs(targetLine.getBoundingClientRect().top)<90
                    })()
                    """), "expand without parsing again or losing reading position")
                snapshot("-wide")
                resize(820)
                check(rendered("innerWidth===820 && toggle.offsetWidth===0 && document.body.offsetWidth<=820"), "narrow full-width mode has no redundant action")
                resize(1210)
                check(rendered("innerWidth===1210 && toggle.offsetWidth>0 && document.body.offsetWidth>980"), "remember the current view width choice")
                check(rendered("""
                    (() => {
                      if (document.body.offsetWidth>980) toggle.click()
                      return document.body.offsetWidth===980 && toggle.title==='Use Full Width' &&
                        Math.abs(targetLine.getBoundingClientRect().top)<90
                    })()
                    """), "restore reading width with the same button")
                check(rendered("""
                    (() => {
                      window.tables=document.querySelectorAll('table')
                      window.expandTable=document.querySelector('.lt-table-expand')
                      window.hover=t=>t.dispatchEvent(new MouseEvent('mouseover',{bubbles:true}))
                      window.wheelTable=(el,deltaX,deltaY,options={})=>!el.dispatchEvent(new WheelEvent('wheel',
                        {bubbles:true,cancelable:true,deltaX,deltaY,...options}))
                      window.sendPointer=(el,type,x)=>el.dispatchEvent(new PointerEvent(type,
                        {bubbles:true,pointerId:42,button:0,clientX:x}))
                      window.dragColumn=(el,delta)=>{
                        sendPointer(el,'pointerdown',300)
                        sendPointer(el,'pointermove',300+delta)
                        sendPointer(el,'pointerup',300+delta)
                      }
                      tables[0].scrollIntoView()
                      hover(tables[0])
                      return tables.length===3 && expandTable.hidden && !wheelTable(tables[0],2,70)
                    })()
                    """), "no table action or wheel interception without horizontal overflow")
                check(rendered("""
                    (() => {
                      window.small=tables[0]
                      window.smallWidth=(i=0,row=0)=>small.rows[row].cells[i].getBoundingClientRect().width
                      window.inlineGrip=small.querySelector('.lt-column-grip')
                      window.natural=[smallWidth(),smallWidth(1)]
                      const r=small.rows[0].cells[0].getBoundingClientRect()
                      return !small.querySelector('colgroup') && inlineGrip.offsetWidth>=8 &&
                        [-3,0,3].every(dx=>document.elementFromPoint(r.right+dx,r.top+r.height/2)===inlineGrip) &&
                        getComputedStyle(inlineGrip).cursor==='col-resize'
                    })()
                    """), "ordinary table separator is hit-testable without changing automatic layout")
                check(rendered("(sendPointer(inlineGrip,'pointerdown',300),sendPointer(inlineGrip,'pointermove',440),true)") &&
                      rendered("""
                        Math.abs(smallWidth()-natural[0]-140)<2 && Math.abs(smallWidth(1)-natural[1])<2 &&
                        Math.abs(smallWidth(0,1)-smallWidth())<1 && expandTable.hidden
                        """), "drag an inline column independently and keep body cells aligned")
                snapshot("-inline")
                check(rendered("(sendPointer(inlineGrip,'pointermove',492),sendPointer(inlineGrip,'pointerup',498),hover(document.body),true)") &&
                      rendered("Math.abs(smallWidth()-natural[0]-198)<2 && !small.querySelector('.lt-column-grip')"),
                      "inline pointer-up commits the last movement and the width survives mouse exit")
                check(rendered("""
                    (() => {
                      hover(small.rows[0].cells[0])
                      inlineGrip=small.querySelector('.lt-column-grip')
                      dragColumn(inlineGrip,-80)
                      return true
                    })()
                    """) && rendered("Math.abs(smallWidth()-natural[0]-118)<2"), "drag left after revisiting the table")
                check(rendered("(dragColumn(inlineGrip,1000),true)") &&
                      rendered("""
                        !expandTable.hidden && small.parentElement.scrollWidth>small.parentElement.clientWidth &&
                        document.documentElement.scrollWidth===document.documentElement.clientWidth
                        """), "widening an ordinary table creates table-local overflow and an expand button")
                check(rendered("""
                    (() => {
                      small.parentElement.scrollLeft=95
                      expandTable.click()
                      return !!document.querySelector('.lt-table-scroll .lt-column-grip')
                    })()
                    """) && rendered("""
                    (() => {
                      document.querySelector('.lt-table-close')?.click()
                      return small.parentElement.scrollLeft===95 && Math.abs(smallWidth()-natural[0]-1118)<2
                    })()
                    """), "expanding and restoring a resized inline table preserves widths and scroll")
                check(rendered("""
                    (() => {
                      hover(small)
                      inlineGrip=small.querySelector('.lt-column-grip')
                      inlineGrip.dispatchEvent(new MouseEvent('dblclick'))
                      return !small.querySelector('colgroup') && small.parentElement===document.body &&
                        Math.abs(smallWidth()-natural[0])<1 && expandTable.hidden && !wheelTable(small,2,70)
                    })()
                    """), "reset the last inline width to restore responsive layout")
                check(rendered("""
                    (() => {
                      sendPointer(inlineGrip,'pointerdown',300)
                      sendPointer(inlineGrip,'pointermove',480)
                      sendPointer(inlineGrip,'pointercancel',480)
                      return Math.abs(smallWidth()-natural[0])<1 && !small.querySelector('colgroup') &&
                        !document.body.classList.contains('lt-resizing')
                    })()
                    """), "cancel a first inline resize without leaving fixed columns")
                check(rendered("""
                    (() => {
                      window.wideTable=tables[1]
                      wideTable.scrollIntoView()
                      hover(wideTable.rows[1].cells[2])
                      const r=wideTable.getBoundingClientRect(), b=expandTable.getBoundingClientRect()
                      return wideTable.scrollWidth>wideTable.clientWidth && b.width===32 &&
                        b.right>=r.left && b.right<=r.left+12 && Math.abs(b.top-r.top)<10
                    })()
                    """), "floating action at the upper left of an overflowing table")
                check(rendered("""
                    (() => {
                      const cell=wideTable.rows[2].cells[2], top=scrollY
                      wideTable.scrollLeft=84
                      const side=wheelTable(cell,45,2) && scrollY===top && wideTable.scrollLeft===129
                      const down=wheelTable(cell,2,70) && scrollY===top+70 && wideTable.scrollLeft===129
                      const up=wheelTable(cell,-1,-70) && scrollY===top && wideTable.scrollLeft===129
                      return side && down && up && !wheelTable(cell,2,70,{ctrlKey:true}) &&
                        !wheelTable(cell,0,70,{shiftKey:true}) && !wheelTable(cell,2,70,{cancelable:false})
                    })()
                    """), "wide table follows the dominant wheel axis and leaves system gestures alone")
                check(rendered("""
                    (() => {
                      wideTable.scrollLeft=84
                      const col=wideTable.rows[0].cells[2], tail=wideTable.rows[0].cells[17]
                      const w=col.offsetWidth, last=tail.offsetWidth
                      const handle=col.querySelector('.lt-column-grip')
                      dragColumn(handle,-40)
                      const top=scrollY, cell=wideTable.rows[3].cells[2]
                      const ok=Math.abs(col.offsetWidth-w+40)<2 && Math.abs(tail.offsetWidth-last)<2 &&
                        wheelTable(cell,2,65) && scrollY===top+65 && wheelTable(cell,0,-65) && scrollY===top &&
                        wideTable.parentElement.scrollLeft===84 && !expandTable.hidden
                      handle.dispatchEvent(new MouseEvent('dblclick'))
                      return ok && wideTable.scrollLeft===84 && !wideTable.querySelector('colgroup')
                    })()
                    """), "resize an already scrolled inline table without losing offscreen column widths")
                check(rendered("(hover(expandTable.querySelector('path')), !expandTable.hidden)"),
                      "the floating action remains visible while moving onto its icon")
                snapshot("-hover")
                check(rendered("""
                    (() => {
                      hover(document.body)
                      if (!expandTable.hidden || wheelTable(wideTable,2,70)) return false
                      wideTable.scrollLeft=84
                      window.tableY=scrollY
                      window.originalTable=wideTable.outerHTML
                      hover(wideTable)
                      expandTable.click()
                      return true
                    })()
                    """), "leaving the table hides the action")
                check(rendered("""
                    (() => {
                      window.panel=document.querySelector('.lt-table-scroll')
                      window.rail=document.querySelector('.lt-table-rail')
                      window.pinned=()=>!rail.hidden && rail.offsetHeight>=12 &&
                        Math.abs(rail.getBoundingClientRect().bottom-innerHeight)<2 &&
                        Math.abs(panel.getBoundingClientRect().bottom-rail.getBoundingClientRect().top)<2 &&
                        rail.scrollWidth-rail.clientWidth===panel.scrollWidth-panel.clientWidth
                      return toggle.offsetWidth===0 && panel.firstChild===wideTable &&
                        panel.scrollWidth>panel.clientWidth && panel.scrollHeight>panel.clientHeight &&
                        pinned() && panel.scrollLeft===84 && rail.scrollLeft===84 &&
                        !wheelTable(wideTable.rows[2].cells[2],2,70)
                    })()
                    """), "same table fills the pane with the horizontal scrollbar at the bottom")
                check(rendered("""
                    (() => {
                      panel.scrollTo(289,480)
                      return panel.scrollLeft===289 && panel.scrollTop===480 &&
                        Math.abs(wideTable.querySelector('th').getBoundingClientRect().top-panel.getBoundingClientRect().top)<2
                    })()
                    """), "scroll both axes with a sticky table header")
                check(rendered("pinned() && rail.scrollLeft===289"), "horizontal gestures update the fixed scrollbar")
                check(rendered("(rail.scrollLeft=390, true)") && rendered("panel.scrollLeft===390 && panel.scrollTop===480"),
                      "drag the bottom scrollbar while halfway down without changing rows")
                snapshot("-table")
                check(rendered("""
                    (() => {
                      window.cellWidth=(i,row=0)=>wideTable.rows[row].cells[i].getBoundingClientRect().width
                      window.grip=wideTable.rows[0].cells[4].querySelector('.lt-column-grip')
                      window.beforeWidths=[cellWidth(4),cellWidth(5),rail.scrollWidth]
                      return grip.offsetWidth>=8 && getComputedStyle(grip).cursor==='col-resize' &&
                        wideTable.querySelectorAll('.lt-column-grip').length===18 &&
                        !tables[0].querySelector('.lt-column-grip')
                    })()
                    """), "expanded view has one handle per column and no stale inline controls")
                check(rendered("(sendPointer(grip,'pointerdown',300),sendPointer(grip,'pointermove',396),true)") &&
                      rendered("""
                        Math.abs(cellWidth(4)-beforeWidths[0]-96)<2 && Math.abs(cellWidth(5)-beforeWidths[1])<2 &&
                        Math.abs(cellWidth(4,48)-cellWidth(4))<1 && Math.abs(rail.scrollWidth-beforeWidths[2]-96)<2 &&
                        panel.scrollLeft===390 && panel.scrollTop===480 && pinned()
                        """), "live drag changes one column and the scrollbar extent without moving the viewport")
                snapshot("-drag")
                check(rendered("(sendPointer(grip,'pointerup',396),dragColumn(grip,-900),true)") &&
                      rendered("cellWidth(4)>=63 && cellWidth(4)<=65 && !grip.classList.contains('lt-dragging') && pinned()"),
                      "clamp narrow columns and release the drag")
                check(rendered("(grip.dispatchEvent(new MouseEvent('dblclick')),true)") &&
                      rendered("Math.abs(cellWidth(4)-beforeWidths[0])<2 && pinned()"),
                      "double click restores the original column width")
                check(rendered("(grip.dispatchEvent(new KeyboardEvent('keydown',{key:'ArrowRight'})),true)") &&
                      rendered("Math.abs(cellWidth(4)-beforeWidths[0]-8)<2 && pinned()"), "keyboard resizing")
                check(rendered("(sendPointer(grip,'pointerdown',300),sendPointer(grip,'pointermove',360),sendPointer(grip,'pointercancel',360),true)") &&
                      rendered("Math.abs(cellWidth(4)-beforeWidths[0]-8)<2 && !grip.classList.contains('lt-dragging')"),
                      "cancelling a drag clears a pending frame")
                check(rendered("""
                    (() => {
                      document.querySelector('.lt-table-close')?.click()
                      return wideTable.outerHTML===originalTable && getComputedStyle(wideTable).display==='block'
                    })()
                    """), "restore the original inline layout when leaving a resized table")
                check(rendered("(hover(wideTable),expandTable.click(),true)") &&
                      rendered("Math.abs(cellWidth(4)-beforeWidths[0]-8)<2 && pinned()"),
                      "preserve resized columns on reopening this table")
                check(rendered("(panel.scrollTo(390,480),true)") && rendered("rail.scrollLeft===390"), "resume scrolling")
                check(rendered("(panel.scrollTop=panel.scrollHeight,true)") && rendered("pinned() && panel.scrollTop>480"),
                      "horizontal scrollbar stays put on the last row")
                resize(960)
                check(rendered("innerWidth===960 && pinned() && rail.scrollLeft===390"),
                      "update scrollbar extent when the viewport width changes")
                resize(1210)
                check(rendered("innerWidth===1210 && pinned()"), "recompute scrollbar extent on restore")
                // Markdown can contain a raw HTML table with inline overflow
                // rules. Its own horizontal scroller must not follow the rows.
                check(rendered("""
                    (() => {
                      document.querySelector('.lt-table-close')?.click()
                      wideTable.style.cssText="display:block;max-width:100%;overflow:auto"
                      wideTable.scrollLeft=84
                      hover(wideTable)
                      expandTable.click()
                      return true
                    })()
                    """), "expand an embedded HTML table with a scrolling style")
                snapshot("-nested")
                check(rendered("""
                    panel.scrollHeight>panel.clientHeight && panel.scrollWidth>panel.clientWidth &&
                    wideTable.scrollWidth<=wideTable.clientWidth+1 && panel.scrollTop===0 && pinned()
                    """), "horizontal overflow belongs to the viewport even for a styled Markdown table")
                _ = rendered("(wideTable.removeAttribute('style'),true)")
                check(rendered("""
                    (() => {
                      document.querySelector('.lt-table-close')?.click()
                      return !document.querySelector('.lt-table-sheet') && toggle.offsetWidth>0 &&
                        document.querySelectorAll('table')[1]===wideTable && wideTable.scrollLeft===84 && Math.abs(scrollY-tableY)<2
                    })()
                    """), "restore the document and inline table scroll offsets")
                check(rendered("""
                    (() => {
                      if (!document.querySelector('.lt-table-sheet')) {
                        tables[2].scrollIntoView()
                        hover(tables[2])
                        if (expandTable.hidden) return false
                        expandTable.click()
                      }
                      return panel.firstChild===tables[2] && panel.scrollWidth===panel.clientWidth && panel.scrollTop===0 && rail.hidden
                    })()
                    """), "a short table that fits after expansion needs no horizontal scrollbar")
                snapshot("-short")
                check(rendered("(window.shortGrip=tables[2].querySelector('.lt-column-grip'),dragColumn(shortGrip,150),true)") &&
                      rendered("pinned() && panel.scrollWidth>panel.clientWidth && panel.scrollHeight===panel.clientHeight"),
                      "widening a column reveals a bottom scrollbar on a short table")
                check(rendered("(shortGrip.dispatchEvent(new MouseEvent('dblclick')),true)") &&
                      rendered("rail.hidden && panel.scrollWidth===panel.clientWidth"), "hide the scrollbar when columns fit again")
                if let window = controller.window,
                   let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                       windowNumber: window.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                       isARepeat: false, keyCode: 53) {
                    window.makeFirstResponder(webView)
                    app.sendEvent(escape)
                }
                check(controller.preview != nil && rendered("!document.querySelector('.lt-table-sheet')"),
                      "Escape closes just the table")
                check(rendered("(hover(tables[2]),!expandTable.hidden)"), "reopen action after Escape")
                check(rendered("(toggle.click(),true)") && rendered("expandTable.hidden && tables[2].scrollWidth===tables[2].clientWidth"),
                      "hide table action when the wider layout removes overflow")
                check(rendered("(toggle.click(),hover(tables[2]),!expandTable.hidden)"),
                      "restore table action when returning to reading width")
                resize(790)
                controller.layoutChrome()
                check(editor.frame.size == sourceSize && webView?.frame.width == 790 &&
                      controller.preview?.view === webView, "resize full preview without reflowing the hidden editor")
                if CommandLine.arguments.contains("--profile-preview") {
                    controller.toggleSplit(nil)
                    stage("split")
                    click()
                }
                controller.undo(nil)
                controller.cut(nil)
                controller.paste(nil)
                check(document.isDirty && (try? String(contentsOf: md, encoding: .utf8)) == original, "read-only preview leaves disk untouched")
                click()
            }
            spin(0.2)
            check(controller.preview == nil && webView == nil, "release on return")
            check(editor.frame.width == controller.editorAreaFrameForPreview.width &&
                  editor.frame.maxY == controller.editorAreaFrameForPreview.height, "restore source at the final window size")
            check(!editor.isHidden && controller.window?.firstResponder === editor && scroll > 0 && editor.scrollY == scroll &&
                selection.items == document.selections.items, "restore selection, scroll and focus")
            stage("closed")
            controller.undo(nil)
            check(!document.isDirty, "undo history intact")
            board.setData(png, forType: .png)
            controller.paste(nil)
            click()
            check(rendered("Array.from(document.images).some(i => i.src.includes('/assets/') && i.naturalWidth === 1)"),
                  "unsaved inline image")
            check(!manager.fileExists(atPath: folder.appendingPathComponent("assets").path), "no assets written")
            controller.escapePressed()
            check(controller.preview == nil && controller.activeRich != nil, "return to image editor")
            controller.saveDocument(nil)
            let reopened = try Document.load(url: md)
            check(reopened.richText != nil, "reopen saved inline image")
            controller.addTab(document: reopened)
            click()
            check(rendered("document.querySelector('img[alt=image]')?.naturalWidth === 1"), "render saved assets")

            let diagrams = Document(string: AIWorkspaceTest.diagramExample)
            diagrams.selectSyntax(named: "Markdown")
            controller.addTab(document: diagrams)
            click()
            check(rendered("document.querySelector('.lt-mermaid img')?.naturalWidth>0 && document.querySelector('.lt-svg img')?.naturalWidth===360 && !globalThis.mermaid"), "offline Mermaid and fenced SVG preview")
            snapshot("-graphics")
            check(rendered("(()=>{const frame=document.querySelector('.lt-mermaid');if(!frame?.querySelector('img'))return false;frame.querySelector('button').click();return !frame.querySelector('pre').hidden})()"),"show Mermaid source")
            let moreGraphics = #"""
            <svg width="90" height="20" onload="document.body.remove()">
              <rect width="90" height="20"/>
            </svg>

            Inline <svg width="14" height="14"></svg> image and `<svg>code</svg>`.

            ~~~mermaid
            not-a-chart
            ~~~

            ```Mermaid
            sequenceDiagram
              A->>B: Hello
            ```

            ~~~xml
            <svg width="42" height="18"/>
            ~~~
            """#
            diagrams.selections.setPrimary(Selection(0,diagrams.length))
            diagrams.insertPastedText(moreGraphics)
            controller.preview?.scheduleUpdate(for:diagrams)
            check(rendered("document.querySelector('.lt-svg img')?.naturalWidth===90 && document.querySelector('img.lt-inline-svg')?.naturalWidth===14 && !document.querySelector('[onload]') && document.querySelector('p code')?.textContent==='<svg>code</svg>'"),"raw and inline SVG in Markdown without active markup")
            check(rendered("document.querySelector('.lt-mermaid.lt-source pre')?.textContent.includes('not-a-chart') && document.querySelector('.lt-mermaid img')?.naturalWidth>0"),"invalid Mermaid falls back without breaking subsequent charts")
            snapshot("-recovery")
            check(rendered("Array.from(document.querySelectorAll('.lt-svg img')).some(img=>img.naturalWidth===42)"), "SVG in XML fences")
            controller.escapePressed()

            let chart = folder.appendingPathComponent("flow.mmd")
            let flow = "flowchart LR\n  A[提交代码] --> B{测试通过}\n  B -->|是| C[发布]\n  B -->|否| A"
            try flow.write(to: chart, atomically: true, encoding: .utf8)
            controller.open(urls: [chart])
            check(controller.activeDocument.syntax.name == "Mermaid" && controller.preview == nil &&
                  bar.previewButton != nil, "mmd defaults to highlighted source with preview available")
            click()
            let chartReady = "document.querySelector('body > .lt-mermaid > img')?.naturalWidth > 0 && !document.querySelector('svg, .lt-width') && !globalThis.mermaid"
            check(rendered(chartReady), "standalone Mermaid renders an isolated image without Markdown controls")
            snapshot("-mermaid")
            controller.toggleSplit(nil)
            let graph = controller.activeDocument
            graph.selections.setPrimary(Selection(0, graph.length))
            graph.insertPastedText("not-a-chart\n<script>document.body.remove()</script>")
            controller.activeEditorForPreview.afterEdit()
            check(controller.split?.live != nil && rendered("document.querySelector('.lt-source pre')?.textContent.includes('<script>') && !document.querySelector('script')"),
                  "invalid Mermaid in a live split falls back to inert source")
            graph.selections.setPrimary(Selection(0, graph.length))
            graph.insertPastedText("sequenceDiagram\n  A->>B: Hello")
            controller.activeEditorForPreview.afterEdit()
            check(rendered(chartReady + " && document.querySelector('pre').textContent.startsWith('sequenceDiagram')") &&
                  (try? String(contentsOf: chart, encoding: .utf8)) == flow, "live Mermaid recovers from unsaved edits")
            controller.toggleSplit(nil)

            let draft = Document(string: String(repeating: "x", count: 50_001))
            controller.addTab(document: draft)
            let syntax = NSMenuItem()
            syntax.representedObject = "Mermaid"
            controller.chooseSyntax(syntax)
            check(bar.previewButton != nil, "selecting Mermaid enables preview on an untitled document")
            controller.toggleSplit(nil)
            check(rendered("document.querySelector('body > pre')?.textContent.length === 50001 && !document.querySelector('.lt-graphic')"),
                  "oversized Mermaid keeps the full source without invoking the renderer")
            syntax.representedObject = "Plain Text"
            controller.chooseSyntax(syntax)
            check(controller.split == nil && bar.previewButton == nil, "switching back to text closes the Mermaid preview")

            let external = root.appendingPathComponent("outside.png")
            try png.write(to: external)
            try manager.createSymbolicLink(at: folder.appendingPathComponent("link.png"), withDestinationURL: external)
            try "p { color: rgb(11, 22, 33) }".write(to: folder.appendingPathComponent("local.css"), atomically: true, encoding: .utf8)
            try manager.copyItem(atPath: "/System/Library/Fonts/Monaco.ttf", toPath: root.appendingPathComponent("test.ttf").path)
            try "@font-face {font-family: Fixture; src: url(test.ttf)} p {font-family: Fixture}".write(
                to: root.appendingPathComponent("parent.css"), atomically: true, encoding: .utf8)
            try "p {letter-spacing: 3px}".write(to: root.appendingPathComponent("remote.css"), atomically: true, encoding: .utf8)
            // Exercise real network loading without contacting any external service.
            let server = Process(), pipe = Pipe()
            server.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            server.currentDirectoryURL = root
            server.arguments = ["-u", "-c", """
            from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
            class Handler(SimpleHTTPRequestHandler):
                def do_GET(self):
                    if self.headers.get('Referer') or self.path not in ('/outside.png', '/remote.css'):
                        return self.send_error(403)
                    super().do_GET()
            server = ThreadingHTTPServer(('127.0.0.1', 0), Handler)
            print(server.server_port)
            server.serve_forever()
            """]
            server.standardOutput = pipe
            server.standardError = FileHandle.nullDevice
            try server.run()
            defer { if server.isRunning { server.terminate(); server.waitUntilExit() } }
            let port = String(decoding: pipe.fileHandleForReading.availableData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            guard Int(port) != nil else { print("preview FAIL HTTP fixture"); return 1 }
            let base = "http://127.0.0.1:" + port
            var opened: URL?
            controller.openExternalLink = { opened = $0 }
            let page = """
            <html><head><link rel="stylesheet" href="local.css"><style>p {font-size: 19px}</style>
            <link rel="stylesheet" href="../parent.css"><link rel="stylesheet" href="\(base)/remote.css">
            <meta http-equiv="refresh" content="0; url=https://example.invalid">
            </head><body><p onclick="alert(1)">测试</p><script>document.body.remove()</script>
            <iframe src="about:blank"></iframe><img src="link.png"><img src="\(base)/outside.png">
            <img src="../outside.png"><img src="\(external.absoluteString)"><img src="\(external.path)">
            <form><button>Submit</button></form><a href="javascript:alert(1)">no</a>
            <a href="custom:launch">no</a><a href="https://example.invalid/page?q=1#part" target="_blank">web</a></body></html>
            """
            try page.write(to: html, atomically: true, encoding: .utf8)
            controller.open(urls: [html])
            check(controller.preview == nil && bar.previewButton != nil, "switching tabs releases preview")
            controller.activeDocument.insertPastedText("<!-- unsaved -->")
            controller.activeEditorForPreview.afterEdit()
            click()
            check(rendered("document.querySelector('p')?.textContent === '测试' && getComputedStyle(document.querySelector('p')).color === 'rgb(11, 22, 33)' && getComputedStyle(document.querySelector('p')).fontSize === '19px'"), "HTML with local and embedded CSS")
            check(rendered("!document.querySelector('.lt-width')"), "HTML has no Markdown width control")
            check(rendered("document.images.length === 5 && Array.from(document.images).every(i => i.naturalWidth === 1)"),
                  "HTML loads parent, absolute, file URL, symlink and HTTP images")
            check(rendered("getComputedStyle(document.querySelector('p')).letterSpacing === '3px' && Array.from(document.fonts).some(f => f.status === 'loaded')"),
                  "remote CSS and a font relative to a parent stylesheet")
            check(rendered("!document.querySelector('script,iframe,[onclick],meta[http-equiv=refresh i],form') && document.querySelectorAll('a[href]').length === 1") && opened == nil,
                  "no script, refresh, form, unsafe scheme or automatic launch")
            check(followLink("a[href]") { opened?.absoluteString == "https://example.invalid/page?q=1#part" } &&
                  controller.activeDocument.url == html && controller.preview != nil, "HTML hands external links to the browser")
            controller.saveDocument(nil)
            check(controller.preview != nil && !controller.activeDocument.isDirty &&
                  (try? String(contentsOf: html, encoding: .utf8)) == "<!-- unsaved -->" + page, "save the source from preview")
            controller.showFind(nil)
            check(controller.preview == nil && controller.findPanel?.isHidden == false, "find returns to source")
            controller.hideFindPanel()
            click()
            controller.toggleHex(nil)
            check(controller.preview == nil && bar.previewButton == nil, "hex mode hides preview")
            for _ in 0..<12 { controller.newDocument() }
            controller.open(urls: [md])
            controller.window?.setContentSize(NSSize(width: 480, height: 400))
            controller.window?.contentView?.layoutSubtreeIfNeeded()
            guard let button = bar.previewButton else { return 1 }
            let arrows = bar.subviews.compactMap { $0 as? NSButton }.filter {
                !$0.isHidden && !bar.creationButtons.contains($0) && $0 !== button && $0 !== bar.splitButton
            }
            check(arrows.count == 2 && arrows.allSatisfy { $0.frame.maxX <= bar.newTabButton.frame.minX } &&
                  bar.newTabButton.frame.maxX == bar.creationButtons.first { $0.identifier?.rawValue == PluginLibrary.aiID }?.frame.minX &&
                  bar.creationButtons.allSatisfy { !$0.isHidden && $0.frame.maxX <= bar.windowDragView.frame.minX } &&
                  bar.windowDragView.frame.width >= 60 &&
                  button.frame.minX >= bar.windowDragView.frame.maxX && button.frame.maxX <= bar.splitButton.frame.minX &&
                  bar.splitButton.frame.maxX <= bar.bounds.width, "overflow controls, drag area, eye, split and AI Hub do not overlap")
            click()
            check(rendered("matchMedia('(prefers-color-scheme: dark)').matches && document.body.classList.contains('markdown-body')"),
                  "dark editor theme")
            SettingsStore.shared.mutate { $0.language = "zh-Hans"; $0.colorScheme = "Light" }
            check(rendered("document.querySelector('.lt-width')?.title==='使用全宽'"), "localize the current width control")
            check(button.toolTip == "返回编辑" && button.title.isEmpty &&
                  rendered("matchMedia('(prefers-color-scheme: light)').matches"), "live language and light theme")
            if let window = controller.window,
               let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                   windowNumber: window.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                   isARepeat: false, keyCode: 53) {
                app.sendEvent(escape)
            }
            check(controller.preview == nil && button.toolTip == "显示预览", "Escape from the web view")
            for _ in 0..<4 {
                controller.tabBarDidTogglePreview()
                controller.tabBarDidTogglePreview()
            }
            spin(0.1)
            check(controller.preview == nil && !controller.activeEditorForPreview.isHidden, "close during navigation")
            controller.addTab(document: Document(string: "", url: folder.appendingPathComponent("input.md")))
            controller.activeEditorForPreview.setMarkedText("# 中文", selectedRange: NSRange(location: 4, length: 0),
                replacementRange: NSRange(location: NSNotFound, length: 0))
            click()
            check(rendered("document.querySelector('h1')?.textContent === '中文'"), "commit marked input before rendering")
            click()
            check(controller.activeDocument.string(in: 0..<controller.activeDocument.length) == "# 中文",
                  "commit marked input exactly once")
            controller.window?.setContentSize(NSSize(width: 1100, height: 620))
            let current = controller.activeDocument
            let sourceEditor = controller.activeEditorForPreview
            weak var liveView: NSView?
            autoreleasepool {
                click()
                liveView = controller.preview?.view
                check(rendered("innerWidth>980 && (document.body.offsetWidth>980 || (document.querySelector('.lt-width').click(), document.body.offsetWidth>980))"), "expand before live preview")
                snapshot("-light")
                bar.splitButton.performClick(nil)
                check(rendered("innerWidth<980 && document.querySelector('.lt-width')?.offsetWidth===0"), "threshold uses the pane width in a split")
                check(controller.preview == nil && controller.split?.live?.view === liveView &&
                      !sourceEditor.isHidden && sourceEditor.frame.maxX < (liveView?.frame.minX ?? 0) &&
                      controller.window?.firstResponder === sourceEditor, "turn full preview into a split")
                check(rendered("document.querySelector('h1')?.textContent === '中文'"), "split renders current buffer")
                if let window = controller.window, let divider = controller.split?.divider,
                   let area = divider.superview, let live = controller.split?.live {
                    func event(_ kind: NSEvent.EventType, x: CGFloat, clicks: Int = 1) -> NSEvent {
                        let point = area.convert(NSPoint(x: x, y: divider.frame.midY), to: nil)
                        return NSEvent.mouseEvent(with: kind, location: point, modifierFlags: [],
                            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                            context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!
                    }
                    func drag(to x: CGFloat, releaseAt finalX: CGFloat? = nil) {
                        let down = event(.leftMouseDown, x: divider.frame.minX + 3)
                        check(window.contentView?.hitTest(down.locationInWindow) === divider, "divider remains reachable")
                        divider.mouseDown(with: down)
                        divider.mouseDragged(with: event(.leftMouseDragged, x: x + 3))
                        divider.mouseUp(with: event(.leftMouseUp, x: (finalX ?? x) + 3))
                        check(window.areCursorRectsEnabled, "preview divider releases cursor tracking")
                    }
                    func collapsed() -> Bool {
                        sourceEditor.isHidden && divider.frame.minX == 0 && divider.frame.width == 7 &&
                            live.view.frame.minX == 7 && live.view.frame.maxX == area.bounds.maxX &&
                            controller.split?.live === live
                    }
                    drag(to: 61)
                    check(!sourceEditor.isHidden && sourceEditor.frame.width == 61, "drag up to the snap threshold")
                    drag(to: 63, releaseAt: 60)
                    check(collapsed() && live.hasFocus, "snap to preview and focus it at 60 points")
                    controller.toggleSidebar()
                    window.setContentSize(NSSize(width: 700, height: 500))
                    controller.layoutChrome()
                    check(collapsed(), "resize and sidebar preserve the collapsed source")
                    window.makeFirstResponder(nil)
                    controller.undo(nil)
                    check(current.string(in: 0..<current.length) == "# 中文" && !controller.isTextEditor,
                          "hidden source stays read-only even if preview loses focus")
                    drag(to: 58, releaseAt: 61)
                    check(!sourceEditor.isHidden && sourceEditor.frame.width == 61,
                          "release above the threshold expands the source")
                    drag(to: 200)
                    check(!sourceEditor.isHidden && sourceEditor.frame.width == 200 &&
                          window.firstResponder === sourceEditor, "drag the handle right to resume editing")
                    controller.toggleSidebar()
                    window.setContentSize(NSSize(width: 1100, height: 620))
                    controller.layoutChrome()
                    drag(to: -50)
                    check(collapsed(), "drag past the left edge")
                    divider.mouseDown(with: event(.leftMouseDown, x: divider.frame.midX, clicks: 2))
                    check(!sourceEditor.isHidden && abs(sourceEditor.frame.width - live.view.frame.width) <= 1 &&
                          window.firstResponder === sourceEditor, "double click restores equal panes and editing")
                    drag(to: 0)
                    controller.showFind(nil)
                    check(!sourceEditor.isHidden && controller.split?.live === live,
                          "find reveals the source without replacing the preview")
                    controller.hideFindPanel()
                } else { check(false, "live preview divider") }
                controller.window?.makeFirstResponder(liveView)
                controller.cut(nil)
                controller.undo(nil)
                check(current.string(in: 0..<current.length) == "# 中文", "read-only pane cannot edit the other side")
                controller.window?.makeFirstResponder(sourceEditor)
                for i in 1...10 {
                    current.selections.setPrimary(Selection(0, current.length))
                    current.insertPastedText("# 版本 \(i)")
                    sourceEditor.afterEdit()
                }
                check(rendered("document.querySelector('h1')?.textContent === '版本 10' && document.head.querySelectorAll('style').length === 1") &&
                      controller.split?.live?.view === liveView, "latest edit wins without reloading the web view")
                controller.undo(nil)
                check(rendered("document.querySelector('h1')?.textContent === '版本 9'"), "live undo")
                controller.redo(nil)
                check(rendered("document.querySelector('h1')?.textContent === '版本 10'"), "live redo")
                current.insertPastedText("\n\n- [x] done")
                sourceEditor.afterEdit()
                check(rendered("document.querySelector('li.task-list-item input')?.checked && getComputedStyle(document.querySelector('li')).listStyleType === 'none'"), "task list has one checkbox marker")
                click()
                check(controller.split == nil && controller.preview?.view === liveView, "eye expands the same preview")
                check(rendered("document.querySelectorAll('.lt-width').length===1 && document.body.offsetWidth>980 && document.querySelector('.lt-width').title==='恢复阅读宽度'"), "retain width across edits and reuse a single control")
                bar.splitButton.performClick(nil)
                board.clearContents()
                board.setData(png, forType: .png)
                controller.paste(nil)
                check(controller.activeRich != nil && rendered("document.images[0]?.naturalWidth === 1"), "paste image into a split")
                controller.split?.divider.move?(0)
                check(controller.activeRich?.isHiddenOrHasHiddenAncestor == true, "collapse the rich text source")
                bar.splitButton.performClick(nil)
                check(controller.activeRich?.isHiddenOrHasHiddenAncestor == false &&
                      controller.window?.firstResponder === controller.activeRich, "merge restores the rich text source")
            }
            spin(0.2)
            check(controller.split == nil && liveView == nil && controller.activeDocument === current &&
                  controller.activeRich != nil, "merge releases the web view and preserves the editor")
            controller.addTab(document: Document(string: "<p>One</p>", url: html))
            controller.toggleSplit(nil)
            check(rendered("document.querySelector('p')?.textContent === 'One'"), "HTML split")
            let webpage = controller.activeDocument
            webpage.selections.setPrimary(Selection(0, webpage.length))
            webpage.insertPastedText("<style>h2 {font-size:25px}</style><h2>Two</h2><script>document.body.remove()</script>")
            controller.activeEditorForPreview.afterEdit()
            check(rendered("!document.querySelector('p,script') && document.querySelector('h2')?.textContent === 'Two' && getComputedStyle(document.querySelector('h2')).fontSize === '25px'"), "live HTML sanitization and CSS")
            guard let htmlIndex = controller.tabs.firstIndex(where: { $0.document === webpage }) else { return 1 }
            controller.split?.divider.move?(0)
            check(controller.activeEditorForPreview.isHidden, "collapse the HTML source")
            controller.newDocument()
            check(controller.split == nil && bar.previewButton == nil && !bar.splitActive, "leaving live preview removes the split")
            controller.selectTab(at: htmlIndex)
            check(controller.activeEditorForPreview.isHidden && controller.split?.sourceCollapsed == true &&
                  controller.split?.live?.hasFocus == true && rendered("document.querySelector('h2')?.textContent === 'Two'"),
                  "returning to a collapsed live preview restores its content and focus")
            controller.toggleSplit(nil)

            let readme = #selector(MainWindowController.openReadme(_:))
            check(app.mainMenu?.items.compactMap(\.submenu).flatMap(\.items).contains { $0.action == readme } == true,
                  "README action in Help")
            // A project's own README links resolve beside the user's file.
            let userGuide = folder.appendingPathComponent("README.md")
            let localTarget = folder.appendingPathComponent("readme_cn.md")
            let content = String(repeating: "line\n\n", count: 90) + "# 章节\n\nLocal guide\n\n" + String(repeating: "after\n\n", count: 40)
            try content.write(to: localTarget, atomically: true, encoding: .utf8)
            let local = """
            <link rel="stylesheet" href="\(base)/remote.css">

            [中文](readme_cn.md#章节) [Web](https://example.invalid/) [Title](#title)

            ![parent](../outside.png) ![remote](\(base)/outside.png)

            # Title
            """
            controller.addTab(document: Document(string: local, url: userGuide))
            click()
            check(rendered("""
                document.querySelectorAll('a[href]').length === 3 && document.images.length === 2 &&
                Array.from(document.images).every(i => i.naturalWidth === 1) &&
                getComputedStyle(document.querySelector('p')).letterSpacing === '3px'
                """), "Markdown loads remote CSS and both parent and remote images")
            check(followLink("a[href=\"#title\"]") { rendered("location.hash === '#title'") }, "same-page anchor")
            check(followLink("a[href^=\"https:\"]") { opened?.absoluteString == "https://example.invalid/" },
                  "Markdown hands links to the browser")
            guard followLink("a[href^=\"readme_cn.md\"]", until: { controller.activeDocument.url == localTarget }) else {
                print("preview FAIL follow local Markdown")
                return 1
            }
            check(rendered("document.querySelector('h1')?.textContent === '章节' && window.scrollY > 0"),
                  "linked file opens in preview at its Unicode fragment")
            controller.closeTab()
            controller.closeTab()

            // Simulate a previous installation, without touching a real user's files.
            var legacy: URL?
            let custom = "# Local guide\n"
            if let home = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] {
                let url = EditorSettings.supportDirectory.appendingPathComponent("README.md")
                let temp = manager.temporaryDirectory.resolvingSymlinksInPath().pathComponents
                let profile = AppPaths.current.home.resolvingSymlinksInPath()
                guard profile.path == URL(fileURLWithPath: home).resolvingSymlinksInPath().path,
                      profile.pathComponents.starts(with: temp), !manager.fileExists(atPath: url.path) else {
                    print("preview FAIL README test requires a fresh temporary home")
                    return 1
                }
                try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(custom.utf8).write(to: url, options: .withoutOverwriting)
                legacy = url
            }
            defer { if let legacy { try? manager.removeItem(at: legacy) } }
            guard let url = HelpPage.readme.url, let chinese = HelpPage.chinese.url else { return 1 }
            func charts(_ suffix: String) -> String {
                """
                (() => {
                  const images = Array.from(document.images)
                  const names = ['search_memory', 'launch_time', 'editing_latency', 'resident_memory']
                  return images.length === names.length && names.every(name =>
                    images.some(img => img.complete && img.naturalWidth > 0 && img.naturalHeight > 0 &&
                      img.src.includes(name + '\(suffix).svg')))
                })()
                """
            }
            let originalGuide = try String(contentsOf: url, encoding: .utf8)
            let project = controller.projectRoot
            app.sendAction(readme, to: controller, from: nil)
            let count = controller.tabs.count
            check(controller.activeDocument.url == url && controller.preview != nil &&
                  rendered("""
                    document.querySelector('h1')?.textContent === 'LightningText' &&
                    document.querySelector('a')?.getAttribute('href') === 'readme_cn.md' &&
                    document.querySelector('a')?.textContent === '简体中文' &&
                    !!document.querySelector('table') && document.images.length === 0 &&
                    !!document.querySelector('a[href^="https:"]')
                    """), "Help shows tables and the language link without bundled screenshots")
            let originalPreview = controller.preview
            app.sendAction(readme, to: controller, from: nil)
            check(controller.tabs.count == count && controller.preview === originalPreview, "reuse English preview")

            func follow(_ page: HelpPage) -> Bool {
                followLink("a[href=\"\(page.rawValue)\"]") { controller.activeDocument.url == page.url && controller.preview != nil }
            }
            guard follow(.chinese) else { print("preview FAIL follow Chinese README"); return 1 }
            check(controller.activeDocument.url == chinese && controller.tabs.count == count + 1 &&
                  rendered("document.querySelector('h1')?.textContent === 'LightningText 闪电文本' && document.querySelector('a')?.textContent === 'English' && document.images.length === 0 && !!document.querySelector('table')"),
                  "Chinese preview renders offline")
            check(follow(.comparison) && rendered("""
                document.querySelector('h1')?.textContent.includes('Sublime Text') &&
                \(charts("")) && document.querySelectorAll('table').length >= 3
                """), "Chinese comparison shows all four offline charts and benchmark tables")
            controller.closeTab()
            app.sendAction(readme, to: controller, from: nil)
            _ = follow(.chinese)
            check(follow(.readme) && controller.tabs.count == count + 1 &&
                  rendered("document.querySelector('h1')?.textContent === 'LightningText'"), "return link reuses English tab")
            check(follow(.chinese) && controller.tabs.count == count + 1, "reuse Chinese tab")
            check(follow(.protocolGuide) && rendered("document.querySelector('h1')?.textContent === 'LightningText 插件协议'"),
                  "README opens the bundled plug-in protocol")
            check(followLink(#"a[href="README.en.md"]"#) { controller.activeDocument.url == HelpPage.protocolEnglish.url }
                  && rendered("document.querySelector('h1')?.textContent === 'LightningText Plug-in Protocol'"),
                  "switch from the legacy protocol location to English")
            check(followLink(#"a[href="README.md"]"#) { controller.activeDocument.url == HelpPage.protocolGuide.url },
                  "English protocol returns to the bundled Chinese guide")
            controller.closeTab()
            controller.closeTab()
            app.sendAction(readme, to: controller, from: nil)
            check(follow(.protocolEnglish) && rendered("document.querySelector('h1')?.textContent === 'LightningText Plug-in Protocol'"),
                  "README opens the English plug-in protocol offline")
            controller.closeTab()
            app.sendAction(readme, to: controller, from: nil)
            check(follow(.guide) && rendered("document.querySelector('h1')?.textContent === 'LightningText User Guide' && document.images.length === 0"),
                  "README opens the detailed guide offline")
            controller.closeTab()
            app.sendAction(readme, to: controller, from: nil)
            check(follow(.comparisonEnglish) && rendered("""
                document.querySelector('h1')?.textContent.includes('Sublime Text') &&
                \(charts("_en")) && document.querySelectorAll('table').length >= 3
                """), "English comparison shows all four offline charts and benchmark tables")
            controller.closeTab()
            app.sendAction(readme, to: controller, from: nil)
            controller.escapePressed()
            controller.toggleHex(nil)
            check(controller.activeHex != nil, "README in hex mode")
            app.sendAction(readme, to: controller, from: nil)
            check(controller.activeHex == nil && controller.tabs.count == count + 1 &&
                  rendered("document.querySelector('h1')?.textContent === 'LightningText'"), "Help returns a hex tab to preview")
            controller.escapePressed()
            let guide = controller.activeDocument
            guide.selections.setPrimary(.caret(0))
            guide.insertPastedText("# Draft\n\n")
            controller.activeEditorForPreview.afterEdit()
            controller.selectTab(at: htmlIndex)
            app.sendAction(readme, to: controller, from: nil)
            check(controller.activeDocument === guide && guide.isDirty && controller.tabs.count == count + 1 &&
                  rendered("document.querySelector('h1')?.textContent === 'Draft'") && controller.projectRoot == project &&
                  (try? String(contentsOf: url, encoding: .utf8)) == originalGuide,
                  "Help preserves open edits and the current project without changing the bundle")
            if let legacy {
                check((try? String(contentsOf: legacy, encoding: .utf8)) == custom, "legacy README is untouched")
            }

            // Use real files and a separate window, including a draft with no file URL.
            let session = root.appendingPathComponent("preview-session.json")
            let note = folder.appendingPathComponent("view.md")
            let site = folder.appendingPathComponent("view.html")
            let plain = folder.appendingPathComponent("view.txt")
            try "# Note".write(to: note, atomically: true, encoding: .utf8)
            try "<h1>Site</h1>".write(to: site, atomically: true, encoding: .utf8)
            try "plain".write(to: plain, atomically: true, encoding: .utf8)
            let win = MainWindowController(pasteboard: board)
            win.showWindow(nil)
            defer { win.window?.orderOut(nil) }
            win.open(urls: [note, site, plain])
            guard win.tabs.count == 3 else { return 1 }
            win.selectTab(at: 0)
            weak var hiddenView: NSView?
            autoreleasepool {
                win.tabBarDidTogglePreview()
                hiddenView = win.preview?.view
                check(rendered("document.querySelector('h1')?.textContent === 'Note'", in: win), "first tab previews Markdown")
                win.showGotoAnything(nil)
                win.overlayDidCancel()
                check(win.preview?.view === hiddenView && win.preview?.hasFocus == true, "quick open keeps preview")
                win.selectTab(at: 1)
            }
            check(win.preview == nil && win.isTextEditor, "HTML starts in edit mode")
            spin(0.2)
            check(hiddenView == nil, "release inactive preview after tab switch")
            win.tabBarDidTogglePreview()
            win.selectTab(at: 2)
            check(win.preview == nil && win.split == nil && win.tabBarForPreview.previewButton == nil, "plain text has no preview state")
            win.selectTab(at: 0)
            check(win.preview?.hasFocus == true && win.activeEditorForPreview.isHidden &&
                  rendered("document.querySelector('h1')?.textContent === 'Note'", in: win), "return to Markdown in preview")
            win.escapePressed()
            win.selectTab(at: 1)
            check(rendered("document.querySelector('h1')?.textContent === 'Site'", in: win), "HTML choice independent of Markdown")
            win.selectTab(at: 0)
            check(win.preview == nil && win.isTextEditor, "Escape sticks on return")
            win.toggleSplit(nil)
            win.split?.divider.move?(0.32)
            win.split?.divider.move?(0)
            win.newDocument()
            win.activeDocument.syntax = SyntaxRegistry.syntax(named: "Markdown")
            win.activeDocument.insertPastedText("# Draft")
            win.activeEditorForPreview.afterEdit()
            win.tabBarDidTogglePreview()
            try win.saveSession(to: session)
            let state = try EditorSession.read(from: session)
            check(state.entries.map(\.previewMode) == [.live(ratio: 0.32, collapsed: true), .full, nil, .full],
                  "per-tab preview choices saved with the document entries")
            let restored = MainWindowController(pasteboard: board)
            restored.showWindow(nil)
            defer { restored.window?.orderOut(nil) }
            try restored.restoreSession(from: session)
            check(restored.preview?.hasFocus == true && restored.activeDocument.isDirty &&
                  rendered("document.querySelector('h1')?.textContent === 'Draft'", in: restored), "restore active unsaved Markdown preview")
            restored.selectTab(at: 0)
            check(restored.split?.sourceCollapsed == true && restored.split?.live?.hasFocus == true &&
                  rendered("document.querySelector('h1')?.textContent === 'Note'", in: restored), "restore collapsed live preview")
            restored.showFind(nil)
            restored.hideFindPanel()
            check(restored.tabs[0].previewMode == .live(ratio: 0.32, collapsed: false), "reveal source at its previous ratio")
            restored.selectTab(at: 1)
            check(restored.preview?.hasFocus == true && restored.tabBarForPreview.previewButton?.toolTip == L("Back to Editor") &&
                  rendered("document.querySelector('h1')?.textContent === 'Site'", in: restored), "restore inactive HTML preview")
            restored.tabBarDidTogglePreview()
            restored.selectTab(at: 2)
            try restored.saveSession(to: session)
            let saved = try EditorSession.read(from: session)
            check(saved.entries[1].previewMode == nil && saved.entries[2].previewMode == nil, "exiting preview clears the saved mode")
            try win.installSession(saved, switching: true)
            check(win.preview == nil && win.split == nil && win.tabBarForPreview.previewButton == nil, "restart on plain text stays native")
            win.selectTab(at: 0)
            check(win.split?.live != nil && win.split?.sourceCollapsed == false && win.isTextEditor, "restore expanded live preview")
            win.toggleSplit(nil)
            win.selectTab(at: 1)
            win.selectTab(at: 0)
            check(win.split == nil && win.preview == nil, "merging a live split clears only that tab's choice")
            let large = folder.appendingPathComponent("background.html")
            try ("<h1>Large</h1><!--" + String(repeating: "x", count: 1_048_576) + "-->").write(
                to: large, atomically: true, encoding: .utf8)
            func finishOpening(_ host: MainWindowController) {
                let deadline = Date().addingTimeInterval(5)
                while host.isOpeningFiles && Date() < deadline { spin(0.025) }
            }
            let previous = SettingsStore.shared.settings.previewTypes
            defer { SettingsStore.shared.mutate { $0.previewTypes = previous } }
            SettingsStore.shared.mutate { $0.previewTypes = [.html] }
            win.open(urls: [site])
            check(win.isTextEditor && win.preview == nil, "existing source tabs ignore the new default")
            win.selectTab(at: 0)
            win.tabBarDidTogglePreview()
            win.open(urls: [large])
            finishOpening(win)
            guard win.activeDocument.url == large else { print("preview FAIL large file open"); return 1 }
            check(win.preview != nil, "new background-loaded HTML opens in preview")
            try win.saveSession(to: session)
            try restored.installSession(EditorSession.read(from: session), switching: true)
            check(restored.isOpeningFiles && restored.preview == nil, "no preview for the temporary fallback tab")
            finishOpening(restored)
            check(restored.activeDocument.url == large && restored.preview?.hasFocus == true &&
                  rendered("document.querySelector('h1')?.textContent === 'Large'", in: restored),
                  "restore an asynchronously opened preview and focus its web view")
            restored.selectTab(at: 1)
            check(restored.isTextEditor && restored.preview == nil, "saved source mode overrides preview default")

            let svg = folder.appendingPathComponent("shape.SVG")
            let drawing = #"<svg xmlns="http://www.w3.org/2000/svg" width="64" height="32"><rect width="64" height="32"/></svg>"#
            try drawing.write(to: svg, atomically: true, encoding: .utf8)
            let fresh = MainWindowController(pasteboard: board)
            fresh.showWindow(nil)
            defer { fresh.window?.orderOut(nil) }
            let mixed = MainWindowController(pasteboard: board)
            mixed.open(urls: [site, note, svg])
            check(mixed.tabs.map(\.previewMode) == [.full, nil, nil], "HTML only leaves Markdown and SVG in source mode")
            SettingsStore.shared.mutate { $0.previewTypes = [.markdown, .svg] }
            let other = MainWindowController(pasteboard: board)
            other.open(urls: [note, svg, site])
            check(other.tabs.map(\.previewMode) == [.full, .full, nil], "Markdown and SVG independently enabled")
            SettingsStore.shared.mutate { $0.previewTypes = Set(PreviewType.allCases) }
            fresh.open(urls: [site, plain, note])
            check(fresh.tabs.map(\.previewMode) == [.full, nil, .full] &&
                  rendered("document.querySelector('h1')?.textContent === 'Note'", in: fresh),
                  "batch open selects preview only for supported documents")
            fresh.tabBarDidTogglePreview()
            fresh.selectTab(at: 0)
            check(rendered("document.querySelector('h1')?.textContent === 'Site'", in: fresh), "HTML defaults to preview")
            fresh.selectTab(at: 2)
            check(fresh.isTextEditor && fresh.preview == nil, "manual return to source sticks")
            fresh.open(urls: [svg], asHex: true)
            check(fresh.activeHex != nil && fresh.preview == nil, "explicit hex open takes precedence")
            fresh.closeTab()
            fresh.open(urls: [svg])
            check(rendered("document.images[0]?.naturalWidth === 64 && !document.querySelector('svg')", in: fresh),
                  "SVG opens as an isolated image")
            fresh.toggleSplit(nil)
            let vector = fresh.activeDocument
            vector.selections.setPrimary(Selection(0, vector.length))
            vector.insertPastedText(drawing.replacingOccurrences(of: "64", with: "80"))
            fresh.activeEditorForPreview.afterEdit()
            check(rendered("document.images[0]?.naturalWidth === 80", in: fresh) &&
                  (try? String(contentsOf: svg, encoding: .utf8)) == drawing, "live SVG renders unsaved edits")
            let longExtension = folder.appendingPathComponent("flow.MERMAID")
            try flow.write(to: longExtension, atomically: true, encoding: .utf8)
            fresh.open(urls: [longExtension])
            check(fresh.activeDocument.syntax.name == "Mermaid" && fresh.preview != nil &&
                  rendered(chartReady, in: fresh), "Mermaid open-in-preview preference and extension ignore case")
        } catch { print("preview FAIL \(error)"); return 1 }
        print("preview \(checks) checks, \(failures) failures")
        return failures == 0 ? 0 : 1
    }
}
#endif
