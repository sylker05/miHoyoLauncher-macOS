import Darwin
import Foundation
import MachO
import SwiftUI
import XCTest
import mhyStorage
@testable import mhyPlayCore
@testable import mhy

// LocalRenderTests requires a fresh, isolated launcher-ui.* home before running.
extension LocalRenderTests {
    func testDevicePickerStoresIDsAndPreservesExistingKeyboardSetting() throws {
        let tablets = mhyDeviceModel.tablets
        let phones = mhyDeviceModel.phones
        XCTAssertEqual(tablets.map(\.id), ["iPad6,7", "iPad8,6", "iPad13,8", "iPad14,5", "iPad16,6"])
        XCTAssertEqual(phones.map(\.id), ["iPhone14,3", "iPhone15,3", "iPhone16,2", "iPhone17,2"])
        let devices = tablets + phones
        XCTAssertEqual(devices.map { $0.title.components(separatedBy: " · ").dropFirst().joined(separator: "/") },
                       ["A9X/4 GB", "A12X/4 GB", "M1/8 GB", "M2/8 GB", "M4/8 GB",
                        "A15/6 GB", "A16/6 GB", "A17 Pro/8 GB", "A18 Pro/8 GB"])
        let id = "org.example.settings-" + UUID().uuidString
        let file = mhyRuntime.settingsURL(id)
        var settings = mhyPlaySettings(url: file, bundleID: id)
        XCTAssertEqual(settings.deviceModel, "iPad16,6", "The launcher defaults to M4, unlike PlayCover's M1")
        settings["keymapping", true] = false
        try settings.save()
        defer { try? FileManager.default.removeItem(at: file) }
        for device in devices {
            settings.deviceModel = device.id
            try settings.save()
            settings = mhyPlaySettings(url: file, bundleID: id)
            try settings.load()
            XCTAssertEqual(settings["iosDeviceModel", ""], device.id)
            XCTAssertEqual(settings.launchDeviceModel, device.id)
            XCTAssertFalse(settings["keymapping", true])
        }
    }

    private func writeGameFixture(_ folders: mhyGameFolders) throws -> URL {
        try PropertyListSerialization.data(fromPropertyList: [
            "CFBundleIdentifier": folders.id, "CFBundleShortVersionString": "1.0", "CFBundleExecutable": "Fixture"
        ], format: .binary, options: 0).write(to: folders.bundle.appendingPathComponent("Info.plist"))
        // A minimal header exercises the launch validation path; never execute it.
        let header: [UInt32] = [MH_MAGIC_64, UInt32(CPU_TYPE_ARM64), 0, UInt32(MH_EXECUTE), 1, 24, 0, 0,
                                UInt32(LC_BUILD_VERSION), 24, UInt32(PLATFORM_MACOS), 0, 0, 0]
        let executable = folders.bundle.appendingPathComponent("Fixture")
        try header.withUnsafeBytes { try Data($0).write(to: executable) }
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        return executable
    }

    @MainActor
    func testVerifiedLocalInstallOpensPluginsOnceForInstalledGame() async throws {
        _ = NSApplication.shared
        try mhyPaths.prepare()
        let id = "org.example.postinstall-" + UUID().uuidString
        let source = mhyPaths.root.appendingPathComponent(id, isDirectory: true)
        let package = mhyPaths.dump.appendingPathComponent(id + ".ipa")
        let installed = mhyGameFolders(id: id)
        defer {
            for url in [source, package, mhyInstallation.receiptURL(id), installed.bundle, installed.directory] {
                try? FileManager.default.removeItem(at: url)
            }
        }
        var fixture = mhyGameFolders(id: id)
        fixture.applications = source.appendingPathComponent("Payload", isDirectory: true)
        try mhyPaths.create(fixture.bundle)
        _ = try writeGameFixture(fixture)
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.currentDirectoryURL = source
        zip.arguments = ["-qr", package.path, "Payload"]
        try zip.run()
        zip.waitUntilExit()
        XCTAssertEqual(zip.terminationStatus, 0)

        let account = mhyAccount()
        account.preferences = mhyPreferences()
        account.preferences.game = 0
        var catalog = mhyGame.all
        catalog[4] = mhyGame("本地测试游戏", 90004, id)
        let library = mhyLibrary(account: account, catalog: catalog)
        await library.refreshPackages()
        XCTAssertNil(library.postInstallPlugins)
        XCTAssertEqual(library.games[4].pendingIPA, package)
        // O_NOFOLLOW_ANY rejects the /tmp and /var aliases returned by Foundation.
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let physical = try XCTUnwrap(realpath(home, nil))
        defer { free(physical) }
        try XCTSkipUnless(home == String(cString: physical), "Use a physical home, e.g. $PWD/.build/launcher-ui.XXXXXX")
        library.run(4)
        library.begin(4, options: mhyAcquisition(game: catalog[4]))
        let window = mhyApp.makeLauncherWindow(mhyLauncher(library: library, loadOnlineMedia: false))
        window.alphaValue = 0
        window.setFrameOrigin(NSPoint(x: -12000, y: -12000))
        window.orderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        let deadline = ContinuousClock.now + .seconds(5)
        while (library.busy || window.attachedSheet == nil) && .now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNil(library.message)
        XCTAssertEqual(library.games[4].installed?.info.id, id)
        XCTAssertEqual(account.preferences.game, 0)
        XCTAssertEqual(library.postInstallPlugins?.entry.id, id)
        XCTAssertEqual(library.postInstallPlugins?.title, catalog[4].name)
        let sheet = try XCTUnwrap(window.attachedSheet)
        XCTAssertEqual(sheet.contentView?.bounds.width, 600)
        try click(NSPoint(x: 530, y: 50), in: sheet)
        while window.attachedSheet != nil && .now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        await library.refreshPackages()
        XCTAssertNil(library.postInstallPlugins)
        XCTAssertNil(window.attachedSheet)
    }

    @MainActor
    func testGameSettingsStartsOutsideEditorsAndChecksBothPaths() async throws {
        _ = NSApplication.shared
        try mhyPaths.prepare()
        let id = "org.example.paths-" + UUID().uuidString
        let folders = mhyGameFolders(id: id)
        defer {
            for url in [mhyInstallation.receiptURL(id), folders.bundle, folders.directory] {
                try? FileManager.default.removeItem(at: url)
            }
        }
        try mhyPaths.create(folders.bundle)
        try mhyPaths.create(folders.directory)
        _ = try writeGameFixture(folders)
        let entry = try mhyInstallation.record(folders, version: "1.0")
        try entry.save()
        let settings = mhyGameSettings(entry: entry, title: "测试游戏", library: mhyLibrary(account: mhyAccount()))
        let host = NSHostingView(rootView: Color.clear.sheet(isPresented: .constant(true)) { settings })
        let parent = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 720),
                              styleMask: .titled, backing: .buffered, defer: false)
        parent.contentView = host
        parent.alphaValue = 0
        parent.setFrameOrigin(NSPoint(x: -12000, y: -12000))
        parent.makeKeyAndOrderFront(nil)
        defer { parent.orderOut(nil); parent.contentView = nil }
        parent.display()
        let deadline = ContinuousClock.now + .seconds(2)
        while !(parent.attachedSheet?.firstResponder is NSView) && .now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let window = try XCTUnwrap(parent.attachedSheet)
        defer { parent.endSheet(window) }
        XCTAssertFalse(window.firstResponder is NSText, "Opening settings must not start editing any text field")
        let content = try XCTUnwrap(window.contentView)
        let bitmap = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
        let scale = bitmap.pixelsWide / 752
        func hasCheckmark(at y: Int) -> Bool {
            for x in 120..<220 {
                guard let c = bitmap.colorAt(x: x * scale, y: y * scale)?.usingColorSpace(.sRGB) else { continue }
                if c.greenComponent > max(c.redComponent, c.blueComponent) + 0.2 { return true }
            }
            return false
        }
        content.cacheDisplay(in: content.bounds, to: bitmap)
        XCTAssertFalse((80..<540).contains(where: hasCheckmark))
        for _ in 0..<16 where !(window.firstResponder is NSText) { window.selectNextKeyView(nil) }
        let scaleText = 2.0.formatted(.number.grouping(.never).precision(.fractionLength(1)))
        XCTAssertEqual((window.firstResponder as? NSText)?.string, scaleText, "Free resizing shows scale before the path editors")
        try click(NSPoint(x: 80, y: 50), in: window)
        await Task.yield()
        window.display()
        content.cacheDisplay(in: content.bounds, to: bitmap)
        // The paths scroll into view below the display options. Their absolute Y
        // positions depend on the device warnings and selected resolution.
        let applications = try XCTUnwrap((80..<540).first(where: hasCheckmark), "Applications")
        let containers = try XCTUnwrap((80..<540).last(where: hasCheckmark), "Containers")
        XCTAssertGreaterThan(containers - applications, 60, "Both path rows must have a visible checkmark")
        XCTAssertFalse((550..<620).contains(where: hasCheckmark), "No checkmark in the footer")
        // Click the path field below its label, not the scale editor at the top of the form.
        try click(NSPoint(x: 180, y: content.bounds.height - CGFloat(applications + 36)), in: window)
        await Task.yield()
        XCTAssertEqual((window.firstResponder as? NSText)?.string, folders.applications.path)
    }

    func testContainerPrefersDataWithoutMergingOrFollowingLinks() throws {
        try mhyPaths.prepare()
        let fm = FileManager.default
        let folders = mhyGameFolders(id: "org.example.home-" + UUID().uuidString)
        let root = folders.directory
        let data = root.appendingPathComponent("Data", isDirectory: true)
        try mhyPaths.create(root)
        defer { try? fm.removeItem(at: root) }
        let fresh = try folders.prepareContainer()
        XCTAssertEqual(fresh.home.path, data.path)
        XCTAssertEqual(fresh.temporary.path, data.appendingPathComponent("tmp").path)
        for subpath in ["Documents", "Library/Preferences", "Library/Application Support", "tmp"] {
            XCTAssertTrue(mhyGameFolders.isDirectory(data.appendingPathComponent(subpath)))
            XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent(subpath).path))
        }
        let nested = data.appendingPathComponent("Documents/save")
        let flat = root.appendingPathComponent("Documents/save")
        try mhyPaths.create(flat.deletingLastPathComponent())
        try Data("original".utf8).write(to: nested)
        try Data("other".utf8).write(to: flat)
        XCTAssertEqual(try folders.prepareContainer().home.path, data.path)
        XCTAssertEqual(try Data(contentsOf: nested), Data("original".utf8))
        XCTAssertEqual(try Data(contentsOf: flat), Data("other".utf8))
        let backup = root.appendingPathComponent("backup")
        try fm.moveItem(at: data, to: backup)
        try fm.createSymbolicLink(at: data, withDestinationURL: backup)
        XCTAssertThrowsError(try folders.prepareContainer(), "A linked Data must not fall back to the outer home")
        try fm.removeItem(at: data)
        try fm.createSymbolicLink(at: data, withDestinationURL: root.appendingPathComponent("absent"))
        XCTAssertThrowsError(try folders.prepareContainer())
        try fm.removeItem(at: data)
        try Data().write(to: data)
        XCTAssertThrowsError(try folders.prepareContainer())
        try fm.removeItem(at: data)
        try fm.moveItem(at: backup, to: data)
        let tmp = data.appendingPathComponent("tmp")
        try fm.removeItem(at: tmp)
        try fm.createSymbolicLink(at: tmp, withDestinationURL: root)
        XCTAssertThrowsError(try folders.prepareContainer())
        XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent("Library").path))
    }

    @MainActor
    func testUninstallTrashesOnlyConfirmedAppAndGameContainer() throws {
        try mhyPaths.prepare()
        let fm = FileManager.default
        let root = mhyPaths.root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let trash = root.appendingPathComponent("TestTrash", isDirectory: true)
        try mhyPaths.create(trash)
        defer { try? fm.removeItem(at: root) }
        for custom in [false, true] {
            let id = "com.example.game-" + UUID().uuidString
            var folders = mhyGameFolders(id: id)
            if custom { folders.containers = root.appendingPathComponent("CustomData", isDirectory: true) }
            let sibling = folders.containers.appendingPathComponent(id + "-other", isDirectory: true)
            let backup = root.appendingPathComponent("Original", isDirectory: true)
            defer {
                for url in [mhyInstallation.receiptURL(id), folders.bundle, folders.directory, sibling] {
                    try? fm.removeItem(at: url)
                }
            }
            for url in [folders.bundle, folders.directory, sibling] { try mhyPaths.create(url) }
            _ = try writeGameFixture(folders)
            let save = Data("local save".utf8)
            try save.write(to: folders.directory.appendingPathComponent("save"))
            let entry = try mhyInstallation.record(folders, version: "1.0")
            try entry.save()
            var moved = [URL]()
            func moveToTestTrash(_ url: URL) throws -> URL? {
                let target = trash.appendingPathComponent(url.lastPathComponent)
                try fm.moveItem(at: url, to: target)
                moved.append(url)
                return target
            }
            try mhyRuntime.uninstall(entry, removeApplication: true, confirm: { app, container, preferences in
                XCTAssertEqual(app, folders.bundle)
                XCTAssertEqual(container, folders.directory)
                XCTAssertNil(preferences)
                return false
            }, trash: moveToTestTrash)
            XCTAssertTrue(moved.isEmpty)
            // Replacing the directory while confirmation is open invalidates approval.
            XCTAssertThrowsError(try mhyRuntime.uninstall(entry, removeApplication: true, confirm: { _, _, _ in
                do {
                    try fm.moveItem(at: folders.directory, to: backup)
                    try mhyPaths.create(folders.directory)
                } catch { XCTFail("Could not swap test directories"); return false }
                return true
            }, trash: moveToTestTrash))
            XCTAssertTrue(moved.isEmpty)
            try fm.removeItem(at: folders.directory)
            try fm.createSymbolicLink(at: folders.directory, withDestinationURL: sibling)
            XCTAssertThrowsError(try mhyRuntime.uninstall(entry, removeApplication: true, trash: moveToTestTrash))
            XCTAssertTrue(moved.isEmpty)
            try fm.removeItem(at: folders.directory)
            try fm.moveItem(at: backup, to: folders.directory)
            XCTAssertThrowsError(try mhyRuntime.uninstall(entry, removeApplication: true, trash: { url in
                if url == folders.bundle { throw CocoaError(.fileWriteNoPermission) }
                return try moveToTestTrash(url)
            }))
            XCTAssertEqual(try Data(contentsOf: folders.directory.appendingPathComponent("save")), save)
            XCTAssertEqual(try mhyInstallation.load(id), entry)
            moved.removeAll()
            try mhyRuntime.uninstall(entry, removeApplication: true, trash: moveToTestTrash)
            XCTAssertEqual(Set(moved), [folders.bundle, folders.directory])
            XCTAssertFalse(fm.fileExists(atPath: folders.bundle.path))
            XCTAssertFalse(fm.fileExists(atPath: folders.directory.path))
            XCTAssertTrue(fm.fileExists(atPath: sibling.path))
            XCTAssertEqual(try Data(contentsOf: trash.appendingPathComponent(id + "/save")), save)
            XCTAssertNil(try mhyInstallation.load(id))
        }
    }

    @MainActor
    func testUninstallCleansOnlyConfirmedPreferencesEvenWithoutContainer() throws {
        try mhyPaths.prepare()
        let fm = FileManager.default
        let trash = mhyPaths.root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try mhyPaths.create(trash)
        let ids = ["org.example.first-", "org.example.second-"].map { $0 + UUID().uuidString }
        let files = ids.map(mhyRuntime.settingsURL)
        defer {
            for url in files + [trash] { try? fm.removeItem(at: url) }
        }
        for id in ids {
            var settings = mhyPlaySettings(url: mhyRuntime.settingsURL(id), bundleID: id)
            settings.metalHUD = true
            try settings.save()
        }
        let original = try files.map { try Data(contentsOf: $0) }
        let unrelated = try fm.contentsOfDirectory(atPath: mhyPaths.gameSettings.path).filter {
            !files.map(\.lastPathComponent).contains($0)
        }
        func moveToTestTrash(_ url: URL) throws -> URL? {
            let target = trash.appendingPathComponent(url.lastPathComponent)
            try fm.moveItem(at: url, to: target)
            return target
        }
        for (index, id) in ids.enumerated() {
            let folders = mhyGameFolders(id: id)
            defer {
                for url in [folders.bundle, folders.directory, mhyInstallation.receiptURL(id)] { try? fm.removeItem(at: url) }
            }
            try mhyPaths.create(folders.bundle)
            try mhyPaths.create(folders.directory)
            _ = try writeGameFixture(folders)
            let entry = try mhyInstallation.record(folders, version: "1.0")
            try entry.save()
            let file = files[index]
            if index == 0 {
                try mhyRuntime.uninstall(entry, removeApplication: true, confirm: { _, _, preferences in
                    XCTAssertEqual(preferences, file)
                    return false
                }, trash: moveToTestTrash)
                XCTAssertEqual(try Data(contentsOf: file), original[index])
                XCTAssertThrowsError(try mhyRuntime.uninstall(entry, removeApplication: true, trash: { url in
                    if url == file { throw CocoaError(.fileWriteNoPermission) }
                    return try moveToTestTrash(url)
                }))
                XCTAssertNotNil(entry.readyGame, "Failed settings removal must roll back the app and container")
                XCTAssertEqual(try mhyInstallation.load(id), entry)
            } else {
                try fm.removeItem(at: folders.directory)
            }
            try mhyRuntime.uninstall(entry, removeApplication: true, confirm: { app, container, preferences in
                XCTAssertEqual(app, folders.bundle)
                XCTAssertEqual(container, index == 0 ? folders.directory : nil)
                XCTAssertEqual(preferences, file)
                return true
            }, trash: moveToTestTrash)
            XCTAssertFalse(fm.fileExists(atPath: file.path))
            XCTAssertEqual(try Data(contentsOf: trash.appendingPathComponent(file.lastPathComponent)), original[index])
            if index == 0 { XCTAssertEqual(try Data(contentsOf: files[1]), original[1]) }
        }
        XCTAssertEqual(fm.fileExists(atPath: mhyPaths.gameSettings.path), !unrelated.isEmpty)
        try mhyPaths.prepare()
        XCTAssertEqual(fm.fileExists(atPath: mhyPaths.gameSettings.path), !unrelated.isEmpty)
    }

    @MainActor
    func testUninstallRejectsReplacedPreferencesAndKeepsThemWhenForgettingReceipt() throws {
        let fm = FileManager.default
        let id = "org.example.legacy-" + UUID().uuidString
        let folders = mhyGameFolders(id: id)
        let file = mhyRuntime.settingsURL(id)
        let legacy = mhyPaths.root.appendingPathComponent("Games/App Settings/" + file.lastPathComponent)
        defer {
            for url in [file, legacy, folders.bundle, folders.directory, mhyInstallation.receiptURL(id)] {
                try? fm.removeItem(at: url)
            }
        }
        try mhyPaths.create(legacy.deletingLastPathComponent())
        let data = try PropertyListEncoder().encode(["bundleIdentifier": id])
        try data.write(to: legacy)
        try mhyPaths.prepare()
        XCTAssertEqual(try Data(contentsOf: file), data)
        XCTAssertFalse(fm.fileExists(atPath: legacy.path))
        try mhyPaths.create(folders.bundle)
        try mhyPaths.create(folders.directory)
        _ = try writeGameFixture(folders)
        let entry = try mhyInstallation.record(folders, version: "1.0")
        try entry.save()
        func unexpectedTrash(_ url: URL) -> URL? { XCTFail("Unexpected removal: \(url.lastPathComponent)"); return nil }
        XCTAssertThrowsError(try mhyRuntime.uninstall(entry, removeApplication: true, confirm: { _, _, _ in
            do { try data.write(to: file, options: .atomic) }
            catch { XCTFail("Could not replace preferences"); return false }
            return true
        }, trash: unexpectedTrash))
        let mismatch = try PropertyListEncoder().encode(["bundleIdentifier": id + "-other"])
        try mismatch.write(to: file)
        XCTAssertThrowsError(try mhyRuntime.uninstall(entry, removeApplication: true, trash: unexpectedTrash))
        XCTAssertEqual(try mhyInstallation.load(id), entry)
        try data.write(to: file)
        try mhyRuntime.uninstall(entry, removeApplication: false, confirm: { app, container, preferences in
            XCTAssertNil(app)
            XCTAssertNil(container)
            XCTAssertNil(preferences)
            return true
        }, trash: unexpectedTrash)
        XCTAssertNil(try mhyInstallation.load(id))
        XCTAssertEqual(try Data(contentsOf: file), data)
    }

    @MainActor
    func testGameFoldersSurviveDisconnectRepairAndUninstall() async throws {
        try mhyPaths.prepare()
        let fm = FileManager.default
        let id = try XCTUnwrap(mhyGame.all[0].knownBundleID)
        let original = mhyGameFolders(id: id)
        let receipt = mhyInstallation.receiptURL(id)
        let volume = mhyPaths.root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let apps = volume.appendingPathComponent("Game Apps", isDirectory: true)
        let data = volume.appendingPathComponent("Game Data", isDirectory: true)
        let other = volume.appendingPathComponent("other.txt")
        try XCTSkipIf(fm.fileExists(atPath: receipt.path) || fm.fileExists(atPath: original.bundle.path) ||
                      fm.fileExists(atPath: original.directory.path))
        defer {
            for item in [receipt, original.bundle, original.directory, volume] where fm.fileExists(atPath: item.path) {
                try? fm.removeItem(at: item)
            }
        }
        for url in [original.bundle, original.directory, apps, data] {
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
        }
        try Data("untouched".utf8).write(to: other)
        let save = Data("saved progress".utf8)
        try save.write(to: original.directory.appendingPathComponent("save"))
        let executable = try writeGameFixture(original)
        let attributes = try fm.attributesOfItem(atPath: original.bundle.path)
        let legacy: [String: Any] = ["id": id, "version": "1.0", "device": try XCTUnwrap(attributes[.systemNumber]),
                                     "inode": try XCTUnwrap(attributes[.systemFileNumber])]
        try PropertyListSerialization.data(fromPropertyList: legacy, format: .binary, options: 0).write(to: receipt)
        let library = mhyLibrary(account: mhyAccount())
        let initial = try XCTUnwrap(library.games[0].installation)
        XCTAssertEqual(initial.folders, original)
        XCTAssertEqual(try mhyRuntime.launchURL(XCTUnwrap(initial.readyGame)).path, executable.path)
        XCTAssertNotNil(initial.pathError(.containers, ""))
        XCTAssertNil(initial.pathError(.applications, original.applications.path))
        let outside = fm.homeDirectoryForCurrentUser.path
        XCTAssertNotNil(initial.pathError(.applications, outside))
        XCTAssertNotNil(initial.pathError(.containers, outside))
        XCTAssertThrowsError(try initial.relocate(applications: apps.path, containers: outside))
        XCTAssertNotNil(initial.readyGame)
        let link = volume.appendingPathComponent("link")
        try fm.createSymbolicLink(at: link, withDestinationURL: apps)
        XCTAssertNotNil(initial.pathError(.applications, link.path))
        let conflict = apps.appendingPathComponent(id + ".app")
        try fm.createDirectory(at: conflict, withIntermediateDirectories: false)
        XCTAssertThrowsError(try initial.relocate(applications: apps.path, containers: data.path))
        XCTAssertNotNil(initial.readyGame)
        try fm.removeItem(at: conflict)

        XCTAssertTrue(mhyPaths.contains(apps, under: apps), apps.path)
        XCTAssertTrue(mhyGameFolders.isDirectory(apps), apps.path)
        XCTAssertNil(initial.pathError(.applications, apps.path))
        XCTAssertNil(initial.pathError(.containers, data.path))
        let moved = try await library.relocate(initial, applications: apps.path, containers: data.path)
        let game = try XCTUnwrap(moved.readyGame)
        XCTAssertEqual(game.url.path, conflict.path)
        XCTAssertTrue(mhyPaths.contains(game.url))
        XCTAssertEqual(try mhyRuntime.launchURL(game).path, conflict.appendingPathComponent("Fixture").path)
        let prepared = try moved.folders.prepareContainer()
        XCTAssertEqual(prepared.home.path, moved.folders.directory.path)
        XCTAssertEqual(prepared.temporary.deletingLastPathComponent().path, prepared.home.path)
        let savedFile = moved.folders.directory.appendingPathComponent("save")
        XCTAssertEqual(try Data(contentsOf: savedFile), save)
        XCTAssertThrowsError(try mhyRuntime.uninstall(initial, removeApplication: true))
        XCTAssertEqual(try mhyInstallation.load(id), moved)

        let missing = "找不到路径，请先填写。"
        let unpluggedApps = volume.appendingPathComponent("disconnected")
        try fm.moveItem(at: apps, to: unpluggedApps)
        let reopened = mhyLibrary(account: mhyAccount())
        XCTAssertEqual(reopened.games[0].installation, moved)
        XCTAssertNil(reopened.games[0].installed)
        XCTAssertEqual(reopened.games[0].button, "开始游戏")
        XCTAssertFalse(reopened.games[0].offersDownload)
        XCTAssertFalse(reopened.games[0].summary.contains("未安装"))
        reopened.run(0)
        XCTAssertTrue(reopened.showPathAlert)
        XCTAssertNil(reopened.acquisition)
        XCTAssertEqual(moved.pathError(.applications, apps.path), missing)
        XCTAssertNil(moved.pathError(.containers, data.path))
        XCTAssertThrowsError(try mhyRuntime.uninstall(moved, removeApplication: true))
        try fm.moveItem(at: unpluggedApps, to: apps)
        let unpluggedData = volume.appendingPathComponent("disconnectedData")
        try fm.moveItem(at: data, to: unpluggedData)
        reopened.scan()
        XCTAssertEqual(reopened.games[0].button, "开始游戏")
        XCTAssertNil(moved.pathError(.applications, apps.path))
        XCTAssertEqual(moved.pathError(.containers, data.path), missing)
        XCTAssertThrowsError(try mhyRuntime.launchURL(game))
        XCTAssertFalse(fm.fileExists(atPath: original.directory.path))
        try fm.moveItem(at: unpluggedData, to: data)
        reopened.scan()
        XCTAssertEqual(reopened.games[0].installed, game)

        let reset = try moved.relocate(applications: original.applications.path, containers: original.containers.path)
        XCTAssertEqual(reset.folders, original)
        XCTAssertEqual(try Data(contentsOf: original.directory.appendingPathComponent("save")), save)
        let external = try reset.relocate(applications: apps.path, containers: data.path)
        try fm.moveItem(at: apps, to: unpluggedApps)
        try fm.moveItem(at: data, to: unpluggedData)
        XCTAssertEqual(external.pathError(.applications, apps.path), missing)
        XCTAssertEqual(external.pathError(.containers, data.path), missing)
        try mhyRuntime.uninstall(external, removeApplication: false)
        reopened.scan()
        XCTAssertNil(reopened.games[0].installation)
        XCTAssertEqual(reopened.games[0].button, "获取游戏")
        try fm.moveItem(at: unpluggedData, to: data)
        try fm.moveItem(at: unpluggedApps, to: apps)
        XCTAssertNil(try mhyInstallation.load(id))
        XCTAssertTrue(fm.fileExists(atPath: conflict.path))
        XCTAssertEqual(try Data(contentsOf: savedFile), save)
        XCTAssertEqual(try Data(contentsOf: other), Data("untouched".utf8))
    }
}
