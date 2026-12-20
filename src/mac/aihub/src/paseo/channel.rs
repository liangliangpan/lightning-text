//! Paseo's protected v1 envelope on Relay v2. No fallback to unauthenticated
//! records. A framing error discards the whole Noise transport and its counters.
use super::{json, V};
use base64::{engine::general_purpose::STANDARD as B64, Engine};
use snow::{Builder, Keypair, TransportState};
use tokio_tungstenite::tungstenite::Message;
const SUITE: &str = "Noise_NK_25519_ChaChaPoly_SHA256";
const PROLOGUE: &[u8] = b"paseo-relay-e2ee/1";
const CHUNK: usize = 65535 - 16 - 6;
pub const MAX: usize = 8 << 20;

pub fn keys() -> Option<Keypair> {
    Builder::new(SUITE.parse().ok()?).generate_keypair().ok()
}
pub struct Channel {
    state: TransportState,
    binary: bool,
}
/// Client half of the same protected handshake. The relay may replay our
/// initial packet while establishing the second socket, but can never select
/// legacy encryption or change the pinned daemon key.
pub struct Initiator(snow::HandshakeState);
impl Initiator {
    pub fn start(key: &[u8]) -> Option<(Self, String)> {
        let mut state = Builder::new(SUITE.parse().ok()?)
            .remote_public_key(key)
            .ok()?
            .prologue(PROLOGUE)
            .ok()?
            .build_initiator()
            .ok()?;
        let mut buf = [0; 128];
        let n = state.write_message(&[1, 1], &mut buf).ok()?;
        // The official decoder also requires a fresh legacy key on the
        // envelope. It is independent of Noise and its secret is discarded.
        let hello = json!({"type":"e2ee_hello","key":B64.encode(keys()?.public),
            "capabilities":{"binaryCiphertext":true},
            "protected":{"v":1,"message":B64.encode(&buf[..n])}});
        Some((Self(state), hello.to_string()))
    }
    pub fn finish(mut self, ready: &str) -> Option<Channel> {
        if ready.len() > 4096 {
            return None;
        }
        let frame: V = serde_json::from_str(ready).ok()?;
        let proto = &frame["protected"];
        if frame["type"] != "e2ee_ready" || proto["v"] != 1 {
            return None;
        }
        let packet = B64.decode(proto["message"].as_str()?).ok()?;
        let mut params = [0; 2];
        if packet.len() != 32 + params.len() + 16
            || self.0.read_message(&packet, &mut params).ok()? != 2
            || params[0] != 1
            || params[1] > 1
        {
            return None;
        }
        Some(Channel {
            state: self.0.into_transport_mode().ok()?,
            binary: params[1] == 1,
        })
    }
}
impl Channel {
    pub fn accept(hello: &str, key: &Keypair) -> Option<(Self, String)> {
        if hello.len() > 4096 {
            return None;
        }
        let frame: V = serde_json::from_str(hello).ok()?;
        let proto = &frame["protected"];
        if frame["type"] != "e2ee_hello" || proto["v"] != 1 {
            return None;
        }
        let packet = B64.decode(proto["message"].as_str()?).ok()?;
        let mut responder = Builder::new(SUITE.parse().ok()?)
            .local_private_key(&key.private)
            .ok()?
            .prologue(PROLOGUE)
            .ok()?
            .build_responder()
            .ok()?;
        let mut params = [0u8; 2];
        if responder.read_message(&packet, &mut params).ok()? != 2
            || params[0] != 1
            || params[1] > 1
        {
            return None;
        }
        let mut reply = [0u8; 128];
        let n = responder.write_message(&params, &mut reply).ok()?;
        let ready =
            json!({"type":"e2ee_ready","protected":{"v":1,"message":B64.encode(&reply[..n])}});
        Some((
            Self {
                state: responder.into_transport_mode().ok()?,
                binary: params[1] == 1,
            },
            ready.to_string(),
        ))
    }
    pub fn seal(&mut self, value: &V) -> Option<Message> {
        self.record(0, &serde_json::to_vec(value).ok()?)
    }
    pub fn binary_frame(&mut self, data: &[u8]) -> Option<Message> {
        self.record(1, data)
    }
    fn record(&mut self, kind: u8, data: &[u8]) -> Option<Message> {
        if data.len() > MAX {
            return None;
        }
        let mut out = Vec::with_capacity(data.len() + 24 * data.len().div_ceil(CHUNK));
        let mut plain = Vec::with_capacity(data.len().min(CHUNK) + 6);
        for (i, chunk) in data.chunks(CHUNK).enumerate() {
            plain.clear();
            plain.push(kind);
            plain.push(flags(i, data.len()));
            plain.extend_from_slice(&(data.len() as u32).to_be_bytes());
            plain.extend_from_slice(chunk);
            let len = plain.len() + 16;
            out.extend_from_slice(&(len as u16).to_be_bytes());
            let start = out.len();
            out.resize(start + len, 0);
            self.state.write_message(&plain, &mut out[start..]).ok()?;
        }
        Some(if self.binary {
            Message::binary(out)
        } else {
            Message::text(B64.encode(out))
        })
    }
    pub fn open(&mut self, message: Message) -> Option<V> {
        let (kind, data) = self.open_record(message)?;
        if kind != 0 {
            return None;
        }
        serde_json::from_slice(&data).ok()
    }
    pub fn open_record(&mut self, message: Message) -> Option<(u8, Vec<u8>)> {
        let mut kind = 0;
        let data = match message {
            Message::Binary(bytes) if self.binary => bytes,
            Message::Text(text) if !self.binary => B64.decode(text.as_bytes()).ok()?.into(),
            _ => return None,
        };
        let mut rest = &data[..];
        let mut out = Vec::new();
        let mut plain = vec![0u8; data.len().min(65535)];
        let mut total = 0;
        while !rest.is_empty() {
            let n = u16::from_be_bytes(rest.get(..2)?.try_into().ok()?) as usize;
            if n < 22 {
                return None;
            }
            let len = self
                .state
                .read_message(rest.get(2..n + 2)?, &mut plain)
                .ok()?;
            rest = &rest[2 + n..];
            let advertised = u32::from_be_bytes(plain.get(2..6)?.try_into().ok()?) as usize;
            if out.is_empty() {
                kind = plain[0];
                total = advertised;
                if total == 0 || total > MAX || data.len() != total + 24 * total.div_ceil(CHUNK) {
                    return None;
                }
                out.reserve(total);
            }
            if kind > 1
                || plain[0] != kind
                || advertised != total
                || plain[1] != flags(out.len() / CHUNK, total)
                || len != 6 + CHUNK.min(total.checked_sub(out.len())?)
            {
                return None;
            }
            out.extend_from_slice(&plain[6..len]);
        }
        if total == 0 || total != out.len() {
            return None;
        }
        Some((kind, out))
    }
}
fn flags(i: usize, n: usize) -> u8 {
    u8::from(i == 0) | (u8::from((i + 1) * CHUNK >= n) << 1)
}

#[cfg(test)]
mod tests {
    use super::*;
    fn pair(binary: bool) -> (Channel, Channel) {
        let server = keys().unwrap();
        let mut peer = Builder::new(SUITE.parse().unwrap())
            .remote_public_key(&server.public)
            .unwrap()
            .prologue(PROLOGUE)
            .unwrap()
            .build_initiator()
            .unwrap();
        let mut buf = [0; 128];
        let n = peer.write_message(&[1, binary as u8], &mut buf).unwrap();
        let msg = json!({"type":"e2ee_hello","protected":{"v":1,"message":B64.encode(&buf[..n])}});
        let (channel, response) = Channel::accept(&msg.to_string(), &server).unwrap();
        let response: V = serde_json::from_str(&response).unwrap();
        let packet = B64
            .decode(response["protected"]["message"].as_str().unwrap())
            .unwrap();
        assert_eq!(peer.read_message(&packet, &mut buf).unwrap(), 2);
        (
            Channel {
                state: peer.into_transport_mode().unwrap(),
                binary,
            },
            channel,
        )
    }
    #[test]
    fn encrypted_frames() {
        for bin in [true, false] {
            let (mut a, mut b) = pair(bin);
            for n in [1, CHUNK - 2, CHUNK - 1, CHUNK * 3] {
                let m = json!("x".repeat(n));
                let msg = a.seal(&m).unwrap();
                assert_eq!(b.open(msg), Some(m));
            }
            let msg = b.seal(&json!("test")).unwrap();
            assert!(a.open(msg.clone()).is_some());
            assert!(a.open(msg).is_none());
        }
    }
    #[test]
    fn reject_tampering_and_downgrade() {
        assert!(Channel::accept(r#"{"type":"e2ee_hello"}"#, &keys().unwrap()).is_none());
        let (mut a, mut b) = pair(true);
        let mut data = a.seal(&json!("hi")).unwrap().into_data().to_vec();
        data[2] ^= 1;
        assert!(b.open(Message::binary(data)).is_none());
    }
}
