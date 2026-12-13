import Foundation

/// Only the signed HTTP client can access this fixed file. No paths or general
/// file operations cross the bridge. Serial writes reject out-of-date views.
enum PostmanStore {
    private static let queue = DispatchQueue(label: "LightningText.PostmanStore", qos: .userInitiated)
    private static let limit = 4 * 1024 * 1024
    private static let empty = #"{"version":1,"revision":"","requests":[],"environments":[]}"#

    static func perform(_ request: [String: Any], in directory: URL, reply: @escaping PluginRequests.Reply) {
        let save = request["action"] as? String == "save"
        let text = request["text"] as? String
        let previous = request["revision"] as? String
        queue.async {
            func finish(_ result: String?, _ error: String? = nil) {
                DispatchQueue.main.async { reply(result, error) }
            }
            do {
                let fm = FileManager.default
                let url = directory.appendingPathComponent(".postman.json")
                let exists = fm.fileExists(atPath: directory.path)
                if exists {
                    guard try directory.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else {
                        throw PluginError.unsafe
                    }
                }
                var current = empty
                if fm.fileExists(atPath: url.path) {
                    let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                    guard info.isRegularFile == true, info.isSymbolicLink == false, (info.fileSize ?? Int.max) <= limit else {
                        throw PluginError.unsafe
                    }
                    current = try String(contentsOf: url, encoding: .utf8)
                }
                guard let old = try JSONSerialization.jsonObject(with: Data(current.utf8)) as? [String: Any],
                      old["version"] as? Int == 1, let revisionOnDisk = old["revision"] as? String,
                      old["requests"] is [Any], old["environments"] is [Any] else { throw PluginError.unsafe }
                guard save else { finish(current); return }
                guard let text, text.utf8.count <= limit else { finish(nil, "REQUEST_TOO_LARGE"); return }
                guard previous == revisionOnDisk else { finish(nil, "CONFLICT"); return }
                guard let next = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
                      next["version"] as? Int == 1, let revision = next["revision"] as? String,
                      UUID(uuidString: revision) != nil, next["requests"] is [Any], next["environments"] is [Any]
                else { throw PluginError.unsafe }
                if !exists {
                    try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                }
                let temp = directory.appendingPathComponent("." + UUID().uuidString + ".tmp")
                defer { try? fm.removeItem(at: temp) }
                guard fm.createFile(atPath: temp.path, contents: Data(text.utf8), attributes: [.posixPermissions: 0o600]),
                      rename(temp.path, url.path) == 0 else { throw PluginError.unsafe }
                finish("true")
            } catch { finish(nil, "STORAGE_ERROR") }
        }
    }
}
