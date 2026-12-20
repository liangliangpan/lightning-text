//! A command-line client for the active turn. Never read the workspace DB here.
use super::LIMIT;
use crate::{ipc::cli_request, Res, V};
use serde_json::json;
use std::{
    env,
    io::{self, BufRead, Read, Write},
    process,
};
use uuid::Uuid;

const USAGE: &str = r#"aihub ask QUESTION [CHOICE ...] [--json] (active DeepSeek Harness or DSH Desktop only)
aihub workspace status | bind PATH | reset
aihub agents | tasks | status ID | wait ID | result ID | cancel ID
aihub run NAME QUERY [--async] [--timeout SECONDS] [--cwd DIR]
aihub run --temp t1 QUERY [--title TITLE]
aihub run --harness ID [--model ID] [--effort LEVEL] QUERY [--title TITLE]
aihub run --resume-session-id SESSION_ID QUERY [--title TITLE]
Any run accepts --stdin instead of QUERY, --async, --timeout and --cwd.
Add --json for structured output. Requires an authorized AI Hub session."#;

fn parse(args: &[String], input: impl Read) -> Res<V> {
    let mut iter = args.iter().map(String::as_str);
    let op = iter.next().ok_or(USAGE)?;
    let mut options = json!({"op":op});
    let mut rest = Vec::new();
    while let Some(arg) = iter.next() {
        match arg {
            "--json" => {}
            "--async" | "--stdin" => options[&arg[2..]] = V::Bool(true),
            "--resume-session-id" | "--resumeSessionId" => {
                let id = iter.next().ok_or(USAGE)?;
                if op != "run"
                    || !options["resumeSessionId"].is_null()
                    || Uuid::try_parse(id).is_err()
                {
                    return Err(USAGE.into());
                }
                options["resumeSessionId"] = json!(id);
            }
            "--temp" | "--harness" | "--model" | "--effort" | "--title" => {
                let key = &arg[2..];
                let value = iter.next().ok_or(USAGE)?;
                if op != "run"
                    || !options[key].is_null()
                    || value.is_empty()
                    || value.starts_with("--")
                {
                    return Err(USAGE.into());
                }
                options[key] = json!(value);
            }
            "--cwd" => {
                let dir = env::current_dir()
                    .map_err(|_| USAGE)?
                    .join(iter.next().ok_or(USAGE)?);
                options["cwd"] = json!(dir.to_str().ok_or(USAGE)?);
            }
            "--timeout" => {
                let seconds = iter
                    .next()
                    .and_then(|s| s.parse::<u64>().ok())
                    .filter(|v| (1..=7200).contains(v))
                    .ok_or(USAGE)?;
                options["timeout"] = json!(seconds);
            }
            "--" => {
                rest.extend(iter.map(str::to_owned));
                break;
            }
            _ if arg.starts_with("--") => return Err(USAGE.into()),
            _ => rest.push(arg.to_owned()),
        }
    }
    match op {
        "workspace" if options.as_object().is_some_and(|o| o.len() == 1) => {
            match rest.as_slice() {
                [op] if matches!(op.as_str(), "status" | "reset") => {}
                [op, path] if op == "bind" && !path.is_empty() => {
                    let path = env::current_dir().map_err(|_| USAGE)?.join(path);
                    options["path"] = json!(path.to_str().ok_or(USAGE)?);
                }
                _ => return Err(USAGE.into()),
            }
            options["action"] = json!(rest[0]);
        }
        "ask" => {
            if rest.is_empty() || rest.len() > 21 || options.as_object().ok_or(USAGE)?.len() != 1 {
                return Err(USAGE.into());
            }
            options["question"] = V::String(rest.remove(0));
            options["choices"] = json!(rest);
        }
        "agents" | "tasks" if rest.is_empty() => {}
        "status" | "wait" | "result" | "cancel" if rest.len() == 1 => {
            options["id"] = json!(rest[0])
        }
        "run" => {
            let selectors = ["temp", "harness", "resumeSessionId"]
                .iter()
                .filter(|&&key| options.get(key).is_some())
                .count();
            if selectors > 1
                || (options["harness"].is_null()
                    && (!options["model"].is_null() || !options["effort"].is_null()))
            {
                return Err(USAGE.into());
            }
            if options["stdin"] == true {
                if rest.len() != 1 - selectors {
                    return Err(USAGE.into());
                }
                let mut bytes = Vec::new();
                input
                    .take(524289)
                    .read_to_end(&mut bytes)
                    .map_err(|_| USAGE)?;
                if bytes.len() > 524288 {
                    return Err(LIMIT.into());
                }
                rest.push(String::from_utf8(bytes).map_err(|_| USAGE)?);
                options.as_object_mut().ok_or(USAGE)?.remove("stdin");
            }
            if rest.len() != 2 - selectors {
                return Err(USAGE.into());
            }
            if selectors == 0 {
                options["agent"] = json!(rest[0]);
            }
            options["query"] = V::String(rest.pop().ok_or(USAGE)?);
        }
        _ => return Err(USAGE.into()),
    }
    Ok(options)
}

fn run(args: &[String], structured: bool) -> Res<i32> {
    let response = cli_request(parse(args, io::stdin().lock())?)?;
    if let Some(error) = response["error"].as_str() {
        return Err(error.to_owned());
    }
    let result = response
        .get("result")
        .filter(|r| r.is_object())
        .ok_or("Missing result")?;
    if let Some(body) = result["text"].as_str().filter(|_| !structured) {
        if let (Some(session), Some(task)) =
            (result["sessionId"].as_str(), result["taskId"].as_str())
        {
            println!("sessionId={session} taskId={task}");
        }
        println!("{body}");
    } else {
        println!("{result}")
    }
    let failed = matches!(
        result["status"].as_str(),
        Some("error" | "interrupted" | "cancelled" | "timeout")
    );
    Ok(i32::from(failed && args[0] != "cancel"))
}

pub fn cli(args: Vec<String>) -> ! {
    match args.first().map(String::as_str) {
        Some("--codex-tools") => {
            process::exit(serve_codex(args.get(1).map_or("named", String::as_str)))
        }
        None | Some("help" | "--help" | "-h") => {
            println!("{USAGE}");
            process::exit(0)
        }
        _ => {}
    }
    let structured = args.iter().any(|arg| arg == "--json");
    match run(&args, structured) {
        Ok(code) => process::exit(code),
        Err(error) => {
            if structured {
                println!("{}", json!({"error":error}))
            } else {
                eprintln!("{error}")
            }
            process::exit(1)
        }
    }
}

// The same tool contract applies to Codex dynamic tools and the MCP adapter.
pub fn collaboration_tool(kind: &str) -> V {
    let mut fields = json!({
        "op":{"type":"string","enum":["run","agents","status","tasks","wait","result","cancel"]},
        "query":{"type":"string"},"title":{"type":"string"},"id":{"type":"string"},
        "async":{"type":"boolean"},"timeout":{"type":"integer"},"cwd":{"type":"string"},
        "resumeSessionId":{"type":"string"}
    });
    let mut choices = vec!["resumeSessionId for the same conversation"];
    if kind.contains("named") {
        fields["agent"] = json!({"type":"string"});
        choices.push("agent");
    }
    if kind.contains("temporary") {
        for key in ["temp", "harness", "model", "effort"] {
            fields[key] = json!({"type":"string"});
        }
        choices.extend(["temp", "harness with exact model/effort (omit defaults)"]);
    }
    let description = format!(
        "For run provide query and one selector ({}). wait, result, status and cancel require id.",
        choices.join(" or ")
    );
    json!({"name":"aihub","type":"function","description":description,
        "inputSchema":{"type":"object","required":["op"],"additionalProperties":false,"properties":fields}})
}

fn mcp_response(kind: &str, msg: &V) -> Option<V> {
    let id = msg.get("id")?;
    let params = &msg["params"];
    let mut frame = json!({"id":id,"jsonrpc":"2.0"});
    match msg["method"].as_str()? {
        "initialize" => {
            frame["result"] = json!({
                "protocolVersion":params["protocolVersion"].as_str().unwrap_or("2025-03-26"),
                "serverInfo":{"name":"aihub","version":"1.7"},"capabilities":{"tools":{}}
            })
        }
        "ping" => frame["result"] = json!({}),
        "tools/list" => {
            let mut tool = collaboration_tool(kind);
            tool.as_object_mut()?.remove("type");
            frame["result"] = json!({"tools":[tool]});
        }
        "tools/call" if params["name"] == "aihub" && params["arguments"].is_object() => {
            let response =
                cli_request(params["arguments"].clone()).unwrap_or_else(|e| json!({"error":e}));
            let payload = response.get("result").unwrap_or(&response);
            frame["result"] = json!({"isError":response.get("error").is_some(),
                "content":[{"type":"text","text":payload.to_string()}]});
        }
        "tools/call" => frame["error"] = json!({"code":-32602,"message":"Bad arguments"}),
        _ => frame["error"] = json!({"code":-32601,"message":"Unknown method"}),
    }
    Some(frame)
}

// Resumed Codex threads cannot register new dynamic tools. Expose the same
// per-turn operations over a private, bounded stdio MCP server.
fn serve_codex(kind: &str) -> i32 {
    if env::var_os("AIHUB_GRANT").is_none() {
        return 1;
    }
    let mut stdin = io::stdin().lock();
    let mut stdout = io::stdout().lock();
    let mut line = Vec::new();
    loop {
        line.clear();
        match stdin
            .by_ref()
            .take((4 << 20) + 1)
            .read_until(b'\n', &mut line)
        {
            Ok(0) => return 0,
            Ok(n) if n <= (4 << 20) + 1 && line.last() == Some(&b'\n') => {}
            _ => return 1,
        }
        if let Ok(msg) = serde_json::from_slice::<V>(&line) {
            if let Some(response) = mcp_response(kind, &msg) {
                if writeln!(stdout, "{response}")
                    .and_then(|_| stdout.flush())
                    .is_err()
                {
                    return 1;
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn request(args: &str, input: &[u8]) -> Res<V> {
        parse(
            &args
                .split_whitespace()
                .map(str::to_owned)
                .collect::<Vec<_>>(),
            input,
        )
    }
    #[test]
    fn strict_selector_and_input() {
        assert_eq!(
            request("run Review --stdin --json", b"two\nlines").unwrap(),
            json!({"op":"run","agent":"Review","query":"two\nlines"})
        );
        assert_eq!(
            request(
                "run --harness codex --effort high --title Review --async -- --x",
                b""
            )
            .unwrap(),
            json!({"op":"run","harness":"codex","effort":"high","title":"Review","async":true,"query":"--x"})
        );
        let key = super::super::new_id();
        assert_eq!(
            request(&format!("run --resume-session-id {key} check"), b"").unwrap()
                ["resumeSessionId"],
            key
        );
        assert_eq!(
            request("run --temp t1 --stdin", &vec![0x41; 524289]).unwrap_err(),
            LIMIT
        );
        for invalid in [
            "run --model other Review question",
            "run --temp t1 --harness dsh question",
            "run --temp t1 --temp t2 q",
            "run --resume-session-id foo hi",
            "run --harness codex",
            "ask question --async",
            "wait task --timeout 0",
        ] {
            assert!(request(invalid, &[]).is_err(), "{invalid}");
        }
    }
    #[test]
    fn mcp_advertises_only_whitelisted_selectors() {
        let list = json!({"jsonrpc":"2.0","method":"tools/list","id":42});
        for (kind, named, temp) in [
            ("named", true, false),
            ("temporary", false, true),
            ("named-temporary", true, true),
        ] {
            let frame = mcp_response(kind, &list).unwrap();
            assert_eq!(frame["id"], 42);
            let tool = &frame["result"]["tools"][0];
            assert!(tool.get("type").is_none());
            let fields = &tool["inputSchema"]["properties"];
            assert_eq!(fields.get("agent").is_some(), named);
            assert_eq!(fields.get("temp").is_some(), temp);
            assert_eq!(fields.get("harness").is_some(), temp);
            assert!(fields.get("resumeSessionId").is_some());
        }
    }
}
