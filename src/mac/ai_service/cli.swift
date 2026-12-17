import Darwin
import Foundation

func jsonText(_ object: Any) throws -> String {
    String(
        decoding: try JSONSerialization.data(
            withJSONObject: object, options: [.withoutEscapingSlashes, .sortedKeys]),
        as: UTF8.self)
}

// Short-lived client of the already running service. Never open SQLite here.
enum AgentCLI {
    static let usage = """
        aihub ask QUESTION [CHOICE ...] [--json] (active DeepSeek Harness only)
        aihub agents | tasks | status ID | wait ID | result ID | cancel ID
        aihub run NAME QUERY [--async] [--timeout SECONDS] [--cwd DIR]
        aihub run --temp t1 QUERY [--title TITLE]
        aihub run --harness ID [--model ID] [--effort LEVEL] QUERY [--title TITLE]
        aihub run --resume-session-id SESSION_ID QUERY [--title TITLE]
        Any run accepts --stdin instead of QUERY, --async, --timeout and --cwd.
        Add --json for structured output. Requires an authorized AI Hub session.
        """
    static func run(_ args: [String]) -> Never {
        if args.first == "--codex-tools" { serveCodex(args.dropFirst().first ?? "named") }
        let json = args.contains("--json")
        func fail(_ reason: String) -> Never {
            if json {
                print((try? jsonText(["error": reason])) ?? "{}")
            } else {
                FileHandle.standardError.write(Data((reason + "\n").utf8))
            }
            exit(1)
        }
        guard let op = args.first, !["help", "--help", "-h"].contains(op) else {
            print(usage)
            exit(0)
        }
        do {
            var opts: Object = ["op": op]
            var rest = [String]()
            var it = args.dropFirst().makeIterator()
            while let arg = it.next() {
                switch arg {
                case "--json": break
                case "--async", "--stdin": opts[String(arg.dropFirst(2))] = true
                case "--resume-session-id", "--resumeSessionId":
                    guard op == "run", opts["resumeSessionId"] == nil, let value = it.next(),
                        UUID(uuidString: value) != nil
                    else { fail(usage) }
                    opts["resumeSessionId"] = value
                case "--temp", "--harness", "--model", "--effort", "--title":
                    let key = String(arg.dropFirst(2))
                    guard op == "run", opts[key] == nil, let value = it.next(), !value.isEmpty,
                        !value.hasPrefix("--")
                    else { fail(usage) }
                    opts[key] = value
                case "--cwd":
                    guard let dir = it.next() else { fail(usage) }
                    opts["cwd"] = URL(fileURLWithPath: dir).standardizedFileURL.path
                case "--timeout":
                    guard let value = it.next(), let seconds = Int(value), (1...7200).contains(seconds) else {
                        fail(usage)
                    }
                    opts["timeout"] = seconds
                case "--": while let value = it.next() { rest.append(value) }
                default:
                    guard !arg.hasPrefix("--") else { fail(usage) }
                    rest.append(arg)
                }
            }
            switch op {
            case "ask":
                guard let question = rest.first, rest.count <= 21, opts.count == 1 else { fail(usage) }
                opts["question"] = question
                opts["choices"] = Array(rest.dropFirst())
            case "agents", "tasks": guard rest.isEmpty else { fail(usage) }
            case "status", "wait", "result", "cancel":
                guard rest.count == 1 else { fail(usage) }
                opts["id"] = rest[0]
            case "run":
                let selectors = ["temp", "harness", "resumeSessionId"].filter { opts[$0] != nil }
                let explicit = !selectors.isEmpty
                guard selectors.count <= 1,
                    opts["harness"] != nil || (opts["model"] == nil && opts["effort"] == nil)
                else { fail(usage) }
                if opts["stdin"] != nil {
                    guard rest.count == (explicit ? 0 : 1) else { fail(usage) }
                    var data = Data()
                    while let part = try FileHandle.standardInput.read(upToCount: 32768), !part.isEmpty {
                        guard data.count + part.count <= 524288 else { fail("AI_LIMIT") }
                        data.append(part)
                    }
                    guard let text = String(data: data, encoding: .utf8) else { fail(usage) }
                    rest.append(text)
                }
                guard rest.count == (explicit ? 1 : 2) else { fail(usage) }
                if !explicit { opts["agent"] = rest[0] }
                opts["query"] = rest.last
                opts["stdin"] = nil
            default: fail(usage)
            }
            let response = try request(opts)
            if let error = response["error"] as? String { fail(error) }
            guard let result = response["result"] as? Object else { fail("Missing result") }
            if !json, let body = result["text"] as? String {
                if let session = result["sessionId"] as? String, let task = result["taskId"] as? String {
                    print("sessionId=\(session) taskId=\(task)")
                }
                print(body)
            } else {
                print(try jsonText(result))
            }
            exit(
                ["error", "interrupted", "cancelled", "timeout"].contains(result["status"] as? String ?? "")
                    && op != "cancel" ? 1 : 0)
        } catch { fail(error.localizedDescription) }
    }

    private static func request(_ opts: Object) throws -> Object {
        let env = ProcessInfo.processInfo.environment
        let asking = opts["op"] as? String == "ask"
        guard let root = env["AIHUB_HOME"], let token = env[asking ? "AIHUB_INPUT" : "AIHUB_GRANT"] else { throw WorkspaceError.forbidden }
        let fd = open(root, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw WorkspaceError.unavailable }
        defer { close(fd) }
        guard let link = try HubSocket(root: fd).client() else { throw WorkspaceError.unavailable }
        var pid: pid_t = 0
        var length = socklen_t(MemoryLayout.size(ofValue: pid))
        guard getsockopt(link.fileDescriptor, SOL_LOCAL, LOCAL_PEERPID, &pid, &length) == 0,
            HubSocket.trusted(link.fileDescriptor, peer: pid, executable: "LightningTextAI")
        else { throw WorkspaceError.forbidden }
        let packet: Object = ["request": "cli", "action": asking ? "ask" : "delegate", "grant": token, "options": opts]
        try link.write(contentsOf: Data((try jsonText(packet) + "\n").utf8))
        var data = Data()
        while data.count < 8 << 20 {
            let bytes = link.availableData
            guard !bytes.isEmpty else { throw WorkspaceError.unavailable }
            data.append(bytes)
            if data.last == 10, let frame = try JSONSerialization.jsonObject(with: data) as? Object { return frame }
        }
        throw WorkspaceError.limit
    }

    // thread/resume cannot register dynamicTools. A private stdio MCP adapter
    // gives pre-existing Codex threads the same tool without changing user config.
    private static func serveCodex(_ kind: String) -> Never {
        guard ProcessInfo.processInfo.environment["AIHUB_GRANT"] != nil else { exit(1) }
        HubSocket.read(.standardInput, limit: 4 << 20) { data in
            guard let msg = try? JSONSerialization.jsonObject(with: data) as? Object, let key = msg["id"] else {
                return
            }
            var frame: Object = ["id": key, "jsonrpc": "2.0"]
            let params = msg["params"] as? Object ?? [:]
            switch msg["method"] as? String {
            case "initialize":
                frame["result"] =
                    [
                        "protocolVersion": params["protocolVersion"] as? String ?? "2025-03-26",
                        "serverInfo": ["name": "aihub", "version": "1.7"], "capabilities": ["tools": Object()],
                    ] as Object
            case "ping": frame["result"] = Object()
            case "tools/list": frame["result"] = ["tools": [collaborationTool(kind).filter { $0.key != "type" }]]
            case "tools/call":
                guard params["name"] as? String == "aihub", let opts = params["arguments"] as? Object else {
                    frame["error"] = ["code": -32602, "message": "Bad arguments"] as Object
                    break
                }
                let result: Object
                do { result = try request(opts) } catch { result = ["error": error.localizedDescription] }
                let payload = (try? jsonText(result["result"] ?? result)) ?? "AI_LIMIT"
                frame["result"] =
                    ["isError": result["error"] != nil, "content": [["type": "text", "text": payload]]] as Object
            default: frame["error"] = ["code": -32601, "message": "Unknown method"] as Object
            }
            if let response = try? jsonText(frame) {
                print(response)
                fflush(stdout)
            }
        }
        exit(0)
    }
}
