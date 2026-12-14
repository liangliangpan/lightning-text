import AppKit

extension MainWindowController {
    @objc func openSample(_ item: NSMenuItem) {
        guard let name = item.representedObject as? String else { return }
        let sample: String
        switch name {
        case "server.log":
            sample = "INFO  request=LT-42 GET /orders\nWARN  request=LT-42 retry=1\nERROR request=LT-42 timeout\nINFO  request=LT-43 status=200\n"
        case "before.json": sample = #"{"status":"pending","order":42,"items":[{"name":"Coffee","qty":1}]}"#
        case "after.json": sample = #"{"order":42,"status":"paid","items":[{"name":"Coffee","qty":2}]}"#
        case "notes.md":
            sample = T("# Incident notes\n\n## Request LT-42\n\n- [x] Locate the timeout\n- [ ] Compare the responses\n\n## Findings\n\nThe order is now **paid**.\n",
                       "# 排查记录\n\n## 请求 LT-42\n\n- [x] 定位超时\n- [ ] 比较响应\n\n## 结论\n\n订单已**支付**。\n")
        default: return
        }
        let doc = Document(string: sample)
        doc.syntax = SyntaxRegistry.syntax(forURL: URL(fileURLWithPath: name))
        addTab(document: doc)
    }

    @objc func openProjectPage(_ item: NSMenuItem) {
        let base = "https://github.com/" + GitHubUpdate.repository
        guard let kind = item.representedObject as? String else { return }
        if kind == "repository" || kind == "issues" {
            openExternalLink(URL(string: kind == "issues" ? base + "/issues" : base)!)
            return
        }
        guard kind == "bug" || kind == "feature" else { return }
        let bug = kind == "bug"
        let body = bug ? "LightningText \(AppVersion.current.label)\n\n" +
            T("## Steps to reproduce\n\n## Expected result\n\n## Actual result\n\nPlease remove sensitive data.",
              "## 复现步骤\n\n## 预期结果\n\n## 实际结果\n\n请移除敏感信息。")
            : T("## Use case\n\n## Proposed change\n\n", "## 使用场景\n\n## 功能建议\n\n")
        var components = URLComponents(string: base + "/issues/new")!
        components.queryItems = [URLQueryItem(name: "title", value: bug ? "[Bug] " : "[Feature] "),
                                 URLQueryItem(name: "body", value: body)]
        if let url = components.url { openExternalLink(url) }
    }
}
