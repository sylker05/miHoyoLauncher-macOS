import Foundation
import XCTest
@testable import mhyPlayCore
import mhyStorage
@testable import mhy

#if arch(arm64)
extension LocalRenderTests {
    @MainActor
    func testControllerSettingsDistinguishIdleWaitingAndLiveCounts() throws {
        var game = mhyGameState(game: mhyGame("示例", 1))
        XCTAssertEqual(mhyControllerStatus.unavailable(for: game), "请先开始游戏才能查看手柄状态")
        game.launching = true
        XCTAssertTrue(mhyControllerStatus.unavailable(for: game).contains("正在启动"))
        game.launching = false
        game.running = true
        XCTAssertTrue(mhyControllerStatus.unavailable(for: game).contains("PlayTools"))
        XCTAssertTrue(mhyControllerStatus.details(nil).contains("等待"))
        let empty = try XCTUnwrap(mhyControllerSession.Snapshot(0x01_00_00_00_00_00_01))
        XCTAssertTrue(mhyControllerStatus.details(empty).contains("未检测到手柄"))
        let connected = try XCTUnwrap(mhyControllerSession.Snapshot(0x01_00_02_01_03_01_04))
        let details = mhyControllerStatus.details(connected)
        for label in ["当前连接：2 个手柄", "支持扩展按键和摇杆：1 个", "首次检测：0 个", "游戏激活：4 次", "本次连接：3 次", "断开：1 次"] {
            XCTAssertTrue(details.contains(label), label)
        }
    }

    @MainActor
    func testNativeControllerOnConvertedIOSLaunchAndHotPlug() async throws {
        try mhyPaths.prepare()
        let fm = FileManager.default
        let root = mhyPaths.root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let app = root.appendingPathComponent("Payload/Pad.app", isDirectory: true)
        let package = mhyPaths.dump.appendingPathComponent(UUID().uuidString + ".ipa")
        let id = "org.example.pad-" + UUID().uuidString
        try mhyPaths.create(app)
        defer {
            try? fm.removeItem(at: root)
            try? fm.removeItem(at: package)
        }
        // LSUIElement hosts don't exercise foreground GameController delivery.
        try PropertyListSerialization.data(fromPropertyList: [
            "CFBundleIdentifier": id, "CFBundleName": "Pad", "CFBundleExecutable": "Pad",
            "CFBundlePackageType": "APPL", "CFBundleVersion": "1", "CFBundleShortVersionString": "1.0",
            "GCSupportsGameMode": true, "UIDeviceFamily": [1, 2], "UIRequiresFullScreen": true,
            "UIApplicationSceneManifest": ["UISceneConfigurations": ["UIWindowSceneSessionRoleApplication": [
                ["UISceneConfigurationName": "Default", "UISceneDelegateClassName": "SceneDelegate"]
            ]]]
        ] as [String: Any], format: .binary, options: 0).write(to: app.appendingPathComponent("Info.plist"))
        let host = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/NativeController.m")
        try tool("xcrun", ["--sdk", "iphoneos", "clang", "-target", "arm64-apple-ios17.0", "-fobjc-arc", host.path,
                           "-framework", "UIKit", "-framework", "Foundation", "-framework", "GameController",
                           "-Wl,-headerpad,0x1000", "-o", app.appendingPathComponent("Pad").path], in: root)
        try tool("zip", ["-qr", package.path, "Payload"], in: root)
        try await mhyRuntime.install(package, expected: mhyRuntime.inspect(package), prepareLocalIOS: true)
        let entry = try XCTUnwrap(mhyInstallation.load(id))
        let game = try XCTUnwrap(entry.readyGame)
        let output = entry.folders.directory.appendingPathComponent("Data/controllers.plist")
        let plugin = mhyDesktopPlugin(bundleID: id)
        let name = "libUnityDesktopModeSkeleton.dylib"
        try Data("int fixture(void) { return 1; }".utf8).write(to: root.appendingPathComponent("fixture.c"))
        try tool("xcrun", ["--sdk", "macosx", "clang", "-target", "arm64-apple-ios15.0-macabi",
                           "-dynamiclib", "fixture.c", "-o", name], in: root)
        try plugin.importPlugin(from: root.appendingPathComponent(name))
        let unused = try XCTUnwrap(mhyControllerSession(game))
        for desktop in [true, false] {
            try plugin.setEnabled(desktop, named: name)
            let session = try XCTUnwrap(mhyControllerSession(game))
            XCTAssertNil(session.snapshot)
            let process = try await mhyRuntime.launch(game, controllers: session)
            let deadline = ContinuousClock.now + .seconds(8)
            while !process.isTerminated && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(80)) }
            XCTAssertTrue(process.isTerminated)
            XCTAssertEqual(mhyGameOptions.pluginReport(id: id)[name], desktop ? "loaded" : nil)
            let data = try Data(contentsOf: output)
            try fm.removeItem(at: output)
            let info = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
            let cold = try XCTUnwrap(info["cold"] as? [String: Int])
            let hot = try XCTUnwrap(info["hot"] as? [String: Int])
            let end = try XCTUnwrap(info["end"] as? [String: Int])
            XCTAssertEqual(info["foreground"] as? Bool, true)
            XCTAssertEqual(info["monitoring"] as? Bool, true)
            XCTAssertEqual(info["input"] as? Bool, true, "Virtual input must reach the game's own handler")
            XCTAssertGreaterThan(try XCTUnwrap(hot["extended"]), try XCTUnwrap(cold["extended"]))
            XCTAssertGreaterThan(try XCTUnwrap(hot["connections"]), try XCTUnwrap(cold["connections"]))
            XCTAssertGreaterThan(try XCTUnwrap(end["disconnections"]), try XCTUnwrap(hot["disconnections"]))
            let report = try XCTUnwrap(session.snapshot)
            XCTAssertEqual(report.connected, end["devices"])
            XCTAssertEqual(report.extended, end["extended"])
            XCTAssertEqual(report.connections, end["connections"])
            XCTAssertEqual(report.disconnections, end["disconnections"])
            XCTAssertGreaterThan(report.activations, 0)
            XCTAssertNil(unused.snapshot, "Reports are private to this launch, not shared by bundle ID")
            print("Native pad: desktop=\(desktop), cold=\(cold["devices"] ?? -1), Xbox=\(cold["xbox"] ?? -1), hot=\(hot["extended"] ?? -1), end=\(report.extended)")
        }
        try mhyCatalyst.verifySignature(game.url)
    }
}
#endif
