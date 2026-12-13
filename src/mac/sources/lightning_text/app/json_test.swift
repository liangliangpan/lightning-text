import AppKit

enum JSONTest {
    static func run() -> Int32 {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.mainMenu = MainMenu.build(appName: "LightningText")
        SyntaxRegistry.register(DefaultSyntaxes.all)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let controller = MainWindowController(pasteboard: board)
        controller.showWindow(nil)
        guard let window = controller.window,
              let menu = app.mainMenu?.items.compactMap(\.submenu).first(where: { $0.title == "Edit" }),
              let item = menu.item(withTitle: "Format JSON") else {
            print("json FAIL missing window or menu item")
            return 1
        }
        if app.keyWindow == nil { item.target = controller }
        var checks = 0
        var failures = 0
        func check(_ condition: Bool, _ message: String) {
            checks += 1
            if !condition {
                failures += 1
                print("json FAIL \(message)")
            }
        }
        func contents(_ doc: Document) -> String { doc.string(in: 0..<doc.length) }
        func paste(_ text: String) {
            board.clearContents()
            board.setString(text, forType: .string)
            controller.paste(nil)
        }
        let unit = SettingsStore.shared.settings.indentUnit
        let compact = #"{"z":[1,{"id":123456789012345678901234567890}],"a":-0.2500E+03,"a":"中文😀 \"\\\/\u0041,{}"}"#
        let doc = controller.activeDocument
        check(!controller.validateMenuItem(item), "empty tab disabled")
        paste(compact)
        check(controller.validateMenuItem(item), "untitled text enabled")
        menu.performActionForItem(at: menu.index(of: item))
        let pretty = contents(doc)
        check(pretty.hasPrefix("{\n\(unit)\"z\": [\n\(unit)\(unit)1,"), "menu indents in source order")
        check(pretty.contains("123456789012345678901234567890"), "large integer preserved")
        check(pretty.contains(#""a": -0.2500E+03,"#) && pretty.contains(#""a": "中文😀 \"\\\/\u0041,{}""#),
              "duplicate keys, precision, escaping and Unicode")
        check(doc.syntax.name == "JSON" && controller.tabs.count == 1, "highlight in place")
        let revision = doc.generation
        CommandCatalog.perform(id: "edit.formatJSON", on: controller)
        check(doc.generation == revision, "idempotent command palette action")
        controller.undo(nil)
        check(contents(doc) == compact && doc.selections.primary.head == doc.length, "one undo restores paste")
        controller.redo(nil)
        check(contents(doc) == pretty, "redo")
        controller.undo(nil)
        check(item.keyEquivalent.lowercased() == "f" && item.keyEquivalentModifierMask == [.option, .shift],
              "menu shortcut")
        if let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.option, .shift],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: "Ï", charactersIgnoringModifiers: "F", isARepeat: false, keyCode: 3) {
            app.sendEvent(event)
            check(contents(doc) == pretty, "Option Shift F dispatches instead of typing a character")
        } else { check(false, "create shortcut event") }

        let snippet = Document(string: "log\n  [true,null]  done")
        controller.addTab(document: snippet)
        snippet.selections.setPrimary(Selection(6, 17))
        controller.formatJSON(nil)
        check(contents(snippet) == "log\n  [\n  \(unit)true,\n  \(unit)null\n  ]  done", "format embedded selection")
        check(snippet.syntax.name == "Plain Text" && !snippet.selections.primary.isEmpty, "keep host syntax and selection")
        controller.undo(nil)
        check(!snippet.isDirty && snippet.selections.primary == Selection(6, 17), "selection undo returns to clean state")

        let multiple = Document(string: "[1] x [2]")
        controller.addTab(document: multiple)
        multiple.selections.setMany([Selection(0, 3), Selection(6, 9)])
        controller.formatJSON(nil)
        check(contents(multiple) == "[\n\(unit)1\n] x [\n\(unit)2\n]", "all selected values")
        controller.undo(nil)
        check(contents(multiple) == "[1] x [2]", "one undo for multiple values")

        let malformed = Document(string: "[1]\n😀 [1,]")
        controller.addTab(document: malformed)
        malformed.selections.setMany([Selection(0, 3), Selection(7, 11)])
        controller.formatJSON(nil)
        check(!malformed.isDirty && !malformed.undo.canUndo && contents(malformed) == "[1]\n😀 [1,]",
              "invalid selection prevents partial edits")
        check(malformed.selections.primary == .caret(10), "absolute UTF-16 error location")
        controller.toggleHex(nil)
        check(!controller.validateMenuItem(item), "hex mode disabled")
        controller.formatJSON(nil)
        check(!malformed.isDirty, "hex data untouched")

        for source in ["", "  ", "{", "[,1]", "[1,]", "{\"k\":1,}", "{x:1}", "[1 2]", "true false",
                       "{ \"a\" 0 }", "01", "-", "1.", "[1e+]", "nul", #""\q""#, #""\u12xz""#,
                       "\"a\nb\"", "\"unterminated", "[}"] {
            var parser = JSONFormatter(source, indent: "  ")
            check((try? parser.format()) == nil, "reject \(source.debugDescription)")
        }
        for source in ["true", "false", "null", "0", "-0.5e-2", #""\b\f\n\r\t\uD83D\uDE00""#, "[]", "{}"] {
            var parser = JSONFormatter(source, indent: "  ")
            check((try? parser.format()) == source, "valid token \(source)")
        }
        var deep = JSONFormatter(String(repeating: "[", count: 300) + "0" + String(repeating: "]", count: 300), indent: "\t")
        check((try? deep.format())?.contains(String(repeating: "\t", count: 300) + "0") == true, "300 levels of nesting")
        let newline = Document(string: " { \"a\" : [  ], \"b\": { } } \n")
        controller.addTab(document: newline)
        controller.formatJSON(nil)
        check(contents(newline) == "{\n\(unit)\"a\": [],\n\(unit)\"b\": {}\n}\n", "final newline and empty containers")

        let record = #"{"id":12345678901234567890,"ok":true,"tags":["blue","green"]}"#
        let large = "[" + Array(repeating: record, count: 20000).joined(separator: ",") + "]"
        let big = Document(string: large)
        controller.addTab(document: big)
        let tab = controller.tabs.last!
        func waitForFormat() {
            let deadline = Date().addingTimeInterval(20)
            while tab.formatting == .json && Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            }
            check(tab.formatting == nil, "background formatting completed")
        }
        let start = ProcessInfo.processInfo.systemUptime
        controller.formatJSON(nil)
        check(tab.formatting == .json, "large input uses a background queue")
        waitForFormat()
        check(big.lineCount == 160002 && big.lineText(0) == "[" && big.lineText(big.lineCount - 1) == "]",
              "large array fully formatted")
        print("json: \(large.utf8.count) bytes, \(big.lineCount) lines, \(Int((ProcessInfo.processInfo.systemUptime - start) * 1000)) ms")
        controller.undo(nil)
        check(contents(big) == large && !big.isDirty, "large input undo")
        controller.formatJSON(nil)
        big.insertPastedText("new")
        waitForFormat()
        check(contents(big) == "new" + large, "never overwrite edits made during formatting")
        guard let xml = menu.item(withTitle: "Format XML") else { print("json FAIL XML menu"); return 1 }
        xml.target = controller
        let declaration = #"<?xml version="1.0" encoding="UTF-16"?>"#
        let leaf = "<x attr='a>b &amp; c'>中文😀 &#65;</x>"
        let mixed = "<p><em>one</em> and <b>two</b>!</p>"
        let literal = "<a xml:space='preserve'> <b/><c/>  </a>"
        let data = "<v><![CDATA[<text> ]]> <x/></v>"
        let nodes = [leaf, mixed, literal, data, "<!-- a > b -->", "<?target test?>", "<empty/>", "<blank>  </blank>"]
        let raw = declaration + "<r>" + nodes.joined() + "</r>\n"
        let markup = Document(string: raw)
        controller.addTab(document: markup)
        menu.performActionForItem(at: menu.index(of: xml))
        check(contents(markup) == declaration + "\n<r>\n" + nodes.map { unit + $0 }.joined(separator: "\n") + "\n</r>\n",
              "preserve XML tokens, mixed content, CDATA, xml:space and encoding")
        let version = markup.generation
        CommandCatalog.perform(id: "edit.formatXML", on: controller)
        check(markup.syntax.name == "XML" && markup.generation == version, "XML syntax and idempotence")
        controller.undo(nil)
        check(contents(markup) == raw && !markup.isDirty, "XML undo")
        for invalid in ["", " \n", "not XML", "<x></z>", "<r>", "<x/><y/>", "<x>&bogus;</x>",
                        "<!DOCTYPE x [<!ENTITY a 'text'>]><x>&a;</x>", "<x a='1' a='2'/>", "<!--", "<a/><"] {
            check((try? XMLFormatter.format(invalid, indent: unit)) == nil, "reject invalid or unsupported XML \(invalid)")
        }
        let parts = Document(string: "  <a><x/></a> and <b><y/></b>")
        controller.addTab(document: parts)
        parts.selections.setMany([Selection(2, 13), Selection(18, 29)])
        controller.formatXML(nil)
        let expected = "  <a>\n  \(unit)<x/>\n  </a> and <b>\n  \(unit)<y/>\n  </b>"
        check(contents(parts) == expected && parts.selections.items.count == 2, "XML multi-selection and base indent")
        controller.undo(nil)
        parts.selections.setMany([Selection(2, 13), Selection(18, 28)])
        controller.formatXML(nil)
        check(!parts.isDirty && parts.selections.primary.start >= 18, "bad XML selection cancels all changes")
        controller.toggleHex(nil)
        check(!controller.validateMenuItem(xml), "no XML formatting in hex")
        let many = "<rows>" + String(repeating: "<row id='1'/>", count: 8000) + "</rows>"
        let rows = Document(string: many)
        controller.addTab(document: rows)
        let xmlTab = controller.tabs.last!
        controller.formatXML(nil)
        check(xmlTab.formatting == .xml && !controller.validateMenuItem(item), "large XML shares the background formatting gate")
        rows.insertPastedText("changed")
        let deadline = Date().addingTimeInterval(10)
        while xmlTab.formatting != nil && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        check(xmlTab.formatting == nil && contents(rows) == "changed" + many, "do not replace newer input with stale XML")
        let invalidXML = Document(string: "<r>\n  <x>中文😀</y>\n</r>")
        controller.addTab(document: invalidXML)
        controller.formatXML(nil)
        check(!invalidXML.isDirty && invalidXML.lineIndex(for: invalidXML.selections.primary.head) == 1,
              "report the malformed XML line without changing the document")
        print("json: \(checks - failures)/\(checks) passed")
        return failures == 0 ? 0 : 1
    }
}
