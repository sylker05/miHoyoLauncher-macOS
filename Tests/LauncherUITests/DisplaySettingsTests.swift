import Foundation
import XCTest
import mhyPlayCore
@testable import mhy

extension LocalRenderTests {
    func testDisplayAspectRatioDefaultsAndPresetDimensions() throws {
        let id = "org.example.display-" + UUID().uuidString
        var settings = mhyPlaySettings(url: mhyRuntime.settingsURL(id), bundleID: id)
        let screen = CGSize(width: 1512, height: 945)
        var display = mhyDisplaySettings(settings)
        XCTAssertEqual(settings.windowMode, .normal)
        XCTAssertFalse(settings.launchNativeFullScreen)
        XCTAssertEqual(display.mode, 6)
        XCTAssertEqual(display.resizeMode, 0)
        XCTAssertEqual(display.aspect, 1)
        try display.apply(to: &settings, screen: screen)
        XCTAssertEqual(settings["resolution", -1], 6)
        XCTAssertEqual(settings["resizableAspectRatioType", -1], 0)
        XCTAssertEqual(settings["resizableAspectRatioWidth", -1], 0)
        XCTAssertEqual(settings["resizableAspectRatioHeight", -1], 0)
        XCTAssertEqual(settings["aspectRatio", -1], 1)

        // Explicit custom ratios must survive the change to free resizing.
        settings["resolution", -1] = 1
        settings["resizableAspectRatioType", -1] = 1
        settings["resizableAspectRatioWidth", -1] = 16
        settings["resizableAspectRatioHeight", -1] = 9
        display = mhyDisplaySettings(settings)
        XCTAssertEqual(display.mode, 1)
        XCTAssertEqual(display.resizeMode, 1)
        XCTAssertEqual(display.ratioWidth, 16)
        XCTAssertEqual(display.ratioHeight, 9)
        try display.apply(to: &settings, screen: screen)
        XCTAssertEqual(settings["windowWidth", 0], 1512)
        XCTAssertEqual(settings["windowHeight", 0], 945)

        // Preset columns are 4:3, 16:9 and 16:10, in PlayCover's plist order.
        for (mode, height, widths) in [(2, 1080, [1440, 1920, 1728]),
                                      (3, 1440, [1920, 2560, 2304]),
                                      (4, 2160, [2880, 3840, 3456])] {
            display.mode = mode
            for (aspect, width) in widths.enumerated() {
                display.aspect = aspect
                try display.apply(to: &settings, screen: screen)
                XCTAssertEqual(settings["aspectRatio", -1], aspect)
                XCTAssertEqual(settings["windowWidth", 0], width)
                XCTAssertEqual(settings["windowHeight", 0], height)
            }
        }
        settings["aspectRatio", 1] = 99
        XCTAssertEqual(mhyDisplaySettings(settings).aspect, 1)
    }

    func testDisplayAspectRatioSurvivesSaveAndResizableWindowChanges() throws {
        let id = "org.example.display-" + UUID().uuidString
        let url = mhyRuntime.settingsURL(id)
        defer { try? FileManager.default.removeItem(at: url) }
        var settings = mhyPlaySettings(url: url, bundleID: id)
        var display = mhyDisplaySettings(settings)
        display.mode = 3
        display.aspect = 2
        try display.apply(to: &settings, screen: .zero)
        try settings.save()

        var reopened = mhyPlaySettings(url: url, bundleID: id)
        try reopened.load()
        display = mhyDisplaySettings(reopened)
        XCTAssertEqual(display.mode, 3)
        XCTAssertEqual(display.aspect, 2)
        XCTAssertEqual(display.width, 2304)
        XCTAssertEqual(display.height, 1440)

        display.mode = 6
        display.ratioWidth = 21
        display.ratioHeight = 9
        for (type, width, height) in [(0, 0, 0), (2, 4, 3), (3, 16, 9), (4, 16, 10), (1, 21, 9)] {
            display.resizeMode = type
            try display.apply(to: &reopened, screen: .zero)
            XCTAssertEqual(reopened["resizableAspectRatioType", -1], type)
            XCTAssertEqual(reopened["resizableAspectRatioWidth", -1], width)
            XCTAssertEqual(reopened["resizableAspectRatioHeight", -1], height)
        }
        try reopened.save()
        try settings.load()
        display = mhyDisplaySettings(settings)
        XCTAssertEqual(display.aspect, 2)
        XCTAssertEqual(display.resizeMode, 1)
        XCTAssertEqual(display.ratioWidth, 21)
        XCTAssertEqual(display.ratioHeight, 9)
        display.ratioHeight = 0
        XCTAssertThrowsError(try display.apply(to: &settings, screen: .zero))
    }
}
