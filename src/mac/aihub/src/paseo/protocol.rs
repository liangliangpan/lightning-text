//! Narrow Paseo 0.21 session adapter. Never proxy arbitrary workspace actions or SQL
//! from the wire, and recheck directory/mode when forwarding live local events.
use super::Share;
use crate::{
    with_hub,
    workspace::{Workspace, ELEVATED_MODES},
    Res, V,
};
use rusqlite::params;
use serde_json::json;
use std::collections::{BTreeMap, HashMap, HashSet};
use time::{format_description::well_known::Rfc3339, OffsetDateTime};

const PAD: &str = "lightningtext-scratchpad";
// The only remotely loadable contribution is compiled into this signed helper.
// No runtime package installation, filesystem imports or general RPC proxy.
const PAD_BUNDLE: &str = concat!(
    "(function(require){\n",
    include_str!("../../../../../plugins/aihub/scratch-core.js"),
    include_str!("../../vendor/picker-sha256.js"),
    "const pickerPage=String.raw`",
    include_str!("../../scratch-picker.html"),
    "`;\n",
    include_str!("../../scratch-mobile.js"),
    "\n})"
);
// Paseo 0.21 binary plug-in input (0x22). Only the phone-to-paired-Mac
// hop may follow the selected note target. An inter-Hub block terminates
// on the primary. Both paths use existing quota, book and digest checks.
pub(super) fn pad_block(bytes: &[u8], full: bool) -> Option<V> {
    use base64::{engine::general_purpose::STANDARD, Engine};
    let [0x22, n, rest @ ..] = bytes else {
        return None;
    };
    let n = usize::from(*n);
    if n == 0 {
        return None;
    }
    let id = std::str::from_utf8(rest.get(..n)?).ok()?;
    let len = u16::from_be_bytes(rest.get(n..n + 2)?.try_into().ok()?) as usize;
    let rest = rest.get(n + 2..)?;
    let head: V = serde_json::from_slice(rest.get(..len)?).ok()?;
    let body = rest.get(len..)?;
    let store = head["method"] == "storeBlock";
    let input = (|| {
        if !full || head["pluginId"] != PAD || (!store && head["method"] != "upload") {
            return None;
        }
        // An ASCII book UUID, SHA-256 and decimal offset followed by raw bytes.
        let mut parts = body.splitn(4, |&b| b == b'\n');
        let book = std::str::from_utf8(parts.next()?).ok()?;
        let digest = std::str::from_utf8(parts.next()?).ok()?;
        let pos = std::str::from_utf8(parts.next()?).ok()?;
        let block = parts.next()?;
        if book.len() != 36
            || digest.len() != 64
            || pos.len() > 10
            || !(1..=262144).contains(&block.len())
        {
            return None;
        }
        let offset = pos.parse::<u32>().ok()?;
        Some(
            json!({"op":"filePut","book":book,"digest":digest,"offset":offset,"data":STANDARD.encode(block)}),
        )
    })();
    if store && input.is_some() {
        return Some(
            json!({"type":"session","message":{"type":"lightningtext_scratchpad_request",
            "requestId":id,"input":input}}),
        );
    }
    // Invalid requests still receive a correlated error, never an arbitrary op.
    Some(
        json!({"type":"session","message":{"type":"plugin.rpc.invoke.request",
        "pluginId":PAD,"method":"scratchpad","requestId":id,"input":input}}),
    )
}

// Use the same binary frame when forwarding to a capable primary. Never
// forward a mobile routing request to another mobile routing handler.
pub(crate) fn host_block(m: &V) -> Option<Vec<u8>> {
    use base64::{engine::general_purpose::STANDARD, Engine};
    let input = &m["input"];
    if m["type"] != "lightningtext_scratchpad_request" || input["op"] != "filePut" {
        return None;
    }
    let id = m["requestId"].as_str()?;
    let book = input["book"].as_str()?;
    let digest = input["digest"].as_str()?;
    let offset = input["offset"].as_u64()?;
    let data = input["data"].as_str()?;
    if data.len() > 349528
        || book.len() != 36
        || digest.len() != 64
        || digest.contains('\n')
        || book.contains('\n')
    {
        return None;
    }
    let head = br#"{"pluginId":"lightningtext-scratchpad","method":"storeBlock"}"#;
    let mut out = Vec::with_capacity(240 + data.len() * 3 / 4);
    out.extend_from_slice(&[0x22, id.len().try_into().ok()?]);
    out.extend_from_slice(id.as_bytes());
    out.extend_from_slice(&(head.len() as u16).to_be_bytes());
    out.extend_from_slice(head);
    out.extend_from_slice(format!("{book}\n{digest}\n{offset}\n").as_bytes());
    STANDARD.decode_vec(data, &mut out).ok()?;
    Some(out)
}

fn catalog(m: &V) -> V {
    use sha2::{Digest, Sha256};
    let digest: String = Sha256::digest(PAD_BUNDLE.as_bytes())
        .iter()
        .map(|b| format!("{b:02x}"))
        .collect();
    // Paseo treats a missing range as <0.8.0 and silently skips the
    // execution prompt. Keep it on cache hits as well as full responses.
    let mut item = json!({"id":PAD,"clientBundleHash":digest,
        "requirements":{"paseo":">=0.21.5"}});
    if !array(&m["cachedClientBundles"])
        .iter()
        .any(|v| v["id"] == PAD && v["clientBundleHash"] == digest)
    {
        item["clientBundle"] = PAD_BUNDLE.into();
    }
    message("plugin.catalog.get.response", json!({"plugins":[item]}))
}
const DENY: &str = "Access to this session is disabled";
const UNSUPPORTED: &str = "Unsupported by LightningText AI Hub";
fn text(v: &V) -> &str {
    v.as_str().unwrap_or("")
}
fn array(v: &V) -> &[V] {
    v.as_array().map_or(&[], Vec::as_slice)
}
fn date(v: &V) -> String {
    let dt = v
        .as_f64()
        .and_then(|s| OffsetDateTime::from_unix_timestamp_nanos((s * 1e9) as i128).ok())
        .unwrap_or_else(OffsetDateTime::now_utc);
    dt.format(&Rfc3339).unwrap_or_default()
}
fn now() -> String {
    date(&V::Null)
}
fn message(name: &str, payload: V) -> V {
    json!({"type":"session","message":{"type":name,"payload":payload}})
}
fn usage(row: &V) -> Option<V> {
    let used = row["used"].as_u64()?;
    let size = row["size"].as_u64().filter(|&n| n > 0)?;
    Some(json!({"contextWindowUsedTokens":used,"contextWindowMaxTokens":size}))
}
fn item(row: &V) -> V {
    let role = match text(&row["role"]) {
        "user" => "user_message",
        "summary" | "reasoning" | "thinking" => "reasoning",
        _ => "assistant_message",
    };
    if row["role"] == "tool" {
        use crate::providers::tool_trace;
        return row
            .get("tool")
            .cloned()
            .or_else(|| tool_trace::decode(row))
            .unwrap_or_else(|| tool_trace::legacy(row));
    }
    json!({"type":role,"text":row["text"],"messageId":row["seq"].to_string()})
}

// Official projected timelines replace a tool in its original position. Its
// source ranges can be disjoint and seqEnd need not be monotonically increasing.
fn project(entries: Vec<V>, limit: usize, after: bool) -> Vec<V> {
    let mut calls = HashMap::<String, usize>::new();
    let mut out: Vec<V> = Vec::with_capacity(entries.len());
    for mut entry in entries {
        if entry["item"]["type"] == "tool_call" {
            let id = text(&entry["item"]["callId"]);
            if let Some(&i) = calls.get(id) {
                let prior = &mut out[i];
                prior["item"] = entry["item"].take();
                prior["seqEnd"] = entry["seqEnd"].take();
                prior["collapsed"] = json!(["tool_lifecycle"]);
                let ranges = prior["sourceSeqRanges"].as_array_mut().unwrap();
                let next = entry["sourceSeqRanges"][0].take();
                if let Some(last) = ranges.last_mut().filter(|v| {
                    v["endSeq"].as_i64().unwrap_or(0) + 1 == next["startSeq"].as_i64().unwrap_or(0)
                }) {
                    last["endSeq"] = next["endSeq"].clone();
                } else {
                    ranges.push(next);
                }
                continue;
            }
            calls.insert(id.to_owned(), out.len());
        }
        out.push(entry);
    }
    // A page boundary may not cut through overlapping call lifecycles.
    // Entries are in first-seen order; each component spans a contiguous
    // interval, even when tools finish in reverse order.
    if out.len() > limit {
        let boundary = if after { limit - 1 } else { out.len() - limit };
        let mut start = 0;
        let mut end = 0;
        for i in 0..out.len() {
            let entry = &out[i];
            if entry["seqStart"].as_i64().unwrap_or_default() > end {
                if i > boundary {
                    if after {
                        out.truncate(i);
                    }
                    break;
                }
                start = i;
            }
            end = end.max(entry["seqEnd"].as_i64().unwrap_or_default());
        }
        if !after {
            out.drain(..start);
        }
    }
    out
}
fn permission(p: &V, provider: &V) -> V {
    if p["kind"] == "question" {
        let questions:Vec<_>=array(&p["fields"]).iter().map(|f|{
            let options:Vec<_>=array(&f["options"]).iter().map(|o|json!({"label":o["label"],"description":text(&o["detail"])})).collect();
            json!({"id":f["id"],"question":f["text"],"header":f["title"],"options":options,"multiSelect":f["type"]=="array"})
        }).collect();
        return json!({"id":p["id"],"provider":provider,"name":"AskUserQuestion","kind":"question","title":p["text"],"input":{"questions":questions}});
    }
    let actions: Vec<_> = array(&p["options"])
        .iter()
        .filter_map(|a| {
            let behavior = match (text(&a["behavior"]), text(&a["id"])) {
                (b @ ("allow" | "deny"), _) => b,
                ("", "decline") => "deny",
                ("", "accept") => "allow",
                _ => return None,
            };
            Some(json!({"id":a["id"],"label":a["label"],"behavior":behavior}))
        })
        .collect();
    json!({"id":p["id"],"provider":provider,"name":"AI Hub","kind":"tool","title":text(&p["text"]),"actions":actions})
}

// SQLite coalesces deltas in one row. Paseo appends fragments. Only keep
// cumulative sequence offsets for split rows and the latest prefix length.
// A new connection has a new epoch, so stale cursors refetch the tail.
#[derive(Default)]
struct Projection {
    extra: BTreeMap<i64, i64>,
    last: Option<(i64, i64, usize)>, // SQLite key, per-session ordinal, bytes displayed
}
impl Projection {
    fn end(&self, n: i64) -> i64 {
        n + self
            .extra
            .range(..=n)
            .next_back()
            .map_or(0, |(_, extra)| *extra)
    }
    fn ordinal(&self, seq: i64, total: i64) -> i64 {
        if seq <= 0 {
            return 0;
        }
        let (mut lo, mut hi) = (1, total + 1);
        while lo < hi {
            let mid = lo + (hi - lo) / 2;
            if self.end(mid) < seq {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        lo
    }
    fn fragment(&mut self, ws: &Workspace, id: &str, m: &V) -> Res<Option<(i64, V)>> {
        let key = m["seq"].as_i64().ok_or(DENY)?;
        let body = text(&m["text"]);
        let mut item = item(m);
        let n = match self.last {
            Some((last, _, _)) if last > key => return Ok(None),
            Some((last, _, _)) if last == key && m["role"] == "tool" => return Ok(None),
            Some((last, n, bytes)) if last == key => {
                if bytes >= body.len() {
                    return Ok(None);
                }
                let delta = body.get(bytes..).ok_or(DENY)?;
                item["text"] = delta.into();
                self.extra.insert(n, self.end(n) - n + 1);
                n
            }
            _ => ws
                .store
                .run(
                    "SELECT count(*) n FROM messages WHERE sessionId=? AND seq<=?",
                    params![id, key],
                )?
                .first()
                .and_then(|v| v["n"].as_i64())
                .ok_or(DENY)?,
        };
        self.last = Some((key, n, body.len()));
        Ok(Some((self.end(n), item)))
    }
}
pub(super) struct Session<'a> {
    epoch: String,
    projection: HashMap<String, Projection>,
    s: &'a Share,
    directory_sub: Option<String>,
    workspace_sub: Option<String>,
    timelines: Option<HashSet<String>>,
    stream_subs: HashMap<String, HashSet<String>>,
    event_subs: HashMap<String, HashSet<String>>,
    pub(super) owned: bool,
    previous: HashMap<String, V>,
    directory_filter: V,
    last_providers: V,
    last_quotas: V,
    quota_client: bool,
    pub(super) device: String,
    pad_client: bool,
    pad_subs: HashSet<String>,
    pad_watch: Option<crate::hosts::PadLease>,
    known_projects: HashSet<String>,
    last_spaces: HashMap<String, V>,
}
impl<'a> Session<'a> {
    pub fn new(s: &'a Share) -> Self {
        Self {
            epoch: super::id(),
            projection: HashMap::new(),
            s,
            directory_sub: None,
            workspace_sub: None,
            timelines: None,
            stream_subs: HashMap::new(),
            event_subs: HashMap::new(),
            owned: false,
            previous: HashMap::new(),
            directory_filter: V::Null,
            last_providers: V::Null,
            last_quotas: V::Null,
            quota_client: false,
            device: String::new(),
            pad_client: false,
            pad_subs: HashSet::new(),
            pad_watch: None,
            known_projects: s.catalog.projects().into_iter().map(|p| p.id).collect(),
            last_spaces: HashMap::new(),
        }
    }
    fn daemon_config(&self, ws: &Workspace) -> Res<V> {
        let mut config = json!({"mcp":{"injectIntoAgents":false},"providers":{},
            "metadataGeneration":{"providers":[]},"browserTools":{"enabled":false},
            "autoArchiveAfterMerge":false,"enableTerminalAgentHooks":false,"appendSystemPrompt":""});
        if self.s.full {
            config["pluginsEnabled"] = true.into();
            config["agentProfiles"] = json!(ws.profiles()?);
        }
        Ok(config)
    }
    pub fn info(&self) -> V {
        let pad = if self.s.full {
            with_hub(|ws| ws.pad_book()).ok()
        } else {
            None
        };
        let mut permissions = vec!["daemon.read", "workspace.read", "workspace.write"];
        if self.s.full {
            permissions.push("daemon.manage");
            permissions.push("workspace.manage");
        }
        message(
            "status",
            json!({"status":"server_info","protocolVersion":1,"serverId":self.s.id,
            "hostname":"LightningText AI Hub","passwordConfigured":true,"desktopManaged":false,
            "permissions":permissions,
            "features":{"schedules":self.s.full,"scheduleRevision":self.s.full,"agentProfiles":self.s.full,"agentConfigApply":true,"workspaceMultiplicity":true,"workspaceArchiveList":true,"workspaceArchiveUndo":true,"workspaceRecovery":true,"archivedAgentsFilter":true,"projectAdd":true,"projectRemove":true,"projectList":true,
            "workspacePinning":self.s.full,"checkoutDiffAll":self.s.full,"stableProjectIdentity":true,"projectCreateDirectory":true,"workspaceRequestReceipts":true,"agentRequestReceipts":true,"daemonStatusRpc":true,"providersSnapshot":true,"agentActiveTurnBehaviors":false,
            "ownedSubscriptions":pad.is_some(),"plugins":pad.is_some(),"pluginSubscriptions":pad.is_some(),"lightningtextScratchpad":pad,"lightningtextBinaryUpload":self.s.full,
            "lightningtextTokenUsage":true,"lightningtextProviderQuotas":true}}),
        )
    }
    fn workspaces(&self, agents: &[V]) -> Vec<V> {
        let projects = self.s.catalog.projects();
        self.s
            .catalog
            .spaces(&projects)
            .into_iter()
            .filter(|space| !self.s.catalog.hidden(&space.id))
            .filter_map(|space| {
                let p = projects.iter().find(|p| p.id == space.project)?;
                let mut w = p.descriptor();
                let mut activity = agents
                    .iter()
                    .filter(|a| a["workspaceId"] == space.id && !a["archivedAt"].is_string())
                    .peekable();
                w["activityAt"] = activity
                    .peek()
                    .map(|a| a["updatedAt"].clone())
                    .unwrap_or_default();
                let mut status = "done";
                for a in activity {
                    if !array(&a["pendingPermissions"]).is_empty() {
                        status = "needs_input";
                        break;
                    }
                    if a["status"] == "running" {
                        status = "running";
                    }
                }
                w["status"] = status.into();
                let custom = self.s.catalog.title(&space.id);
                w["pinnedAt"] = json!(self.s.catalog.pinned_at(&space.id));
                w["id"] = space.id.into();
                w["title"] = json!(custom);
                w["name"] = custom.unwrap_or(space.title).into();
                if let Some(dir) = space.worktree {
                    w["projectKind"] = "git".into();
                    w["workspaceKind"] = "worktree".into();
                    w["workspaceDirectory"] = dir.into();
                } else {
                    w["workspaceKind"] = "directory".into();
                    w["workspaceDirectory"] = json!(p.path);
                }
                Some(w)
            })
            .collect()
    }
    fn placement(&self, agent: &V) -> V {
        let Some(p) = self
            .s
            .catalog
            .checkout_project(text(&agent["cwd"]), &agent["workspaceId"])
        else {
            return V::Null;
        };
        let mut placement = p.placement();
        if agent["cwd"] != p.path {
            let checkout = &mut placement["checkout"];
            checkout["cwd"] = agent["cwd"].clone();
            checkout["worktreeRoot"] = agent["cwd"].clone();
            checkout["mainRepoRoot"] = p.path.into();
            checkout["isGit"] = true.into();
        }
        placement
    }
    fn allow_mode(&self, mode: &str) -> bool {
        self.s.full
            || (!ELEVATED_MODES.contains(&mode)
                && !matches!(
                    mode,
                    "auto" | "auto-approve" | "unrestricted" | "bypass" | "allow-all"
                ))
    }
    fn allowed(&self, ws: &Workspace, row: &V) -> bool {
        row["archived"] != true
            && self.s.catalog.find(text(&row["cwd"])).is_some()
            && self.visible(ws, row)
    }
    fn visible(&self, ws: &Workspace, row: &V) -> bool {
        row["parentId"].is_null()
            && self.allow_mode(text(&row["mode"]))
            && (self.s.full || !ws.team_enabled_for(row))
    }
    fn validate_selection(p: &V, model: &V, effort: &V) -> Res<()> {
        if !model.is_null() && (!model.is_string() || !array(&p["models"]).contains(model)) {
            return Err(DENY.into());
        }
        let choices = &p["modelEfforts"][text(model)];
        let choices = if choices.is_array() {
            choices
        } else {
            &p["efforts"]
        };
        if !effort.is_null() && (!effort.is_string() || !array(choices).contains(effort)) {
            return Err(DENY.into());
        }
        Ok(())
    }
    fn modes(&self, p: &V) -> Vec<V> {
        let mut modes: Vec<_> = array(&p["chatModes"])
            .iter()
            .filter(|v| self.allow_mode(text(v)) && *v != "full-access")
            .map(|v| json!({"id":v,"label":v}))
            .collect();
        if self.s.full {
            modes.insert(
                0,
                json!({"id":"full-access","label":"Full Access","isUnattended":true}),
            );
        }
        modes
    }
    fn providers(&self, ws: &Workspace) -> V {
        let entries:Vec<_>=ws.provider_list().into_iter().filter(|p|self.s.full || p["id"]!="pi").map(|p|{
            let models:Vec<_>=array(&p["models"]).iter().map(|id|{
                let specific=&p["modelEfforts"][text(id)];
                let options:Vec<_>=array(if specific.is_array(){specific}else{&p["efforts"]}).iter().map(|v|json!({"id":v,"label":v})).collect();
                json!({"provider":p["id"],"id":id,"label":p["modelLabels"][text(id)].as_str().unwrap_or(text(id)),
                    "isDefault":p["preferredModel"]==*id,"thinkingOptions":options})
            }).collect();
            let modes=self.modes(&p);
            let default_mode=modes.first().map(|v|text(&v["id"]));
            json!({"provider":p["id"],"label":p["name"].as_str().unwrap_or(text(&p["id"])),"enabled":true,"available":true,
                "status":"ready","models":models,"modes":modes,"defaultModeId":default_mode})
        }).collect();
        V::Array(entries)
    }
    // LightningText-only extension. Paseo itself does not model quota data, so
    // this is a separate request instead of extra provider snapshot fields.
    fn provider_quotas(ws: &Workspace) -> V {
        Self::quota_entries(ws.provider_list())
    }
    fn quota_entries(providers: Vec<V>) -> V {
        V::Array(
            providers
                .into_iter()
                .map(|p| {
                    json!({
                        "id": p["id"],
                        "quotas": p["quotas"].as_array().cloned().unwrap_or_default(),
                        "quotaAt": p["quotaAt"]
                    })
                })
                .collect(),
        )
    }
    fn snapshot(&self, ws: &Workspace, row: &V, providers: &[V]) -> V {
        let mode = providers
            .iter()
            .find(|p| p["id"] == row["provider"])
            .map(|p| self.modes(p))
            .unwrap_or_default();
        let pending: Vec<_> = ws
            .pending(text(&row["id"]))
            .map(|p| permission(p, &row["provider"]))
            .into_iter()
            .collect();
        let status = match text(&row["status"]) {
            "running" | "waiting" | "queued" => "running",
            "error" => "error",
            _ => "idle",
        };
        let time = date(&row["updated"]);
        let mut snapshot = json!({"id":row["id"],"provider":row["provider"],"cwd":row.get("workingDir").unwrap_or(&row["cwd"]),"workspaceId":self.s.catalog.registered(text(&row["cwd"])).map(|p|self.s.catalog.space_for(&p,text(&row["id"]))),
            "model":row["model"],"thinkingOptionId":row["effort"],"createdAt":time,"updatedAt":time,
            "lastUserMessageAt":time,"archivedAt":if row["archived"]==true {Some(date(&row["archivedAt"]))} else {None},"status":status,"title":row["title"],
            "capabilities":{"supportsStreaming":true,"supportsSessionPersistence":true,"supportsDynamicModes":true,
                "supportsMcpServers":false,"supportsReasoningStream":true,"supportsToolInvocations":false,"supportsActiveTurnSteering":true},
            "requiresAttention":row["unread"].as_i64().unwrap_or(0)>0,"currentModeId":row["mode"],"availableModes":mode,"pendingPermissions":pending,"persistence":null});
        if !text(&row["team"]).is_empty() {
            snapshot["labels"] = json!({"lightningtext.team":"true"});
        }
        if row["workingDir"].is_string() && row["workingDir"] != row["cwd"] {
            if let Some(p) = self.s.catalog.registered(text(&row["cwd"])) {
                snapshot["labels"]["lightningtext.projectWorkspace"] =
                    json!(row["priorWorkspace"].as_str().unwrap_or(&p.home));
            }
        }
        if matches!(text(&row["status"]), "queued" | "interrupted") {
            snapshot["labels"]["lightningtext.status"] = row["status"].clone();
        }
        if let Some(tokens) = usage(row) {
            snapshot["lastUsage"] = tokens;
        }
        snapshot
    }
    fn agents(&self, ws: &Workspace) -> Res<Vec<V>> {
        self.list_agents(ws, &V::Null)
    }
    fn list_agents(&self, ws: &Workspace, m: &V) -> Res<Vec<V>> {
        let providers = ws.provider_list();
        let projects = self.s.catalog.projects();
        if projects.is_empty() {
            return Ok(Vec::new());
        }
        // Validate each directory once per snapshot. SQLite orders all visible
        // projects together, preserving subsecond activity across workspaces.
        let placeholders = vec!["?"; projects.len()].join(",");
        let filter = &m["filter"];
        let scope = if filter["archivedOnly"] == true {
            " AND archived=1"
        } else if filter["includeArchived"] == true {
            ""
        } else {
            " AND archived=0"
        };
        let sort = &m["sort"][0];
        let order = if sort["key"] == "archived_at" {
            if sort["direction"] == "asc" {
                "archivedAt ASC, id ASC"
            } else {
                "archivedAt DESC, id DESC"
            }
        } else {
            "updated DESC, id DESC"
        };
        let sql=format!("SELECT id,provider,cwd,workingDir,priorWorkspace,title,updated,status,mode,model,effort,team,unread,archived,archivedAt,used,size FROM chat_paths WHERE cwd IN ({placeholders}) AND parentId IS NULL{scope} ORDER BY {order}");
        let sessions = ws.store.run(
            &sql,
            rusqlite::params_from_iter(projects.iter().map(|p| &p.path)),
        )?;
        Ok(sessions
            .iter()
            .filter(|r| self.visible(ws, r))
            .map(|r| self.snapshot(ws, r, &providers))
            .collect())
    }
    // Snapshot the destination before scheduling. Never take a Host ID from
    // the mobile client. Await network I/O outside the Workspace borrow.
    pub fn pad_call(&self, m: &mut V) -> Option<impl std::future::Future<Output = V>> {
        if !self.s.full
            || m["type"] != "plugin.rpc.invoke.request"
            || m["pluginId"] != PAD
            || m["method"] != "scratchpad"
        {
            return None;
        }
        let target = with_hub(|ws| ws.pad_target());
        let device = self.device.clone();
        let input = m["input"].take();
        let id = m["requestId"].take();
        Some(async move {
            let result = match target {
                Ok(host) => crate::hosts::mobile_pad(&host, &input, &device).await,
                Err(error) => Err(error),
            };
            match result {
                Ok(mut output) => {
                    if input["op"] == "fileBegin" {
                        output["binaryUpload"] = true.into();
                    }
                    message(
                        "plugin.rpc.invoke.response",
                        json!({"requestId":id,"output":output}),
                    )
                }
                Err(error) => message("rpc_error", json!({"requestId":id,"error":error})),
            }
        })
    }
    pub fn request(&mut self, m: &V) -> Vec<V> {
        let id = &m["requestId"];
        match with_hub(|ws| self.handle(ws, m)) {
            Ok(mut response) => {
                if response.is_null() {
                    return vec![];
                }
                response["message"]["payload"]["requestId"] = id.clone();
                if m["type"] == "plugin.rpc.subscribe.request" {
                    let id = &response["message"]["payload"]["subscriptionId"];
                    let initial = message(
                        "plugin.rpc.event",
                        json!({"subscriptionId":id,"event":{"refresh":true}}),
                    );
                    return vec![response, initial];
                }
                vec![response]
            }
            Err(e) => {
                let kind = text(&m["type"]);
                let payload = match kind {
                    "create_agent_request" => message(
                        "status",
                        json!({"status":"agent_create_failed","requestId":id,"error":e}),
                    ),
                    "agent.create.request" => message(
                        "agent.create.response",
                        json!({"requestId":id,"agent":null,"error":e}),
                    ),
                    _ if id.is_string() => message("rpc_error", json!({"requestId":id,"error":e})),
                    _ => return vec![],
                };
                vec![payload]
            }
        }
    }
    fn handle(&mut self, ws: &mut Workspace, m: &V) -> Res<V> {
        let kind = m["type"].as_str().ok_or(UNSUPPORTED)?;
        if kind.starts_with("project.")
            || kind.starts_with("workspace.")
            || matches!(
                kind,
                "fetch_workspaces_request"
                    | "archive_workspace_request"
                    | "fetch_workspace_request"
                    | "create_agent_request"
                    | "agent.create.request"
                    | "fetch_agents_request"
            )
        {
            self.s.catalog.refresh(ws)?;
        }
        let page = json!({"nextCursor":null,"prevCursor":null,"hasMore":false});
        let sub = || {
            m.get("subscribe").filter(|v| v.is_object()).map(|v| {
                v["subscriptionId"]
                    .as_str()
                    .map(str::to_owned)
                    .unwrap_or_else(super::id)
            })
        };
        Ok(match kind {
            "ping" => {
                let ms = OffsetDateTime::now_utc().unix_timestamp_nanos() / 1_000_000;
                let mut payload = json!({"serverReceivedAt":ms,"serverSentAt":ms});
                if m["clientSentAt"].is_number() {
                    payload["clientSentAt"] = m["clientSentAt"].clone()
                }
                message("pong", payload)
            }
            "session.events.set_subscription.request" => {
                let id = super::id();
                if self.owned {
                    if self.event_subs.len() >= 64 {
                        return Err("AI_LIMIT".into());
                    }
                    self.event_subs.insert(
                        id.clone(),
                        array(&m["events"])
                            .iter()
                            .filter_map(V::as_str)
                            .map(str::to_owned)
                            .collect(),
                    );
                }
                message(
                    "session.events.set_subscription.response",
                    json!({"subscriptionId":id}),
                )
            }
            "agent.timeline.set_subscription.request" => {
                let ids = array(&m["agentIds"]);
                if ids.len() > 256 {
                    return Err("AI_LIMIT".into());
                }
                let id = super::id();
                let selected = ids
                    .iter()
                    .filter_map(V::as_str)
                    .map(str::to_owned)
                    .collect();
                if self.owned {
                    if self.stream_subs.len() >= 256 {
                        return Err("AI_LIMIT".into());
                    }
                    self.stream_subs.insert(id.clone(), selected);
                } else {
                    self.timelines = Some(selected);
                }
                message(
                    "agent.timeline.set_subscription.response",
                    json!({"agentIds":ids,"subscriptionId":id}),
                )
            }
            "plugin.catalog.get.request" if self.s.full => catalog(m),
            "plugin.rpc.subscribe.request"
                if self.s.full && m["pluginId"] == PAD && m["method"] == "changes" =>
            {
                if self.pad_subs.len() >= 8 {
                    return Err("AI_LIMIT".into());
                }
                let id = super::id();
                self.pad_watch
                    .get_or_insert_with(crate::hosts::PadLease::new);
                self.pad_subs.insert(id.clone());
                message(
                    "plugin.rpc.subscribe.response",
                    json!({"subscriptionId":id}),
                )
            }
            "lightningtext_scratchpad_request" if self.s.full => {
                // This inter-Hub RPC terminates here. A relay must never
                // recursively route another Hub's request (including A ⇄ B).
                // Reconnecting clients may replay an unacknowledged write
                // before their first get. They need subsequent hints too.
                self.pad_client = true;
                if ws.pad_target()? != "local" {
                    return Err("AI_PAD_NOT_PRIMARY".into());
                }
                let result = ws.pad_request(&m["input"], &self.device)?;
                message("lightningtext_scratchpad_response", result)
            }
            "subscription.release.request" => {
                if let Some(k) = m["subscriptionId"].as_str() {
                    if self.pad_subs.remove(k) && self.pad_subs.is_empty() {
                        self.pad_watch = None;
                    }
                    self.event_subs.remove(k);
                    self.stream_subs.remove(k);
                    if self.workspace_sub.as_deref() == Some(k) {
                        self.workspace_sub = None
                    }
                    if self.directory_sub.as_deref() == Some(k) {
                        self.directory_sub = None
                    }
                }
                message(
                    "subscription.release.response",
                    json!({"subscriptionId":m["subscriptionId"]}),
                )
            }
            "project.remove.request" => message(
                "project.remove.response",
                match self
                    .s
                    .catalog
                    .remove(ws, text(&m["projectId"]), self.s.full)
                {
                    Ok(ids) => {
                        json!({"projectId":m["projectId"],"accepted":true,"removedWorkspaceIds":ids,"error":null})
                    }
                    Err(e) => {
                        json!({"projectId":m["projectId"],"accepted":false,"removedWorkspaceIds":[],"error":e})
                    }
                },
            ),
            "project.list.request" => message(
                "project.list.response",
                json!({"projects":self.s.catalog.projects().iter().map(|p|p.descriptor()).collect::<Vec<_>>()}),
            ),
            "project.add.request" => message(
                "project.add.response",
                match self.s.catalog.add(ws, text(&m["cwd"])) {
                    Ok(p) => json!({"project":p.descriptor(),"error":null}),
                    Err(e) => json!({"project":null,"error":e,"errorCode":"directory_not_found"}),
                },
            ),
            "project.create_directory.request" => message(
                "project.create_directory.response",
                match self
                    .s
                    .catalog
                    .create_folder(ws, text(&m["parentPath"]), text(&m["name"]))
                {
                    Ok(p) => {
                        json!({"project":p.descriptor(),"directoryPath":p.path,"error":null,"errorCode":null})
                    }
                    Err((code, e)) => {
                        json!({"project":null,"directoryPath":null,"error":e,"errorCode":code})
                    }
                },
            ),
            "directory_suggestions_request" => {
                let paths = self.s.catalog.suggestions(m);
                message(
                    "directory_suggestions_response",
                    json!({"directories":paths,
                    "entries":paths.iter().map(|path|json!({"path":path,"kind":"directory"})).collect::<Vec<_>>(),"error":null}),
                )
            }
            "archive_workspace_request" => {
                let key = text(&m["workspaceId"]);
                let result = self
                    .s
                    .catalog
                    .archive(ws, key, now(), |row| self.check_member(ws, row));
                message(
                    "archive_workspace_response",
                    match result {
                        Ok(stamp) => {
                            json!({"workspaceId":key,"archivedAt":stamp,"error":null,"removedDirectory":false})
                        }
                        Err(error) => {
                            json!({"workspaceId":key,"archivedAt":null,"error":error,"removedDirectory":false})
                        }
                    },
                )
            }
            "workspace.archive.list.request" => self.archive_list(ws, m)?,
            "workspace.recovery.inspect.request" => {
                let key = text(&m["workspaceId"]);
                let catalog = &self.s.catalog;
                let state = match catalog.lookup(key) {
                    Ok((p, space))
                        if catalog.stamp(key).is_some() && catalog.find(&p.path).is_some() =>
                    {
                        json!({"kind":"recoverable","workspaceId":key,"workspaceName":catalog.title(key).unwrap_or(space.title),"action":"unarchive","branch":null})
                    }
                    _ => {
                        json!({"kind":"unavailable","workspaceId":key,"reason":"not_archived","message":"No archived workspace available"})
                    }
                };
                message(
                    "workspace.recovery.inspect.response",
                    json!({"state":state}),
                )
            }
            "workspace.archive.undo.request" | "workspace.recovery.restore.request" => {
                let key = text(&m["workspaceId"]);
                let error = self
                    .s
                    .catalog
                    .restore(ws, key, |row| self.check_member(ws, row))
                    .err();
                message(
                    &kind.replace(".request", ".response"),
                    json!({"workspaceId":key,"accepted":error.is_none(),"error":error}),
                )
            }
            "workspace.pin.set.request" => {
                let key = text(&m["workspaceId"]);
                let result = match m["pinned"].as_bool() {
                    _ if !self.s.full => Err(DENY.into()),
                    None => Err("Invalid workspace pin".into()),
                    Some(pin) => self.s.catalog.set_pin(ws, key, pin.then(now)),
                };
                message(
                    "workspace.pin.set.response",
                    match result {
                        Ok(stamp) => {
                            json!({"workspaceId":key,"accepted":true,"pinnedAt":stamp,"error":null})
                        }
                        Err(e) => {
                            json!({"workspaceId":key,"accepted":false,"pinnedAt":null,"error":e})
                        }
                    },
                )
            }
            "workspace.title.set.request" => {
                let key = text(&m["workspaceId"]);
                message(
                    "workspace.title.set.response",
                    match self.s.catalog.set_title(ws, key, &m["title"]) {
                        Ok(title) => {
                            json!({"workspaceId":key,"accepted":true,"title":title,"error":null})
                        }
                        Err(e) => {
                            json!({"workspaceId":key,"accepted":false,"title":null,"error":e})
                        }
                    },
                )
            }
            "workspace.create.request" => {
                let result = self.s.catalog.create_space(ws, m);
                message(
                    "workspace.create.response",
                    match result {
                        Ok(space) => {
                            ws.changed();
                            let w = self
                                .workspaces(&self.agents(ws)?)
                                .into_iter()
                                .find(|v| v["id"] == space.id)
                                .ok_or(DENY)?;
                            json!({"workspace":w,"setupTerminalId":null,"error":null})
                        }
                        Err(e) => json!({"workspace":null,"setupTerminalId":null,"error":e}),
                    },
                )
            }
            "open_project_request" => message(
                "open_project_response",
                match self.s.catalog.add(ws, text(&m["cwd"])) {
                    Ok(p) => {
                        if self.s.catalog.stamp(&p.home).is_some() {
                            self.s
                                .catalog
                                .restore(ws, &p.home, |row| self.check_member(ws, row))?;
                        } else {
                            self.s.catalog.reopen_home(ws, &p)?;
                        }
                        json!({"workspace":self.workspaces(&self.agents(ws)?).into_iter().find(|w|w["id"]==p.home),"error":null})
                    }
                    Err(e) => json!({"workspace":null,"error":e}),
                },
            ),
            "fetch_workspace_request" => message(
                "fetch_workspace_response",
                json!({"workspace":self.workspaces(&self.agents(ws)?).into_iter().find(|v|v["id"]==m["workspaceId"]),"error":null}),
            ),
            "fetch_workspaces_request" => {
                let subscription = sub();
                let entries = self.workspaces(&self.agents(ws)?);
                if subscription.is_some() {
                    self.last_spaces = entries
                        .iter()
                        .map(|w| (text(&w["id"]).to_owned(), w.clone()))
                        .collect();
                    self.workspace_sub = subscription.clone()
                }
                message(
                    "fetch_workspaces_response",
                    json!({"entries":entries,"pageInfo":page,"subscriptionId":subscription}),
                )
            }
            "fetch_agents_request" | "fetch_agent_history_request" => {
                let mut all = self.list_agents(ws, m)?;
                if let Some(id) = m["filter"]["workspaceId"].as_str() {
                    all.retain(|a| a["workspaceId"] == id)
                }
                if let Some(path) = m["filter"]["cwd"].as_str() {
                    if let Some(p) = self.s.catalog.find(path) {
                        all.retain(|a| a["cwd"] == p.path)
                    } else {
                        ws.validate_file_root(path).map_err(|_| DENY)?;
                        all.retain(|a| a["cwd"] == path)
                    }
                }
                let history = kind == "fetch_agent_history_request";
                let subscription = sub();
                let search = m["search"]
                    .as_str()
                    .unwrap_or(text(&m["filter"]["query"]))
                    .trim()
                    .to_lowercase();
                if !search.is_empty() {
                    let mut extra = HashSet::new();
                    if !m["filter"]["workspaceId"].is_string() {
                        for project in self.s.catalog.projects() {
                            for s in self.s.catalog.spaces(std::slice::from_ref(&project)) {
                                if project.name.to_lowercase().contains(&search)
                                    || self
                                        .s
                                        .catalog
                                        .title(&s.id)
                                        .unwrap_or(s.title)
                                        .to_lowercase()
                                        .contains(&search)
                                {
                                    extra.insert(s.id);
                                }
                            }
                        }
                    }
                    all.retain(|a| {
                        text(&a["title"]).to_lowercase().contains(&search)
                            || extra.contains(text(&a["workspaceId"]))
                    });
                }
                let mut page = page;
                let start = text(&m["page"]["cursor"])
                    .parse::<usize>()
                    .unwrap_or(0)
                    .min(all.len());
                let end = (start
                    + m["page"]["limit"].as_u64().unwrap_or(200).clamp(1, 200) as usize)
                    .min(all.len());
                if end < all.len() {
                    page["hasMore"] = json!(true);
                    page["nextCursor"] = end.to_string().into()
                }
                if !history && subscription.is_some() {
                    if let Some(id) = subscription.clone() {
                        self.directory_sub = Some(id)
                    }
                    self.directory_filter = json!({"filter":m["filter"], "sort":m["sort"]});
                    self.previous = all
                        .iter()
                        .map(|a| (text(&a["id"]).to_owned(), a.clone()))
                        .collect();
                }
                let rows: Vec<_> = all[start..end]
                    .iter()
                    .map(|a| json!({"agent":a,"project":self.placement(a)}))
                    .collect();
                message(
                    if history {
                        "fetch_agent_history_response"
                    } else {
                        "fetch_agents_response"
                    },
                    json!({"entries":rows,"pageInfo":page,"subscriptionId":subscription}),
                )
            }
            "get_providers_snapshot_request" => {
                self.last_providers = self.providers(ws);
                message(
                    "get_providers_snapshot_response",
                    json!({"entries":self.last_providers,"generatedAt":now()}),
                )
            }
            "lightningtext_token_usage_request" => {
                let scope = if self.s.full {
                    None
                } else {
                    self.s.catalog.refresh(ws)?;
                    let rows = self.list_agents(ws, &json!({"filter":{"includeArchived":true}}))?;
                    Some(
                        V::Array(rows.into_iter().map(|mut r| r["id"].take()).collect())
                            .to_string(),
                    )
                };
                message(
                    "lightningtext_token_usage_response",
                    ws.token_report(m, scope)?,
                )
            }
            "lightningtext_provider_quotas_request" => {
                self.quota_client = true;
                if m["automatic"] == true {
                    ws.providers.refresh(true);
                }
                let providers = Self::provider_quotas(ws);
                self.last_quotas = providers.clone();
                message(
                    "lightningtext_provider_quotas_response",
                    json!({"providers":providers,"generatedAt":now()}),
                )
            }
            "refresh_providers_snapshot_request" => {
                ws.providers.refresh(false);
                message(
                    "refresh_providers_snapshot_response",
                    json!({"acknowledged":true}),
                )
            }
            "list_available_providers_request" => message(
                "list_available_providers_response",
                json!({"providers":self.providers(ws),"fetchedAt":now()}),
            ),
            "list_provider_features_request" => message(
                "list_provider_features_response",
                json!({"provider":m["provider"],"fetchedAt":now()}),
            ),
            "list_provider_modes_request" | "list_provider_models_request" => {
                let p = self.providers(ws);
                let provider = array(&p)
                    .iter()
                    .find(|p| p["provider"] == m["provider"])
                    .ok_or(DENY)?;
                let mut body = provider.clone();
                body["fetchedAt"] = now().into();
                message(&kind.replace("_request", "_response"), body)
            }
            k if k.starts_with("schedule/") => {
                let op = &k[9..];
                if !matches!(
                    op,
                    "create"
                        | "list"
                        | "inspect"
                        | "update"
                        | "pause"
                        | "resume"
                        | "delete"
                        | "logs"
                        | "run-once"
                ) {
                    return Err(UNSUPPORTED.into());
                }
                let result = if !self.s.full {
                    Err(DENY.into())
                } else {
                    ws.schedule(op, m)
                };
                let data = match result {
                    Ok(mut data) => {
                        data["error"] = V::Null;
                        data
                    }
                    Err(e) => match op {
                        "list" => json!({"schedules":[],"error":e}),
                        "logs" => json!({"runs":[],"error":e}),
                        "delete" => json!({"scheduleId":m["scheduleId"],"error":e}),
                        _ => json!({"schedule":null,"error":e}),
                    },
                };
                message(&format!("{k}/response"), data)
            }
            "get_daemon_config_request" => message(
                "get_daemon_config_response",
                json!({"config":self.daemon_config(ws)?}),
            ),
            "set_daemon_config_request" => {
                if !self.s.full {
                    return Err(DENY.into());
                }
                let patch = m["config"].as_object().ok_or(UNSUPPORTED)?;
                if patch.len() != 1 {
                    return Err(UNSUPPORTED.into());
                }
                let profiles = m["config"]["agentProfiles"].as_array().ok_or(UNSUPPORTED)?;
                ws.replace_profiles(profiles)?;
                message(
                    "set_daemon_config_response",
                    json!({"config":self.daemon_config(ws)?}),
                )
            }
            "daemon.get_status.request" => message(
                "daemon.get_status.response",
                json!({"serverId":self.s.id,"pid":std::process::id(),"nodePath":"LightningTextAI","listen":null,"passwordConfigured":true,"providers":ws.provider_list().into_iter().map(|p|json!({"provider":p["id"],"available":true})).collect::<Vec<_>>()}),
            ),
            "clear_agent_attention" | "clear_agent_attention_request" => {
                let ids = m["agentId"]
                    .as_array()
                    .map(Vec::as_slice)
                    .unwrap_or_else(|| std::slice::from_ref(&m["agentId"]));
                let mut rows = Vec::new();
                for id in ids {
                    let row = ws
                        .store
                        .session(id.as_str().ok_or(DENY)?)
                        .map_err(|_| DENY)?;
                    self.check_member(ws, &row)?;
                    rows.push(row);
                }
                let providers = ws.provider_list();
                let mut agents = Vec::new();
                for mut row in rows {
                    let through = row["unread"].as_i64().unwrap_or(0);
                    if through > 0 {
                        ws.request("markRead", json!({"id":row["id"],"through":through}))?;
                        row["unread"] = 0.into();
                    }
                    agents.push(self.snapshot(ws, &row, &providers));
                }
                message(
                    "clear_agent_attention_response",
                    json!({"agentId":m["agentId"],"agents":agents}),
                )
            }
            "close_items_request" => {
                let ids = array(&m["agentIds"]);
                let agents = self.archive_agents(ws, ids)?;
                let terminals = array(&m["terminalIds"])
                    .iter()
                    .map(|id| json!({"terminalId":id,"success":false}))
                    .collect::<Vec<_>>();
                message(
                    "close_items_response",
                    json!({"agents":agents,"terminals":terminals}),
                )
            }
            "create_agent_request" | "agent.create.request" => self.create(ws, m)?,
            _ => self.agent_request(ws, m)?,
        })
    }

    fn check_member(&self, ws: &Workspace, row: &V) -> Res<()> {
        if !self.visible(ws, row) {
            return Err(DENY.into());
        }
        Self::available_for_change(ws, row)
    }
    fn archive_list(&self, ws: &Workspace, m: &V) -> Res<V> {
        let catalog = &self.s.catalog;
        let limit = m["limit"].as_u64().unwrap_or(50).clamp(1, 200) as usize;
        let query = text(&m["query"]).trim().to_lowercase();
        let mut entries = catalog.archives();
        if let Some(target) = m["workspaceId"].as_str() {
            entries.retain(|r| r["workspaceId"] == target)
        }
        if m["before"].is_object() {
            let before = (
                text(&m["before"]["archivedAt"]),
                text(&m["before"]["workspaceId"]),
            );
            entries.retain(|r| (text(&r["archivedAt"]), text(&r["workspaceId"])) < before);
        }
        let mut matches = HashSet::new();
        if !entries.is_empty() {
            let index: HashMap<String, usize> = entries
                .iter()
                .enumerate()
                .map(|(i, r)| (text(&r["workspaceId"]).to_owned(), i))
                .collect();
            let rows=ws.store.run("SELECT id,title,provider,cwd,mode,team FROM sessions WHERE archived=1 AND parentId IS NULL ORDER BY updated DESC,id",[])?;
            for row in rows {
                let Some(p) = catalog.registered(text(&row["cwd"])) else {
                    continue;
                };
                let key = catalog.space_for(&p, text(&row["id"]));
                let Some(&i) = index.get(&key) else { continue };
                if !self.visible(ws, &row) {
                    continue;
                }
                let hit = !query.is_empty() && text(&row["title"]).to_lowercase().contains(&query);
                if hit {
                    matches.insert(key);
                }
                if let Some(list) = entries[i]["agents"].as_array_mut() {
                    if list.is_empty() || hit && list.len() < 50 {
                        list.push(
                            json!({"id":row["id"],"title":row["title"],"provider":row["provider"]}),
                        );
                    }
                }
            }
        }
        if !query.is_empty() {
            entries.retain(|r| {
                matches.contains(text(&r["workspaceId"]))
                    || ["projectName", "name"]
                        .iter()
                        .any(|k| text(&r[*k]).to_lowercase().contains(&query))
            });
        }
        let more = entries.len() > limit;
        entries.truncate(limit);
        Ok(message(
            "workspace.archive.list.response",
            json!({"workspaces":entries,"hasMore":more}),
        ))
    }
    fn create(&self, ws: &mut Workspace, m: &V) -> Res<V> {
        let c = &m["config"];
        let path = text(&c["cwd"]);
        let project = self
            .s
            .catalog
            .checkout_project(path, &m["workspaceId"])
            .ok_or(DENY)?;
        if path != project.path {
            ws.validate_file_root(path).map_err(|_| DENY)?;
        }
        ws.validate_directory(&project.path).map_err(|_| DENY)?;
        let space = self.s.catalog.check_space(&project, &m["workspaceId"])?;
        if m["worktree"].is_object() || !array(&m["attachments"]).is_empty() {
            return Err(DENY.into());
        }
        let key = m["idempotencyKey"]
            .as_str()
            .or(m["clientMessageId"].as_str())
            .filter(|s| !s.is_empty() && s.len() <= 512)
            .map(|s| format!("create/{s}"));
        let p = ws
            .provider_list()
            .into_iter()
            .find(|p| p["id"] == c["provider"])
            .ok_or(DENY)?;
        let response = |ws: &Workspace, row: &V| {
            let agent = self.snapshot(ws, row, std::slice::from_ref(&p));
            if m["type"] == "agent.create.request" {
                message("agent.create.response", json!({"agent":agent,"error":null}))
            } else {
                message(
                    "status",
                    json!({"status":"agent_created","agentId":row["id"],"agent":agent}),
                )
            }
        };
        if let Some(id) = key.as_ref().and_then(|k| self.s.previous(k)) {
            let row = ws.store.session(&id).map_err(|_| DENY)?;
            if !self.allowed(ws, &row)
                || row["provider"] != p["id"]
                || row["cwd"] != project.path
                || self.s.catalog.space_for(&project, &id) != space
            {
                return Err(DENY.into());
            }
            return Ok(response(ws, &row));
        }
        Self::validate_selection(&p, &c["model"], &c["thinkingOptionId"])?;
        let modes = self.modes(&p);
        let mode = c["modeId"]
            .as_str()
            .filter(|v| !v.is_empty())
            .or_else(|| modes.first().map(|v| text(&v["id"])))
            .unwrap_or("");
        // Both DSH clients can offer model and effort without a mode selector.
        // An empty mode requests the ordinary policy of the installed client.
        let ordinary_dsh = matches!(p["id"].as_str(), Some("dsh" | "dsh-desktop"))
            && array(&p["modes"]).is_empty();
        if !self.allow_mode(mode)
            || !(modes.iter().any(|v| v["id"] == mode)
                || mode == "read-only" && p["id"] == "codex"
                || mode.is_empty() && (self.s.full || ordinary_dsh))
        {
            return Err(DENY.into());
        }
        let mut opts = json!({"provider":p["id"],"cwd":project.path,"mode":mode,"model":text(&c["model"]),"effort":text(&c["thinkingOptionId"])});
        if let Some(title) = c["title"].as_str().filter(|s| !s.trim().is_empty()) {
            opts["title"] = json!(title)
        }
        if let Some(prompt) = c.get("systemPrompt") {
            if !self.s.full && !text(prompt).is_empty() {
                return Err(DENY.into());
            }
            opts["systemPrompt"] = prompt.clone();
        }
        let source = self.s.catalog.checkout_source(&space, path);
        let row = ws.request("create", opts)?;
        let id = text(&row["id"]);
        // Make the workspace visible to all clients before the first turn.
        if let Err(error) = self
            .s
            .catalog
            .bind(ws, &project, id, &space, source.as_deref())
        {
            let _ = ws.request("delete", json!({"id":id}));
            return Err(error);
        }
        if let Some(prompt) = m["initialPrompt"].as_str().filter(|s| !s.trim().is_empty()) {
            let mut start = json!({"id":row["id"],"text":prompt});
            if m["images"].is_array() {
                start["images"] = m["images"].clone()
            }
            if let Err(error) = ws.request("send", start) {
                let _ = ws.request("delete", json!({"id":row["id"]}));
                return Err(error);
            }
        }
        if let Some(key) = key {
            self.s.remember(key, id)
        }
        Ok(response(ws, &ws.store.session(id)?))
    }
    fn available_for_change(ws: &Workspace, row: &V) -> Res<()> {
        let id = text(&row["id"]);
        if ws.turns.contains_key(id)
            || ws.jobs.iter().any(|j| j.parent == id || j.id == id)
            || matches!(text(&row["status"]), "queued" | "running" | "waiting")
        {
            return Err("AI_BUSY".into());
        }
        Ok(())
    }
    fn archive_agents(&self, ws: &Workspace, ids: &[V]) -> Res<Vec<V>> {
        if ids.len() > 2000 {
            return Err("AI_LIMIT".into());
        }
        let mut seen = HashSet::new();
        let result = ws.store.transaction(|| {
            let mut out = Vec::new();
            for key in ids {
                let id = key.as_str().ok_or(DENY)?;
                if !seen.insert(id) {
                    continue;
                }
                let row = ws.store.session(id).map_err(|_| DENY)?;
                if self.s.catalog.find(text(&row["cwd"])).is_none() || !self.visible(ws, &row) {
                    return Err(DENY.into());
                }
                Self::available_for_change(ws, &row)?;
                ws.store.run(
                    "UPDATE sessions SET archived=1 WHERE id=? AND archived=0",
                    [id],
                )?;
                out.push(
                    json!({"agentId":id,"archivedAt":date(&ws.store.session(id)?["archivedAt"])}),
                );
            }
            Ok(out)
        })?;
        if !result.is_empty() {
            self.s.catalog.reload_bindings(ws)?;
            ws.changed()
        }
        Ok(result)
    }
    fn agent_request(&mut self, ws: &mut Workspace, m: &V) -> Res<V> {
        let id = m["agentId"].as_str().ok_or(UNSUPPORTED)?;
        let row = ws.store.session(id).map_err(|_| DENY)?;
        let kind = text(&m["type"]);
        if self.s.catalog.find(text(&row["cwd"])).is_none()
            || !self.visible(ws, &row)
            || row["archived"] == true
                && !matches!(
                    kind,
                    "fetch_agent_request"
                        | "fetch_agent_timeline_request"
                        | "refresh_agent_request"
                        | "archive_agent_request"
                        | "delete_agent_request"
                )
        {
            return Err(DENY.into());
        }
        let agent = || self.snapshot(ws, &row, &ws.provider_list());
        let accepted = || {
            message(
                &kind.replace("_request", "_response"),
                json!({"agentId":id,"accepted":true,"error":null}),
            )
        };
        Ok(match kind {
            "fetch_agent_request" => message(
                "fetch_agent_response",
                json!({"agentId":id,"agent":agent(),"error":null}),
            ),
            "fetch_agent_timeline_request" => self.timeline(ws, m, id, agent())?,
            "update_agent_request" => {
                if m["labels"].is_object() || !m["name"].is_string() {
                    return Err(UNSUPPORTED.into());
                }
                ws.request("update", json!({"id":id,"title":m["name"]}))?;
                accepted()
            }
            "archive_agent_request" => message(
                "agent_archived",
                self.archive_agents(ws, std::slice::from_ref(&m["agentId"]))?
                    .pop()
                    .ok_or(DENY)?,
            ),
            "refresh_agent_request" => {
                if row["archived"] == true {
                    Self::available_for_change(ws, &row)?;
                    ws.request("update", json!({"id":id,"archived":false}))?;
                }
                message("status", json!({"status":"agent_refreshed","agentId":id}))
            }
            "delete_agent_request" => {
                Self::available_for_change(ws, &row)?;
                if !self.s.full
                    && !ws
                        .store
                        .run("SELECT 1 FROM sessions WHERE parentId=? LIMIT 1", [id])?
                        .is_empty()
                {
                    return Err(DENY.into());
                }
                ws.request("delete", json!({"id":id}))?;
                self.projection.remove(id);
                message("agent_deleted", json!({"agentId":id}))
            }
            "cancel_agent_request" => {
                ws.request("cancel", json!({"id":id}))?;
                if m["requestId"].is_null() {
                    V::Null
                } else {
                    message("cancel_agent_response", json!({"agentId":id,"agent":null}))
                }
            }
            "send_agent_message" | "send_agent_message_request" => {
                if !array(&m["attachments"]).is_empty() {
                    return Err(UNSUPPORTED.into());
                }
                if ws.turns.contains_key(id)
                    && matches!(text(&m["activeTurnBehavior"]), "queue" | "interrupt")
                {
                    return Err(UNSUPPORTED.into());
                }
                let mut o = json!({"id":id,"text":m["text"],"steer":ws.turns.contains_key(id)});
                if m["images"].is_array() {
                    o["images"] = m["images"].clone()
                }
                let key = m["messageId"]
                    .as_str()
                    .filter(|s| !s.is_empty() && s.len() <= 512)
                    .map(|k| format!("send/{id}/{k}"));
                let result = if key.as_ref().is_some_and(|k| self.s.previous(k).is_some()) {
                    Ok(V::Null)
                } else {
                    let result = ws.request("send", o);
                    if result.is_ok() {
                        if let Some(k) = key {
                            self.s.remember(k, id)
                        }
                    }
                    result
                };
                if m["requestId"].is_null() {
                    return result.map(|_| V::Null);
                }
                let mut body = json!({"agentId":id,"accepted":result.is_ok(),"error":result.err()});
                if m["messageId"].is_string() {
                    body["messageId"] = m["messageId"].clone()
                }
                message("send_agent_message_response", body)
            }
            "agent.config.apply.request" => {
                Self::available_for_change(ws, &row)?;
                if m["expectedProvider"].is_string() && m["expectedProvider"] != row["provider"] {
                    return Err(DENY.into());
                }
                let config = &m["config"];
                let p = ws
                    .provider_list()
                    .into_iter()
                    .find(|p| p["id"] == row["provider"])
                    .ok_or(DENY)?;
                let model = config.get("modelId").unwrap_or(&row["model"]);
                Self::validate_selection(
                    &p,
                    if model == "" { &V::Null } else { model },
                    &config["thinkingOptionId"],
                )?;
                let mut patch = json!({"id":id});
                for (key, value) in config.as_object().ok_or(UNSUPPORTED)? {
                    match key.as_str() {
                        "modelId" => patch["model"] = text(value).into(),
                        "thinkingOptionId" => patch["effort"] = text(value).into(),
                        "modeId"
                            if value == "" || self.modes(&p).iter().any(|v| v["id"] == *value) =>
                        {
                            patch["mode"] = value.clone()
                        }
                        "options" | "featureValues"
                            if value.as_object().is_some_and(|v| v.is_empty()) => {}
                        _ => return Err(UNSUPPORTED.into()),
                    }
                }
                if patch.as_object().is_some_and(|o| o.len() > 1) {
                    ws.request("update", patch)?;
                }
                message(
                    "agent.config.apply.response",
                    json!({"agentId":id,"accepted":true,"error":null}),
                )
            }
            "set_agent_model_request" | "set_agent_thinking_request" | "set_agent_mode_request" => {
                if ws.turns.contains_key(id) {
                    return Err("AI_BUSY".into());
                }
                let mut options = json!({"id":id});
                let p = ws
                    .provider_list()
                    .into_iter()
                    .find(|p| p["id"] == row["provider"])
                    .ok_or(DENY)?;
                if m["expectedProvider"].is_string() && m["expectedProvider"] != row["provider"] {
                    return Err(DENY.into());
                }
                Self::validate_selection(&p, &m["modelId"], &m["thinkingOptionId"])?;
                match kind {
                    "set_agent_model_request" => options["model"] = json!(text(&m["modelId"])),
                    "set_agent_thinking_request" => {
                        options["effort"] = json!(text(&m["thinkingOptionId"]))
                    }
                    _ => {
                        let mode = m["modeId"].as_str().ok_or(DENY)?;
                        if !self.allow_mode(mode)
                            || !array(&agent()["availableModes"])
                                .iter()
                                .any(|v| v["id"] == mode)
                        {
                            return Err(DENY.into());
                        }
                        options["mode"] = mode.into()
                    }
                }
                for key in ["model", "effort", "mode"] {
                    if let Some(v) = options[key].as_str() {
                        ws.set_remote_option(id, key, v)?;
                    }
                }
                accepted()
            }
            "agent_permission_response" => {
                let card = ws
                    .pending(id)
                    .filter(|p| p["id"] == m["requestId"])
                    .ok_or(DENY)?
                    .clone();
                let response = &m["response"];
                let allow = response["behavior"] == "allow";
                let mut args = json!({"id":id,"requestId":card["id"]});
                if card["kind"] == "question" {
                    args["decision"] = json!(if allow { "accept" } else { "cancel" });
                    args["values"] = V::Array(
                        array(&card["fields"])
                            .iter()
                            .map(|f| {
                                let answers = &response["updatedInput"]["answers"];
                                let val = answers
                                    .get(text(&f["id"]))
                                    .or_else(|| answers.get(text(&f["text"])))
                                    .unwrap_or(&V::Null);
                                let val = if val["answers"].is_array() {
                                    &val["answers"]
                                } else {
                                    val
                                };
                                let vals: Vec<_> = if val.is_array() {
                                    array(val).iter().map(text).collect()
                                } else {
                                    val.as_str().into_iter().collect()
                                };
                                let choices = array(&f["options"]);
                                let mapped = |v: &str| {
                                    choices
                                        .iter()
                                        .find(|o| o["label"] == v || o["value"] == v)
                                        .map(|o| text(&o["value"]).to_owned())
                                };
                                if f["type"] == "codex" {
                                    let v = vals.first().copied().unwrap_or("");
                                    if let Some(choice) = mapped(v) {
                                        json!([choice, vals.get(1).copied().unwrap_or("")])
                                    } else {
                                        json!(["", v])
                                    }
                                } else {
                                    json!(vals
                                        .iter()
                                        .map(|v| mapped(v).unwrap_or_else(|| v.to_string()))
                                        .collect::<Vec<_>>())
                                }
                            })
                            .collect(),
                    );
                    ws.request("answer", args)?;
                } else {
                    let actions = permission(&card, &row["provider"]);
                    let a = array(&actions["actions"])
                        .iter()
                        .find(|a| {
                            a["behavior"] == response["behavior"]
                                && (a["id"] == response["selectedActionId"]
                                    || response["selectedActionId"].is_null()
                                        && array(&card["options"]).iter().any(|o| {
                                            o["id"] == a["id"]
                                                && !text(&o["kind"]).ends_with("_always")
                                        }))
                        })
                        .ok_or(DENY)?;
                    args["optionId"] = a["id"].clone();
                    ws.request("approve", args)?;
                }
                V::Null
            }
            _ => return Err(UNSUPPORTED.into()),
        })
    }

    fn timeline(&mut self, ws: &mut Workspace, m: &V, id: &str, agent: V) -> Res<V> {
        // Flush buffered tokens before taking a page. SQLite row ids span many sessions;
        // expose contiguous, per-conversation sequence numbers to the Paseo client.
        if ws.turns.contains_key(id) {
            ws.flush(id)?;
        }
        let mut count = ws
            .store
            .run("SELECT count(*) AS n FROM messages WHERE sessionId=?", [id])?;
        let total = count.pop().and_then(|v| v["n"].as_i64()).unwrap_or(0);
        let direction = text(&m["direction"]);
        let projection = self.projection.entry(id.to_owned()).or_default();
        let end = projection.end(total);
        let seq = m["cursor"]["seq"].as_i64().unwrap_or(end + 1);
        let cursor = projection.ordinal(seq, total);
        let stale = m["cursor"].is_object()
            && (m["cursor"]["epoch"] != self.epoch
                || seq > end
                || seq < 0
                || (direction == "after" && projection.end(cursor) != seq));
        let limit = m["limit"]
            .as_i64()
            .filter(|v| *v > 0)
            .unwrap_or(80)
            .min(200);
        let after = direction == "after" && !stale;
        let before = direction == "before" && !stale;
        let offset = if after {
            cursor.min(total)
        } else if before {
            (total + 1 - cursor).clamp(0, total)
        } else {
            0
        };
        let order = if after { "ASC" } else { "DESC" };
        // Allow room for starts and finishes. The byte limit also bounds very
        // long runs; clients join snapshots across windows by the same ID.
        let fetch = if m["projection"] == "canonical" {
            limit
        } else {
            2 * limit + 8
        };
        let mut rows=ws.store.run_budget(&format!("SELECT seq,role,text,sentAt FROM messages WHERE sessionId=? ORDER BY seq {order} LIMIT ? OFFSET ?"),
            params![id,fetch,offset],1024*1024)?;
        if !after {
            rows.reverse()
        }
        let first = if after {
            offset + 1
        } else {
            total - offset - rows.len() as i64 + 1
        };
        let last = first + rows.len() as i64 - 1;
        let entries:Vec<_>=rows.iter().enumerate().map(|(i,row)|{
            let n=first+i as i64;
            let from=projection.end(n-1)+1;
            let through=projection.end(n);
            json!({"provider":agent["provider"],"item":item(row),"timestamp":date(&row["sentAt"]),"seqStart":from,"seqEnd":through,
                "sourceSeqRanges":[{"startSeq":from,"endSeq":through}],"collapsed":["identity"]})
        }).collect();
        let entries = if m["projection"] == "canonical" {
            entries
        } else {
            project(entries, limit as usize, after)
        };
        let lo = entries
            .first()
            .and_then(|r| r["seqStart"].as_i64())
            .unwrap_or(projection.end(first - 1) + 1);
        let hi = entries
            .iter()
            .filter_map(|r| r["seqEnd"].as_i64())
            .max()
            .unwrap_or(projection.end(last));
        if hi == end {
            if let Some(row) = rows.last() {
                projection.last = Some((
                    row["seq"].as_i64().ok_or(DENY)?,
                    total,
                    text(&row["text"]).len(),
                ));
            }
        }
        let cursor = |n| {
            if entries.is_empty() {
                V::Null
            } else {
                json!({"epoch":self.epoch,"seq":n})
            }
        };
        Ok(message(
            "fetch_agent_timeline_response",
            json!({"agentId":id,"agent":agent,
            "direction":if after{"after"}else if before{"before"}else{"tail"},
            "projection":if m["projection"]=="canonical"{"canonical"}else{"projected"},"epoch":self.epoch,
            "reset":stale,"staleCursor":stale,"gap":false,"window":{"minSeq":if total>0{1}else{0},"maxSeq":end,"nextSeq":end+1},
            "startCursor":cursor(lo),"endCursor":cursor(hi),"hasOlder":lo>1,"hasNewer":hi<end,"entries":entries,"error":null}),
        ))
    }

    pub fn event(&mut self, e: &V) -> Vec<V> {
        if matches!(
            text(&e["type"]),
            "scratchpad" | "scratchpadTarget" | "scratchpadLink"
        ) {
            let mut out = Vec::new();
            if !self.s.full || (self.pad_subs.is_empty() && !self.pad_client) {
                return out;
            }
            let Ok(target) = with_hub(|ws| ws.pad_target()) else {
                return out;
            };
            let switched = e["type"] == "scratchpadTarget";
            let origin = e["_host"].as_str().unwrap_or("local");
            if !switched && origin != target {
                return out;
            }
            // Only expose revision hints. A target change or reconnect needs
            // a fresh read even if the previous revision happened to match.
            let hint = if e["type"] == "scratchpad" && e["revision"].is_number() {
                json!({"book":e["book"],"revision":e["revision"]})
            } else {
                json!({"refresh":true})
            };
            if self.pad_client && (switched || origin == "local") {
                out.push(message("lightningtext_scratchpad_changed", hint.clone()))
            }
            for id in &self.pad_subs {
                out.push(message(
                    "plugin.rpc.event",
                    json!({"subscriptionId":id,"event":hint}),
                ))
            }
            return out;
        }
        if e.get("_host").is_some() || e["type"] == "hosts" {
            return Vec::new();
        }
        let frames=with_hub(|ws|{
            let mut out=Vec::new();
            let kind=text(&e["type"]);
            if kind=="agents" && self.s.full {
                out.push(message("status",json!({"status":"daemon_config_changed","config":self.daemon_config(ws)?})));
            }
            if kind=="state"{
                self.s.catalog.refresh(ws)?;
                let providers=self.providers(ws);
                if providers!=self.last_providers {
                    out.push(message("providers_snapshot_update",json!({"entries":providers,"generatedAt":now()})));
                    self.last_providers=providers;
                }
                if self.quota_client {
                    let quotas=Self::provider_quotas(ws);
                    if quotas!=self.last_quotas {
                        out.push(message("lightningtext_provider_quotas_update",json!({"providers":quotas,"generatedAt":now()})));
                        self.last_quotas=quotas;
                    }
                }
                let all=self.list_agents(ws,&self.directory_filter)?;
                let mut old=std::mem::take(&mut self.previous);
                let mut known=std::mem::take(&mut self.known_projects);
                for project in self.s.catalog.projects(){
                    if !known.remove(&project.id){
                        out.push(message("project.update",json!({"kind":"upsert","project":project.descriptor()})));
                    }
                    self.known_projects.insert(project.id);
                }
                for key in known{out.push(message("project.update",json!({"kind":"remove","projectId":key})))}
                if let Some(id)=&self.workspace_sub{
                    let mut last=std::mem::take(&mut self.last_spaces);
                    let active;
                    let rows = if self.directory_filter["filter"]["archivedOnly"] == true {
                        active=self.agents(ws)?;
                        &active
                    } else {&all};
                    for w in self.workspaces(rows){
                        let key=text(&w["id"]).to_owned();
                        if last.remove(&key).as_ref()!=Some(&w){
                            out.push(message("workspace_update",json!({"kind":"upsert","workspace":w,"subscriptionId":id})));
                        }
                        self.last_spaces.insert(key,w);
                    }
                    for key in last.keys(){
                        out.push(message("workspace_update",json!({"kind":"remove","id":key,"subscriptionId":id})));
                    }
                }
                for a in all{
                    let key=text(&a["id"]).to_owned();
                    if old.remove(&key).as_ref()!=Some(&a){
                        let mut body=json!({"kind":"upsert","agent":a,"project":self.placement(&a)});
                        if let Some(id)=&self.directory_sub{body["subscriptionId"]=json!(id)}
                        out.push(message("agent_update",body));
                    }
                    self.previous.insert(key,a);
                }
                for id in old.keys(){
                    let mut body=json!({"kind":"remove","agentId":id});
                    if let Some(s)=&self.directory_sub{body["subscriptionId"]=json!(s)}
                    out.push(message("agent_update",body));
                }
                return Ok(out)
            }
            let id=text(&e["id"]);
            if id.is_empty()||!matches!(kind,"message"|"done"|"permission"|"resolved"|"compaction"|"usage"){return Ok(out)}
            let row=ws.store.session(id)?;
            if !self.allowed(ws,&row){return Ok(out)}
            if kind=="permission"{
                out.push(message("agent_permission_request",json!({"agentId":id,"request":permission(&e["permission"],&row["provider"])})))
            }else if kind=="resolved"{
                let resolution=if e["behavior"]=="allow"{json!({"behavior":"allow"})}else{json!({"behavior":"deny","message":"Closed in AI Hub"})};
                out.push(message("agent_permission_resolved",json!({"agentId":id,"requestId":e["requestId"],"resolution":resolution})))
            }else if self.timelines.as_ref().is_none_or(|ids|ids.contains(id)){
                let stream=|event:V|message("agent_stream",json!({"agentId":id,"event":event,"timestamp":now()}));
                let provider=&row["provider"];
                if kind=="usage"{
                    // In 0.21.5 usage_updated is internal, not a valid wire stream event.
                    let info=self.snapshot(ws,&row,&ws.provider_list());
                    out.push(message("agent_status",json!({"agentId":id,"status":info["status"],"info":info})));
                }else if kind=="compaction"{
                    // Transient status has no SQLite row or message cursor.
                    let status=if e["active"]==true{"loading"}else{"completed"};
                    out.push(stream(json!({"type":"timeline","provider":provider,"item":{"type":"compaction","status":status}})));
                }else if kind=="message"{
                    let m=&e["message"];
                    let projection=self.projection.entry(id.to_owned()).or_default();
                    let Some((seq,item))=projection.fragment(ws,id,m)? else{return Ok(out)};
                    if m["role"]=="user"{out.push(stream(json!({"type":"turn_started","provider":provider})))}
                    let mut frame=stream(json!({"type":"timeline","provider":provider,"item":item}));
                    frame["message"]["payload"]["seq"]=seq.into();
                    frame["message"]["payload"]["epoch"]=self.epoch.clone().into();
                    out.push(frame)
                }else{
                    let end=match text(&e["status"]){
                        "cancelled"|"interrupted"=>json!({"type":"turn_canceled","reason":"Cancelled","provider":provider}),
                        "error"=>json!({"type":"turn_failed","error":"AI Hub task failed","provider":provider}),
                        _=>{
                            let mut event=json!({"type":"turn_completed","provider":provider});
                            if let Some(tokens)=usage(&row){event["usage"]=tokens}
                            event
                        }
                    };
                    out.push(stream(end));
                }
            }
            Ok(out)
        }).unwrap_or_default();
        self.route(frames)
    }

    pub(super) fn route(&self, frames: Vec<V>) -> Vec<V> {
        if !self.owned {
            return frames;
        }
        // The SDK switches the entire channel out of legacy mode for plugin
        // subscriptions. Route chat streams and session events by owner too.
        let mut routed = Vec::new();
        for frame in frames {
            let msg = &frame["message"];
            let kind = text(&msg["type"]);
            let status;
            let (subs, key) = match kind {
                "agent_stream" => (&self.stream_subs, text(&msg["payload"]["agentId"])),
                "status" => {
                    status = format!("status.{}", text(&msg["payload"]["status"]));
                    (&self.event_subs, status.as_str())
                }
                _ => (&self.event_subs, kind),
            };
            let mut matched = false;
            for (id, keys) in subs {
                if keys.contains(key) {
                    let mut update = frame.clone();
                    update["message"]["payload"]["subscriptionId"] = id.clone().into();
                    routed.push(update);
                    matched = true
                }
            }
            if !matched {
                routed.push(frame)
            }
        }
        routed
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn binary_upload_only_accepts_scoped_blocks() {
        let header = br#"{"pluginId":"lightningtext-scratchpad","method":"upload"}"#;
        let mut frame = vec![0x22, 1, b'x', 0, header.len() as u8];
        frame.extend_from_slice(header);
        frame.extend_from_slice(
            format!("{}\n{}\n1024\n", "b".repeat(36), "a".repeat(64)).as_bytes(),
        );
        let input =
            |bytes: &[u8], full| pad_block(bytes, full).unwrap()["message"]["input"].clone();
        assert!(input(&frame, true).is_null());
        frame.extend_from_slice(&[10, 0, 255]);
        let block = input(&frame, true);
        assert_eq!(block["op"], "filePut");
        assert_eq!(block["offset"], 1024);
        assert_eq!(block["data"], "CgD/");
        let remote =
            json!({"type":"lightningtext_scratchpad_request","requestId":"id","input":block});
        let forwarded = host_block(&remote).unwrap();
        assert_eq!(pad_block(&forwarded, true).unwrap()["message"], remote);
        assert!(input(&forwarded, false).is_null());
        assert!(input(&frame, false).is_null());
        assert!(pad_block(&frame[..3], true).is_none());
        frame[5 + header.len() - 4] = b'X';
        assert!(input(&frame, true).is_null());
        frame[5..5 + header.len()].copy_from_slice(header);
        frame.resize(262500, 1);
        assert!(input(&frame, true).is_null());
    }

    #[test]
    fn legacy_tools_are_never_assistant_text() {
        let row =
            json!({"seq":7,"role":"tool","text":"#1 read\n#2 bash\n↳ #1 Output \"ok\"\n✕ #2\n"});
        let call = item(&row);
        assert_eq!(call["type"], "tool_call");
        assert_eq!(call["status"], "failed");
        assert_eq!(call["detail"]["output"], row["text"]);
        assert_eq!(call["callId"], "legacy-7");
        assert!(call.get("text").is_none());
        let secret = item(&json!({"seq":9,"role":"tool","text":"password=private"}));
        assert!(!secret.to_string().contains("private"));
        assert_eq!(
            item(&json!({"seq":7,"role":"assistant","text":row["text"]}))["type"],
            "assistant_message"
        );
    }
    #[test]
    fn overlapping_sources_do_not_leave_cursor_gaps() {
        let rows: Vec<_> = ["a", "b", "a", "b", "c"]
            .iter()
            .enumerate()
            .map(|(i, id)| {
                let seq = i + 1;
                json!({"seqStart":seq,"seqEnd":seq,"item":{"type":"tool_call","callId":id},
            "sourceSeqRanges":[{"startSeq":seq,"endSeq":seq}]})
            })
            .collect();
        let page = project(rows.clone(), 1, true);
        assert_eq!(page.len(), 2);
        assert_eq!(page[0]["seqEnd"], 3);
        assert_eq!(page[1]["seqEnd"], 4);
        assert_eq!(project(rows.clone(), 1, false)[0]["seqStart"], 5);
        assert_eq!(project(rows, 2, false).len(), 3);
    }
    #[test]
    fn lightningtext_quota_entries_keep_only_quota_fields() {
        let rows = Session::quota_entries(vec![
            json!({"id":"codex","name":"Codex","models":["m"],"token":"secret",
                "quotas":[{"label":"5h","remaining":80,"reset":1.0}],"quotaAt":12.5}),
            json!({"id":"claude","name":"Claude"}),
        ]);
        assert_eq!(
            rows,
            json!([
                {"id":"codex","quotas":[{"label":"5h","remaining":80,"reset":1.0}],"quotaAt":12.5},
                {"id":"claude","quotas":[],"quotaAt":null}
            ])
        );
    }
}
