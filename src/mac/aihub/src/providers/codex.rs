//! Codex app-server catalog, independent branch verification and streamed items.
use super::*;
use crate::team::collaboration_tool;

impl Client {
    pub(super) fn models(&mut self, r: &V) {
        let mut models = vec![];
        let mut efforts = json!({});
        let mut default = "";
        for row in arr(&r["data"]) {
            let key = s(&row["model"]);
            if key.is_empty() || row["hidden"] == true {
                continue;
            }
            models.push(key);
            if row["isDefault"] == true {
                default = key
            }
            self.codex.efforts.remove(key);
            if let Some(e) = row["defaultReasoningEffort"].as_str() {
                self.codex.efforts.insert(key.into(), e.into());
            }
            efforts[key] = json!(arr(&row["supportedReasoningEfforts"])
                .iter()
                .filter_map(|e| e["reasoningEffort"].as_str())
                .collect::<Vec<_>>());
        }
        if models.is_empty() {
            return;
        }
        let selected = efforts
            .get(&self.codex.default_model)
            .or_else(|| efforts.get(default))
            .unwrap_or(&efforts[models[0]])
            .clone();
        let mut info = self.info.borrow_mut();
        info["catalogAt"] = crate::workspace::now().into();
        info["models"] = json!(models);
        info["modelEfforts"] = efforts;
        info["efforts"] = selected;
        self.emit(json!({"type":"state","capabilities":self.h.id()}));
    }
    pub(super) fn quota(&self, r: &V) {
        if !r["rateLimits"].is_object() {
            return;
        }
        let mut out = vec![];
        for key in ["primary", "secondary"] {
            let w = &r["rateLimits"][key];
            let Some(used) = w["usedPercent"].as_i64() else {
                continue;
            };
            let label = match w["windowDurationMins"].as_u64().unwrap_or(0) {
                0 => key.to_owned(),
                n if n % 1440 == 0 => format!("{}d", n / 1440),
                n if n % 60 == 0 => format!("{}h", n / 60),
                n => format!("{n}m"),
            };
            let mut item = json!({"label":label,"remaining":100-used.clamp(0,100)});
            if w["resetsAt"].is_i64() {
                item["reset"] = w["resetsAt"].clone()
            }
            out.push(item);
        }
        self.info.borrow_mut()["quotaAt"] = crate::workspace::now().into();
        self.info.borrow_mut()["quotas"] = V::Array(out);
        state()
    }
    pub(super) fn delegate(&self, p: &V, id: &V) {
        if self.launch.grant.is_none()
            || !self.prompting
            || self.cancelled
            || p["threadId"] != self.native
            || (!self.turn.is_empty() && p["turnId"] != self.turn)
            || !p["arguments"].is_object()
        {
            return self.reply(id, json!({"success":false,"contentItems":[]}));
        }
        let parent = self.id.clone();
        let opts = p["arguments"].clone();
        let tracking = self.launch.tracking.clone();
        let rpc = id.clone();
        let token = self.launch.grant.clone();
        post(move |ws| {
            if token
                .as_deref()
                .and_then(|t| ws.providers.parent(t))
                .as_deref()
                != Some(&parent)
            {
                if let Some(rc) = tracking.client() {
                    rc.borrow()
                        .reply(&rpc, json!({"success":false,"contentItems":[]}))
                }
                return;
            }
            ws.delegate(&parent,opts,Box::new(move |response|{
                let Some(rc)=tracking.client() else{return};
                let text=response.get("result").unwrap_or(&response).to_string();
                rc.borrow().reply(&rpc,json!({"success":response.get("error").is_none(),"contentItems":[{"type":"inputText","text":text}]}));
            }));
        });
    }
    fn thread_options(&self) -> V {
        let full = unrestricted(&self.session);
        let mut opts = json!({"cwd":self.launch.cwd,"sandbox":if full{"danger-full-access"}else{"read-only"},
            "approvalPolicy":if full{"never"}else{"on-request"},"approvalsReviewer":"user"});
        // These are thread-scoped app-server overrides. Never write config.toml.
        let cfg = &self.launch.overrides;
        for (key, name) in [
            ("context", "model_context_window"),
            ("compact", "model_auto_compact_token_limit"),
        ] {
            if let Some(n) = cfg[key].as_u64().filter(|n| *n > 0) {
                opts["config"][name] = n.into();
                opts["model"] = self.session["model"].clone();
            }
        }
        if let Some(p) = &self.prompt {
            opts["developerInstructions"] = json!(format!("{}{}", p.instructions, p.guidance));
            if self.native.is_empty() && self.launch.grant.is_some() && !p.guidance.is_empty() {
                opts["dynamicTools"] = json!([collaboration_tool(&self.launch.collab)]);
            }
        }
        opts
    }
    pub(super) fn open_thread(&mut self) {
        self.resume = "thread/resume";
        let mut opts = self.thread_options();
        if !self.native.is_empty() {
            opts["threadId"] = json!(self.native);
            opts["excludeTurns"] = json!(true);
            self.call("thread/resume", opts);
        } else if self.session["sourceNative"].is_string() && self.session["sourceTurn"].is_string()
        {
            opts["threadId"] = self.session["sourceNative"].clone();
            opts["lastTurnId"] = self.session["sourceTurn"].clone();
            opts["excludeTurns"] = json!(true);
            opts["deferGoalContinuation"] = json!(true);
            self.call("thread/fork", opts);
        } else {
            self.call("thread/start", opts)
        }
    }
    pub(super) fn start_with_history(&mut self) {
        if self.cancelled {
            return self.abort("Cannot fork this thread.");
        }
        let Some(prompt) = self.prompt.as_mut() else {
            return self.abort("Cannot fork this thread.");
        };
        let Some(fallback) = prompt.fallback.take() else {
            return self.abort("Cannot fork this thread.");
        };
        match fallback() {
            Ok(text) => prompt.branch = text,
            Err(message) => return self.abort(&message),
        }
        self.codex.fork_id.clear();
        self.call("thread/start", self.thread_options());
    }
    pub(super) fn thread_reply(&mut self, method: &str, r: &V) {
        if method == "thread/turns/list" {
            let last = &r["data"][0];
            if last["id"] != self.session["sourceTurn"] || last["status"] != "completed" {
                return self.start_with_history();
            }
            return self.bind(self.codex.fork_id.clone());
        }
        self.codex.default_model = s(&r["model"]).to_owned();
        self.codex.default_effort = r["reasoningEffort"].as_str().map(str::to_owned);
        let id = s(&r["thread"]["id"]);
        if method == "thread/fork" {
            if id.is_empty() || self.session["sourceNative"] == id {
                return self.start_with_history();
            }
            self.codex.fork_id = id.to_owned();
            self.call(
                "thread/turns/list",
                json!({"threadId":id,"sortDirection":"desc","limit":1,"itemsView":"notLoaded"}),
            );
        } else {
            self.bind(id.to_owned());
        }
    }
    pub(super) fn start_codex(&mut self) {
        let Some(prompt) = self.prompt.take() else {
            return;
        };
        let blocks = self.initial_blocks(prompt);
        let mut p = json!({"threadId":self.native,"input":blocks,"approvalsReviewer":"user"});
        if unrestricted(&self.session) {
            p["sandboxPolicy"] = json!({"type":"dangerFullAccess"});
            p["approvalPolicy"] = json!("never");
        } else {
            p["sandboxPolicy"] = json!({"type":if self.session["mode"]=="workspace-write"{"workspaceWrite"}else{"readOnly"},"networkAccess":false});
            p["approvalPolicy"] = json!("on-request");
        }
        let mut model = s(&self.session["model"]).to_owned();
        if model.is_empty() {
            model = self.codex.default_model.clone()
        }
        let mut effort = s(&self.session["effort"]).to_owned();
        if effort.is_empty() {
            let configured = if model == self.codex.default_model {
                self.codex.default_effort.as_ref()
            } else {
                None
            };
            if let Some(level) = configured.or_else(|| self.codex.efforts.get(&model)) {
                effort = level.clone()
            }
        }
        if !model.is_empty() {
            self.session["model"] = json!(model);
            p["model"] = json!(model);
        }
        if !effort.is_empty() {
            self.session["effort"] = json!(effort);
            p["effort"] = json!(effort);
        }
        self.prompting = true;
        self.call("turn/start", p);
    }
    pub(super) fn codex_update(&mut self, method: &str, p: &V) {
        if method == "account/rateLimits/updated" {
            return self.quota(p);
        }
        if !self.prompting || p["threadId"] != self.native {
            return;
        }
        let turn = &p["turn"];
        let reported = p["turnId"].as_str().unwrap_or(s(&turn["id"]));
        if !reported.is_empty() && !self.turn.is_empty() && reported != self.turn {
            return;
        }
        let key = s(&p["itemId"]);
        let text = s(&p["delta"]);
        match method {
            "serverRequest/resolved" => {
                if let Some(key) = self
                    .permissions
                    .iter()
                    .find(|(_, v)| !v.rpc.is_null() && v.rpc == p["requestId"])
                    .map(|(k, _)| k.clone())
                {
                    self.permissions.remove(&key);
                    self.emit(json!({"type":"resolved","requestId":key}));
                }
            }
            "thread/compacted" => self.end_compactions(),
            "turn/plan/updated" => self.plan(&p["plan"]),
            "item/commandExecution/outputDelta" | "item/fileChange/outputDelta" => {
                self.progress("output", text.len())
            }
            "item/mcpToolCall/progress" => {
                let message = s(&p["message"]);
                if !message.is_empty() {
                    self.delta(&format!("↳ {}\n", prefix(message, 300)), "tool", "")
                }
            }
            "item/reasoning/summaryTextDelta" => self.delta(
                text,
                "summary",
                &format!("{}-{}", key, p["summaryIndex"].as_i64().unwrap_or(0)),
            ),
            "item/agentMessage/delta" | "item/plan/delta" => {
                *self.codex.streamed.entry(key.into()).or_default() += text.len();
                self.delta(
                    text,
                    if self.codex.commentary.contains(key) {
                        "commentary"
                    } else {
                        "assistant"
                    },
                    key,
                );
            }
            "item/started" | "item/completed" => self.item(&p["item"], method == "item/completed"),
            "thread/tokenUsage/updated" => {
                self.usage(
                    &p["tokenUsage"]["last"]["totalTokens"],
                    &p["tokenUsage"]["modelContextWindow"],
                );
                self.codex_tokens(reported, &p["tokenUsage"]);
            }
            "turn/completed" => match s(&turn["status"]) {
                "completed" => self.settled("idle"),
                "interrupted" => self.settled("interrupted"),
                _ => self.finish(
                    "error",
                    Some(
                        turn["error"]["message"]
                            .as_str()
                            .unwrap_or("Codex turn failed"),
                    ),
                ),
            },
            _ => {}
        }
    }
    // Codex reports cumulative thread counters. Record only the delta for the
    // active turn and ignore history replayed by thread/resume.
    fn codex_tokens(&mut self, reported: &str, usage: &V) {
        let active = !self.turn.is_empty() && (reported.is_empty() || reported == self.turn);
        let (next, delta) = codex_token_delta(usage, self.codex.token_total, active);
        if let Some(next) = next {
            self.codex.token_total = Some(next);
        }
        let Some(delta) = delta else {
            return;
        };
        let model = token_text(s(&self.session["model"]), 256);
        let mut event = json!({
            "type":"tokens","harness":"codex","turn":self.turn,
            "input":delta[0],"cached":delta[1],"output":delta[2]
        });
        if !model.is_empty() {
            event["model"] = json!(model);
        }
        self.emit(event);
    }
    fn item(&mut self, item: &V, done: bool) {
        let key = s(&item["id"]);
        let ty = s(&item["type"]);
        if ty == "contextCompaction" {
            self.compaction(key, !done);
            return;
        }
        if ty == "reasoning" {
            if !done {
                self.progress("thinking", 0)
            }
            return;
        }
        if matches!(ty, "agentMessage" | "plan") {
            if item["phase"] == "commentary" {
                self.codex.commentary.insert(key.into());
            }
            if done {
                if ty == "agentMessage" && item["questions"].is_array() {
                    if let Some(q) = card(Kind::Message, item, self.h.name()) {
                        self.emit(json!({"type":"questionMessage","question":q}))
                    }
                }
                let offset = self
                    .codex
                    .streamed
                    .get(key)
                    .or_else(|| self.codex.streamed.get(""))
                    .copied()
                    .unwrap_or(0);
                if let Some(tail) = s(&item["text"]).get(offset..) {
                    self.delta(
                        tail,
                        if self.codex.commentary.contains(key) {
                            "commentary"
                        } else {
                            "assistant"
                        },
                        key,
                    );
                }
            }
            return;
        }
        let failed = matches!(s(&item["status"]), "failed" | "declined");
        if done {
            if let Some(title) = self.tools.remove(key) {
                if failed {
                    self.delta(&format!("✕ {ty} · {}\n", prefix(&title, 120)), "tool", "")
                }
                if self.tools.is_empty() {
                    self.progress("working", 0)
                }
                return;
            }
        }
        let summary = match ty {
            "commandExecution" => s(&item["command"]).into(),
            "fileChange" => arr(&item["changes"])
                .iter()
                .filter_map(|v| v["path"].as_str())
                .collect::<Vec<_>>()
                .join("\n"),
            "mcpToolCall" => format!("{}/{}", s(&item["server"]), s(&item["tool"])),
            "webSearch" => s(&item["query"]).into(),
            "dynamicToolCall" => s(&item["tool"]).into(),
            _ => return,
        };
        let title = prefix(&summary, 500).lines().collect::<Vec<_>>().join(" ");
        if !done {
            self.tools.insert(key.into(), summary);
            self.progress("tool", 0);
        }
        self.delta(
            &format!("{}{ty} · {title}\n", if failed { "✕ " } else { "" }),
            "tool",
            "",
        );
    }
}
