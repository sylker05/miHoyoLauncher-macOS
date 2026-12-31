import AppKit
import XCTest
@testable import mhy

final class DockIconTests: XCTestCase {
    @MainActor
    func testLauncherArtFitsDockWithoutResizingOriginal() async throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "launcher", withExtension: "png"))
        let image = try XCTUnwrap(NSImage(contentsOf: url))
        let icon = mhyDockIcon.make(from: image)
        let pixels = NSBitmapImageRep(cgImage: try XCTUnwrap(icon.cgImage(forProposedRect: nil, context: nil, hints: nil)))
        XCTAssertEqual(image.representations.first?.pixelsWide, 256)
        XCTAssertEqual(image.representations.first?.pixelsHigh, 256)
        XCTAssertEqual(pixels.pixelsWide, 342)
        XCTAssertEqual(pixels.pixelsHigh, 342)
        let row = (0..<pixels.pixelsWide).filter {
            (pixels.colorAt(x: $0, y: pixels.pixelsHigh / 2)?.alphaComponent ?? 0) > 0.5
        }
        XCTAssertEqual(row.first, 43)
        XCTAssertEqual(row.last, 298)
    }

    @MainActor
    func testCenteredPaddingPreservesAspectRatioAndAlpha() async throws {
        let source = NSImage(size: NSSize(width: 160, height: 80), flipped: false) { rect in
            NSColor(white: 1, alpha: 0.5).setFill()
            NSBezierPath(rect: rect).fill()
            return true
        }
        let icon = mhyDockIcon.make(from: source)
        let pixels = NSBitmapImageRep(cgImage: try XCTUnwrap(icon.cgImage(forProposedRect: nil, context: nil, hints: nil)))
        XCTAssertEqual(pixels.pixelsWide, pixels.pixelsHigh)

        // A 2:1 image occupies roughly the middle 75% horizontally and 37.5% vertically.
        func alpha(_ x: Int, _ y: Int) throws -> CGFloat {
            try XCTUnwrap(pixels.colorAt(x: x * pixels.pixelsWide / 100, y: y * pixels.pixelsHigh / 100)).alphaComponent
        }
        for (x, y) in [(11, 50), (89, 50), (50, 30), (50, 70)] {
            XCTAssertEqual(try alpha(x, y), 0)
        }
        for (x, y) in [(14, 50), (86, 50), (50, 33), (50, 67), (50, 50)] {
            XCTAssertEqual(try alpha(x, y), 0.5, accuracy: 0.01)
        }
    }
}
