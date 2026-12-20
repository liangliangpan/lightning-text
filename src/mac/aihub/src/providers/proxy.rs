//! Inherit the macOS system proxy for the Antigravity CLI. GUI launches do
//! not carry shell proxy variables, while the CLI needs Google endpoints.
use super::{Harness, Agy};
use std::{
    ffi::{c_char, c_void, CStr, CString},
    sync::OnceLock,
    time::{Duration, Instant},
};

type CFIndex = isize;
type CFTypeRef = *const c_void;
type CFStringRef = *const c_void;
type CFURLRef = *const c_void;
type CFArrayRef = *const c_void;
type CFDictionaryRef = *const c_void;
type CFNumberRef = *const c_void;
type CFErrorRef = *const c_void;
type CFRunLoopRef = *mut c_void;
type CFRunLoopSourceRef = *mut c_void;

const UTF8: u32 = 0x0800_0100;
const NUMBER_SINT64: i32 = 4;

#[repr(C)]
struct CFStreamClientContext {
    version: CFIndex,
    info: *mut c_void,
    retain: Option<extern "C" fn(*const c_void) -> *const c_void>,
    release: Option<extern "C" fn(*const c_void)>,
    copy_description: Option<extern "C" fn(*const c_void) -> CFStringRef>,
}

type PACCallback = extern "C" fn(*mut c_void, CFArrayRef, CFErrorRef);

#[link(name = "CFNetwork", kind = "framework")]
extern "C" {
    fn CFNetworkExecuteProxyAutoConfigurationURL(
        pac: CFURLRef,
        target: CFURLRef,
        callback: PACCallback,
        context: *mut CFStreamClientContext,
    ) -> CFRunLoopSourceRef;
}

extern "C" {
    fn CFStringCreateWithCString(
        alloc: *const c_void,
        value: *const c_char,
        encoding: u32,
    ) -> CFStringRef;
    fn CFURLCreateWithString(
        alloc: *const c_void,
        string: CFStringRef,
        base: CFURLRef,
    ) -> CFURLRef;
    fn CFRelease(value: CFTypeRef);
    fn CFStringGetCString(
        string: CFStringRef,
        buffer: *mut c_char,
        size: CFIndex,
        encoding: u32,
    ) -> bool;
    fn CFStringGetTypeID() -> usize;
    fn CFNumberGetTypeID() -> usize;
    fn CFGetTypeID(value: CFTypeRef) -> usize;
    fn CFNumberGetValue(number: CFNumberRef, kind: i32, value: *mut c_void) -> bool;
    fn CFArrayGetCount(array: CFArrayRef) -> CFIndex;
    fn CFArrayGetValueAtIndex(array: CFArrayRef, index: CFIndex) -> CFTypeRef;
    fn CFDictionaryGetValue(dictionary: CFDictionaryRef, key: CFTypeRef) -> CFTypeRef;
    fn CFRunLoopGetCurrent() -> CFRunLoopRef;
    fn CFRunLoopAddSource(run_loop: CFRunLoopRef, source: CFRunLoopSourceRef, mode: CFStringRef);
    fn CFRunLoopRemoveSource(run_loop: CFRunLoopRef, source: CFRunLoopSourceRef, mode: CFStringRef);
    fn CFRunLoopRunInMode(mode: CFStringRef, seconds: f64, handled: u8) -> i32;
    static kCFRunLoopDefaultMode: CFStringRef;
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
struct ProxyEnv {
    https: Option<String>,
    http: Option<String>,
    all: Option<String>,
}

#[derive(Debug, PartialEq)]
enum Route {
    Direct,
    Proxy(String),
}

#[derive(Default)]
struct Resolved {
    done: bool,
    proxy: Option<Route>,
}

fn alloc_string(value: &str) -> Option<CFStringRef> {
    let value = CString::new(value).ok()?;
    // SAFETY: value is a valid NUL-terminated UTF-8 string.
    let string = unsafe { CFStringCreateWithCString(std::ptr::null(), value.as_ptr(), UTF8) };
    (!string.is_null()).then_some(string)
}
fn create_url(value: &str) -> Option<CFURLRef> {
    let string = alloc_string(value)?;
    // SAFETY: string is a live CFString; a null base creates an absolute URL.
    let url = unsafe { CFURLCreateWithString(std::ptr::null(), string, std::ptr::null()) };
    unsafe { CFRelease(string) };
    (!url.is_null()).then_some(url)
}
unsafe fn string_value(value: CFStringRef) -> Option<String> {
    if value.is_null() {
        return None;
    }
    let mut buffer = [0i8; 512];
    if CFStringGetCString(value, buffer.as_mut_ptr(), buffer.len() as CFIndex, UTF8) {
        CStr::from_ptr(buffer.as_ptr()).to_str().ok().map(str::to_owned)
    } else {
        None
    }
}
unsafe fn key(name: &str) -> Option<CFStringRef> {
    let name = CString::new(name).ok()?;
    let key = CFStringCreateWithCString(std::ptr::null(), name.as_ptr(), UTF8);
    (!key.is_null()).then_some(key)
}
unsafe fn dictionary_string(dictionary: CFDictionaryRef, name: &str) -> Option<String> {
    let name = key(name)?;
    let value = CFDictionaryGetValue(dictionary, name);
    CFRelease(name);
    if value.is_null() || CFGetTypeID(value) != CFStringGetTypeID() {
        return None;
    }
    string_value(value)
}
unsafe fn dictionary_number(dictionary: CFDictionaryRef, name: &str) -> Option<i64> {
    let name = key(name)?;
    let value = CFDictionaryGetValue(dictionary, name);
    CFRelease(name);
    if value.is_null() || CFGetTypeID(value) != CFNumberGetTypeID() {
        return None;
    }
    let mut number = 0i64;
    if CFNumberGetValue(
        value,
        NUMBER_SINT64,
        &mut number as *mut i64 as *mut c_void,
    ) {
        Some(number)
    } else {
        None
    }
}
// PAC results are a list of proxy dictionaries, best first. Only SOCKS and
// HTTP proxies have a form the environment variables can carry.
unsafe fn first_proxy(proxies: CFArrayRef) -> Option<Route> {
    for index in 0..CFArrayGetCount(proxies) {
        let dictionary = CFArrayGetValueAtIndex(proxies, index);
        if dictionary.is_null() {
            continue;
        }
        let kind = dictionary_string(dictionary, "kCFProxyTypeKey")?;
        let scheme = match kind.as_str() {
            "kCFProxyTypeNone" => return Some(Route::Direct),
            "kCFProxyTypeSOCKS" => "socks5",
            "kCFProxyTypeHTTP" | "kCFProxyTypeHTTPS" => "http",
            _ => continue,
        };
        let host = dictionary_string(dictionary, "kCFProxyHostNameKey")?;
        let port = dictionary_number(dictionary, "kCFProxyPortNumberKey")?;
        if host.is_empty() || !(1..=65535).contains(&port) {
            continue;
        }
        let host = if host.contains(':') && !host.starts_with('[') {
            format!("[{host}]")
        } else {
            host
        };
        return Some(Route::Proxy(format!("{scheme}://{host}:{port}")));
    }
    None
}
extern "C" fn pac_finished(info: *mut c_void, proxies: CFArrayRef, _error: CFErrorRef) {
    if info.is_null() {
        return;
    }
    // SAFETY: info points to the Resolved owned by resolve_pac until done.
    unsafe {
        let state = &mut *(info as *mut Resolved);
        if !proxies.is_null() && state.proxy.is_none() {
            state.proxy = first_proxy(proxies);
        }
        state.done = true;
    }
}

fn resolve_pac(pac_url: &str, target_url: &str) -> Option<Route> {
    let pac = create_url(pac_url)?;
    let target = create_url(target_url)?;
    let mut state = Box::new(Resolved::default());
    let info = (&mut *state as *mut Resolved) as *mut c_void;
    let mut context = CFStreamClientContext {
        version: 0,
        info,
        retain: None,
        release: None,
        copy_description: None,
    };
    // SAFETY: both URLs and the context remain valid for the call; the
    // callback receives the Box pointer, which stays alive until completion.
    let (source, run_loop) = unsafe {
        let source = CFNetworkExecuteProxyAutoConfigurationURL(
            pac,
            target,
            pac_finished,
            &mut context,
        );
        if source.is_null() {
            CFRelease(pac);
            CFRelease(target);
            return None;
        }
        let run_loop = CFRunLoopGetCurrent();
        CFRunLoopAddSource(run_loop, source, kCFRunLoopDefaultMode);
        (source, run_loop)
    };
    let deadline = Instant::now() + Duration::from_millis(2000);
    while !state.done && Instant::now() < deadline {
        // SAFETY: the source is scheduled on this thread's run loop.
        let left = deadline.saturating_duration_since(Instant::now()).as_secs_f64();
        unsafe {
            CFRunLoopRunInMode(kCFRunLoopDefaultMode, left.min(0.05), 1);
        }
    }
    // SAFETY: remove and release the source; both Core Foundation objects are
    // owned by this function.
    unsafe {
        CFRunLoopRemoveSource(run_loop, source, kCFRunLoopDefaultMode);
        CFRelease(source as CFTypeRef);
        CFRelease(pac);
        CFRelease(target);
    }
    if !state.done {
        // A timed-out CFNetwork request may still hold the info pointer.
        // Leaking one tiny state avoids a late callback writing freed memory.
        std::mem::forget(state);
        return None;
    }
    state.proxy.take()
}

fn parse_scutil(text: &str) -> ProxyEnv {
    let mut values = std::collections::HashMap::new();
    for line in text.lines() {
        if let Some((name, value)) = line.split_once(" : ") {
            values.insert(name.trim(), value.trim());
        }
    }
    let enabled = |name: &str| matches!(values.get(name).copied(), Some("1" | "true"));
    let endpoint = |proxy: &str, port: &str| -> Option<String> {
        let host = *values.get(proxy)?;
        let port: u16 = values.get(port)?.parse().ok()?;
        if host.is_empty() || port == 0 {
            return None;
        }
        let host = if host.contains(':') && !host.starts_with('[') {
            format!("[{host}]")
        } else {
            host.to_owned()
        };
        Some(format!("http://{host}:{port}"))
    };
    let http = enabled("HTTPEnable")
        .then(|| endpoint("HTTPProxy", "HTTPPort"))
        .flatten();
    let https = enabled("HTTPSEnable")
        .then(|| endpoint("HTTPSProxy", "HTTPSPort"))
        .flatten();
    let socks = enabled("SOCKSEnable")
        .then(|| {
            let host = *values.get("SOCKSProxy")?;
            let port: u16 = values.get("SOCKSPort")?.parse().ok()?;
            (!host.is_empty() && port != 0).then(|| {
                let host = if host.contains(':') && !host.starts_with('[') {
                    format!("[{host}]")
                } else {
                    host.to_owned()
                };
                format!("socks5://{host}:{port}")
            })
        })
        .flatten();
    ProxyEnv {
        https: https
            .clone()
            .or_else(|| http.clone())
            .or_else(|| socks.clone()),
        http: http
            .clone()
            .or_else(|| https.clone())
            .or_else(|| socks.clone()),
        all: socks.or_else(|| https.or_else(|| http)),
    }
}

fn pac_url(text: &str) -> Option<String> {
    let mut pac_url = None;
    let mut enabled = false;
    for line in text.lines() {
        if let Some((name, value)) = line.split_once(" : ") {
            match name.trim() {
                "ProxyAutoConfigEnable" => enabled = matches!(value.trim(), "1" | "true"),
                "ProxyAutoConfigURLString" => pac_url = Some(value.trim().to_owned()),
                _ => {}
            }
        }
    }
    if !enabled {
        return None;
    }
    pac_url.filter(|url| !url.is_empty())
}

async fn route(url: String, target: &'static str) -> Option<Route> {
    // CFNetwork drives a private run loop for up to two seconds. Never run
    // it on the thread which serves all other sessions and paired devices.
    tokio::task::spawn_blocking(move || resolve_pac(&url, target))
        .await
        .ok()?
}

async fn detect() -> Option<ProxyEnv> {
    let output = tokio::time::timeout(
        Duration::from_secs(1),
        tokio::process::Command::new("/usr/sbin/scutil")
            .arg("--proxy")
            .kill_on_drop(true)
            .output(),
    )
    .await
    .ok()?
    .ok()?;
    if !output.status.success() {
        return None;
    }
    let text = String::from_utf8_lossy(&output.stdout);
    if let Some(url) = pac_url(&text) {
        match route(url, "https://daily-cloudcode-pa.googleapis.com/").await {
            Some(Route::Direct) => return None, // Explicit DIRECT also wins over manual settings.
            Some(Route::Proxy(proxy)) => {
                return Some(ProxyEnv {
                    https: Some(proxy.clone()),
                    http: Some(proxy.clone()),
                    all: Some(proxy),
                });
            }
            None => {}
        }
    }
    let explicit = parse_scutil(&text);
    (explicit.https.is_some() || explicit.http.is_some() || explicit.all.is_some())
        .then_some(explicit)
}

async fn system_proxy() -> Option<ProxyEnv> {
    use tokio::sync::Mutex;
    static CACHE: OnceLock<Mutex<Option<(Instant, Option<ProxyEnv>)>>> = OnceLock::new();
    let cache = CACHE.get_or_init(|| Mutex::new(None));
    let mut guard = cache.lock().await;
    const TTL: Duration = Duration::from_secs(60);
    if let Some((at, value)) = guard.as_ref() {
        if at.elapsed() < TTL {
            return value.clone();
        }
    }
    let value = detect().await;
    *guard = Some((Instant::now(), value.clone()));
    value
}

fn inherited() -> bool {
    [
        "HTTPS_PROXY",
        "https_proxy",
        "HTTP_PROXY",
        "http_proxy",
        "ALL_PROXY",
        "all_proxy",
    ]
    .iter()
    .any(|name| std::env::var_os(name).is_some_and(|value| !value.is_empty()))
}

/// Add system proxy variables only when the parent has none. The CLI is an
/// external process; only its own environment changes, never this helper's.
pub(super) async fn apply(cmd: &mut tokio::process::Command, harness: Harness) {
    if harness != Agy || inherited() {
        return;
    }
    let Some(proxy) = system_proxy().await else {
        return;
    };
    for (name, value) in [
        ("HTTPS_PROXY", proxy.https.as_deref()),
        ("https_proxy", proxy.https.as_deref()),
        ("HTTP_PROXY", proxy.http.as_deref()),
        ("http_proxy", proxy.http.as_deref()),
        ("ALL_PROXY", proxy.all.as_deref()),
        ("all_proxy", proxy.all.as_deref()),
    ] {
        if let Some(value) = value {
            cmd.env(name, value);
        }
    }
    let has_no_proxy = ["NO_PROXY", "no_proxy"]
        .iter()
        .any(|name| std::env::var_os(name).is_some_and(|value| !value.is_empty()));
    if !has_no_proxy {
        cmd.env("NO_PROXY", "localhost,127.0.0.1,::1")
            .env("no_proxy", "localhost,127.0.0.1,::1");
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    use std::io::{Read, Write};

    #[test]
    fn pac_result_selects_socks_for_google_and_direct_for_other_hosts() {
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let port = listener.local_addr().unwrap().port();
        let stop = std::sync::Arc::new(std::sync::atomic::AtomicBool::new(false));
        let flag = stop.clone();
        let server = std::thread::spawn(move || {
            listener.set_nonblocking(true).unwrap();
            while !flag.load(std::sync::atomic::Ordering::Relaxed) {
                match listener.accept() {
                    Ok((mut stream, _)) => {
                        let _ = stream.set_read_timeout(Some(Duration::from_secs(1)));
                        let mut request = [0u8; 2048];
                        let _ = stream.read(&mut request);
                        let body = "function FindProxyForURL(url, host) {\n  if (host.indexOf(\"googleapis.com\") >= 0) return \"SOCKS5 127.0.0.1:1081; SOCKS 127.0.0.1:1081; DIRECT;\";\n  return \"DIRECT; PROXY 127.0.0.1:1081\";\n}\n";
                        let response = format!(
                            "HTTP/1.1 200 OK\r\nContent-Type: application/x-ns-proxy-autoconfig\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                            body.len(),
                            body
                        );
                        let _ = stream.write_all(response.as_bytes());
                    }
                    Err(error) if error.kind() == std::io::ErrorKind::WouldBlock => {
                        std::thread::sleep(Duration::from_millis(5));
                    }
                    Err(_) => break,
                }
            }
        });
        let pac = format!("http://127.0.0.1:{port}/proxy.pac");
        let proxy = resolve_pac(&pac, "https://daily-cloudcode-pa.googleapis.com/");
        let direct = resolve_pac(&pac, "https://example.invalid/");
        stop.store(true, std::sync::atomic::Ordering::Relaxed);
        server.join().unwrap();
        assert_eq!(proxy, Some(Route::Proxy("socks5://127.0.0.1:1081".into())));
        assert_eq!(direct, Some(Route::Direct));
    }

    #[tokio::test(flavor = "current_thread")]
    async fn slow_pac_never_stalls_other_sessions() {
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let url = format!("http://{}/slow.pac", listener.local_addr().unwrap());
        let pending = tokio::spawn(route(url, "https://example.invalid/"));
        let start = Instant::now();
        tokio::time::sleep(Duration::from_millis(40)).await;
        assert!(start.elapsed() < Duration::from_millis(500));
        assert!(!pending.is_finished());
        drop(listener);
        assert_eq!(pending.await.unwrap(), None);
    }

    #[test]
    fn scutil_pac_and_explicit_proxies_are_parsed() {
        let pac = "  HTTPEnable : 0\n  HTTPSEnable : 0\n  SOCKSEnable : 0\n  ProxyAutoConfigEnable : 1\n  ProxyAutoConfigURLString : http://127.0.0.1:8070/proxy.pac\n";
        assert_eq!(parse_scutil(pac), ProxyEnv::default());
        let explicit = "  HTTPEnable : 1\n  HTTPProxy : 127.0.0.1\n  HTTPPort : 8888\n  HTTPSEnable : 0\n  HTTPSProxy : \n  HTTPSPort : 0\n  SOCKSEnable : 0\n  SOCKSProxy : \n  SOCKSPort : 0\n  ProxyAutoConfigEnable : 0\n  ProxyAutoConfigURLString : \n";
        assert_eq!(
            parse_scutil(explicit),
            ProxyEnv {
                https: Some("http://127.0.0.1:8888".into()),
                http: Some("http://127.0.0.1:8888".into()),
                all: Some("http://127.0.0.1:8888".into()),
            }
        );
        let socks = "  SOCKSEnable : 1\n  SOCKSProxy : ::1\n  SOCKSPort : 1081\n";
        assert_eq!(
            parse_scutil(socks).all.as_deref(),
            Some("socks5://[::1]:1081")
        );
    }
}
