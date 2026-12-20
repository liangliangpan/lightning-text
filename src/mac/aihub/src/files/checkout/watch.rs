//! Let macOS coalesce directory changes. The callback runs on a serial dispatch queue,
//! never holds the Workspace, and stores at most one pending invalidation.
use core_foundation::{array::CFArray, base::TCFType, string::CFString};
use std::{ffi::c_void, ptr, sync::Arc};
use tokio::sync::mpsc;

type Ptr = *mut c_void;
type Signal = mpsc::Sender<()>;

#[repr(C)]
struct Context {
    version: isize,
    info: Ptr,
    retain: extern "C" fn(Ptr) -> Ptr,
    release: extern "C" fn(Ptr),
    description: Ptr,
}

extern "C" fn retain(p: Ptr) -> Ptr {
    unsafe { Arc::increment_strong_count(p.cast::<Signal>()) }
    p
}
extern "C" fn release(p: Ptr) {
    unsafe { Arc::decrement_strong_count(p.cast::<Signal>()) }
}
extern "C" fn notify(_: Ptr, p: Ptr, _: usize, _: Ptr, _: Ptr, _: Ptr) {
    let signal = unsafe { &*p.cast::<Signal>() };
    let _ = signal.try_send(());
}

#[link(name = "CoreServices", kind = "framework")]
extern "C" {
    fn FSEventStreamCreate(
        allocator: Ptr,
        callback: extern "C" fn(Ptr, Ptr, usize, Ptr, Ptr, Ptr),
        context: *mut Context,
        paths: *const c_void,
        since: u64,
        latency: f64,
        flags: u32,
    ) -> Ptr;
    fn FSEventStreamSetDispatchQueue(stream: Ptr, queue: Ptr);
    fn FSEventStreamStart(stream: Ptr) -> u8;
    fn FSEventStreamStop(stream: Ptr);
    fn FSEventStreamInvalidate(stream: Ptr);
    fn FSEventStreamRelease(stream: Ptr);
    fn dispatch_queue_create(label: *const i8, attr: Ptr) -> Ptr;
    fn dispatch_release(queue: Ptr);
}

pub(super) struct Watch(Ptr);
impl Watch {
    pub fn start(paths: &[&str], tx: Signal) -> Option<Self> {
        let paths =
            CFArray::from_CFTypes(&paths.iter().map(|p| CFString::new(p)).collect::<Vec<_>>());
        let signal = Arc::new(tx);
        let mut context = Context {
            version: 0,
            info: Arc::as_ptr(&signal) as Ptr,
            retain,
            release,
            description: ptr::null_mut(),
        };
        unsafe {
            let stream = FSEventStreamCreate(
                ptr::null_mut(),
                notify,
                &mut context,
                paths.as_CFTypeRef(),
                u64::MAX,
                0.3,
                0,
            );
            if stream.is_null() {
                return None;
            }
            // The stream retains both its callback context and delivery queue.
            let queue = dispatch_queue_create(c"LightningText.checkout".as_ptr(), ptr::null_mut());
            FSEventStreamSetDispatchQueue(stream, queue);
            dispatch_release(queue);
            if FSEventStreamStart(stream) == 0 {
                FSEventStreamInvalidate(stream);
                FSEventStreamRelease(stream);
                return None;
            }
            Some(Self(stream))
        }
    }
}
impl Drop for Watch {
    fn drop(&mut self) {
        unsafe {
            FSEventStreamStop(self.0);
            FSEventStreamInvalidate(self.0);
            FSEventStreamRelease(self.0);
        }
    }
}
