import Foundation
import XCTest
import mhyCore
@testable import mhy

final class AccountPackageCleanupTests: XCTestCase {
    private func items(_ json: String) throws -> [mhyService.LibraryItem] {
        try JSONDecoder().decode([mhyService.LibraryItem].self, from: Data(json.utf8))
    }

    func testOnlyTheVerifiedBundleAndVersionAreSelected() throws {
        let library = try items("""
        [{"id":"genshin-730","appId":"1467190251","version":"7.3.0","bundle":"com.miHoYo.Yuanshen","status":"done"},
         {"id":"genshin-740","appId":"1467190251","version":"7.4.0","bundle":"com.miHoYo.Yuanshen","status":"done"},
         {"id":"starrail-730","appId":"1523037824","version":"7.3.0","bundle":"com.miHoYo.hkrpg","status":"done"},
         {"id":"failed-same","appId":"1467190251","version":"7.3.0","bundle":"com.miHoYo.Yuanshen","status":"failed"},
         {"id":"other-bundle","appId":"1467190251","version":"7.3.0","bundle":"org.example.Other","status":"done"}]
        """)
        XCTAssertEqual(mhyDownloads.libraryIDs(for: "com.miHoYo.Yuanshen", version: "7.3.0",
                                              storeID: 1467190251, in: library),
                       ["genshin-730", "failed-same"])
        XCTAssertTrue(mhyDownloads.libraryIDs(for: "com.miHoYo.Yuanshen", version: "9.9.9",
                                              storeID: 1467190251, in: library).isEmpty)
    }

    func testMissingBundleFallsBackToStoreIdentifier() throws {
        let library = try items("""
        [{"id":"legacy","appId":"1467190251","version":"7.3.0"},
         {"id":"other-store","appId":"1523037824","version":"7.3.0"}]
        """)
        XCTAssertEqual(mhyDownloads.libraryIDs(for: "com.miHoYo.Yuanshen", version: "7.3.0",
                                              storeID: 1467190251, in: library), ["legacy"])
        XCTAssertEqual(mhyDownloads.libraryIDs(for: "com.miHoYo.Yuanshen", version: "7.3.0",
                                              storeID: 1523037824, in: library), ["other-store"])
    }
}
