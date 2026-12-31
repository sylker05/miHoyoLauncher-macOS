import Foundation
import Security
import CryptoKit
import mhyStorage

// Read game capabilities from the registered bundle; store launch preferences separately.
package struct mhyGameOptions {
    private static let pluginsKey = "MHYPlayToolsPlugins"
    package let supportsWindowMode: Bool
    package let supportsDeviceModel: Bool
    package let supportsPlugins: Bool
    package let supportsPluginReports: Bool
    package let hasPlayTools: Bool
    package let synced: Set<String>

    private static func info(_ bundle: URL, format: inout PropertyListSerialization.PropertyListFormat) throws -> [String: Any] {
        let url = bundle.appendingPathComponent("Info.plist")
        guard mhyPaths.contains(url, under: bundle),
              let values = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: &format) as? [String: Any]
        else { throw mhyError("无法读取游戏的 Info.plist。") }
        return values
    }

    package init(_ entry: mhyInstallation) throws {
        guard try mhyInstallation.load(entry.id) == entry, let game = entry.application else {
            throw mhyError("游戏路径已变化，请重新打开游戏设置。")
        }
        var format = PropertyListSerialization.PropertyListFormat.binary
        let values = try Self.info(game.url, format: &format)
        synced = Set((values[Self.pluginsKey] as? [String: Data] ?? [:]).keys)
        hasPlayTools = (try? Self.checkRuntime(game)) == true
        supportsWindowMode = hasPlayTools && mhyPlayTools.supports("MHYLaunchWindowMode", in: game)
        supportsDeviceModel = hasPlayTools && mhyPlayTools.supportsDeviceModel(game)
        supportsPlugins = hasPlayTools && mhyPlayTools.supportsPlugins(game)
        supportsPluginReports = supportsPlugins && mhyPlayTools.supports("MHYPluginReports", in: game)
    }

    // Recognize self-contained layouts only. Do not open a shared framework to
    // satisfy an absolute path or unresolved dependency.
    static func checkRuntime(_ game: mhyInstalledGame) throws -> Bool {
        let executable = game.url.appendingPathComponent(game.info.executable)
        var libraries = Set<String>()
        try mhyRuntime.validate(executable, under: game.url, dependency: { libraries.insert($0) })
        let tools = libraries.filter { $0.hasSuffix("/PlayTools.framework/PlayTools") || $0.hasSuffix("/PlayTools.dylib") }
        guard !tools.isEmpty else { return false }
        for file in ["PlayTools.dylib", "PlayTools.framework/PlayTools"] {
            guard libraries.contains("@executable_path/Frameworks/" + file) || libraries.contains("@rpath/" + file) else { continue }
            let url = game.url.appendingPathComponent("Frameworks/" + file)
            if case .desktop = try? mhyMachO.read(url, main: false, under: game.url, dylibOnly: true) { return true }
        }
        throw mhyError("此安装引用了共享或缺失的 PlayTools，请从原始安装包覆盖安装以使用内置版。")
    }

    // Never replace a developer signature with our own local signature.
    static func isLocallySigned(_ bundle: URL) -> Bool {
        var code: SecStaticCode?
        var metadata: CFDictionary?
        guard SecStaticCodeCreateWithPath(bundle as CFURL, [], &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &metadata) == errSecSuccess,
              let flags = (metadata as? [String: Any])?[kSecCodeInfoFlags as String] as? UInt32,
              flags & SecCodeSignatureFlags.adhoc.rawValue != 0 else { return false }
        return true
    }

    static func requireLocalSignature(_ bundle: URL) throws {
        guard isLocallySigned(bundle) else {
            throw mhyError("只能更改本地签名的游戏，已保留原签名。")
        }
        try mhyCatalyst.verifySignature(bundle)
    }

    @discardableResult
    package static func syncPlugins(_ plugins: [URL], to entry: mhyInstallation) throws -> mhyInstallation {
        let current = try Self(entry)
        guard let game = entry.readyGame else { throw mhyError("游戏路径无效，请重新检查安装。") }
        guard current.hasPlayTools else { throw mhyError("本游戏未检测到 PlayTools，无法同步插件。") }
        _ = try mhyRuntime.launchURL(game)
        try requireLocalSignature(game.url)
        return try mhyRuntime.replaceBundle(entry.folders, version: entry.version, previous: entry) { copy in
            try FileManager.default.copyItem(at: game.url, to: copy)
            var format = PropertyListSerialization.PropertyListFormat.binary
            var values = try info(copy, format: &format)
            let old = values[pluginsKey] as? [String: Data] ?? [:]
            let new = try sync(plugins, id: entry.id, to: copy, previous: old)
            values[pluginsKey] = new.isEmpty ? nil : new
            try PropertyListSerialization.data(fromPropertyList: values, format: format, options: 0)
                .write(to: copy.appendingPathComponent("Info.plist"), options: .atomic)
            try mhyCatalyst.signEditedCopy(copy, executable: copy.appendingPathComponent(game.info.executable))
        }
    }

    private static func pluginReportURL(id: String) throws -> URL {
        let folder = mhyPaths.playTools.appendingPathComponent("Plugin Status", isDirectory: true)
        let url = folder.appendingPathComponent(id + ".plist")
        guard !id.isEmpty, url.lastPathComponent == id + ".plist", mhyPaths.contains(url, under: folder, allowMissing: true) else {
            throw mhyError("插件状态路径无效。")
        }
        return url
    }

    package static func beginPluginReport(id: String, names: Dictionary<String, Data>.Keys) throws -> String {
        let launch = UUID().uuidString
        let file = try pluginReportURL(id: id)
        try mhyPaths.create(file.deletingLastPathComponent())
        try mhyPaths.require(file, allowMissing: true)
        var report = Dictionary(uniqueKeysWithValues: names.map { ($0, "pending") })
        report["launchID"] = launch
        try PropertyListEncoder().encode(report).write(to: file, options: .atomic)
        return launch
    }

    // A new approval for a file of the same name must not inherit its old result.
    package static func resetPluginReport(id: String, named name: String? = nil) throws {
        let file = try pluginReportURL(id: id)
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        var report = [String: String]()
        if let name {
            report = pluginReport(id: id)
            guard report.removeValue(forKey: name) != nil else { return }
        }
        try PropertyListEncoder().encode(report).write(to: file, options: .atomic)
    }

    package static func pluginReport(id: String) -> [String: String] {
        guard let file = try? pluginReportURL(id: id), mhyPaths.contains(file),
              let data = try? Data(contentsOf: file),
              let report = try? PropertyListDecoder().decode([String: String].self, from: data),
              let launch = report["launchID"], UUID(uuidString: launch) != nil else { return [:] }
        return report
    }

    package static func approvedDigest(_ file: URL, id: String) throws -> Data {
        let folder = mhyPaths.playToolsPlugins.appendingPathComponent(id, isDirectory: true)
        guard file.deletingLastPathComponent().path == folder.path, !file.lastPathComponent.hasPrefix("."),
              mhyPaths.contains(file), mhyPaths.contains(file, under: folder) else { throw mhyError("插件路径无效。") }
        try validatePlugin(file)
        try mhyCatalyst.verifySignature(file)
        return try digest(file)
    }

    static func pluginSelection(_ approvals: [String: Data], id: String) throws -> String {
        let folder = mhyPaths.playToolsPlugins.appendingPathComponent(id, isDirectory: true)
        for (name, expected) in approvals {
            let file = folder.appendingPathComponent(name)
            guard file.lastPathComponent == name, (try? approvedDigest(file, id: id)) == expected else {
                throw mhyError("已启用的插件缺失或已变化，请在插件管理中停用或重新确认：" + name)
            }
        }
        let data = try JSONEncoder().encode(approvals)
        guard data.count <= 32 * 1024 else { throw mhyError("启用的插件过多，请停用部分插件。") }
        return String(decoding: data, as: UTF8.self)
    }

    package static func validatePlugin(_ file: URL) throws {
        guard mhyPaths.contains(file), file.pathExtension.lowercased() == "dylib",
              case .desktop = try mhyMachO.read(file, main: false, dylibOnly: true) else {
            throw mhyError("请选择适用于 Apple Silicon 的 macOS 或 Mac Catalyst 动态库。")
        }
    }

    private static func sync(_ files: [URL], id: String, to bundle: URL, previous: [String: Data]) throws -> [String: Data] {
        let fm = FileManager.default
        let library = mhyPaths.playToolsPlugins.appendingPathComponent(id)
        let target = bundle.appendingPathComponent("Frameworks/UserPlugins", isDirectory: true)
        guard mhyPaths.contains(target, under: bundle, allowMissing: true) else { throw mhyError("游戏的插件目录无效。") }
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        // Only remove copies we previously deployed, and never overwrite an unrelated plugin.
        for (name, hash) in previous {
            let file = target.appendingPathComponent(name)
            guard file.lastPathComponent == name, file.pathExtension.lowercased() == "dylib",
                  mhyPaths.contains(file, under: target, allowMissing: true) else { throw mhyError("插件记录无效。") }
            guard fm.fileExists(atPath: file.path) else { continue }
            guard try digest(file) == hash else { throw mhyError("游戏中的插件已被修改，未覆盖该文件。") }
            try fm.removeItem(at: file)
        }
        var result = [String: Data]()
        for file in files {
            guard mhyPaths.contains(file, under: library) else { throw mhyError("只能同步当前游戏的插件。") }
            try validatePlugin(file)
            let copy = target.appendingPathComponent(file.lastPathComponent)
            guard !fm.fileExists(atPath: copy.path) else { throw mhyError("游戏内已有同名插件，未覆盖。") }
            try fm.copyItem(at: file, to: copy)
            try mhyCatalyst.verifySignature(copy)
            result[file.lastPathComponent] = try digest(copy)
        }
        return result
    }

    private static func digest(_ file: URL) throws -> Data {
        let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard (1...64 * 1024 * 1024).contains(size) else { throw mhyError("插件大小无效。") }
        return Data(SHA256.hash(data: try Data(contentsOf: file, options: .mappedIfSafe)))
    }
}
