import AppKit
import Combine
import SwiftUI
import XCTest
import mhyPlayCore
import mhyStorage
@testable import mhy

final class LocalRenderTests: XCTestCase {
    // Check once before the first mhyAccount creates storage in the isolated test home.
    private static let renderDirectory: URL? = {
        guard let folder = ProcessInfo.processInfo.environment["MHY_RENDER_DIR"] else { return nil }
        let root = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath()
        let out = URL(fileURLWithPath: folder, isDirectory: true).resolvingSymlinksInPath()
        guard root.lastPathComponent.hasPrefix("launcher-ui."),
              out.deletingLastPathComponent().resolvingSymlinksInPath().path == root.path,
              !FileManager.default.fileExists(atPath: root.appendingPathComponent("Library/Application Support/miHoyoLauncher").path)
        else { return nil }
        return out
    }()

    override func setUpWithError() throws {
        try XCTSkipUnless(Self.renderDirectory != nil, "Set CFFIXED_USER_HOME to a fresh launcher-ui.XXXXXX home and MHY_RENDER_DIR to a subdirectory")
    }

    @MainActor
    func testOnlySelectedGameChecksVersionWithoutAlertsOrDownloads() async {
        let account = mhyAccount()
        let library = mhyLibrary(account: account)
        await library.refresh { _, _ in XCTFail("No account selected"); return "1" }
        XCTAssertNil(library.message)
        let profile = mhyProfile(id: UUID(), email: "")
        account.preferences.accounts = [profile]
        account.preferences.selected = profile.id
        account.preferences.game = 4
        await library.refreshPackages()
        XCTAssertTrue(library.games.allSatisfy { $0.latest == nil })
        for version in ["1.0", "2.0"] {
            var checked: [Int64] = []
            await library.refresh { game, current in
                XCTAssertTrue(current.busy)
                checked.append(game.storeID)
                return version
            }
            XCTAssertEqual(checked, [library.games[4].game.storeID])
            XCTAssertEqual(library.games[4].latest, version)
            XCTAssertNil(library.message)
            XCTAssertFalse(library.busy || account.busy)
        }
        let previousSummary = library.games[4].summary
        await library.refresh { _, _ in throw CocoaError(.fileReadUnknown) }
        XCTAssertEqual(library.games[4].latest, "2.0")
        XCTAssertEqual(library.games[4].summary, previousSummary)
        XCTAssertFalse(library.games[4].summary.contains("未购买该游戏"))
        await library.checkUpdate(4, automatic: true) { game, _ in throw mhyDownloads.NotPurchased(name: game.name) }
        XCTAssertEqual(library.games[4].summary, "未安装·未购买该游戏")
        XCTAssertNil(library.games[0].latest)
        XCTAssertNil(library.message)
        await library.checkUpdate(4) { game, _ in throw mhyDownloads.NotPurchased(name: game.name) }
        XCTAssertEqual(library.message, "「原神」检测更新失败：当前 Apple 账号暂未购买该游戏。")
        var attempts = 0
        await library.refresh { _, _ in
            attempts += 1
            account.preferences.selected = nil
            return "3.0"
        }
        XCTAssertEqual(attempts, 1)
        XCTAssertTrue(library.games.allSatisfy { $0.latest == nil })
    }

    @MainActor
    func testVersionCachePreloadsRefreshesAndCommitsBeforePublication() async throws {
        let account = mhyAccount()
        let profile = mhyProfile(id: UUID(), email: "")
        let other = mhyProfile(id: UUID(), email: "")
        account.preferences.accounts = [profile, other]
        account.preferences.selected = profile.id
        account.preferences.game = 4
        account.save()
        defer { account.preferences = mhyPreferences(); account.save() }
        let first = mhyLibrary(account: account)
        await first.checkUpdate(0, automatic: true) { _, _ in "1.0" }
        await first.refresh { _, _ in "1.0" }
        let reopened = mhyAccount()
        let library = mhyLibrary(account: reopened)
        XCTAssertEqual(library.games[4].latest, "1.0")
        let cachedSummary = library.games[4].summary
        var checked = 0
        var observedChange = false
        let observation = library.$games.sink { states in
            if states[4].latest == "2.0", !observedChange {
                observedChange = true
                XCTAssertEqual(mhyVersionCache(accountID: profile.id)[states[4].game], .available("2.0"))
            }
        }
        await library.refresh { game, _ in
            checked += 1
            XCTAssertEqual(game.storeID, library.games[4].game.storeID)
            XCTAssertEqual(library.games[4].summary, cachedSummary)
            return "2.0"
        }
        observation.cancel()
        XCTAssertTrue(observedChange)
        XCTAssertEqual(checked, 1)
        XCTAssertEqual(library.games[0].latest, "1.0")
        reopened.preferences.selected = other.id
        XCTAssertTrue(library.games.allSatisfy { $0.latest == nil })
        await library.checkUpdate(4, automatic: true) { _, _ in "3.0" }
        reopened.preferences.selected = profile.id
        XCTAssertEqual(library.games[4].latest, "2.0")
        await library.checkUpdate(4, automatic: true) { _, _ in throw mhyDownloads.IncompleteCatalog() }
        XCTAssertEqual(library.games[4].latest, "2.0")
        XCTAssertEqual(mhyLibrary(account: reopened).games[4].latest, "2.0")
        await library.checkUpdate(4, automatic: true) { game, _ in throw mhyDownloads.NotPurchased(name: game.name) }
        let restored = mhyLibrary(account: reopened)
        XCTAssertNil(restored.games[4].latest)
        XCTAssertEqual(restored.games[4].summary, "未安装·未购买该游戏")
        XCTAssertEqual(restored.games[0].latest, "1.0")
        reopened.preferences.selected = other.id
        XCTAssertEqual(library.games[4].latest, "3.0")
        reopened.preferences.selected = nil
        XCTAssertTrue(library.games.allSatisfy { $0.latest == nil && $0.versionIssue == nil })
    }

    @MainActor
    func testCachedNotPurchasedRefreshesSilentlyUntilPurchase() async throws {
        let account = mhyAccount()
        let profile = mhyProfile(id: UUID(), email: "")
        account.preferences.accounts = [profile]
        account.preferences.selected = profile.id
        account.preferences.game = 4
        account.save()
        defer { account.preferences = mhyPreferences(); account.save() }

        let first = mhyLibrary(account: account)
        let selected = first.games[4].game
        await first.refresh { game, _ in
            if game.storeID == selected.storeID { throw mhyDownloads.NotPurchased(name: game.name) }
            return "1.0"
        }
        let library = mhyLibrary(account: mhyAccount())
        XCTAssertEqual(library.games[4].summary, "未安装·未购买该游戏")
        XCTAssertNil(library.games[4].latest)
        let file = mhyVersionCache(accountID: profile.id).file
        // A fixed past timestamp detects even an atomic rewrite with identical contents.
        let stamp = Date(timeIntervalSince1970: 1_600_000_000)
        try FileManager.default.setAttributes([.modificationDate: stamp], ofItemAtPath: file.path)
        var checked: [Int64] = []
        var publications = 0
        let observation = library.$games.dropFirst().sink { _ in publications += 1 }
        await library.refresh { game, _ in
            checked.append(game.storeID)
            XCTAssertFalse(library.games.contains { $0.checking })
            XCTAssertEqual(library.games[4].summary, "未安装·未购买该游戏")
            if game.storeID == selected.storeID { throw mhyDownloads.NotPurchased(name: game.name) }
            return "1.0"
        }
        observation.cancel()
        XCTAssertEqual(checked, [selected.storeID])
        XCTAssertEqual(publications, 0)
        XCTAssertEqual(try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, stamp)
        XCTAssertNil(library.message)

        await library.refresh { game, _ in game.storeID == selected.storeID ? "2.0" : "1.0" }
        XCTAssertEqual(library.games[4].latest, "2.0")
        XCTAssertEqual(mhyLibrary(account: mhyAccount()).games[4].latest, "2.0")
    }

    @MainActor
    func testIncompleteCatalogHintAndFailedCacheWriteDoNotPublishNewVersion() async throws {
        let account = mhyAccount()
        let profile = mhyProfile(id: UUID(), email: "")
        account.preferences.accounts = [profile]
        account.preferences.selected = profile.id
        let library = mhyLibrary(account: account)
        await library.checkUpdate(0) { _, _ in throw mhyDownloads.IncompleteCatalog() }
        XCTAssertEqual(library.message, "「星布谷地」检测更新失败：当前 Apple 账号暂未购买该游戏。")
        XCTAssertEqual(library.games[0].summary, "未安装·未购买该游戏")
        XCTAssertNil(mhyVersionCache(accountID: profile.id)[library.games[0].game])
        await library.checkUpdate(0, automatic: true) { _, _ in "1.0" }
        let file = mhyVersionCache(accountID: profile.id).file
        let backup = file.appendingPathExtension("backup")
        try FileManager.default.moveItem(at: file, to: backup)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: backup)
        defer { try? FileManager.default.removeItem(at: file) }
        await library.checkUpdate(0) { _, _ in "2.0" }
        XCTAssertEqual(library.games[0].latest, "1.0")
        XCTAssertEqual(library.games[0].versionIssue, .saveFailed)
        XCTAssertTrue(library.message?.contains("保存失败") == true)
        XCTAssertNil(mhyLibrary(account: account).games[0].latest, "Do not read linked cache files")
    }

    @MainActor
    func testAcquisitionPreemptsSlowSelectedLookupAndResumesOnDismiss() async throws {
        let account = mhyAccount()
        let profile = mhyProfile(id: UUID(), email: "")
        account.preferences.accounts = [profile]
        account.preferences.selected = profile.id
        account.preferences.game = 4
        let library = mhyLibrary(account: account)
        var attempts: [Int64] = []
        let refresh = Task {
            await library.refresh { game, _ in
                attempts.append(game.storeID)
                if attempts.count == 1 {
                    try await Task.sleep(for: .seconds(30))
                    XCTFail("Acquisition should have interrupted the slow lookup")
                }
                return "1.0"
            }
        }
        defer { refresh.cancel() }
        let deadline = ContinuousClock.now + .seconds(3)
        while attempts.isEmpty && .now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(account.busy)
        library.run(4)
        XCTAssertEqual(library.acquisition, 4)
        while account.busy && .now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        guard !account.busy else { return XCTFail("The download button must not wait for the catalog timeout") }
        XCTAssertFalse(library.games[4].checking)
        XCTAssertNil(library.games[4].versionIssue)
        let options = mhyAcquisition(game: library.games[4].game)
        XCTAssertTrue(library.canBegin(4, options: options))
        account.verification = true
        XCTAssertFalse(library.canBegin(4, options: options))
        XCTAssertTrue(library.acquisitionIssue(4, options: options)?.contains("双重认证") == true)
        account.verification = false
        XCTAssertEqual(attempts.count, 1)
        XCTAssertNil(library.message)
        library.acquisition = nil
        await refresh.value
        XCTAssertEqual(attempts, Array(repeating: library.games[4].game.storeID, count: 2))
        XCTAssertEqual(library.games[4].latest, "1.0")
        XCTAssertNil(library.games[0].latest)
    }

    @MainActor
    func testDownloadButtonSubmitsExactlyOnceWithSelectedOptions() async throws {
        let account = mhyAccount()
        var count = 0
        let library = mhyLibrary(account: account) { index, received in
            count += 1
            XCTAssertEqual(index, 4)
            XCTAssertEqual(received.identifier, "org.example.Game")
            XCTAssertEqual(received.requestedVersion, "1.2.3")
            XCTAssertEqual(received.region, "jp")
        }
        library.run(4)
        var options = mhyAcquisition(game: library.games[4].game)
        XCTAssertFalse(library.canBegin(4, options: options))
        XCTAssertTrue(library.acquisitionIssue(4, options: options)?.contains("登录或选择") == true)
        library.begin(4, options: options)
        XCTAssertEqual(library.acquisition, 4)
        let profile = mhyProfile(id: UUID(), email: "")
        account.preferences.accounts = [profile]
        account.preferences.selected = profile.id
        options.bundleID = "org.example.Game"
        options.version = "1.2.3"
        options.region = "jp"
        XCTAssertTrue(library.canBegin(4, options: options))
        for _ in 0..<2 { library.begin(4, options: options) }
        XCTAssertNil(library.acquisition)
        XCTAssertTrue(library.busy)
        XCTAssertEqual(library.games[4].task?.activity, "准备下载")
        let deadline = ContinuousClock.now + .seconds(2)
        while library.busy && .now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(count, 1)
        XCTAssertNil(library.games[4].task)
        XCTAssertTrue(library.message?.contains("下载完成") == true)
        XCTAssertNil(library.postInstallPlugins)
    }

    @MainActor
    private func offscreenWindow<V: View>(hosting host: NSHostingView<V>, size: NSSize) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        window.ignoresMouseEvents = true
        window.alphaValue = 0
        window.setFrameOrigin(NSPoint(x: -12000, y: -12000))
        window.orderFront(nil)
        window.display()
        return window
    }

    @MainActor
    func click(_ point: NSPoint, in window: NSWindow, count: Int = 1) throws {
        window.contentView?.layoutSubtreeIfNeeded()
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: count, pressure: 1))
            window.sendEvent(event)
        }
    }

    @MainActor
    func testPluginCellOpensReleaseInsteadOfDownloading() async throws {
        _ = NSApplication.shared
        let plugin = mhyDesktopPlugin(bundleID: "org.example.plugin-" + UUID().uuidString)
        var opened = [URL]()
        let metadata = expectation(description: "Opening the manager only requests release metadata")
        let view = mhyPluginManager(title: "测试游戏", plugin: plugin, fetch: { url, _ in
            XCTAssertEqual(url.host, "api.github.com")
            metadata.fulfill()
            return self.pluginRelease
        }).environment(\.openURL, OpenURLAction { opened.append($0); return .handled })
        let host = NSHostingView(rootView: view)
        host.safeAreaRegions = []
        let window = offscreenWindow(hosting: host, size: NSSize(width: 600, height: 384))
        defer { window.orderOut(nil); window.contentView = nil }
        await fulfillment(of: [metadata], timeout: 2)
        try click(NSPoint(x: 150, y: 265), in: window)
        try click(NSPoint(x: 545, y: 292), in: window) // Card padding, above the independent download button.
        await Task.yield()
        let unityPage = try XCTUnwrap(URL(string: "https://github.com/hauntek/PlayCoverUnityDesktopMode/releases/latest"))
        XCTAssertEqual(opened, [unityPage, unityPage])
        XCTAssertTrue(try plugin.files().isEmpty)
    }

    @MainActor
    func testPluginStarRailCardOpensItsOwnRelease() async throws {
        _ = NSApplication.shared
        let plugin = mhyDesktopPlugin(bundleID: "com.miHoYo.hkrpg")
        let metadata = expectation(description: "Request Star Rail metadata only")
        var opened = [URL]()
        let view = mhyPluginManager(title: "崩坏：星穹铁道", plugin: plugin, fetch: { url, _ in
            XCTAssertEqual(url.absoluteString, "https://api.github.com/repos/buerstrd/HSR-PlayTools/releases/latest")
            metadata.fulfill()
            return self.starRailRelease
        }).environment(\.openURL, OpenURLAction { opened.append($0); return .handled })
        let host = NSHostingView(rootView: view)
        host.safeAreaRegions = []
        let window = offscreenWindow(hosting: host, size: NSSize(width: 600, height: 384))
        defer { window.orderOut(nil); window.contentView = nil }
        await fulfillment(of: [metadata], timeout: 2)
        try click(NSPoint(x: 150, y: 265), in: window)
        await Task.yield()
        XCTAssertEqual(opened.map(\.absoluteString), ["https://github.com/buerstrd/HSR-PlayTools/releases/latest"])
        XCTAssertNil(try plugin.storedFile())
    }

    @MainActor
    func testClickingNextBackgroundRestartsTheAutomaticInterval() async throws {
        _ = NSApplication.shared
        let root = "https://launcher-webstatic.mihoyo.com/"
        let a = try XCTUnwrap(mhyScene(poster: root + "a.webp"))
        let b = try XCTUnwrap(mhyScene(poster: root + "b.webp"))
        var changes: [ContinuousClock.Instant] = []
        func control(_ scene: mhyScene) -> some View {
            mhyNextBackground(scene: scene, interval: 5, paused: false) { changes.append(.now) }
                .buttonStyle(.plain)
        }
        let host = NSHostingView(rootView: control(a))
        host.safeAreaRegions = []
        let window = offscreenWindow(hosting: host, size: NSSize(width: 88, height: 320))
        defer { window.orderOut(nil); window.contentView = nil }
        try await Task.sleep(for: .seconds(1))
        try click(NSPoint(x: 50, y: 160), in: window)
        await Task.yield()
        XCTAssertEqual(changes.count, 1)
        let clicked = try XCTUnwrap(changes.first)
        host.rootView = control(b)
        while changes.count < 2 && .now < clicked + .seconds(7) {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(changes.count, 2)
        let automatic = try XCTUnwrap(changes.last)
        XCTAssertGreaterThanOrEqual(automatic - clicked, .seconds(5))
    }

    @MainActor
    func testHostedGridButtonOpensCardsAndSelectionReturnsToGame() async throws {
        _ = NSApplication.shared
        let account = mhyAccount()
        account.preferences = mhyPreferences()
        let library = mhyLibrary(account: account)
        let host = NSHostingView(rootView: mhyLauncher(library: library, loadOnlineMedia: false))
        host.safeAreaRegions = []
        let window = offscreenWindow(hosting: host, size: NSSize(width: 1280, height: 720))
        defer {
            window.orderOut(nil)
            window.contentView = nil
            account.preferences = mhyPreferences()
            account.save()
        }
        // AppKit's origin is bottom left. The last and first games keep their
        // positions when the brand button expands the rail.
        try click(NSPoint(x: 40, y: 125), in: window)
        await Task.yield()
        XCTAssertEqual(account.preferences.game, 5)
        try click(NSPoint(x: 40, y: 647), in: window)
        await Task.yield()
        XCTAssertTrue(account.preferences.expanded)
        try click(NSPoint(x: 40, y: 445), in: window)
        await Task.yield()
        XCTAssertEqual(account.preferences.game, 0)
        XCTAssertFalse(account.preferences.expanded)
        // The transparent cross at the centre of the grid must also accept clicks.
        try click(NSPoint(x: 40, y: 44), in: window)
        await Task.yield()
        XCTAssertFalse(account.preferences.expanded)
        XCTAssertEqual(account.preferences.game, 0)
        // The centre card of row two selects game 4; it must not start a download.
        try click(NSPoint(x: 680, y: 180), in: window)
        await Task.yield()
        XCTAssertEqual(account.preferences.game, 4)
        XCTAssertNil(library.acquisition)
        XCTAssertFalse(library.busy)
        try click(NSPoint(x: 1000, y: 64), in: window)
        XCTAssertEqual(library.acquisition, 4)
        library.acquisition = nil
    }

    @MainActor
    func testLauncherTitleDoubleClickFillsVisibleFrameAndRestores() async throws {
        _ = NSApplication.shared
        let delegate = mhyApp()
        let library = mhyLibrary(account: mhyAccount())
        let window = mhyApp.makeLauncherWindow(mhyLauncher(library: library, loadOnlineMedia: false))
        window.delegate = delegate
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.setContentSize(mhyLauncher.minimumSize)
        window.center()
        window.orderFront(nil)
        defer {
            window.orderOut(nil)
            window.contentView = nil
            withExtendedLifetime(delegate) {}
        }
        let original = window.frame
        let visible = try XCTUnwrap(window.screen).visibleFrame
        XCTAssertNotEqual(original, visible)
        for expected in [visible, original] {
            let top = NSPoint(x: window.frame.width / 2, y: window.frame.height - 12)
            try click(top, in: window, count: 2)
            let deadline = ContinuousClock.now + .seconds(2)
            while window.frame != expected && .now < deadline { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(window.frame, expected)
            XCTAssertFalse(window.styleMask.contains(.fullScreen))
            XCTAssertFalse(window.isMiniaturized)
        }
    }

    @MainActor
    func testLauncherWindowResizesWithoutLosingSidebarCardsOrGameAction() async throws {
        _ = NSApplication.shared
        let account = mhyAccount()
        account.preferences = mhyPreferences()
        let library = mhyLibrary(account: account)
        let window = mhyApp.makeLauncherWindow(mhyLauncher(library: library, loadOnlineMedia: false))
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.setFrameOrigin(NSPoint(x: -12000, y: -12000))
        window.orderFront(nil)
        defer {
            window.orderOut(nil)
            window.contentView = nil
            account.preferences = mhyPreferences()
            account.save()
        }
        XCTAssertTrue(window.styleMask.contains(.resizable))
        XCTAssertTrue(window.isMovableByWindowBackground)
        XCTAssertEqual(window.contentMinSize, NSSize(width: 900, height: 600))
        for size in [NSSize(width: 900, height: 600), NSSize(width: 1440, height: 780)] {
            window.setContentSize(size)
            window.display()
            await Task.yield()
            XCTAssertEqual(window.contentView?.bounds.size, size)
            try click(NSPoint(x: 40, y: size.height - 73), in: window)
            await Task.yield()
            XCTAssertTrue(account.preferences.expanded)
            try click(NSPoint(x: 40, y: 44), in: window)
            await Task.yield()
            XCTAssertFalse(account.preferences.expanded)
            // Last column, second row at minimum size and first row after expanding.
            let compact = size == window.contentMinSize
            try click(NSPoint(x: size.width - 140, y: compact ? 146 : size.height - 180), in: window)
            await Task.yield()
            XCTAssertEqual(account.preferences.game, compact ? 5 : 2)
            XCTAssertEqual(window.contentView?.bounds.size, size)
        }
        try click(NSPoint(x: 1440 - 218, y: 88), in: window)
        XCTAssertEqual(library.acquisition, 2)
        library.acquisition = nil
    }

    @MainActor
    func testHostedCancelStopsDownloadFromPageAndMinimizedPanel() async throws {
        _ = NSApplication.shared
        for minimized in [false, true] {
            let account = mhyAccount()
            account.preferences = mhyPreferences()
            let profile = mhyProfile(id: UUID(), email: "")
            account.preferences.accounts = [profile]
            account.preferences.selected = profile.id
            var started = false
            var cancelled = false
            let library = mhyLibrary(account: account) { _, _ in
                started = true
                defer { cancelled = Task.isCancelled }
                try await Task.sleep(for: .seconds(30))
            }
            library.run(0)
            library.begin(0, options: mhyAcquisition(game: library.games[0].game))
            let deadline = ContinuousClock.now + .seconds(3)
            while !started && .now < deadline { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertTrue(started)
            library.report(0, "下载中", .init(received: 1024, total: 2048, speed: 120))
            let host = NSHostingView(rootView: mhyLauncher(library: library, loadOnlineMedia: false))
            host.safeAreaRegions = []
            let size = minimized ? mhyLauncher.minimumSize : mhyLauncher.defaultSize
            let window = offscreenWindow(hosting: host, size: size)
            defer {
                library.cancelDownload(0)
                window.orderOut(nil)
                window.contentView = nil
                account.preferences = mhyPreferences()
                account.save()
            }
            library.cancelDownload(1)
            XCTAssertEqual(library.games[0].task?.activity, "下载中")
            if minimized {
                try click(NSPoint(x: 168, y: size.height - 47), in: window)
                await Task.yield()
                XCTAssertTrue(library.busy)
                // Center of the cancel capsule above the 56pt action, 60pt from the bottom.
                try click(NSPoint(x: size.width - 110, y: 138), in: window)
            } else {
                try click(NSPoint(x: size.width - 116, y: 131), in: window)
            }
            XCTAssertEqual(library.games[0].task?.activity, "正在取消")
            while library.busy && .now < deadline { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertTrue(cancelled)
            XCTAssertFalse(library.busy)
            XCTAssertNil(library.games[0].task)
            XCTAssertNil(library.message)
            XCTAssertNil(library.postInstallPlugins)
        }
    }

    @MainActor
    func testHostedAcquireButtonAfterScan() async throws {
        // Exercise the actual SwiftUI button in a private, offscreen window. The injected
        // download only records the submission; no account session or service is opened.
        _ = NSApplication.shared
        let account = mhyAccount()
        let profile = mhyProfile(id: UUID(), email: "")
        account.preferences.accounts = [profile]
        account.preferences.selected = profile.id
        var submissions = 0
        let library = mhyLibrary(account: account) { index, received in
            XCTAssertEqual(index, 4)
            XCTAssertEqual(received.identifier, "com.miHoYo.Yuanshen")
            XCTAssertEqual(received.region, "cn")
            XCTAssertNil(received.requestedVersion)
            submissions += 1
        }
        library.run(4)
        let host = NSHostingView(rootView: mhyAcquireView(index: 4, library: library, account: account))
        let window = offscreenWindow(hosting: host, size: NSSize(width: 672, height: 528))
        defer { window.orderOut(nil); window.contentView = nil }

        let deadline = ContinuousClock.now + .seconds(3)
        // Wait for the 520pt scanning state to be replaced by the signed-in form.
        while host.fittingSize.height != 528 && .now < deadline {
            try await Task.sleep(for: .milliseconds(20))
            host.layoutSubtreeIfNeeded()
        }
        XCTAssertEqual(host.fittingSize.height, 528)
        try click(NSPoint(x: 585, y: 50), in: window) // primary footer button
        while submissions == 0 && .now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(submissions, 1)
        XCTAssertNil(library.acquisition)
    }

    @MainActor
    func testVersionResultsBelongOnlyToTheSelectedAccount() async {
        let account = mhyAccount()
        let library = mhyLibrary(account: account)
        await library.checkUpdate(0) { _, _ in XCTFail("No account selected"); return "1" }
        XCTAssertTrue(library.message?.contains("登录并选择账号") == true)
        let a = mhyProfile(id: UUID(), email: "")
        let b = mhyProfile(id: UUID(), email: "")
        account.preferences.accounts = [a, b]
        account.preferences.selected = a.id
        await library.checkUpdate(0) { game, current in
            XCTAssertEqual(current.selected?.id, a.id)
            XCTAssertEqual(game.storeID, library.games[0].game.storeID)
            XCTAssertTrue(current.busy && library.games[0].checking)
            return "2.0"
        }
        XCTAssertFalse(account.busy || library.games[0].checking)
        account.preferences.game = 1
        XCTAssertEqual(library.games[0].latest, "2.0")
        account.preferences.selected = b.id
        XCTAssertNil(library.games[0].latest)
        await library.checkUpdate(1) { _, _ in "3.0" }
        XCTAssertEqual(library.games[1].latest, "3.0")
        account.preferences.selected = nil
        XCTAssertNil(library.games[1].latest)
        XCTAssertFalse(library.busy)
    }

    @MainActor
    func testRefreshFindsMetadataAddedAfterStartupWithoutInstalling() async throws {
        let library = mhyLibrary(account: mhyAccount())
        await library.refresh()
        let index = 2
        XCTAssertNil(library.games[index].pendingIPA)
        let id = try XCTUnwrap(library.games[index].game.knownBundleID)
        let directory = mhyPaths.root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let entry = "Payload/Fixture.app/Info.plist"
        let plist = directory.appendingPathComponent(entry)
        let package = mhyPaths.dump.appendingPathComponent(UUID().uuidString + ".ipa")
        try FileManager.default.createDirectory(at: plist.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: package)
            try? FileManager.default.removeItem(at: directory)
        }
        try PropertyListSerialization.data(fromPropertyList: [
            "CFBundleIdentifier": id, "CFBundleShortVersionString": "1.0", "CFBundleExecutable": "Fixture"
        ], format: .binary, options: 0).write(to: plist)
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.currentDirectoryURL = directory
        zip.environment = ["PATH": "/usr/bin:/bin"]
        zip.arguments = ["-q", package.path, entry]
        try zip.run()
        zip.waitUntilExit()
        XCTAssertEqual(zip.terminationStatus, 0)
        XCTAssertTrue(mhyPaths.contains(package))
        let info = try await mhyDownloads.readIPA(package)
        XCTAssertEqual(info.id, id)
        await library.refreshPackages()
        XCTAssertEqual(library.games[index].pendingIPA, package)
        XCTAssertEqual(library.games[index].button, "安装游戏")
        var options = mhyAcquisition(game: library.games[index].game)
        XCTAssertTrue(library.canBegin(index, options: options))
        options.version = "2.0"
        XCTAssertNil(library.localPackage(index, options: options))
        XCTAssertFalse(library.canBegin(index, options: options), "No matching local package and no selected account")
        options.version = "1.0"
        XCTAssertEqual(library.localPackage(index, options: options), package)
        options.region = "jp"
        XCTAssertNil(library.localPackage(index, options: options))
        XCTAssertFalse(library.busy)
        XCTAssertNil(library.games[index].installed)

        let target = directory.appendingPathComponent("fixture.ipa")
        try FileManager.default.moveItem(at: package, to: target)
        try FileManager.default.createSymbolicLink(at: package, withDestinationURL: target)
        await library.refreshPackages()
        XCTAssertNil(library.games[index].pendingIPA, "Do not follow links in the package directory")
    }

    @MainActor
    func testRender() async throws {
        let root = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath()
        let out = try XCTUnwrap(Self.renderDirectory)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: false)
        func snap<V: View>(_ name: String, _ view: V) throws {
            let renderer = ImageRenderer(content: view.environment(\.colorScheme, .dark))
            let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
            func color(_ x: Int, _ y: Int) throws -> NSColor {
                try XCTUnwrap(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
            }
            func isGold(_ x: Int, _ y: Int) throws -> Bool {
                let pixel = try color(x, y)
                return pixel.redComponent > 0.9 && pixel.greenComponent > 0.7 && pixel.blueComponent < 0.55
            }
            func checkSelectedTile(top: Int) throws {
                // The visible tile includes the selection ring and fills the 48pt slot.
                for (x, y) in [(16, top + 24), (63, top + 24), (40, top), (40, top + 47)] {
                    XCTAssertTrue(try isGold(x, y), "\(name) icon edge (\(x), \(y))")
                }
                for (x, y) in [(15, top + 24), (64, top + 24), (40, top - 1), (40, top + 48), (16, top)] {
                    XCTAssertFalse(try isGold(x, y), "\(name) outside rounded icon (\(x), \(y))")
                }
            }
            if name == "compact" || name == "wide" {
                let w = bitmap.pixelsWide, h = bitmap.pixelsHigh
                XCTAssertTrue(try isGold(w - 218, h - 61), name)
                XCTAssertFalse(try isGold(w - 218, h - 60), name)
                try checkSelectedTile(top: h - 469 + 64 * 4)
                // A fixed background would leave black bars in the wider window.
                for x in [90, w - 10] {
                    let edge = try color(x, h / 2)
                    XCTAssertGreaterThan(max(edge.redComponent, edge.greenComponent, edge.blueComponent), 0.01, name)
                }
            }
            if name.hasPrefix("game") {
                // Official launch button ends at bottom 60 in the 1280×720 canvas (y=660, exclusive).
                XCTAssertTrue(try isGold(1060, 659), name)
                XCTAssertFalse(try isGold(1060, 660), name)
                let index = try XCTUnwrap(Int(name.dropFirst(4)))
                try checkSelectedTile(top: 251 + 64 * index)
                // No placeholder panel when the game has neither banners nor notices.
                let news = mhyGameInfo.all[index]
                var edges = [(30, 635)]
                if !news.posts.isEmpty || !news.banners.isEmpty { edges.append((270, 687)) }
                for (x, y) in edges {
                    let above = try color(x, y - 1)
                    XCTAssertGreaterThan(try color(x, y).greenComponent, above.greenComponent + 0.04, name)
                }
            }
            if ["game4", "expanded", "hub", "install"].contains(name) {
                // The rounded 48pt plate is a single solid gray, without a gradient or stroke.
                let plate = try color(24, 660).redComponent
                XCTAssertEqual(try color(55, 691).redComponent, plate, accuracy: 0.02, name)
                XCTAssertEqual(try color(40, 676).redComponent, plate, accuracy: 0.02, name)

                // Check the outer margins and both arms of the gap in the centered 20pt glyph.
                for offset in [-11, -1, 0, 10] {
                    XCTAssertEqual(try color(40 + offset, 670).redComponent, plate, accuracy: 0.02, name)
                    XCTAssertEqual(try color(34, 676 + offset).redComponent, plate, accuracy: 0.02, name)
                }
                let gap = try color(40, 676).redComponent
                for (x, y) in [(34, 670), (46, 670), (34, 682), (46, 682)] {
                    let fill = try color(x, y).redComponent
                    XCTAssertEqual(try isGold(x, y), name == "hub", name)
                    XCTAssertGreaterThan(fill, gap + 0.3, name)
                }
            }
            if ["game4", "expanded", "install", "hub"].contains(name) {
                // The actual brand button must show a white glyph, not the colored Dock tile.
                let scale = bitmap.pixelsWide / 1280
                var white = 0, colored = 0
                for y in (45 * scale)..<(101 * scale) {
                    for x in (16 * scale)..<(64 * scale) {
                        let pixel = try XCTUnwrap(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                        let low = min(pixel.redComponent, pixel.greenComponent, pixel.blueComponent)
                        let high = max(pixel.redComponent, pixel.greenComponent, pixel.blueComponent)
                        if low > 0.91 { white += 1 }
                        if high > 0.55, high - low > 0.17 { colored += 1 }
                    }
                }
                XCTAssertTrue((200...750).contains(white / max(1, scale * scale)), name)
                XCTAssertEqual(colored, 0, name)
            }
            let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            try data.write(to: out.appendingPathComponent(name + ".png"))
        }
        let account = mhyAccount()
        XCTAssertNil(account.error)
        let expected = root.appendingPathComponent("Library/Application Support/miHoyoLauncher", isDirectory: true)
        XCTAssertEqual(mhyPaths.root.path, expected.path)
        for (directory, suffix) in [(mhyPaths.original, "Downloads/original"), (mhyPaths.dump, "Downloads/dump"),
                                    (mhyPaths.applications, "Applications"), (mhyPaths.playCover, "PlayCover")] {
            XCTAssertEqual(directory.path, expected.appendingPathComponent(suffix).path)
            XCTAssertTrue(mhyPaths.contains(directory))
        }
        XCTAssertFalse(mhyPaths.contains(out, allowMissing: true))
        XCTAssertFalse(mhyPaths.contains(mhyPaths.dump.appendingPathComponent("../other.ipa"), allowMissing: true))
        XCTAssertFalse(mhyPaths.contains(try XCTUnwrap(URL(string: "https://example.invalid" + expected.path(percentEncoded: true))), allowMissing: true))
        let link = mhyPaths.downloads.appendingPathComponent("test-link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: out)
        XCTAssertFalse(mhyPaths.contains(link.appendingPathComponent("outside.ipa"), allowMissing: true))
        try FileManager.default.removeItem(at: link)
        account.preferences = mhyPreferences()
        let library = mhyLibrary(account: account)
        for index in games.indices {
            account.preferences.game = index
            try snap("game\(index)", mhyLauncher(library: library, loadOnlineMedia: false))
        }
        account.preferences.expanded = true
        try snap("expanded", mhyLauncher(library: library, loadOnlineMedia: false))
        account.preferences.expanded = false
        let stages: [(String, String, mhyTransfer?)] = [
            ("waiting", "等待任务同步", nil),
            ("unknown", "下载中", .init(received: 8433123456, total: nil, speed: 21548926)),
            ("download", "下载中", .init(received: 8433123456, total: 12785432100, speed: 21548926)),
            ("install", "安装中", nil)
        ]
        // Drive the real launcher branch, including the sidebar, settings and active-game routing.
        account.preferences.game = 4
        let home = mhyLauncher(library: library, loadOnlineMedia: false)
        try snap("compact", home.frame(width: 900, height: 600))
        try snap("wide", home.frame(width: 1500, height: 660))
        try snap("compactHub", mhyLauncher(library: library, showingHub: true, loadOnlineMedia: false)
            .frame(width: 900, height: 600))
        let active = mhyLibrary(account: account)
        active.report(4, "等待下载进度", at: .now - .seconds(43))
        try snap("stalled", mhyLauncher(library: active, loadOnlineMedia: false))
        for (name, stage, transfer) in stages {
            active.report(4, stage, transfer)
            try snap(name, mhyLauncher(library: active, loadOnlineMedia: false))
        }
        account.preferences.game = 2
        try snap("otherTask", mhyLauncher(library: active, loadOnlineMedia: false))
        try snap("hub", mhyLauncher(library: library, showingHub: true, loadOnlineMedia: false))
        try snap("hubTask", mhyLauncher(library: active, showingHub: true, loadOnlineMedia: false))
        try snap("settings", mhyPreferencesView(library: library, account: account))
        try snap("directories", mhyPreferencesView(library: library, account: account, page: .downloads))
        try snap("get", mhyAcquireView(index: 2, library: library, account: account))
        let plist = try PropertyListSerialization.data(fromPropertyList: [
            "CFBundleIdentifier": "org.example.Game", "CFBundleShortVersionString": "1.0", "CFBundleExecutable": "Game"
        ], format: .binary, options: 0)
        var installed = library.games[2]
        installed.installed = mhyInstalledGame(info: try mhyAppInfo(data: plist), url: out)
        try snap("progress", VStack(spacing: 12) {
            mhyGameAction(state: library.games[2], animated: false) {}
            mhyGameAction(state: installed, animated: false) {}
            mhyProgress(title: "准备下载", transfer: nil, animated: false)
            mhyProgress(title: "下载中", transfer: mhyTransfer(received: 8433123456, total: nil, speed: 21548926), animated: false)
            mhyProgress(title: "下载中", transfer: mhyTransfer(received: 8433123456, total: 12785432100, speed: 21548926), animated: false)
            mhyProgress(title: "保存中", transfer: mhyTransfer(received: 13331000122, total: 13331000122, speed: nil), animated: false)
        }.frame(width: 252).foregroundStyle(.white).padding().background(Color.gray))
    }
}
