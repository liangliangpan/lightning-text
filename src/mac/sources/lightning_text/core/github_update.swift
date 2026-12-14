import Foundation
import CryptoKit

enum UpdateError: LocalizedError {
    case service(Int), release, download, verification, incompatible, location, recovery, restart

    var errorDescription: String? {
        switch self {
        case .service(let code):
            if code == 403 || code == 429 { return T("GitHub limited requests. Try again later.", "GitHub 请求受限，请稍后重试。") }
            return T("GitHub returned HTTP \(code).", "GitHub 返回 HTTP \(code)。")
        case .release: return T("No compatible, verifiable release was found on GitHub.", "GitHub 上没有可验证的兼容版本。")
        case .download: return T("The download did not match the published size or SHA-256.", "下载文件的大小或 SHA-256 与发布信息不符。")
        case .verification: return T("Could not verify the LightningText installation package.", "无法验证 LightningText 安装包。")
        case .incompatible: return T("This update requires a different Mac or macOS version.", "此更新与当前 Mac 或 macOS 版本不兼容。")
        case .location: return T("Run LightningText from a writable Applications folder and close any other copies.", "请从可写入的应用程序目录运行 LightningText，并关闭其他副本。")
        case .recovery: return T("Could not save all open windows. Save your work and try again.", "无法保存所有窗口，请先保存文档再重试。")
        case .restart: return T("Could not start the update helper. The installed app is unchanged.", "无法启动更新助手，已安装的应用保持不变。")
        }
    }
}

struct GitHubUpdate {
    static let repository = "liangliangpan/lightning-text"
    static let endpoint = URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!
    #if arch(arm64)
    static let architecture = "arm64"
    #else
    static let architecture = "x86_64"
    #endif
    let version: AppVersion
    let url: URL
    let bytes: Int
    let digest: String

    private struct Release: Decodable {
        struct Asset: Decodable {
            let name: String
            let size: Int
            let digest: String?
            let browser_download_url: URL
        }
        let tag_name: String
        let prerelease, draft: Bool
        let assets: [Asset]
    }

    // Same marketing version, different build. The original unnumbered 1.0 DMG was build 1.
    static func parse(_ data: Data) throws -> GitHubUpdate {
        guard let r = try? JSONDecoder().decode(Release.self, from: data), !r.draft, !r.prerelease,
              r.tag_name.range(of: #"^v[0-9]{1,6}\.[0-9]{1,6}(\.[0-9]{1,6})?$"#, options: .regularExpression) != nil
        else { throw UpdateError.release }
        let number = String(r.tag_name.dropFirst())
        let prefix = "LightningText-\(number)"
        let suffix = "-macOS-\(architecture).dmg"
        let matches = r.assets.compactMap { asset -> (Int, Release.Asset)? in
            if number == "1.0", asset.name == prefix + suffix { return (1, asset) }
            let start = prefix + "-build"
            guard asset.name.hasPrefix(start), asset.name.hasSuffix(suffix),
                  let build = Int(asset.name.dropFirst(start.count).dropLast(suffix.count)),
                  build > 0, asset.name == start + String(build) + suffix else { return nil }
            return (build, asset)
        }
        guard let (build, asset) = matches.max(by: { $0.0 < $1.0 }),
              asset.browser_download_url.absoluteString == "https://github.com/\(repository)/releases/download/\(r.tag_name)/\(asset.name)",
              (1...128*1024*1024).contains(asset.size),
              let digest = asset.digest, digest.range(of: #"^sha256:[0-9a-f]{64}$"#, options: .regularExpression) != nil
        else { throw UpdateError.release }
        return GitHubUpdate(version: .init(version: number, build: build), url: asset.browser_download_url,
                            bytes: asset.size, digest: String(digest.dropFirst(7)))
    }

    func newer(than installed: AppVersion) -> Bool {
        let order = version.version.compare(installed.version, options: .numeric)
        return order == .orderedDescending || (order == .orderedSame && version.build > installed.build)
    }

    static func check() async throws -> GitHubUpdate {
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.url == endpoint else { throw UpdateError.release }
        guard http.statusCode == 200 else { throw UpdateError.service(http.statusCode) }
        return try parse(data)
    }

    func verify(_ file: URL) throws {
        guard try file.resourceValues(forKeys: [.fileSizeKey]).fileSize == bytes else { throw UpdateError.download }
        let hash = SHA256.hash(data: try Data(contentsOf: file, options: .mappedIfSafe))
        guard hash.map({ String(format: "%02x", $0) }).joined() == digest else { throw UpdateError.download }
    }

    func download() async throws -> PreparedUpdate {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = 300
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let (file, response) = try await session.download(from: url)
        defer { try? FileManager.default.removeItem(at: file) }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.url?.scheme == "https", let host = http.url?.host,
              ["github.com", "release-assets.githubusercontent.com", "objects.githubusercontent.com"].contains(host)
        else { throw UpdateError.download }
        try Task.checkCancellation()
        return try PreparedUpdate.prepare(image: file, release: self, target: Bundle.main.bundleURL)
    }
}
