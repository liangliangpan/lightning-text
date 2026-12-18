import AppKit
import CryptoKit

enum PluginError: LocalizedError {
    case archive, manifest, conflict, busy, missing, unsafe, waiting
    var errorDescription: String? {
        switch self {
        case .archive: return T("Unsupported, damaged or oversized plug-in ZIP.", "插件 ZIP 格式不支持、已损坏或超出大小限制。")
        case .manifest: return T("Invalid manifest, unsupported API, or missing entry file.", "插件清单无效、协议版本不支持或缺少入口文件。")
        case .conflict: return T("This version or file extension is already registered.", "该版本或文件扩展名已注册。")
        case .busy: return T("Close this plug-in’s tabs before updating or removing it.", "更新或卸载之前，请先关闭该插件的标签页。")
        case .missing: return T("The plug-in is unavailable. Check Settings → Plug-ins.", "插件不可用，请检查设置中的插件管理。")
        case .unsafe: return T("Invalid plug-in directory or index.", "插件目录或索引无效。")
        case .waiting: return T("The editor did not confirm its latest changes. Finish editing and try again.", "编辑器未确认最新内容，请结束输入后重试。")
        }
    }
}

struct PluginManifest: Codable {
    struct Icon: Codable { var symbol: String?; var file: String? }
    struct Format: Codable {
        var extensions: [String]
        var defaultExtension: String
        var encoding: String
    }
    var id: String
    var version: String
    var apiVersion: Int
    var name: [String: String]
    var kind: String
    var icon: Icon?
    var entry: String
    var document: Format?
    var actions: [String]?
    var permissions: [String]?
    var defaultEnabled: Bool?
    var defaultPinned: Bool?
    var settings: [PluginField]?
    var commands: [PluginCommand]?
    var textCommands: [TextPluginCommand]?

    var title: String { name[Localizer.chinese ? "zh-Hans" : "en"] ?? name["en"] ?? id }
    var isTool: Bool { kind == "tool" }
    var isText: Bool { kind == "text" }

    static func validPath(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        return parts.count <= 16 && parts.allSatisfy {
            !$0.isEmpty && $0 != "." && $0 != ".." && $0.utf8.count <= 200
        } && path.rangeOfCharacter(from: .controlCharacters) == nil && !path.contains("\\") && !path.contains(":")
    }

    func validate(bundled: Bool = false) throws {
        let drawIO = bundled && id == PluginLibrary.drawIOID
        do { try validateCapabilities() } catch { throw PluginError.manifest }
        guard id.range(of: #"^[a-z0-9][a-z0-9-]*(\.[a-z0-9][a-z0-9-]*)+\z"#, options: .regularExpression) != nil,
              id.count <= 100, id != "registry.json", version.count <= 40,
              version.range(of: #"^[0-9]+\.[0-9]+\.[0-9]+\z"#, options: .regularExpression) != nil,
              name["en"] != nil, name.values.allSatisfy({ (1...60).contains($0.count) && $0.rangeOfCharacter(from: .controlCharacters) == nil }),
              Self.validPath(entry), entry.hasSuffix(isText ? ".js" : ".html") else { throw PluginError.manifest }
        if isText {
            guard document == nil, icon == nil, defaultPinned != true, actions == nil else { throw PluginError.manifest }
            return
        }
        if let file = icon?.file, !Self.validPath(file) || !file.hasSuffix(".png") { throw PluginError.manifest }
        if isTool && document == nil { return }
        guard kind == "editor", let document, document.encoding.lowercased() == "utf-8",
              (1...16).contains(document.extensions.count), document.extensions.contains(document.defaultExtension),
              Set(document.extensions).count == document.extensions.count,
              document.extensions.allSatisfy({ ext in
                  ext.count <= 48 && ext.range(of: #"^[a-z0-9]+(\.[a-z0-9]+)*\z"#, options: .regularExpression) != nil &&
                  !["txt","md","markdown","html","htm","json","xml","zip"].contains(ext) &&
                  (drawIO || !["drawio", "drawio.xml"].contains(ext))
              }) else { throw PluginError.manifest }
    }
}

struct InstalledPlugin: Codable {
    var manifest: PluginManifest
    var builtIn: Bool?
    var enabledOverride: Bool?
    var pinned = true
    var values: [String: PluginValue]?
    var grants: Set<String>?
    var cliApprovals: [String: CLIApproval]?
    var hashes: [String: Data]?
    var isBuiltIn: Bool { builtIn == true }
    var isMindMap: Bool { isBuiltIn && id == PluginLibrary.mapID }
    var isDrawIO: Bool { isBuiltIn && id == PluginLibrary.drawIOID }
    var isPostman: Bool { isBuiltIn && id == PluginLibrary.postmanID }
    var isAI: Bool { isBuiltIn && id == PluginLibrary.aiID }
    var isSuperQ: Bool { isBuiltIn && id == PluginLibrary.superQID }
    var isConverter: Bool { isBuiltIn && id == PluginLibrary.converterID }
    func acceptsSnapshot(_ text: String) -> Bool { isDrawIO || text.utf8.count <= PluginArchive.fileLimit }
    var enabled: Bool {
        get { enabledOverride ?? (isBuiltIn ? manifest.defaultEnabled ?? false : true) }
        set { enabledOverride = newValue }
    }
    enum CodingKeys: String, CodingKey {
        case manifest, builtIn, enabledOverride = "enabled", pinned, values, grants, hashes, cliApprovals
    }
    var id: String { manifest.id }
    var title: String { manifest.title }
}

extension Notification.Name {
    static let pluginsChanged = Notification.Name("LightningTextPluginsChanged")
}

/// Only the small registration index is read at launch. No resource scan or
/// script evaluation is needed to choose an editor.
final class PluginLibrary {
    static var shared = PluginLibrary(directory: SettingsStore.isTestRun
        ? FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        : AppPaths.current.plugins)
    static var bundled: URL? { Bundle.main.resourceURL?.appendingPathComponent("Plugins", isDirectory: true) }
    private let bundledDirectory: URL?
    static let drawIOID = "org.lightningtext.drawio"
    static let mapID = "org.lightningtext.mindmap"
    static let postmanID = "org.lightningtext.postman"
    static let aiID = "org.lightningtext.ai"
    static let superQID = "org.lightningtext.superq"
    static let converterID = "org.lightningtext.converter"

    static func canonicalID(_ id: String) -> String {
        switch id {
        case "org.sublimelite.drawio": return drawIOID
        case "org.sublimelite.mindmap": return mapID
        default: return id
        }
    }

    let directory: URL
    lazy var logs = PluginLogs(root: directory.deletingLastPathComponent())
    private var index: URL { directory.appendingPathComponent("registry.json") }
    private let fm = FileManager.default
    private(set) var plugins: [InstalledPlugin] = []
    private(set) var indexError = false
    private let live = NSHashTable<WebDocumentBuffer>.weakObjects()
    func retainVersion(for buffer: WebDocumentBuffer) { live.add(buffer) }

    init(directory: URL, bundled: URL? = PluginLibrary.bundled) {
        self.directory = directory
        bundledDirectory = bundled
        let decoder = JSONDecoder()
        var local: [InstalledPlugin] = []
        if fm.fileExists(atPath: index.path) {
            do {
                var list = try decoder.decode([InstalledPlugin].self, from: Data(contentsOf: index))
                let ids = Set(list.map(\.id))
                guard ids.count == list.count else { throw PluginError.unsafe }
                // A current registration takes precedence over a legacy override.
                list.removeAll { canonical in
                    let id = Self.canonicalID(canonical.id)
                    return id != canonical.id && ids.contains(id)
                }
                for i in list.indices {
                    list[i].manifest.id = Self.canonicalID(list[i].id)
                    try list[i].manifest.validate(bundled: list[i].isBuiltIn)
                }
                local = list
            } catch { indexError = true }
        }
        // The signed bundle owns built-in code and defaults. The user index
        // only supplies overrides, including those from the old Mind Map ZIP.
        if let url = bundled?.appendingPathComponent("index.json"), fm.fileExists(atPath: url.path) {
            do {
                let manifests = try decoder.decode([PluginManifest].self, from: Data(contentsOf: url))
                for manifest in manifests {
                    try manifest.validate(bundled: true)
                    guard !plugins.contains(where: { $0.id == manifest.id }) else { throw PluginError.conflict }
                    var item = InstalledPlugin(manifest: manifest, builtIn: true, pinned: manifest.defaultPinned ?? !manifest.isText)
                    if let i = local.firstIndex(where: { $0.id == manifest.id }) {
                        let old = local.remove(at: i)
                        item.pinned = !manifest.isText && old.pinned
                        if !item.isAI || old.isBuiltIn { item.enabledOverride = old.enabledOverride }
                        if old.isBuiltIn {
                            item.values = Self.compatibleValues(old.values, manifest)
                            if old.manifest.version == manifest.version,
                               old.manifest.usesHTTP == manifest.usesHTTP, old.manifest.usesFiles == manifest.usesFiles,
                               old.manifest.usesAICompose == manifest.usesAICompose,
                               old.manifest.tools == manifest.tools, old.manifest.textCommands == manifest.textCommands {
                                item.grants = old.grants
                                item.cliApprovals = old.cliApprovals
                            }
                        }
                    } else if item.isDrawIO {
                        item.pinned = SettingsStore.shared.settings.showDiagramButton
                    }
                    plugins.append(item)
                }
            } catch { indexError = true }
        }
        plugins += local.filter { !$0.isBuiltIn }
    }

    private static func compatibleValues(_ values: [String: PluginValue]?, _ manifest: PluginManifest) -> [String: PluginValue]? {
        values?.filter { key, value in manifest.fields.contains { $0.key == key && $0.accepts(value) } }
    }

    func folder(_ plugin: InstalledPlugin) -> URL {
        if plugin.isBuiltIn, let root = bundledDirectory { return root.appendingPathComponent(plugin.id, isDirectory: true) }
        return directory.appendingPathComponent(plugin.id, isDirectory: true)
            .appendingPathComponent(plugin.manifest.version, isDirectory: true)
    }

    func image(_ plugin: InstalledPlugin) -> NSImage? {
        if plugin.manifest.isText { return nil }
        if plugin.isDrawIO { return PluginIcons.diagram }
        if plugin.isMindMap { return PluginIcons.mindMap }
        if let file = plugin.manifest.icon?.file, let root = try? verifiedFolder(plugin) {
            let url = root.appendingPathComponent(file)
            guard url.resolvingSymlinksInPath().path.hasPrefix(root.resolvingSymlinksInPath().path + "/"),
                  let icon = NSImage(contentsOf: url) else {
                return NSImage(systemSymbolName: "puzzlepiece", accessibilityDescription: plugin.title)
            }
            icon.isTemplate = true
            icon.size = NSSize(width: 16, height: 16)
            return icon
        }
        return NSImage(systemSymbolName: plugin.manifest.icon?.symbol ?? "puzzlepiece", accessibilityDescription: plugin.title)
            ?? NSImage(systemSymbolName: "puzzlepiece", accessibilityDescription: plugin.title)
    }

    func enabled(_ id: String) -> InstalledPlugin? { plugins.first { $0.enabled && $0.id == id } }

    func availableEditor(_ id: String) -> InstalledPlugin? {
        guard let plugin = enabled(id), plugin.configured, plugin.manifest.kind == "editor",
              let folder = try? verifiedFolder(plugin),
              fm.isReadableFile(atPath: folder.appendingPathComponent(plugin.manifest.entry).path) else { return nil }
        return plugin
    }

    func match(_ url: URL) -> InstalledPlugin? {
        guard !plugins.isEmpty else { return nil }
        // Preserve ownership of compound diagram names even if an older
        // ZIP registered a longer suffix, e.g. "report.drawio".
        if WebDocumentBuffer.recognizesDiagram(url) {
            return availableEditor(Self.drawIOID).flatMap { $0.isDrawIO ? $0 : nil }
        }
        let name = url.lastPathComponent.lowercased()
        var length = 0, best: InstalledPlugin?
        for plugin in plugins where plugin.enabled {
            for ext in plugin.manifest.document?.extensions ?? [] where ext.count > length && name.hasSuffix("." + ext) {
                best = plugin
                length = ext.count
            }
        }
        return best.flatMap { availableEditor($0.id) }
    }

    private func checkDirectory(_ url: URL, create: Bool) throws {
        if create && !fm.fileExists(atPath: url.path) {
            try fm.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        let type = try fm.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType
        guard type == .typeDirectory else { throw PluginError.unsafe }
    }

    func verifiedFolder(_ plugin: InstalledPlugin) throws -> URL {
        let root = folder(plugin)
        if plugin.isBuiltIn {
            guard bundledDirectory != nil else { throw PluginError.unsafe }
            try checkDirectory(root, create: false)
        } else {
            for url in [directory, root.deletingLastPathComponent(), root] { try checkDirectory(url, create: false) }
        }
        return root
    }

    private func publish(_ next: [InstalledPlugin]) throws {
        guard !indexError else { throw PluginError.unsafe }
        try checkDirectory(directory, create: true)
        try JSONEncoder().encode(next).write(to: index, options: .atomic)
        plugins = next
        NotificationCenter.default.post(name: .pluginsChanged, object: self)
    }

    struct Package {
        let manifest: PluginManifest
        let assets: [String: Data]
        let hashes: [String: Data]?
        init(url: URL) throws {
            let assets = try PluginArchive.read(url)
            guard let data = assets["manifest.json"], data.count <= 32768,
                  let manifest = try? JSONDecoder().decode(PluginManifest.self, from: data),
                  let entry = assets[manifest.entry], !entry.isEmpty else { throw PluginError.manifest }
            try manifest.validate()
            if manifest.isText {
                guard entry.count <= TextPluginCommand.scriptLimit, String(data: entry, encoding: .utf8) != nil else {
                    throw PluginError.manifest
                }
            }
            guard manifest.id != PluginLibrary.drawIOID else { throw PluginError.conflict }
            if let path = manifest.icon?.file {
                guard let png = assets[path], png.count <= 131072, png.count > 24,
                      png.starts(with: [137,80,78,71,13,10,26,10]),
                      png[16..<19].allSatisfy({ $0 == 0 }), png[20..<23].allSatisfy({ $0 == 0 }) else { throw PluginError.manifest }
            }
            self.manifest = manifest
            self.assets = assets
            hashes = manifest.needsApproval ? assets.mapValues { Data(SHA256.hash(data: $0)) } : nil
        }
    }

    func install(_ package: Package, grants: Set<String> = [], values: [String: PluginValue]? = nil,
                 cliApprovals: [String: CLIApproval] = [:]) throws {
        let manifest = package.manifest
        var next = plugins
        let old = plugins.first { $0.id == manifest.id }
        guard old?.isBuiltIn != true else { throw PluginError.conflict }
        if live.allObjects.contains(where: { $0.plugin.id == manifest.id }) { throw PluginError.busy }
        let exts = Set(manifest.document?.extensions ?? [])
        for other in plugins where other.id != manifest.id {
            if !exts.isDisjoint(with: other.manifest.document?.extensions ?? []) { throw PluginError.conflict }
        }
        var plugin = old ?? InstalledPlugin(manifest: manifest)
        plugin.manifest = manifest
        if manifest.isText { plugin.pinned = false }
        plugin.values = values ?? Self.compatibleValues(old?.values, manifest)
        plugin.grants = grants
        plugin.cliApprovals = cliApprovals.isEmpty ? nil : cliApprovals
        plugin.hashes = package.hashes
        try validateSettings(plugin)
        let destination = folder(plugin)
        try checkDirectory(directory, create: true)
        try checkDirectory(destination.deletingLastPathComponent(), create: true)
        guard !fm.fileExists(atPath: destination.path) else { throw PluginError.conflict }
        let stage = directory.appendingPathComponent(".install-\(UUID().uuidString)")
        try fm.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: stage) }
        for (path, data) in package.assets {
            let file = stage.appendingPathComponent(path)
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: file, options: .withoutOverwriting)
        }
        if let i = next.firstIndex(where: { $0.id == plugin.id }) { next[i] = plugin }
        else { next.append(plugin) }
        try fm.moveItem(at: stage, to: destination)
        do { try publish(next) }
        catch { try? fm.removeItem(at: destination); throw error }
        if let old { try? fm.removeItem(at: folder(old)) }
    }

    private func validateSettings(_ plugin: InstalledPlugin) throws {
        let manifest = plugin.manifest
        var legal = Set(manifest.tools.filter(\.supported).map(\.grant))
        if manifest.usesHTTP { legal.insert("network") }
        if manifest.usesFiles { legal.insert("filesystem.read") }
        if manifest.usesAICompose { legal.insert("aihub.compose") }
        if manifest.isText { legal.insert("text.edit") }
        let approved = Set(manifest.tools.filter { $0.isHostCLI && plugin.grants?.contains($0.grant) == true }.map(\.executable))
        guard (plugin.grants ?? []).isSubset(of: legal), Set((plugin.cliApprovals ?? [:]).keys) == approved,
              Self.compatibleValues(plugin.values, manifest) == plugin.values else { throw PluginError.unsafe }
    }

    func update(_ id: String, _ change: (inout InstalledPlugin) -> Void) throws {
        var next = plugins
        guard let i = next.firstIndex(where: { $0.id == id }) else { throw PluginError.missing }
        change(&next[i])
        try validateSettings(next[i])
        try publish(next)
    }

    func uninstall(_ id: String) throws {
        guard let plugin = plugins.first(where: { $0.id == id }) else { throw PluginError.missing }
        if live.allObjects.contains(where: { $0.plugin.id == id }) { throw PluginError.busy }
        guard !plugin.isBuiltIn else { throw PluginError.conflict }
        let folder = folder(plugin)
        guard fm.fileExists(atPath: folder.path) else { try publish(plugins.filter { $0.id != id }); return }
        let original = try verifiedFolder(plugin)
        let staging = directory.appendingPathComponent(".remove-\(UUID().uuidString)")
        try fm.moveItem(at: original, to: staging)
        do { try publish(plugins.filter { $0.id != id }) }
        catch { try? fm.moveItem(at: staging, to: original); throw error }
        try fm.removeItem(at: staging)
        // Only remove the parent if it is still empty.
        _ = rmdir(original.deletingLastPathComponent().path)
    }
}
