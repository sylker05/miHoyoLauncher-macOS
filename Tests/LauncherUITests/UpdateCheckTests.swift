import Combine
import XCTest
@testable import mhy

final class UpdateCheckTests: XCTestCase {
    private var state: mhyGameState {
        var state = mhyGameState(game: mhyGame("示例", 1))
        state.store = .init(id: 1, bundleId: "example.game", version: "1.0")
        return state
    }

    private func installedGame(version: String) throws -> mhyGameState {
        let info = try PropertyListSerialization.data(fromPropertyList: [
            "CFBundleIdentifier": "example.game",
            "CFBundleShortVersionString": version,
            "CFBundleExecutable": "Example"
        ], format: .binary, options: 0)
        var game = state
        game.installed = try .init(info: .init(data: info), url: URL(fileURLWithPath: "/Example.app"))
        return game
    }

    func testAccountVersionReplacesOnlyVersionAndReportsUpdate() throws {
        var game = try installedGame(version: "1.9")
        let result = try mhyUpdateCheck(game, version: " 1.10.0\n")
        XCTAssertEqual(result.store.id, game.game.storeID)
        XCTAssertEqual(result.store.bundleId, "example.game")
        XCTAssertEqual(result.store.version, "1.10.0")
        XCTAssertEqual(result.message(installed: "1.9"), "「示例」有可用更新。\n已安装：v1.9 · 账号可用版本：v1.10.0")
        game.store = result.store
        XCTAssertTrue(game.needsUpdate)
        XCTAssertEqual(game.summary, "已安装 v1.9 · 账号可用版本 v1.10.0")
    }

    func testEquivalentAndNewerLocalVersionsDoNotPromptForUpdate() throws {
        let result = try mhyUpdateCheck(state, version: "2.0.0")
        for installed in ["2", "2.0", "2.0.0", "02.00.0.0", "2.1"] {
            var game = try installedGame(version: installed)
            game.store = result.store
            XCTAssertFalse(game.needsUpdate)
            XCTAssertEqual(result.message(installed: installed), "「示例」暂无可用更新。\n已安装：v\(installed) · 账号可用版本：v2.0.0")
            if installed != "2.1" { XCTAssertEqual(game.summary, "已安装 v\(installed)") }
        }
    }

    func testGetGameBadgeWhenAccountVersionIsMissing() throws {
        var game = mhyGameState(game: mhyGame("示例", 1))
        XCTAssertEqual(game.button, "获取游戏")
        XCTAssertEqual(game.actionSummary, "未安装 · 暂未获取")
        XCTAssertNil(game.versionRecord)
        game.checking = true
        XCTAssertEqual(game.actionSummary, "未安装 · 正在检查账号版本")
        game.checking = false
        game.versionIssue = .notPurchased
        XCTAssertEqual(game.actionSummary, "未安装·账号未购买该游戏")
        game.versionIssue = nil
        game.pendingIPA = URL(fileURLWithPath: "/example.ipa")
        XCTAssertEqual(game.actionSummary, "未安装 · 暂未获取")
        game.pendingIPA = nil
        game.store = try mhyUpdateCheck(game, version: "2.0").store
        XCTAssertEqual(game.actionSummary, "未安装 · 账号可用版本 v2.0")
    }

    func testUninstalledGameWithoutPublicMetadataStillReportsAvailableVersion() throws {
        var game = state
        game.store = nil
        let result = try mhyUpdateCheck(game, version: "2.0")
        XCTAssertNil(result.store.bundleId)
        XCTAssertEqual(result.message(installed: nil), "「示例」尚未安装。\n账号可用版本：v2.0")
        game.store = result.store
        XCTAssertEqual(game.summary, "未安装 · 账号可用版本 v2.0")
    }

    func testUnusableAccountVersionDoesNotFallBackToStoreVersion() {
        for version in ["", " \n", "未知", ".1", "1.", "1..2", "-1", "-0", "+1", "1.+2", "1.-0", "1. 2", "１.２", String(repeating: "9", count: 64)] {
            XCTAssertThrowsError(try mhyUpdateCheck(state, version: version), version)
            XCTAssertFalse(mhyGameState.isNewer(version, than: "0"), version)
        }
    }

    func testMalformedInstalledVersionDoesNotClaimAnUpdateOrCurrentVersion() throws {
        let result = try mhyUpdateCheck(state, version: "2.0")
        for installed in ["未知", "-1", "1.+0", "1.-0", "1..2", "1.2beta"] {
            var game = try installedGame(version: installed)
            game.store = result.store
            XCTAssertFalse(game.needsUpdate)
            XCTAssertEqual(game.summary, "已安装（版本未知） · 账号可用版本 v2.0")
            XCTAssertEqual(result.message(installed: installed), "「示例」无法判断是否有更新。\n已安装：版本未知 · 账号可用版本：v2.0")
        }
    }

    func testInvalidCachedVersionIsNotPresentedAsAvailable() throws {
        var game = try installedGame(version: "1.0")
        game.store = .init(id: 1, bundleId: "example.game", version: "+2.0")
        XCTAssertFalse(game.needsUpdate)
        XCTAssertEqual(game.summary, "已安装 v1.0 · 账号版本无效")
    }
}

// Reuse the isolated-home guard before creating an account or touching the cache.
extension LocalRenderTests {
    @MainActor
    func testVersionMarkersSurviveLegacyCacheAndEquivalentRefreshes() async throws {
        enum LegacyRecord: Codable { case available(String), notPurchased }
        let account = mhyAccount()
        let profile = mhyProfile(id: UUID(), email: "")
        account.preferences = mhyPreferences(accounts: [profile], selected: profile.id, game: 4)
        let file = mhyVersionCache(accountID: profile.id).file
        defer { try? FileManager.default.removeItem(at: file) }
        let selected = mhyGame.all[4]
        let other = mhyGame.all[1]
        let legacy: [String: LegacyRecord] = ["cn.\(selected.storeID)": .notPurchased,
                                              "cn.\(other.storeID)": .available("2.0")]
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListEncoder().encode(legacy).write(to: file)
        let library = mhyLibrary(account: account)
        XCTAssertEqual(library.games[4].versionIssue, .notPurchased)
        XCTAssertEqual(library.games[1].latest, "2.0")
        XCTAssertEqual(library.games.map { $0.game.storeID }, mhyGame.all.map(\.storeID))

        var publications = 0
        let observation = library.$games.dropFirst().sink { _ in publications += 1 }
        defer { observation.cancel() }
        let stamp = Date(timeIntervalSince1970: 1_600_000_000)
        try FileManager.default.setAttributes([.modificationDate: stamp], ofItemAtPath: file.path)
        var order: [Int64] = []
        await library.refresh { game, _ in
            order.append(game.storeID)
            if game.storeID == selected.storeID { throw mhyDownloads.NotPurchased(name: game.name) }
            if game.storeID == other.storeID { return "02.00.0" }
            throw mhyDownloads.IncompleteCatalog()
        }
        XCTAssertEqual(order, [selected.storeID])
        account.preferences.game = 1
        await library.refresh { game, _ in
            XCTAssertEqual(game.storeID, other.storeID)
            return "02.00.0"
        }
        XCTAssertEqual(publications, 0)
        XCTAssertEqual(library.games[1].latest, "2.0")
        try mhyVersionCache.save(.available("2"), for: other, accountID: profile.id)
        XCTAssertEqual(try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, stamp)

        // A real change migrates the entire old snapshot, including untouched non-purchases.
        await library.checkUpdate(1, automatic: true) { _, _ in "2.1" }
        XCTAssertEqual(publications, 1)
        let saved = try PropertyListDecoder().decode([String: String].self, from: Data(contentsOf: file))
        XCTAssertEqual(saved["cn.\(selected.storeID)"], "-1")
        XCTAssertEqual(saved["cn.\(other.storeID)"], "2.1")
        let reopened = mhyLibrary(account: account)
        XCTAssertEqual(reopened.games[4].versionIssue, .notPurchased)
        XCTAssertNil(reopened.games[4].latest)
        XCTAssertFalse(reopened.games[4].needsUpdate)
        XCTAssertFalse(reopened.games[4].summary.contains("-1"))
        XCTAssertEqual(reopened.games[1].latest, "2.1")
        XCTAssertNil(library.message)
    }

    @MainActor
    func testAutomaticFailuresPreserveConfirmedAndUnknownPurchaseStates() async throws {
        let account = mhyAccount()
        let profile = mhyProfile(id: UUID(), email: "")
        account.preferences = mhyPreferences(accounts: [profile], selected: profile.id)
        let known = mhyGame.all[0]
        try mhyVersionCache.save(.notPurchased, for: known, accountID: profile.id)
        let file = mhyVersionCache(accountID: profile.id).file
        defer { try? FileManager.default.removeItem(at: file) }
        let stamp = Date(timeIntervalSince1970: 1_600_000_000)
        try FileManager.default.setAttributes([.modificationDate: stamp], ofItemAtPath: file.path)

        let library = mhyLibrary(account: account)
        XCTAssertEqual(library.games[0].versionIssue, .notPurchased)
        var checked: [Int64] = []
        let observation = library.$games.dropFirst().sink { _ in XCTFail("A failed lookup must not publish a game change") }
        for index in 0...2 {
            account.preferences.game = index
            await library.refresh { game, _ in
                checked.append(game.storeID)
                if game.storeID == mhyGame.all[1].storeID { throw mhyDownloads.IncompleteCatalog() }
                if game.storeID == mhyGame.all[2].storeID { return "-1" }
                throw URLError(.timedOut)
            }
        }
        observation.cancel()

        XCTAssertEqual(checked, mhyGame.all.prefix(3).map(\.storeID))
        XCTAssertNil(library.message)
        XCTAssertEqual(library.games[0].versionIssue, .notPurchased)
        XCTAssertTrue(library.games.dropFirst().allSatisfy { $0.latest == nil && $0.versionIssue == nil })
        let cache = mhyVersionCache(accountID: profile.id)
        XCTAssertEqual(cache[known], .notPurchased)
        XCTAssertTrue(mhyGame.all.dropFirst().allSatisfy { cache[$0] == nil })
        XCTAssertEqual(try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, stamp)
    }
}
