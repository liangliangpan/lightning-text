//! Validation and conversion between protocol-specific questions and ephemeral display cards.
//! The UI never sets RPC ids or supplies the choice payload granted to a harness.
use super::*;

#[derive(Clone, Copy, PartialEq)]
pub(super) enum Kind {
    Codex,
    Form,
    Choice,
    Message,
}

fn fields(kind: Kind, p: &V) -> Option<(Vec<V>, String)> {
    let mut fields = vec![];
    let mut title = String::new();
    match kind {
        Kind::Codex | Kind::Message => {
            let list = p["questions"].as_array()?;
            if list.is_empty() || list.len() > 32 {
                return None;
            }
            for (i, q) in list.iter().enumerate() {
                let message = kind == Kind::Message;
                let id = if message {
                    i.to_string()
                } else {
                    q["id"].as_str()?.to_owned()
                };
                let text = q[if message { "title" } else { "question" }].as_str()?;
                if id.is_empty() || text.is_empty() {
                    return None;
                }
                let mut choices = vec![];
                if !q["options"].is_null() {
                    for o in q["options"].as_array()? {
                        let label = if message {
                            o.as_str()?
                        } else {
                            o["label"].as_str()?
                        };
                        choices.push(
                            json!({"value":label,"label":label,"detail":s(&o["description"])}),
                        );
                    }
                }
                fields.push(
                    json!({"id":id,"title":s(&q["header"]),"text":text,"type":"codex",
                    "secret":q["isSecret"]==true,"other":message||q["isOther"]==true,
                    "required":true,"options":choices}),
                );
            }
        }
        Kind::Choice => {
            let t = p.get("toolCall")?;
            let mut options = vec![];
            for o in p["options"].as_array()? {
                let id = o["optionId"].as_str()?;
                let label = o["name"].as_str()?;
                if label.is_empty() {
                    return None;
                }
                options.push(json!({"value":id,"label":label}));
            }
            if options.is_empty() {
                return None;
            }
            let text = t["rawInput"]["question"].as_str().unwrap_or(s(&t["title"]));
            let parts = std::iter::once(text)
                .chain(arr(&t["content"]).iter().map(|p| s(&p["content"]["text"])))
                .filter(|p| !p.is_empty())
                .collect::<Vec<_>>()
                .join("\n");
            fields.push(json!({"id":"choice","type":"string","required":true,"options":options,"text":parts}));
        }
        Kind::Form => {
            let schema = &p["requestedSchema"];
            if p["mode"].as_str().unwrap_or("form") != "form"
                || p.get("url").is_some()
                || schema["type"] != "object"
            {
                return None;
            }
            title = s(&p["message"]).to_owned();
            let props = schema["properties"].as_object()?;
            if props.len() > 32 || arr(&schema["required"]).len() > 32 {
                return None;
            }
            let required = arr(&schema["required"])
                .iter()
                .map(V::as_str)
                .collect::<Option<Vec<_>>>()?;
            // Keep required fields in schema order, then list the optional fields.
            for id in required.iter().copied().chain(
                props
                    .keys()
                    .map(String::as_str)
                    .filter(|k| !required.contains(k)),
            ) {
                let f = props.get(id)?;
                let ty = f["type"].as_str()?;
                if !matches!(ty, "string" | "boolean" | "integer" | "number" | "array") {
                    return None;
                }
                let mut row = json!({"id":id,"title":f["title"].as_str().unwrap_or(id),"text":s(&f["description"]),"type":ty,"required":required.contains(&id)});
                for key in [
                    "minLength",
                    "maxLength",
                    "minimum",
                    "maximum",
                    "minItems",
                    "maxItems",
                    "format",
                ] {
                    if let Some(v) = f.get(key) {
                        row[key] = v.clone()
                    }
                }
                let items = if ty == "array" { &f["items"] } else { f };
                let mut choices = vec![];
                if let Some(values) = items.get("enum") {
                    for (i, v) in values.as_array()?.iter().enumerate() {
                        let val = v.as_str()?;
                        choices.push(json!({"value":val,"label":items["enumNames"][i].as_str().unwrap_or(val)}));
                    }
                } else if let Some(list) = items.get("oneOf").or_else(|| items.get("anyOf")) {
                    for o in list.as_array()? {
                        let val = o["const"].as_str()?;
                        choices.push(json!({"value":val,"label":o["title"].as_str().unwrap_or(val),"detail":s(&o["description"])}));
                    }
                }
                if ty == "array" && choices.is_empty() {
                    return None;
                }
                row["options"] = V::Array(choices);
                fields.push(row)
            }
            if fields.is_empty() && title.is_empty() {
                return None;
            }
        }
    };
    Some((fields, title))
}

pub(super) fn card(kind: Kind, p: &V, source: &str) -> Option<V> {
    if serde_json::to_vec(p).ok()?.len() > 128 << 10 {
        return None;
    }
    let (fields, title) = fields(kind, p)?;
    let mut ids = HashSet::new();
    for field in &fields {
        if !ids.insert(field["id"].as_str()?) || arr(&field["options"]).len() > 100 {
            return None;
        }
        let mut unique = HashSet::new();
        for o in arr(&field["options"]) {
            let value = o["value"].as_str()?;
            if value.is_empty() || !unique.insert(value) {
                return None;
            }
        }
    }
    Some(
        json!({"id":uuid(),"kind":"question","source":source,"text":title,"fields":fields,
        "form":kind==Kind::Form,"message":kind==Kind::Message,
        "blocking":kind!=Kind::Message&&(kind!=Kind::Codex||p["isBlocking"]!=false)}),
    )
}
pub(super) fn cancelled(card: &V) -> V {
    if card["form"] == true {
        json!({"action":"cancel"})
    } else if card["fields"][0]["id"] == "choice" && card["fields"][0]["type"] == "string" {
        json!({"outcome":{"outcome":"cancelled"}})
    } else {
        json!({"answers":{}})
    }
}

pub fn question_response(card: &V, input: &V) -> Res<V> {
    let form = card["form"] == true;
    match s(&input["decision"]) {
        "cancel" => return Ok(cancelled(card)),
        "decline" if form => return Ok(json!({"action":"decline"})),
        "accept" => {}
        _ => return Err(INVALID.into()),
    }
    let values = input["values"].as_array().ok_or(INVALID)?;
    let fields = card["fields"].as_array().ok_or(INVALID)?;
    if values.len() != fields.len() {
        return Err(INVALID.into());
    }
    let mut budget = 64 << 10;
    let mut content = json!({});
    for (row, answers) in fields.iter().zip(values) {
        let id = row["id"].as_str().ok_or(INVALID)?;
        let ty = s(&row["type"]);
        let a = answers
            .as_array()
            .ok_or(INVALID)?
            .iter()
            .map(V::as_str)
            .collect::<Option<Vec<_>>>()
            .ok_or(INVALID)?;
        let bytes = a.iter().map(|v| v.len()).sum::<usize>();
        if bytes > budget {
            return Err(LIMIT.into());
        }
        budget -= bytes;
        let choices = arr(&row["options"])
            .iter()
            .map(|v| s(&v["value"]))
            .collect::<HashSet<_>>();
        if ty == "codex" {
            if a.len() != 2 {
                return Err(INVALID.into());
            }
            let mut result = vec![];
            if !a[0].is_empty() {
                if !choices.contains(a[0]) {
                    return Err(INVALID.into());
                }
                result.push(a[0].to_owned())
            }
            if !a[1].trim().is_empty() {
                result.push(if card["message"] == true {
                    a[1].to_owned()
                } else {
                    format!("user_note: {}", a[1])
                })
            }
            if result.is_empty() {
                return Err(INVALID.into());
            }
            content[id] = json!({"answers":result});
            continue;
        }
        if a.is_empty() && row["required"] != true {
            continue;
        }
        if ty == "array" {
            let n = a.len() as i64;
            if n < row["minItems"].as_i64().unwrap_or(0)
                || n > row["maxItems"].as_i64().unwrap_or(choices.len() as i64)
                || a.iter().any(|v| !choices.contains(v))
                || a.iter().collect::<HashSet<_>>().len() != a.len()
            {
                return Err(INVALID.into());
            }
            content[id] = answers.clone();
            continue;
        }
        if a.len() != 1 || !choices.is_empty() && !choices.contains(a[0]) {
            return Err(INVALID.into());
        }
        let val = a[0];
        if !form {
            return Ok(json!({"outcome":{"outcome":"selected","optionId":val}}));
        }
        content[id] = match ty {
            "boolean" => json!(val.parse::<bool>().map_err(|_| INVALID)?),
            "integer" | "number" => {
                let n = val.parse::<f64>().map_err(|_| INVALID)?;
                if !n.is_finite()
                    || n < row["minimum"].as_f64().unwrap_or(f64::NEG_INFINITY)
                    || n > row["maximum"].as_f64().unwrap_or(f64::INFINITY)
                {
                    return Err(INVALID.into());
                }
                if ty == "integer" {
                    json!(val.parse::<i64>().map_err(|_| INVALID)?)
                } else {
                    json!(n)
                }
            }
            _ => {
                let n = val.chars().count() as i64;
                if n < row["minLength"].as_i64().unwrap_or(0)
                    || n > row["maxLength"].as_i64().unwrap_or(i64::MAX)
                {
                    return Err(INVALID.into());
                }
                json!(val)
            }
        };
    }
    Ok(if form {
        json!({"action":"accept","content":content})
    } else {
        json!({"answers":content})
    })
}
