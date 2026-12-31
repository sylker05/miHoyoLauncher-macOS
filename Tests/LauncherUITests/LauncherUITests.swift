import AppKit
import SwiftUI
import XCTest
@testable import mhy

final class LauncherUITests: XCTestCase {
    func testPrimaryActionFollowsLocalPackageAndActivity() {
        var state = mhyGameState(game: mhyGame("示例", 1))
        XCTAssertEqual(state.button, "获取游戏")
        XCTAssertTrue(state.offersDownload)
        state.pendingIPA = URL(fileURLWithPath: "/example.ipa")
        XCTAssertEqual(state.button, "安装游戏")
        XCTAssertFalse(state.offersDownload)
        state.task = .init("检查 IPA")
        XCTAssertEqual(state.button, "检查 IPA")
        XCTAssertFalse(state.offersDownload)
        state.task = nil
        XCTAssertEqual(state.button, "安装游戏")
    }

    func testUnknownTotalsNeverClaimAPercentage() {
        var state = mhyGameState(game: mhyGame("示例", 1))
        for total: Int64? in [nil, 0, -1] {
            let transfer = mhyTransfer(received: 1_048_576, total: total, speed: .infinity)
            state.task = .init("下载中", transfer: transfer)
            XCTAssertNil(transfer.fraction)
            XCTAssertFalse(state.button.contains("%"))
            XCTAssertFalse(transfer.detail.contains("/s"))
            XCTAssertTrue(transfer.detail.contains("MB"))
        }
    }

    func testQuietIntervalSurvivesPollingAndResetsOnBytesOrPhase() {
        let start = ContinuousClock.now
        let later = start + .seconds(30)
        let waiting = mhyTaskProgress("等待下载进度", at: start)
        XCTAssertEqual(waiting.waitMessage(at: start + .seconds(29)), "已等待 00:29")
        let poll = mhyTaskProgress("等待下载进度", previous: waiting, at: later)
        XCTAssertEqual(poll.waitMessage(at: later), "00:30 未收到新进度")
        let first = mhyTaskProgress("下载中", transfer: .init(received: 3, total: 10, speed: 2), previous: poll, at: later)
        XCTAssertNil(first.waitMessage(at: later))
        let idle = mhyTaskProgress("下载中", transfer: .init(received: 3, total: 10, speed: 0), previous: first, at: later + .seconds(65))
        XCTAssertEqual(idle.waitMessage(at: later + .seconds(65)), "01:05 未收到新进度")
        let resumed = mhyTaskProgress("下载中", transfer: .init(received: 4, total: 10, speed: 1), previous: idle, at: later + .seconds(66))
        XCTAssertNil(resumed.waitMessage(at: later + .seconds(66)))
        XCTAssertNil(mhyTaskProgress("安装中", at: start).waitMessage(at: later))
    }

    func testDeterminateProgressClampsAndDisplaysSpeed() {
        var state = mhyGameState(game: mhyGame("示例", 1))
        for (bytes, expected) in [(-1, 0.0), (0, 0.0), (25, 0.25), (100, 1.0), (125, 1.0)] {
            let transfer = mhyTransfer(received: Int64(bytes), total: 100, speed: 1_048_576)
            state.task = .init("下载中", transfer: transfer)
            XCTAssertEqual(transfer.fraction, expected)
            XCTAssertTrue(state.button.contains("\(Int(expected * 100))%"))
            XCTAssertTrue(transfer.detail.contains("MB/s"))
        }
    }

    func testPercentageAndRateForEachStage() {
        let transfer = mhyTransfer(received: 29, total: 100, speed: 2_097_152)
        XCTAssertEqual(transfer.percent, "29%")
        XCTAssertEqual(transfer.rate, "2.0 MB/s")
        XCTAssertNil(mhyTransfer(received: 5, total: 0, speed: 0).percent)
        XCTAssertNil(mhyTransfer(received: 5, total: 10, speed: .nan).rate)
        XCTAssertEqual(mhyTransfer(received: 9999, total: 10000, speed: nil).percent, "99%")
        XCTAssertEqual(mhyTransfer(received: 101, total: 100, speed: nil).percent, "100%")
    }

    func testBackdropRotationFollowsCurrentCatalogAndWrapsWithoutStaleFiles() throws {
        let a = try XCTUnwrap(mhyScene(poster: "https://launcher-webstatic.mihoyo.com/z.webp"))
        let b = try XCTUnwrap(mhyScene(poster: "https://launcher-webstatic.mihoyo.com/a.webp"))
        let scenes = [a, b]
        XCTAssertEqual(mhyScene.rotation(scenes, after: nil), scenes)
        XCTAssertEqual(mhyScene.rotation(scenes, after: "bundled"), scenes)
        XCTAssertEqual(mhyScene.rotation(scenes, after: "retired.webp"), scenes)
        XCTAssertEqual(mhyScene.rotation(scenes, after: a.name), [b, a])
        XCTAssertEqual(mhyScene.rotation(scenes, after: b.name), scenes)
        XCTAssertEqual(mhyScene.rotation([a], after: a.name), [a])
        XCTAssertTrue(mhyScene.rotation([], after: b.name).isEmpty)
    }

    @MainActor
    func testGameButtonAndAllTransferStagesOccupySameSlot() async throws {
        var state = mhyGameState(game: mhyGame("示例", 1))
        let stages: [(String?, mhyTransfer?)] = [
            (nil, nil), ("准备下载", nil),
            ("下载中", .init(received: 1, total: nil, speed: nil)),
            ("下载中", .init(received: 29, total: 100, speed: 2_097_152)),
            ("保存中", .init(received: 10, total: 10, speed: nil)), ("安装中", nil)
        ]
        for (activity, transfer) in stages {
            state.task = activity.map { mhyTaskProgress($0, transfer: transfer) }
            let view = mhyGameAction(state: state, animated: false) {}
            let renderer = ImageRenderer(content: view.environment(\.colorScheme, .dark))
            let image = try XCTUnwrap(renderer.cgImage)
            XCTAssertEqual(image.width, 252, state.button)
            XCTAssertEqual(image.height, 64, state.button)
        }
    }

    @MainActor
    func testCircularCutoutsMatchButtonAndLaunchTrianglePointsRight() async throws {
        let info = try PropertyListSerialization.data(fromPropertyList: [
            "CFBundleIdentifier": "example.game", "CFBundleShortVersionString": "1.0", "CFBundleExecutable": "Example"
        ], format: .binary, options: 0)
        var state = mhyGameState(game: mhyGame("示例", 1))
        var downloadDiameter: Int?
        for button in ["获取游戏", "开始游戏", "运行中…"] {
            if button == "开始游戏" {
                state.installed = try .init(info: .init(data: info), url: URL(fileURLWithPath: "/Example.app"))
            }
            if button == "运行中…" { state.running = true }
            XCTAssertEqual(state.button, button)
            let view = mhyGameAction(state: state, animated: false) {}
            let renderer = ImageRenderer(content: view.environment(\.colorScheme, .dark))
            let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
            func pixel(_ x: Int, _ dy: Int = 0) throws -> NSColor {
                try XCTUnwrap(bitmap.colorAt(x: x, y: bitmap.pixelsHigh / 2 + dy)?.usingColorSpace(.sRGB))
            }
            // Locate the icon independently of font metrics, then sample across its middle.
            let left = try XCTUnwrap((0..<bitmap.pixelsWide / 2).first { try pixel($0).redComponent < 0.02 })
            let right = try XCTUnwrap((left..<(left + 25)).last { try pixel($0).redComponent < 0.02 })
            let mid = (left + right) / 2
            let diameter = right - left + 1
            XCTAssertEqual(Double(diameter), 23, accuracy: 2, state.button)
            if let downloadDiameter {
                XCTAssertEqual(diameter, downloadDiameter, accuracy: state.running ? 1 : 0, button)
            } else {
                downloadDiameter = diameter
            }
            let fill = try pixel(24)
            func checkFill(_ x: Int, _ dy: Int = 0) throws {
                let sample = try pixel(x, dy)
                XCTAssertEqual(sample.redComponent, fill.redComponent, accuracy: 0.01, button)
                XCTAssertEqual(sample.greenComponent, fill.greenComponent, accuracy: 0.01, button)
                XCTAssertEqual(sample.blueComponent, fill.blueComponent, accuracy: 0.01, button)
            }
            if state.running {
                XCTAssertEqual(bitmap.pixelsWide, 252)
                XCTAssertEqual(bitmap.pixelsHigh, 64)
                // Two vertical cutouts with a black divider, not a triangle or a solid square.
                let bars = try [(-5 ... -1), (1 ... 5)].map { range in
                    try XCTUnwrap(range.first { try pixel(mid + $0).redComponent > 0.99 })
                }
                for dy in [-3, 0, 3] {
                    XCTAssertLessThan(try pixel(mid, dy).redComponent, 0.1)
                    for dx in bars { try checkFill(mid + dx, dy) }
                }
                continue
            }
            try checkFill(mid)
            if state.showsStart {
                // The play triangle narrows from its left edge towards its right tip.
                func cutoutHeight(_ dx: Int) throws -> Int {
                    try (-7...7).filter { try pixel(mid + dx, $0).redComponent > 0.5 }.count
                }
                XCTAssertLessThan(try pixel(mid, -9).redComponent, 0.1)
                XCTAssertLessThan(try pixel(mid, 9).redComponent, 0.1)
                XCTAssertGreaterThan(try cutoutHeight(-2), try cutoutHeight(2))
            }
        }
    }

    @MainActor
    func testProgressFillTracksRenderedFraction() async throws {
        // Hold the label, units and speed constant. Compare the track against its own
        // empty/full renders so neither the theme colour nor the insets are hard-coded.
        func render(_ bytes: Int64) throws -> NSBitmapImageRep {
            let transfer = mhyTransfer(received: bytes, total: 100, speed: nil)
            let view = mhyProgress(title: "下载中", transfer: transfer, animated: false)
                .frame(width: 252).environment(\.colorScheme, .dark)
            let renderer = ImageRenderer(content: view)
            return NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
        }
        let empty = try render(0)
        let full = try render(100)
        let width = empty.pixelsWide
        let height = empty.pixelsHigh
        func changedPixels(_ image: NSBitmapImageRep, row: Int) -> Int {
            (0..<width).filter { image.colorAt(x: $0, y: row) != empty.colorAt(x: $0, y: row) }.count
        }
        let widths = (0..<height).map { changedPixels(full, row: $0) }
        let track = try XCTUnwrap(widths.max())
        let row = try XCTUnwrap(widths.firstIndex(of: track))
        XCTAssertGreaterThan(track, width / 2)
        let rows = widths.indices.filter { widths[$0] > width / 2 }
        XCTAssertEqual(Double(rows.count), 8, accuracy: 1)
        let center = try XCTUnwrap(rows.first) + rows.count / 2
        func blue(_ position: Double) throws -> CGFloat {
            let x = (width - track) / 2 + Int(Double(track) * position)
            let color = try XCTUnwrap(full.colorAt(x: x, y: center)?.usingColorSpace(.sRGB))
            return color.blueComponent
        }
        // Solid gold until 80%, then fade towards white at the end of the fill.
        XCTAssertEqual(try blue(0.1), try blue(0.78), accuracy: 0.03)
        XCTAssertGreaterThan(try blue(0.95) - blue(0.78), 0.35)
        for percent in [25, 50, 75] {
            let bar = try render(Int64(percent))
            XCTAssertEqual(bar.pixelsWide, width)
            XCTAssertEqual(bar.pixelsHigh, height)
            XCTAssertEqual(Double(changedPixels(bar, row: row)), Double(track * percent) / 100, accuracy: 3)
        }
    }

    func testAllGameSelectionsHaveOfflineArtworkAndNews() throws {
        let launcher = try XCTUnwrap(Bundle.module.url(forResource: "launcher", withExtension: "png"))
        let logo = try XCTUnwrap(NSImage(contentsOf: launcher))
        XCTAssertEqual(logo.representations.first?.pixelsWide, 256)
        XCTAssertEqual(logo.representations.first?.pixelsHigh, 256)
        XCTAssertEqual(mhyGameInfo.all.count, games.count)
        XCTAssertEqual(mhyVisual.catalog.count, games.count)
        for (index, info) in mhyGameInfo.all.enumerated() {
            let names = ["background\(index)", "icon\(index)", "logo\(index)"] + info.banners.map(\.name)
            for name in names {
                let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "png"), name)
                let image = try XCTUnwrap(NSImage(contentsOf: url), name)
                XCTAssertGreaterThan(image.size.width, 0, name)
                XCTAssertGreaterThan(image.size.height, 0, name)
            }
        }
    }
}
