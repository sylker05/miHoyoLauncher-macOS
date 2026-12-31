import Darwin
import Foundation
import mhyPlayCore
import mhyStorage
import mhyCore

struct mhyStoreInfo {
    let id: Int64
    let bundleId: String?
    let version: String?
}

enum mhyDownloads {
    struct NotPurchased: LocalizedError {
        let name: String
        var errorDescription: String? { "「\(name)」：当前 Apple 账号暂未购买该游戏。" }
    }

    // The UI uses the same purchase hint during sync, but this is not a durable result.
    struct IncompleteCatalog: LocalizedError {
        var errorDescription: String? { "已购目录尚未完整同步，请稍后重试。" }
    }

    static func readIPA(_ url: URL) async throws -> mhyAppInfo {
        try await Task.detached(priority: .userInitiated) { try mhyRuntime.inspect(url) }.value
    }

    static func file(for game: mhyGame, version: String) -> URL {
        mhyPaths.original.appendingPathComponent("\(game.storeID)-\(version).ipa", isDirectory: false)
    }

    static func matchingOriginal(for game: mhyGame, version: String) -> URL? {
        guard !version.isEmpty, version.allSatisfy({ $0.isNumber || $0 == "." }) else { return nil }
        return file(for: game, version: version)
    }

    /// Library entries produced for this verified bundle and version. Other versions and
    /// games stay untouched; entries without a bundle fall back to the store identifier.
    static func libraryIDs(for bundleID: String, version: String, storeID: Int64,
                           in items: [mhyService.LibraryItem]) -> [String] {
        items.filter { item in
            guard item.version == version else { return false }
            if let bundle = item.bundle, !bundle.isEmpty { return bundle == bundleID }
            return item.appId == String(storeID)
        }.map(\.id)
    }

    /// Remove the service-side package cache created for an installed app. The service keeps
    /// its own copy under Accounts/<id>/packages until the library entry is deleted.
    /// Best effort: a failure is reported by the caller, never treated as an install failure.
    static func discardLibrary(bundleID: String, version: String, storeID: Int64,
                               client: mhyService) async -> Bool {
        do {
            let state = try await client.state()
            let items = try await client.library(limit: 1024).items ?? []
            let ids = libraryIDs(for: bundleID, version: version, storeID: storeID, in: items)
            guard !ids.isEmpty else { return true }
            try await client.deleteLibraryItems(ids: ids, csrf: state.csrf)
            return true
        } catch { return false }
    }

    static func verifyPurchase(
        _ game: mhyGame,
        read: () async throws -> mhyService.CatalogPage,
        refresh: () async throws -> Bool
    ) async throws {
        let id = String(game.storeID)
        var page = try await read()
        if page.items?.contains(where: { $0.id == id }) == true { return }

        var pending = false
        do {
            do {
                pending = try await refresh()
            } catch let error as mhyService.ClientError where error == .server("busy") {
                // Another catalog refresh is already running; wait for the existing sync.
                pending = true
            }
            page = try await read()
            if pending {
                for _ in 0..<10 {
                    if page.items?.contains(where: { $0.id == id }) == true { return }
                    try await Task.sleep(for: .seconds(1))
                    page = try await read()
                }
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw mhyError("同步「\(game.name)」的已购记录失败。\(error.localizedDescription)")
        }
        // After a completed refresh, total=0 with an explicit empty list is a valid
        // purchase history. A missing list or an unfinished sync is still unknown.
        guard let items = page.items else { throw IncompleteCatalog() }
        if items.contains(where: { $0.id == id }) { return }
        guard !pending, page.total == items.count else { throw IncompleteCatalog() }
        throw NotPurchased(name: game.name)
    }

    static func selectVersion(_ requested: String?, from versions: mhyService.VersionPage) throws -> mhyService.AppVersion {
        guard let selected = versions.items?.first(where: { item in
            requested.map { $0 == item.version } ?? (item.latest == true)
        }), !selected.id.isEmpty, mhyGameState.versionParts(selected.version) != nil else {
            if let requested { throw mhyError("账号可用版本列表中没有 v\(requested)，请重新选择版本。") }
            throw mhyError("下载服务未返回可下载的最新版本。")
        }
        return selected
    }

    private static func availableVersion(for game: mhyGame, client: mhyService, requested: String? = nil,
                                         region: String = "cn") async throws -> (version: mhyService.AppVersion, csrf: String) {
        let state = try await client.state()
        guard state.account?.storeRegion == region else { throw mhyError("请登录所选商店区域的 Apple 账号。") }
        try await verifyPurchase(game, read: { try await client.catalog(limit: 1024) },
                                 refresh: { try await client.refreshCatalog(csrf: state.csrf) })
        // The picker only offers the newest page (limit 30), so reuse that warmed page
        // instead of asking the service to resolve metadata for up to 100 old versions.
        let versions = try await client.versions(appId: String(game.storeID), csrf: state.csrf,
                                                 limit: 30, allPages: false)
        return (try selectVersion(requested, from: versions), state.csrf)
    }

    static func checkVersion(_ game: mhyGame, client: mhyService) async throws -> String {
        try await availableVersion(for: game, client: client).version.version
    }

    static func fetch(_ base: mhyGame, options: mhyAcquisition, client: mhyService,
                      progress: @MainActor (String, mhyTransfer?) -> Void) async throws -> URL {
        let game = try await options.resolve(base)
        try Task.checkCancellation()
        await progress("检查已购记录", nil)
        let (selected, csrf) = try await availableVersion(for: game, client: client,
                                                         requested: options.requestedVersion, region: options.region)
        let id = String(game.storeID)
        try mhyPaths.create(mhyPaths.original)
        let destination = file(for: game, version: selected.version)
        try mhyPaths.require(destination, allowMissing: true)
        if FileManager.default.fileExists(atPath: destination.path) {
            let saved = try await readIPA(destination)
            guard game.matches(saved, store: nil), saved.version == selected.version else {
                throw mhyError("原版 IPA 与当前游戏版本不符。")
            }
            return destination
        }
        let job = ServiceDownload(appID: id, version: selected.version, bundleID: game.knownBundleID,
                                  read: { try await client.library(limit: 1024, timeout: $0).items ?? [] },
                                  cancel: { try await client.cancelDownload(id: $0, csrf: csrf) })
        return try await job.download(shared: client.isShared, queue: {
            try await client.queueDownload(appId: id, versionId: selected.id, csrf: csrf, region: options.region)
        }, remove: { itemID in
            try await client.deleteLibraryItems(ids: [itemID], csrf: csrf)
        }, export: { itemID in
            try await saveOriginal(for: game, version: selected.version, to: destination) { temp in
                let export = try await client.exportLibraryItem(id: itemID, csrf: csrf)
                try await client.downloadExport(export, to: temp) { received, total in
                    await progress("保存中", mhyTransfer(received: received, total: total, speed: nil))
                }
            }
        }, progress: progress)
    }

    // An open file can still accept writes after Finder has removed its name. If only
    // this local copy disappeared, export again from the intact service cache first.
    static func saveOriginal(for game: mhyGame, version: String, to destination: URL,
                             receive: (URL) async throws -> Void) async throws -> URL {
        let fm = FileManager.default
        var retried = false
        while true {
            try Task.checkCancellation()
            let temp = mhyPaths.original.appendingPathComponent(UUID().uuidString + ".ipa", isDirectory: false)
            defer { if mhyPaths.contains(temp) { _ = unlink(temp.path) } }
            try await receive(temp)
            try Task.checkCancellation()
            do {
                let app = try await readIPA(temp)
                guard game.matches(app, store: nil), app.version == version else {
                    throw mhyError("下载文件的游戏或版本与所选项目不符。")
                }
                try Task.checkCancellation()
                try fm.moveItem(at: temp, to: destination)
                return destination
            } catch {
                try Task.checkCancellation()
                guard mhyPaths.contains(temp, allowMissing: true), !fm.fileExists(atPath: temp.path) else { throw error }
                guard !retried else { throw mhyError("保存中的 IPA 再次丢失，请检查磁盘或清理工具后重试。") }
                retried = true
            }
        }
    }

    struct CancellationUnconfirmed: Error {}

    struct ServiceDownload {
        let appID: String
        let version: String
        var bundleID: String? = nil
        let read: @Sendable (TimeInterval) async throws -> [mhyService.LibraryItem]
        let cancel: @Sendable (String) async throws -> Void

        private func active(_ item: mhyService.LibraryItem) -> Bool {
            item.status != "failed" && item.status != "canceled" && item.status != "done"
        }

        private struct MissingPackage: Error { let id: String }

        static func matches(_ item: mhyService.LibraryItem, appID: String, version: String,
                            bundleID: String?) -> Bool {
            guard !item.id.isEmpty else { return false }
            // Some library rows only identify the app by bundle. Never override a
            // conflicting store ID or attach to a different build of the same game.
            if let bundleID, let bundle = item.bundle, !bundle.isEmpty, bundle != bundleID { return false }
            if let storeID = item.appId, !storeID.isEmpty {
                guard storeID == appID else { return false }
            } else {
                guard bundleID?.isEmpty == false && item.bundle == bundleID else { return false }
            }
            // In-progress (and failed) transfer rows from the service list an empty
            // version string; the display version only appears once the package is ready.
            let listed = (item.version ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return listed.isEmpty || listed == version
        }

        private func matchingItems(timeout: TimeInterval) async throws -> [mhyService.LibraryItem] {
            try await read(timeout).filter {
                Self.matches($0, appID: appID, version: version, bundleID: bundleID)
            }
        }

        // Re-read before deleting: a second launcher may have started a replacement.
        // A submission error can arrive before we have an ID; never guess between rows.
        private func clearMissingPackage(id: String?, remove: (String) async throws -> Void) async throws {
            let items = try await matchingItems(timeout: 10)
            try Task.checkCancellation()
            guard !items.contains(where: active) else {
                throw mhyError("该版本仍有下载任务，未清理缓存，请稍后重试。")
            }
            let stale = items.filter { item in
                (id == nil || item.id == id) &&
                    (item.status == "done" || (item.status == "failed" && item.error == "missing_package"))
            }
            guard stale.count <= 1 else {
                throw mhyError("无法确定丢失的安装包对应哪条记录，未清理缓存。")
            }
            if let item = stale.first { try await remove(item.id) }
        }

        func download(shared: Bool, queue: () async throws -> Void, remove: (String) async throws -> Void,
                      export: (String) async throws -> URL,
                      progress: @MainActor (String, mhyTransfer?) -> Void) async throws -> URL {
            var retried = false
            while true {
                var itemID: String?
                do {
                    let id = try await wait(shared: shared, queue: queue, progress: progress)
                    itemID = id
                    // The service has finished. Cancellation here only stops the local export.
                    try Task.checkCancellation()
                    await progress("正在保存 IPA", nil)
                    try Task.checkCancellation()
                    return try await export(id)
                } catch let missing as MissingPackage {
                    itemID = missing.id
                } catch mhyService.ClientError.server("missing_package") {
                    // Submission or export reported a missing service-side package.
                }
                try Task.checkCancellation()
                guard !retried else { throw mhyError("安装包再次丢失，请检查磁盘或清理工具后重试。") }
                retried = true
                await progress("清理失效安装包", nil)
                try Task.checkCancellation()
                try await clearMissingPackage(id: itemID, remove: remove)
            }
        }

        private func lookup(id: String?, timeout: TimeInterval) async throws -> mhyService.LibraryItem? {
            let matches = try await matchingItems(timeout: timeout).filter { id == nil || $0.id == id }
            let running = matches.filter(active)
            guard running.count <= 1 else { throw mhyError("存在多个相同版本的下载任务，无法确定当前任务。") }
            return running.first ?? matches.first
        }

        func wait(shared: Bool, syncTimeout: Duration = .seconds(60), queue: () async throws -> Void,
                  progress: @MainActor (String, mhyTransfer?) -> Void) async throws -> String {
            try Task.checkCancellation()
            if shared, let existing = try await lookup(id: nil, timeout: 5), active(existing) {
                throw mhyError("下载服务中已有此版本的任务，请勿重复提交。")
            }
            var itemID: String?
            await progress("正在提交任务", nil)
            try Task.checkCancellation()
            do {
                try await queue()
                let deadline = ContinuousClock.now + .seconds(7200)
                var lastSeen = ContinuousClock.now
                while .now < deadline {
                    try Task.checkCancellation()
                    if let item = try await lookup(id: itemID, timeout: 60) {
                        lastSeen = .now
                        itemID = item.id
                        switch item.status {
                        case "failed" where item.error == "missing_package": throw MissingPackage(id: item.id)
                        case "failed", "canceled": throw mhyError(item.error ?? "下载中断。")
                        case "done": return item.id
                        default:
                            if let received = item.received, received >= 0 {
                                let transfer = mhyTransfer(received: received, total: item.total, speed: item.speed)
                                await progress(received == 0 ? "等待传输" : "下载中", transfer)
                            } else {
                                await progress("等待下载进度", nil)
                            }
                        }
                    } else {
                        // An absent row is not proof that the package is missing. Avoid
                        // purging another task or re-queuing a still-pending request.
                        guard lastSeen.duration(to: .now) < syncTimeout else {
                            let reason = itemID == nil ? "下载服务未列出 v\(version) 的任务" : "v\(version) 的下载任务已从列表中消失"
                            throw mhyError("\(reason)，无法确认下载状态。请稍后重试。")
                        }
                        await progress("等待任务同步", nil)
                    }
                    try await Task.sleep(for: .seconds(2))
                }
                throw mhyError("下载等待超时，请在启动器中重新检查。")
            } catch where Task.isCancelled {
                // A cancelled URLSession task cannot send the stop request itself. Keep the
                // download slot occupied until this independent, bounded request returns.
                do {
                    try await Task { [itemID] in
                        if let itemID { return try await cancel(itemID) }
                        // Cancellation can race the queue acknowledgement and first list update.
                        for attempt in 0..<5 {
                            if attempt > 0 { try await Task.sleep(for: .milliseconds(300)) }
                            // A terminal row may belong to a previous attempt at this version.
                            // It cannot confirm that the newly submitted job has stopped.
                            if let item = try await lookup(id: nil, timeout: 2), active(item) {
                                return try await cancel(item.id)
                            }
                        }
                        throw CancellationUnconfirmed()
                    }.value
                } catch { throw CancellationUnconfirmed() }
                throw CancellationError()
            }
        }
    }
}
