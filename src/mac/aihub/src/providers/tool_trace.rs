//! Normalize only bounded public tool fields. Native IDs can be reused after a
//! turn or a reconnect, so assign a durable timeline identity at first sight.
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
    id: String,
    name: String,
    kind: String,
    input: String,
    output: String,
    published: usize,
    exit: Option<i64>,
    limited: bool,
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
        ";base64,",
        "\"mimetype\"",
        "\"_meta\"",
        "access-token",
        "x-api-key",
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
        for key in ["error", "stderr", "stdout", "text", "output"] {
            if !s(&raw[key]).is_empty() {
                let part = preview(&raw[key], limit.saturating_sub(out.len()));
                if !out.is_empty() && part != out {
                    out.push('\n');
                }
                if part != out {
                    out.push_str(&part);
                }
                if out.len() >= limit {
                    break;
                }
            }
        }
        if !out.is_empty() {
            return out;
        }
        if !raw["data"].is_null() || !raw["mimeType"].is_null() || !raw["_meta"].is_null() {
            return String::new();
        }
    }
    preview(raw, limit)
}

fn value(text: &str) -> V {
    if text.is_empty() {
        return V::Null;
    }
    if text.starts_with(['{', '[']) {
        if let Ok(v) = serde_json::from_str(text) {
            return v;
        }
    }
    text.into()
}

impl Call {
    fn snapshot(&self, status: &str) -> V {
        let args = value(&self.input);
        let path = ["file_path", "filePath", "path"]
            .iter()
            .find_map(|k| args[*k].as_str());
        let mut metadata = json!({});
        let mut detail = match self.kind.as_str() {
            "bash" | "shell" | "execute" | "commandexecution" | "run_command"
                if args["command"].is_string() =>
            {
                let mut d = json!({"type":"shell","command":args["command"]});
                if args["cwd"].is_string() {
                    d["cwd"] = args["cwd"].clone();
                }
                if let Some(code) = self.exit {
                    d["exitCode"] = code.into();
                }
                d
            }
            "read" | "read_file" | "readfile" if path.is_some() => {
                let mut d = json!({"type":"read","filePath":path});
                for k in ["limit", "offset"] {
                    if args[k].is_u64() {
                        d[k] = args[k].clone();
                    }
                }
                d
            }
            "search" | "grep" | "glob" | "websearch" | "web_search"
                if args["query"].is_string() || args["pattern"].is_string() =>
            {
                json!({"type":"search","query":args["query"].as_str().or(args["pattern"].as_str())})
            }
            "fetch" | "webfetch" if args["url"].is_string() => {
                json!({"type":"fetch","url":args["url"]})
            }
            "edit" | "write" | "write_file" | "edit_file" if path.is_some() => {
                let write = self.kind.starts_with("write");
                let mut d = json!({"type":if write {"write"}else{"edit"},"filePath":path});
                for (k, src) in [
                    ("oldString", "old_string"),
                    ("newString", "new_string"),
                    ("content", "content"),
                ] {
                    if let Some(s) = args[src].as_str().or_else(|| args[k].as_str()) {
                        d[k] = s.into();
                    }
                }
                d
            }
            _ => json!({"type":"unknown","input":args,"output":value(&self.output)}),
        };
        if detail["type"] != "unknown" {
            // Retain optional arguments that do not fit the specialized Paseo detail.
            if args.as_object().is_some_and(|v| v.len() > 1) {
                metadata["input"] = args;
            }
            if !self.output.is_empty() {
                match s(&detail["type"]) {
                    "shell" => detail["output"] = self.output.clone().into(),
                    "read" | "search" => detail["content"] = self.output.clone().into(),
                    "fetch" => detail["result"] = self.output.clone().into(),
                    _ => metadata["output"] = self.output.clone().into(),
                }
            }
        }
        if self.limited {
            metadata["limited"] = true.into();
        }
        let mut item = json!({"type":"tool_call","callId":self.id,"name":self.name,
            "detail":detail,"status":status,"error":null});
        if status == "failed" {
            item["error"] = if self.output.is_empty() {
                "Tool failed".into()
            } else {
                prefix(&self.output, 512).into()
            };
        }
        if metadata.as_object().is_some_and(|m| !m.is_empty()) {
            item["metadata"] = metadata;
        }
        item
    }
}

impl Trace {
    pub(super) fn acp(&mut self, key: &str, label: &str, event: &V) -> Option<V> {
        let status = match s(&event["status"]) {
            "failed" => "failed",
            "completed" => "completed",
            "cancelled" | "canceled" => "canceled",
            _ => "running",
        };
        let kind = event["kind"]
            .as_str()
            .filter(|v| *v != "other")
            .unwrap_or(label);
        let compact = self.bytes >= 64 * 1024;
        let input = preview(&event["rawInput"], if compact { 512 } else { INPUT });
        let output = result(event, if compact { 512 } else { OUTPUT });
        let exit = event["rawOutput"]["exitCode"]
            .as_i64()
            .or(event["rawOutput"]["exit_code"].as_i64());
        self.update(key, label, kind, input, output, exit, status)
    }

    pub(super) fn codex(
        &mut self,
        key: &str,
        ty: &str,
        summary: &str,
        item: &V,
        done: bool,
    ) -> Option<V> {
        let status = if !done {
            "running"
        } else if item["success"] == false || item["result"]["isError"] == true {
            "failed"
        } else {
            match s(&item["status"]) {
                "failed" | "declined" => "failed",
                "cancelled" | "canceled" | "interrupted" => "canceled",
                _ => "completed",
            }
        };
        let mut name = ty;
        let mut input = String::new();
        let mut output = String::new();
        match ty {
            "commandExecution" => {
                if !summary.is_empty() {
                    let mut args = json!({"command":prefix(summary,INPUT)});
                    if let Some(cwd) = item["cwd"].as_str() {
                        args["cwd"] = prefix(cwd, 512).into();
                    }
                    input = preview(&args, INPUT);
                }
                output = preview(&item["aggregatedOutput"], OUTPUT);
            }
            "fileChange" => input = preview(&prefix(summary, INPUT).into(), INPUT),
            "webSearch" => {
                if !summary.is_empty() {
                    input = preview(&json!({"query":prefix(summary,INPUT)}), INPUT);
                }
            }
            _ => {
                if !summary.is_empty() && summary != "/" {
                    name = summary;
                }
                input = preview(&item["arguments"], INPUT);
                // Only text parts of MCP/dynamic results may enter history.
                let parts = if item["result"]["content"].is_array() {
                    &item["result"]["content"]
                } else {
                    &item["contentItems"]
                };
                for v in arr(parts) {
                    if matches!(s(&v["type"]), "text" | "inputText" | "outputText") {
                        if !output.is_empty() {
                            output.push('\n');
                        }
                        output.push_str(&preview(&v["text"], OUTPUT.saturating_sub(output.len())));
                        if output.len() >= OUTPUT {
                            break;
                        }
                    }
                }
            }
        }
        if status == "failed" && !item["error"].is_null() {
            output = preview(&item["error"], OUTPUT);
        }
        self.update(
            key,
            name,
            ty,
            input,
            output,
            item["exitCode"].as_i64(),
            status,
        )
    }

    pub(super) fn progress(&mut self, key: &str, message: &str) -> Option<V> {
        if !self.calls.contains_key(key) {
            return None;
        }
        self.update(
            key,
            "",
            "",
            "".into(),
            preview(&prefix(message, 300).into(), 300),
            None,
            "running",
        )
    }

    fn update(
        &mut self,
        key: &str,
        label: &str,
        kind: &str,
        input: String,
        output: String,
        exit: Option<i64>,
        status: &str,
    ) -> Option<V> {
        let key = if key.is_empty() {
            uuid()
        } else {
            key.to_owned()
        };
        let call = self.calls.entry(key).or_default();
        if call.ended {
            return None;
        }
        let first = call.id.is_empty();
        if first {
            call.id = uuid();
            call.name = if label.is_empty() {
                "tool".into()
            } else {
                preview(&prefix(label, 500).into(), 500).replace(['\n', '\r'], " ")
            };
            call.kind = prefix(kind, 64).to_ascii_lowercase();
        }
        let mut changed = first || status != "running";
        call.exit = exit.or(call.exit);
        if !input.is_empty() && input != call.input {
            if self.bytes + input.len() <= TURN_LIMIT {
                self.bytes += input.len();
                call.input = input;
                changed |= call.published == 0;
            } else {
                call.limited = true;
            }
        }
        if !output.is_empty() && output != call.output && call.output.len() < OUTPUT {
            let remaining = (OUTPUT - call.output.len()).min(TURN_LIMIT - self.bytes);
            let start = call.output.len();
            if output.starts_with(&call.output) && !call.output.is_empty() {
                call.output.clear();
            } else if !call.output.is_empty() && remaining > 0 {
                call.output.push('\n');
            }
            let limit = OUTPUT
                .min(start + remaining)
                .saturating_sub(call.output.len());
            if output.len() > limit {
                call.limited = true;
                if limit >= 3 {
                    call.output
                        .push_str(&output[..output.floor_char_boundary(limit - 3)]);
                    call.output.push('…');
                }
            } else {
                call.output.push_str(&output);
            }
            self.bytes += call.output.len().saturating_sub(start);
            // Repeated one-character updates must not produce quadratic
            // history. Publish the first preview, then at geometric intervals.
            changed |= call.output.len() >= (call.published * 2).max(1);
        }
        if !changed {
            return None;
        }
        call.published = call.output.len();
        call.ended = status != "running";
        let item = call.snapshot(status);
        if call.ended {
            call.input = String::new();
            call.output = String::new();
        }
        Some(item)
    }
    pub(super) fn finish(self, status: &str) -> impl Iterator<Item = V> {
        let status = status.to_owned();
        self.calls
            .into_values()
            .filter(|c| !c.ended)
            .map(move |c| c.snapshot(&status))
    }
}

// A version marker keeps legacy transcripts (including arbitrary JSON-looking
// tool names) unambiguous. No schema migration or transcript rewrite on launch.
pub(crate) const PREFIX: &str = "\u{1e}tool1:";

pub(crate) fn decode(row: &V) -> Option<V> {
    if row["role"] != "tool" {
        return None;
    }
    let item: V = serde_json::from_str(s(&row["text"]).strip_prefix(PREFIX)?).ok()?;
    (item["type"] == "tool_call" && item["callId"].is_string()).then_some(item)
}

pub(crate) fn desktop(row: &mut V, item: V) {
    // Keep a readable text fallback for exports and hosts predating tool events.
    let detail = &item["detail"];
    let hint = [
        "command",
        "filePath",
        "path",
        "query",
        "url",
        "description",
        "title",
    ]
    .iter()
    .find_map(|k| detail[*k].as_str())
    .unwrap_or("");
    let name = s(&item["name"]);
    row["text"] = if hint.is_empty() {
        name.to_owned()
    } else {
        format!("{name} · {}", prefix(hint, 500))
    }
    .into();
    row["tool"] = item;
}

pub(crate) fn legacy(row: &V) -> V {
    // Old messages have one cursor for a whole batch. Never invent extra
    // sequence numbers or expose #/arrow control lines as assistant prose.
    let body = s(&row["text"]);
    let mut names = body
        .lines()
        .filter(|v| !v.starts_with(['↳', '✕']) && !v.is_empty());
    let first = names.next().unwrap_or("tool");
    let n = names.count() + 1;
    let failed = body.lines().any(|v| v.starts_with('✕'));
    let name = if n > 1 {
        format!("{n} actions")
    } else {
        preview(&prefix(first, 500).into(), 500)
    };
    let output = preview(&row["text"], TURN_LIMIT);
    json!({"type":"tool_call","callId":format!("legacy-{}",row["seq"]),"name":name,
        "detail":{"type":"unknown","input":null,"output":output},"metadata":{"aiHubTranscript":true},
        "status":if failed{"failed"}else{"completed"},"error":if failed{Some("Tool failed")}else{None}})
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn snapshots_are_private_typed_and_stable() {
        let mut trace = Trace::default();
        let start = json!({"rawInput":{"command":"printf ok","apiKey":"private-key"}});
        let a = trace.acp("a", "bash", &start).unwrap();
        assert_eq!(a["detail"]["input"], "[redacted]");
        assert!(!a.to_string().contains("private-key"));
        assert!(trace.acp("a", "bash", &start).is_none());
        let block = json!({"content":[{"type":"content","content":{"type":"image","data":"binary"}}],
            "rawOutput":"binary","status":"completed"});
        let done = trace.acp("a", "", &block).unwrap();
        assert_eq!(a["callId"], done["callId"]);
        assert!(!done.to_string().contains("binary"));
        assert!(trace.acp("a", "", &block).is_none());
        let part = json!({"content":[{"type":"content","content":{"type":"text","text":"a\nb"}}],
                          "rawOutput":"duplicate","_meta":{"token":"private"},"rawInput":{"file_path":"demo.txt"}});
        let read = trace.acp("b", "read", &part).unwrap();
        assert_eq!(
            read["detail"],
            json!({"type":"read","filePath":"demo.txt","content":"a\nb"})
        );
        assert_eq!(
            trace.finish("canceled").next().unwrap()["status"],
            "canceled"
        );
        let next = Trace::default().acp("a", "bash", &start).unwrap();
        assert_ne!(a["callId"], next["callId"]);
    }

    #[test]
    fn bounded_unicode_and_incremental_output_leave_room_for_later_calls() {
        let mut t = Trace::default();
        let event = json!({"rawInput":{"file_path":"demo.txt"},"rawOutput":"界".repeat(15000),"status":"completed"});
        for i in 1..=500 {
            let call = t.acp(&i.to_string(), "read", &event).unwrap();
            assert_eq!(call["status"], "completed");
            let text = s(&call["detail"]["content"]);
            assert!(text.len() <= OUTPUT);
            if i <= 93 {
                assert!(text.ends_with('…') && text.starts_with('界'));
            }
        }
        assert!(t.bytes <= TURN_LIMIT);
        let mut stream = Trace::default();
        let mut snapshots = 0;
        for i in 1..=2048 {
            if stream
                .acp("k", "test", &json!({"rawOutput":"a".repeat(i)}))
                .is_some()
            {
                snapshots += 1;
            }
        }
        assert!(snapshots <= 13);
        let end = stream.acp("k", "", &json!({"status":"completed"})).unwrap();
        assert_eq!(s(&end["detail"]["output"]).len(), 2048);
    }

    #[test]
    fn codex_shell_and_mcp_keep_text_only() {
        let mut t = Trace::default();
        let command = t
            .codex(
                "a",
                "commandExecution",
                "pwd",
                &json!({"cwd":"/tmp"}),
                false,
            )
            .unwrap();
        let result = t
            .codex(
                "a",
                "commandExecution",
                "",
                &json!({"status":"failed","exitCode":2,"aggregatedOutput":"oops"}),
                true,
            )
            .unwrap();
        assert_eq!(command["callId"], result["callId"]);
        assert_eq!(
            result["detail"],
            json!({"type":"shell","cwd":"/tmp","output":"oops","command":"pwd","exitCode":2})
        );
        assert_eq!(result["error"], "oops");
        let mcp=t.codex("b","mcpToolCall","demo/list",&json!({"arguments":{"limit":8},"result":{"content":[{"type":"text","text":"items"},{"type":"image","data":"private"}]}}),true).unwrap();
        assert_eq!(
            mcp["detail"],
            json!({"type":"unknown","input":{"limit":8},"output":"items"})
        );
    }
}
