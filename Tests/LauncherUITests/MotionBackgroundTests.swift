import AppKit
import WebKit
import XCTest
import mhyStorage
@testable import mhy

final class MotionBackgroundTests: XCTestCase {
    private let cdn = "https://launcher-webstatic.mihoyo.com/launcher-public/"

    private func response(game: String) -> Data {
        Data("""
        {"retcode":0,"data":{"game_info_list":[
           {"game":{"id":"other"},"backgrounds":[{"background":{"url":"\(cdn)other.webp"}}]},
           {"game":{"id":"\(game)"},"backgrounds":[
             {"background":{"url":"\(cdn)z.webp"},"video":{"url":"\(cdn)motion.webm","size":0},
              "theme":{"url":"\(cdn)theme.webp"},"icon":{"url":"\(cdn)icon.png"}},
             {"background":{"url":"\(cdn)a.webp"},"video":{"url":""}},
             {"background":{"url":"\(cdn)z.webp"}},
             {"background":{"url":"\(cdn)b.png"},"video":{"url":"https://example.invalid/b.webm"}},
             {"background":{"url":"file:///tmp/custom.webp"}}, {"video":{"url":"\(cdn)orphan.webm"}}
           ]}
        ]}}
        """.utf8)
    }

    func testOfficialCatalogKeepsVideosPairedAndExcludesOtherGamesAndThemes() throws {
        let data = response(game: "test")
        let scenes = mhyScene.list(in: data, game: "test")
        XCTAssertEqual(scenes.map(\.name), ["z.webp", "a.webp", "b.png"])
        XCTAssertEqual(scenes.map { $0.video?.lastPathComponent }, ["motion.webm", nil, nil])
        XCTAssertTrue(mhyScene.list(in: data, game: "unknown").isEmpty)
        XCTAssertTrue(mhyScene.list(in: Data(), game: "test").isEmpty)
    }

    func testMediaAllowlistKeepsMoviesAndPostersSeparate() {
        XCTAssertNotNil(mhyMediaSource.image(cdn + "poster.webp"))
        XCTAssertNotNil(mhyMediaSource.movie(cdn + "loop.webm"))
        XCTAssertNil(mhyMediaSource.image(cdn + "loop.webm"))
        XCTAssertNil(mhyMediaSource.movie(cdn + "poster.png"))
        XCTAssertNil(mhyMediaSource.movie("file:///tmp/custom.webm"))
        XCTAssertNil(mhyMediaSource.movie("http://launcher-webstatic.mihoyo.com/clip.webm"))
        XCTAssertNil(mhyMediaSource.image("https://launcher-webstatic.mihoyo.com.example.invalid/poster.png"))
        XCTAssertNil(mhyMediaSource.image(cdn + ".hidden.webp"))
    }

    @MainActor
    func testNoticePostsDecodeWithoutAnyBanners() throws {
        let data = Data("""
        {"data":{"content":{"banners":[],"posts":[{"id":"42","title":"版本公告","type":"POST_TYPE_ANNOUNCE",
         "date":"01/01","link":"https://example.invalid/news"}]}}}
        """.utf8)
        let content = try JSONDecoder().decode(mhyMedia.Content.self, from: data).data.content
        XCTAssertEqual(content.posts.first?.type, "POST_TYPE_ANNOUNCE")
        XCTAssertEqual(content.posts.first?.title, "版本公告")
        XCTAssertTrue(content.banners.isEmpty)
    }

    private func isolatedHome() throws {
        let home = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath()
        let temporary = URL(fileURLWithPath: "/private/tmp", isDirectory: true).resolvingSymlinksInPath()
        try XCTSkipUnless(home.lastPathComponent.hasPrefix("launcher-ui.") && home.deletingLastPathComponent().path == temporary.path)
    }

    @MainActor
    func testOfflineSelectionIgnoresLooseFilesAndUsesOnlyCachedCatalog() throws {
        try isolatedHome()
        let visual = mhyVisual(id: UUID().uuidString)
        let account = mhyAccount(), media = mhyMedia(catalog: [visual, mhyVisual(id: UUID().uuidString)])
        account.preferences = mhyPreferences()
        let folder = visual.backgroundDirectory
        try mhyPaths.create(folder)
        let source = try XCTUnwrap(Bundle.module.url(forResource: "background0", withExtension: "png"))
        for name in ["custom.png", "b.png"] {
            try FileManager.default.copyItem(at: source, to: folder.appendingPathComponent(name))
        }
        media.select(game: 0, account: account)
        XCTAssertNil(media.background)
        visual.saveCatalog(response(game: visual.id))
        media.select(game: 0, account: account)
        XCTAssertEqual(media.background?.scene.name, "b.png")
        XCTAssertNil(media.background?.scene.video)
        XCTAssertEqual(account.preferences.backgrounds[visual.id], "b.png")
        for name in ["z.webp", "a.webp"] {
            try FileManager.default.copyItem(at: source, to: folder.appendingPathComponent(name))
        }
        account.preferences.home.showNotices = false
        account.preferences.home.showBanners = false
        media.select(game: 0, account: account)
        XCTAssertEqual(media.available.count, 3)
        XCTAssertEqual(media.background?.scene.name, "z.webp")
        media.advance(account: account)
        XCTAssertEqual(media.background?.scene.name, "a.webp")
        XCTAssertNil(media.background?.scene.video)
        media.advance(account: account)
        XCTAssertEqual(media.background?.scene.name, "b.png")
        media.advance(account: account)
        XCTAssertEqual(media.background?.scene.name, "z.webp")
        account.preferences.home.mode = .dynamic
        media.select(game: 0, account: account)
        XCTAssertEqual(media.available.map(\.name), ["z.webp"])
        account.preferences.home.mode = .still
        media.select(game: 0, account: account)
        XCTAssertEqual(media.available.count, 3)
        media.select(game: 1, account: account)
        XCTAssertNil(media.background)
    }

    func testAnimatedWebPDecodesOnDemandAndLoops() async throws {
        // Two synthetic 8 × 4 solid frames (red, blue), 200 ms each.
        let data = try XCTUnwrap(Data(base64Encoded: "UklGRoQAAABXRUJQVlA4WAoAAAACAAAABwAAAwAAQU5JTQYAAAD/////AABBTk1GKAAAAAAAAAAAAAcAAAMAAMgAAAJWUDhMDwAAAC8HwAAABxDlj/4HIqL/AQBBTk1GKAAAAAAAAAAAAAcAAAMAAMgAAABWUDhMDwAAAC8HwAAABxDR/v4HIqL/AQA="))
        let decoder = try XCTUnwrap(mhyWebPSequence(data: data))
        let first = await decoder.next()
        let second = await decoder.next()
        let wrapped = await decoder.next()
        XCTAssertEqual(first?.delay, .milliseconds(200))
        XCTAssertEqual(second?.delay, .milliseconds(200))
        let a = try XCTUnwrap(first?.image.dataProvider?.data) as Data
        let b = try XCTUnwrap(second?.image.dataProvider?.data) as Data
        let c = try XCTUnwrap(wrapped?.image.dataProvider?.data) as Data
        XCTAssertNotEqual(a, b)
        XCTAssertEqual(c, a)
        XCTAssertNil(mhyWebPSequence(data: Data()))
    }

    private final class TestWindow: NSWindow {
        override var occlusionState: NSWindow.OcclusionState { .visible }
    }

    @MainActor
    func testCachedWebMShowsFirstFrameAndStopsForStaticScene() async throws {
        try isolatedHome()
        _ = NSApplication.shared
        let folder = mhyPaths.media.appendingPathComponent("movie-test", isDirectory: true)
        try mhyPaths.create(folder)
        let url = try XCTUnwrap(mhyMediaSource.movie(cdn + "motion.webm"))
        let file = folder.appendingPathComponent(url.lastPathComponent)
        let missing = await mhyMediaSource.cachedMovie(url, in: folder, online: false)
        XCTAssertNil(missing)
        // Synthetic 64x36 blue VP9 clip, three frames, no audio.
        let data = try XCTUnwrap(Data(base64Encoded: "GkXfo59ChoEBQveBAULygQRC84EIQoKEd2VibUKHgQJChYECGFOAZwH/////////EU2bdKtNu4tTq4QVSalmU6yBoU27i1OrhBZUrmtTrIG7TbuMU6uEElTDZ1OsggEI7AEAAAAAAABoAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAVSalmlSrXsYMPQkBNgIRMYXZmV0GETGF2ZhZUrmvIrgEAAAAAAAA/14EBc8WIAAAAAAAAAAGcgQAitZyDdW5kiIEAhoVWX1ZQOYOBASPjg4QT3kNV4JCwgUC6gSSagQJVsIRVuYEBElTDZ7Bzc61jwItjxYgAAAAAAAAAAWfInEWjh0VOQ09ERVJEh49MYXZjIGxpYnZweC12cDkfQ7Z13OeBAKOtgQAAgIJJg0IAA/ACNgA4JBwYSgAAMGAAABO///lRAAAj////tiB/////V7AAo5OBAU0AhgBAkpwAUAAAAyAAAFRwo5OBApsAhgBAkpwATuAAAyAAAFRw"))
        try data.write(to: file)
        let cached = await mhyMediaSource.cachedMovie(url, in: folder, online: false)
        XCTAssertEqual(cached, file)
        let rect = NSRect(x: 0, y: 0, width: 128, height: 72)
        let view = mhyMotionBackground.MovieView(frame: rect)
        let window = TestWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = view
        window.ignoresMouseEvents = true
        window.alphaValue = 0
        window.orderBack(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        let poster = folder.appendingPathComponent("test.webp")
        view.source = .init(poster: poster, video: url, online: false)
        let deadline = ContinuousClock.now + .seconds(12)
        while view.subviews.first?.alphaValue != 1 && .now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        let web = try XCTUnwrap(view.subviews.first as? WKWebView)
        XCTAssertEqual(web.alphaValue, 1)
        let playing = try await web.evaluateJavaScript("const v=document.querySelector('video'); v.muted && v.loop && !v.paused && v.videoWidth===64")
        XCTAssertEqual(playing as? Bool, true)
        view.source = .init(poster: poster, video: nil, online: false)
        XCTAssertTrue(view.subviews.isEmpty)
    }
}
