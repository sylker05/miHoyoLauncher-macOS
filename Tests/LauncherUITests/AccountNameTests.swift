import Foundation
import XCTest
@testable import mhy

final class AccountNameTests: XCTestCase {
    func testDisplayNamePrefersAppleNicknameAndFallsBackToLogin() {
        let named = mhyProfile(id: UUID(), email: "player@example.com", name: "Player One")
        XCTAssertEqual(named.displayName, "Player One")

        let legacy = mhyProfile(id: UUID(), email: "player@example.com")
        XCTAssertEqual(legacy.displayName, "player@example.com")

        let blank = mhyProfile(id: UUID(), email: "player@example.com", name: "  ")
        XCTAssertEqual(blank.displayName, "player@example.com")

        let padded = mhyProfile(id: UUID(), email: "player@example.com", name: "  Name  ")
        XCTAssertEqual(padded.displayName, "Name")
    }

    func testPreferencesDecodeWithoutNicknameAndKeepItAfterSaving() throws {
        let legacy = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
        <key>accounts</key><array><dict>
        <key>id</key><string>11111111-1111-1111-1111-111111111111</string>
        <key>email</key><string>player@example.com</string>
        </dict></array>
        <key>selected</key><string>11111111-1111-1111-1111-111111111111</string>
        <key>game</key><integer>0</integer><key>interval</key><real>5</real><key>expanded</key><false/>
        <key>backgrounds</key><dict/>
        </dict></plist>
        """
        var decoded = try PropertyListDecoder().decode(mhyPreferences.self, from: Data(legacy.utf8))
        XCTAssertEqual(decoded.accounts.count, 1)
        XCTAssertNil(decoded.accounts[0].name)
        XCTAssertEqual(decoded.accounts[0].displayName, "player@example.com")

        decoded.accounts[0].name = "Player One"
        let saved = try PropertyListEncoder().encode(decoded)
        let reloaded = try PropertyListDecoder().decode(mhyPreferences.self, from: saved)
        XCTAssertEqual(reloaded.accounts[0].name, "Player One")
        XCTAssertEqual(reloaded.accounts[0].displayName, "Player One")
    }
}
