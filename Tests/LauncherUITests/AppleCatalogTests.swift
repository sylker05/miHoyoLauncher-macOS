import Foundation
import XCTest
import mhyCore
@testable import mhy

// Exercise the Apple catalog prerequisite with synthetic pages, never a service or account.
final class AppleCatalogTests: XCTestCase {
    private let game = mhyGame("示例游戏", 42)

    private func page(_ json: String) throws -> mhyService.CatalogPage {
        try JSONDecoder().decode(mhyService.CatalogPage.self, from: Data(json.utf8))
    }

    func testExactStoreIDDoesNotRequireRefresh() async throws {
        let owned = try page(#"{"total":2,"items":[{"id":"142"},{"id":"42"}]}"#)
        try await mhyDownloads.verifyPurchase(game, read: { owned }, refresh: {
            XCTFail("A matching purchase is already present")
            return false
        })
    }

    func testMissingRecordRefreshesCatalogBeforeVersionLookup() async throws {
        let stale = try page(#"{"total":1,"items":[{"id":"142"}]}"#)
        let current = try page(#"{"total":1,"items":[{"id":"42"}]}"#)
        var refreshed = false
        try await mhyDownloads.verifyPurchase(game, read: { refreshed ? current : stale }, refresh: {
            XCTAssertFalse(refreshed)
            refreshed = true
            return false
        })
        XCTAssertTrue(refreshed)
    }

    func testBusyRefreshWaitsForExistingSyncInsteadOfFailing() async throws {
        let stale = try page(#"{"total":1,"items":[{"id":"142"}]}"#)
        let current = try page(#"{"total":1,"items":[{"id":"42"}]}"#)
        var refreshed = false
        try await mhyDownloads.verifyPurchase(game, read: { refreshed ? current : stale }, refresh: {
            refreshed = true
            throw mhyService.ClientError.server("busy")
        })
        XCTAssertTrue(refreshed)
    }

    func testOnlyAnExplicitlyEmptySyncedCatalogConfirmsNoPurchases() async throws {
        for json in [#"{"total":0,"items":[]}"#, #"{"total":0}"#, #"{"items":[]}"#] {
            let catalog = try page(json)
            var refreshed = false
            do {
                try await mhyDownloads.verifyPurchase(game, read: { catalog }, refresh: {
                    refreshed = true
                    return false
                })
                XCTFail("An empty catalog cannot confirm ownership")
            } catch {
                XCTAssertTrue(refreshed)
                if catalog.total == 0, catalog.items != nil {
                    XCTAssertTrue(error is mhyDownloads.NotPurchased)
                } else {
                    XCTAssertTrue(error is mhyDownloads.IncompleteCatalog)
                }
            }
        }
    }

    func testIncompleteAndUnownedCatalogsGiveDistinctErrors() async throws {
        for (total, message) in [(2, "尚未完整同步"), (1, "当前 Apple 账号暂未购买该游戏")] {
            let catalog = try page(#"{"total":\#(total),"items":[{"id":"142"}]}"#)
            do {
                try await mhyDownloads.verifyPurchase(game, read: { catalog }, refresh: { false })
                XCTFail("A nonmatching listing cannot confirm a purchase")
            } catch {
                XCTAssertTrue(error.localizedDescription.contains(message))
                XCTAssertEqual(error is mhyDownloads.NotPurchased, total == 1)
                XCTAssertEqual(error is mhyDownloads.IncompleteCatalog, total == 2)
            }
        }
    }
}
