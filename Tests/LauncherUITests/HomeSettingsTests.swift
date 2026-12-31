import SwiftUI
import XCTest
@testable import mhy

final class HomeSettingsTests: XCTestCase {
    func testLegacySettingsKeepExistingValuesAndLoadHomeDefaults() throws {
        let old = try PropertyListSerialization.data(fromPropertyList: [
            "accounts": [], "game": 4, "expanded": true, "interval": 8.0,
            "backgrounds": ["sample": "old.webp"], "animated": false
        ], format: .binary, options: 0)
        let decoder = PropertyListDecoder()
        var settings = try decoder.decode(mhyPreferences.self, from: old)
        XCTAssertEqual(settings.home.mode, .preferred)
        XCTAssertEqual(settings.home.noticeCount, 2)
        XCTAssertEqual(settings.home.backgroundInterval, 30)
        XCTAssertTrue(settings.home.showBanners && settings.home.showNotices)
        settings.home.mode = .still
        settings.home.backgroundInterval = 45
        settings.home.showBanners = false
        settings.home.showNotices = false
        settings.home.noticeCount = 3
        let saved = try decoder.decode(mhyPreferences.self, from: PropertyListEncoder().encode(settings))
        XCTAssertEqual(saved.game, 4)
        XCTAssertTrue(saved.expanded)
        XCTAssertEqual(saved.backgrounds["sample"], "old.webp")
        XCTAssertEqual(saved.interval, 8)
        XCTAssertEqual(saved.home, settings.home)
    }

    func testVideoPriorityAndStillFallback() throws {
        let root = "https://launcher-webstatic.mihoyo.com/"
        let still = try XCTUnwrap(mhyScene(poster: root + "a.webp"))
        let other = try XCTUnwrap(mhyScene(poster: root + "b.webp"))
        let movie = try XCTUnwrap(mhyScene(poster: root + "z.webp", video: root + "z.webm"))
        let scenes = [still, movie, other]
        XCTAssertEqual(mhyScene.playlist(scenes, mode: .preferred), [movie, still, other])
        XCTAssertEqual(mhyScene.playlist(scenes, mode: .dynamic), [movie])
        XCTAssertEqual(mhyScene.playlist([still, other], mode: .dynamic), [still])
        XCTAssertEqual(mhyScene.playlist(scenes, mode: .still), scenes)
        XCTAssertTrue(mhyScene.playlist([], mode: .dynamic).isEmpty)
    }

    @MainActor
    func testEmptyFeedUsesOnlyTheOfficialThumbnailUntilBannersArrive() throws {
        let data = Data(#"""
        {"id":"sample","display":{
          "thumbnail":{"url":"https://launcher-webstatic.mihoyo.com/card.png","link":""},
          "background":{"url":"https://launcher-webstatic.mihoyo.com/background.webp"}},
          "reservation":{"link":"https://example.invalid/reserve"}}
        """#.utf8)
        let game = try JSONDecoder().decode(mhyMedia.CatalogGame.self, from: data)
        let promotion = try XCTUnwrap(game.promotion)
        XCTAssertEqual(promotion.link, "https://example.invalid/reserve")
        let empty = mhyGameInfo(intro: "", posts: [], banners: [])
        let bannerOnly = mhyGameInfo(intro: "", posts: [], banners: [.init(name: "banner0_0", link: "")])
        func panel(_ info: mhyGameInfo, banners: Bool = true, notices: Bool = true) -> mhyNewsPanel {
            mhyNewsPanel(info: info, game: 0, interval: 5,
                         settings: .init(showBanners: banners, showNotices: notices),
                         images: [:], animated: false, promotion: promotion)
        }
        XCTAssertEqual(panel(empty).previewURL?.lastPathComponent, "card.png")
        XCTAssertEqual(panel(empty, notices: false).previewURL?.lastPathComponent, "card.png")
        XCTAssertNil(panel(empty, banners: false).previewURL)
        XCTAssertNil(panel(bannerOnly).previewURL)
        let view = NSHostingView(rootView: panel(bannerOnly).buttonStyle(.plain))
        XCTAssertEqual(view.fittingSize.height, 156, accuracy: 1)
    }

    @MainActor
    func testIndependentBannerAndNoticeLayout() throws {
        let info = try XCTUnwrap(mhyGameInfo.all.first { $0.posts.count >= 4 && !$0.banners.isEmpty })
        func height(_ banner: Bool, _ notices: Bool, _ count: Int = 2) -> CGFloat {
            let home = mhyHomeSettings(showBanners: banner, showNotices: notices, noticeCount: count)
            let panel = mhyNewsPanel(info: info, game: 0, interval: 5, settings: home, images: [:], animated: false)
            return NSHostingView(rootView: panel.buttonStyle(.plain)).fittingSize.height
        }
        let banner = height(true, false)
        let two = height(false, true)
        XCTAssertEqual(height(false, false), 0)
        XCTAssertEqual(banner, 156, accuracy: 1)
        XCTAssertGreaterThan(two, height(false, true, 1))
        XCTAssertGreaterThan(height(false, true, 4), two)
        XCTAssertEqual(height(true, true), banner + two + 10, accuracy: 1)
    }
}
