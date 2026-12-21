//! Single-owner event loop for the editor, scoped CLI requests and paired clients.
mod files;
mod hosts;
mod ipc;
mod paseo;
mod providers;
mod team;
mod workspace;

use serde_json::Value;
use std::{cell::RefCell, env, path::Path, rc::Rc};
use tokio::{
    sync::{broadcast, Notify},
    task::{spawn_local, LocalSet},
};
use workspace::Workspace;

pub type V = Value;
pub type Res<T> = Result<T, String>;
pub type Reply = Box<dyn FnOnce(V)>;
pub type Cancel = Box<dyn FnOnce()>;

thread_local! {
    static HUB: RefCell<Option<Workspace>> = const {RefCell::new(None)};
    static EVENTS: broadcast::Sender<Rc<V>> = broadcast::channel(256).0;
    static IDLE: Rc<Notify> = Rc::new(Notify::new());
}

pub fn publish(event: V) {
    EVENTS.with(|tx| {
        let _ = tx.send(Rc::new(event));
    });
    wake();
}
fn subscribe() -> broadcast::Receiver<Rc<V>> {
    EVENTS.with(|tx| tx.subscribe())
}
fn wake() {
    IDLE.with(|n| n.notify_waiters())
}
fn with_hub<T>(f: impl FnOnce(&mut Workspace) -> Res<T>) -> Res<T> {
    HUB.with(|hub| {
        let mut slot = hub.borrow_mut();
        let ws = slot.as_mut().ok_or("AI_STORAGE_ERROR")?;
        // Cover desktop, mobile, CLI jobs and async completions. A streaming
        // delta or a handoff between two tasks needs no power management work.
        let busy = ws.has_tasks();
        let result = f(ws);
        if busy != ws.has_tasks() {
            ws.sync_power();
        }
        result
    })
}
pub fn post(f: impl FnOnce(&mut Workspace) + 'static) {
    spawn_local(async move {
        let _ = with_hub(|hub| Ok(f(hub)));
        wake();
    });
}

async fn request(action: &str, opts: V) -> Res<V> {
    if matches!(
        action,
        "hostList"
            | "hostAdd"
            | "hostEdit"
            | "hostRename"
            | "hostSwitch"
            | "hostReconnect"
            | "hostDelete"
    ) {
        let result = hosts::manage(action, &opts)?;
        if action == "hostDelete" {
            with_hub(|ws| {
                ws.store
                    .run("DELETE FROM chat_pins WHERE host=?", [opts["id"].as_str()])?;
                ws.store.run(
                    "DELETE FROM harness_settings WHERE host=?",
                    [opts["id"].as_str()],
                )
            })?;
        }
        return Ok(result);
    }
    if action == "scratchpad" {
        return hosts::scratchpad(&opts).await;
    }
    if action == "hostTasks" {
        let id = workspace::string(&opts, "id", None, 256)?;
        return Ok(serde_json::json!({"sessions":hosts::activity(&id).await?}));
    }
    let remote = hosts::destination(&opts)?;
    // Third-party schedules stay on the Mac. Neither phone RPCs nor remote
    // host requests may reach local automation data or the Paseo CLI.
    if action == "externalSchedules" {
        if remote.is_some() || opts["_host"] != "local" {
            return Err("AI_HOST_UNSUPPORTED".into());
        }
        let profile = with_hub(|ws| Ok(ws.profile_dir.clone()))?;
        return workspace::schedules::external::request(profile, opts).await;
    }
    if remote.is_none() && action == "stats" && opts.get("diagnose").is_some() {
        let id = workspace::string(&opts, "diagnose", None, 256)?;
        return with_hub(|ws| Ok(ws.providers.clone()))?
            .diagnose(&id, opts["test"] == true)
            .await;
    }
    if action == "movePin" {
        let host = opts["_host"].as_str().ok_or("AI_INVALID_REQUEST")?;
        return with_hub(|ws| ws.store.move_pin(host, &opts));
    }
    if action == "harnessSettings" {
        let host = opts["_host"].as_str().ok_or("AI_INVALID_REQUEST")?;
        return with_hub(|ws| ws.store.save_harness_settings(host, &opts));
    }
    if action == "state" && opts.get("_host").is_some() {
        let host = opts["_host"].as_str().unwrap().to_owned();
        let mut state = if let Some(remote) = remote {
            remote.request(action, opts).await?
        } else {
            with_hub(|ws| ws.request(action, opts))?
        };
        return with_hub(|ws| {
            state["harnessSettings"] = ws.store.harness_settings(&host)?;
            let ranks: std::collections::HashMap<_, _> = ws
                .store
                .pin_order(&host)?
                .into_iter()
                .enumerate()
                .map(|(index, id)| (id, index))
                .collect();
            if let Some(rows) = state["sessions"].as_array_mut() {
                for row in rows {
                    if let Some(&rank) = row["id"].as_str().and_then(|id| ranks.get(id)) {
                        row["pinned"] = true.into();
                        row["pinRank"] = rank.into();
                    }
                }
            }
            Ok(state)
        });
    }
    if let Some(remote) = remote {
        // Paseo pins are a desktop preference, scoped to the paired host.
        if action == "delete" || action == "update" && opts.get("pinned").is_some() {
            let host = workspace::string(&opts, "_host", None, 256)?;
            let id = workspace::string(&opts, "id", None, 256)?;
            let pin = action == "update" && opts["pinned"].as_bool().ok_or("AI_INVALID_REQUEST")?;
            let result = remote.request(action, opts).await?;
            with_hub(|ws| ws.store.remote_pin(&host, &id, pin))?;
            return Ok(result);
        }
        return remote.request(action, opts).await;
    }
    match action {
        "workspaceArchives" | "restoreWorkspace" | "deleteWorkspace" => {
            paseo::desktop_archives(action, &opts)
        }
        "remoteStart" | "remoteStop" | "remoteStatus" | "remoteForget" => {
            paseo::control(action, opts).await
        }
        _ => with_hub(|ws| ws.request(action, opts)),
    }
}

async fn run(root: &str, shared: bool) -> std::io::Result<()> {
    use tokio::signal::unix::{signal, SignalKind};
    let mut term = signal(SignalKind::terminate())?;
    let listener = if shared {
        Some(ipc::listen(root)?)
    } else {
        None
    };
    // The lock must be held before SQLite recovery, including for a second editor.
    let hub = Workspace::new(root).ok();
    HUB.with(|cell| cell.replace(hub));
    let _ = with_hub(|ws| {
        paseo::resume(ws);
        Ok(ws.sync_power())
    });
    let service = async {
        if let Some((listener, _guard)) = listener {
            ipc::serve(listener).await;
        } else {
            ipc::editor(tokio::io::stdin(), tokio::io::stdout(), false).await;
        }
    };
    let shutdown = async {
        term.recv().await;
        // Let the current turn finish on a normal shutdown request.
        // A second TERM still forces exit.
        let idle = IDLE.with(Clone::clone);
        while shared && with_hub(|ws| Ok(ws.busy())).unwrap_or(false) {
            tokio::select! { _ = term.recv() => break, _ = idle.notified() => {} }
        }
    };
    tokio::select! { _=shutdown=>{}, _=service=>{}, _=workspace::schedules::drive()=>{} }
    hosts::close();
    paseo::stop();
    if let Some(mut workspace) = HUB.with(|cell| cell.take()) {
        workspace.shutdown()
    }
    Ok(())
}

fn main() {
    let args: Vec<_> = env::args().collect();
    if Path::new(&args[0])
        .file_name()
        .is_some_and(|s| s == "aihub")
        || args.get(1).is_some_and(|s| !s.starts_with('/'))
    {
        team::cli(args.into_iter().skip(1).collect());
    }
    let shared = args.len() == 3 && args[2] == "--serve";
    if !shared && args.len() != 2 {
        std::process::exit(2)
    }
    let rt = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap();
    let result = LocalSet::new().block_on(&rt, run(&args[1], shared));
    // Stdin may still be waiting for the parent; runtime shutdown must not wait on that read.
    rt.shutdown_background();
    if result.is_err() {
        std::process::exit(1)
    }
}
