//! Paseo delivers timeline fragments whereas AI Hub updates a stable row.
//! Retain the current prefix only, and page older text from the server.
use super::*;

#[derive(Default)]
pub(super) struct Timeline {
    streams: HashMap<String, Stream>,
    subscriptions: Vec<String>,
}

impl Timeline {
    pub(super) fn remove(&mut self, id: &str) {
        self.streams.remove(id);
        self.subscriptions.retain(|v| v != id);
    }
}

#[derive(Default)]
struct Stream {
    epoch: String,
    through: Option<u64>,
    last: u64,
    prefix: Option<(String, V)>,
    calls: HashMap<String, u64>,
    compacting: bool,
}

fn row(item: &V, seq: u64, sent: &V) -> V {
    let (role, body) = match text(&item["type"]) {
        "user_message" => ("user", item["text"].clone()),
        "assistant_message" if item["aiHubRole"] == "tool" => ("tool", item["text"].clone()),
        "assistant_message" => ("assistant", item["text"].clone()),
        "reasoning" => ("summary", item["text"].clone()),
        "error" => ("error", item["message"].clone()),
        "notification" => ("summary", item["message"].clone()),
        "tool_call" => {
            let mut row = json!({"seq":seq,"role":"tool","sentAt":timestamp(sent)});
            if item["metadata"]["aiHubTranscript"] == true && item["detail"]["output"].is_string() {
                row["text"] = item["detail"]["output"].clone();
            } else {
                crate::providers::tool_trace::desktop(&mut row, item.clone());
            }
            return row;
        }
        "todo" => {
            let lines: Vec<_> = values(&item["items"])
                .iter()
                .map(|task| {
                    let bullet = if task["completed"] == true {
                        "✓"
                    } else if task["status"] == "in_progress" {
                        "›"
                    } else {
                        "·"
                    };
                    format!("{bullet} {}", text(&task["text"]))
                })
                .collect();
            ("plan", lines.join("\n").into())
        }
        "provider_switch" => (
            "summary",
            format!(
                "{} → {}",
                text(&item["fromProvider"]),
                text(&item["toProvider"])
            )
            .into(),
        ),
        _ => ("summary", text(&item["type"]).into()),
    };
    json!({"seq":seq,"role":role,"text":text(&body),"sentAt":timestamp(sent)})
}

fn merge_key(item: &V) -> Option<String> {
    match text(&item["type"]) {
        "reasoning" => Some("reasoning".into()),
        "assistant_message" => Some(format!("message/{}", text(&item["messageId"]))),
        _ => None,
    }
}

impl Stream {
    fn accept(&mut self, p: &V) -> Option<V> {
        if let Some(epoch) = p["epoch"].as_str() {
            if self.epoch != epoch {
                *self = Self {
                    epoch: epoch.into(),
                    ..Default::default()
                };
            }
        }
        let item = &p["event"]["item"];
        if item["type"] == "compaction" {
            if let Some(seq) = p["seq"].as_u64() {
                if self.through.is_some_and(|n| seq <= n) {
                    return None;
                }
                self.through = Some(seq);
            }
            self.compacting = item["status"] == "loading";
            return Some(json!({"type":"compaction","active":self.compacting}));
        }
        let seq = p["seq"]
            .as_u64()
            .unwrap_or_else(|| self.through.unwrap_or(0).saturating_add(1));
        if self.through.is_some_and(|n| seq <= n) {
            return None;
        }
        self.through = Some(seq);
        let mut m = row(item, seq, &p["timestamp"]);
        if let Some(id) = m["tool"]["callId"].as_str() {
            let first = *self.calls.entry(id.to_owned()).or_insert(seq);
            m["seq"] = first.into();
        }
        let key = merge_key(item);
        if let Some((prior, mut prev)) = self.prefix.take() {
            if key.as_ref() == Some(&prior) {
                if let V::String(mut s) = prev["text"].take() {
                    if s.len() + text(&m["text"]).len() <= 512 * 1024 {
                        s.push_str(text(&m["text"]));
                        m["text"] = s.into();
                        m["seq"] = prev["seq"].take();
                    }
                }
            }
        }
        self.last = self.last.max(m["seq"].as_u64().unwrap_or(seq));
        if text(&m["text"]).len() <= 512 * 1024 {
            self.prefix = key.map(|k| (k, m.clone()));
        }
        Some(m)
    }
}

pub(super) fn blocking(req: &V) -> bool {
    req["name"] != "request_user_input_async"
}
pub(super) fn is_question(req: &V) -> bool {
    req["kind"] == "question" && !values(&req["input"]["questions"]).is_empty()
}

fn permission(req: &V) -> V {
    let source = text(&req["provider"]);
    let title = req["title"].as_str().unwrap_or(text(&req["name"]));
    let mut body = title.to_owned();
    if let Ok(s) = required(&req["description"]) {
        if s != title {
            body.push('\n');
            body.push_str(s);
        }
    }
    let mut card = json!({"id":req["id"],"source":source,"text":body,"blocking":blocking(req)});
    let questions = values(&req["input"]["questions"]);
    if is_question(req) {
        let fields:Vec<_>=questions.iter().map(|q|{
            let choices:Vec<_>=values(&q["options"]).iter().filter_map(|a|{
                let label=a["label"].as_str().or(a.as_str())?;
                Some(json!({"label":label,"value":label,"detail":text(&a["description"])}))
            }).collect();
            json!({"title":text(&q["header"]),"text":text(&q["question"]),"required":true,"secret":q["isSecret"]==true,
                "type":if q["multiSelect"]==true && !choices.is_empty(){"array"}else{"codex"},"options":choices})
        }).collect();
        card["kind"] = "question".into();
        card["fields"] = V::Array(fields);
    } else {
        card["kind"] = "tool".into();
        if let Some(input) = req["input"].as_object().filter(|v| !v.is_empty()) {
            card["text"] = format!("{}\n{}", body, json!(input)).into();
        }
        card["options"] = if !values(&req["actions"]).is_empty() {
            req["actions"].clone()
        } else {
            json!([{"id":"deny","label":"Deny","behavior":"deny"},{"id":"allow","label":"Allow","behavior":"allow"}])
        };
    }
    card
}

fn response(action: &str, req: &V, o: &V) -> Res<V> {
    let card = permission(req);
    if action == "approve" && card["kind"] == "tool" {
        let option = values(&card["options"])
            .iter()
            .find(|v| v["id"] == o["optionId"])
            .ok_or(INVALID)?;
        if !matches!(text(&option["behavior"]), "allow" | "deny") {
            return Err(INVALID.into());
        }
        let mut reply = json!({"behavior":option["behavior"]});
        if !values(&req["actions"]).is_empty() {
            reply["selectedActionId"] = option["id"].clone();
        }
        return Ok(reply);
    }
    if action != "answer" || card["kind"] != "question" {
        return Err(INVALID.into());
    }
    if o["decision"] != "accept" {
        return Ok(json!({"behavior":"deny"}));
    }
    let mut answers = json!({});
    for (i, q) in values(&req["input"]["questions"]).iter().enumerate() {
        // The official Codex adapter indexes answers by header, not id.
        // A different key silently selects the first option. AI Hub's
        // AskUserQuestion bridge instead preserves the native question id.
        let by_header = req["name"] == "request_user_input"
            || (!q["id"].is_string() && q["header"].is_string());
        let key = if by_header {
            required(&q["header"])?
        } else {
            required(&q["id"]).or_else(|_| required(&q["question"]))?
        };
        let selected: Vec<_> = values(&o["values"][i])
            .iter()
            .filter_map(V::as_str)
            .filter(|s| !s.trim().is_empty())
            .collect();
        if selected.is_empty() || answers.get(key).is_some() {
            return Err(INVALID.into());
        }
        answers[key] = if by_header || req["name"] == "request_user_input_async" {
            selected
                .join(if q["multiSelect"] == true { ", " } else { "\n" })
                .into()
        } else if selected.len() == 1 && q["multiSelect"] != true {
            selected[0].into()
        } else {
            json!(selected)
        };
    }
    Ok(json!({"behavior":"allow","updatedInput":{"answers":answers}}))
}

impl Adapter {
    pub(super) async fn respond(&self, action: &str, id: &str, o: &V) -> Res<V> {
        let request_id = required(&o["requestId"])?;
        let reply = {
            let c = self.cache.borrow();
            let req = c
                .permissions
                .get(id)
                .and_then(|rows| rows.iter().find(|r| r["id"] == request_id))
                .ok_or("AI_PERMISSION_EXPIRED")?;
            response(action, req, o)?
        };
        // requestId here belongs to the question. A regular RPC would replace
        // it with an unrelated nonce and the server would silently ignore it.
        self.client.notify(json!({"type":"agent_permission_response","agentId":id,"requestId":request_id,"response":reply})).await?;
        Ok(json!({}))
    }

    pub(super) async fn subscribe(&self, id: &str) -> Res<()> {
        if self.features["selectiveAgentTimeline"] != true {
            return Ok(());
        }
        let mut ids = self.cache.borrow().timeline.subscriptions.clone();
        if ids.iter().any(|s| s == id) {
            return Ok(());
        }
        if ids.len() >= 16 {
            ids.remove(0);
        }
        ids.push(id.into());
        self.client
            .rpc(json!({"type":"agent.timeline.set_subscription.request","agentIds":ids}))
            .await?;
        self.cache.borrow_mut().timeline.subscriptions = ids;
        Ok(())
    }

    pub(super) async fn history(&self, id: &str, o: &V) -> Res<V> {
        self.subscribe(id).await?;
        let mut req = json!({"type":"fetch_agent_timeline_request","agentId":id,"projection":"projected",
            "limit":o["limit"].as_u64().unwrap_or(60).clamp(1,100),"direction":"tail"});
        let before = o["before"].as_u64();
        if let Some(seq) = before {
            let c = self.cache.borrow();
            let stream = c.timeline.streams.get(id).ok_or(PROTOCOL)?;
            req["direction"] = "before".into();
            req["cursor"] = json!({"epoch":stream.epoch,"seq":seq});
        }
        let r = self.client.rpc(req).await?;
        if before.is_some() && (r["reset"] == true || r["staleCursor"] == true) {
            return Err(PROTOCOL.into());
        }
        let mut c = self.cache.borrow_mut();
        if r["agent"]["id"] == id {
            c.snapshot(&r["agent"]);
        }
        let entries = r["entries"].as_array().ok_or(PROTOCOL)?;
        let messages: Vec<_> = entries
            .iter()
            .filter(|e| e["item"]["type"] != "compaction")
            .map(|e| {
                row(
                    &e["item"],
                    e["seqStart"].as_u64().unwrap_or(0),
                    &e["timestamp"],
                )
            })
            .collect();
        let live = c.sessions.get(id).is_some_and(|s| s["status"] == "running");
        let mut active = V::Null;
        let mut compacting = false;
        if before.is_none() {
            let stream = c.timeline.streams.entry(id.into()).or_default();
            let tail = entries
                .iter()
                .rev()
                .find(|e| matches!(text(&e["item"]["type"]), "compaction" | "user_message"));
            compacting = live
                && match tail {
                    Some(e) if e["item"]["type"] == "compaction" => {
                        e["item"]["status"] == "loading"
                    }
                    _ => {
                        stream.compacting
                            && (stream.epoch.is_empty() || stream.epoch == text(&r["epoch"]))
                    }
                };
            stream.compacting = compacting;
            stream.epoch = text(&r["epoch"]).into();
            stream.prefix = None;
            stream.through = entries.iter().filter_map(|e| e["seqEnd"].as_u64()).max();
            stream.calls.clear();
            if live {
                for row in &messages {
                    if let Some(key) = row["tool"]["callId"].as_str() {
                        stream
                            .calls
                            .insert(key.into(), row["seq"].as_u64().unwrap_or_default());
                    }
                }
            }
            stream.last = messages.last().and_then(|m| m["seq"].as_u64()).unwrap_or(0);
            if let (Some(entry), Some(last)) = (
                entries
                    .iter()
                    .rev()
                    .find(|e| e["item"]["type"] != "compaction"),
                messages.last(),
            ) {
                if live && text(&last["text"]).len() <= 512 * 1024 {
                    active = last["seq"].clone();
                    stream.prefix = merge_key(&entry["item"]).map(|k| (k, last.clone()));
                }
                if let Some(row) = c.sessions.get_mut(id) {
                    if row["unread"].as_u64().unwrap_or(0) > 0 {
                        row["unread"] = last["seq"].clone();
                    }
                }
            }
        }
        let mut session = c.sessions.get(id).ok_or("AI_NOT_FOUND")?.clone();
        session["draft"] = c.drafts.get(id).map_or("", String::as_str).into();
        let provider = c.providers.iter().find(|v| v["id"] == session["provider"]);
        let card = c
            .permissions
            .get(id)
            .and_then(|rows| rows.first())
            .map(permission);
        Ok(
            json!({"messages":messages,"session":session,"permission":card,"provider":provider,
            "more":r["hasOlder"]==true && !messages.is_empty(),"activeSeq":active,"compacting":compacting}),
        )
    }

    pub(super) fn stream(&self, kind: &str, id: &str, p: &V) {
        let mut c = self.cache.borrow_mut();
        if !c.sessions.contains_key(id) {
            return;
        }
        let event = if kind == "agent_stream" {
            &p["event"]
        } else {
            p
        };
        let name = if kind == "agent_stream" {
            text(&event["type"])
        } else {
            kind
        };
        if matches!(
            name,
            "usage_updated" | "turn_completed" | "turn_canceled" | "turn_failed"
        ) {
            let used = &event["usage"]["contextWindowUsedTokens"];
            let size = &event["usage"]["contextWindowMaxTokens"];
            if used.is_u64() && size.as_u64().is_some_and(|n| n > 0) {
                if let Some(row) = c.sessions.get_mut(id) {
                    row["used"] = used.clone();
                    row["size"] = size.clone();
                }
                self.client
                    .emit(json!({"type":"usage","id":id,"used":used,"size":size}));
            }
        }
        match name {
            "timeline" => {
                let stream = c.timeline.streams.entry(id.into()).or_default();
                let Some(mut m) = stream.accept(p) else {
                    return;
                };
                if m["type"] == "compaction" {
                    m["id"] = id.into();
                    self.client.emit(m);
                    return;
                }
                self.client
                    .emit(json!({"type":"message","id":id,"message":m}));
                return;
            }
            "turn_started" => {
                if let Some(stream) = c.timeline.streams.get_mut(id) {
                    stream.prefix = None;
                    stream.calls.clear();
                    stream.compacting = false;
                }
                if let Some(row) = c.sessions.get_mut(id) {
                    row["status"] = "running".into();
                    row["unread"] = 0.into();
                }
            }
            "turn_completed" | "turn_canceled" | "turn_failed" => {
                let status = if event["nextTurnPending"] == true {
                    "running"
                } else if name == "turn_failed" {
                    "error"
                } else if name == "turn_canceled" {
                    "interrupted"
                } else {
                    "idle"
                };
                let unread = c.timeline.streams.get_mut(id).map_or(0, |s| {
                    s.prefix = None;
                    s.calls.clear();
                    s.compacting = false;
                    s.last
                });
                if let Some(row) = c.sessions.get_mut(id) {
                    row["status"] = status.into();
                    row["unread"] = unread.into();
                }
                let pending = c
                    .permissions
                    .get(id)
                    .and_then(|items| items.first())
                    .map(permission);
                self.client.emit(json!({"type":"done","id":id,"status":status,"unread":unread,"permission":pending}));
            }
            "permission_requested" | "agent_permission_request" => {
                let req = &event["request"];
                if !req["id"].is_string() {
                    return;
                }
                let pending = c.permissions.entry(id.into()).or_default();
                if !pending.iter().any(|r| r["id"] == req["id"]) {
                    pending.push(req.clone());
                }
                c.mark_question(id);
                if blocking(req) {
                    if let Some(s) = c.sessions.get_mut(id) {
                        s["status"] = "waiting".into();
                    }
                }
                self.client
                    .emit(json!({"type":"permission","id":id,"permission":permission(req)}));
            }
            "permission_resolved" | "agent_permission_resolved" => {
                self.client
                    .emit(json!({"type":"resolved","id":id,"requestId":event["requestId"]}));
                if let Some(rows) = c.permissions.get_mut(id) {
                    rows.retain(|r| r["id"] != event["requestId"]);
                    if let Some(next) = rows.first() {
                        self.client.emit(
                            json!({"type":"permission","id":id,"permission":permission(next)}),
                        );
                    } else if let Some(s) = c.sessions.get_mut(id) {
                        if s["status"] == "waiting" {
                            s["status"] = "running".into();
                        }
                    }
                }
                c.mark_question(id);
            }
            _ => return,
        }
        drop(c);
        self.changed()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn codex_uses_question_headers_and_rejects_ambiguous_answers() {
        let mut request = json!({"provider":"codex","kind":"question","name":"request_user_input",
            "input":{"questions":[{"id":"a","header":"Pick","question":"Choose","options":[{"label":"A"},{"label":"B"}]},
                {"id":"b","header":"Many","question":"Multiple","multiSelect":true}] }});
        let choice = json!({"decision":"accept","values":[["B",""],["A","C"]]});
        let answer = response("answer", &request, &choice).unwrap();
        assert_eq!(
            answer["updatedInput"]["answers"],
            json!({"Pick":"B","Many":"A, C"})
        );
        request["input"]["questions"][1]["header"] = "Pick".into();
        assert!(response("answer", &request, &choice).is_err());
        request["name"] = "request_user_input_async".into();
        assert_eq!(permission(&request)["blocking"], false);
    }
    #[test]
    fn hub_tool_fragments_append_but_native_tool_updates_replace() {
        let mut stream = Stream::default();
        let mut send = |seq, item: V| {
            stream
                .accept(&json!({"seq":seq, "event":{"item":item}}))
                .unwrap()
        };
        let mut item = json!({"type":"assistant_message","aiHubRole":"tool","messageId":"8","text":"#1 read\n"});
        let first = send(1, item.clone());
        item["text"] = "↳ #1 Output \"text\"\n".into();
        let next = send(2, item);
        assert_eq!(next["role"], "tool");
        assert_eq!(next["seq"], first["seq"]);
        assert_eq!(next["text"], "#1 read\n↳ #1 Output \"text\"\n");
        let mut native = json!({"type":"tool_call","name":"bash","callId":"x"});
        let first = send(3, native.clone());
        native["detail"] = json!({"command":"printf example"});
        let next = send(4, native);
        assert_eq!(next["seq"], first["seq"]);
        assert_eq!(next["text"], "bash · printf example");
    }
    #[test]
    fn concurrent_remote_completions_replace_their_original_rows() {
        let mut stream = Stream::default();
        for (seq, key, expected) in [(1, "a", 1), (2, "b", 2), (3, "a", 1), (4, "b", 2)] {
            let item = json!({"type":"tool_call","name":"custom","callId":key,
                "status":if seq>2 {"completed"}else{"running"},
                "detail":{"type":"unknown","input":{"file":"notes"},"output":seq}});
            let frame = json!({"seq":seq,"epoch":"a","event":{"item":item}});
            let m = stream.accept(&frame).unwrap();
            assert_eq!(m["seq"], expected);
            assert_eq!(m["tool"], item);
            assert!(stream.accept(&frame).is_none());
        }
        assert_eq!(stream.last, 2);
        assert_eq!(stream.through, Some(4));
    }
    #[test]
    fn compaction_uses_timeline_order_and_never_becomes_text() {
        let mut stream = Stream::default();
        let loading = json!({"seq":5,"event":{"type":"timeline","item":{"type":"compaction","status":"loading"}}});
        assert_eq!(
            stream.accept(&loading).unwrap(),
            json!({"type":"compaction","active":true})
        );
        assert!(stream.compacting);
        assert_eq!(
            stream
                .accept(
                    &json!({"seq":6,"event":{"item":{"type":"compaction","status":"completed"}}})
                )
                .unwrap()["active"],
            false
        );
        assert!(stream.accept(&loading).is_none());
        assert!(!stream.compacting);
        assert_eq!(stream.last, 0);
    }
    #[test]
    fn appends_in_order_and_deduplicates() {
        let fragment = |n: u64, epoch: &str, msg: &str, s: &str| json!({"seq":n,"epoch":epoch,"event":{"type":"timeline","item":{"type":"assistant_message","messageId":msg,"text":s}}});
        let mut stream = Stream::default();
        assert_eq!(
            stream.accept(&fragment(1, "a", "m", "一")).unwrap()["seq"],
            1
        );
        assert!(stream.accept(&fragment(1, "a", "m", "一")).is_none());
        let merged = stream.accept(&fragment(2, "a", "m", "二")).unwrap();
        assert_eq!(merged["text"], "一二");
        assert_eq!(merged["seq"], 1);
        assert_eq!(
            stream.accept(&fragment(3, "a", "n", "三")).unwrap()["seq"],
            3
        );
        assert_eq!(
            stream.accept(&fragment(1, "b", "n", "重置")).unwrap()["text"],
            "重置"
        );
    }
    #[test]
    fn only_presented_actions_and_current_question_ids() {
        let request = json!({"kind":"tool","actions":[{"id":"once","label":"Allow once","behavior":"allow"}]});
        assert!(response("approve", &request, &json!({"optionId":"always"})).is_err());
        assert_eq!(
            response("approve", &request, &json!({"optionId":"once"})).unwrap()["selectedActionId"],
            "once"
        );
        let q = json!({"kind":"question","input":{"questions":[{"id":"abc","question":"one?"},{"question":"many?","multiSelect":true}]}});
        let r = response(
            "answer",
            &q,
            &json!({"decision":"accept","values":[["","answer"],["A","B"]]}),
        )
        .unwrap();
        assert_eq!(
            r["updatedInput"]["answers"],
            json!({"abc":"answer","many?":["A","B"]})
        );
        assert_eq!(
            response("answer", &q, &json!({"decision":"cancel"})).unwrap()["behavior"],
            "deny"
        );
    }
}
