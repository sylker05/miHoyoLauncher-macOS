import SwiftUI
import XCTest
@testable import mhy

final class LoginGateTests: XCTestCase {
    @MainActor
    func testLoginGateViewRendersLauncherPanelSize() throws {
        let home = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath()
        try XCTSkipUnless(home.lastPathComponent.hasPrefix("launcher-ui."),
                          "Run tests with a fresh CFFIXED_USER_HOME launcher-ui.XXXXXX home")
        let view = mhyLoginGateView(account: mhyAccount()).environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: view)
        let image = try XCTUnwrap(renderer.cgImage)
        XCTAssertEqual(image.width, 480)
        XCTAssertEqual(image.height, 420)
        let bitmap = NSBitmapImageRep(cgImage: image)
        let corner = try XCTUnwrap(bitmap.colorAt(x: 2, y: bitmap.pixelsHigh - 3)?.usingColorSpace(.sRGB))
        XCTAssertLessThan(corner.redComponent, 0.35)
        XCTAssertLessThan(corner.greenComponent, 0.35)
        XCTAssertLessThan(corner.blueComponent, 0.4)
    }
}
