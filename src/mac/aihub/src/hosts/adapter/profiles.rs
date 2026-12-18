//! Mobile profile IDs are opaque. Preserve remote-only fields and send only
//! the profile patch, never write back unrelated daemon preferences.
use super::*;
use sha2::{Digest, Sha256};

const PROFILE_CHANGED: &str = "AI_HOST_PROFILE_CHANGED";

fn revision(profile: &V) -> String {
    let hash = Sha256::digest(profile.to_string().as_bytes());
    format!("{:016x}", u64::from_be_bytes(hash[..8].try_into().unwrap()))
}

// The daemon stores profiles as one array, without a compare-and-swap RPC.
// Check the freshly fetched record against the one the editor actually saw.
fn profile_index(list: &[V], id: &str, o: &V) -> Res<usize> {
    let mut indices = list.iter().enumerate().filter(|(_, p)| p["id"] == id);
    let (index, profile) = indices.next().ok_or(PROFILE_CHANGED)?;
    if indices.next().is_some()
        || o["profileRevision"]
            .as_str()
            .is_some_and(|v| v != revision(profile))
    {
        return Err(PROFILE_CHANGED.into());
    }
    Ok(index)
}

fn profile_row(p: &V, providers: &[V]) -> V {
    let available = providers.iter().any(|v| {
        v["id"] == p["provider"]
            && v["available"] == true
            && [("model", "models"), ("modeId", "modes")]
                .iter()
                .all(|(key, choices)| {
                    text(&p[*key]).is_empty() || values(&v[*choices]).contains(&p[*key])
                })
    });
    json!({"id":p["id"],"profileRevision":revision(p),"name":p["name"],"provider":p["provider"],"description":text(&p["notes"]),
        "prompt":text(&p["systemPrompt"]),"profileMode":text(&p["modeId"]),"model":text(&p["model"]),
        "effort":text(&p["thinkingOptionId"]),"enabled":true,"access":"read-only",
        "available":available})
}

fn patch_profile(list: &mut Vec<V>, delete: bool, o: &V) -> Res<String> {
    let id = text(&o["id"]);
    let i = if id.is_empty() {
        if delete {
            return Err(INVALID.into());
        }
        list.push(json!({"id":uuid()}));
        list.len() - 1
    } else {
        profile_index(list, id, o)?
    };
    if delete {
        list.remove(i);
        return Ok(id.into());
    }
    if o["enabled"] == false {
        return Err(UNSUPPORTED.into());
    }
    let p = &mut list[i];
    let provider = required(&o["provider"])?;
    if p["provider"] != provider {
        if let Some(map) = p.as_object_mut() {
            map.remove("options");
            map.remove("featureValues");
        }
    }
    p["name"] = required(&o["name"])?.trim().into();
    p["provider"] = provider.into();
    for (source, dest) in [
        ("description", "notes"),
        ("prompt", "systemPrompt"),
        ("profileMode", "modeId"),
        ("model", "model"),
        ("effort", "thinkingOptionId"),
    ] {
        if let Some(value) = o[source].as_str() {
            if value.is_empty() {
                p.as_object_mut().ok_or(PROTOCOL)?.remove(dest);
            } else {
                p[dest] = value.into();
            }
        }
    }
    Ok(text(&p["id"]).into())
}

impl Adapter {
    async fn get_profiles(&self) -> Res<Vec<V>> {
        if self.features["agentProfiles"] != true {
            return Err(UNSUPPORTED.into());
        }
        let mut r = self
            .client
            .rpc(json!({"type":"get_daemon_config_request"}))
            .await?;
        if !r["config"].is_object() {
            return Err(PROTOCOL.into());
        }
        match r["config"]["agentProfiles"].take() {
            V::Array(list) => Ok(list),
            V::Null => Ok(Vec::new()),
            _ => Err(PROTOCOL.into()),
        }
    }
    pub(super) async fn profiles(&self, action: &str, o: &V) -> Res<V> {
        if action == "agentList" {
            if self.features["agentProfiles"] != true {
                return Ok(json!({"agents":[],"limits":{}}));
            }
            self.load().await?;
            let list = self.get_profiles().await?;
            let mut c = self.cache.borrow_mut();
            c.profile_providers = list
                .iter()
                .filter_map(|p| p["provider"].as_str().map(String::from))
                .collect();
            let agents: Vec<_> = list.iter().map(|p| profile_row(p, &c.providers)).collect();
            return Ok(json!({"agents":agents,"limits":{}}));
        }
        let _lock = self.profile_write.lock().await;
        let mut list = self.get_profiles().await?;
        let id = patch_profile(&mut list, action == "agentDelete", o)?;
        self.client
            .rpc(json!({"type":"set_daemon_config_request","config":{"agentProfiles":list}}))
            .await?;
        self.client.emit(json!({"type":"agents"}));
        Ok(json!({"id":id}))
    }

    pub(super) async fn create(&self, o: &V) -> Res<V> {
        if !values(&o["agents"]).is_empty() || !values(&o["temporary"]).is_empty() {
            return Err(UNSUPPORTED.into());
        }
        let cwd = required(&o["cwd"])?;
        let provider = required(&o["provider"])?;
        let draft = if o.get("draft").is_none() {
            String::new()
        } else {
            crate::workspace::content(&o, "draft")?
        };
        self.load().await?;
        let profile = if !o["leadAgent"].is_null() || !o["profileRevision"].is_null() {
            let id = required(&o["leadAgent"]).map_err(|_| PROFILE_CHANGED)?;
            let mut profiles = self.get_profiles().await?;
            let index = profile_index(&profiles, id, o)?;
            let p = profiles.swap_remove(index);
            if p["provider"] != provider {
                return Err(PROFILE_CHANGED.into());
            }
            p
        } else {
            V::Null
        };
        let mut config = json!({"cwd":cwd,"provider":provider});
        for (source, target) in [
            ("title", "title"),
            ("model", "model"),
            ("effort", "thinkingOptionId"),
            ("mode", "modeId"),
        ] {
            if let Some(s) = o[source]
                .as_str()
                .filter(|s| source != "mode" || !s.trim().is_empty())
                .or(profile[target].as_str())
                .filter(|s| !s.trim().is_empty())
            {
                config[target] = s.into()
            }
        }
        if config["modeId"].is_null() && o["mode"].is_null() {
            let cache = self.cache.borrow();
            if let Some(mode) = cache
                .providers
                .iter()
                .find(|p| p["id"] == provider)
                .and_then(|p| p["fullAccessMode"].as_str())
            {
                config["modeId"] = mode.into();
            }
        }
        if let Some(prompt) = profile["systemPrompt"].as_str() {
            config["systemPrompt"] = prompt.into()
        }
        if let Some(options) = profile.get("options").or(profile.get("featureValues")) {
            if options.is_object() {
                config["providerOptions"] = options.clone()
            }
        }
        let mut req = json!({"type":if self.features["agentRequestReceipts"]==true {"agent.create.request"}else{"create_agent_request"},
            "idempotencyKey":uuid(),"config":config});
        {
            let c = self.cache.borrow();
            if let Ok(group) = required(&o["groupId"]) {
                if !c.groups.get(group).is_some_and(|g| g["cwd"] == cwd) {
                    return Err(INVALID.into());
                }
                req["workspaceId"] = group.into();
            } else if let Some(group) = c.groups.values().find(|g| g["cwd"] == cwd) {
                req["workspaceId"] = group["id"].clone();
            }
        }
        let reply = self.client.rpc(req).await?;
        let agent = &reply["agent"];
        let id = required(&agent["id"])?;
        {
            let mut c = self.cache.borrow_mut();
            c.snapshot(agent);
            if !draft.is_empty() {
                c.drafts.insert(id.to_owned(), draft);
            }
            if let Some(s) = c.sessions.get_mut(id) {
                s["profileName"] = text(&profile["name"]).into();
            }
        }
        self.changed();
        // Return before subscribing. A failed send must leave the remote
        // session in the UI so retrying does not create a duplicate.
        Ok(self.cache.borrow().sessions[id].clone())
    }

    async fn apply_config(&self, id: &str, o: &V, explicit: bool) -> Res<()> {
        let mut config = json!({});
        let provider = {
            let c = self.cache.borrow();
            let row = c.sessions.get(id).ok_or("AI_NOT_FOUND")?;
            for (key, field) in [
                ("model", "modelId"),
                ("effort", "thinkingOptionId"),
                ("mode", "modeId"),
            ] {
                if let Some(value) = o[key].as_str() {
                    if (explicit || !value.is_empty()) && row[key] != value {
                        config[field] = if value.is_empty() && key != "mode" {
                            V::Null
                        } else {
                            value.into()
                        };
                    }
                }
            }
            row["provider"].clone()
        };
        if config.as_object().is_none_or(|c| c.is_empty()) {
            return Ok(());
        }
        if self.features["agentConfigApply"] == true {
            self.client
                .rpc(
                    json!({"type":"agent.config.apply.request","agentId":id,"config":config,
                "expectedProvider":provider}),
                )
                .await?;
        } else {
            for (name, key) in [
                ("model", "modelId"),
                ("mode", "modeId"),
                ("thinking", "thinkingOptionId"),
            ] {
                if let Some(value) = config.get(key) {
                    let mut req = json!({"type":format!("set_agent_{name}_request"),"agentId":id,"expectedProvider":provider});
                    req[key] = value.clone();
                    self.client.rpc(req).await?;
                }
            }
        }
        if let Some(row) = self.cache.borrow_mut().sessions.get_mut(id) {
            for key in ["model", "mode", "effort"] {
                if let Some(v) = o[key].as_str().filter(|v| explicit || !v.is_empty()) {
                    row[key] = v.into();
                }
            }
        }
        Ok(())
    }

    pub(super) async fn session_action(&self, action: &str, id: &str, o: &V) -> Res<V> {
        if action == "cancel" {
            self.client
                .rpc(json!({"type":"cancel_agent_request","agentId":id}))
                .await?;
            return Ok(json!({}));
        }
        let _guard = self.changes.lock().await;
        if !self.cache.borrow().sessions.contains_key(id) {
            return Err("AI_NOT_FOUND".into());
        }
        let rpc = |kind: &str| self.client.rpc(json!({"type":kind,"agentId":id}));
        match action {
            "delete" => {
                rpc("delete_agent_request").await?;
                self.cache.borrow_mut().remove(id);
            }
            "markRead" => {
                if self.cache.borrow().sessions[id]["unread"] == o["through"] {
                    rpc("clear_agent_attention").await?;
                    if let Some(row) = self.cache.borrow_mut().sessions.get_mut(id) {
                        if row["unread"] == o["through"] {
                            row["unread"] = 0.into();
                        }
                    }
                }
            }
            "send" => {
                if !values(&o["images"]).is_empty() || !values(&o["attachments"]).is_empty() {
                    return Err(UNSUPPORTED.into());
                }
                let mut req = json!({"type":"send_agent_message_request","agentId":id,"text":required(&o["text"])?,"messageId":uuid()});
                if o["steer"] == true {
                    req["activeTurnBehavior"] = "steer".into();
                } else {
                    self.apply_config(id, o, false).await?;
                }
                self.subscribe(id).await?;
                let result = self.client.rpc(req).await?;
                if result["accepted"] != true {
                    return Err(PROTOCOL.into());
                }
                self.cache.borrow_mut().drafts.remove(id);
            }
            "update" => {
                if o.get("groupId").is_some() {
                    return Err(UNSUPPORTED.into());
                }
                if let Some(title) = o.get("title") {
                    self.client.rpc(json!({"type":"update_agent_request","agentId":id,"name":required(title)?})).await?;
                }
                self.apply_config(id, o, true).await?;
                if let Some(archive) = o["archived"].as_bool() {
                    rpc(if archive {
                        "archive_agent_request"
                    } else {
                        "refresh_agent_request"
                    })
                    .await?;
                }
                if let Some(row) = self.cache.borrow_mut().sessions.get_mut(id) {
                    for key in ["title", "pinned", "archived"] {
                        if let Some(v) = o.get(key) {
                            row[key] = v.clone();
                        }
                    }
                }
                if let Some(draft) = o["draft"].as_str() {
                    let mut c = self.cache.borrow_mut();
                    if draft.is_empty() {
                        c.drafts.remove(id);
                    } else {
                        c.drafts.insert(id.into(), draft.into());
                    }
                    return Ok(json!({}));
                }
            }
            _ => return Err(UNSUPPORTED.into()),
        }
        self.changed();
        Ok(json!({}))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn stale_or_ambiguous_profiles_cannot_be_applied() {
        let mut list = vec![json!({"id":"p","provider":"codex","name":"Role","model":"small"})];
        let mut edit = profile_row(&list[0], &[]);
        let copy = list[0].clone();
        list.push(copy);
        assert_eq!(
            profile_index(&list, "p", &edit),
            Err(PROFILE_CHANGED.into())
        );
        list.pop();
        list[0]["model"] = "large".into();
        assert_eq!(
            patch_profile(&mut list, true, &edit),
            Err(PROFILE_CHANGED.into())
        );
        edit["name"] = "stale".into();
        assert_eq!(
            patch_profile(&mut list, false, &edit),
            Err(PROFILE_CHANGED.into())
        );
        assert_eq!(list[0]["name"], "Role");
        assert_eq!(list[0]["model"], "large");
        assert_eq!(
            profile_row(
                &list[0],
                &[json!({"id":"codex","available":true,"models":["small"]})]
            )["available"],
            false
        );
    }
    #[test]
    fn editing_mobile_profile_preserves_identity_and_options() {
        let mut profiles = vec![
            json!({"id":"phone-1","name":"A","provider":"codex","model":"old","icon":"star",
            "options":{"policy":"safe"},"notes":"original"}),
        ];
        let o =
            json!({"id":"phone-1","name":"Updated","model":"","provider":"codex","prompt":"hello"});
        assert_eq!(patch_profile(&mut profiles, false, &o).unwrap(), "phone-1");
        let p = &profiles[0];
        assert!(p.get("model").is_none());
        assert_eq!(p["icon"], "star");
        assert_eq!(p["notes"], "original");
        assert_eq!(p["options"]["policy"], "safe");
        assert_eq!(
            profile_row(p, &[json!({"id":"codex","available":true})])["prompt"],
            "hello"
        );
        assert!(patch_profile(&mut profiles, true, &json!({"id":"stale"})).is_err());
        assert_eq!(profiles.len(), 1);
        patch_profile(&mut profiles, true, &o).unwrap();
        assert!(profiles.is_empty());
    }
}
