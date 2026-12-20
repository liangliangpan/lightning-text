//! Paseo client. Credentials travel only in the application hello, after
//! authenticating the relay peer (Noise NK) or the direct WSS endpoint.
use crate::{
    paseo::channel::{Channel, Initiator, MAX},
    Res, V,
};
use base64::{
    engine::general_purpose::{STANDARD, URL_SAFE_NO_PAD},
    Engine,
};
use futures_util::{SinkExt, StreamExt};
use serde_json::json;
use std::{net::IpAddr, time::Duration};
use tokio::{net::TcpStream, time::timeout};
use tokio_tungstenite::{
    connect_async_with_config,
    tungstenite::{http::uri::Authority, protocol::WebSocketConfig, Error, Message},
    MaybeTlsStream, WebSocketStream,
};
use uuid::Uuid;

const ADDRESS: &str = "AI_HOST_ADDRESS";
pub(super) const AUTH: &str = "AI_HOST_AUTH";
pub(super) const REQUIRED: &str = "AI_HOST_PASSWORD_REQUIRED";
const UPGRADE_REJECTED: &str = "AI_HOST_UPGRADE_REJECTED";
const SECURITY: &str = "AI_HOST_SECURITY";
const PROTOCOL: &str = "AI_HOST_PROTOCOL";
const OFFLINE: &str = "AI_HOST_OFFLINE";
const LIMIT: Duration = Duration::from_secs(15);

struct Endpoint {
    url: String,
    peer: Option<(String, [u8; 32])>,
    password: String,
}

fn authority(raw: &str) -> Option<Authority> {
    if raw.contains('@') {
        return None;
    }
    let a: Authority = raw.parse().ok()?;
    if a.host().is_empty() {
        return None;
    }
    let suffix = raw.strip_prefix(a.host())?;
    if !suffix.is_empty() && a.port_u16()? == 0 {
        return None;
    }
    Some(a)
}

// A #connect= link is percent encoded twice: first the URI's individual
// server id and query values, then the complete relay:// URI in the fragment.
// Decode the outer layer without treating a literal plus as a space.
fn component(raw: &str) -> Option<String> {
    let escaped = format!("value={}", raw.replace('+', "%2B").replace('&', "%26"));
    let value = form_urlencoded::parse(escaped.as_bytes()).next()?.1;
    if value.contains(char::REPLACEMENT_CHARACTER) {
        return None;
    }
    Some(value.into_owned())
}

fn uri(input: &str) -> Option<Endpoint> {
    let (scheme, rest) = input.split_once("://")?;
    if rest.contains(['#', '\\']) || rest.chars().any(char::is_whitespace) {
        return None;
    }
    let (target, query) = rest.split_once('?').unwrap_or((rest, ""));
    let (raw, path) = target.split_once('/').unwrap_or((target, ""));
    let address = authority(raw)?;
    let mut password = None;
    let mut key = None;
    let mut ssl = None;
    let mut protected = false;
    for (name, value) in form_urlencoded::parse(query.as_bytes()) {
        if value.contains(char::REPLACEMENT_CHARACTER) {
            return None;
        }
        match name.as_ref() {
            "password" if password.is_none() && value.len() <= 4096 => {
                password = Some(value.into_owned())
            }
            "key" if scheme == "relay" && key.is_none() => key = Some(value),
            "ssl" if matches!(scheme, "relay" | "tcp") && ssl.is_none() => {
                ssl = Some(value.parse::<bool>().ok()?)
            }
            "security" if scheme == "relay" && !protected && value == "protected" => {
                protected = true
            }
            _ => return None,
        }
    }
    let password = password.unwrap_or_default();
    if scheme == "relay" {
        let id = component(path)?;
        if id.contains('/') {
            return None;
        }
        return relay(address, &id, &key?, Some(ssl.unwrap_or(false)), password);
    }
    let tls = match scheme {
        "tcp" if address.port_u16().is_some() && path.is_empty() => ssl.unwrap_or(false),
        "ws" => false,
        "wss" => true,
        _ => return None,
    };
    let path = if path.is_empty() { "ws" } else { path };
    let mut host = raw.to_owned();
    if !tls {
        if address.host().eq_ignore_ascii_case("localhost") {
            host = format!("127.0.0.1{}", &raw[address.host().len()..]);
        } else if !address
            .host()
            .trim_matches(['[', ']'])
            .parse::<IpAddr>()
            .ok()?
            .is_loopback()
        {
            return None;
        }
    }
    let scheme = if tls { "wss" } else { "ws" };
    Some(Endpoint {
        url: format!("{scheme}://{host}/{path}"),
        peer: None,
        password,
    })
}

fn parse(address: &str) -> Option<Endpoint> {
    let input = address.trim();
    if input.is_empty() || input.len() > 16384 {
        return None;
    }
    if !input.starts_with('{') {
        if let Some((_, encoded)) = input.split_once("#connect=") {
            let link = if encoded.starts_with("relay://") {
                encoded.to_owned()
            } else {
                component(encoded)?
            };
            if !link.starts_with("relay://") {
                return None;
            }
            return uri(&link);
        }
        if !input.contains("#offer=") {
            if input.contains("://") {
                return uri(input);
            }
            if input.bytes().all(|b| b.is_ascii_digit()) {
                return uri(&format!("tcp://127.0.0.1:{input}"));
            }
            if input.contains(':') {
                return uri(&format!("tcp://{input}"));
            }
        }
    }
    let offer: V = if input.starts_with('{') {
        serde_json::from_str(input).ok()?
    } else {
        let encoded = input
            .split_once("#offer=")
            .map_or(input, |(_, value)| value.trim());
        let bytes = URL_SAFE_NO_PAD
            .decode(encoded.trim_end_matches('='))
            .or_else(|_| STANDARD.decode(encoded))
            .ok()?;
        serde_json::from_slice(&bytes).ok()?
    };
    if offer["v"] != 2
        || offer
            .get("minimumSecurityMode")
            .is_some_and(|x| x != "protected")
    {
        return None;
    }
    let settings = &offer["relay"];
    let tls = match settings.get("useTls") {
        Some(value) => Some(value.as_bool()?),
        None => None,
    };
    relay(
        authority(settings["endpoint"].as_str()?)?,
        offer["serverId"].as_str()?,
        offer["daemonPublicKeyB64"].as_str()?,
        tls,
        String::new(),
    )
}

fn relay(
    address: Authority,
    id: &str,
    key: &str,
    tls: Option<bool>,
    password: String,
) -> Option<Endpoint> {
    let key: [u8; 32] = STANDARD.decode(key).ok()?.try_into().ok()?;
    let port = address.port_u16()?;
    if id.trim().is_empty() || id.len() > 256 || id.chars().any(char::is_control) || key == [0; 32]
    {
        return None;
    }
    let tls = tls.unwrap_or(port == 443);
    let scheme = if tls { "wss" } else { "ws" };
    let query = form_urlencoded::Serializer::new(String::new())
        .append_pair("serverId", id)
        .append_pair("role", "client")
        .append_pair("v", "2")
        .append_pair("connectionId", &Uuid::new_v4().to_string())
        .finish();
    Some(Endpoint {
        url: format!("{scheme}://{address}/ws?{query}"),
        peer: Some((id.to_owned(), key)),
        password,
    })
}

pub(super) fn validate(address: &str) -> Res<()> {
    parse(address).map(|_| ()).ok_or_else(|| ADDRESS.into())
}

type Socket = WebSocketStream<MaybeTlsStream<TcpStream>>;
pub(super) struct Transport {
    socket: Socket,
    channel: Option<Channel>,
    binary_upload: bool,
    downloads: std::collections::HashMap<String, Download>,
}

// One transfer per issued request ID. Interleaved timeline events and files
// must survive cancellation of recv() when an outgoing message wins select!.
#[derive(Default)]
struct Download {
    path: V,
    meta: V,
    bytes: Vec<u8>,
}
impl Download {
    fn push(&mut self, opcode: u8, payload: &[u8]) -> Res<bool> {
        match opcode {
            0x10 if self.meta.is_null() && payload.len() >= 2 => {
                if u16::from_be_bytes([payload[0], payload[1]]) as usize != payload.len() - 2 {
                    return Err(PROTOCOL.into());
                }
                let meta: V = serde_json::from_slice(&payload[2..]).map_err(|_| PROTOCOL)?;
                if meta["size"].as_u64().ok_or(PROTOCOL)? > crate::files::MAX {
                    return Err("AI_FILE_LIMIT".into());
                }
                if !matches!(meta["encoding"].as_str(), Some("binary" | "utf-8"))
                    || !meta["mime"].is_string()
                {
                    return Err(PROTOCOL.into());
                }
                self.meta = meta;
            }
            0x11 if self.bytes.len() + payload.len()
                <= self.meta["size"].as_u64().ok_or(PROTOCOL)? as usize =>
            {
                self.bytes.extend_from_slice(payload)
            }
            0x12 if payload.is_empty()
                && Some(self.bytes.len() as u64) == self.meta["size"].as_u64() =>
            {
                if self.meta["encoding"] == "utf-8" && std::str::from_utf8(&self.bytes).is_err() {
                    return Err(PROTOCOL.into());
                }
                return Ok(true);
            }
            _ => return Err(PROTOCOL.into()),
        }
        Ok(false)
    }
}

async fn next(socket: &mut Socket) -> Res<Message> {
    loop {
        match socket.next().await {
            Some(Ok(m @ (Message::Text(_) | Message::Binary(_)))) => return Ok(m),
            // Tungstenite queues a pong and flushes it on the next poll.
            Some(Ok(Message::Ping(_) | Message::Pong(_))) => continue,
            Some(Ok(Message::Close(Some(f)))) => {
                let code: u16 = f.code.into();
                return Err(match (code, f.reason.as_str()) {
                    (_, "Password required") => REQUIRED,
                    (_, "Incorrect password") => AUTH,
                    (4002 | 4003, _) => SECURITY,
                    _ => OFFLINE,
                }
                .into());
            }
            _ => return Err(OFFLINE.into()),
        }
    }
}

async fn secure(socket: &mut Socket, key: &[u8]) -> Res<(Channel, String)> {
    let (initiator, hello) = Initiator::start(key).ok_or(SECURITY)?;
    loop {
        // The relay can accept the client before it has a daemon data socket.
        // Replay the identical packet (including the original ephemeral key).
        socket
            .send(Message::text(hello.clone()))
            .await
            .map_err(|_| OFFLINE)?;
        let Ok(message) = timeout(Duration::from_secs(1), next(socket)).await else {
            continue;
        };
        let Message::Text(text) = message? else {
            return Err(SECURITY.into());
        };
        let channel = initiator.finish(&text).ok_or(SECURITY)?;
        return Ok((channel, text.to_string()));
    }
}

pub(super) async fn connect(address: &str, password: &str) -> Res<(Transport, V)> {
    timeout(LIMIT, open(address, password))
        .await
        .map_err(|_| OFFLINE)?
}

async fn open(address: &str, password: &str) -> Res<(Transport, V)> {
    let endpoint = parse(address).ok_or(ADDRESS)?;
    // Allow the base64 form of a protected record without unbounded buffering.
    let config = WebSocketConfig::default()
        .read_buffer_size(16 << 10)
        .write_buffer_size(16 << 10)
        .max_message_size(Some(12 << 20))
        .max_frame_size(Some(12 << 20));
    let (mut socket, _) = connect_async_with_config(endpoint.url.as_str(), Some(config), true)
        .await
        .map_err(|err| match err {
            // No Paseo password is sent until the WebSocket and secure channel are ready.
            Error::Http(r) if matches!(r.status().as_u16(), 401 | 403) => UPGRADE_REJECTED,
            Error::Tls(_) => SECURITY,
            _ => OFFLINE,
        })?;
    let (channel, retry) = if let Some((_, key)) = &endpoint.peer {
        let (channel, ready) = secure(&mut socket, key).await?;
        (Some(channel), Some(ready))
    } else {
        (None, None)
    };
    let mut transport = Transport {
        socket,
        channel,
        binary_upload: false,
        downloads: Default::default(),
    };
    let mut hello = json!({"type":"hello","protocolVersion":1,"clientType":"cli",
        "clientId":Uuid::new_v4().to_string(),
        "clientInfo":{"name":"LightningText AI Hub","appKind":"LightningText","platform":"macos"},
        "capabilities":{"hello_rejection":true,"evolvable_hello_rejection":true,
            "all_providers":true,"project_updates":true,"agent_active_turn_behaviors":true,
            "reasoning_merge_enum":true}});
    let password = if password.is_empty() {
        endpoint.password.as_str()
    } else {
        password
    };
    if !password.is_empty() {
        hello["auth"] = json!({"kind":"password","password":password});
    }
    transport.write(&hello).await?;
    let mut status = transport.read(retry.as_deref()).await?;
    let info = status.get_mut("payload").map(V::take).ok_or(PROTOCOL)?;
    // The v1 schema permits older daemons to omit protocolVersion in their
    // status reply. An explicit incompatible version must still fail.
    if status["type"] != "status"
        || info["status"] != "server_info"
        || info
            .get("protocolVersion")
            .is_some_and(|version| version != 1)
    {
        return Err(PROTOCOL.into());
    }
    let id = info["serverId"]
        .as_str()
        .filter(|id| !id.trim().is_empty())
        .ok_or(PROTOCOL)?;
    if endpoint.peer.is_some_and(|(expected, _)| expected != id) {
        return Err(SECURITY.into());
    }
    transport.binary_upload = info["features"]["lightningtextBinaryUpload"] == true;
    Ok((transport, info))
}

impl Transport {
    async fn write(&mut self, frame: &V) -> Res<()> {
        let packet = match &mut self.channel {
            Some(channel) => channel.seal(frame).ok_or(SECURITY)?,
            None => {
                let text = frame.to_string();
                if text.len() > MAX {
                    return Err(PROTOCOL.into());
                }
                Message::text(text)
            }
        };
        self.transmit(packet).await
    }
    async fn transmit(&mut self, packet: Message) -> Res<()> {
        timeout(LIMIT, self.socket.send(packet))
            .await
            .map_err(|_| OFFLINE)?
            .map_err(|_| OFFLINE.into())
    }
    pub(super) async fn send(&mut self, message: &V) -> Res<()> {
        if self.binary_upload {
            if let Some(channel) = &mut self.channel {
                if let Some(data) = crate::paseo::host_block(message) {
                    let packet = channel.binary_frame(&data).ok_or(SECURITY)?;
                    return self.transmit(packet).await;
                }
            }
        }
        if message["type"] == "file_explorer_request" && message["acceptBinary"] == true {
            self.downloads.insert(
                message["requestId"].as_str().ok_or(PROTOCOL)?.into(),
                Download {
                    path: message["path"].clone(),
                    ..Default::default()
                },
            );
        }
        self.write(&json!({"type":"session","message":message}))
            .await
    }
    pub(super) fn expire_downloads(&mut self, active: impl Fn(&str) -> bool) {
        self.downloads.retain(|id, _| active(id));
    }
    fn transfer(&mut self, bytes: &[u8]) -> Res<Option<V>> {
        let prefix = 2 + *bytes.get(1).ok_or(PROTOCOL)? as usize;
        let key =
            std::str::from_utf8(bytes.get(2..prefix).ok_or(PROTOCOL)?).map_err(|_| PROTOCOL)?;
        let Some(download) = self.downloads.get_mut(key) else {
            return Ok(None);
        };
        let result = download.push(bytes[0], &bytes[prefix..]);
        if matches!(result, Ok(false)) {
            return Ok(None);
        }
        let file = self.downloads.remove(key).ok_or(PROTOCOL)?;
        let mut payload = match result {
            Err(e) => json!({"error":e}),
            Ok(_) => crate::files::Reply::Bytes(file.meta, file.bytes).inline(&file.path),
        };
        payload["requestId"] = key.into();
        let mut message = json!({"type":"file_explorer_response"});
        message["payload"] = payload;
        Ok(Some(message))
    }
    // Only await the next WS frame. No cancellation point between consuming
    // an application message, advancing Noise nonces and returning it.
    async fn read(&mut self, retry: Option<&str>) -> Res<V> {
        loop {
            let packet = next(&mut self.socket).await?;
            if matches!(&packet, Message::Text(t) if retry==Some(t.as_str())) {
                continue;
            }
            let mut frame: V = match &mut self.channel {
                Some(channel) => {
                    let (kind, bytes) = channel.open_record(packet).ok_or(SECURITY)?;
                    if kind == 1 {
                        if let Some(v) = self.transfer(&bytes)? {
                            return Ok(v);
                        }
                        continue;
                    }
                    serde_json::from_slice(&bytes).map_err(|_| PROTOCOL)?
                }
                None if matches!(packet, Message::Binary(_)) && packet.len() <= MAX => {
                    if let Some(v) = self.transfer(&packet.into_data())? {
                        return Ok(v);
                    }
                    continue;
                }
                None if packet.len() <= MAX => {
                    serde_json::from_slice(&packet.into_data()).map_err(|_| PROTOCOL)?
                }
                None => return Err(PROTOCOL.into()),
            };
            match frame["type"].as_str() {
                Some("hello.rejected") => {
                    return Err(match frame["reason"].as_str() {
                        Some("password_required") => REQUIRED,
                        Some("incorrect_password") => AUTH,
                        _ => PROTOCOL,
                    }
                    .into())
                }
                Some("session") if frame["message"]["type"].is_string() => {
                    if let Some(id) = frame["message"]["payload"]["requestId"].as_str() {
                        self.downloads.remove(id);
                    }
                    return Ok(frame["message"].take());
                }
                Some("pong") => continue,
                _ => return Err(PROTOCOL.into()),
            }
        }
    }
    pub(super) async fn recv(&mut self) -> Res<V> {
        self.read(None).await
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::paseo::channel::keys;
    use tokio::net::TcpListener;
    use tokio_tungstenite::accept_async;

    fn offer(key: &[u8], endpoint: &str) -> V {
        json!({"v":2,"serverId":"test id","daemonPublicKeyB64":STANDARD.encode(key),
            "minimumSecurityMode":"protected","relay":{"endpoint":endpoint}})
    }
    fn status(id: &str) -> V {
        json!({"type":"session","message":{"type":"status","payload":{
            "status":"server_info","protocolVersion":1,"serverId":id}}})
    }

    #[test]
    fn paired_uri_and_private_password() {
        let public = STANDARD.encode(keys().unwrap().public);
        let query = form_urlencoded::Serializer::new(String::new())
            .append_pair("key", &public)
            .append_pair("ssl", "true")
            .append_pair("security", "protected")
            .append_pair("password", "A +&?=密码")
            .finish();
        let link = format!("relay://relay.paseo.sh:443/test%20id?{query}");
        let encoded: String = form_urlencoded::byte_serialize(link.as_bytes()).collect();
        for raw in [
            &link,
            &format!("paseo://pair#connect={encoded}"),
            &format!("https://app.paseo.sh/#connect={encoded}"),
        ] {
            let endpoint = parse(raw).unwrap();
            assert_eq!(endpoint.password, "A +&?=密码");
            assert_eq!(endpoint.peer.unwrap().0, "test id");
            let prefix =
                "wss://relay.paseo.sh:443/ws?serverId=test+id&role=client&v=2&connectionId=";
            assert!(Uuid::parse_str(endpoint.url.strip_prefix(prefix).unwrap()).is_ok());
        }
        for raw in [
            "tcp://localhost:6767?password=test%2Bpass",
            "ws://localhost:6767/ws?password=test%2Bpass",
        ] {
            let endpoint = parse(raw).unwrap();
            assert_eq!(endpoint.password, "test+pass");
            assert_eq!(endpoint.url, "ws://127.0.0.1:6767/ws");
        }
        for raw in [
            "paseo://pair#connect=ws%3A%2F%2Flocalhost%3A6767",
            "tcp://192.168.1.2:6767?password=secret",
            "relay://host:444/id?password=hidden",
            &link.replace("protected", "legacy"),
            &link.replace("test%20id", "test%2Fid"),
        ] {
            assert_eq!(validate(raw).unwrap_err(), ADDRESS);
        }
    }

    #[test]
    fn validate_routes() {
        let base = offer(&keys().unwrap().public, "relay.paseo.sh:443");
        let literal = base.to_string();
        let encoded = URL_SAFE_NO_PAD.encode(&literal);
        for raw in [
            &literal,
            &encoded,
            &format!("https://app.paseo.sh/#offer={encoded}"),
            &STANDARD.encode(&literal),
        ] {
            validate(raw).unwrap();
            let route = parse(raw).unwrap();
            assert!(route.url.starts_with(
                "wss://relay.paseo.sh:443/ws?serverId=test+id&role=client&v=2&connectionId="
            ));
            assert_ne!(route.url, parse(raw).unwrap().url);
        }
        for raw in [
            "ws://localhost:6767",
            "localhost:6767",
            "6767",
            "tcp://host.test:443?ssl=true",
            "ws://127.0.0.1:6767/ws",
            "ws://[::1]:6767/",
            "wss://host.test",
        ] {
            assert!(parse(raw).unwrap().url.ends_with("/ws"));
        }
        for raw in [
            "",
            "{}",
            "ws://192.168.1.2:6767",
            "ws://localhost.evil",
            "ws://localhost:0",
            "wss://host:90000",
            "wss://user:password@host",
            "wss://example.com?password=hidden&password=duplicate",
            "https://example.com/#offer=bad",
            "ws://127.0.0.1@host",
            "ws://localhost:bad",
        ] {
            assert_eq!(validate(raw).unwrap_err(), ADDRESS);
        }
        for (path, value) in [
            ("/v", json!(1)),
            ("/daemonPublicKeyB64", json!("invalid")),
            ("/relay/endpoint", json!("host:443/route")),
            ("/minimumSecurityMode", json!("legacy")),
        ] {
            let mut bad = base.clone();
            *bad.pointer_mut(path).unwrap() = value;
            assert_eq!(validate(&bad.to_string()).unwrap_err(), ADDRESS);
        }
    }

    #[tokio::test(flavor = "current_thread")]
    async fn upgrade_denied_before_password() {
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = format!("ws://{}", listener.local_addr().unwrap());
        let server = async {
            for status in [401, 403] {
                let mut stream = listener.accept().await.unwrap().0;
                let mut request = String::new();
                while !request.ends_with("\r\n\r\n") {
                    request.push(stream.read_u8().await.unwrap() as char);
                    assert!(request.len() < 4096);
                }
                assert!(!request.contains("sample-secret"));
                let response = format!("HTTP/1.1 {status} Denied\r\nContent-Length: 0\r\n\r\n");
                stream.write_all(response.as_bytes()).await.unwrap();
            }
        };
        let client = async {
            for _ in 0..2 {
                assert_eq!(
                    connect(&addr, "sample-secret").await.err().unwrap(),
                    UPGRADE_REJECTED
                );
            }
        };
        tokio::join!(server, client);
    }

    #[tokio::test(flavor = "current_thread")]
    async fn direct_auth_and_session() {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = format!("ws://{}", listener.local_addr().unwrap());
        let server = async {
            for password in ["", "wrong", "valid"] {
                let mut ws = accept_async(listener.accept().await.unwrap().0)
                    .await
                    .unwrap();
                let hello: V =
                    serde_json::from_slice(&ws.next().await.unwrap().unwrap().into_data()).unwrap();
                assert_eq!(hello["auth"]["password"].as_str().unwrap_or(""), password);
                if password != "valid" {
                    let reason = if password.is_empty() {
                        "password_required"
                    } else {
                        "incorrect_password"
                    };
                    ws.send(Message::text(
                        json!({"type":"hello.rejected","reason":reason,"message":"private"})
                            .to_string(),
                    ))
                    .await
                    .unwrap();
                } else {
                    ws.send(Message::text(status("local").to_string()))
                        .await
                        .unwrap();
                    let ping: V =
                        serde_json::from_slice(&ws.next().await.unwrap().unwrap().into_data())
                            .unwrap();
                    assert_eq!(
                        ping,
                        json!({"type":"session","message":{"type":"ping","requestId":"1"}})
                    );
                    ws.send(Message::text(r#"{"type":"session","message":{"type":"pong","payload":{"requestId":"1"}}}"#)).await.unwrap();
                }
            }
        };
        let client = async {
            for (password, error) in [("", REQUIRED), ("wrong", AUTH)] {
                assert_eq!(connect(&addr, password).await.err().unwrap(), error);
            }
            let (mut transport, info) = connect(&addr, "valid").await.unwrap();
            assert_eq!(info["serverId"], "local");
            transport
                .send(&json!({"type":"ping","requestId":"1"}))
                .await
                .unwrap();
            assert_eq!(transport.recv().await.unwrap()["payload"]["requestId"], "1");
        };
        tokio::join!(server, client);
    }

    #[tokio::test(flavor = "current_thread")]
    async fn protected_retry_reconnect_and_cancellation() {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let key = keys().unwrap();
        let addr = offer(&key.public, &listener.local_addr().unwrap().to_string()).to_string();
        let server = async {
            let mut previous = String::new();
            for round in 0..3 {
                let mut ws = accept_async(listener.accept().await.unwrap().0)
                    .await
                    .unwrap();
                let hello = ws.next().await.unwrap().unwrap().into_text().unwrap();
                assert!(!hello.contains("private-password"));
                let frame: V = serde_json::from_str(&hello).unwrap();
                assert_eq!(
                    STANDARD
                        .decode(frame["key"].as_str().unwrap())
                        .unwrap()
                        .len(),
                    32
                );
                assert_ne!(previous, hello.as_str());
                previous = hello.to_string();
                if round == 0 {
                    assert_eq!(
                        ws.next().await.unwrap().unwrap().into_text().unwrap(),
                        hello
                    );
                }
                let (mut channel, ready) = Channel::accept(&hello, &key).unwrap();
                for _ in 0..2 {
                    ws.send(Message::text(ready.clone())).await.unwrap();
                }
                let auth = channel.open(ws.next().await.unwrap().unwrap()).unwrap();
                assert_eq!(auth["auth"]["password"], "private-password");
                let id = if round == 2 { "different" } else { "test id" };
                ws.send(channel.seal(&status(id)).unwrap()).await.unwrap();
                if round == 2 {
                    break;
                }
                let request = channel.open(ws.next().await.unwrap().unwrap()).unwrap();
                assert_eq!(request["type"], "session");
                ws.send(channel.seal(&request).unwrap()).await.unwrap();
            }
        };
        let client = async {
            let message = json!({"type":"test","data":"x".repeat(130_000)});
            for _ in 0..2 {
                let (mut transport, info) = connect(&addr, "private-password").await.unwrap();
                assert_eq!(info["serverId"], "test id");
                assert!(timeout(Duration::from_millis(5), transport.recv())
                    .await
                    .is_err());
                transport.send(&message).await.unwrap();
                assert_eq!(transport.recv().await.unwrap(), message);
            }
            assert_eq!(
                connect(&addr, "private-password").await.err().unwrap(),
                SECURITY
            );
        };
        tokio::join!(server, client);
    }

    #[tokio::test(flavor = "current_thread")]
    async fn reject_legacy_before_auth() {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = offer(
            &keys().unwrap().public,
            &listener.local_addr().unwrap().to_string(),
        )
        .to_string();
        let server = async {
            let mut ws = accept_async(listener.accept().await.unwrap().0)
                .await
                .unwrap();
            assert!(!ws
                .next()
                .await
                .unwrap()
                .unwrap()
                .into_text()
                .unwrap()
                .contains("private-password"));
            ws.send(Message::text(r#"{"type":"e2ee_ready"}"#))
                .await
                .unwrap();
            assert!(!matches!(
                ws.next().await,
                Some(Ok(Message::Text(_) | Message::Binary(_)))
            ));
        };
        let client = async {
            assert_eq!(
                connect(&addr, "private-password").await.err().unwrap(),
                SECURITY
            );
        };
        tokio::join!(server, client);
    }
}
