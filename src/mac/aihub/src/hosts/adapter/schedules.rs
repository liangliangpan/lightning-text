//! Paseo 0.21 schedule RPCs. Build messages from accepted fields rather than
//! forwarding editor envelopes, routing identifiers or arbitrary session RPCs.
use super::*;

const CONFLICT: &str = "AI_SCHEDULE_CONFLICT";
const MISSING: &str = "AI_SCHEDULE_NOT_FOUND";
const CADENCE: &str = "AI_SCHEDULE_CADENCE";
const ZONE: &str = "AI_SCHEDULE_TIMEZONE";
const ENDED: &str = "AI_SCHEDULE_EXPIRED";
const TARGET: &str = "AI_SCHEDULE_TARGET";

fn cadence(input: &V) -> Res<V> {
    match text(&input["type"]) {
        "every" => {
            let n = input["everyMs"]
                .as_u64()
                .filter(|n| (60_000..=8_640_000_000_000_000).contains(n))
                .ok_or(CADENCE)?;
            Ok(json!({"type":"every","everyMs":n}))
        }
        "cron" => {
            let expr = required(&input["expression"]).map_err(|_| CADENCE)?;
            if expr.split_whitespace().count() != 5 {
                return Err(CADENCE.into());
            }
            let mut out = json!({"type":"cron","expression":expr});
            if let Some(zone) = input.get("timezone") {
                out["timezone"] = required(zone).map_err(|_| ZONE)?.trim().into();
            }
            Ok(out)
        }
        _ => Err(CADENCE.into()),
    }
}

fn new_agent(input: &V, patch: bool) -> Res<V> {
    let fields = input.as_object().ok_or(INVALID)?;
    if !patch {
        required(&input["cwd"])?;
        required(&input["provider"])?;
    }
    let mut out = json!({});
    for (key, value) in fields {
        match key.as_str() {
            "provider" | "cwd" => out[key] = required(value)?.trim().into(),
            "modeId" | "model" | "thinkingOptionId" => {
                out[key] = if patch && value.is_null() {
                    V::Null
                } else {
                    required(value)?.trim().into()
                };
            }
            "archiveOnFinish" => out[key] = value.as_bool().ok_or(INVALID)?.into(),
            "isolation" => {
                if !matches!(text(value), "local" | "worktree") {
                    return Err(INVALID.into());
                }
                out[key] = value.clone();
            }
            "title" if !patch && (value.is_null() || required(value).is_ok()) => {
                out[key] = value.clone()
            }
            "systemPrompt" if !patch && value.is_string() => out[key] = value.clone(),
            // Preserve pre-existing advanced host settings on update. The
            // desktop doesn't offer arbitrary MCP commands or provider flags.
            "mcpServers" | "providerOptions" | "featureValues"
                if value.as_object().is_some_and(|v| v.is_empty()) => {}
            "mcpServers" | "providerOptions" | "featureValues" | "title" | "systemPrompt" => {
                return Err(UNSUPPORTED.into())
            }
            _ => {}
        }
    }
    if patch && out.as_object().is_none_or(|v| v.is_empty()) {
        return Err(INVALID.into());
    }
    Ok(out)
}

fn target(input: &V) -> Res<V> {
    match text(&input["type"]) {
        kind @ ("agent" | "self") => {
            let id = required(&input["agentId"]).map_err(|_| TARGET)?;
            if id.len() != 36 || Uuid::parse_str(id).is_err() {
                return Err(TARGET.into());
            }
            Ok(json!({"type":kind,"agentId":id}))
        }
        "new-agent" => Ok(json!({"type":"new-agent","config":new_agent(&input["config"],false)?})),
        _ => Err(TARGET.into()),
    }
}

fn message(op: &str, o: &V) -> Res<V> {
    if !matches!(
        op,
        "list" | "inspect" | "logs" | "pause" | "resume" | "delete" | "create" | "update"
    ) {
        return Err(UNSUPPORTED.into());
    }
    let mut msg = json!({"type":format!("schedule/{op}")});
    if !matches!(op, "list" | "create") {
        let id = required(&o["scheduleId"])?;
        if !id
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_'))
        {
            return Err(INVALID.into());
        }
        msg["scheduleId"] = id.into();
    }
    let patch = op == "update";
    if !patch && op != "create" {
        return Ok(msg);
    }
    if patch {
        if o.get("target").is_some() || o.get("runOnCreate").is_some() {
            return Err(UNSUPPORTED.into());
        }
        if let Some(config) = o.get("newAgentConfig") {
            msg["newAgentConfig"] = new_agent(config, true)?;
        }
    } else {
        msg["target"] = target(&o["target"])?;
        // The official daemon otherwise fires interval schedules immediately.
        msg["runOnCreate"] = match o.get("runOnCreate") {
            None => false,
            Some(v) => v.as_bool().ok_or(INVALID)?,
        }
        .into();
    }
    if !patch || o.get("prompt").is_some() {
        msg["prompt"] = required(&o["prompt"])?.into();
    }
    if !patch || o.get("cadence").is_some() {
        msg["cadence"] = cadence(&o["cadence"])?;
    }
    for key in ["name", "maxRuns", "expiresAt"] {
        let Some(value) = o.get(key) else { continue };
        let valid = match key {
            "name" => value.is_string(),
            "maxRuns" => value.as_u64().is_some_and(|n| n > 0 && n < 1 << 53),
            _ if value.is_null() && patch => true,
            _ => {
                let expires = OffsetDateTime::parse(text(value), &Rfc3339).map_err(|_| INVALID)?;
                if expires <= OffsetDateTime::now_utc() {
                    return Err(ENDED.into());
                }
                true
            }
        };
        if !(valid || patch && value.is_null()) {
            return Err(INVALID.into());
        }
        msg[key] = value.clone();
    }
    if patch && msg.as_object().is_none_or(|m| m.len() == 2) {
        return Err(INVALID.into());
    }
    Ok(msg)
}

fn error(e: String) -> String {
    let lower = e.to_ascii_lowercase();
    if lower.contains("schedule not found") {
        MISSING.into()
    } else if lower.contains("already completed") {
        ENDED.into()
    } else if lower.contains("already running") {
        "AI_BUSY".into()
    } else if lower.contains("only valid for new-agent") {
        TARGET.into()
    } else if lower.contains("cron time zone") {
        ZONE.into()
    } else if lower.contains("invalid cron") || lower.contains("cron expression") {
        CADENCE.into()
    } else if lower.contains("unsupported")
        || lower.contains("not supported")
        || lower.contains("unknown request")
    {
        UNSUPPORTED.into()
    } else {
        e
    }
}

impl Adapter {
    pub(super) async fn schedule(&self, o: &V) -> Res<V> {
        // 0.21.5 does not advertise a schedules feature in server_info.
        if self.features["schedules"] == false {
            return Err(UNSUPPORTED.into());
        }
        let op = text(&o["op"]);
        let mut msg = message(op, o)?;
        let write = !matches!(op, "list" | "inspect" | "logs");
        let _guard = if write {
            Some(self.schedule_write.lock().await)
        } else {
            None
        };
        if write && op != "create" {
            if let Some(value) = o.get("expectedUpdatedAt") {
                let stamp = required(value)?;
                if self.features["scheduleRevision"] == true {
                    // Hosts with this extension atomically compare before
                    // updating. The 0.21 daemon only supports a preflight.
                    msg["expectedUpdatedAt"] = stamp.into();
                } else {
                    let current = self
                        .client
                        .rpc(json!({"type":"schedule/inspect","scheduleId":msg["scheduleId"]}))
                        .await
                        .map_err(error)?;
                    if current["schedule"]["id"] != msg["scheduleId"]
                        || current["schedule"]["updatedAt"] != stamp
                    {
                        return Err(CONFLICT.into());
                    }
                }
            }
        }
        let payload = self.client.rpc(msg).await.map_err(error)?;
        let valid = match op {
            "list" => payload["schedules"].is_array(),
            "logs" => payload["runs"].is_array(),
            "delete" => payload["scheduleId"] == o["scheduleId"],
            "create" => required(&payload["schedule"]["id"]).is_ok(),
            _ => payload["schedule"]["id"] == o["scheduleId"],
        };
        if !valid {
            return Err(PROTOCOL.into());
        }
        if write {
            self.client.emit(json!({"type":"schedules"}));
        }
        Ok(payload)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::hosts::Inner;
    use std::rc::Rc;

    #[test]
    fn wire_only_contains_schedule_fields() {
        let opts = json!({"type":"schedule/run-once","op":"create","requestId":"other","_host":"private",
            "name":"Test","prompt":"Check","cadence":{"type":"every","everyMs":31_536_000_000_i64,"_host":"private"},
            "target":{"type":"new-agent","config":{"provider":"codex","cwd":"/tmp","isolation":"local","password":"private"}}});
        let wire = message("create", &opts).unwrap();
        assert_eq!(wire["type"], "schedule/create");
        assert_eq!(wire["runOnCreate"], false);
        assert!(wire.get("requestId").is_none());
        assert!(!wire.to_string().contains("private"));
        assert_eq!(message("run-once", &opts), Err(UNSUPPORTED.into()));
        let mut other = opts.clone();
        other["target"]["config"]["mcpServers"] = json!({"server":{}});
        assert_eq!(message("create", &other), Err(UNSUPPORTED.into()));
        assert_eq!(
            message(
                "update",
                &json!({"scheduleId":"x","newAgentConfig":{"modeId":null},"expiresAt":null})
            )
            .unwrap(),
            json!({"type":"schedule/update","scheduleId":"x","newAgentConfig":{"modeId":null},"expiresAt":null})
        );
    }

    #[test]
    fn errors_match_local_schedule_codes() {
        assert_eq!(error("Schedule not found: abc".into()), MISSING);
        assert_eq!(error("Schedule abc is already completed".into()), ENDED);
        assert_eq!(error("Schedule abc is already running".into()), "AI_BUSY");
        assert_eq!(error("Invalid cron time zone: Example".into()), ZONE);
        assert_eq!(error("Invalid cron minute field".into()), CADENCE);
        assert_eq!(
            error("Unsupported by LightningText AI Hub".into()),
            UNSUPPORTED
        );
        assert_eq!(error("AI_SCHEDULE_CONFLICT".into()), CONFLICT);
        assert_eq!(
            message(
                "update",
                &json!({"scheduleId":"a","expiresAt":"2000-01-01T00:00:00Z"})
            ),
            Err(ENDED.into())
        );
        assert_eq!(
            message(
                "update",
                &json!({"scheduleId":"a","cadence":{"type":"every","everyMs":10}})
            ),
            Err(CADENCE.into())
        );
    }

    #[tokio::test(flavor = "current_thread")]
    async fn stale_edits_never_apply_on_either_revision_protocol() {
        for revision in [false, true] {
            let (outgoing, mut wire) = tokio::sync::mpsc::channel(2);
            let client = Client(Rc::new(Inner {
                id: "test".into(),
                info: json!({"features":{"scheduleRevision":revision}}),
                outgoing,
                replies: Default::default(),
            }));
            let adapter = Adapter::new(client.clone());
            let send = adapter.request(
                "schedule",
                json!({"op":"delete","scheduleId":"abc","expectedUpdatedAt":"older"}),
            );
            let server = async {
                let q = wire.recv().await.unwrap();
                if revision {
                    assert_eq!(q["type"], "schedule/delete");
                    assert_eq!(q["expectedUpdatedAt"], "older");
                    client.receive(
                        &adapter,
                        json!({"type":"schedule/delete/response","payload":{
                        "error":CONFLICT,"requestId":q["requestId"]}}),
                    );
                } else {
                    assert_eq!(q["type"], "schedule/inspect");
                    assert!(q.get("expectedUpdatedAt").is_none());
                    client.receive(
                        &adapter,
                        json!({"type":"schedule/inspect/response","payload":{
                        "schedule":{"id":"abc","updatedAt":"newer"},"requestId":q["requestId"]}}),
                    );
                }
            };
            let (result, _) = tokio::join!(send, server);
            assert_eq!(result, Err(CONFLICT.into()));
            assert!(wire.try_recv().is_err());
        }
    }
}
