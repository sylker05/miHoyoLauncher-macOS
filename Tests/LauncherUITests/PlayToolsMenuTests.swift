import XCTest
import mhyPlayCore
@testable import mhy

final class PlayToolsMenuTests: XCTestCase {
    private func receipt(inode: Int = 1) throws -> mhyInstallation {
        let data = Data(#"{"id":"example.game","version":"1.0","device":1,"inode":\#(inode)}"#.utf8)
        return try JSONDecoder().decode(mhyInstallation.self, from: data)
    }

    private func game(with entry: mhyInstallation) throws -> mhyGameState {
        var game = mhyGameState(game: mhyGame("示例", 1))
        game.installation = entry
        let info = try PropertyListSerialization.data(fromPropertyList: [
            "CFBundleIdentifier": entry.id, "CFBundleShortVersionString": entry.version, "CFBundleExecutable": "Example"
        ], format: .binary, options: 0)
        game.installed = try .init(info: .init(data: info), url: URL(fileURLWithPath: "/Example.app", isDirectory: true))
        return game
    }

    func testSettingsDistinguishManagedExternalAndUnknownTools() throws {
        let entry = try receipt()
        let state = try game(with: entry)
        let cases: [(mhyPlayTools.Status?, String, Bool)] = [
            (.absent, "添加 PlayTools", true), (.managed, "移除 PlayTools", true),
            (.updateAvailable, "更新 PlayTools", true),
            (.external, "游戏自带 PlayTools（不可移除）", false), (nil, "管理 PlayTools…", true)
        ]
        for (status, title, enabled) in cases {
            let item = mhyPlayToolsAction.SettingsAction(entry: entry, status: status)
            XCTAssertEqual(item.title, title)
            XCTAssertEqual(item.isEnabled(for: state, busy: false), enabled, title)
        }
    }

    func testActionCannotTargetABusyOfflineOrReplacedInstallation() throws {
        let entry = try receipt()
        let item = mhyPlayToolsAction.SettingsAction(entry: entry, status: .managed)
        var state = try game(with: entry)
        XCTAssertFalse(item.isEnabled(for: state, busy: true))
        state.task = .init("更新中")
        XCTAssertFalse(item.isEnabled(for: state, busy: false))
        state.task = nil
        state.launching = true
        XCTAssertFalse(item.isEnabled(for: state, busy: false))
        state.launching = false
        state.installation = try receipt(inode: 2)
        XCTAssertFalse(item.isEnabled(for: state, busy: false))
        state.installation = entry
        state.running = true
        XCTAssertFalse(item.isEnabled(for: state, busy: false))
        state = try game(with: entry)
        state.installed = nil
        XCTAssertFalse(item.isEnabled(for: state, busy: false))
    }
}
