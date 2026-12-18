//! DSH starts a tool with rawInput and normally finishes it in a separate,
//! untitled ACP notification. Keep the existing append-only tool transcript.
//! A turn-local number joins interleaved updates without persisting native IDs.
use super::*;

const TURN_LIMIT: usize = 192 * 1024;
const INPUT: usize = 2048;
const OUTPUT: usize = 8192;

#[derive(Default)]
pub(super) struct Trace {
    calls: HashMap<String, Call>,
    bytes: usize,
}
#[derive(Default)]
struct Call {
    number: usize,
    input: String,
    output: String,
    output_bytes: usize,
    ended: bool,
}

// Never include non-text ACP blocks, transport metadata or whole binary payloads.
// Mask common credential assignments before the preview enters chat history.
fn preview(value: &V, limit: usize) -> String {
    let mut text = String::new();
    match value {
        V::String(raw) => text.push_str(&prefix(raw, limit + 1)),
        V::Null => return text,
        _ => {
            // Stop serialization at the preview boundary, even for huge objects.
            let mut buf = vec![0; limit + 1];
            let mut writer = buf.as_mut_slice();
            let _ = serde_json::to_writer(&mut writer, value);
            let used = limit + 1 - writer.len();
            text = String::from_utf8_lossy(&buf[..used]).into_owned();
        }
    }
    let lower = text.to_ascii_lowercase();
    if [
        "authorization",
        "bearer ",
        "api_key",
        "api-key",
        "apikey",
        "password",
        "passwd",
        "secret",
        "token=",
        "token:",
        "accesskey",
        "\"token\"",
        "_token",
        "cookie:",
        "\"cookie\"",
        "private key",
        "github_pat-",
        "ghp_",
        "data:image/",
        "\"base64\"",
    ]
    .iter()
    .any(|word| lower.contains(word))
        || lower.split("sk-").skip(1).any(|v| {
            v.bytes()
                .take_while(u8::is_ascii_alphanumeric)
                .take(12)
                .count()
                == 12
        })
    {
        return "[redacted]".into();
    }
    if text.len() > limit {
        text.truncate(text.floor_char_boundary(limit));
        text.push('…');
    }
    text
}

fn result(update: &V, limit: usize) -> String {
    let mut out = String::new();
    for block in arr(&update["content"]) {
        let value = if block["type"] == "content" {
            &block["content"]
        } else {
            block
        };
        if value["type"] == "text" && value["text"].is_string() {
            if !out.is_empty() {
                out.push('\n')
            }
            out.push_str(&preview(&value["text"], limit.saturating_sub(out.len())));
            if out.len() >= limit {
                break;
            }
        }
    }
    if !out.is_empty() {
        return out;
    }
    let raw = &update["rawOutput"];
    if !arr(&update["content"]).is_empty() {
        // An image, resource or terminal reference can have a binary rawOutput.
        return out;
    }
    if raw.is_object() {
        for key in ["text", "stdout", "stderr", "output", "error"] {
            if !s(&raw[key]).is_empty() {
                return preview(&raw[key], limit);
            }
        }
        if !raw["data"].is_null() || !raw["mimeType"].is_null() || !raw["_meta"].is_null() {
            return String::new();
        }
    }
    preview(raw, limit)
}

impl Trace {
    pub(super) fn update(&mut self, key: &str, label: &str, event: &V, ended: bool) -> String {
        let next = self.calls.len() + 1;
        let call = self.calls.entry(key.into()).or_default();
        if call.ended {
            return String::new();
        }
        let mut lines = String::new();
        if call.number == 0 {
            call.number = next;
            let name = if label.is_empty() { "tool" } else { label };
            lines.push_str(&format!(
                "#{next} {}\n",
                prefix(name, 500).replace(['\n', '\r'], " ")
            ));
        }
        let n = call.number;
        call.ended = ended;
        let failed = event["status"] == "failed";
        let mut details = String::new();
        if self.bytes < TURN_LIMIT {
            // Keep later calls useful even after several full-file reads.
            let compact = self.bytes >= 64 * 1024;
            let input = preview(&event["rawInput"], if compact { 512 } else { INPUT });
            if !input.is_empty() && input != call.input {
                details.push_str(&format!("↳ #{n} Input {}\n", json!(input)));
                call.input = input;
            }
            if call.output_bytes < OUTPUT {
                let output = result(event, if compact { 512 } else { OUTPUT });
                if !output.is_empty() && output != call.output {
                    let output = if output.len() > OUTPUT - call.output_bytes {
                        let cut = output.floor_char_boundary(OUTPUT - call.output_bytes);
                        format!("{}…", &output[..cut])
                    } else {
                        output
                    };
                    details.push_str(&format!("↳ #{n} Output {}\n", json!(output)));
                    call.output_bytes += output.len();
                    call.output = output;
                }
            }
            if event["status"] == "completed" && call.output_bytes == 0 {
                details.push_str(&format!("↳ #{n} Output \"\"\n"));
            }
            self.bytes += details.len();
            if self.bytes >= TURN_LIMIT {
                lines.push_str(&format!("↳ #{n} …\n"));
            } else {
                lines.push_str(&details);
            }
        }
        if failed {
            lines.push_str(&format!("✕ #{n}\n"));
        }
        if ended {
            call.input = String::new();
            call.output = String::new();
        }
        lines
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn call_updates_are_bounded_and_keep_private_fields_out_of_history() {
        let mut t = Trace::default();
        let started = json!({"rawInput":{"command":"printf ok","apiKey":"private-key"}});
        let line = t.update("a", "bash", &started, false);
        assert!(line.contains("[redacted]") && !line.contains("private-key"));
        assert!(t.update("a", "bash", &started, false).is_empty());
        let block = json!({"content":[{"type":"content","content":{"type":"image","data":"binary"}}],
            "rawOutput":"binary","status":"completed"});
        let done = t.update("a", "", &block, true);
        assert!(!done.contains("binary") && done.contains("Output \"\""));
        assert!(t.update("a", "", &block, true).is_empty());
        let part = json!({"content":[{"type":"content","content":{"type":"text","text":"a\nb"}}],
                          "rawOutput":"duplicate","_meta":{"token":"private"}});
        assert_eq!(
            t.update("b", "read", &part, false),
            "#2 read\n↳ #2 Output \"a\\nb\"\n"
        );
        assert!(t.update("b", "", &part, true).is_empty());
    }

    #[test]
    fn very_long_outputs_leave_room_for_later_calls() {
        let mut t = Trace::default();
        let event = json!({"rawInput":{"file_path":"demo.txt"},"rawOutput":"界".repeat(15000),"status":"completed"});
        let mut bytes = 0;
        for i in 1..=500 {
            let line = t.update(&i.to_string(), "read", &event, true);
            assert!(line.starts_with(&format!("#{i} read\n")));
            if i <= 93 {
                assert!(line.contains("demo.txt") && line.contains("界…"));
            }
            bytes += line.len();
        }
        assert!(bytes < TURN_LIMIT + 10000);
    }
}
