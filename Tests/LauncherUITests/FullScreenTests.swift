import Foundation
import XCTest
import mhyStorage
@testable import mhyPlayCore
@testable import mhy

extension LocalRenderTests {
    @MainActor
    func testFullScreen_isPerGameAndNeverEditsInfoPlist() throws {
        try mhyPaths.prepare()
        let fm = FileManager.default
        for format in [PropertyListSerialization.PropertyListFormat.xml, .binary] {
            let id = "org.example.fullscreen-" + UUID().uuidString
            var folders = mhyGameFolders(id: id)
            folders.applications = mhyPaths.root.appendingPathComponent("Relocated-" + id, isDirectory: true)
            let receipt = mhyInstallation.receiptURL(id)
            let preferences = mhyRuntime.settingsURL(id)
            defer {
                for path in [folders.applications, folders.directory, receipt, preferences] { try? fm.removeItem(at: path) }
            }
            try mhyPaths.create(folders.bundle)
            try mhyPaths.create(folders.directory)
            let main = folders.bundle.appendingPathComponent("Fixture")
            try Data("fixture".utf8).write(to: main)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: main.path)
            let plist = folders.bundle.appendingPathComponent("Info.plist")
            let initial: [String: Any] = ["CFBundleIdentifier": id, "CFBundleShortVersionString": "1.0",
                                          "CFBundleExecutable": "Fixture", "UIRequiresFullScreen": true,
                                          "UILaunchToFullScreenByDefaultOnMac": true]
            let original = try PropertyListSerialization.data(fromPropertyList: initial, format: format, options: 0)
            try original.write(to: plist)
            let entry = try mhyInstallation.record(folders, version: "1.0")
            try entry.save()
            let before = try Data(contentsOf: receipt)
            let inode = try fm.attributesOfItem(atPath: plist.path)[.systemFileNumber] as? NSNumber
            XCTAssertFalse(try mhyGameOptions(entry).supportsWindowMode)
            var settings = mhyPlaySettings(url: preferences, bundleID: id)
            try settings.load()
            XCTAssertFalse(settings.launchNativeFullScreen, "The app's native full-screen keys are not launcher preferences")
            for value in [true, false] {
                settings.launchNativeFullScreen = value
                try settings.save(for: entry)
                try settings.load()
                XCTAssertEqual(settings.launchNativeFullScreen, value)
                XCTAssertEqual(try Data(contentsOf: plist), original)
                XCTAssertEqual(try fm.attributesOfItem(atPath: plist.path)[.systemFileNumber] as? NSNumber, inode)
                XCTAssertEqual(try Data(contentsOf: receipt), before)
                XCTAssertFalse(settings.canRestoreFullScreen(for: entry.readyGame))
            }
            let moved = folders.bundle.appendingPathComponent("Original.plist")
            try fm.moveItem(at: plist, to: moved)
            try fm.createSymbolicLink(at: plist, withDestinationURL: moved)
            settings.launchNativeFullScreen = true
            XCTAssertThrowsError(try settings.save(for: entry))
        }
    }

    func testFullScreen_ignoresRetiredWindowPreferences() throws {
        try mhyPaths.prepare()
        let id = "org.example.legacy-" + UUID().uuidString
        let file = mhyRuntime.settingsURL(id)
        defer { try? FileManager.default.removeItem(at: file) }
        var settings = mhyPlaySettings(url: file, bundleID: id)
        settings.metalHUD = true
        settings["launchFullScreen", false] = true
        settings["launchMaximized", false] = true
        try settings.save()
        try settings.load()
        XCTAssertEqual(settings.windowMode, .normal)
        settings["launchWindowMode", "normal"] = "maximized"
        try settings.save()
        try settings.load()
        XCTAssertEqual(settings.windowMode, .normal)
        XCTAssertFalse(settings.hasChanges)
        for value in [true, false] {
            settings.launchNativeFullScreen = value
            try settings.save()
            try settings.load()
            XCTAssertEqual(settings.launchNativeFullScreen, value)
            XCTAssertTrue(settings.metalHUD)
        }
    }
}
