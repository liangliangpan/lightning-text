import Foundation

struct AppVersion: Equatable {
    let version: String
    let build: Int

    static let current = AppVersion(
        version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0",
        build: Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") ?? 0)

    var buildLabel: String { T("Build \(build)", "构建号 \(build)") }
    var label: String { "\(version) (\(buildLabel))" }
}
