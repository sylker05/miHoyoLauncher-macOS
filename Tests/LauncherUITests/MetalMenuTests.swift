import Foundation
import XCTest
@testable import mhyPlayCore
import mhyStorage

extension LocalRenderTests {
    func testBundledRuntimeHasNoMappingEditorOrKeyboardMonitor() throws {
        let framework = try mhyPlayTools.bundledFramework()
        let window = framework.appendingPathComponent("PlugIns/AKInterface.bundle/Contents/MacOS/AKInterface")
        for image in [framework.appendingPathComponent("PlayTools"), window] {
            let data = try Data(contentsOf: image)
            for symbol in ["Keymapping", "keymapping", "noKMOnInput", "EditorController", "ActionDispatcher",
                           "initWithRootMenuHook:", "switchEditorMode:", "nextKeymap:", "setupKeyboard:", "UserPluginLoader"] {
                XCTAssertNil(data.range(of: Data(symbol.utf8)), "\(symbol) remains in \(image.lastPathComponent)")
            }
        }
        let component = try Data(contentsOf: window)
        for name in ["MHYMetalMenu", "MHY_LAUNCH_WINDOW_MODE", "MHY_PLAYTOOLS_ROOT", "setupMouseButton", "setupScrollWheel"] {
            XCTAssertNotNil(component.range(of: Data(name.utf8)), name)
        }
    }

    #if arch(arm64)
    func testBundledWindowComponentLocalizesMetalMenu() throws {
        try mhyPaths.prepare()
        let fm = FileManager.default
        let framework = try mhyPlayTools.bundledFramework()
        let root = mhyPaths.root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let contents = root.appendingPathComponent("Fixture.app/Contents", isDirectory: true)
        let executable = contents.appendingPathComponent("MacOS/Fixture")
        try mhyPaths.create(executable.deletingLastPathComponent())
        defer { try? fm.removeItem(at: root) }
        try fm.copyItem(at: framework.appendingPathComponent("PlugIns"), to: contents.appendingPathComponent("PlugIns"))
        try PropertyListSerialization.data(fromPropertyList: [
            "CFBundleIdentifier": "org.example.metalmenu-" + UUID().uuidString,
            "CFBundleExecutable": "Fixture", "CFBundlePackageType": "APPL"
        ], format: .binary, options: 0).write(to: contents.appendingPathComponent("Info.plist"))
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/MetalMenuApp.swift")
        let compiler = Process()
        compiler.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        compiler.arguments = ["--sdk", "macosx", "swiftc", source.path, "-o", executable.path]
        try compiler.run()
        compiler.waitUntilExit()
        guard compiler.terminationStatus == 0 else { return XCTFail("Could not compile the Metal fixture") }
        let app = Process()
        app.executableURL = executable
        app.currentDirectoryURL = root
        app.environment = ["HOME": root.path, "CFFIXED_USER_HOME": root.path, "PATH": "/usr/bin:/bin",
                           "MHY_PLAYTOOLS_ROOT": root.appendingPathComponent("PlayTools").path, "MTL_HUD_ENABLED": "1"]
        app.arguments = ["-AppleLanguages", "(zh-Hans)"]
        try app.run()
        app.waitUntilExit()
        if app.terminationStatus == 77 { throw XCTSkip("Metal is not available in the test session") }
        XCTAssertEqual(app.terminationStatus, 0)
    }
    #endif
}
