import AppKit
import mhyStorage

// Isolated package layout, adapted from PlayCover's IPA, Installer and PlayApp.
package enum mhyRuntime {
    // Launch Services can still be opening the app when another button action arrives.
    @MainActor private static var launching = Set<String>()

    @MainActor package static func isRunning(_ id: String) -> Bool {
        launching.contains(id) || NSRunningApplication.runningApplications(withBundleIdentifier: id)
            .contains { !$0.isTerminated }
    }

    package static func settingsURL(_ id: String) -> URL {
        mhyPaths.gameSettings.appendingPathComponent(id + ".plist", isDirectory: false)
    }

    package static func installed() -> [mhyInstalledGame] {
        mhyInstallation.discover().compactMap(\.readyGame)
    }

    private static func verifiedFolders(_ game: mhyInstalledGame) throws -> mhyGameFolders {
        guard let entry = try mhyInstallation.load(game.info.id), entry.readyGame == game else {
            throw mhyError("游戏安装位置或文件已变化，请检查游戏设置。")
        }
        return entry.folders
    }

    package static func launchURL(_ game: mhyInstalledGame) throws -> URL {
        let bundle = try verifiedFolders(game).bundle
        let executable = bundle.appendingPathComponent(game.info.executable)
        try validate(executable, under: bundle)
        return executable
    }

    // Preferences is shared. Only the registered game's own regular plist is a target.
    private struct UninstallPreferences: Equatable {
        let url: URL
        let device: dev_t
        let inode: ino_t

        init?(_ id: String) throws {
            let file = settingsURL(id)
            try mhyPaths.require(file, allowMissing: true)
            var info = stat()
            if lstat(file.path, &info) != 0 {
                if errno == ENOENT { return nil }
                throw mhyError("无法检查游戏设置文件，请检查 Preferences 目录。")
            }
            guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else {
                throw mhyError("游戏设置文件无效，未执行卸载。")
            }
            var settings = mhyPlaySettings(url: file, bundleID: id)
            try settings.load() // Verify the embedded bundle identifier too.
            url = file
            device = info.st_dev
            inode = info.st_ino
        }
    }

    // Capture the exact game-owned items before showing the confirmation.
    // A drive can be disconnected or replaced while the alert is open.
    private struct UninstallTargets: Equatable {
        var application: URL?
        var container: URL?
        var preferences: UninstallPreferences?
        private var device: dev_t?
        private var inode: ino_t?

        init(_ entry: mhyInstallation, removeApplication: Bool) throws {
            guard try mhyInstallation.load(entry.id) == entry else { throw mhyError("安装记录已变化，请重新确认。") }
            guard removeApplication else { return } // Offline: forget only the receipt.
            try mhyPaths.require(entry.folders.bundle)
            try mhyPaths.require(entry.folders.directory, allowMissing: true)
            guard let app = entry.application else { throw mhyError("游戏路径已变化，请重新确认卸载。") }
            application = app.url
            preferences = try UninstallPreferences(entry.id)
            let folder = entry.folders.directory
            let invalid = mhyError("无法确认游戏数据目录，请检查 Containers 路径后再卸载。")
            guard mhyPaths.contains(folder, under: folder, allowMissing: true),
                  !app.url.path.hasPrefix(folder.path + "/"), !folder.path.hasPrefix(app.url.path + "/") else {
                throw invalid
            }
            var info = stat()
            guard lstat(folder.path, &info) == 0 else {
                if errno == ENOENT { return }
                throw invalid
            }
            guard info.st_mode & S_IFMT == S_IFDIR else { throw invalid }
            // A custom parent for a different game could be inside this container.
            let prefix = folder.path + "/"
            for other in mhyInstallation.all() where other.id != entry.id {
                if other.folders.bundle.path.hasPrefix(prefix) || other.folders.directory.path.hasPrefix(prefix) {
                    throw mhyError("该数据目录中还有其他游戏，请先在游戏设置中迁移其他游戏。")
                }
            }
            container = folder
            device = info.st_dev
            inode = info.st_ino
        }
    }

    @MainActor package static func uninstall(
        _ entry: mhyInstallation, removeApplication: Bool,
        confirm: (URL?, URL?, URL?) -> Bool = { _, _, _ in true },
        trash: (URL) throws -> URL? = { url in
            var trashed: NSURL?
            try FileManager.default.trashItem(at: url, resultingItemURL: &trashed)
            return trashed as URL?
        }
    ) throws {
        guard !isRunning(entry.id) else { throw mhyError("请先退出游戏再卸载。") }
        let targets = try UninstallTargets(entry, removeApplication: removeApplication)
        guard confirm(targets.application, targets.container, targets.preferences?.url) else { return }
        guard !isRunning(entry.id), try UninstallTargets(entry, removeApplication: removeApplication) == targets else {
            throw mhyError("游戏状态或路径已变化，请重新确认卸载。")
        }
        let fm = FileManager.default
        var moved: [(original: URL, trashed: URL)] = []
        do {
            for url in [targets.container, targets.application, targets.preferences?.url].compactMap({ $0 }) {
                if let result = try trash(url) { moved.append((url, result)) }
            }
            try fm.removeItem(at: mhyInstallation.receiptURL(entry.id))
            if targets.application != nil, mhyPaths.contains(mhyPaths.gameSettings) {
                // rmdir only succeeds if no other game's preferences (or other files) remain.
                _ = rmdir(mhyPaths.gameSettings.path)
            }
        } catch {
            // Never overwrite a newly created directory during rollback.
            for (original, trashed) in moved.reversed() {
                try? fm.moveItem(at: trashed, to: original)
            }
            throw error
        }
    }

    @MainActor package static func launch(_ game: mhyInstalledGame, controllers: mhyControllerSession? = nil) async throws -> NSRunningApplication {
        let id = game.info.id
        guard !isRunning(id) else { throw mhyError("游戏已在运行或正在启动。") }
        launching.insert(id)
        defer { launching.remove(id) }
        let paths = try verifiedFolders(game)
        let executable = paths.bundle.appendingPathComponent(game.info.executable)
        let hasPlayTools = try mhyGameOptions.checkRuntime(game)
        let (directory, temp) = try paths.prepareContainer()
        var settings = mhyPlaySettings(url: settingsURL(id), bundleID: id)
        try settings.load()
        if hasPlayTools {
            guard mhyPlayTools.usesPrivateStorage(game) else {
                throw mhyError("旧版 PlayTools 可能使用 PlayCover 共享目录。请在游戏设置中改用内置版，或从原始安装包覆盖安装。")
            }
            try settings.preparePlayTools(screen: mhyDisplaySettings.screenSize, notch: mhyDisplaySettings.hasNotch)
        }

        // Open the verified .app as a GUI application, not its executable as a CLI child.
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.allowsRunningApplicationSubstitution = false
        var environment = [
            "HOME": directory.path, "CFFIXED_USER_HOME": directory.path,
            "TMPDIR": temp.path, "PATH": "/usr/bin:/bin",
            "MTL_HUD_ENABLED": settings.metalHUD ? "1" : "0",
            "MHY_PLAYTOOLS_ROOT": mhyPaths.playTools.path,
            "mhy_GAME_DATA": directory.path, "mhy_GAME_SETTINGS": settingsURL(id).path
        ]
        // Use the same snapshot as the private plist. Native model queries start
        // before UIKit and must not depend on the optional plugin loader.
        if hasPlayTools && mhyPlayTools.supportsDeviceModel(game) {
            environment["MHY_IOS_DEVICE_MODEL"] = settings.launchDeviceModel
        }
        // A fixed-resolution Catalyst window can also have a resizable style mask.
        // Only opt in to content-area sizing for the actual resizable display mode.
        if hasPlayTools && mhyDisplaySettings(settings).mode == 6 {
            environment["MHY_RESIZABLE_CONTENT"] = "1"
        }
        if hasPlayTools && settings.launchNativeFullScreen && mhyPlayTools.supports("MHYLaunchWindowMode", in: game) {
            environment["MHY_LAUNCH_WINDOW_MODE"] = settings.windowMode.rawValue
        }
        if hasPlayTools, let controllers {
            environment["MHY_CONTROLLER_SESSION"] = controllers.id.uuidString
        }
        let approvals = settings.enabledPlugins
        if hasPlayTools && !approvals.isEmpty {
            guard mhyPlayTools.supportsPlugins(game) else {
                throw mhyError("请在游戏设置中更新 PlayTools 后再启用插件。")
            }
            environment["MHY_ENABLED_PLUGINS"] = try await Task.detached {
                try mhyGameOptions.pluginSelection(approvals, id: id)
            }.value
        }
        if hasPlayTools && !approvals.isEmpty && mhyPlayTools.supports("MHYPluginReports", in: game) {
            environment["MHY_PLUGIN_LAUNCH_ID"] = try mhyGameOptions.beginPluginReport(id: id, names: approvals.keys)
        } else {
            // An old runtime, or a launch without plugins, cannot send a fresh result.
            try? mhyGameOptions.resetPluginReport(id: id)
        }
        configuration.environment = environment
        let app: NSRunningApplication
        do {
            app = try await NSWorkspace.shared.openApplication(at: paths.bundle, configuration: configuration)
        } catch {
            // A direct plist edit can invalidate the seal. Never re-sign on launch.
            let valid = await Task.detached { (try? mhyCatalyst.verifySignature(paths.bundle)) != nil }.value
            guard valid else {
                if settings.canRestoreFullScreen(for: game) {
                    throw mhyError("游戏签名校验未通过。请在游戏设置中选择「恢复旧版全屏修改」，再重新启动游戏。")
                }
                throw mhyError("游戏签名校验未通过，请从可信的原始安装包覆盖安装，无需先卸载。")
            }
            throw error
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(60))
        while !app.isFinishedLaunching && !app.isTerminated {
            guard ContinuousClock.now < deadline else { throw mhyError("游戏启动超时，请检查游戏窗口是否有提示。") }
            try await Task.sleep(for: .milliseconds(100))
        }
        guard !app.isTerminated, app.processIdentifier > 0 else {
            throw mhyError("游戏在启动过程中退出，请检查安装完整性和系统兼容性。")
        }
        guard app.bundleIdentifier == id,
              app.executableURL?.resolvingSymlinksInPath().path == executable.resolvingSymlinksInPath().path else {
            throw mhyError("系统打开的应用与安装记录不符，请检查游戏安装路径。")
        }
        return app
    }

    private static func archive(_ arguments: [String]) throws -> Data {
        try mhyPaths.require(mhyPaths.playCover)
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        proc.arguments = arguments
        proc.currentDirectoryURL = mhyPaths.playCover
        proc.environment = ["HOME": mhyPaths.root.path, "CFFIXED_USER_HOME": mhyPaths.root.path,
                            "TMPDIR": mhyPaths.playCover.path, "PATH": "/usr/bin:/bin"]
        proc.standardInput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        let output = Pipe()
        proc.standardOutput = output
        try proc.run()
        let result = output.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else { throw mhyError("无法读取 IPA 压缩包。") }
        return result
    }

    package static func inspect(_ ipa: URL) throws -> mhyAppInfo {
        try mhyPaths.require(ipa)
        let data = try archive(["-Z1", ipa.path])
        let paths = String(decoding: data, as: UTF8.self).split(separator: "\n")
        guard paths.allSatisfy({ !$0.hasPrefix("/") && !$0.contains("\\") &&
            !$0.split(separator: "/").contains("..") }) else { throw mhyError("IPA 包含无效路径。") }
        let entries = paths.filter {
            let parts = $0.split(separator: "/")
            return parts.count == 3 && parts[0] == "Payload" && parts[1].hasSuffix(".app") && parts[2] == "Info.plist"
        }
        guard entries.count == 1, let entry = entries.first, !entry.contains(where: { "*?[]".contains($0) }) else {
            throw mhyError("IPA 必须包含一个主应用。")
        }
        return try mhyAppInfo(data: archive(["-p", ipa.path, String(entry)]))
    }

    package static func install(_ ipa: URL, expected: mhyAppInfo, prepareLocalIOS: Bool = true) async throws {
        try await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            try mhyPaths.prepare()
            try mhyPaths.require(ipa)
            guard ipa.deletingLastPathComponent().standardizedFileURL.path == mhyPaths.dump.path else {
                throw mhyError("只允许从 Downloads/dump 安装游戏。")
            }
            let staging = mhyPaths.playCover.appendingPathComponent("." + UUID().uuidString)
            try mhyPaths.create(staging)
            defer { try? fm.removeItem(at: staging) }
            _ = try archive(["-oq", ipa.path, "-d", staging.path])
            let payload = staging.appendingPathComponent("Payload")
            try mhyPaths.require(payload)
            // Directory enumeration can expand an alias above HOME. Keep the checked parent.
            let apps = try fm.contentsOfDirectory(atPath: payload.path).filter { $0.hasSuffix(".app") }
            guard apps.count == 1, let name = apps.first else { throw mhyError("无法定位游戏包。") }
            let bundle = payload.appendingPathComponent(name, isDirectory: true)
            guard mhyPaths.contains(bundle) else {
                throw mhyError("无法定位游戏包。")
            }
            let info = try mhyAppInfo.read(bundle)
            guard info.id == expected.id, info.version == expected.version else {
                throw mhyError("安装包与选择的游戏不一致。")
            }
            let executable = bundle.appendingPathComponent(info.executable)
            guard mhyPaths.contains(executable) else {
                throw mhyError("无效的游戏入口。")
            }
            if prepareLocalIOS {
                try mhyCatalyst.prepare(bundle, executable: executable, staging: staging)
            }
            try validate(executable)
            let staged = mhyInstalledGame(info: info, url: bundle)
            try staged.check()
            try mhyPlayTools.installBundledIfNeeded(in: staged)
            if prepareLocalIOS, try mhyGameOptions.checkRuntime(staged), !mhyPlayTools.usesPrivateStorage(staged) {
                throw mhyError("安装包自带的 PlayTools 不支持独立目录，已保留原包。请使用未预装共享组件的安装包。")
            }
            let previous = try mhyInstallation.load(info.id)
            let paths = previous?.folders ?? mhyGameFolders(id: info.id)
            let destination = paths.bundle
            if previous == nil {
                try mhyPaths.require(destination, allowMissing: true)
                guard !fm.fileExists(atPath: destination.path) else {
                    throw mhyError("同名应用未由此启动器安装。请先移走该应用，再从 dump 安装。")
                }
                // A reinstallation may find an existing flat home with no receipt.
                // Only seed Data for a new container; never hide existing saves.
                if !fm.fileExists(atPath: paths.directory.path) {
                    try mhyPaths.create(paths.dataDirectory)
                }
            } else if previous?.readyGame == nil {
                throw mhyError("找不到游戏路径，请先在游戏设置中修复。")
            }
            try replaceBundle(paths, version: info.version, previous: previous) { incoming in
                try fm.moveItem(at: bundle, to: incoming)
                guard !DispatchQueue.main.sync(execute: { isRunning(info.id) }) else {
                    throw mhyError("请先退出游戏再安装或更新。")
                }
            }
        }.value
    }

    // Finish preparing and verifying the new copy before touching the old one.
    // Keep both sides on the destination volume, including for external disks.
    @discardableResult
    static func replaceBundle(_ paths: mhyGameFolders, version: String, previous: mhyInstallation?,
                              prepare: (URL) throws -> Void) throws -> mhyInstallation {
        let fm = FileManager.default
        let swap = paths.applications.appendingPathComponent(".install-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: swap, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var keepBackup = false
        defer { if !keepBackup { try? fm.removeItem(at: swap) } }
        let incoming = swap.appendingPathComponent("incoming.app", isDirectory: true)
        let backup = swap.appendingPathComponent("previous.app", isDirectory: true)
        try prepare(incoming)
        if let previous {
            guard previous.readyGame != nil, try mhyInstallation.load(paths.id) == previous else {
                throw mhyError("游戏安装位置已变化。")
            }
            try fm.moveItem(at: paths.bundle, to: backup)
            keepBackup = true
        }
        var placed = false
        do {
            try fm.moveItem(at: incoming, to: paths.bundle)
            placed = true
            let entry = try mhyInstallation.record(paths, version: version)
            try entry.save()
            keepBackup = false
            return entry
        } catch {
            if placed { try fm.moveItem(at: paths.bundle, to: incoming) }
            if previous != nil { try fm.moveItem(at: backup, to: paths.bundle) }
            keepBackup = false
            throw error
        }
    }

    package static func validate(_ executable: URL, under scope: URL = mhyPaths.root,
                                 dependency: (String) -> Void = { _ in }) throws {
        guard case .desktop = try mhyMachO.read(executable, main: true, under: scope, dependency: dependency) else {
            throw mhyError("需要 ARM64 macOS 或 Mac Catalyst 入口。未加密的 iOS 真机包请从「安装本地包」重新安装。")
        }
    }
}
