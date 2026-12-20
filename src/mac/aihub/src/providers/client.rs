//! Session state machine shared by Codex app-server and ACP clients.
use super::*;

impl Client {
    pub(super) fn open(
        owner: &Providers,
        h: Harness,
        session: &V,
        model: String,
        policy: Option<&str>,
        discovering: bool,
    ) -> Res<ClientRef> {
        let id = s(&session["id"]);
        let collab = s(&session["collaboration"]).to_owned();
        let grant = (session["childAccess"].is_null()
            && !id.is_empty()
            && (!collab.is_empty() || h != Codex))
            .then(|| uuid() + &uuid());
        let launch = Launch {
            h,
            cwd: s(&session["cwd"]).to_owned(),
            model,
            collab,
            overrides: session["overrides"].clone(),
            grant,
            workspace_grant: (!id.is_empty()).then(uuid),
            input_grant: (h.is_dsh() && !id.is_empty()).then(uuid),
            full: h.launch_permissions() && unrestricted(session),
            tracking: WeakClient::default(),
        };
        let desktop = if h.is_dsh() { owner.desktop(h) } else { None };
        let io = Transport::open(owner, &launch, session, policy, desktop.as_deref())?;
        let tracker = launch.tracking.clone();
        let client = Rc::new(RefCell::new(Self {
            owner: Rc::downgrade(&owner.0),
            info: owner.0.details[&h].clone(),
            desktop,
            launch,
            io,
            h,
            id: id.into(),
            closed: false,
            discovering,
            connected: false,
            busy: id.is_empty(),
            cancelled: false,
            prompting: false,
            native: s(&session["nativeId"]).into(),
            resume: "",
            can_close: false,
            can_steer: false,
            vision: false,
            serial: 0,
            generation: 0,
            requests: HashMap::new(),
            permissions: HashMap::new(),
            local: None,
            session: V::Null,
            prompt: None,
            guide: String::new(),
            turn: String::new(),
            additions: VecDeque::new(),
            steering: None,
            continuing: false,
            deferred: None,
            tools: HashMap::new(),
            trace: Default::default(),
            compactions: HashMap::new(),
            progress_key: String::new(),
            output_bytes: 0,
            output_time: None,
            acp: Acp::default(),
            codex: CodexState::default(),
        }));
        tracker.weak.replace(Rc::downgrade(&client));
        Ok(client)
    }
    pub(super) fn timer(&self, seconds: u64, f: impl FnOnce(&mut Self) + 'static) {
        self.launch.tracking.timer(Duration::from_secs(seconds), f)
    }
    pub(super) fn begin(&mut self, session: V, prompt: HubPrompt) {
        self.generation += 1;
        self.busy = true;
        self.cancelled = false;
        self.session = session;
        self.guide = prompt.guidance.clone();
        self.prompt = Some(prompt);
        if self.connected {
            self.start()
        } else {
            self.initialize()
        }
        let generation = self.generation;
        self.timer(60, move |c| {
            if generation == c.generation && c.busy && !c.prompting {
                c.abort("CLI setup timed out. Check sign-in and network settings.")
            }
        });
    }
    pub(super) fn initialize(&mut self) {
        let mut params = json!({"clientInfo":{"name":"lightning_text","version":"1"}});
        if self.h != Codex {
            params["protocolVersion"] = json!(1);
            params["clientCapabilities"] = if self.discovering {
                json!({})
            } else {
                json!({"elicitation":{"form":{}}})
            };
            params["clientCapabilities"]["session"] =
                json!({"configOptions":{"boolean":{}},"compaction":{}});
        } else if !self.discovering {
            params["capabilities"] = json!({"experimentalApi":true})
        }
        self.call("initialize", params)
    }
    pub(super) fn emit(&self, event: V) {
        emit(&self.id, event)
    }
    pub(super) fn call(&mut self, method: &str, params: V) {
        self.serial += 1;
        self.requests.insert(self.serial, method.into());
        self.io
            .write(json!({"jsonrpc":"2.0","method":method,"params":params,"id":self.serial}));
    }
    fn notify(&self, method: &str, params: V) {
        self.io
            .write(json!({"jsonrpc":"2.0","method":method,"params":params}))
    }
    pub(super) fn reply(&self, id: &V, result: V) {
        self.io
            .write(json!({"jsonrpc":"2.0","id":id,"result":result}))
    }
    fn capabilities(&mut self, caps: &V) {
        self.vision = caps["promptCapabilities"]["image"] == true;
        self.info.borrow_mut()["images"] = json!(self.vision);
        self.can_close = caps["sessionCapabilities"]["close"].is_object();
    }
    fn codex_catalog(&mut self) {
        self.notify("initialized", json!({}));
        self.call("model/list", json!({}));
        self.call("account/rateLimits/read", json!({}));
    }
    fn open_acp_session(&mut self, method: &'static str, opts: V) {
        // Desktop 0.15 may answer initialize before its first-run provider
        // activation settles. That initial catalog never receives a correction.
        // Defer only this new connection, never a turn on an attached session.
        if self.h == DshDesktop && self.desktop.is_some() {
            self.launch
                .tracking
                .timer(Duration::from_millis(120), move |c| {
                    if c.busy && !c.cancelled {
                        c.call(method, opts)
                    }
                });
        } else {
            self.call(method, opts);
        }
    }
    fn discover_reply(&mut self, method: &str, r: &V) {
        match method {
            "initialize" => {
                self.io.overlay.take();
                if self.h == Codex {
                    self.codex_catalog();
                    return;
                }
                self.capabilities(&r["agentCapabilities"]);
                self.configure(r);
                if !self.has_models() || self.h != Qoder && !self.launch.model.is_empty() {
                    self.open_acp_session(
                        "session/new",
                        json!({"cwd":self.launch.cwd,"mcpServers":[]}),
                    );
                    return;
                }
            }
            "session/new" => {
                self.native = s(&r["sessionId"]).into();
                self.connected = !self.native.is_empty();
                self.configure(r);
                if !self.has_models() && (self.launch.model.is_empty() || self.h != Qoder) {
                    self.launch
                        .tracking
                        .timer(Duration::from_millis(1500), Self::discovered);
                    return;
                }
                if self.probe_model() {
                    return;
                }
            }
            "session/set_config_option" | "session/set_model" => self.configure(r),
            _ => {
                if method == "model/list" {
                    self.models(r)
                }
                if method == "account/rateLimits/read" {
                    self.quota(r)
                }
                if !self.requests.is_empty() {
                    return;
                }
            }
        }
        self.discovered();
    }
    fn discovered(&mut self) {
        let ok = if self.h == Codex {
            self.info.borrow()["catalogAt"].is_number()
        } else {
            self.has_models()
        };
        self.end_discovery(if ok { "ready" } else { "empty" })
    }
    fn end_discovery(&mut self, status: &str) {
        {
            let mut info = self.info.borrow_mut();
            info["probeStatus"] = status.into();
            info["checkedAt"] = crate::workspace::now().into();
        }
        self.busy = false;
        self.close();
        if let Some(inner) = self.owner.upgrade() {
            inner.queue.borrow_mut().probes.remove(&self.h);
            state();
            Providers(inner).pump()
        }
    }
    fn login_complete(&mut self, success: bool) {
        self.close();
        if let Some(inner) = self.owner.upgrade() {
            inner.google.take();
            Providers(inner).finish_login(Agy, success)
        }
    }

    pub(super) fn receive(&mut self, msg: V) {
        if self.closed {
            return;
        }
        if let Some(method) = msg["method"].as_str() {
            let p = &msg["params"];
            if self.discovering {
                if let Some(id) = msg.get("id") {
                    self.io.write(json!({"jsonrpc":"2.0","id":id,"error":{"code":-32601,"message":"Unsupported in discovery"}}));
                } else if method == "session/update"
                    && self.connected
                    && p["sessionId"] == self.native
                    && p["update"]["sessionUpdate"] == "config_option_update"
                {
                    self.configure(&p["update"]);
                    if self.has_models() && self.requests.is_empty() && !self.probe_model() {
                        self.discovered();
                    }
                }
            } else if let Some(id) = msg.get("id") {
                if self.h == Codex && method == "item/tool/call" && p["tool"] == "aihub" {
                    self.delegate(p, id)
                } else {
                    self.permission(method, p, id)
                }
            } else if self.h == Codex {
                self.codex_update(method, p)
            } else if method == "lightningtext/tokenUsage" && self.h.is_dsh() {
                if self.prompting && p["sessionId"] == self.native {
                    self.token_usage(p)
                }
            } else if method == "session/update" && p["sessionId"] == self.native {
                self.acp_update(&p["update"])
            }
            return;
        }
        let Some(number) = msg["id"].as_u64() else {
            return;
        };
        let Some(method) = self.requests.remove(&number) else {
            return;
        };
        let method = method.as_str();
        let r = &msg["result"];
        let err = msg.get("error").filter(|e| !e.is_null());
        if method == "session/prompt"
            && matches!(self.h, Agy | OpenCode | Claude)
            && self.busy
            && self.prompting
            && err.is_none()
        {
            self.acp_tokens(&r["usage"]);
        }
        if method == "initialize" && err.is_none() {
            let mut info = self.info.borrow_mut();
            if let Some(v) = transport::version_number(s(&r["agentInfo"]["version"]))
                .or_else(|| transport::version_number(s(&r["userAgent"])))
            {
                info["version"] = v.into();
            }
            if self.h != Codex {
                info["steering"] = json!(r["_meta"]["steering"]["supported"] == true);
            }
        }
        if matches!(method, "turn/steer" | "_session/steering") {
            if self.busy && !self.cancelled && self.steering == Some(number) {
                self.steer_reply(r, err.is_some())
            }
            return;
        }
        if method == "session/prompt" && (self.continuing || self.cancelled) {
            let reason = s(&msg["error"]["message"]).to_ascii_lowercase();
            if self.cancelled
                || err.is_none()
                || msg["error"]["code"] == -32800
                || ["cancel", "abort", "interrupt"]
                    .iter()
                    .any(|s| reason.contains(s))
            {
                self.settled("interrupted");
                return;
            }
        }
        if matches!(self.h, Qoder | Agy) {
            if let Some(e) = err {
                let text = s(&e["message"]).to_ascii_lowercase();
                if e["code"] == -32000
                    || e["code"] == 401
                    || ["unauthorized", "not logged in", "authentication required"]
                        .iter()
                        .any(|t| text.contains(t))
                    || self.h == Qoder && text.contains("401")
                {
                    let mut info = self.info.borrow_mut();
                    info["signedIn"] = json!(false);
                    if self.h == Agy {
                        if let Some(m) = info.as_object_mut() {
                            m.remove("quotas");
                        }
                    }
                }
            } else if self.h == Agy && method == "session/new" && !s(&r["sessionId"]).is_empty() {
                self.info.borrow_mut()["signedIn"] = json!(true);
            }
            if self.h == Qoder && method == "initialize" && r["agentInfo"].is_object() {
                self.info.borrow_mut()["qoderModelFlag"] =
                    json!(r["agentInfo"]["name"] == "qoder-cli");
            }
        }
        if self.discovering {
            if err.is_some() && matches!(method, "initialize" | "session/new" | "model/list") {
                self.end_discovery("protocol")
            } else {
                self.discover_reply(method, r)
            }
            return;
        }
        match method {
            "model/list" => return self.models(r),
            "account/rateLimits/read" => return self.quota(r),
            "turn/interrupt" => return,
            _ if !self.busy => return,
            _ => {}
        }
        if self.id.is_empty() && self.h == Agy {
            if method == "initialize"
                && err.is_none()
                && arr(&r["authMethods"])
                    .iter()
                    .any(|m| m["id"] == "oauth-personal")
            {
                self.call("authenticate", json!({"methodId":"oauth-personal"}));
            } else {
                self.login_complete(
                    method == "authenticate" && err.is_none() && msg.get("result").is_some(),
                )
            }
            return;
        }
        if let Some(e) = err {
            if matches!(method, "thread/fork" | "thread/turns/list") {
                return self.start_with_history();
            }
            if self.h == Agy && e["code"] == -32000 {
                return self.abort("Antigravity requires sign-in. Connect Antigravity in AI Hub or run agy acp --login in Terminal.");
            }
            let reason = s(&e["message"]);
            let lower = reason.to_ascii_lowercase();
            let hint = if self.h != Qoder {
                ""
            } else if ["403", "pricing", "no available model"]
                .iter()
                .any(|k| lower.contains(k))
            {
                " Check model access and quota in Qoder."
            } else if e["code"] == -32000 || lower.contains("auth") || lower.contains("401") {
                " Use the Qoder sign-in button in AI Hub."
            } else {
                ""
            };
            return self.abort(&format!(
                "{} {method} · {}{hint}",
                self.h.name(),
                prefix(reason, 1200)
            ));
        }
        match method {
            "initialize" => {
                self.io.overlay.take();
                if self.h == Codex {
                    self.codex_catalog();
                    self.open_thread();
                } else {
                    let caps = &r["agentCapabilities"];
                    self.capabilities(caps);
                    self.can_steer = r["_meta"]["steering"]["supported"] == true;
                    self.info.borrow_mut()["steering"] = json!(self.can_steer);
                    if caps["sessionCapabilities"]["resume"].is_object() {
                        self.resume = "session/resume"
                    } else if caps["loadSession"] == true {
                        self.resume = "session/load"
                    }
                    let mut opts = json!({"cwd":self.launch.cwd,"mcpServers":[]});
                    if !self.native.is_empty() {
                        if self.resume.is_empty() {
                            return self.abort("Agent cannot resume this session.");
                        }
                        opts["sessionId"] = json!(self.native);
                    }
                    self.open_acp_session(
                        if self.native.is_empty() {
                            "session/new"
                        } else {
                            self.resume
                        },
                        opts,
                    );
                }
            }
            "thread/start" | "thread/resume" | "thread/fork" | "thread/turns/list" => {
                self.thread_reply(method, r)
            }
            "session/new" | "session/resume" | "session/load" => {
                self.configure(r);
                self.bind(r["sessionId"].as_str().unwrap_or(&self.native).to_owned());
            }
            "session/set_config_option" | "session/set_mode" | "session/set_model" => {
                self.configure(r);
                self.next_setting();
            }
            "turn/start" => {
                self.turn = s(&r["turn"]["id"]).to_owned();
                if self.turn.is_empty() {
                    self.abort("Missing turn ID")
                } else if self.cancelled {
                    self.interrupt()
                } else {
                    self.steer_next()
                }
            }
            "session/prompt" => self.settled(if r["stopReason"] == "cancelled" {
                "interrupted"
            } else {
                "idle"
            }),
            _ => {}
        }
    }
    pub(super) fn bind(&mut self, native: String) {
        if self.session["sourceNative"] == native {
            return self.abort("The harness did not create an independent session.");
        }
        if native.is_empty() || !self.native.is_empty() && self.native != native {
            return self.abort("Invalid native session ID");
        }
        self.connected = true;
        self.native = native;
        self.emit(
            json!({"type":"bound","nativeId":self.native,"resumable":!self.resume.is_empty()}),
        );
        self.start();
    }
    fn start(&mut self) {
        if self.h == Codex {
            self.start_codex();
        } else {
            self.acp.pending = VecDeque::from(["mode", "model", "effort", "context", "compact"]);
            self.next_setting();
        }
    }
    pub(super) fn delta(&mut self, text: &str, role: &str, item: &str) {
        if text.is_empty() {
            return;
        }
        if role != "tool" {
            self.progress_key.clear();
        }
        self.emit(json!({"type":"delta","role":role,"text":text,"item":item}));
    }
    pub(super) fn progress(&mut self, stage: &str, bytes: usize) {
        if bytes > 0 {
            self.output_bytes = self.output_bytes.saturating_add(bytes);
            if self
                .output_time
                .is_some_and(|t| t.elapsed() < Duration::from_millis(250))
            {
                return;
            }
            self.output_time = Some(Instant::now());
        } else if stage == self.progress_key {
            return;
        }
        self.progress_key = stage.to_owned();
        self.emit(json!({"type":"activity","stage":stage,"bytes":self.output_bytes}));
    }
    pub(super) fn plan(&mut self, items: &V) {
        let lines = arr(items)
            .iter()
            .take(64)
            .filter_map(|row| {
                let text = row["step"].as_str().unwrap_or(s(&row["content"]));
                if text.is_empty() {
                    return None;
                }
                let icon = match s(&row["status"]) {
                    "completed" => "✓",
                    "inProgress" | "in_progress" => "›",
                    _ => "○",
                };
                Some(format!(
                    "{icon} {}",
                    prefix(text, 500).lines().collect::<Vec<_>>().join(" ")
                ))
            })
            .collect::<Vec<_>>()
            .join("\n");
        self.delta(&lines, "plan", "");
    }
    pub(super) fn usage(&self, used: &V, size: &V) {
        if used.as_u64().is_some() && size.as_u64().unwrap_or(0) > 0 {
            self.emit(json!({"type":"usage","used":used,"size":size}));
        }
    }
    // DSH reports uncached input; normalize to OpenAI-style inclusive input.
    pub(super) fn token_usage(&mut self, p: &V) {
        let Some([input, cached, output]) = dsh_usage(&p["usage"]) else {
            return;
        };
        let turn = match &p["turn"] {
            V::Number(n) => n.as_u64().map(|n| n.to_string()).unwrap_or_default(),
            V::String(s) => s.clone(),
            _ => String::new(),
        };
        let turn = if turn == "0" {
            String::new()
        } else {
            token_text(&turn, 128)
        };
        let model = token_text(p["model"].as_str().unwrap_or(""), 256);
        let provider = token_text(s(&p["provider"]), 128);
        let mut event = json!({
            "type":"tokens","harness":self.h.id(),"turn":turn,"provider":provider,
            "input":input,"cached":cached,"output":output
        });
        if !model.is_empty() {
            event["model"] = json!(model);
        }
        self.emit(event);
    }
    pub(super) fn prompt_acp(&mut self, blocks: Vec<V>) {
        if matches!(self.h, Agy | OpenCode | Claude) {
            self.turn = uuid();
        }
        self.call(
            "session/prompt",
            json!({"sessionId":self.native,"prompt":blocks}),
        );
    }
    // These ACP agents report one cumulative turn total in the session/prompt
    // result; intermediate usage_update notifications only track context size.
    pub(super) fn acp_tokens(&mut self, usage: &V) {
        let Some([input, cached, output]) = acp_usage(usage) else {
            return;
        };
        let selected = s(&self.session["model"]);
        let model = token_text(
            if selected.is_empty() {
                self.acp.value("model")
            } else {
                selected
            },
            256,
        );
        let mut event = json!({
            "type":"tokens","harness":self.h.id(),"turn":self.turn,
            "input":input,"cached":cached,"output":output
        });
        if !model.is_empty() {
            event["model"] = json!(model);
        }
        self.emit(event);
    }
    // Track overlapping work separately from text and tool activity. Never put
    // summaries, prompts or internal compaction IDs into the transcript.
    pub(super) fn compaction(&mut self, key: &str, active: bool) {
        if key.len() > 1024 || self.compactions.get(key).is_some_and(|v| !v || active) {
            return;
        }
        if self.compactions.len() >= 256 && !self.compactions.contains_key(key) {
            return;
        }
        let was = self.compactions.values().any(|v| *v);
        self.compactions.insert(key.into(), active);
        let now = self.compactions.values().any(|v| *v);
        if was != now {
            self.emit(json!({"type":"compaction","active":now}))
        }
    }
    pub(super) fn end_compactions(&mut self) {
        if self.compactions.values().any(|v| *v) {
            self.compactions.values_mut().for_each(|v| *v = false);
            self.emit(json!({"type":"compaction","active":false}));
        }
    }
    fn reset_progress(&mut self, status: &str) {
        self.end_compactions();
        self.compactions.clear();
        self.turn.clear();
        self.codex.streamed.clear();
        self.codex.commentary.clear();
        self.tools.clear();
        let end = if self.cancelled || status == "interrupted" {
            "canceled"
        } else if status == "idle" {
            "completed"
        } else {
            "failed"
        };
        for call in std::mem::take(&mut self.trace).finish(end) {
            self.emit(json!({"type":"toolCall","item":call}));
        }
        self.progress_key.clear();
    }
    pub(super) fn finish(&mut self, status: &str, error: Option<&str>) {
        if !self.busy {
            return;
        }
        self.busy = false;
        self.additions.clear();
        self.continuing = false;
        self.deferred = None;
        self.steering = None;
        if matches!(self.h, Agy | Qoder) && status == "idle" && !self.cancelled {
            self.info.borrow_mut()["signedIn"] = json!(true)
        }
        if self.h == Agy && self.prompting && self.info.borrow()["signedIn"] != false {
            if let Some(inner) = self.owner.upgrade() {
                Providers(inner).schedule(Job::account(Agy), 0)
            }
        }
        self.prompting = false;
        let mut event =
            json!({"type":"done","status":if self.cancelled{"interrupted"}else{status}});
        if !self.cancelled {
            if let Some(e) = error {
                event["error"] = json!(e)
            }
            if status == "idle" {
                let mut point = json!({"model":s(&self.session["model"]),"effort":s(&self.session["effort"]),"mode":s(&self.session["mode"])});
                if !self.native.is_empty() {
                    point["thread"] = json!(self.native);
                }
                if self.h == Codex && !self.turn.is_empty() {
                    point["turn"] = json!(self.turn);
                }
                event["reply"] = point;
            }
        }
        self.prompt = None;
        self.session = V::Null;
        self.reset_progress(status);
        self.output_bytes = 0;
        self.output_time = None;
        self.cancel_local();
        self.permissions.clear();
        self.emit(event);
        if !self.resume.is_empty() && !self.closed {
            let generation = self.generation;
            self.timer(90, move |c| {
                if !c.busy && c.generation == generation {
                    c.abort("")
                }
            });
        }
    }
    pub(super) fn abort(&mut self, reason: &str) {
        if self.closed {
            return;
        }
        if self.discovering {
            return self.end_discovery(if reason.contains("timed out") {
                "timeout"
            } else {
                "disconnected"
            });
        }
        if self.h == Agy && self.id.is_empty() {
            return self.login_complete(false);
        }
        if let Some(inner) = self.owner.upgrade() {
            inner.clients.borrow_mut().remove(&self.id);
        }
        self.close();
        if self.busy {
            self.finish("error", Some(reason))
        } else {
            state()
        }
    }
    pub(super) fn close(&mut self) {
        if self.closed {
            return;
        }
        self.closed = true;
        self.cancel_local();
        if self.discovering {
            self.busy = false;
            let _ = std::fs::remove_dir_all(&self.launch.cwd);
        }
        let graceful = !self.busy && self.connected && self.can_close;
        if graceful {
            self.call("session/close", json!({"sessionId":self.native}));
        }
        self.io.close(graceful);
    }
    pub(super) fn cancel(&mut self) {
        if !self.busy || self.cancelled {
            return;
        }
        self.cancelled = true;
        if !self.prompting {
            return self.abort("");
        }
        if self.deferred.is_some() {
            return self.finish("interrupted", None);
        }
        if !self.continuing {
            self.interrupt();
        }
        self.cancel_local();
        for (_, p) in std::mem::take(&mut self.permissions) {
            if let Some(card) = p.question {
                self.reply(&p.rpc, questions::cancelled(&card))
            } else if self.h != Codex {
                self.reply(&p.rpc, json!({"outcome":{"outcome":"cancelled"}}))
            } else if let Some(reject) = p.choices.get("decline") {
                self.reply(&p.rpc, reject.clone())
            }
        }
        let generation = self.generation;
        self.timer(3, move |c| {
            if c.busy && c.generation == generation {
                c.abort("")
            }
        })
    }
    fn interrupt(&mut self) {
        if self.h != Codex {
            self.notify("session/cancel", json!({"sessionId":self.native}));
        } else if !self.turn.is_empty() {
            self.call(
                "turn/interrupt",
                json!({"threadId":self.native,"turnId":self.turn}),
            );
        }
    }
    pub(super) fn prepare_steer(&self, mut input: HubPrompt) -> Res<Box<dyn FnOnce()>> {
        if !self.busy
            || self.cancelled
            || self
                .permissions
                .values()
                .any(|p| p.question.as_ref().is_none_or(|q| q["blocking"] != false))
        {
            return Err(BUSY.into());
        }
        if self.additions.len() >= 8
            || self.additions.iter().map(|v| v.text.len()).sum::<usize>() + input.text.len()
                > 2 << 20
            || self
                .additions
                .iter()
                .map(HubPrompt::image_bytes)
                .sum::<usize>()
                + input.image_bytes()
                > 2 << 20
        {
            return Err(LIMIT.into());
        }
        let weak = self.launch.tracking.clone();
        input = input.for_harness(self.h.name());
        input.guidance = self.guide.clone();
        Ok(Box::new(move || {
            if let Some(rc) = weak.client() {
                let mut c = rc.borrow_mut();
                c.additions.push_back(input);
                c.steer_next();
            }
        }))
    }
    pub(super) fn initial_blocks(&mut self, mut first: HubPrompt) -> Vec<V> {
        if self.launch.input_grant.is_some() {
            first.guidance.push_str("\nIf you need a non-sensitive user decision, run aihub ask 'Question' 'Choice A' 'Choice B' in the shell, omitting choices for free text. Wait for the reply. Never request credentials or use it for tool permissions. If unavailable, ask in chat.\n");
        }
        std::iter::once(first)
            .chain(self.additions.drain(..))
            .flat_map(|p| p.blocks(self.h == Codex, self.vision))
            .collect()
    }
    fn steer_next(&mut self) {
        if !self.prompting || self.cancelled || self.continuing || self.steering.is_some() {
            return;
        }
        let Some(p) = self.additions.front() else {
            return;
        };
        if self.h == Codex {
            if self.turn.is_empty() {
                return;
            }
            self.call("turn/steer",json!({"threadId":self.native,"expectedTurnId":self.turn,"input":p.blocks(true,false)}));
        } else if self.can_steer {
            self.call("_session/steering",json!({"sessionId":self.native,"prompt":p.blocks(false,self.vision),"_meta":{"steering":{"idleBehavior":"promptRequired"}}}));
        } else {
            return self.interrupt_for_input();
        }
        let seq = self.serial;
        self.steering = Some(seq);
        self.timer(15,move |c|if c.steering==Some(seq)&&!c.cancelled{c.abort("The agent did not confirm the added message. Check the session before retrying.")})
    }
    fn steer_reply(&mut self, r: &V, error: bool) {
        self.steering = None;
        let injected = if self.h == Codex {
            r["turnId"] == self.turn
        } else {
            r["outcome"] == "injected"
        };
        if !error && injected {
            self.additions.pop_front();
        } else if !error && r["outcome"] != "promptRequired" {
            return self.abort("The agent returned an unknown steering response. Check the session before retrying.");
        } else if self.deferred.is_none() {
            return self.interrupt_for_input();
        }
        if let Some(status) = self.deferred.take() {
            self.settled(&status)
        } else {
            self.steer_next()
        }
    }
    fn interrupt_for_input(&mut self) {
        self.continuing = true;
        self.interrupt();
        let generation = self.generation;
        self.timer(10, move |c| {
            if c.generation == generation && c.continuing {
                c.abort(
                    "The agent did not stop the previous response. The added message was not sent.",
                )
            }
        });
    }
    pub(super) fn settled(&mut self, status: &str) {
        if self.cancelled {
            return self.finish("interrupted", None);
        }
        if self.steering.is_some() {
            self.deferred = Some(status.into());
            return;
        }
        let Some(mut next) = self.additions.pop_front() else {
            return self.finish(status, None);
        };
        self.continuing = false;
        self.generation += 1;
        self.reset_progress(status);
        next.guidance.push_str("\nThe user added guidance during this task. Continue in this session, respecting the latest request. Check earlier progress before repeating any operations.\n");
        if self.h == Codex {
            self.prompt = Some(next);
            self.start_codex();
        } else {
            let blocks = self.initial_blocks(next);
            self.prompt_acp(blocks);
        }
    }
}
