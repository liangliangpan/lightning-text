//! Only the local, expiring card ID leaves the backend. RPC IDs, raw permission
//! results and local reply sockets remain scoped to the originating client.
use super::acp::describe;
use super::*;

impl Client {
    // DSH can ask for input via a short-lived invocation of the hub CLI.
    pub(super) fn ask(&mut self, opts: V, reply: Reply) -> Option<Cancel> {
        if !self.busy
            || !self.prompting
            || self.cancelled
            || self.continuing
            || self.local.is_some()
            || self.permissions.len() >= 16
        {
            reply(json!({"error":BUSY}));
            return None;
        }
        let Some(mut question) = opts["choices"]
            .as_array()
            .filter(|a| a.len() <= 20)
            .and_then(|choices| {
                card(
                    Kind::Message,
                    &json!({"questions":[{"title":opts["question"],"options":choices}]}),
                    self.h.name(),
                )
            })
        else {
            reply(json!({"error":INVALID}));
            return None;
        };
        let key = s(&question["id"]).to_owned();
        self.local = Some((key.clone(), reply));
        self.permissions.insert(
            key.clone(),
            Permission {
                rpc: V::Null,
                denied_tools: HashMap::new(),
                choices: json!({}),
                question: Some(question.clone()),
            },
        );
        question["message"] = json!(false);
        question["blocking"] = json!(true);
        self.emit(json!({"type":"permission","permission":question}));
        let tracking = self.launch.tracking.clone();
        Some(Box::new(move || {
            if let Some(rc) = tracking.client() {
                let mut c = rc.borrow_mut();
                if c.local.as_ref().is_some_and(|(k, _)| k == &key) {
                    c.local.take();
                    c.permissions.remove(&key);
                    c.emit(json!({"type":"resolved","requestId":key}));
                }
            }
        }))
    }
    pub(super) fn cancel_local(&mut self) {
        if let Some((key, reply)) = self.local.take() {
            self.permissions.remove(&key);
            reply(json!({"error":EXPIRED}));
        }
    }
    pub(super) fn answer(&mut self, request: &str, input: &V) -> Res<()> {
        let pending = self.permissions.get(request).ok_or(EXPIRED)?;
        let result = question_response(pending.question.as_ref().ok_or(EXPIRED)?, input)?;
        if self.local.as_ref().is_some_and(|(k, _)| k == request) {
            if let Some((_, reply)) = self.local.take() {
                let answer = result["answers"]["0"]["answers"]
                    .as_array()
                    .map(|vals| json!({"text":vals.iter().map(s).collect::<Vec<_>>().join("\n")}))
                    .unwrap_or_else(|| json!({"status":"skipped"}));
                reply(json!({"result":answer}));
            }
        } else {
            self.reply(&pending.rpc, result)
        }
        self.permissions.remove(request);
        Ok(())
    }
    pub(super) fn approve(&mut self, request: &str, option: &str) -> Res<()> {
        let pending = self.permissions.get(request).ok_or(EXPIRED)?;
        let result = pending.choices.get(option).ok_or(EXPIRED)?;
        // Some ACP harnesses never send a final notification after a denial.
        // Close it before the assistant reply so that reply remains forkable.
        if let Some(key) = pending.denied_tools.get(option) {
            if self.tools.remove(key).is_some() {
                if let Some(call) = self.trace.acp(key, "", &json!({"status":"cancelled"})) {
                    self.emit(json!({"type":"toolCall","item":call}));
                }
            }
        }
        self.reply(&pending.rpc, result.clone());
        self.permissions.remove(request);
        Ok(())
    }
    fn reject(&self, method: &str, rpc: &V) {
        if self.h != Codex && method == "session/request_permission" {
            self.reply(rpc, json!({"outcome":{"outcome":"cancelled"}}))
        } else {
            self.io.write(json!({"jsonrpc":"2.0","id":rpc,"error":{"code":-32601,"message":"Unsupported request"}}))
        }
    }
    fn ask_remote(&mut self, method: &str, p: &V, rpc: &V, kind: Kind, source: &str) {
        if let Some(question) = card(kind, p, source) {
            let key = s(&question["id"]).to_owned();
            self.permissions.insert(
                key,
                Permission {
                    rpc: rpc.clone(),
                    denied_tools: HashMap::new(),
                    choices: json!({}),
                    question: Some(question.clone()),
                },
            );
            self.emit(json!({"type":"permission","permission":question}));
        } else if kind == Kind::Form {
            self.reply(rpc, json!({"action":"cancel"}))
        } else {
            self.reject(method, rpc)
        }
    }
    pub(super) fn permission(&mut self, method: &str, p: &V, rpc: &V) {
        if !self.prompting || self.cancelled || self.continuing || self.permissions.len() >= 16 {
            return self.reject(method, rpc);
        }
        let mut details = vec![self.launch.cwd.clone()];
        let mut choices = json!({});
        let mut denied_tools = HashMap::new();
        let mut options = vec![];
        if self.h != Codex {
            if s(&p["sessionId"]) != self.native {
                return self.reject(method, rpc);
            }
            if method == "elicitation/create" {
                return self.ask_remote(method, p, rpc, Kind::Form, self.h.name());
            }
            let tool = &p["toolCall"];
            let items = arr(&p["options"]);
            if method != "session/request_permission"
                || !tool.is_object()
                || items.is_empty()
                || items.len() > 100
            {
                return self.reject(method, rpc);
            }
            let id = s(&tool["toolCallId"]);
            if self.h == Agy && id.starts_with("interaction_") {
                return self.ask_remote(method, p, rpc, Kind::Choice, self.h.name());
            }
            details.extend([
                s(&tool["title"]).into(),
                describe(&tool["rawInput"]),
                self.tools.get(id).cloned().unwrap_or_default(),
            ]);
            for item in items {
                let key = s(&item["optionId"]);
                let label = s(&item["name"]);
                if key.is_empty()
                    || key.len() > 256
                    || label.is_empty()
                    || label.len() > 1024
                    || choices.get(key).is_some()
                {
                    return self.reject(method, rpc);
                }
                choices[key] = json!({"outcome":{"outcome":"selected","optionId":key}});
                // Labels can be localized and IDs are opaque. A remote client
                // needs the ACP kind to avoid upgrading a one-time decision.
                let mut option = json!({"id":key,"label":label});
                let kind = s(&item["kind"]);
                let behavior = match kind {
                    "allow_once" | "allow_always" => Some("allow"),
                    "reject_once" | "reject_always" => Some("deny"),
                    _ => None,
                };
                if behavior == Some("deny") && !id.is_empty() {
                    denied_tools.insert(key.to_string(), id.to_string());
                }
                if let Some(value) = behavior {
                    option["behavior"] = json!(value);
                    option["kind"] = json!(kind);
                }
                options.push(option);
            }
        } else {
            let turn = s(&p["turnId"]);
            if s(&p["threadId"]) != self.native
                || !(self.turn.is_empty()
                    || turn == self.turn
                    || method == "mcpServer/elicitation/request" && turn.is_empty())
            {
                return self.reject(method, rpc);
            }
            let previous = self.tools.get(s(&p["itemId"])).map_or("", String::as_str);
            details.extend([s(&p["reason"]).to_owned(), s(&p["cwd"]).to_owned()]);
            choices = json!({"accept":{"decision":"accept"},"decline":{"decision":"decline"}});
            match method {
                "item/tool/requestUserInput" => {
                    return self.ask_remote(method, p, rpc, Kind::Codex, self.h.name())
                }
                "mcpServer/elicitation/request" => {
                    let mut source = "Codex · MCP".to_owned();
                    let server = s(&p["serverName"]);
                    if !server.is_empty() {
                        source.push_str(" · ");
                        source.push_str(server)
                    }
                    return self.ask_remote(method, p, rpc, Kind::Form, &source);
                }
                "item/commandExecution/requestApproval" => details.extend([
                    p["command"].as_str().unwrap_or(previous).into(),
                    describe(&p["networkApprovalContext"]),
                ]),
                "item/fileChange/requestApproval" => details.extend([
                    "File changes".to_owned(),
                    previous.into(),
                    s(&p["grantRoot"]).into(),
                ]),
                "item/permissions/requestApproval" => {
                    details.push(describe(&p["permissions"]));
                    choices = json!({"accept":{"scope":"turn","permissions":p.get("permissions").cloned().unwrap_or_else(||json!({}))},
                       "decline":{"scope":"turn","permissions":{}}});
                }
                _ => return self.reject(method, rpc),
            }
            options = vec![
                json!({"id":"decline","label":"Decline"}),
                json!({"id":"accept","label":"Allow"}),
            ];
        }
        let text = details
            .into_iter()
            .filter(|x| !x.is_empty())
            .collect::<Vec<_>>()
            .join("\n");
        // Never let the UI authorize an action it cannot display in full.
        if text == self.launch.cwd || text.len() > 64 * 1024 {
            return self.reject(method, rpc);
        }
        let key = uuid();
        self.permissions.insert(
            key.clone(),
            Permission {
                rpc: rpc.clone(),
                choices,
                denied_tools,
                question: None,
            },
        );
        self.emit(
            json!({"type":"permission","permission":{"id":key,"text":text,"options":options}}),
        )
    }
}
