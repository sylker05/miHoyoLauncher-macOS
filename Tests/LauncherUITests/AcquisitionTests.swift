import Foundation
import XCTest
import mhyCore
@testable import mhy

final class AcquisitionTests: XCTestCase {
    func testDefaultsUseKnownChinaIDsWithoutNetwork() async throws {
        XCTAssertEqual(mhyGame.all.compactMap(\.knownBundleID), ["com.miHoYo.Planet", "com.miHoYo.abc", "com.miHoYo.Nap", "com.miHoYo.hkrpg", "com.miHoYo.Yuanshen", "com.miHoYo.bh3"])
        for game in mhyGame.all {
            let options = mhyAcquisition(game: game)
            XCTAssertEqual(options.region, "cn")
            XCTAssertNil(options.requestedVersion)
            let resolved = try await options.resolve(game) { _, _ in XCTFail("Unexpected lookup"); return [] }
            XCTAssertEqual(game.storeID, resolved.storeID)
            XCTAssertEqual(resolved.knownBundleID, options.bundleID)
        }
    }

    func testCustomBundleMustMatchExactlyInRequestedRegion() async throws {
        let game = mhyGame.all[4]
        var options = mhyAcquisition(game: game)
        options.bundleID = "  org.example.Game "
        options.region = "jp"
        let results = try mhyStoreClient.parse(Data(#"{"results":[{"trackId":5,"bundleId":"org.example.Game2"},{"trackId":6,"bundleId":"org.example.Game"}]}"#.utf8))
        let resolved = try await options.resolve(game) { bundle, region in
            XCTAssertEqual(bundle, "org.example.Game")
            XCTAssertEqual(region, "jp")
            return results
        }
        XCTAssertEqual(resolved.storeID, 6)
        XCTAssertEqual(resolved.knownBundleID, "org.example.Game")
        do {
            _ = try await options.resolve(game) { _, _ in [results[0]] }
            XCTFail("Do not silently use a similar app or the original store ID")
        } catch { XCTAssertTrue(error.localizedDescription.contains("日本")) }
        for id in ["", "a..b", "a/b", "a. b", "a.b&country=us"] {
            options.bundleID = id
            XCTAssertNotNil(options.validationError)
        }
    }

    func testRequestedVersionUsesItsOwnStoreVersionID() throws {
        var options = mhyAcquisition(game: mhyGame.all[4])
        let data = Data(#"{"items":[{"id":"1","version":"1.0"},{"id":"2","version":"2.0","latest":true}]}"#.utf8)
        let versions = try JSONDecoder().decode(mhyService.VersionPage.self, from: data)
        XCTAssertEqual(try mhyDownloads.selectVersion(nil, from: versions).id, "2")
        options.version = " 1.0 "
        XCTAssertEqual(try mhyDownloads.selectVersion(options.requestedVersion, from: versions).id, "1")
        XCTAssertThrowsError(try mhyDownloads.selectVersion("3.0", from: versions))
        options.version = "1..0"
        XCTAssertNotNil(options.validationError)
    }

    func testSearchUsesCurrentStorefrontAndOnlyOffersSelectableResults() async throws {
        let apps = try mhyStoreClient.parse(Data(#"""
        {"results":[
            {"trackId":12,"trackName":"游戏甲","bundleId":"org.example.First","version":"9.9"},
            {"trackId":12,"bundleId":"org.example.Duplicate"},
            {"trackId":13,"bundleId":"bad..id"}, {"trackId":14}, {"trackId":0,"bundleId":"org.example.Invalid"},
            {"trackId":15,"bundleId":"org.example.Second"}
        ]}
        """#.utf8))
        let unexpected: mhyStoreSearch.Query = { _, _ in XCTFail("Unexpected request"); return [] }
        let results = try await mhyStoreSearch("  游戏甲 \n", region: "jp").results(search: { term, region in
            XCTAssertEqual(term, "游戏甲")
            XCTAssertEqual(region, "jp")
            return apps
        }, lookup: unexpected)
        XCTAssertEqual(results.map(\.trackId), [12, 15])
        let exact = try await mhyStoreSearch("org.example.Second", region: "hk").results(search: unexpected) { bundle, region in
            XCTAssertEqual(bundle, "org.example.Second")
            XCTAssertEqual(region, "hk")
            return apps
        }
        XCTAssertEqual(exact.map(\.trackId), [15])
        let empty = try await mhyStoreSearch(" \n", region: "us").results(search: unexpected, lookup: unexpected)
        XCTAssertTrue(empty.isEmpty)
        do {
            _ = try await mhyStoreSearch("游戏甲", region: "zz").results(search: unexpected, lookup: unexpected)
            XCTFail("Unsupported regions must not fall back to a different store")
        } catch { XCTAssertTrue(error.localizedDescription.contains("商店区域")) }
    }

    func testDottedGameTitleStillSearchesSelectedStoreWhenNoBundleMatches() async throws {
        let apps = try mhyStoreClient.parse(Data(#"{"results":[{"trackId":8,"trackName":"Example.io","bundleId":"org.example.Game"}]}"#.utf8))
        let results = try await mhyStoreSearch("Example.io", region: "hk").results(search: { term, region in
            XCTAssertEqual(term, "Example.io")
            XCTAssertEqual(region, "hk")
            return apps
        }, lookup: { _, region in
            XCTAssertEqual(region, "hk")
            return []
        })
        XCTAssertEqual(results, apps)
    }

    func testSelectionRejectsStaleSearchAndVersionChoices() throws {
        let apps = try mhyStoreClient.parse(Data(#"""
        {"results":[{"trackId":1,"bundleId":"org.example.First","version":"9.9"},
                    {"trackId":2,"bundleId":"org.example.Second"}]}
        """#.utf8))
        let game = mhyGame.all[4]
        let account = UUID(), other = UUID()
        var selection = mhyAcquisitionSelection(game: game)
        let original = selection.versionContext(accountID: account)
        XCTAssertTrue(selection.options.usesDefaultListing(game))
        XCTAssertFalse(selection.bundleFieldValue.contains(selection.options.identifier))
        XCTAssertEqual(original.appID, game.storeID)
        selection.setVersion("3.0", from: original, accountID: account)
        XCTAssertEqual(selection.options.requestedVersion, "3.0")
        selection.changeRegion("jp")
        selection.select(apps[1], in: "cn")
        XCTAssertTrue(selection.options.identifier.isEmpty)
        XCTAssertNil(selection.options.requestedVersion)
        XCTAssertNil(selection.versionContext(accountID: account).appID)

        selection.select(apps[0], in: "jp")
        let first = selection.versionContext(accountID: account)
        XCTAssertEqual(first.appID, 1)
        XCTAssertEqual(first.region, "jp")
        XCTAssertEqual(selection.options.identifier, "org.example.First")
        XCTAssertEqual(selection.bundleFieldValue, "org.example.First")
        XCTAssertNil(selection.options.requestedVersion, "Public search metadata is not an account version")
        selection.setVersion("2.0", from: first, accountID: account)
        selection.select(apps[1], in: "jp")
        let second = selection.versionContext(accountID: account)
        XCTAssertNil(selection.options.requestedVersion)
        selection.setVersion("2.0", from: first, accountID: account)
        selection.setVersion("1.0", from: second, accountID: other)
        XCTAssertNil(selection.options.requestedVersion)
        selection.setVersion("1.0", from: second, accountID: account)
        XCTAssertEqual(selection.options.requestedVersion, "1.0")
        selection.clearVersion()
        XCTAssertNil(selection.options.requestedVersion)
        selection.changeRegion("us")
        selection.select(apps[1], in: "us")
        selection.setVersion("1.0", from: second, accountID: account)
        XCTAssertNil(selection.options.requestedVersion, "Even the same product cannot reuse a different store's list")
        selection.reset(for: game)
        XCTAssertEqual(selection.versionContext(accountID: account), original)
        XCTAssertTrue(selection.options.usesDefaultListing(game))
        XCTAssertNil(selection.selectedApp)
    }

    func testRefreshedVersionsOnlyClearRemovedChoicesForTheCurrentContext() throws {
        let app = try XCTUnwrap(mhyStoreClient.parse(Data(#"{"results":[{"trackId":8,"bundleId":"org.example.Game"}]}"#.utf8)).first)
        let account = UUID()
        var selection = mhyAcquisitionSelection(game: mhyGame.all[0])
        let original = selection.versionContext(accountID: account)
        selection.select(app, in: "cn")
        let current = selection.versionContext(accountID: account)
        selection.setVersion("2.0", from: current, accountID: account)
        selection.reconcileVersion(with: [], from: original, accountID: account)
        selection.reconcileVersion(with: [], from: current, accountID: UUID())
        selection.reconcileVersion(with: ["3.0", "2.0"], from: current, accountID: account)
        XCTAssertEqual(selection.options.requestedVersion, "2.0")
        selection.reconcileVersion(with: ["3.0"], from: current, accountID: account)
        XCTAssertNil(selection.options.requestedVersion)
        selection.setVersion("3.0", from: current, accountID: account)
        selection.reconcileVersion(with: [], from: current, accountID: account)
        XCTAssertNil(selection.options.requestedVersion)
    }

    func testSelectedProductMustStillMatchLookup() async throws {
        let apps = try mhyStoreClient.parse(Data(#"""
        {"results":[{"trackId":1,"bundleId":"org.example.Game"},{"trackId":2,"bundleId":"org.example.Game"}]}
        """#.utf8))
        let game = mhyGame.all[0]
        var selection = mhyAcquisitionSelection(game: game)
        selection.select(apps[0], in: "cn")
        do {
            _ = try await selection.options.resolve(game) { _, _ in [apps[1]] }
            XCTFail("A different product must not inherit the selected version")
        } catch { XCTAssertTrue(error.localizedDescription.contains("商品编号")) }
    }

    func testVersionChoicesIncludeSelectableLaterPagesWithoutDuplicates() async throws {
        let first = try JSONDecoder().decode(mhyService.VersionPage.self, from: Data(#"""
        {"revision":"r1","next":true,"total":5,"items":[
            {"id":"3","version":"3.0","latest":true}, {"id":"2","version":"2.0","cursor":"row2"}]}
        """#.utf8))
        let all = try await mhyService.collectVersions(first) { revision, cursor in
            XCTAssertEqual(revision, "r1")
            XCTAssertEqual(cursor, "row2")
            return try JSONDecoder().decode(mhyService.VersionPage.self, from: Data(#"""
            {"revision":"r1","next":false,"items":[
                {"id":"2b","version":"2.0"}, {"id":"","version":"1.5"}, {"id":"1","version":"1.0"}]}
            """#.utf8))
        }
        let choices = mhyAccount.versionChoices(from: all)
        XCTAssertEqual(choices, ["3.0", "2.0", "1.0"])
        XCTAssertEqual(try mhyDownloads.selectVersion(choices.last, from: all).id, "1")
    }

    func testRegionMustAgreeWithActualStorefront() throws {
        func region(_ country: String, _ store: String) throws -> String? {
            let data = try JSONSerialization.data(withJSONObject: ["id": "example", "email": "", "country": country, "storefront": store])
            return try JSONDecoder().decode(mhyService.mhyAccountInfo.self, from: data).storeRegion
        }
        XCTAssertEqual(try region("CHN", "143465-1"), "cn")
        XCTAssertEqual(try region("US", "143441"), "us")
        XCTAssertEqual(try region("", "143462"), "jp")
        XCTAssertNil(try region("cn", "143441"))
        XCTAssertNil(try region("", ""))
        XCTAssertNil(try region("zz", ""))
    }
}
