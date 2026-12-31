import Combine
import mhyPlayCore
import mhyStorage
import SwiftUI
import mhyCore

struct mhyGameState {
    let game: mhyGame
    var running = false
    var controllers: mhyControllerSession?
    var launching = false
    var launchActive: Bool { launching || running }
    // A saved installation can be offline. Only `installed` may be launched.
    var installation: mhyInstallation?
    var installed: mhyInstalledGame?
    var needsPathRepair: Bool { installation != nil && installed == nil }
    var store: mhyStoreInfo?
    var pendingIPA: URL?
    var task: mhyTaskProgress?
    var checking = false
    enum VersionIssue { case notPurchased, unavailable, saveFailed }
    var versionIssue: VersionIssue?

    var latest: String? { store?.version }
    var versionRecord: mhyVersionCache.Record? {
        if versionIssue == .notPurchased { return .notPurchased }
        return latest.map(mhyVersionCache.Record.available)
    }

    var needsUpdate: Bool {
        guard let version = installed?.info.version, let latest else { return false }
        return Self.isNewer(latest, than: version)
    }

    static func versionParts(_ version: String) -> [Int]? {
        var parts: [Int] = []
        for field in version.components(separatedBy: ".") {
            guard field.allSatisfy({ $0.isASCII && $0.isNumber }), let number = Int(field) else { return nil }
            parts.append(number)
        }
        // Compare 2, 2.0 and 02.00.0 alike without changing their display strings.
        while parts.count > 1, parts.last == 0 { parts.removeLast() }
        return parts
    }

    static func isNewer(_ candidate: String, than installed: String) -> Bool {
        guard let a = versionParts(candidate), let b = versionParts(installed) else { return false }
        return b.lexicographicallyPrecedes(a)
    }

    // Launching a current local version doesn't use the single download/install slot.
    var canLaunchDirectly: Bool { installed != nil && !needsUpdate }
    var showsStart: Bool { canLaunchDirectly || needsPathRepair }
    var offersDownload: Bool { task == nil && !showsStart && pendingIPA == nil }

    var button: String {
        if let task {
            if let percent = task.transfer?.percent { return "\(task.activity) \(percent)" }
            return task.activity
        }
        if running { return "运行中…" }
        if launching { return "启动中…" }
        if needsUpdate { return "更新" }
        if showsStart { return "开始游戏" }
        return pendingIPA == nil ? "获取游戏" : "安装游戏"
    }

    // An unvisited game has no online result yet; absence of a cache is not a non-purchase.
    var actionSummary: String {
        if offersDownload, latest == nil, !checking, versionIssue == .notPurchased {
            return "未安装·账号未购买该游戏"
        }
        return summary
    }

    var summary: String {
        if needsPathRepair, let installation { return "已安装 v" + installation.version + " · 路径不可用" }
        let localParts = installed.flatMap { Self.versionParts($0.info.version) }
        let local = installed.map { localParts == nil ? "已安装（版本未知）" : "已安装 v" + $0.info.version } ?? "未安装"
        if checking, let latest { return local + " · 上次 v\(latest) · 检查中" }
        if versionIssue == .notPurchased || (versionIssue == .unavailable && latest == nil) {
            return local + "·未购买该游戏"
        }
        if checking { return local + " · 正在检查账号版本" }
        if versionIssue == .saveFailed { return local + (latest.map { " · 上次 v" + $0 } ?? "") + " · 版本信息保存失败" }
        if versionIssue == .unavailable, let latest { return local + " · 上次 v\(latest)" }
        guard let latest else { return local == "未安装" ? "未安装 · 暂未获取" : local }
        guard let available = Self.versionParts(latest) else { return local + " · 账号版本无效" }
        if available == localParts { return local }
        return local + " · 账号可用版本 v" + latest
    }
}

struct mhyUpdateCheck {
    private let name: String
    let version: String
    let store: mhyStoreInfo

    init(_ state: mhyGameState, version: String) throws {
        let version = version.trimmingCharacters(in: .whitespacesAndNewlines)
        guard mhyGameState.versionParts(version) != nil else {
            throw mhyError("未获取到有效的账号可用版本。")
        }
        name = state.game.name
        self.version = version
        store = mhyStoreInfo(id: state.game.storeID, bundleId: state.store?.bundleId, version: version)
    }

    func message(installed: String?) -> String {
        let available = "账号可用版本：v\(version)"
        guard let installed else { return "「\(name)」尚未安装。\n\(available)" }
        guard mhyGameState.versionParts(installed) != nil else {
            return "「\(name)」无法判断是否有更新。\n已安装：版本未知 · \(available)"
        }
        let versions = "已安装：v\(installed) · \(available)"
        let status = mhyGameState.isNewer(version, than: installed) ? "有可用更新" : "暂无可用更新"
        return "「\(name)」\(status)。\n\(versions)"
    }
}

@MainActor
final class mhyLibrary: ObservableObject {
    @Published private(set) var games: [mhyGameState]
    struct CloseRequest: Identifiable {
        let index: Int
        fileprivate let app: NSRunningApplication
        var id: ObjectIdentifier { ObjectIdentifier(app) }
    }

    struct PluginRequest: Identifiable {
        let title: String
        let entry: mhyInstallation
        var id: String { entry.id }
    }

    @Published var postInstallPlugins: PluginRequest?
    @Published var closeRequest: CloseRequest?
    private var sessions: [Int: (app: NSRunningApplication, exit: AnyCancellable, closing: Bool, started: ContinuousClock.Instant)] = [:]
    @Published var message: String?
    @Published var acquisition: Int? {
        didSet { if acquisition != nil { startupCheck?.cancel() } }
    }
    private var startupCheck: Task<Void, Never>?
    let account: mhyAccount
    @Published var showPathAlert = false
    @Published private(set) var movingGame = false
    var busy: Bool { operation != nil || movingGame }
    private var operation: Task<Void, Never>?
    private var localPackages: [(url: URL, info: mhyAppInfo)] = []
    private var accountSelection: AnyCancellable?

    typealias Download = @MainActor (Int, mhyAcquisition) async throws -> Void
    private let download: Download?

    init(account: mhyAccount, catalog: [mhyGame] = mhyGame.all, download: Download? = nil) {
        games = catalog.map { mhyGameState(game: $0) }
        self.account = account
        self.download = download
        // @Published emits before assignment. Resolve the profile from the incoming value,
        // including the initial emission, so the first frame already has this account's data.
        accountSelection = account.$preferences.map { preferences in
            (id: preferences.accounts.first { $0.id == preferences.selected }?.id, game: preferences.game)
        }.removeDuplicates { $0.id == $1.id }.sink { [weak self] selection in
            self?.restoreVersions(for: selection.id, selected: selection.game)
        }
    }

    // Process the visible game first without moving any of the launcher's stable game indices.
    private func loadOrder(selected: Int) -> [Int] {
        guard games.indices.contains(selected) else { return Array(games.indices) }
        return [selected] + games.indices.filter { $0 != selected }
    }

    private func restoreVersions(for accountID: UUID?, selected: Int) {
        let cache = accountID.map(mhyVersionCache.init(accountID:))
        let apps = mhyInstallation.discover()
        var restored = games
        for index in loadOrder(selected: selected) {
            var state = restored[index]
            state.checking = false
            state.store = nil
            state.versionIssue = nil
            switch cache?[state.game] {
            case .available(let version): state.store = try? mhyUpdateCheck(state, version: version).store
            case .notPurchased: state.versionIssue = .notPurchased
            case nil: break
            }
            restored[index] = withLocalState(state, apps: apps)
        }
        games = restored
    }

    private func withLocalState(_ state: mhyGameState, apps: [mhyInstallation]) -> mhyGameState {
        var updated = state
        updated.installation = apps.first { entry in
            if let id = state.game.knownBundleID ?? state.store?.bundleId { return entry.id == id }
            guard let app = entry.application else { return false }
            return state.game.matches(app.info, store: state.store)
        }
        updated.installed = updated.installation?.readyGame
        let matches = localPackages.filter {
            state.game.matches($0.info, store: state.store) &&
            mhyPaths.contains($0.url) &&
            (state.latest == nil || state.latest == $0.info.version)
        }
        updated.pendingIPA = matches.max {
            mhyGameState.isNewer($1.info.version, than: $0.info.version)
        }?.url
        return updated
    }

    func scan() {
        let apps = mhyInstallation.discover()
        for index in loadOrder(selected: account.preferences.game) {
            let state = games[index]
            let updated = withLocalState(state, apps: apps)
            if updated.installation != state.installation || updated.installed != state.installed ||
                updated.pendingIPA != state.pendingIPA {
                games[index] = updated
            }
        }
    }

    func refreshPackages() async {
        let found = await Task.detached(priority: .utility) {
            guard mhyPaths.contains(mhyPaths.dump) else { return [(url: URL, info: mhyAppInfo)]() }
            let files = (try? FileManager.default.contentsOfDirectory(
                at: mhyPaths.dump, includingPropertiesForKeys: [.isRegularFileKey], options: .skipsHiddenFiles
            )) ?? []
            return files.compactMap { entry -> (url: URL, info: mhyAppInfo)? in
                guard entry.pathExtension.lowercased() == "ipa" else { return nil }
                // Enumeration may canonicalize an alias above the user's home (e.g. /tmp).
                // Keep the managed parent and validate each child without following links.
                let url = mhyPaths.dump.appendingPathComponent(entry.lastPathComponent, isDirectory: false)
                guard mhyPaths.contains(url),
                      let info = try? mhyRuntime.inspect(url) else { return nil }
                return (url, info)
            }
        }.value
        localPackages = found
        scan()
    }

    typealias VersionLookup = @MainActor (mhyGame, mhyAccount) async throws -> String

    // Only an explicit selection requests an online version. Let the previous query
    // release account.busy before checking the newly selected game.
    func refresh(lookup: VersionLookup? = nil) async {
        let index = account.preferences.game
        guard games.indices.contains(index), let accountID = account.selected?.id, !Task.isCancelled else { return }
        if let previous = startupCheck {
            previous.cancel()
            await previous.value
        }
        while !Task.isCancelled {
            if acquisition != nil {
                for await presented in $acquisition.values where presented == nil { break }
            }
            guard !Task.isCancelled, account.selected?.id == accountID,
                  account.preferences.game == index, !busy else { return }
            let check = Task {
                guard !Task.isCancelled, account.selected?.id == accountID,
                      account.preferences.game == index, acquisition == nil else { return }
                await checkUpdate(index, automatic: true, lookup: lookup)
            }
            startupCheck = check
            await withTaskCancellationHandler { await check.value } onCancel: { check.cancel() }
            guard startupCheck == check else { return }
            startupCheck = nil
            if !check.isCancelled { return }
        }
    }

    func checkUpdate(_ index: Int, automatic: Bool = false, lookup: VersionLookup? = nil) async {
        guard operation == nil, !games[index].checking, !account.busy, !account.verification else { return }
        let game = games[index].game
        guard let accountID = account.selected?.id else {
            if !automatic {
                message = "检查「\(game.name)」更新需要中国大陆 Apple 账号，请先在「启动器设置」→「Apple 账号」中登录并选择账号。"
            }
            return
        }
        // Serialize account requests, but only manual checks show progress over a cached result.
        account.busy = true
        if !automatic { games[index].checking = true }
        defer {
            account.busy = false
            if !automatic { games[index].checking = false }
        }
        let purchaseHint = "「\(game.name)」检测更新失败：当前 Apple 账号暂未购买该游戏。"
        let result: mhyUpdateCheck?
        do {
            let version: String
            if let lookup {
                version = try await lookup(game, account)
            } else {
                version = try await mhyDownloads.checkVersion(game, client: account.session())
            }
            result = try mhyUpdateCheck(games[index], version: version)
        } catch is mhyDownloads.NotPurchased {
            result = nil  // Only a complete catalog can supersede a known version with no purchase.
        } catch {
            guard !automatic, !Task.isCancelled, account.selected?.id == accountID else { return }
            if error is mhyDownloads.IncompleteCatalog {
                if games[index].latest == nil, games[index].versionIssue == nil {
                    games[index].versionIssue = .unavailable
                }
                message = purchaseHint
            } else {
                message = "「\(game.name)」检测更新失败：\(error.localizedDescription)"
            }
            return
        }
        guard !Task.isCancelled, account.selected?.id == accountID else { return }
        let record = result.map { mhyVersionCache.Record.available($0.version) } ?? .notPurchased
        let retrySave = !automatic && games[index].versionIssue == .saveFailed
        if !record.matches(games[index].versionRecord) || retrySave {
            do {
                try mhyVersionCache.save(record, for: game, accountID: accountID)
            } catch {
                guard !automatic else { return }
                if games[index].versionIssue != .saveFailed { games[index].versionIssue = .saveFailed }
                message = "「\(game.name)」版本信息保存失败，请检查启动器目录的写入权限。"
                return
            }
            var updated = games[index]
            updated.store = result?.store
            updated.versionIssue = result == nil ? .notPurchased : nil
            games[index] = withLocalState(updated, apps: mhyInstallation.discover())
        }
        if !automatic { message = result?.message(installed: games[index].installation?.version) ?? purchaseHint }
    }

    func closeGame(_ request: CloseRequest) {
        let index = request.index
        // A prompt from a previous launch must never close a replacement process.
        guard let session = sessions[index], session.app === request.app,
              !session.closing, !session.app.isTerminated else { return }
        if session.app.forceTerminate() {
            // Only the exit notification ends the session.
            sessions[index]?.closing = true
        } else if !session.app.isTerminated {
            message = "无法关闭「\(games[index].game.name)」，请在游戏中手动退出。"
        }
    }

    func run(_ index: Int) {
        if let session = sessions[index] {
            guard !session.closing, !session.app.isTerminated else { return }
            closeRequest = CloseRequest(index: index, app: session.app)
            return
        }
        guard !games[index].launching else { return }
        scan()
        let state = games[index]
        if state.needsPathRepair {
            showPathAlert = true
        } else if state.canLaunchDirectly, let local = state.installed {
            launch(local)
        } else {
            guard !busy else { message = "已有游戏正在下载或安装。"; return }
            acquisition = index
        }
    }

    func localPackage(_ index: Int, options: mhyAcquisition) -> URL? {
        let state = games[index]
        guard options.usesDefaultListing(state.game) else { return nil }
        guard let version = options.requestedVersion else { return state.pendingIPA }
        return localPackages.first {
            $0.info.id == options.identifier && $0.info.version == version && mhyPaths.contains($0.url)
        }?.url
    }

    func acquisitionIssue(_ index: Int, options: mhyAcquisition) -> String? {
        if games[index].needsPathRepair { return "找不到路径，请先在游戏设置中填写。" }
        if busy { return "已有游戏正在下载或安装。" }
        if account.busy { return "正在处理 Apple 账号请求，请稍候。" }
        if account.verification { return "请先完成 Apple 账号双重认证，或取消登录。" }
        if let error = options.validationError { return error }
        if account.selected == nil && localPackage(index, options: options) == nil {
            return "请先在此页面登录或选择与商店区域一致的 Apple 账号，再开始下载。"
        }
        return nil
    }

    func canBegin(_ index: Int, options: mhyAcquisition) -> Bool {
        acquisitionIssue(index, options: options) == nil
    }

    private func downloadOriginal(_ index: Int, options: mhyAcquisition) async throws -> URL {
        let client = try await account.session(region: options.region)
        try Task.checkCancellation()
        return try await mhyDownloads.fetch(games[index].game, options: options, client: client) { status, transfer in
            guard !Task.isCancelled else { return }
            self.report(index, status, transfer)
        }
    }

    func cancelDownload(_ index: Int) {
        guard games.indices.contains(index), games[index].task?.canCancelDownload == true,
              let operation, !operation.isCancelled else { return }
        operation.cancel()
        report(index, "正在取消")
    }

    func begin(_ index: Int, options: mhyAcquisition) {
        guard acquisition == index, canBegin(index, options: options) else { return }
        let file = localPackage(index, options: options)
        acquisition = nil
        if let file {
            install(index, from: file)
            return
        }
        report(index, "准备下载")
        operation = Task {
            defer { operation = nil; games[index].task = nil }
            do {
                try Task.checkCancellation()
                if let download {
                    try await download(index, options)
                    try Task.checkCancellation()
                    message = "下载完成。"
                    return
                }
                let original = try await downloadOriginal(index, options: options)
                try Task.checkCancellation()
                try await installDownloaded(index, options: options, original: original)
                try Task.checkCancellation()
            } catch is mhyDownloads.CancellationUnconfirmed {
                message = "本地下载已停止，但未能确认下载服务已取消任务，请检查服务中的下载状态。"
            } catch is CancellationError {
                return
            } catch {
                if !Task.isCancelled { message = error.localizedDescription }
            }
        }
    }

    // 下载完成后：original → 砸壳到 dump → 删除 original → 安装到 Applications → 清理 dump
    private func installDownloaded(_ index: Int, options: mhyAcquisition, original: URL) async throws {
        let game = games[index].game
        try Task.checkCancellation()
        let app = try await mhyDownloads.readIPA(original)
        guard game.matches(app, store: nil) else {
            throw mhyError("下载的 IPA 与所选游戏不匹配。")
        }
        try Task.checkCancellation()

        let client = try await account.session(region: options.region)

        // 将原版 IPA 移入 dump 目录，作为砸壳输入（砸壳输出与输入在同一目录）
        try mhyPaths.create(mhyPaths.dump)
        let dumpIPA = mhyPaths.dump.appendingPathComponent(original.lastPathComponent, isDirectory: false)
        try? FileManager.default.removeItem(at: dumpIPA)
        try FileManager.default.moveItem(at: original, to: dumpIPA)
        try Task.checkCancellation()

        report(index, "正在砸壳")
        let outcome = try await mhyIPADown.decrypt(ipa: dumpIPA, client: client) { _ in }
        try Task.checkCancellation()

        // 砸壳报告 json 已在 decrypt.py 端删除；此处再防御性清理可能残留的同名 json
        let stem = dumpIPA.deletingPathExtension().lastPathComponent
        let reportJSON = mhyPaths.dump.appendingPathComponent(stem + ".decrypted.json", isDirectory: false)
        try? FileManager.default.removeItem(at: reportJSON)

        report(index, "安装中")
        let previousInstallation = mhyInstallation.discover().first { $0.id == app.id }
        let targetContainer = previousInstallation?.folders.item(.containers) ?? mhyGameDataMigration.containerDirectory(for: app.id)
        let freshInstall = previousInstallation == nil && !FileManager.default.fileExists(atPath: targetContainer.path)
        try await mhyRuntime.install(outcome.outputURL, expected: app)

        // 清理 dump：砸壳输入与输出均不保留
        try? FileManager.default.removeItem(at: dumpIPA)
        try? FileManager.default.removeItem(at: outcome.outputURL)
        try? FileManager.default.removeItem(at: reportJSON)
        // 安装成功后清掉服务账号目录里的同一安装包缓存
        let discarded = await mhyDownloads.discardLibrary(bundleID: app.id, version: app.version,
                                                          storeID: game.storeID, client: client)

        scan()
        await finishInstallation(index, app: app, fresh: freshInstall,
                                 cleanupNotice: discarded ? nil : "游戏已安装成功，但账号目录中的安装包缓存未能清理。")
    }

    private func finishInstallation(_ index: Int, app: mhyAppInfo, fresh: Bool, cleanupNotice: String?) async {
        let game = games[index].game
        let migration = await offerExistingDataMigration(index: index, game: game, appID: app.id, fresh: fresh)
        let notices = [cleanupNotice, migration].compactMap { $0 }
        if !notices.isEmpty { message = notices.joined(separator: "\n") }

        // Selection may have changed while the installation ran in the background.
        guard !Task.isCancelled, let entry = games[index].installation, games[index].installed != nil,
              entry.id == app.id, entry.version == app.version else { return }
        postInstallPlugins = PluginRequest(title: game.name, entry: entry)
    }

    private func offerExistingDataMigration(index: Int, game: mhyGame, appID: String, fresh: Bool) async -> String? {
        guard fresh, let source = mhyGameDataMigration.source(for: appID) else { return nil }
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "检测到本机已存在游戏数据"
        alert.informativeText = "在「\(source.location.rawValue)」中检测到「\(game.name)」的游戏数据，是否迁移过来？\n\n将复制数据到启动器，原数据会保留。"
        alert.addButton(withTitle: "是")
        alert.addButton(withTitle: "否")
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        report(index, "正在迁移游戏数据")
        do {
            try await Task.detached(priority: .userInitiated) {
                try mhyGameDataMigration.migrate(id: appID, from: source)
            }.value
            return "已从「\(source.location.rawValue)」迁移游戏数据。"
        } catch {
            return "游戏已安装，但数据迁移失败：\(error.localizedDescription)"
        }
    }


    func launch(_ game: mhyInstalledGame) {
        guard !movingGame, let index = games.firstIndex(where: { $0.installed == game }) else {
            message = "游戏安装位置已变化，请刷新后重试。"
            return
        }
        guard !games[index].launchActive, games[index].task == nil else { return }
        games[index].launching = true
        Task { [self] in
            defer { games[index].launching = false }
            do {
                if !mhyRuntime.isRunning(game.info.id), mhyPlayTools.supportsPlugins(game) {
                    let plugin = mhyDesktopPlugin(bundleID: game.info.id)
                    try plugin.confirmDesktopPluginIfNeeded { filename in
                        let alert = NSAlert()
                        alert.alertStyle = .warning
                        alert.messageText = "为「\(games[index].game.name)」启用桌面模式插件？"
                        alert.informativeText = "\(filename) 将在游戏进程中执行，可访问游戏数据。仅启用你信任的文件。选择不启用后不会再询问，可在「游戏设置 → 插件管理」中更改。"
                        alert.addButton(withTitle: "不启用并启动")
                        alert.addButton(withTitle: "启用并启动")
                        return alert.runModal() == .alertSecondButtonReturn
                    }
                }
                let controllers = mhyControllerSession(game)
                let app = try await mhyRuntime.launch(game, controllers: controllers)
                games[index].controllers = controllers
                // Observe this exact application, including an exit between open and subscription.
                let exit = app.publisher(for: \.isTerminated, options: [.initial, .new])
                    .filter { $0 }.prefix(1).receive(on: DispatchQueue.main)
                    .sink { [weak self] _ in self?.gameExited(index) }
                sessions[index] = (app, exit, closing: false, started: .now)
                games[index].running = true
            } catch {
                scan()
                if games[index].needsPathRepair {
                    showPathAlert = true
                } else { message = "「\(games[index].game.name)」启动失败：\(error.localizedDescription)" }
            }
        }
    }

    private func gameExited(_ index: Int) {
        guard let session = sessions.removeValue(forKey: index) else { return }
        if closeRequest?.index == index { closeRequest = nil }
        games[index].running = false
        games[index].controllers = nil
        if session.started.duration(to: .now) < .seconds(1) {
            guard !session.closing else { return }
            message = "「\(games[index].game.name)」启动后立即退出，请检查安装完整性和系统兼容性。"
        }
    }

    func saveSettings(_ settings: inout mhyPlaySettings, for entry: mhyInstallation) throws {
        guard !busy, !mhyRuntime.isRunning(entry.id) else { throw mhyError("请先退出游戏并等待安装任务完成。") }
        try settings.save(for: entry)
    }

    // Only operations that can replace the registered application need a library scan.
    private func editInstallation(_ entry: mhyInstallation, operation: () async throws -> mhyInstallation) async throws -> mhyInstallation {
        guard !busy, !mhyRuntime.isRunning(entry.id) else { throw mhyError("请先退出游戏并等待安装任务完成。") }
        movingGame = true
        defer { movingGame = false; scan() }
        return try await operation()
    }

    func addPlayTools(to entry: mhyInstallation) async throws -> mhyInstallation {
        try await editInstallation(entry) { try await mhyPlayTools.install(to: entry) }
    }

    func removePlayTools(from entry: mhyInstallation) async throws -> mhyInstallation {
        try await editInstallation(entry) { try await mhyPlayTools.remove(from: entry) }
    }

    func relocate(_ entry: mhyInstallation, applications: String, containers: String) async throws -> mhyInstallation {
        try await editInstallation(entry) {
            try await Task.detached(priority: .userInitiated) {
                try entry.relocate(applications: applications, containers: containers)
            }.value
        }
    }

    func confirmUninstall(_ index: Int) {
        scan()
        guard !busy, let entry = games[index].installation else { return }
        do {
            let managed = mhyPaths.contains(entry.folders.item(.applications)) &&
                mhyPaths.contains(entry.folders.item(.containers), allowMissing: true)
            try mhyRuntime.uninstall(entry, removeApplication: managed && entry.application != nil, confirm: { app, container, preferences in
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = "卸载「" + games[index].game.name + "」？"
                if let app {
                    var items = ["游戏程序：\(app.path)"]
                    if let container { items.append("游戏数据（含本地存档）：\(container.path)") }
                    if let preferences { items.append("游戏偏好设置：\(preferences.path)") }
                    let notice = container == nil ? "未找到游戏数据目录。" : ""
                    alert.informativeText = notice + "将以下项目移到废纸篓，并清除安装记录和自定义路径。\n" + items.joined(separator: "\n")
                } else {
                    alert.informativeText = "无法确认游戏程序的位置。仅清除安装记录和自定义路径，不删除磁盘上的文件或存档。"
                }
                alert.addButton(withTitle: "取消")
                alert.addButton(withTitle: app == nil ? "清除记录" : "卸载游戏").hasDestructiveAction = true
                return alert.runModal() == .alertSecondButtonReturn && !busy
            })
        } catch { message = error.localizedDescription }
        scan()
    }

    func report(_ index: Int, _ activity: String, _ transfer: mhyTransfer? = nil,
                at now: ContinuousClock.Instant = .now) {
        let previous = games[index].task
        games[index].task = mhyTaskProgress(activity, transfer: transfer, previous: previous, at: now)
    }

    private func install(_ index: Int, from file: URL) {
        guard operation == nil, !account.busy else {
            message = "另一款游戏正在下载或安装，请稍后再试。"
            return
        }
        report(index, "检查 IPA")
        operation = Task {
            defer { operation = nil; games[index].task = nil }
            do {
                try await submit(index, file)
            } catch is CancellationError {
                scan()
            } catch {
                message = error.localizedDescription
                scan()
            }
        }
    }

    private func submit(_ index: Int, _ file: URL) async throws {
        guard file.pathExtension.lowercased() == "ipa" else { throw mhyError("请选择 .ipa 文件。") }
        let cleanup = try await mhyPackageCleanup(file: file, game: games[index].game)
        let app = cleanup.app
        try Task.checkCancellation()
        scan()
        let state = games[index]
        guard state.game.matches(app, store: state.store) else {
            throw mhyError("此 IPA 属于「\(app.name)」，与选择的游戏不匹配。")
        }
        if let installed = state.installed {
            guard installed.info.id == app.id else { throw mhyError("IPA 的 Bundle ID 与已安装游戏不符。") }
            guard !mhyRuntime.isRunning(app.id) else {
                throw mhyError("请先退出游戏再更新。")
            }
            let alert = NSAlert()
            alert.messageText = "替换「\(state.game.name)」？"
            alert.informativeText = "启动器将用 v\(app.version) 替换已安装的 v\(installed.info.version)。"
            alert.addButton(withTitle: "替换")
            alert.addButton(withTitle: "取消")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        try cleanup.checkSource()
        report(index, "安装中")
        let previousInstallation = mhyInstallation.discover().first { $0.id == app.id }
        let targetContainer = previousInstallation?.folders.item(.containers) ?? mhyGameDataMigration.containerDirectory(for: app.id)
        let freshInstall = previousInstallation == nil && !FileManager.default.fileExists(atPath: targetContainer.path)
        try await mhyRuntime.install(file, expected: app)
        scan()
        let cleaned = try cleanup.finish(registered: games[index].installed?.info)
        localPackages.removeAll { $0.url.path == file.path }
        games[index].pendingIPA = nil
        var cleanupNotice: String?
        if !cleaned {
            cleanupNotice = "游戏已安装成功，但部分安装包未能安全清理。请检查 Downloads 目录。"
        } else if let client = account.activeService(),
                  !(await mhyDownloads.discardLibrary(bundleID: app.id, version: app.version,
                                                      storeID: state.game.storeID, client: client)) {
            cleanupNotice = "游戏已安装成功，但账号目录中的安装包缓存未能清理。"
        }
        await finishInstallation(index, app: app, fresh: freshInstall, cleanupNotice: cleanupNotice)
    }
}
