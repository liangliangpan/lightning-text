//! Native ACP model, mode and thinking controls. Re-validate permissions
//! after model changes because harnesses may reset their session config.
use super::*;

impl Acp {
    fn set(&mut self, k: &str, current: &V, options: Vec<String>, id: Option<&str>) {
        self.values.remove(k);
        self.ids.remove(k);
        if let Some(x) = current.as_str() {
            self.values.insert(k.into(), x.into());
            self.defaults.entry(k.into()).or_insert_with(|| x.into());
        }
        self.choices.insert(k.into(), options);
        if let Some(id) = id {
            self.ids.insert(k.into(), id.into());
        }
    }
    pub(super) fn value(&self, k: &str) -> &str {
        self.values.get(k).map(String::as_str).unwrap_or("")
    }
    fn choices(&self, k: &str) -> &[String] {
        self.choices.get(k).map_or(&[], Vec::as_slice)
    }
    // Option IDs and values belong to the agent. Recognize specific IDs only,
    // never guess from a translated name or forward arbitrary config keys.
    fn controls(config: &[V]) -> V {
        let mut out = json!({});
        for item in config {
            let id = s(&item["id"]);
            let key = match id {
                "context_size"
                | "context_window"
                | "model_context_window"
                | "contextSize"
                | "contextWindow" => "context",
                "auto_compact"
                | "auto_compaction"
                | "auto_compact_enabled"
                | "autoCompact"
                | "autoCompaction" => "compact",
                _ => continue,
            };
            if !matches!(
                s(&item["category"]),
                "" | "model_config" | "other" | "context"
            ) {
                continue;
            }
            let value = &item["currentValue"];
            if key == "compact" && item["type"] == "boolean" && value.is_boolean() {
                out[key] = json!({"id":id,"boolean":true,"value":value});
                continue;
            }
            if !matches!(s(&item["type"]), "" | "select") || !value.is_string() {
                continue;
            }
            let mut options = vec![];
            for group in arr(&item["options"]) {
                let rows = group["options"]
                    .as_array()
                    .map_or(std::slice::from_ref(group), Vec::as_slice);
                for row in rows {
                    let v = s(&row["value"]);
                    if (1..=256).contains(&v.len()) && options.len() < 128 {
                        options.push(json!({"value":v,"name":prefix(s(&row["name"]),128)}))
                    }
                }
            }
            if !options.is_empty() {
                out[key] = json!({"id":id,"value":value,"options":options})
            }
        }
        out
    }
    fn control_change(&self, key: &str, desired: &V) -> Res<Option<V>> {
        let setting = &self.controls[key];
        if desired.is_null() || desired == &setting["value"] {
            return Ok(None);
        }
        let mut change = json!({"configId":setting["id"],"value":desired});
        if setting["boolean"] == true && desired.is_boolean() {
            change["type"] = "boolean".into()
        } else if !arr(&setting["options"])
            .iter()
            .any(|x| &x["value"] == desired)
        {
            return Err(format!("The harness no longer offers the selected {key} option for this model. Refresh the catalog and start a new chat."));
        }
        Ok(Some(change))
    }
    fn configure(&mut self, r: &V) -> V {
        let mut labels = json!({});
        let models = &r["models"];
        if let Some(list) = models["availableModels"].as_array() {
            let mut keys = vec![];
            for m in list {
                if let Some(key) = m["modelId"].as_str() {
                    keys.push(key.to_owned());
                    if m["name"].is_string() {
                        labels[key] = m["name"].clone();
                    }
                }
            }
            self.set("model", &models["currentModelId"], keys, None)
        }
        let modes = &r["modes"];
        if let Some(list) = modes["availableModes"].as_array() {
            self.set(
                "mode",
                &modes["currentModeId"],
                list.iter()
                    .filter_map(|m| m["id"].as_str().map(str::to_owned))
                    .collect(),
                None,
            );
        }
        if let Some(config) = r["configOptions"].as_array() {
            self.controls = Self::controls(config);
            for (key, _) in self.ids.drain() {
                self.choices.remove(&key);
                self.values.remove(&key);
            }
            for item in config {
                let (Some(id), Some(groups)) = (item["id"].as_str(), item["options"].as_array())
                else {
                    continue;
                };
                let key = match item["category"].as_str().unwrap_or(id) {
                    x @ ("mode" | "model") => x,
                    "thought_level" | "reasoning_effort" | "effort" => "effort",
                    _ => continue,
                };
                let mut choices = vec![];
                for group in groups {
                    let nested = group["options"].as_array();
                    let prefix = if nested.is_some() {
                        group["name"].as_str().unwrap_or(s(&group["group"]))
                    } else {
                        ""
                    };
                    let rows = nested
                        .map(Vec::as_slice)
                        .unwrap_or_else(|| std::slice::from_ref(group));
                    for m in rows {
                        if let Some(token) = m["value"].as_str() {
                            choices.push(token.to_owned());
                            if key == "model" {
                                if let Some(name) = m["name"].as_str() {
                                    labels[token] = if prefix.is_empty() {
                                        json!(name)
                                    } else {
                                        json!(format!("{prefix} · {name}"))
                                    };
                                }
                            }
                        }
                    }
                }
                if key == "model" && choices.is_empty() && !self.choices(key).is_empty() {
                    continue;
                }
                self.set(key, &item["currentValue"], choices, Some(id));
            }
        }
        labels
    }
}

impl Client {
    // A disposable session can inspect model-specific choices without sending a prompt.
    pub(super) fn probe_model(&mut self) -> bool {
        let model = &self.launch.model;
        if self.h == Qoder
            || model.is_empty()
            || model == self.acp.value("model")
            || !self.acp.choices("model").contains(model)
        {
            return false;
        }
        if let Some(id) = self.acp.ids.get("model") {
            self.call(
                "session/set_config_option",
                json!({"sessionId":self.native,"configId":id,"value":model}),
            );
        } else {
            self.call(
                "session/set_model",
                json!({"sessionId":self.native,"modelId":model}),
            );
        }
        true
    }
    pub(super) fn has_models(&self) -> bool {
        !self.acp.choices("model").is_empty()
    }
    pub(super) fn configure(&mut self, r: &V) {
        if !["models", "modes", "configOptions"]
            .iter()
            .any(|k| r.get(k).is_some())
        {
            return;
        }
        let labels = self.acp.configure(r);
        if self.h == Pi {
            // pi-acp duplicates thought_level as legacy modes. These are not permissions.
            self.acp.values.remove("mode");
            self.acp.defaults.remove("mode");
            self.acp.choices.remove("mode");
            self.acp.ids.remove("mode");
        }
        let model = self.acp.value("model");
        let mut info = self.info.borrow_mut();
        if matches!(self.h, OpenCode | Claude | Pi)
            && !model.is_empty()
            && self.discovering
            && self.launch.model.is_empty()
        {
            info["preferredModel"] = json!(model);
        }
        let report = || self.emit(json!({"type":"state","capabilities":self.h.id()}));
        if !model.is_empty() && r["configOptions"].is_array() {
            if self.acp.controls.as_object().is_some_and(|o| !o.is_empty())
                || info["modelControls"].is_object()
            {
                info["modelControls"][model] = self.acp.controls.clone();
            }
            if self.h != Qoder {
                info["modelEfforts"][model] = json!(self.acp.choices("effort"));
                if self.discovering && !self.launch.model.is_empty() {
                    report();
                    return;
                }
            }
        }
        if self.h == Qoder && !model.is_empty() {
            let order = ["none", "low", "medium", "high", "xhigh", "max"];
            let mut offered = self
                .acp
                .choices("effort")
                .iter()
                .filter(|s| !s.is_empty())
                .map(String::as_str)
                .collect::<Vec<_>>();
            offered.sort_by_key(|x| order.iter().position(|v| v == x).unwrap_or(order.len()));
            info["modelEfforts"][model] = json!(offered);
            info["efforts"] = json!([]);
            if self.discovering {
                if !self.launch.model.is_empty() {
                    report();
                    return;
                }
                if info["qoderModelFlag"] == true {
                    info["preferredModel"] = json!(model);
                }
            }
        }
        if (self.discovering || self.h == Qoder)
            && !self.acp.choices("model").iter().any(|k| !k.is_empty())
        {
            if !model.is_empty() && self.launch.model.is_empty() {
                info["currentModel"] = json!(model);
            }
            if !self.acp.choices("mode").is_empty() {
                info["modes"] = json!(self.acp.choices("mode"))
            }
            return;
        }
        for (key, name) in [
            ("mode", "modes"),
            ("model", "models"),
            ("effort", "efforts"),
        ] {
            if self.h == Qoder && key == "effort" {
                continue;
            }
            if key == "model"
                && self.h.is_dsh()
                && self.launch.overrides["windowTokens"].is_number()
            {
                continue; // A per-chat patch may narrow the API-key catalog.
            }
            if let Some(choices) = self.acp.choices.get(key) {
                info[name] = json!(choices.iter().filter(|v| !v.is_empty()).collect::<Vec<_>>());
            } else if let Some(m) = info.as_object_mut() {
                m.remove(name);
            }
        }
        if !(self.h.is_dsh() && self.launch.overrides["windowTokens"].is_number())
            && labels.as_object().is_some_and(|m| !m.is_empty())
        {
            info["modelLabels"] = labels;
        }
        report();
    }
    fn desired(&self, key: &str) -> Res<Option<String>> {
        let mut v = s(&self.session[key]).to_owned();
        let choices = self.acp.choices(key);
        if key == "mode" {
            if unrestricted(&self.session) {
                if self.launch.full {
                    return Ok(None);
                }
                v = choices
                    .iter()
                    .find(|m| elevated(m))
                    .cloned()
                    .ok_or_else(|| {
                        format!(
                            "{} does not offer Full Access for this session.",
                            self.h.name()
                        )
                    })?;
            } else if elevated(&v) {
                return Err("Full Access is not allowed by the task policy.".into());
            } else if v.is_empty() && self.acp.defaults.get(key).is_some_and(|v| elevated(v)) {
                v = "default".into()
            }
        }
        if v.is_empty() {
            if let Some(d) = &self.desktop {
                if let Some(preferred) = &d.preferred {
                    if key == "model" {
                        v = preferred.clone();
                    }
                    if key == "effort" && self.acp.value("model") == preferred {
                        if let Some(e) = d.reasoning.as_ref().filter(|e| choices.contains(e)) {
                            v = e.clone()
                        }
                    }
                }
            }
        }
        if v.is_empty() {
            let Some(initial) = self.acp.defaults.get(key) else {
                return Ok(None);
            };
            if !choices.contains(&v) {
                v = initial.clone();
            }
            if !choices.contains(&v) {
                return Ok(None);
            }
        }
        if self.acp.values.get(key) == Some(&v) {
            return Ok(None);
        }
        if self.h == Qoder && key == "model" && !self.launch.model.is_empty() {
            return Err(
                "Qoder did not activate the requested model. Refresh models and try again.".into(),
            );
        }
        if !choices.contains(&v) {
            return Err(format!(
                "{} does not offer {key} ‘{v}’ for this session.",
                self.h.name()
            ));
        }
        Ok(Some(v))
    }
    pub(super) fn next_setting(&mut self) {
        while let Some(k) = self.acp.pending.pop_front() {
            if matches!(k, "context" | "compact") {
                let desired = &self.launch.overrides[k];
                if !desired.is_null()
                    && self.acp.value("model") != s(&self.launch.overrides["model"])
                {
                    return self.finish(
                        "error",
                        Some("The harness did not activate the selected model."),
                    );
                }
                match self.acp.control_change(k, desired) {
                    Ok(None) => continue,
                    Err(e) => return self.finish("error", Some(&e)),
                    Ok(Some(mut params)) => {
                        params["sessionId"] = json!(self.native);
                        self.call("session/set_config_option", params);
                        return;
                    }
                }
            }
            let v = match self.desired(k) {
                Ok(Some(v)) => v,
                Ok(None) => continue,
                Err(e) => return self.finish("error", Some(&e)),
            };
            self.acp.values.insert(k.into(), v.clone());
            if let Some(id) = self.acp.ids.get(k) {
                self.call(
                    "session/set_config_option",
                    json!({"sessionId":self.native,"configId":id,"value":v}),
                );
            } else {
                let mut opts = json!({"sessionId":self.native});
                opts[format!("{k}Id")] = json!(v);
                self.call(&format!("session/set_{k}"), opts);
            }
            return;
        }
        for k in ["context", "compact"] {
            if !self.launch.overrides[k].is_null()
                && self.launch.overrides[k] != self.acp.controls[k]["value"]
            {
                return self.finish(
                    "error",
                    Some(&format!(
                        "The harness did not confirm the requested {k} option."
                    )),
                );
            }
        }
        let wanted = s(&self.session["effort"]);
        if self.h == Qoder && !wanted.is_empty() && self.acp.value("effort") != wanted {
            return self.finish("error",Some(&format!("Qoder did not apply reasoning effort ‘{wanted}’. Refresh models and try again.")));
        }
        if !self.launch.full && unrestricted(&self.session) != elevated(self.acp.value("mode")) {
            return self.finish(
                "error",
                Some(&format!(
                    "{} did not apply the requested permissions.",
                    self.h.name()
                )),
            );
        }
        let Some(input) = self.prompt.take() else {
            return;
        };
        for k in ["model", "effort"] {
            let observed = self.acp.value(k);
            if s(&self.session[k]).is_empty() && (1..=256).contains(&observed.len()) {
                self.session[k] = json!(observed)
            }
        }
        let blocks = self.initial_blocks(input);
        self.prompting = true;
        self.prompt_acp(blocks);
    }
    pub(super) fn acp_update(&mut self, update: &V) {
        let kind = s(&update["sessionUpdate"]);
        if kind == "config_option_update" && self.h == Qoder {
            return self.configure(update);
        }
        // session/load can replay previous user and model messages before the first prompt.
        if !self.prompting {
            return;
        }
        match kind {
            "compaction_update" | "compaction_summary_chunk" => {
                if let Some(id) = update["compactionId"].as_str() {
                    match (kind, s(&update["status"])) {
                        ("compaction_summary_chunk", _) | (_, "in_progress") => {
                            self.compaction(id, true)
                        }
                        (_, "completed" | "failed" | "cancelled") => self.compaction(id, false),
                        _ => (),
                    }
                }
            }
            "agent_message_chunk" if update["content"]["type"] == "text" => {
                self.delta(
                    s(&update["content"]["text"]),
                    "assistant",
                    s(&update["messageId"]),
                );
            }
            "agent_thought_chunk" => self.progress("thinking", 0),
            "plan" => self.plan(&update["entries"]),
            "tool_call" | "tool_call_update" => {
                let key = s(&update["toolCallId"]);
                let label = update["title"].as_str().unwrap_or(s(&update["kind"]));
                let ended = matches!(
                    s(&update["status"]),
                    "failed" | "completed" | "cancelled" | "canceled"
                );
                if let Some(call) = self.trace.acp(key, label, update) {
                    self.emit(json!({"type":"toolCall","item":call}));
                }
                if !label.is_empty()
                    && self.tools.get(key).and_then(|t| t.lines().next()) != Some(label)
                {
                    self.progress("tool", 0);
                    self.tools.insert(key.into(), label.into());
                }
                if let Some(input) = update.get("rawInput") {
                    let title = update["title"]
                        .as_str()
                        .or_else(|| self.tools.get(key).map(String::as_str))
                        .unwrap_or("");
                    self.tools
                        .insert(key.into(), format!("{}\n{}", title, describe(input)));
                }
                if ended {
                    self.tools.remove(key);
                }
                if self.tools.is_empty() {
                    self.progress("working", 0)
                }
            }
            "usage_update" => self.usage(&update["used"], &update["size"]),
            "config_option_update" => self.configure(update),
            "current_mode_update" => {
                self.acp
                    .values
                    .insert("mode".into(), s(&update["currentModeId"]).into());
            }
            _ => {}
        }
    }
}
pub(super) fn describe(v: &V) -> String {
    match v {
        V::String(s) => s.to_owned(),
        V::Null => String::new(),
        _ => v.to_string(),
    }
}
#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn model_controls_only_accept_offered_typed_values() {
        let mut acp = Acp::default();
        acp.configure(&json!({"configOptions":[
            {"id":"context_size","category":"model_config","type":"select","currentValue":"200k","options":[{"options":[{"value":"200k"},{"value":"1m","name":"1M"}]}]},
            {"id":"auto_compact","category":"model_config","type":"boolean","currentValue":true},
            {"id":"context_window","category":"mode","type":"select","currentValue":"unsafe","options":[{"value":"unsafe"}]}
        ]}));
        assert_eq!(
            acp.control_change("compact", &json!(false)).unwrap(),
            Some(json!({"configId":"auto_compact","type":"boolean","value":false}))
        );
        assert_eq!(
            acp.control_change("context", &json!("1m")).unwrap(),
            Some(json!({"configId":"context_size","value":"1m"}))
        );
        assert!(acp.control_change("context", &json!("2m")).is_err());
        assert!(acp.control_change("compact", &json!("false")).is_err());
        acp.configure(&json!({"configOptions":[]}));
        assert!(acp.control_change("compact", &json!(true)).is_err());
    }
    #[test]
    fn group_labels_are_display_only_and_missing_capabilities_are_cleared() {
        let mut acp = Acp::default();
        let opts = json!({"configOptions":[
            {"id":"model-selector","category":"model","currentValue":"opaque",
                "options":[{"name":"Custom","options":[{"name":"Fast","value":"opaque"}]}]},
            {"id":"thought_level","currentValue":"low","options":[{"value":"low"},{"value":"high"}]},
            {"id":"mode","currentValue":"default","options":[{"value":"default"},{"value":"yolo"}]}
        ]});
        assert_eq!(acp.configure(&opts), json!({"opaque":"Custom · Fast"}));
        assert_eq!(acp.value("model"), "opaque");
        assert_eq!(acp.choices("effort"), ["low", "high"]);
        assert_eq!(acp.ids["model"], "model-selector");
        acp.configure(&json!({"configOptions":[{"id":"model-selector","category":"model","currentValue":"other","options":[{"value":"other"}]}]}));
        assert_eq!(acp.value("model"), "other");
        assert_eq!(acp.defaults["model"], "opaque");
        assert!(acp.choices("effort").is_empty());
        assert!(acp.choices("mode").is_empty());
    }
}
