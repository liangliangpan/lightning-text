#if DEBUG || LIGHTNINGTEXT_TESTS
import AppKit

enum SuperQTest {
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
        let id = PluginLibrary.superQID
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: GameProgress.key)
        defer { defaults.set(previous, forKey: GameProgress.key) }
        defaults.removeObject(forKey: GameProgress.key)
        var checks = 0, failures = 0
        func check(_ ok: Bool, _ label: String) {
            checks += 1
            if !ok { failures += 1; print("superq FAIL", label) }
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
            if let path = ProcessInfo.processInfo.environment["LT_GAME_PREVIEW"], let window = controller.window {
                spin(0.25)
                Preview.snapshot(window: window, to: path, suffix: "-" + suffix)
            }
        }
        guard let game = lib.plugins.first(where: { $0.id == id }) else { print("superq FAIL missing"); return 1 }
        check(game.manifest.name["zh-Hans"] == "超级小Q" && game.manifest.name["en"] == "Super Q", "localized title")
        check(game.isSuperQ && !game.pinned && !game.enabled && game.manifest.defaultEnabled == false &&
              game.manifest.isTool && game.manifest.permissions == [], "default off and no grants")
        controller.newPlugin(id)
        check(controller.tabs.count == 1 && NSClassFromString("LTDiagramEditor") == nil, "disabled does not load WebKit")
        do { try lib.update(id) { $0.enabled = true } } catch { print(error); return 1 }
        check(PluginLibrary(directory: lib.directory).enabled(id) != nil, "opt-in survives launch")
        controller.window?.setContentSize(NSSize(width: 1050, height: 680))
        controller.newPlugin(id)
        controller.newPlugin(id)
        guard wait({ controller.activeWebEditor?.ready == true }) else {
            print("superq FAIL loading", js("document.body.innerText.slice(0,100)")); return 1
        }
        check(controller.tabs.count == 2, "one game tab per window")
        check(wait { js("String(window.SM?.W.renderer?.info.render.calls>0)") == "true" },
              "renders a WebGL frame · " + js("String([document.hidden,SM.W.time,SM.W.renderer.info.render.calls,SM.G.state,document.body.innerText.slice(0,70)])"))
        test("return SM.G.state==='title' && SM.levels.length===32 && SM.G.debug===undefined", "32 levels, no test controls")
        // WebKit suspends animation frames for occluded accessory windows.
        // Drive the same tick API used by the game loop when the display is asleep.
        js("window.advanceHidden = dt => {if(document.hidden) SM.G.tick(dt)}")
        test("return document.title==='超级小Q' && document.querySelector('h1').textContent===document.title", "matching page title")
        capture("title")
        test("document.getElementById('language').click();return document.documentElement.lang==='en' && document.title==='Super Q' && document.getElementById('bPause').textContent==='Pause'", "English title and HUD")
        check(wait { GameProgress.current["language"] as? String == "en" }, "persist English")
        capture("english")
        test("document.querySelector('[data-do=map]').click(); return document.querySelectorAll('[data-level]:disabled').length===31", "map locks")
        capture("map")
        js("document.querySelector('[data-level]').click();advanceHidden(1.1)")
        guard wait({ js("SM.G.state") == "play" }) else { print("superq FAIL cannot play", js("SM.G.state")); return 1 }
        test("return !SM.W.renderer.getContext().isContextLost() && SM.W.renderer.info.render.triangles>100", "gameplay renderer")
        capture("play")
        js("window.dispatchEvent(new KeyboardEvent('keydown',{code:'ArrowRight'}));advanceHidden(0.35)")
        check(wait { js("String(SM.E.p.x>4.3)") == "true" }, "directional input")
        js("window.dispatchEvent(new KeyboardEvent('keyup',{code:'ArrowRight'}));document.getElementById('bMute').click()")
        controller.selectTab(at: 0)
        spin(0.3)
        controller.selectTab(at: 1)
        check(wait { js("SM.G.state") == "paused" }, "pause on tab switch")
        GameProgress.save(["done": [33], "open": 32, "muted": false, "hi": 1234])
        check(GameProgress.current["open"] as? Int == 0, "reject invalid progress")
        js("SM.G.addScore(250); SM.G.warpTo(5)")
        check(wait { GameProgress.current["open"] as? Int == 5 }, "write progress")
        test("return SM.G.shards.length===32 && SM.G.shards.every(x=>x===0)", "legacy progress")
        var stars = Array(repeating: 0, count: 32)
        func saveStars(_ values: [Int]) {
            GameProgress.save(["open": 5, "done": [Int](), "muted": true, "hi": 250, "shards": values])
        }
        stars[0] = 8
        saveStars(stars)
        saveStars([1])
        check((GameProgress.current["shards"] as? [Int])?.first == 0, "malformed collections ignored")
        stars[0] = 1
        saveStars(stars)
        stars[0] = 2
        saveStars(stars)
        check((GameProgress.current["shards"] as? [Int])?.first == 3, "merge per-course collections")
        func saveBest(_ cs: Int, _ score: Int) {
            var records = Array(repeating: ["cs":0, "score":0], count: 32)
            records[0] = ["cs":cs, "score":score]
            GameProgress.save(["open":5, "done":[0], "hi":250, "muted":true, "records":records])
        }
        saveBest(2500, 120)
        saveBest(2600, 240)
        saveBest(-1, 250)
        GameProgress.save(["open":6, "done":[0], "hi":300, "muted":false, "language":"bad"])
        controller.closeTab()
        controller.newPlugin(id)
        guard wait({ controller.activeWebEditor?.ready == true }) else { return 1 }
        test("return document.title==='Super Q' && SM.G.records[0].score===240 && SM.G.records[0].cs===2500", "language and independent bests restored")
        test("document.getElementById('language').click();return document.title==='超级小Q'", "switch back to Chinese")
        test("return SM.G.unlocked===5 && SM.audio.muted && SM.G.hi===250", "restore after reopening")
        test("return SM.G.shards[0]===3 && SM.G.shards[1]===0", "restore collected stars")
        // Optional full campaign. The recording contains only counts and button
        // masks. Keep input, timers and collisions live, sampling one draw per
        // simulated second so WebKit can replay an entire course in one call.
        if let file = ProcessInfo.processInfo.environment["LT_GAME_REPLAY"] {
            guard let data = fm.contents(atPath: file),
                  let courses = try? JSONDecoder().decode([[[Int]]].self, from: data),
                  courses.count == 32 else { print("superq FAIL invalid recording"); return 1 }
            controller.closeTab()
            defaults.removeObject(forKey: GameProgress.key)
            GameProgress.save(["open": 0, "done": [Int](), "muted": true, "hi": 0])
            controller.newPlugin(id)
            guard wait({ controller.activeWebEditor?.ready == true }) else { return 1 }
            test("return SM.G.unlocked===0 && !SM.G.finished.size && SM.G.shards.every(x=>x===0)", "fresh campaign")
            for (level, events) in courses.enumerated() {
                let result = js("""
                    (()=>{
                      const {W,G,input}=SM, draw=W.render;
                      const keys=['ArrowRight','ArrowLeft','ShiftLeft','Space','ArrowDown'];
                      const press=(code,on)=>window.dispatchEvent(new KeyboardEvent(on?'keydown':'keyup',{code}));
                      const confirm=()=>{press('Enter',true);press('Enter',false)};
                      let frame=0;
                      W.render=()=>{if(++frame%60===0)draw()};
                      try {
                        if(\(level)===0){
                          document.querySelector('[data-do=map]').click();
                          document.querySelector('[data-level]').click();
                        } else confirm();
                        G.tick(1.1);
                        for(const [count,mask] of \(events)){
                          for(let i=0;i<count;i++){
                            if(mask&32 && input.jump)press('Space',false);
                            keys.forEach((code,k)=>{
                              const on=!!(mask&(1<<k));
                              if(on!==input[['right','left','run','jump','down'][k]])press(code,on);
                            });
                            G.tick(1/60);
                          }
                        }
                        for(let i=0;i<520 && ['clear','tally'].includes(G.state);i++)G.tick(1/60);
                        if(G.level!==\(level) || G.state!=='cleared' || !G.finished.has(G.level))
                          return [G.level,G.state,SM.E.p.x,SM.E.p.y].join(' ');
                        if(G.level===31)confirm();
                        return G.state;
                      } finally { W.render=draw; draw(); }
                    })()
                    """)
                guard result == (level == 31 ? "win" : "cleared") else {
                    print("superq FAIL replay", level, result)
                    return 1
                }
            }
            test("return SM.G.state==='win' && SM.G.finished.size===32 && !SM.W.renderer.getContext().isContextLost()", "all 32 flags")
            check(wait {
                let mask = GameProgress.current["shards"] as? [Int] ?? []
                return mask.count == 32 && mask.dropFirst().contains { $0 != 0 }
            }, "collectibles persisted via the SDK")
            check(wait {
                guard let records = GameProgress.current["records"] as? [[String: Int]] else { return false }
                return records.count == 32 && records.allSatisfy { ($0["score"] ?? 0) > 0 && ($0["cs"] ?? 0) > 0 }
            }, "all course records persisted via SDK")
            capture("win")
            print("campaign", js("String([SM.G.score,SM.G.lives,SM.G.coins,SM.G.shards.join('')])"))
            js("document.querySelector('[data-do=map]').click()")
            test("return document.querySelectorAll('.grid .gems').length===32", "collection map")
            capture("collection")
            js("document.querySelector('[data-do=back]').click()")
        }
        if ProcessInfo.processInfo.environment["LT_GAME_PREVIEW"] != nil {
            let scenes = [(2, "plats.find(p=>p.mode==='wheel').x-3"), (3, "arena.left+2"),
                          (5, "flows[0].x-4"), (8, "portals[0].x-4"), (9, "portals[0].x-4"),
                          (4, "enemies.find(e=>e.kind==='drum').x-4"), (15, "arena.left+2"),
                          (20, "startX"), (31, "rotors[0].x-6")]
            for (level, target) in scenes {
                js("SM.G.warpTo(\(level)); if(document.hidden) SM.G.tick(1.1)")
                guard wait({ js("SM.G.state") == "play" }) else { return 1 }
                capture("level-\(level)")
                js("SM.E.p.x=SM.W.level.\(target); SM.G.focus(); SM.G.tick(0.02)")
                if level == 3 { js("SM.G.tick(2.1)") }
                if level == 15 { js("SM.G.tick(1.35)") }
                capture("detail-\(level)")
            }
        }
        controller.closeTab()
        do { try lib.update(id) { $0.enabledOverride = nil } } catch { return 1 }
        controller.newPlugin(id)
        check(controller.tabs.count == 1 && PluginLibrary(directory: lib.directory).enabled(id) == nil, "restore default off")
        print("superq \(checks) checks, \(failures) failures")
        return failures == 0 ? 0 : 1
    }
}
#endif
