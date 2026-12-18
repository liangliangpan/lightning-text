//! One idle-system-sleep assertion per helper. No display assertion, system
//! preference changes or polling. The watcher runs only while AC gating matters.
use super::{json, params, publish, Res, Store, Workspace, INVALID, V};
use core_foundation::{
    base::TCFType,
    string::{CFString, CFStringRef},
};
use std::{
    io,
    os::fd::{AsRawFd, RawFd},
};
use tokio::{
    io::unix::AsyncFd,
    task::{spawn_local, JoinHandle},
};

#[link(name = "IOKit", kind = "framework")]
extern "C" {
    fn IOPMAssertionCreateWithName(
        kind: CFStringRef,
        level: u32,
        name: CFStringRef,
        id: *mut u32,
    ) -> i32;
    fn IOPMAssertionRelease(id: u32) -> i32;
    fn IOPSGetTimeRemainingEstimate() -> f64;
}
extern "C" {
    fn notify_register_file_descriptor(
        key: *const libc::c_char,
        fd: *mut i32,
        flags: i32,
        token: *mut i32,
    ) -> u32;
    fn notify_cancel(token: i32) -> u32;
}

struct Assertion(u32);
impl Assertion {
    fn acquire() -> Option<Self> {
        let kind = CFString::new("PreventUserIdleSystemSleep");
        let name = CFString::new("LightningText AI Hub");
        let mut id = 0;
        // kIOPMAssertionLevelOn. IOKit takes its own references to the strings.
        let result = unsafe {
            IOPMAssertionCreateWithName(
                kind.as_concrete_TypeRef(),
                255,
                name.as_concrete_TypeRef(),
                &mut id,
            )
        };
        (result == 0).then(|| Self(id))
    }
}
impl Drop for Assertion {
    fn drop(&mut self) {
        unsafe {
            IOPMAssertionRelease(self.0);
        }
    }
}

// notify(3) owns this descriptor. Deregister it from Tokio before cancelling
// the token, which also closes the descriptor.
struct Source {
    fd: RawFd,
    token: i32,
}
impl AsRawFd for Source {
    fn as_raw_fd(&self) -> RawFd {
        self.fd
    }
}
impl Drop for Source {
    fn drop(&mut self) {
        unsafe {
            notify_cancel(self.token);
        }
    }
}
impl Source {
    fn subscribe() -> Option<AsyncFd<Self>> {
        let (mut fd, mut token) = (-1, -1);
        // kIOPSNotifyPowerSource changes only on AC/battery/UPS transitions.
        let key = c"com.apple.system.powersources.source";
        if unsafe { notify_register_file_descriptor(key.as_ptr(), &mut fd, 0, &mut token) } != 0 {
            return None;
        }
        let source = Self { fd, token };
        unsafe {
            if libc::fcntl(source.fd, libc::F_SETFD, libc::FD_CLOEXEC) < 0
                || libc::fcntl(source.fd, libc::F_SETFL, libc::O_NONBLOCK) < 0
            {
                return None;
            }
        }
        // Source owns a stable fd until its token is cancelled by Drop.
        unsafe { AsyncFd::register_with_interest(source, tokio::io::Interest::READABLE).ok() }
    }
    fn drain(&self) -> io::Result<()> {
        let mut bytes = [0u8; 64];
        let count = unsafe { libc::read(self.fd, bytes.as_mut_ptr().cast(), bytes.len()) };
        if count < 0 {
            Err(io::Error::last_os_error())
        } else if count == 0 {
            Err(io::ErrorKind::UnexpectedEof.into())
        } else {
            Ok(())
        }
    }
}

struct Watch(JoinHandle<()>);
impl Watch {
    fn start() -> Option<Self> {
        let source = Source::subscribe()?;
        Some(Self(spawn_local(async move {
            loop {
                let result = source
                    .async_io(tokio::io::Interest::READABLE, Source::drain)
                    .await;
                if result
                    .as_ref()
                    .is_err_and(|e| e.kind() == io::ErrorKind::Interrupted)
                {
                    continue;
                }
                let _ = crate::with_hub(|ws| {
                    if result.is_ok() {
                        ws.sync_power();
                    } else {
                        // Fail closed if we can no longer detect unplugging.
                        ws.power.watch = None;
                        ws.power.assertion = None;
                        ws.power.status = "error";
                        ws.publish_service_settings();
                    }
                    Ok(())
                });
                if result.is_err() {
                    break;
                }
            }
        })))
    }
}
impl Drop for Watch {
    fn drop(&mut self) {
        self.0.abort();
    }
}

const MODES: [&str; 4] = ["off", "tasks", "sharing", "always"];
fn mode(v: &V) -> Option<&'static str> {
    MODES.into_iter().find(|s| v == *s)
}
fn requested(mode: &str, tasks: bool, sharing: bool) -> bool {
    match mode {
        "tasks" => tasks,
        "sharing" => tasks || sharing,
        "always" => true,
        _ => false,
    }
}

pub(super) struct Power {
    mode: &'static str,
    ac_only: bool,
    status: &'static str,
    assertion: Option<Assertion>,
    watch: Option<Watch>,
}
impl Power {
    pub fn load(store: &Store) -> Self {
        let saved = store
            .run("SELECT mode,acOnly FROM sleep_policy WHERE singleton=1", [])
            .ok()
            .and_then(|mut rows| rows.pop())
            .unwrap_or_default();
        Self {
            mode: mode(&saved["mode"]).unwrap_or("off"),
            ac_only: saved["acOnly"] != 0,
            status: "idle",
            assertion: None,
            watch: None,
        }
    }
    pub fn configure(&mut self, store: &Store, o: &V) -> Res<()> {
        let next = match o.get("sleepMode") {
            Some(v) => mode(v).ok_or(INVALID)?,
            None => self.mode,
        };
        let ac = match o.get("acOnly") {
            Some(v) => v.as_bool().ok_or(INVALID)?,
            None => self.ac_only,
        };
        if (next, ac) != (self.mode, self.ac_only) {
            store.run(
                "INSERT OR REPLACE INTO sleep_policy(singleton,mode,acOnly) VALUES(1,?,?)",
                params![next, ac],
            )?;
            self.mode = next;
            self.ac_only = ac;
        }
        Ok(())
    }
    fn apply(&mut self, wanted: bool, estimate: impl FnOnce() -> f64) -> &'static str {
        if !wanted || !self.ac_only {
            self.watch = None;
        } else {
            if self.watch.is_none() {
                self.watch = Watch::start();
            }
            if self.watch.is_none() {
                self.assertion = None;
                return "error";
            }
            // Only kIOPSTimeRemainingUnlimited means AC. Battery, UPS and
            // unknown estimates must not keep the Mac awake in AC-only mode.
            if estimate() != -2.0 {
                self.assertion = None;
                return "battery";
            }
        }
        if !wanted {
            self.assertion = None;
            return "idle";
        }
        if self.assertion.is_none() {
            self.assertion = Assertion::acquire();
        }
        if self.assertion.is_some() {
            "active"
        } else {
            "error"
        }
    }
}
impl Workspace {
    pub fn sync_power(&mut self) {
        if self.power.mode == "off" {
            return;
        }
        let previous = self.power.status;
        self.apply_power();
        if previous != self.power.status {
            self.publish_service_settings();
        }
    }
    pub(super) fn apply_power(&mut self) {
        let wanted = requested(self.power.mode, self.has_tasks(), crate::paseo::active());
        self.power.status = self
            .power
            .apply(wanted, || unsafe { IOPSGetTimeRemainingEstimate() });
    }
    pub(super) fn service_settings(&self) -> V {
        json!({"keepAlive":self.keep_alive,"sleepMode":self.power.mode,
               "acOnly":self.power.ac_only,"sleepStatus":self.power.status})
    }
    pub(super) fn publish_service_settings(&self) {
        let mut event = self.service_settings();
        event["type"] = "serviceSettings".into();
        publish(event)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn idle_sleep_policies() {
        for tasks in [false, true] {
            for sharing in [false, true] {
                assert!(!requested("off", tasks, sharing));
                assert_eq!(requested("tasks", tasks, sharing), tasks);
                assert_eq!(requested("sharing", tasks, sharing), tasks || sharing);
                assert!(requested("always", tasks, sharing));
            }
        }
    }

    #[tokio::test(flavor = "current_thread")]
    async fn power_transitions_release_and_restore_one_assertion() {
        let local = tokio::task::LocalSet::new();
        local
            .run_until(async {
                let mut power = Power {
                    mode: "always",
                    ac_only: true,
                    status: "idle",
                    assertion: None,
                    watch: None,
                };
                assert_eq!(power.apply(true, || -2.0), "active");
                let id = power.assertion.as_ref().unwrap().0;
                assert_eq!(power.apply(true, || -2.0), "active");
                assert_eq!(power.assertion.as_ref().unwrap().0, id);
                for limited in [1200.0, 0.0, -1.0] {
                    assert_eq!(power.apply(true, || limited), "battery");
                    assert!(power.assertion.is_none() && power.watch.is_some());
                }
                assert_eq!(power.apply(true, || -2.0), "active");
                power.ac_only = false;
                assert_eq!(power.apply(true, || unreachable!()), "active");
                assert!(power.watch.is_none());
                assert_eq!(power.apply(false, || unreachable!()), "idle");
                assert!(power.assertion.is_none());
            })
            .await;
    }
}
