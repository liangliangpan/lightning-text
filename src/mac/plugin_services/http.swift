import Foundation

/// Deliberately isolated from both the editor's credentials and WebKit.
final class Worker: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private var session: URLSession?
    private var reply: (([String: Any]) -> Void)?
    private var buffer = Data()
    private var exceeded = false

    func start(_ payload: Data, reply: @escaping ([String: Any]) -> Void) {
        guard payload.count <= PluginLimits.request + 65536,
              let spec = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
              let raw = spec["url"] as? String, raw.utf8.count <= 16384,
              let url = URL(string: raw), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil,
              let method = spec["method"] as? String,
              ["GET","HEAD","POST","PUT","PATCH","DELETE","OPTIONS"].contains(method),
              let headers = spec["headers"] as? [String: String], headers.count <= 128,
              let body = spec["body"] as? String, body.utf8.count <= PluginLimits.request,
              body.isEmpty || (method != "GET" && method != "HEAD")
        else { reply(["error":"INVALID_REQUEST"]); return }

        var request = URLRequest(url: url)
        request.httpMethod = method
        for (key, value) in headers {
            guard key.range(of: #"^[a-zA-Z0-9!#$%&'*+.^_\x60|~-]{1,128}\z"#, options: .regularExpression) != nil,
                  value.utf8.count <= 16384, value.rangeOfCharacter(from: .controlCharacters) == nil,
                  !["host","connection","content-length","transfer-encoding","upgrade","proxy-authorization","proxy-connection","te","trailer"].contains(key.lowercased())
            else { reply(["error":"INVALID_HEADER"]); return }
            request.setValue(value, forHTTPHeaderField: key)
        }
        if !body.isEmpty { request.httpBody = Data(body.utf8) }
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForResource = PluginLimits.timeout
        config.timeoutIntervalForRequest = PluginLimits.timeout
        self.reply = reply
        let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        self.session = session
        session.dataTask(with: request).resume()
    }

    func cancel() { session?.invalidateAndCancel() }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard data.count <= PluginLimits.response - buffer.count else {
            exceeded = true
            dataTask.cancel()
            return
        }
        buffer.append(data)
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        defer { reply = nil }
        if exceeded { reply?(["error":"RESPONSE_TOO_LARGE"]); return }
        if let error {
            reply?(["error": (error as? URLError)?.code == .timedOut ? "TIMEOUT" : "NETWORK_ERROR",
                    "code": (error as NSError).code])
            return
        }
        guard let http = task.response as? HTTPURLResponse, let text = String(data: buffer, encoding: .utf8)
        else { reply?(["error":"INVALID_RESPONSE"]); return }
        var headers: [String: String] = [:]
        for (key, value) in http.allHeaderFields { headers[String(describing: key).lowercased()] = String(describing: value) }
        reply?(["status":http.statusCode, "headers":headers, "body":text])
    }
}
