use super::*;
use std::os::unix::fs::{symlink, PermissionsExt};

struct Profile(PathBuf);
impl Profile {
    fn new() -> Self {
        let dir = std::env::temp_dir().join(format!("lt-aihub-test-{}", new_id()));
        DirBuilder::new().mode(0o700).create(&dir).unwrap();
        Self(fs::canonicalize(dir).unwrap())
    }
    fn path(&self) -> &str {
        self.0.to_str().unwrap()
    }
}
impl Drop for Profile {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

#[test]
fn paseo_last_editor_restore_and_explicit_stop() {
    use crate::{ipc::editor_left, paseo, with_hub, HUB};
    use std::cell::Cell;
    let profile = Profile::new();
    let marker = profile.0.join("paseo-server.enabled");
    let relay = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    let rt = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap();
    tokio::task::LocalSet::new().block_on(&rt, async {
        HUB.with(|h| h.replace(Some(Workspace::new(profile.path()).unwrap())));
        let setting =
            |on| with_hub(|ws| ws.request("serviceSettings", json!({"keepAlive":on}))).unwrap();
        let status = || paseo::control("remoteStatus", json!({"publicOnly":true}));
        setting(true);
        editor_left(&Cell::new(1));
        assert!(!paseo::active() && !marker.exists());
        setting(false);
        let grant = json!({"scope":"allProjects","fullAccess":false,
                            "relay":relay.local_addr().unwrap().to_string(),"remember":true});
        let start = paseo::control("remoteStart", grant.clone()).await.unwrap();
        assert!(marker.exists());
        // The old timer stopped a remembered server after ten idle minutes
        // when the editor was not configured to stay in the background.
        tokio::time::pause();
        tokio::task::yield_now().await;
        tokio::time::advance(std::time::Duration::from_secs(3600)).await;
        tokio::task::yield_now().await;
        assert!(paseo::active());
        tokio::time::resume();
        paseo::stop(); // No explicit opt-out, as on helper shutdown.
        editor_left(&Cell::new(1));
        assert!(!paseo::active());
        setting(true);
        assert!(paseo::active());
        tokio::time::timeout(std::time::Duration::from_secs(3), async {
            while status().await.unwrap()["restoring"] == true {
                tokio::task::yield_now().await;
            }
        })
        .await
        .unwrap();
        let state = paseo::control("remoteStatus", json!({})).await.unwrap();
        assert_eq!(state["password"], start["password"]);
        assert_eq!(state["fullAccess"], false);
        assert_eq!(state["reused"], true);
        paseo::stop();
        let clients = Cell::new(2);
        editor_left(&clients);
        assert!(!paseo::active());
        editor_left(&clients);
        assert_eq!(status().await.unwrap()["restoring"], true);
        // Stop before the queued restore can run, then let the loop drain.
        let off = paseo::control("remoteStop", json!({})).await.unwrap();
        assert_eq!(off["savedFullAccess"], false);
        assert_eq!(off["autoResume"], false);
        assert!(!marker.exists());
        setting(false);
        setting(true);
        editor_left(&Cell::new(1));
        tokio::task::yield_now().await;
        assert!(!paseo::active());
        assert!(profile.0.join("keep-alive.enabled").exists());
        let elevate = json!({"scope":"allProjects","fullAccess":true,"resumeSaved":true});
        assert!(paseo::control("remoteStart", elevate).await.is_err());
        paseo::control("remoteForget", grant).await.unwrap();
        assert!(status().await.unwrap()["savedFullAccess"].is_null());
        HUB.with(|h| h.take());
    });
}

#[test]
fn migrates_live_legacy_wal_and_recovers_only_the_copy() {
    let root = Profile::new();
    let ai = root.0.join("ai");
    fs::create_dir(&ai).unwrap();
    let old = rusqlite::Connection::open(ai.join("workspace.sqlite3")).unwrap();
    old.execute_batch("
        PRAGMA journal_mode=WAL;
        PRAGMA wal_autocheckpoint=0;
        CREATE TABLE directories(path TEXT PRIMARY KEY);
        INSERT INTO directories VALUES('/project');
        CREATE TABLE sessions(id TEXT PRIMARY KEY,title TEXT, groupId TEXT,pinned INTEGER, archived INTEGER,
            provider TEXT,cwd TEXT,model TEXT,effort TEXT,mode TEXT,updated REAL,status TEXT,draft TEXT,
            used INTEGER,size INTEGER,nativeId TEXT,resumable INTEGER);
        INSERT INTO sessions VALUES('a','Title',NULL,1,0,'codex','/project','model','high',
            'danger-full-access',30.25,'running','draft',1,2,'native',1);
        CREATE TABLE messages(seq INTEGER PRIMARY KEY AUTOINCREMENT,sessionId TEXT,role TEXT,text TEXT);
        INSERT INTO messages VALUES(3,'a','user','question'),(7,'a','assistant','first reply'),
            (8,'a','user','another question'),(11,'a','assistant','partial');
        CREATE TABLE agent_tasks(id TEXT PRIMARY KEY,turnSeq INTEGER,agentId TEXT,snapshot TEXT,
            created REAL,started REAL,ended REAL,reason TEXT);
        INSERT INTO agent_tasks VALUES('task',1,'agent','{}',27,28,NULL,NULL);
    ").unwrap();
    assert!(ai.join("workspace.sqlite3-wal").metadata().unwrap().len() > 0);
    let target = root.0.join("aihub");
    let path = target.to_str().unwrap();
    let store = Store::open(path).unwrap();
    let s = store.session("a").unwrap();
    assert_eq!(store.pin_order("local").unwrap(), ["a"]);
    assert_eq!(s["status"], "interrupted");
    assert_eq!(s["unread"], 11);
    assert_eq!(s["pinned"], true);
    assert_eq!(s["draft"], "draft");
    let task = store
        .run("SELECT * FROM agent_tasks", [])
        .unwrap()
        .pop()
        .unwrap();
    assert_eq!(task["reason"], "interrupted");
    assert_eq!(task["conversation"], "task");
    let page = store.history("a", i64::MAX, 3).unwrap();
    assert_eq!(page["more"], true);
    assert!(page["session"].get("nativeId").is_none());
    assert_eq!(page["messages"][0]["forkable"], 1);
    assert!(page["messages"][2].get("forkable").is_none());
    assert!(store.branch_point("a", 11).is_err());
    let branch = store
        .branch(&json!({"id":"a","seq":7,"title":"copy"}))
        .unwrap();
    let id = branch["id"].as_str().unwrap();
    let copy = store.session(id).unwrap();
    assert_eq!(copy["mode"], "full-access");
    assert_eq!(copy["effort"], "high");
    let seq = copy["forkSeq"].as_i64().unwrap();
    let history = store.branch_history(id, seq).unwrap();
    assert!(history.contains("first reply") && !history.contains("another question"));
    assert!(store.branch_point(id, seq).is_ok());
    assert_eq!(
        old.query_row("SELECT status FROM sessions", [], |r| r.get::<_, String>(0))
            .unwrap(),
        "running"
    );
    drop(store);
    old.execute_batch("DELETE FROM messages").unwrap();
    let fresh = Store::open(path).unwrap();
    assert_eq!(fresh.sessions("first reply").unwrap().len(), 2);
}

#[test]
fn pin_moves_are_durable_and_independent_of_group_activity() {
    let root = Profile::new();
    let db = Store::open(root.path()).unwrap();
    db.run("INSERT INTO directories VALUES(?)", [root.path()])
        .unwrap();
    for (id, updated) in [("a", 10), ("b", 30), ("c", 20)] {
        db.run("INSERT INTO sessions(id,title,provider,cwd,model,effort,mode,updated) VALUES(?,?,'codex',?,'','','',?)",params![id,id,root.path(),updated]).unwrap();
        db.run("UPDATE sessions SET pinned=1 WHERE id=?", [id])
            .unwrap();
        db.remote_pin("laptop", id, true).unwrap();
    }
    let order = |db: &Store| db.pin_order("local").unwrap();
    assert_eq!(order(&db), ["c", "b", "a"]);
    db.move_pin("local", &json!({"id":"a","target":"c","after":false}))
        .unwrap();
    assert_eq!(order(&db), ["a", "c", "b"]);
    db.move_pin("local", &json!({"id":"c","target":"b","after":true}))
        .unwrap();
    assert_eq!(order(&db), ["a", "b", "c"]);
    assert!(db
        .move_pin("local", &json!({"id":"a","target":"a","after":false}))
        .is_err());
    assert!(db
        .move_pin("local", &json!({"id":"a","target":"gone","after":false}))
        .is_err());
    drop(db);
    let db = Store::open(root.path()).unwrap();
    assert_eq!(order(&db), ["a", "b", "c"]);
    let rows = db.sessions("").unwrap();
    assert_eq!(
        rows.iter()
            .map(|r| r["id"].as_str().unwrap())
            .collect::<Vec<_>>(),
        ["b", "c", "a"]
    );
    db.run("UPDATE sessions SET updated=50,pinned=1 WHERE id='c'", [])
        .unwrap();
    assert_eq!(db.sessions("").unwrap()[0]["id"], "c");
    assert_eq!(order(&db), ["a", "b", "c"]);
    db.run("UPDATE sessions SET pinned=0 WHERE id='b'", [])
        .unwrap();
    db.run("DELETE FROM sessions WHERE id='a'", []).unwrap();
    assert_eq!(order(&db), ["c"]);
    assert_eq!(db.pin_order("laptop").unwrap(), ["c", "b", "a"]);
}

#[test]
fn store_rolls_back_incomplete_turns_and_pages_by_bytes() {
    let root = Profile::new();
    let db = Store::open(root.path()).unwrap();
    db.run("INSERT INTO directories VALUES(?)", [root.path()])
        .unwrap();
    db.run("INSERT INTO sessions(id,title,provider,cwd,model,effort,mode,updated) VALUES('a','title','codex',?,'','','',1)",[root.path()]).unwrap();
    let text = "x".repeat(MESSAGE_BYTES);
    let seq = db.append("a", "user", &text, Some(1.125)).unwrap();
    let next = db.append("a", "assistant", &text, Some(2.25)).unwrap();
    let result: Res<()> = db.transaction(|| {
        db.append("a", "user", "rolled back", None)?;
        db.append("missing", "user", "no parent", None)?;
        Ok(())
    });
    assert!(result.is_err());
    let latest = db.history("a", i64::MAX, 100).unwrap();
    assert_eq!(latest["messages"].as_array().unwrap().len(), 1);
    assert_eq!(latest["messages"][0]["seq"], next);
    assert_eq!(latest["more"], true);
    let first = db.history("a", next, 100).unwrap();
    assert_eq!(first["messages"][0]["seq"], seq);
    assert_eq!(first["messages"][0]["sentAt"], 1.125);
    assert_eq!(first["more"], false);
}

#[test]
fn rejects_linked_storage_without_touching_the_target() {
    let root = Profile::new();
    let target = root.0.join("outside");
    let alias = root.0.join("link");
    fs::create_dir(&target).unwrap();
    symlink(&target, &alias).unwrap();
    assert!(Store::open(alias.to_str().unwrap()).is_err());
    assert!(Store::open(&format!("{}/", alias.display())).is_err());
    assert!(!target.join("workspace.sqlite3").exists());
    let file = root.0.join("other");
    fs::write(&file, b"unchanged").unwrap();
    fs::set_permissions(&file, fs::Permissions::from_mode(0o640)).unwrap();
    let db = root.0.join("workspace.sqlite3");
    symlink(&file, &db).unwrap();
    assert!(Store::open(root.path()).is_err());
    fs::remove_file(&db).unwrap();
    fs::hard_link(&file, &db).unwrap();
    assert!(Store::open(root.path()).is_err());
    assert_eq!(file.metadata().unwrap().permissions().mode() & 0o777, 0o640);
    assert_eq!(fs::read(file).unwrap(), b"unchanged");
}

#[test]
fn memory_uses_explicit_references_and_preserves_untracked_notes() {
    let root = Profile::new();
    let store = Store::open(root.path()).unwrap();
    let memory = Memory::new(root.path(), store.clone());
    memory.ensure().unwrap();
    let index = root.0.join("Agents.md");
    fs::write(&index, "Heading\r\npreference\r\n").unwrap();
    assert!(memory
        .save("[Preferences](memory/prefs.md)\r\nnote secret", "note")
        .unwrap());
    assert!(!memory
        .save("[Preferences](memory/prefs.md)\nnote secret", "note")
        .unwrap());
    assert!(memory.save("preference", "forget").unwrap());
    assert!(fs::read_to_string(&index)
        .unwrap()
        .starts_with("Heading\r\n[Preferences]"));
    let prompt = memory.prompt("question", None).unwrap();
    assert!(!prompt.instructions.contains("[Preferences]"));
    assert!(!prompt.blocks(false, false)[0]["text"]
        .as_str()
        .unwrap()
        .contains("note secret"));
    let explicit = memory.prompt("read @memory/prefs.md", None).unwrap();
    assert!(explicit.blocks(true, false)[0]["text"]
        .as_str()
        .unwrap()
        .contains("note secret"));
    let note = root.0.join("memory/prefs.md");
    fs::rename(&note, root.0.join("previous")).unwrap();
    fs::write(&note, "different file").unwrap();
    fs::write(&index, "index changed").unwrap();
    memory.prompt("", None).unwrap();
    assert_eq!(fs::read_to_string(&note).unwrap(), "different file");
    assert!(memory
        .save("[Preferences](memory/prefs.md)\nnew text", "note")
        .is_err());
    fs::write(&index, "[Preferences](memory/prefs.md)").unwrap();
    memory.prompt("", None).unwrap();
    fs::remove_file(index).unwrap();
    let tree = memory.tree().unwrap();
    assert_eq!(tree["children"], json!(["prefs.md"]));
    assert_eq!(tree["linked"], json!([]));
    assert!(store
        .run("SELECT * FROM memory_refs", [])
        .unwrap()
        .is_empty());
}

#[test]
fn memory_rejects_linked_notes_and_path_escape() {
    let root = Profile::new();
    let memory = Memory::new(root.path(), Store::open(root.path()).unwrap());
    memory.ensure().unwrap();
    assert!(memory.save("[Foo](memory/x.md)", "memory").unwrap());
    let outside = root.0.join("outside");
    let note = root.0.join("memory/x.md");
    fs::write(&outside, "not a note").unwrap();
    symlink(&outside, &note).unwrap();
    assert!(memory.prompt("@memory/x.md", None).is_err());
    assert!(memory.document("memory/../outside", true).is_err());
    assert!(memory.document("memory/x.md", true).is_err());
    fs::remove_file(&note).unwrap();
    fs::hard_link(&outside, &note).unwrap();
    assert!(memory.document("memory/x.md", true).is_err());
    assert!(memory.save("[Foo](memory/x.md)\nappend", "note").is_err());
    assert_eq!(fs::read_to_string(outside).unwrap(), "not a note");
}

#[test]
fn only_one_process_can_open_or_recover_the_profile() {
    let root = Profile::new();
    let store = Store::open(root.path()).unwrap();
    let query = || {
        std::process::Command::new("/usr/bin/sqlite3")
            .args(["-batch", "-init", "/dev/null"])
            .arg(root.0.join("workspace.sqlite3"))
            .arg("SELECT count(*) FROM sessions")
            .output()
            .unwrap()
    };
    let second = query();
    assert!(
        String::from_utf8_lossy(&second.stderr).contains("locked"),
        "{:?}",
        second
    );
    assert!(!second.status.success(), "database lock was released early");
    drop(store);
    assert!(query().status.success());
}

fn insert_session(ws: &Workspace, root: &Profile) {
    ws.store
        .run("INSERT INTO directories VALUES(?)", [root.path()])
        .unwrap();
    ws.store.run("INSERT INTO sessions(id,title,provider,cwd,model,effort,mode,updated) VALUES('a','Title','codex',?,'','','',1)",[root.path()]).unwrap();
}

#[test]
fn history_defaults_to_sixty_and_pages_back_two_hundred() {
    let profile = Profile::new();
    let root = Profile::new();
    let mut ws = Workspace::new(profile.path()).unwrap();
    insert_session(&ws, &root);
    ws.store
        .run(
            "WITH RECURSIVE n(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM n WHERE i<261)
        INSERT INTO messages(sessionId,role,text) SELECT 'a','user',i FROM n",
            [],
        )
        .unwrap();
    let tail = ws.request("history", json!({"id":"a"})).unwrap();
    assert_eq!(tail["messages"].as_array().unwrap().len(), 60);
    let before = &tail["messages"][0]["seq"];
    for limit in [200, 999] {
        let page = ws
            .request("history", json!({"id":"a","before":before,"limit":limit}))
            .unwrap();
        assert_eq!(page["messages"].as_array().unwrap().len(), 200);
        assert_eq!(page["messages"][0]["text"], "2");
        assert_eq!(page["messages"][199]["text"], "201");
        assert_eq!(page["more"], true);
    }
    let head = ws
        .request("history", json!({"id":"a","before":2,"limit":200}))
        .unwrap();
    assert_eq!(head["messages"].as_array().unwrap().len(), 1);
    assert_eq!(head["more"], false);
}

#[test]
fn worktree_hint_tracks_live_project_and_turn_input() {
    let root = Profile::new();
    let memory = Memory::new(root.path(), Store::open(root.path()).unwrap());
    let project = Profile::new();
    let session = json!({"projectDir":project.path()});
    let git = project.0.join(".git");
    let text = "开个新的worktree，在里面创建下test3.txt文档，写点测试文本";
    assert!(!worktree::hint(text, &session));
    fs::create_dir_all(git.join("objects")).unwrap();
    fs::write(git.join("HEAD"), "ref: refs/heads/main").unwrap();
    for (task, expected) in [
        (text, true),
        ("使用 Git 工作树", true),
        ("switch WORKTREE", true),
        ("hi", false),
    ] {
        let mut p = memory.prompt(task, None).unwrap();
        p.checkout_hint = worktree::hint(task, &session);
        for codex in [true, false] {
            let blocks = p.blocks(codex, false);
            assert_eq!(
                blocks[0]["text"]
                    .as_str()
                    .unwrap()
                    .contains("aihub workspace bind"),
                expected
            );
            let policy = blocks[0]["text"].as_str().unwrap();
            for rule in [
                "projectDir",
                "auxiliary worktrees",
                "git -C",
                "Never bind or reset",
            ] {
                assert_eq!(policy.contains(rule), expected);
            }
            assert_eq!(blocks[1]["text"], task);
        }
    }
}

#[test]
fn checkout_binding_keeps_project_and_native_dir_and_recovers_missing_paths() {
    use std::os::unix::fs::MetadataExt;
    let profile = Profile::new();
    let root = Profile::new();
    let mut ws = Workspace::new(profile.path()).unwrap();
    insert_session(&ws, &root);
    let a = Profile::new();
    let b = Profile::new();
    ws.store
        .run(
            "INSERT INTO paseo_spaces(id,cwd,title) VALUES('prior',?,'named')",
            [root.path()],
        )
        .unwrap();
    ws.store
        .run("INSERT INTO paseo_bindings(sessionId,workspaceId) VALUES('a','prior')", [])
        .unwrap();
    let stamp = |p: &Profile| {
        let m = fs::metadata(&p.0).unwrap();
        format!("{}:{}", m.dev(), m.ino())
    };
    for w in [&a, &b] {
        ws.store
            .move_checkout("a", root.path(), w.path(), Some(&stamp(w)))
            .unwrap();
        let row = ws.store.session("a").unwrap();
        assert_eq!(row["projectDir"], root.path());
        assert_eq!(row["harnessCwd"], root.path());
        assert_eq!(row["workingDir"], w.path());
        assert_eq!(row["priorWorkspace"], "prior");
        ws.check_checkout(&row).unwrap();
    }
    // New workers start in the checkout. Resumed workers retain the caller's
    // launch directory. Neither should follow later changes to the parent.
    for (id, native, launch) in [("worker", None, b.path()), ("resumed", Some("thread"), root.path())] {
        ws.store.run(
            "INSERT INTO sessions(id,title,provider,cwd,model,effort,mode,updated,nativeId)
             VALUES(?,'child','codex',?,'','','',1,?)",
            params![id, root.path(), native],
        ).unwrap();
        ws.store.inherit_checkout("a", id).unwrap();
        let child = ws.store.session(id).unwrap();
        assert_eq!(child["harnessCwd"], launch);
        assert_eq!(child["workingDir"], b.path());
        assert_eq!(child["priorWorkspace"], "prior");
    }
    let missing = b.path().to_owned();
    drop(b);
    assert!(ws.check_checkout(&ws.store.session("a").unwrap()).is_err());
    assert!(ws
        .request("update", json!({"id":"a","resetWorktree":a.path()}))
        .is_err());
    ws.request("update", json!({"id":"a","resetWorktree":missing}))
        .unwrap();
    assert_eq!(ws.store.session("a").unwrap()["workingDir"], root.path());
    assert_eq!(ws.store.session("worker").unwrap()["workingDir"], missing);
    ws.store.run("DELETE FROM sessions WHERE id IN ('worker','resumed')", []).unwrap();
    assert_eq!(
        ws.store
            .run("SELECT workspaceId FROM paseo_bindings", [])
            .unwrap()[0]["workspaceId"],
        "prior"
    );
    assert_eq!(
        ws.store
            .run("SELECT id FROM paseo_spaces", [])
            .unwrap()
            .len(),
        1
    );
}

#[test]
fn paired_settings_are_scoped_to_an_idle_parent_and_shared() {
    let root = Profile::new();
    let ws = Workspace::new(root.path()).unwrap();
    insert_session(&ws, &root);
    let mut editor = crate::subscribe();
    let mut phone = crate::subscribe();
    for (field, value) in [
        ("model", "a'quoted"),
        ("effort", "high"),
        ("mode", "read-only"),
    ] {
        ws.set_remote_option("a", field, value).unwrap();
        assert_eq!(ws.store.session("a").unwrap()[field], value);
        assert_eq!(editor.try_recv().unwrap()["type"], "state");
        assert_eq!(phone.try_recv().unwrap()["type"], "state");
    }
    assert!(ws
        .set_remote_option("a", "model=?,mode='x' WHERE id=? --", "")
        .is_err());
    assert!(ws.set_remote_option("a", "provider", "dsh").is_err());
    assert!(ws.set_remote_option("a", "model", "bad\nmodel").is_err());
    assert!(ws
        .set_remote_option("a", "model", &"x".repeat(257))
        .is_err());
    for status in ["queued", "running", "waiting"] {
        ws.store
            .run("UPDATE sessions SET status=?", [status])
            .unwrap();
        assert_eq!(
            ws.set_remote_option("a", "mode", "full-access")
                .unwrap_err(),
            BUSY
        );
    }
    ws.store.run("INSERT INTO sessions(id,title,provider,cwd,model,effort,mode,updated,parentId) VALUES('b','Child','codex',?,'','','',2,'a')",[root.path()]).unwrap();
    assert_eq!(
        ws.set_remote_option("b", "mode", "full-access")
            .unwrap_err(),
        DENIED
    );
    assert_eq!(ws.store.session("a").unwrap()["mode"], "read-only");
    assert!(editor.try_recv().is_err() && phone.try_recv().is_err());
}

#[test]
fn shared_stream_and_permissions_stay_consistent_through_completion() {
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_time()
        .build()
        .unwrap();
    tokio::task::LocalSet::new().block_on(&runtime,async {
        let root=Profile::new();
        let mut ws=Workspace::new(root.path()).unwrap();
        insert_session(&ws,&root);
        let mut editor=crate::subscribe();
        let mut phone=crate::subscribe();
        let seq=ws.store.append("a","user","start",Some(1.)).unwrap();
        ws.turns.insert("a".into(),Turn::new(seq,&[],false));
        assert_eq!(ws.set_remote_option("a","model","changed").unwrap_err(),BUSY);
        for text in ["正文", " 🍎"] {
            ws.receive("a",json!({"type":"delta","role":"assistant","text":text}));
        }
        ws.receive("a",json!({"type":"questionMessage","question":{"id":"follow","message":true,"kind":"question","blocking":false}}));
        ws.receive("a",json!({"type":"permission","permission":{"id":"approval","blocking":true}}));
        assert_eq!(ws.pending("a").unwrap()["id"],"approval");
        assert_eq!(ws.store.session("a").unwrap()["status"],"waiting");
        assert_eq!(ws.resolve("a",&json!({"requestId":"follow"}),true).unwrap_err(),EXPIRED);
        ws.receive("a",json!({"type":"resolved","requestId":"approval"}));
        assert_eq!(ws.pending("a").unwrap()["id"],"follow");
        assert_eq!(ws.store.session("a").unwrap()["status"],"running");
        ws.receive("a",json!({"type":"done","status":"idle","reply":{"model":"example","mode":"read-only","effort":"low"}}));
        let page=ws.store.history("a",i64::MAX,100).unwrap();
        let last=&page["messages"][1];
        assert_eq!(last["text"],"正文 🍎");
        assert_eq!(last["forkable"],1);
        assert_eq!(last["seq"],page["session"]["unread"]);
        let mut cards=Vec::new();
        let mut done=0;
        while let Ok(event)=editor.try_recv(){
            assert_eq!(event,phone.try_recv().unwrap());
            if event["type"]=="permission" {cards.push(event["permission"]["id"].clone());}
            if event["type"]=="done" {
                done+=1;
                assert_eq!(event["permission"]["id"],"follow");
                assert_eq!(event["timing"]["seq"],last["seq"]);
                assert_eq!(event["timing"]["sentAt"],last["sentAt"]);
                assert_eq!(event["timing"]["elapsed"],last["elapsed"]);
                assert_eq!(event["forkableSeq"],last["seq"]);
            }
        }
        assert_eq!(done,1);
        assert_eq!(cards,["follow","approval","follow"]);
        assert!(phone.try_recv().is_err());
        ws.request("markRead",json!({"id":"a","through":seq})).unwrap();
        assert_eq!(ws.store.session("a").unwrap()["unread"],last["seq"]);
        ws.request("markRead",json!({"id":"a","through":last["seq"]})).unwrap();
        assert_eq!(ws.store.session("a").unwrap()["unread"],0);
    });
}

#[test]
fn cached_selectors_never_expose_account_data_or_malformed_options() {
    let prior = choices(
        &json!({"id":"qoder","models":["auto"],"modelEfforts":{"text":["high"]},"modelLabels":{"text":"Model"},"signedIn":true,"quotas":[12],"token":"private","modes":[3]}),
    );
    assert_eq!(
        prior,
        json!({"models":["auto"],"modelEfforts":{"text":["high"]},"modelLabels":{"text":"Model"}})
    );
    let mut current = json!({"modelEfforts":[]});
    merge_qoder_levels(&mut current, &prior);
    assert_eq!(current["modelEfforts"]["text"], json!(["high"]));
}

#[test]
fn paired_client_checks_teams_and_gets_explicit_resolution_before_next_card() {
    let root = Profile::new();
    let mut ws = Workspace::new(root.path()).unwrap();
    insert_session(&ws, &root);
    assert!(!ws.team_enabled_for(&ws.store.session("a").unwrap()));
    assert!(ws.team_enabled_for(&json!({"id":"a"})));
    ws.store.run("UPDATE sessions SET team='t1'", []).unwrap();
    assert!(ws.team_enabled_for(&ws.store.session("a").unwrap()));
    ws.turns
        .insert("a".into(), Turn::new(1, &[json!({"id":"t1"})], false));
    ws.store.run("UPDATE sessions SET team=''", []).unwrap();
    assert!(ws.team_enabled_for(&ws.store.session("a").unwrap()));
    ws.turns.remove("a");
    assert!(!ws.team_enabled_for(&ws.store.session("a").unwrap()));
    ws.follow_ups.insert(
        "a".into(),
        ["first", "second"]
            .map(|id| json!({"id":id,"kind":"question","message":true,"fields":[]}))
            .to_vec(),
    );
    let mut phone = crate::subscribe();
    ws.request(
        "answer",
        json!({"id":"a","requestId":"first","decision":"cancel"}),
    )
    .unwrap();
    assert_eq!(
        *phone.try_recv().unwrap(),
        json!({"type":"resolved","id":"a","requestId":"first","behavior":"deny"})
    );
    assert_eq!(phone.try_recv().unwrap()["permission"]["id"], "second");
    assert_eq!(phone.try_recv().unwrap()["type"], "state");
    assert_eq!(
        ws.request(
            "answer",
            json!({"id":"a","requestId":"first","decision":"cancel"})
        )
        .unwrap_err(),
        EXPIRED
    );
    assert!(phone.try_recv().is_err());
}

#[test]
fn session_archive_clock_and_undo_membership_survive_reopening() {
    let root = Profile::new();
    let ws = Workspace::new(root.path()).unwrap();
    insert_session(&ws, &root);
    ws.store
        .run(
            "INSERT INTO paseo_archives VALUES('workspace',?,1,'stamp')",
            [root.path()],
        )
        .unwrap();
    ws.store
        .run(
            "INSERT INTO paseo_archive_members VALUES('a','workspace')",
            [],
        )
        .unwrap();
    ws.update(&json!({"id":"a","archived":true})).unwrap();
    let saved = ws.store.session("a").unwrap();
    assert!(saved["archivedAt"].as_f64().unwrap() > 1.0);
    assert_eq!(saved["updated"].as_f64(), Some(1.0));
    drop(ws);
    let ws = Workspace::new(root.path()).unwrap();
    assert_eq!(
        ws.store.session("a").unwrap()["archivedAt"],
        saved["archivedAt"]
    );
    ws.update(&json!({"id":"a","archived":false})).unwrap();
    assert!(ws.store.session("a").unwrap()["archivedAt"].is_null());
    ws.update(&json!({"id":"a","archived":true})).unwrap();
    assert!(ws
        .store
        .run("SELECT * FROM paseo_archive_members", [])
        .unwrap()
        .is_empty());
}

#[test]
fn archive_delete_cascades_only_local_conversation_records() {
    let root = Profile::new();
    let mut ws = Workspace::new(root.path()).unwrap();
    insert_session(&ws, &root);
    ws.store.run("INSERT INTO sessions(id,title,provider,cwd,model,effort,mode,updated) VALUES('b','Other','codex',?,'','','',2)",[root.path()]).unwrap();
    ws.store
        .run(
            "INSERT INTO messages(sessionId,role,text) VALUES('a','user','old')",
            [],
        )
        .unwrap();
    ws.store
        .run(
            "INSERT INTO paseo_spaces(id,cwd,title) VALUES('workspace',?,'Test')",
            [root.path()],
        )
        .unwrap();
    ws.store
        .run("INSERT INTO paseo_bindings(sessionId,workspaceId) VALUES('a','workspace')", [])
        .unwrap();
    ws.store
        .run(
            "INSERT INTO paseo_archives VALUES('workspace',?,0,'stamp')",
            [root.path()],
        )
        .unwrap();
    ws.store
        .run(
            "INSERT INTO paseo_archive_members VALUES('a','workspace')",
            [],
        )
        .unwrap();
    ws.update(&json!({"id":"a","archived":true})).unwrap();
    ws.request("delete", json!({"id":"a"})).unwrap();
    for table in ["paseo_bindings", "paseo_archive_members", "messages"] {
        assert!(ws
            .store
            .run(&format!("SELECT * FROM {table}"), [])
            .unwrap()
            .is_empty());
    }
    assert!(ws.store.session("a").is_err());
    assert_eq!(ws.store.session("b").unwrap()["title"], "Other");
    assert_eq!(
        ws.store
            .run("SELECT * FROM paseo_archives", [])
            .unwrap()
            .len(),
        1
    );
    assert!(ws
        .store
        .run("PRAGMA foreign_key_check", [])
        .unwrap()
        .is_empty());
}

#[test]
fn schedule_suspension_restart_validation_and_conflict_checks() {
    let root = Profile::new();
    let mut ws = Workspace::new(root.path()).unwrap();
    insert_session(&ws, &root);
    let spec = json!({"target":{"type":"self","agentId":"a"},"cadence":{"type":"every","everyMs":60000},"prompt":"Review"});
    let created = ws.schedule("create", &spec).unwrap()["schedule"].clone();
    assert_eq!(created["target"]["type"], "agent");
    let id = &created["id"];
    let key = json!({"scheduleId":id});
    let stale = json!({"scheduleId":id,"expectedUpdatedAt":created["updatedAt"]});
    assert!(ws
        .schedule("update", &json!({"scheduleId":id,"prompt":"  "}))
        .is_err());
    assert!(ws
        .schedule(
            "update",
            &json!({"scheduleId":id,"cadence":{"type":"cron","expression":"61 * * * *"}})
        )
        .is_err());
    assert!(ws
        .schedule(
            "update",
            &json!({"scheduleId":id,"target":{"type":"agent","agentId":"moved"}})
        )
        .is_err());
    assert!(ws
        .schedule("update", &json!({"scheduleId":id,"maxRuns":0}))
        .is_err());
    assert!(ws
        .schedule(
            "update",
            &json!({"scheduleId":id,"expiresAt":"2001-01-01T00:00:00Z"})
        )
        .is_err());
    assert_eq!(
        ws.schedule("pause", &stale).unwrap()["schedule"]["status"],
        "paused"
    );
    assert_eq!(
        ws.schedule("delete", &stale).unwrap_err(),
        "AI_SCHEDULE_CONFLICT"
    );
    assert!(ws.tick(0, false).unwrap().is_none());
    drop(ws);
    let mut ws = Workspace::new(root.path()).unwrap();
    assert_eq!(
        ws.schedule("list", &V::Null).unwrap()["schedules"][0]["status"],
        "paused"
    );
    ws.schedule("resume", &key).unwrap();
    let deadline = ws.tick(0, false).unwrap().unwrap();
    assert_eq!(ws.tick(deadline, true).unwrap(), Some(deadline + 60000));
    assert_eq!(ws.schedule("logs", &key).unwrap()["runs"], json!([]));
    ws.schedule("delete", &key).unwrap();
    assert_eq!(
        ws.schedule("inspect", &key).unwrap_err(),
        "AI_SCHEDULE_NOT_FOUND"
    );
    assert!(ws.store.session("a").is_ok());
}

#[test]
fn scheduled_turn_never_steers_or_overwrites_an_existing_turn() {
    let root = Profile::new();
    let mut ws = Workspace::new(root.path()).unwrap();
    insert_session(&ws, &root);
    let spec = json!({"target":{"type":"agent","agentId":"a"},"cadence":{"type":"every","everyMs":60000},"prompt":"Review","maxRuns":2});
    let id = ws.schedule("create", &spec).unwrap()["schedule"]["id"].clone();
    ws.turns.insert("a".into(), Turn::new(1, &[], false));
    let due = ws.tick(0, false).unwrap().unwrap();
    let second = ws.tick(due, false).unwrap().unwrap();
    assert!(ws.turns.contains_key("a"));
    ws.turns.remove("a");
    ws.request("delete", json!({"id":"a"})).unwrap();
    assert_eq!(ws.tick(second, false).unwrap(), None);
    let task = ws.schedule("inspect", &json!({"scheduleId":id})).unwrap()["schedule"].clone();
    assert_eq!(task["status"], "completed");
    assert_eq!(task["runs"][1]["error"], "AI_BUSY");
    assert_eq!(task["runs"][0]["error"], "AI_SCHEDULE_TARGET");
    assert!(ws.turns.is_empty());
}

#[test]
fn harness_defaults_are_local_versioned_and_snapshotted() {
    let dir = Profile::new();
    let store = Store::open(dir.path()).unwrap();
    let data = json!({"revision":0,"items":{"codex":{"hidden":true,"model":"m","byModel":{"m":{"effort":"high","context":65536,"compact":48000}}}}});
    let opts = json!({"_host":"local","model":"m"});
    let saved = store.save_harness_settings("local", &data).unwrap();
    assert_eq!(
        store.save_harness_settings("local", &data).unwrap_err(),
        "AI_DEFAULTS_CHANGED"
    );
    assert!(store.save_harness_settings("remote", &data).is_err());
    assert_eq!(store.harness_settings("remote").unwrap()["revision"], 0);
    let mut bad = data.clone();
    bad["revision"] = 1.into();
    bad["items"]["codex"]["byModel"]["m"]["context"] = 123.into();
    assert!(store.save_harness_settings("local", &bad).is_err());
    drop(store);
    let store = Store::open(dir.path()).unwrap();
    assert_eq!(store.harness_settings("local").unwrap(), saved);
    assert_eq!(
        store
            .model_settings(&json!({"model":"m"}), "codex")
            .unwrap(),
        None
    );
    assert_eq!(store.model_settings(&opts, "dsh").unwrap(), None);
    let snap = store.model_settings(&opts, "codex").unwrap().unwrap();
    store
        .save_harness_settings("local", &json!({"revision":1,"items":{}}))
        .unwrap();
    assert_eq!(
        serde_json::from_str::<V>(&snap).unwrap(),
        json!({"model":"m","context":65536,"compact":48000})
    );
    assert_eq!(store.model_settings(&opts, "codex").unwrap(), None);
}

#[test]
fn token_usage_aggregates_filters_and_outlives_sessions() {
    let root = Profile::new();
    let mut ws = Workspace::new(root.path()).unwrap();
    insert_session(&ws, &root);
    ws.store
        .run(
            "INSERT INTO sessions(id,title,provider,cwd,model,effort,mode,updated) VALUES('b','DSH chat','dsh',?,'deepseek-chat','','',1)",
            [root.path()],
        )
        .unwrap();
    let event = |harness: &str, turn: &str, input: u64, cached: u64, output: u64| {
        json!({"type":"tokens","harness":harness,"turn":turn,"input":input,"cached":cached,"output":output})
    };
    ws.receive(
        "a",
        json!({"type":"tokens","harness":"codex","turn":"t1","input":1000,"cached":400,"output":100,"model":"gpt-5"}),
    );
    ws.receive("a", event("codex", "t1", 500, 200, 50));
    ws.receive(
        "b",
        json!({"type":"tokens","harness":"dsh","turn":"1","input":600,"cached":300,"output":100}),
    );
    ws.receive("b", event("dsh", "0", 200, 0, 20));
    ws.receive("a", event("qoder", "q1", 999, 0, 1));
    ws.receive("a", event("codex", "t2", 0, 0, 0));

    let today = ws.request("tokenUsage", json!({"range":"today"})).unwrap();
    let limited = ws
        .token_report(
            &json!({"range":"today","harness":"dsh"}),
            Some(json!(["b"]).to_string()),
        )
        .unwrap();
    assert_eq!(limited["summary"]["total"], 920);
    assert_eq!(limited["harnesses"][0]["total"], 0);
    assert_eq!(limited["conversations"][0]["id"], "b");
    assert_eq!(limited["models"].as_array().unwrap().len(), 1);
    assert!(limited["harnessSeries"]["codex"]
        .as_array()
        .unwrap()
        .iter()
        .all(|b| b["total"] == 0));
    let none = ws
        .token_report(&json!({"range":"all"}), Some("[]".into()))
        .unwrap();
    assert_eq!(none["summary"]["total"], 0);
    assert_eq!(none["dailyBuckets"], json!([]));
    assert!(today["hostHour"].as_u64().unwrap() < 24);
    assert!(today.get("dailyBuckets").is_none());
    assert_eq!(today["summary"]["input"], 2300);
    assert_eq!(today["summary"]["cached"], 900);
    assert_eq!(today["summary"]["output"], 270);
    assert_eq!(today["summary"]["total"], 2570);
    assert_eq!(today["summary"]["turns"], 2);
    assert_eq!(today["summary"]["sessions"], 2);
    assert_eq!(today["summary"]["calls"], 4);
    assert_eq!(today["bucket"], "hour");
    assert_eq!(today["buckets"].as_array().unwrap().len(), 24);
    assert_eq!(today["harnessSeries"]["codex"].as_array().unwrap().len(), 24);
    assert_eq!(today["harnesses"][0]["id"], "codex");
    assert_eq!(today["harnesses"][0]["total"], 1650);
    assert_eq!(today["harnesses"][1]["id"], "dsh");
    assert_eq!(today["harnesses"][1]["total"], 920);
    assert_eq!(today["harnesses"][1]["turns"], 1);
    assert_eq!(today["harnesses"][2]["id"], "dsh-desktop");
    assert_eq!(today["harnesses"][2]["total"], 0);
    assert_eq!(today["harnesses"][3]["id"], "antigravity");
    assert_eq!(today["harnesses"][3]["total"], 0);
    assert_eq!(today["unsupported"], json!(["qoder", "pi"]));
    assert_eq!(today["harnessSeries"]["antigravity"].as_array().unwrap().len(), 24);
    assert!(today["previous"].is_null());
    let sum = |rows: &V| -> u64 {
        rows.as_array()
            .unwrap()
            .iter()
            .map(|row| row["total"].as_u64().unwrap())
            .sum()
    };
    assert_eq!(sum(&today["buckets"]), 2570);
    assert_eq!(sum(&today["harnessSeries"]["dsh"]), 920);
    let conversations = today["conversations"].as_array().unwrap();
    assert_eq!(conversations.len(), 2);
    assert_eq!(conversations[0]["id"], "a");
    assert_eq!(conversations[0]["title"], "Title");
    assert_eq!(conversations[0]["model"], "gpt-5");
    assert_eq!(conversations[0]["turns"], 1);
    assert_eq!(conversations[1]["id"], "b");
    assert_eq!(conversations[1]["model"], "deepseek-chat");
    assert_eq!(sum(&today["models"]), 2570);

    let filtered = ws
        .request("tokenUsage", json!({"range":"today","harness":"dsh"}))
        .unwrap();
    assert_eq!(filtered["harness"], "dsh");
    assert_eq!(filtered["summary"]["total"], 920);
    assert_eq!(filtered["summary"]["turns"], 1);
    assert_eq!(filtered["summary"]["sessions"], 1);
    assert_eq!(filtered["conversations"].as_array().unwrap().len(), 1);
    assert_eq!(filtered["conversations"][0]["id"], "b");
    assert_eq!(filtered["models"].as_array().unwrap().len(), 1);
    assert_eq!(sum(&filtered["buckets"]), 920);
    assert_eq!(filtered["harnesses"].as_array().unwrap().len(), 6);
    assert_eq!(filtered["harnesses"][0]["total"], 1650);
    assert_eq!(filtered["harnesses"][1]["total"], 920);
    assert_eq!(filtered["harnesses"][3]["total"], 0);
    assert_eq!(sum(&filtered["harnessSeries"]["codex"]), 1650);
    let empty_agy = ws
        .request("tokenUsage", json!({"range":"today","harness":"antigravity"}))
        .unwrap();
    assert_eq!(empty_agy["summary"]["total"], 0);
    assert_eq!(
        ws.request("tokenUsage", json!({"range":"year"}))
            .unwrap_err(),
        "AI_INVALID_REQUEST"
    );
    assert_eq!(
        ws.request("tokenUsage", json!({"range":"7d","harness":"qoder"}))
            .unwrap_err(),
        "AI_INVALID_REQUEST"
    );

    ws.store
        .run(
            "UPDATE sessions SET title='Renamed',model='gpt-6' WHERE id='a'",
            [],
        )
        .unwrap();
    let renamed = ws
        .request("tokenUsage", json!({"range":"today"}))
        .unwrap();
    assert_eq!(renamed["conversations"][0]["title"], "Renamed");
    assert_eq!(renamed["conversations"][0]["model"], "gpt-6");
    ws.store.run("DELETE FROM sessions", []).unwrap();
    assert!(ws
        .store
        .run("PRAGMA foreign_key_check", [])
        .unwrap()
        .is_empty());
    let after = ws
        .request("tokenUsage", json!({"range":"today"}))
        .unwrap();
    assert_eq!(after["summary"]["total"], 2570);
    assert_eq!(after["conversations"][0]["title"], "Title");
    assert_eq!(after["conversations"][1]["title"], "DSH chat");
    assert_eq!(
        ws.store
            .run("SELECT COUNT(*) AS n FROM token_usage", [])
            .unwrap()[0]["n"],
        4
    );

    ws.store
        .run(
            "INSERT INTO token_usage(at,harness,model,session_id,title,turn,input,cached,output) VALUES(?, 'codex','old','gone','Old chat','oldturn',5000,0,500)",
            [now() - 40.0 * 86400.0],
        )
        .unwrap();
    let week = ws
        .request("tokenUsage", json!({"range":"7d"}))
        .unwrap();
    assert_eq!(week["summary"]["total"], 2570);
    assert_eq!(week["bucket"], "day");
    assert_eq!(week["buckets"].as_array().unwrap().len(), 7);
    let month = ws
        .request("tokenUsage", json!({"range":"30d"}))
        .unwrap();
    assert_eq!(month["summary"]["total"], 2570);
    assert_eq!(month["previous"]["total"], 5500);
    assert_eq!(month["buckets"].as_array().unwrap().len(), 30);
    let all = ws
        .request("tokenUsage", json!({"range":"all"}))
        .unwrap();
    assert_eq!(all["summary"]["total"], 8070);
    assert_eq!(all["bucket"], "week");
    assert_eq!(all["previous"], V::Null);
    assert_eq!(sum(&all["buckets"]), 8070);
    assert_eq!(sum(&all["dailyBuckets"]), 8070);
    assert_eq!(all["dailyBuckets"][0]["total"], 5500);
    let filtered = ws.request("tokenUsage", json!({"range":"all","harness":"dsh"})).unwrap();
    assert_eq!(sum(&filtered["dailyBuckets"]), 920);
    let scoped = ws.token_report(&json!({"range":"all"}), Some(json!(["a"]).to_string())).unwrap();
    assert_eq!(sum(&scoped["dailyBuckets"]), 1650);
    let keys: Vec<&str> = all["buckets"]
        .as_array()
        .unwrap()
        .iter()
        .map(|row| row["key"].as_str().unwrap())
        .collect();
    assert!(keys.len() >= 6, "{keys:?}");
    assert!(keys.iter().all(|key| key.len() == 10));
    assert!(all["conversations"]
        .as_array()
        .unwrap()
        .iter()
        .any(|row| row["id"] == "gone" && row["title"] == "Old chat"));
}

#[test]
fn token_usage_records_antigravity_and_excludes_unreported_harnesses() {
    let root = Profile::new();
    let mut ws = Workspace::new(root.path()).unwrap();
    ws.store
        .run("INSERT INTO directories VALUES(?)", [root.path()])
        .unwrap();
    ws.store
        .run(
            "INSERT INTO sessions(id,title,provider,cwd,model,effort,mode,updated) VALUES('g','Antigravity chat','antigravity',?,'gemini-demo','high','',1)",
            [root.path()],
        )
        .unwrap();
    ws.receive(
        "g",
        json!({"type":"tokens","harness":"antigravity","turn":"turn-1","input":11876,"cached":9584,"output":22,"model":"gemini-demo"}),
    );
    ws.receive(
        "g",
        json!({"type":"tokens","harness":"antigravity","turn":"turn-2","input":100,"cached":0,"output":10}),
    );
    ws.receive(
        "g",
        json!({"type":"tokens","harness":"qoder","turn":"q1","input":999,"cached":0,"output":1}),
    );

    let today = ws
        .request("tokenUsage", json!({"range":"today","harness":"antigravity"}))
        .unwrap();
    assert_eq!(today["unsupported"], json!(["qoder", "pi"]));
    assert_eq!(today["harnesses"].as_array().unwrap().len(), 6);
    let ids: Vec<&str> = today["harnesses"]
        .as_array()
        .unwrap()
        .iter()
        .map(|row| row["id"].as_str().unwrap())
        .collect();
    assert_eq!(ids, ["codex", "dsh", "dsh-desktop", "antigravity", "opencode", "claude"]);
    assert_eq!(today["harnesses"][3]["total"], 12008);
    assert_eq!(today["harnesses"][3]["turns"], 2);
    assert_eq!(today["summary"]["input"], 11976);
    assert_eq!(today["summary"]["cached"], 9584);
    assert_eq!(today["summary"]["output"], 32);
    assert_eq!(today["summary"]["total"], 12008);
    assert_eq!(today["summary"]["turns"], 2);
    assert_eq!(today["summary"]["sessions"], 1);
    assert_eq!(today["summary"]["calls"], 2);
    let conversations = today["conversations"].as_array().unwrap();
    assert_eq!(conversations.len(), 1);
    assert_eq!(conversations[0]["id"], "g");
    assert_eq!(conversations[0]["harness"], "antigravity");
    assert_eq!(conversations[0]["title"], "Antigravity chat");
    assert_eq!(conversations[0]["model"], "gemini-demo");
    assert_eq!(conversations[0]["turns"], 2);
    assert_eq!(conversations[0]["total"], 12008);
    let models = today["models"].as_array().unwrap();
    assert_eq!(models.len(), 1);
    assert_eq!(models[0]["harness"], "antigravity");
    assert_eq!(models[0]["total"], 12008);
    assert_eq!(models[0]["turns"], 2);
    let series = today["harnessSeries"]["antigravity"].as_array().unwrap();
    assert_eq!(series.len(), 24);
    assert_eq!(
        series
            .iter()
            .map(|row| row["total"].as_u64().unwrap())
            .sum::<u64>(),
        12008
    );

    ws.store.run("DELETE FROM sessions", []).unwrap();
    let after = ws
        .request("tokenUsage", json!({"range":"today"}))
        .unwrap();
    assert_eq!(after["summary"]["total"], 12008);
    assert_eq!(after["conversations"][0]["id"], "g");
    assert_eq!(after["conversations"][0]["title"], "Antigravity chat");
}

#[test]
fn dsh_model_routes_repair_legacy_summaries_and_keep_time_index() {
    let root = Profile::new();
    let ws = Workspace::new(root.path()).unwrap();
    let insert = |id: &str, name: &str| {
        ws.store.run("INSERT INTO token_usage(at,harness,model,session_id,turn,input,cached,output) VALUES(1,'dsh',?,?,'1',1,0,1)", [name,id]).unwrap();
    };
    let route = r#"["bailian","1214"]"#;
    for id in ["gone", "ambiguous"] {
        insert(id, route);
        insert(id, "1214");
    }
    insert("ambiguous", r#"["official","1214"]"#);
    insert("other", "1214");
    insert("other", "[invalid");
    ws.store.run("PRAGMA user_version=0", []).unwrap();
    drop(ws);
    let ws = Workspace::new(root.path()).unwrap();
    let rows = ws
        .store
        .run("SELECT model FROM token_usage ORDER BY id", [])
        .unwrap();
    assert_eq!(rows[1]["model"], route);
    assert_eq!(rows[3]["model"], "1214");
    assert_eq!(rows[5]["model"], "1214");
    insert_session(&ws, &root);
    ws.store
        .run("UPDATE sessions SET model=? WHERE id='a'", [route])
        .unwrap();
    for harness in ["dsh", "dsh-desktop"] {
        for (model, provider, want) in [
            ("", "", route),
            ("1214", "", route),
            ("1214", "official", r#"["official","1214"]"#),
            ("different", "", "different"),
        ] {
            ws.record_usage(
                "a",
                &json!({"harness":harness,"model":model,"provider":provider,"input":11}),
            )
            .unwrap();
            assert_eq!(
                ws.store
                    .run("SELECT model FROM token_usage ORDER BY id DESC LIMIT 1", [])
                    .unwrap()[0]["model"],
                want
            );
        }
    }
    let plan = ws.store.run("EXPLAIN QUERY PLAN SELECT t.harness,t.model,SUM(t.input) FROM token_usage t WHERE t.at>=? AND t.at<? AND t.harness IN ('codex','dsh','dsh-desktop','antigravity') GROUP BY t.harness,t.model",[10,20]).unwrap();
    assert!(plan.iter().any(|r| r["detail"]
        .as_str()
        .unwrap()
        .contains("SEARCH t USING INDEX token_usage_at")));
}

#[test]
fn scratchpad_files_quota_integrity_and_collection() {
    let profile = Profile::new();
    let ws = Workspace::new(profile.path()).unwrap();
    let book = ws.pad_book().unwrap();
    let call = |o: V| ws.pad_request(&o, "Mac");
    let set = json!({"limits":{"singleMiB":1,"totalMiB":1,"days":2}});
    assert_eq!(ws.pad_file_settings(&set).unwrap()["days"], 2);
    assert!(call(json!({"op":"fileSettings","book":book,"clean":true})).is_err());
    let id = "a".repeat(64);
    let partial = json!({"op":"fileBegin","digest":id,"book":book,"bytes":1048576});
    call(partial.clone()).unwrap();
    let empty = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855";
    let start = json!({"op":"fileBegin","digest":empty,"book":book,"bytes":0});
    assert!(call(json!({"op":"fileBegin","digest":"b".repeat(64),"book":book,"bytes":1})).is_err());
    assert_eq!(call(start.clone()).unwrap()["ready"], true);
    assert_eq!(call(json!({"op":"fileText","book":book,"digest":empty})).unwrap()["text"], "");
    let change = |revision:i64, content:String| {
        call(json!({"op":"save","book":book,"operationId":new_id(),"device":new_id(),
              "content":content,"baseRevision":revision})).unwrap();
    };
    change(0, format!("[empty](attachment://{empty})"));
    change(1, "next".into());
    let clean = json!({"clean":true});
    assert_eq!(ws.pad_file_settings(&clean).unwrap()["stats"]["files"], 2);
    ws.store.run("UPDATE pad_files SET unused=1 WHERE unused>0", []).unwrap();
    assert_eq!(ws.pad_file_settings(&clean).unwrap()["stats"]["files"], 1);
    let path = profile.0.join("scratchpad-files").join(empty);
    assert!(path.exists());
    for n in 2..35 { change(n, n.to_string()) }
    assert_eq!(ws.pad_file_settings(&clean).unwrap()["stats"]["files"], 1);
    ws.store.run("UPDATE pad_files SET unused=1 WHERE unused>0", []).unwrap();
    call(partial).unwrap();
    assert!(!path.exists());
    let other = profile.0.join("sentinel");
    fs::write(&other, "untouched").unwrap();
    let link = profile.0.join("scratchpad-files").join(&id);
    fs::remove_file(&link).unwrap();
    symlink(&other, link).unwrap();
    assert!(call(json!({"op":"filePut","book":book,"digest":id,"offset":0,"data":"YQ=="})).is_err());
    assert_eq!(fs::read_to_string(other).unwrap(), "untouched");
}

#[test]
fn scratchpad_drafts_survive_restart_and_stay_on_the_selected_host() {
    let root = Profile::new();
    let ws = Workspace::new(root.path()).unwrap();
    let base = ws.pad_request(&json!({"op":"get"}), "Mac").unwrap()["record"].clone();
    assert_eq!(ws.pad_target().unwrap(), "local");
    ws.pad_cache("laptop", &json!({"op":"select"})).unwrap();
    let load = json!({"op":"load"});
    let data = json!({"base":base,"content":"latest","pending":{"operationId":"previous"},"conflict":null});
    let cache = json!({"op":"cache","draft":"first","data":data});
    ws.pad_cache("laptop", &cache).unwrap();
    drop(ws);
    let ws = Workspace::new(root.path()).unwrap();
    assert_eq!(ws.pad_target().unwrap(), "laptop");
    assert_eq!(ws.pad_cache("local", &load).unwrap(), json!({}));
    let draft = ws.pad_cache("laptop", &load).unwrap();
    assert_eq!(draft["pending"]["operationId"], "previous");
    assert_eq!(draft["content"], "latest");
    let ack =
        json!({"op":"cache","draft":"","done":"unrelated","data":{"base":base,"content":"older"}});
    ws.pad_cache("laptop", &ack).unwrap();
    assert_eq!(ws.pad_cache("laptop", &load).unwrap(), draft);
    let mut done = ack;
    done["done"] = "first".into();
    ws.pad_cache("laptop", &done).unwrap();
    assert_eq!(ws.pad_cache("laptop", &load).unwrap()["draft"], "");
    assert_eq!(
        ws.pad_request(&json!({"op":"get"}), "Mac").unwrap()["record"]["content"],
        ""
    );
}

#[test]
fn scratchpad_retries_conflicts_restore_and_retention() {
    let root = Profile::new();
    let ws = Workspace::new(root.path()).unwrap();
    let get = || ws.pad_request(&json!({"op":"get"}), "test").unwrap()["record"].clone();
    let book = get()["book"].clone();
    let save = |rev: i64, base: &str, s: &str, id: &str| {
        json!({"op":"save","book":book,"device":id,
        "operationId":id,"baseRevision":rev,"base":base,"content":s})
    };
    let call = |o: V| ws.pad_request(&o, "Mac").unwrap();
    let first = save(0, "", "a\nb\nc", "1");
    assert_eq!(call(first.clone())["record"]["revision"], 1);
    assert_eq!(call(first.clone())["duplicate"], true);
    assert!(ws.pad_request(&save(0, "", "wrong", "1"), "Mac").is_err());
    call(save(1, "a\nb\nc", "A\nb\nc", "2"));
    call(save(1, "a\nb\nc", "a\nb\nC", "3"));
    assert_eq!(get()["content"], "A\nb\nC");
    assert_eq!(
        call(save(1, "a\nb\nc", "X\nb\nc", "4"))["status"],
        "conflict"
    );
    assert_eq!(get()["revision"], 3);
    assert_eq!(
        call(json!({"op":"get","revision":3,"book":book}))["status"],
        "same"
    );
    let append = json!({"op":"append","book":book,"device":"p","operationId":"5","baseRevision":1,"content":"📌"});
    call(append.clone());
    call(append);
    assert_eq!(get()["content"], "A\nb\nC\n\n📌");
    let mut restore = json!({"op":"restore","device":"a","book":book,"operationId":"6","revision":1,"baseRevision":3});
    assert_eq!(call(restore.clone())["status"], "conflict");
    restore["baseRevision"] = json!(4);
    assert_eq!(call(restore)["record"]["content"], "a\nb\nc");
    assert_eq!(call(first)["record"]["revision"], 5);
    for rev in 5..42 {
        call(save(rev, "", &rev.to_string(), &format!("test-{rev}")));
    }
    assert_eq!(
        call(json!({"op":"history","book":book}))["items"]
            .as_array()
            .unwrap()
            .len(),
        30
    );
    assert!(ws
        .pad_request(&save(42, "", &"x".repeat(262145), "big"), "Mac")
        .is_err());
    drop(ws);
    let next = Workspace::new(root.path()).unwrap();
    assert_eq!(next.pad_book().unwrap(), book);
    let state = next.pad_request(&json!({"op":"get"}), "test").unwrap();
    assert_eq!(state["record"]["revision"], 42);
    assert_eq!(state["record"]["content"], "41");
}

#[test]
fn checkout_candidate_requires_success_and_literal_target() {
    let path = |cmd: &str, code: i32| {
        worktree::completed_adds(
            &json!({"status":"completed",
        "detail":{"type":"shell","command":cmd,"exitCode":code}}),
            "/repo",
        )
    };
    let cmd="/bin/zsh -lc 'set -e\ngit worktree add -b worktree/test3 ../de_vtest-test3 HEAD\nprintf hello >../de_vtest-test3/test3.txt'";
    assert_eq!(
        path(cmd, 0).unwrap(),
        [Path::new("/repo/../de_vtest-test3")]
    );
    assert_eq!(
        path("git -C /repo worktree add --detach '/one two'", 0).unwrap(),
        [Path::new("/one two")]
    );
    assert!(path(cmd, 1).is_none());
    for command in [
        "git -C /repo worktree add -b topic '/front tree' && git -C /api worktree add /back",
        "set -e\ncd /repo && git worktree add '/front tree'\ncd /api && git worktree add /back",
    ] {
        assert_eq!(
            path(command, 0).unwrap(),
            [Path::new("/front tree"), Path::new("/back")]
        );
    }
    for skip in [
        "echo git worktree add ../x",
        "git worktree list",
        "git worktree add $TARGET",
        "git worktree add ../x && git worktree add $TARGET",
        "git worktree add ../x && echo git worktree add ../y",
        "git worktree add ../x\ngit worktree add ../y",
        "git worktree add ../x || true",
    ] {
        assert!(path(skip, 0).is_none());
    }
}
