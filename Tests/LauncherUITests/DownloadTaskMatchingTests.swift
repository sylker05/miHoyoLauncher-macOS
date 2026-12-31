import Foundation
import XCTest
import mhyCore
@testable import mhy

final class DownloadTaskMatchingTests: XCTestCase {
    private func item(_ json: String) throws -> mhyService.LibraryItem {
        try JSONDecoder().decode(mhyService.LibraryItem.self, from: Data(json.utf8))
    }

    func testActiveTransferWithoutVersionMatchesByStoreID() throws {
        let active = try item(#"{"id":"job-1","appId":"1143402987","name":"崩坏3","version":"","status":"downloading"}"#)
        XCTAssertTrue(mhyDownloads.ServiceDownload.matches(
            active, appID: "1143402987", version: "9.2.0", bundleID: "com.miHoYo.bh3"))
    }

    func testReadyRowStillRequiresRequestedVersion() throws {
        let other = try item(#"{"id":"pkg-1","appId":"1143402987","version":"8.0.0","status":"done"}"#)
        XCTAssertFalse(mhyDownloads.ServiceDownload.matches(
            other, appID: "1143402987", version: "9.2.0", bundleID: "com.miHoYo.bh3"))
        let same = try item(#"{"id":"pkg-2","appId":"1143402987","version":"9.2.0","status":"done"}"#)
        XCTAssertTrue(mhyDownloads.ServiceDownload.matches(
            same, appID: "1143402987", version: "9.2.0", bundleID: "com.miHoYo.bh3"))
    }

    func testDifferentAppOrBundleNeverMatches() throws {
        let otherApp = try item(#"{"id":"job-2","appId":"1523037824","version":"","status":"downloading"}"#)
        XCTAssertFalse(mhyDownloads.ServiceDownload.matches(
            otherApp, appID: "1143402987", version: "9.2.0", bundleID: "com.miHoYo.bh3"))
        let otherBundle = try item(#"{"id":"job-3","appId":"","version":"","status":"downloading","bundle":"com.example.other"}"#)
        XCTAssertFalse(mhyDownloads.ServiceDownload.matches(
            otherBundle, appID: "1143402987", version: "9.2.0", bundleID: "com.miHoYo.bh3"))
    }
}
