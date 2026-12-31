import CryptoKit
import Foundation
import MachO
import XCTest
@testable import mhyPlayCore
import mhyStorage
@testable import mhy

// Use the same fresh, isolated home as the off-screen tests. Never install a user's IPA.
extension LocalRenderTests {
    func tool(_ name: String, _ args: [String], in directory: URL) throws {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/" + name)
        task.currentDirectoryURL = directory
        task.arguments = args
        try task.run()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { throw mhyError("Fixture: \(name) failed: \(task.terminationStatus)") }
    }

    func testDeletingLocalIPAWhileSavingReexportsWithoutUsingOldFile() async throws {
        try mhyPaths.prepare()
        let fm = FileManager.default
        let root = mhyPaths.root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let app = root.appendingPathComponent("Payload/Example.app", isDirectory: true)
        let destination = mhyPaths.original.appendingPathComponent(UUID().uuidString + ".ipa")
        defer { try? fm.removeItem(at: root); try? fm.removeItem(at: destination) }
        try mhyPaths.create(app)
        let id = "org.example.save-" + UUID().uuidString
        let game = mhyGame("本地测试游戏", 90004, id)
        let metadata = ["CFBundleIdentifier": id, "CFBundleShortVersionString": "1.0", "CFBundleExecutable": "Example"]
        try PropertyListEncoder().encode(metadata).write(to: app.appendingPathComponent("Info.plist"))
        try tool("zip", ["-qr", "fixture.ipa", "Payload"], in: root)
        let fixture = try Data(contentsOf: root.appendingPathComponent("fixture.ipa"))
        var paths = [URL]()
        let result = try await mhyDownloads.saveOriginal(for: game, version: "1.0", to: destination) { temp in
            paths.append(temp)
            if paths.count == 1 {
                try Data().write(to: temp)
                let output = try FileHandle(forWritingTo: temp)
                defer { try? output.close() }
                try fm.removeItem(at: temp)
                try output.write(contentsOf: fixture)
            } else {
                try fixture.write(to: temp)
            }
        }
        XCTAssertEqual(result, destination)
        XCTAssertEqual(try Data(contentsOf: result), fixture)
        XCTAssertEqual(paths.count, 2)
        XCTAssertEqual(Set(paths).count, 2)
        XCTAssertTrue(paths.allSatisfy { !fm.fileExists(atPath: $0.path) })
    }

    #if arch(arm64)
    func testApprovedPluginExecutesOnlyWithMatchingApprovalInFixtureProcess() throws {
        try mhyPaths.prepare()
        let fm = FileManager.default
        let root = mhyPaths.root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let id = "org.example.plugin-" + UUID().uuidString
        let plugin = mhyDesktopPlugin(bundleID: id)
        let contents = root.appendingPathComponent("Fixture.app/Contents", isDirectory: true)
        let executable = contents.appendingPathComponent("MacOS/Fixture")
        let marker = root.appendingPathComponent("loaded")
        try mhyPaths.create(executable.deletingLastPathComponent())
        defer {
            for item in [root, mhyPaths.playToolsPlugins.appendingPathComponent(id), mhyRuntime.settingsURL(id)] {
                try? fm.removeItem(at: item)
            }
        }
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": id, "CFBundleExecutable": "Fixture",
            "CFBundlePackageType": "APPL"], format: .binary, options: 0).write(to: contents.appendingPathComponent("Info.plist"))
        let code = """
        #include <stdio.h>
        __attribute__((constructor)) static void loaded(void) { FILE *f = fopen("loaded", "w"); if (f) fclose(f); }
        """
        try Data(code.utf8).write(to: root.appendingPathComponent("fixture.c"))
        try tool("xcrun", ["--sdk", "macosx", "clang", "-dynamiclib", "fixture.c", "-o", "Example.dylib"], in: root)
        try plugin.importPlugin(from: root.appendingPathComponent("Example.dylib"))
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Tools/ApprovedPlugins.swift")
        // A different plugin, an omitted selection and a failed desktop load
        // must all leave the touch fallback enabled.
        let check = """
        import Darwin
        MHYApprovedPlugins.start()
        if MHYApprovedPlugins.desktopModeLoaded { exit(10) }
        """
        try Data(check.utf8).write(to: root.appendingPathComponent("main.swift"))
        try tool("xcrun", ["--sdk", "macosx", "swiftc", source.path, "main.swift", "-o", executable.path], in: root)
        func run(_ selection: String?, launch: String? = nil, expected: Bool) throws {
            let process = Process()
            process.executableURL = executable
            process.currentDirectoryURL = root
            var env = ["MHY_PLAYTOOLS_ROOT": mhyPaths.playTools.path, "HOME": root.path, "CFFIXED_USER_HOME": root.path]
            env["MHY_ENABLED_PLUGINS"] = selection
            env["MHY_PLUGIN_LAUNCH_ID"] = launch
            process.environment = env
            try process.run()
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0)
            XCTAssertEqual(fm.fileExists(atPath: marker.path), expected)
            if fm.fileExists(atPath: marker.path) { try fm.removeItem(at: marker) }
        }
        try plugin.confirmDesktopPluginIfNeeded { _ in XCTFail("Unrelated dylib"); return true }
        try run(nil, expected: false)
        let name = "Example.dylib"
        try plugin.setEnabled(true, named: name)
        var prefs = mhyPlaySettings(url: mhyRuntime.settingsURL(id), bundleID: id)
        try prefs.load()
        let selection = try mhyGameOptions.pluginSelection(prefs.enabledPlugins, id: id)
        let first = try mhyGameOptions.beginPluginReport(id: id, names: prefs.enabledPlugins.keys)
        try run(selection, launch: first, expected: true)
        XCTAssertEqual(mhyGameOptions.pluginReport(id: id)[name], "loaded")
        let second = try mhyGameOptions.beginPluginReport(id: id, names: prefs.enabledPlugins.keys)
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(mhyGameOptions.pluginReport(id: id)[name], "pending")
        let copy = try XCTUnwrap(plugin.storedFile(named: name))
        try Data("changed".utf8).write(to: copy, options: .atomic)
        try run(selection, launch: first, expected: false)
        XCTAssertEqual(mhyGameOptions.pluginReport(id: id)[name], "pending", "An older process cannot report for a new launch")
        try run(selection, launch: second, expected: false)
        XCTAssertEqual(mhyGameOptions.pluginReport(id: id)[name], "changed")
        try plugin.remove(named: name)
        XCTAssertTrue(try plugin.enabledNames().isEmpty)
        XCTAssertNil(mhyGameOptions.pluginReport(id: id)[name])

        // Exercise a matching digest but a real dlopen failure in the fixture.
        let desktop = "libUnityDesktopModeSkeleton.dylib"
        let invalid = Data("not a library".utf8)
        let folder = mhyPaths.playToolsPlugins.appendingPathComponent(id)
        try mhyPaths.create(folder)
        try invalid.write(to: folder.appendingPathComponent(desktop))
        let approved = [desktop: Data(SHA256.hash(data: invalid))]
        let launch = try mhyGameOptions.beginPluginReport(id: id, names: approved.keys)
        try run(String(decoding: JSONEncoder().encode(approved), as: UTF8.self), launch: launch, expected: false)
        XCTAssertEqual(mhyGameOptions.pluginReport(id: id)[desktop], "failed")
    }

    func testDesktopPluginDeclineAndLegacyDisableAreRememberedPerGame() throws {
        try mhyPaths.prepare()
        let root = mhyPaths.root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try mhyPaths.create(root)
        defer { try? FileManager.default.removeItem(at: root) }
        let name = "libUnityDesktopModeSkeleton.dylib"
        try Data("int example(void) { return 1; }".utf8).write(to: root.appendingPathComponent("fixture.c"))
        try tool("xcrun", ["--sdk", "macosx", "clang", "-dynamiclib", "fixture.c", "-o", name], in: root)
        for legacy in [false, true] {
            let id = "org.example.decline-" + UUID().uuidString
            let plugin = mhyDesktopPlugin(bundleID: id)
            let settings = mhyRuntime.settingsURL(id)
            defer {
                try? FileManager.default.removeItem(at: settings)
                try? FileManager.default.removeItem(at: mhyPaths.playToolsPlugins.appendingPathComponent(id))
            }
            if legacy {
                try mhyPaths.create(mhyPaths.gameSettings)
                let fields: [String: Any] = ["bundleIdentifier": id, "enabledPlugins": [String: Data]()]
                try PropertyListSerialization.data(fromPropertyList: fields, format: .binary, options: 0).write(to: settings)
            }
            try plugin.importPlugin(from: root.appendingPathComponent(name))
            var prompts = 0
            for _ in 0..<2 {
                try mhyDesktopPlugin(bundleID: id).confirmDesktopPluginIfNeeded { _ in prompts += 1; return false }
            }
            XCTAssertEqual(prompts, legacy ? 0 : 1)
            XCTAssertTrue(try plugin.enabledNames().isEmpty)
            try plugin.setEnabled(true, named: name)
            XCTAssertEqual(try plugin.enabledNames(), [name])
        }
    }

    // Launch a self-terminating Catalyst fixture through Launch Services. This
    // exercises the real signed runtime, not a second build of the loader source.
    @MainActor
    func testBundledPlayToolsReportsDesktopPluginOnCatalystLaunch() async throws {
        try mhyPaths.prepare()
        let root = mhyPaths.root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let app = root.appendingPathComponent("Payload/Host.app", isDirectory: true)
        let package = mhyPaths.dump.appendingPathComponent(UUID().uuidString + ".ipa")
        let id = "org.example.desktop-" + UUID().uuidString
        let plugin = mhyDesktopPlugin(bundleID: id)
        let name = "libUnityDesktopModeSkeleton.dylib"
        try mhyPaths.create(app)
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: package)
        }
        let main = """
        #import <UIKit/UIKit.h>
        #include <sys/sysctl.h>
        #include <sys/utsname.h>

        // Measure what an app can read at startup, not what the launcher wrote.
        static NSString *readDevice(void) {
            struct utsname system;
            int mib[] = { CTL_HW, HW_MACHINE };
            size_t length = 0;
            if (uname(&system) || sysctlbyname("hw.machine", NULL, &length, NULL, 0) ||
                !length || length > sizeof(system.machine)) return @"device query failed";
            char named[sizeof(system.machine)] = {0}, numeric[sizeof(system.machine)] = {0};
            size_t capacity = sizeof(numeric);
            if (sysctlbyname("hw.machine", named, &length, NULL, 0) ||
                sysctl(mib, 2, numeric, &capacity, NULL, 0) || length != capacity ||
                length != strlen(system.machine) + 1 || memcmp(named, system.machine, length) ||
                memcmp(numeric, system.machine, length)) return @"inconsistent machine identifiers";
            return [NSString stringWithUTF8String:system.machine];
        }
        void checkDesktopPointer(UIWindowScene *scene, BOOL desktop, NSString *output);
        @interface Delegate : UIResponder <UIApplicationDelegate> @end
        @implementation Delegate @end
        @interface SceneDelegate : UIResponder <UIWindowSceneDelegate> @end
        @implementation SceneDelegate
        - (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)options {
            NSDictionary *env = NSProcessInfo.processInfo.environment;
            NSString *home = env[@"mhy_GAME_DATA"];
            NSString *documents = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
            NSString *resolved = home.stringByResolvingSymlinksInPath;
            NSMutableString *result = [NSMutableString string];
            if (![NSHomeDirectory().stringByResolvingSymlinksInPath isEqual:resolved]) [result appendString:@"NSHomeDirectory "];
            BOOL full = [readDevice() isEqualToString:@"iPad16,6"];
            checkDesktopPointer((UIWindowScene *)scene, !full, [home stringByAppendingPathComponent:@"pointer-result"]);
            NSString *mode = env[@"MHY_LAUNCH_WINDOW_MODE"];
            if (full ? ![mode isEqual:@"fullScreen"] : mode != nil) [result appendString:@"window mode "];
            if (![env[@"MHY_RESIZABLE_CONTENT"] isEqual:@"1"]) [result appendString:@"window layout "];
            if (env[@"MHY_LAUNCH_FULLSCREEN"]) [result appendString:@"unexpected window toggle "];
            if (![env[@"HOME"] isEqual:home]) [result appendString:@"HOME "];
            if (![env[@"CFFIXED_USER_HOME"] isEqual:home]) [result appendString:@"CFFIXED_USER_HOME "];
            if (![env[@"TMPDIR"] isEqual:[home stringByAppendingPathComponent:@"tmp"]]) [result appendString:@"TMPDIR "];
            if (![documents.stringByResolvingSymlinksInPath isEqual:[resolved stringByAppendingPathComponent:@"Documents"]])
                [result appendString:@"Documents "];
            [(result.length ? result : @"ok") writeToFile:[home stringByAppendingPathComponent:@"Documents/home-ok"]
                                                 atomically:YES encoding:NSUTF8StringEncoding error:NULL];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ exit(0); });
        }
        @end
        int main(int argc, char **argv) {
            @autoreleasepool {
                NSString *home = NSProcessInfo.processInfo.environment[@"mhy_GAME_DATA"];
                [readDevice() writeToFile:[home stringByAppendingPathComponent:@"machine"]
                               atomically:YES encoding:NSUTF8StringEncoding error:NULL];
                return UIApplicationMain(argc, argv, nil, NSStringFromClass(Delegate.class));
            }
        }
        """
        let code = """
        #include <stdio.h>
        #include <stdlib.h>
        __attribute__((constructor)) static void loaded(void) {
            char path[4096];
            snprintf(path, sizeof(path), "%s/plugin-ran", getenv("mhy_GAME_DATA"));
            FILE *file = fopen(path, "w"); if (file) fclose(file);
        }
        """
        try Data(main.utf8).write(to: root.appendingPathComponent("main.m"))
        try Data(code.utf8).write(to: root.appendingPathComponent("plugin.c"))
        try PropertyListSerialization.data(fromPropertyList: [
            "CFBundleIdentifier": id, "CFBundleName": "Host", "CFBundleExecutable": "Host",
            "CFBundlePackageType": "APPL", "CFBundleVersion": "1", "CFBundleShortVersionString": "1.0",
            "UIApplicationSceneManifest": ["UISceneConfigurations": ["UIWindowSceneSessionRoleApplication": [
                ["UISceneConfigurationName": "Default", "UISceneDelegateClassName": "SceneDelegate"]
            ]]], "LSUIElement": true
        ] as [String: Any], format: .binary, options: 0).write(to: app.appendingPathComponent("Info.plist"))
        let compiler = ["--sdk", "macosx", "clang", "-target", "arm64-apple-ios15.0-macabi"]
        let frameworks = "/System/iOSSupport/System/Library/Frameworks"
        let pointerFixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/DesktopPointer.m")
        try tool("xcrun", compiler + ["main.m", pointerFixture.path, "-iframeworkwithsysroot", frameworks, "-Wl,-F," + frameworks,
                                    "-framework", "UIKit", "-framework", "Foundation", "-Wl,-headerpad,0x1000",
                                    "-o", app.appendingPathComponent("Host").path], in: root)
        try tool("xcrun", compiler + ["-dynamiclib", "plugin.c", "-o", name], in: root)
        try tool("codesign", ["--force", "--sign", "-", "--timestamp=none", app.path], in: root)
        try tool("zip", ["-qr", package.path, "Payload"], in: root)
        try await mhyRuntime.install(package, expected: mhyRuntime.inspect(package), prepareLocalIOS: false)
        let entry = try XCTUnwrap(mhyInstallation.load(id))
        let game = try XCTUnwrap(entry.readyGame)
        XCTAssertTrue(try mhyGameOptions(entry).supportsPluginReports)
        XCTAssertTrue(try mhyGameOptions(entry).supportsWindowMode)
        try plugin.importPlugin(from: root.appendingPathComponent(name))
        XCTAssertTrue(try plugin.enabledNames().isEmpty)
        try plugin.confirmDesktopPluginIfNeeded { file in XCTAssertEqual(file, name); return true }
        XCTAssertEqual(try plugin.enabledNames(), [name])
        try plugin.confirmDesktopPluginIfNeeded { _ in XCTFail("Already decided"); return false }

        let home = entry.folders.directory.appendingPathComponent("Data")
        let machine = home.appendingPathComponent("machine")
        func launchWithModel(_ model: String) async throws {
            var settings = mhyPlaySettings(url: mhyRuntime.settingsURL(id), bundleID: id)
            try settings.load()
            // The first launch must receive the default even without a saved mode.
            if model == "iPad16,6" { settings.windowMode = .fullScreen }
            else { XCTAssertEqual(settings.windowMode, .normal) }
            settings.deviceModel = model
            try settings.save(for: entry)
            let process = try await mhyRuntime.launch(game)
            let deadline = ContinuousClock.now + .seconds(8)
            while !process.isTerminated && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(80)) }
            XCTAssertTrue(process.isTerminated)
            XCTAssertEqual(try String(contentsOf: machine, encoding: .utf8), model)
            let pointerResult = home.appendingPathComponent("pointer-result")
            XCTAssertEqual(try String(contentsOf: pointerResult, encoding: .utf8), "ok", model)
            try FileManager.default.removeItem(at: pointerResult)
        }
        try await launchWithModel("iPhone17,2")
        XCTAssertTrue(FileManager.default.fileExists(atPath: home.appendingPathComponent("plugin-ran").path))
        XCTAssertEqual(try String(contentsOf: home.appendingPathComponent("Documents/home-ok"), encoding: .utf8), "ok")
        for name in ["Documents", "Library", "tmp"] {
            XCTAssertFalse(FileManager.default.fileExists(atPath: entry.folders.directory.appendingPathComponent(name).path))
        }
        let result = mhyGameOptions.pluginReport(id: id)[name]
        XCTAssertEqual(result, "loaded")
        XCTAssertEqual(mhyPluginManager.loadResult(result), "最近启动：已加载")
        try plugin.setEnabled(false, named: name)
        try plugin.confirmDesktopPluginIfNeeded { _ in XCTFail("Explicitly disabled"); return true }
        // Switching back to the default must work even with no user plugins.
        try FileManager.default.removeItem(at: home.appendingPathComponent("Documents/home-ok"))
        try await launchWithModel("iPad16,6")
        XCTAssertEqual(try String(contentsOf: home.appendingPathComponent("Documents/home-ok"), encoding: .utf8), "ok")
        try plugin.setEnabled(true, named: name)
        XCTAssertNil(mhyGameOptions.pluginReport(id: id)[name])
        try tool("codesign", ["--verify", "--deep", "--strict", game.url.path], in: root)
    }

    func testResizableWindowReportsOnlyUncoveredContent() throws {
        try mhyPaths.prepare()
        let root = mhyPaths.root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try mhyPaths.create(root)
        defer { try? FileManager.default.removeItem(at: root) }
        let plugin = try mhyPlayTools.bundledFramework().appendingPathComponent("PlugIns/AKInterface.bundle")
        let code = """
        #import <AppKit/AppKit.h>
        static NSWindow *game;
        static NSPoint cursor;
        @interface LayoutWindow : NSWindow @end
        @implementation LayoutWindow
        - (NSPoint)mouseLocationOutsideOfEventStream { return cursor; }
        @end
        @interface LayoutApp : NSApplication @end
        @implementation LayoutApp
        - (NSWindow *)mainWindow { return game; }
        @end
        static void settle(void) {
            [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.1]];
        }
        int main(int argc, const char *argv[]) {
            @autoreleasepool {
                [LayoutApp sharedApplication];
                [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
                NSBundle *bundle = [NSBundle bundleWithPath:[NSString stringWithUTF8String:argv[1]]];
                id instance = [[bundle.principalClass alloc] init];
                if (!instance) return 10;
                settle(); // The game window can appear after the component loads.
                NSWindowStyleMask mask = NSWindowStyleMaskTitled | NSWindowStyleMaskResizable;
                NSRect restored = NSScreen.mainScreen.visibleFrame;
                game = [[LayoutWindow alloc] initWithContentRect:restored
                    styleMask:mask | NSWindowStyleMaskFullSizeContentView backing:NSBackingStoreBuffered defer:NO];
                game.title = @"Layout fixture";
                [game setFrame:restored display:NO];
                restored = game.frame; // Compare against the frame AppKit actually accepted.
                [NSNotificationCenter.defaultCenter postNotificationName:NSWindowDidBecomeMainNotification object:game];
                settle();
                if (!strcmp(argv[2], "fixed")) return (game.styleMask & NSWindowStyleMaskFullSizeContentView) ? 0 : 11;
                if (![instance respondsToSelector:@selector(windowFrame)]) return 12;
                if (!NSEqualRects(restored, game.frame)) return 16;
                // Match the late host-only layout observed during Catalyst restoration.
                // No resize or new main-window notification occurs after this write.
                NSView *host = game.contentView;
                NSRect stale = host.frame;
                stale.size.height = NSHeight(game.frame);
                host.frame = stale;
                settle();
                if (!NSEqualRects([host convertRect:host.bounds toView:nil], game.contentLayoutRect)) return 17;
                stale = host.frame;
                stale.size.height -= 1;
                host.frame = stale;
                settle();
                if (!NSEqualRects([host convertRect:host.bounds toView:nil], game.contentLayoutRect)) return 18;
                for (int step = 0; step < 4; step++) {
                    if (step == 1) [game setContentSize:NSMakeSize(800, 500)];
                    if (step == 2) [game setFrame:restored display:NO];
                    if (step == 3) {
                        game.styleMask |= NSWindowStyleMaskFullSizeContentView;
                        [NSNotificationCenter.defaultCenter postNotificationName:NSWindowDidExitFullScreenNotification object:game];
                    }
                    settle();
                    NSRect layout = game.contentLayoutRect;
                    NSView *view = game.contentView;
                    NSRect bounds = [view convertRect:view.bounds toView:nil];
                    if ((game.styleMask & mask) != mask || NSHeight(layout) >= NSHeight(game.frame)) return 13;
                    if (!NSEqualRects(bounds, layout)) return 14;
                    NSRect reported = [[instance valueForKey:@"windowFrame"] rectValue];
                    if (!NSEqualRects(reported, [game convertRectToScreen:layout])) return 15;
                    for (int edge = 0; edge < 2; edge++) {
                        cursor = NSMakePoint(NSMidX(layout), edge ? NSMaxY(layout) - 12 : NSMinY(layout) + 12);
                        NSPoint p = [[instance valueForKey:@"mousePoint"] pointValue];
                        if (p.x != NSWidth(reported) / 2 || p.y != (edge ? NSHeight(reported) - 12 : 12)) return 19;
                    }
                }
                return 0;
            }
        }
        """
        try Data(code.utf8).write(to: root.appendingPathComponent("Layout.m"))
        try tool("xcrun", ["--sdk", "macosx", "clang", "-arch", "arm64", "Layout.m", "-framework", "AppKit", "-o", "Layout"], in: root)
        for mode in ["fixed", "resizable"] {
            let process = Process()
            process.executableURL = root.appendingPathComponent("Layout")
            process.currentDirectoryURL = root
            process.arguments = [plugin.path, mode]
            process.environment = ["HOME": root.path, "CFFIXED_USER_HOME": root.path, "TMPDIR": root.path,
                                   "MHY_PLAYTOOLS_ROOT": mhyPaths.playTools.path, "MHY_RESIZABLE_CONTENT": mode == "resizable" ? "1" : "0"]
            try process.run()
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0, "Content layout mismatch: " + mode)
        }
    }

    // Load only the packaged AppKit component into a separate test process. The
    // mock window intercepts the request; no actual Space or display mode changes.
    func testFullScreen_bundledWindowNeverMaximizesAndOnlyEntersFullScreenOnce() throws {
        try mhyPaths.prepare()
        let root = mhyPaths.root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try mhyPaths.create(root)
        defer { try? FileManager.default.removeItem(at: root) }
        let plugin = try mhyPlayTools.bundledFramework().appendingPathComponent("PlugIns/AKInterface.bundle")
        let code = """
        #import <AppKit/AppKit.h>
        static int requests = 0;
        static BOOL badFrame = NO;
        static int fullscreenRequests = 0;
        static BOOL active = NO;
        @interface TestWindow : NSWindow @end
        @implementation TestWindow
        - (void)toggleFullScreen:(id)sender { fullscreenRequests++; }
        - (NSScreen *)screen { return NSScreen.screens.lastObject; }
        - (void)setFrame:(NSRect)rect display:(BOOL)display animate:(BOOL)animate {
            if (self != NSApp.mainWindow) return;
            requests++;
            if (!NSEqualRects(rect, self.screen.visibleFrame) || animate || !display) badFrame = YES;
        }
        - (BOOL)isVisible { return YES; }
        - (BOOL)isKeyWindow { return YES; }
        @end
        static TestWindow *window;
        @interface TestApplication : NSApplication @end
        @implementation TestApplication
        - (NSWindow *)mainWindow { return window; }
        - (BOOL)isActive { return active; }
        @end
        static TestWindow *newWindow(void) {
            return [[TestWindow alloc] initWithContentRect:NSMakeRect(-10000,-10000,600,400)
                styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskResizable
                backing:NSBackingStoreBuffered defer:NO];
        }
        static void waitFor(double seconds) {
            [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:seconds]];
        }
        int main(int argc, const char *argv[]) {
            @autoreleasepool {
                [TestApplication sharedApplication];
                [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
                NSBundle *bundle = [NSBundle bundleWithPath:[NSString stringWithUTF8String:argv[1]]];
                if (!bundle) return 10;
                Class plugin = bundle.principalClass;
                if (!plugin) return 11;
                id instance = [[plugin alloc] init];
                if (!instance) return 12;
                // The main window is not available during the initial check.
                waitFor(0.55);
                window = newWindow();
                waitFor(1.35); // Ignore an inactive application.
                if (requests || fullscreenRequests || badFrame) return 31;
                active = YES;
                waitFor(0.6);
                window = newWindow(); // A splash replacement must restart the wait.
                waitFor(0.65);
                if (requests || fullscreenRequests || badFrame) return 32;
                BOOL full = !strcmp(argv[2], "fullScreen");
                waitFor(1.3);
                if (fullscreenRequests) return 33;
                if (full) waitFor(1.6);
                return !badFrame && requests == 0 && fullscreenRequests == full ? 0 : 40 + requests;
            }
        }
        """
        try Data(code.utf8).write(to: root.appendingPathComponent("Window.m"))
        try tool("xcrun", ["--sdk", "macosx", "clang", "-arch", "arm64", "Window.m", "-framework", "AppKit", "-o", "Window"], in: root)
        for flag in ["normal", "maximized", "fullScreen"] {
            let process = Process()
            process.executableURL = root.appendingPathComponent("Window")
            process.currentDirectoryURL = root
            process.arguments = [plugin.path, flag]
            process.environment = ["HOME": root.path, "CFFIXED_USER_HOME": root.path, "TMPDIR": root.path,
                                   "MHY_PLAYTOOLS_ROOT": mhyPaths.playTools.path, "MHY_LAUNCH_WINDOW_MODE": flag]
            try process.run()
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0, "Unexpected window action for: " + flag)
        }
    }

    @MainActor
    func testStartGameTracksTheLaunchedApplicationUntilExit() async throws {
        try mhyPaths.prepare()
        let root = mhyPaths.root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let app = root.appendingPathComponent("Payload/Timer.app", isDirectory: true)
        let package = mhyPaths.dump.appendingPathComponent(UUID().uuidString + ".ipa")
        let id = "org.example.timer-" + UUID().uuidString
        try mhyPaths.create(app)
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: package)
        }
        // Use a unique, self-terminating AppKit fixture, never a real game's bundle ID.
        let code = """
        #import <AppKit/AppKit.h>
        int main(void) {
            @autoreleasepool {
                [NSApplication sharedApplication];
                NSString *data = NSProcessInfo.processInfo.environment[@"mhy_GAME_DATA"];
                NSString *hud = NSProcessInfo.processInfo.environment[@"MTL_HUD_ENABLED"];
                if (!data || ![hud writeToFile:[data stringByAppendingPathComponent:@"run.txt"]
                        atomically:YES encoding:NSUTF8StringEncoding error:nil]) return 1;
                [NSApp performSelector:@selector(terminate:) withObject:nil afterDelay:4];
                [NSApp run];
            }
            return 0;
        }
        """
        try Data(code.utf8).write(to: root.appendingPathComponent("main.m"))
        try PropertyListSerialization.data(fromPropertyList: [
            "CFBundleIdentifier": id, "CFBundleName": "Timer", "CFBundleExecutable": "Timer",
            "CFBundlePackageType": "APPL", "CFBundleVersion": "1", "CFBundleShortVersionString": "1.0",
            "LSUIElement": true
        ] as [String: Any], format: .binary, options: 0).write(to: app.appendingPathComponent("Info.plist"))
        try tool("xcrun", ["--sdk", "macosx", "clang", "-arch", "arm64", "main.m", "-framework", "AppKit",
                           "-o", app.appendingPathComponent("Timer").path], in: root)
        try tool("codesign", ["--force", "--sign", "-", "--timestamp=none", app.path], in: root)
        try tool("zip", ["-qr", package.path, "Payload"], in: root)
        try await mhyRuntime.install(package, expected: mhyRuntime.inspect(package), prepareLocalIOS: false)
        var settings = mhyPlaySettings(url: mhyRuntime.settingsURL(id), bundleID: id)
        XCTAssertFalse(settings.metalHUD)
        settings.metalHUD = true
        try settings.save()
        let catalog = [mhyGame("Timer", 90001, id), mhyGame("Other", 90002)]
        let library = mhyLibrary(account: mhyAccount(), catalog: catalog)
        XCTAssertEqual(library.games[0].button, "开始游戏")
        library.run(0)
        library.run(0)
        XCTAssertTrue(library.games[0].launching)
        XCTAssertFalse(library.games[0].running)
        let deadline = ContinuousClock.now.advanced(by: .seconds(15))
        while library.games[0].launching && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertNil(library.message)
        XCTAssertTrue(mhyRuntime.isRunning(id))
        XCTAssertTrue(library.games[0].running)
        let marker = mhyPaths.containers.appendingPathComponent(id + "/Data/run.txt")
        XCTAssertEqual(try String(contentsOf: marker, encoding: .utf8), "1")
        let entry = try XCTUnwrap(library.games[0].installation)
        XCTAssertFalse(try mhyGameOptions(entry).hasPlayTools)
        do {
            var pending = settings
            pending.launchNativeFullScreen = true
            try library.saveSettings(&pending, for: entry)
            XCTFail("Must not edit a running application")
        } catch is mhyError {}
        library.scan()
        XCTAssertEqual(library.games[0].button, "运行中…")
        library.run(0)
        let firstRequest = try XCTUnwrap(library.closeRequest)
        XCTAssertEqual(firstRequest.index, 0)
        library.closeRequest = nil  // Cancel the prompt, then let the fixture quit on its own.
        XCTAssertTrue(mhyRuntime.isRunning(id))
        XCTAssertTrue(library.games[0].running)
        while library.games[0].running && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertFalse(mhyRuntime.isRunning(id))
        XCTAssertEqual(library.games[0].button, "开始游戏")
        XCTAssertNil(library.message)
        let reopened = mhyLibrary(account: mhyAccount(), catalog: catalog)
        XCTAssertFalse(reopened.games[0].running)
        XCTAssertFalse(reopened.games[1].running)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: mhyPaths.root.appendingPathComponent("PlayTime").path),
            "游玩时长不应再持久化")

        // Relaunch the same app. Only a fresh confirmation may stop this instance.
        settings.metalHUD = false
        try settings.save()
        library.run(0)
        while library.games[0].launching && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(try String(contentsOf: marker, encoding: .utf8), "0")
        library.run(0)
        let currentRequest = try XCTUnwrap(library.closeRequest)
        XCTAssertNotEqual(firstRequest.id, currentRequest.id)
        library.closeGame(firstRequest)
        XCTAssertTrue(mhyRuntime.isRunning(id))
        library.closeGame(currentRequest)
        // The fixture would otherwise stay open for four seconds.
        let closeDeadline = ContinuousClock.now + .seconds(2)
        while library.games[0].running && ContinuousClock.now < closeDeadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertFalse(mhyRuntime.isRunning(id))
        XCTAssertNil(library.closeRequest)
        XCTAssertEqual(library.games[0].button, "开始游戏")
        XCTAssertNil(library.message, "用户确认的快速关闭不应报告为启动失败")
    }
    #endif

    func testPlayToolsPrivatePreferencesRejectLinksAndPreserveOtherGames() throws {
        try mhyPaths.prepare()
        let fm = FileManager.default
        let id = "org.example.private-" + UUID().uuidString
        let current = mhyPaths.playToolsSettings.appendingPathComponent(id + ".plist")
        let other = mhyPaths.playToolsSettings.appendingPathComponent(id + "-other.plist")
        let legacyHome = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Containers/io.playcover.PlayCover/App Settings")
        let legacy = legacyHome.appendingPathComponent(id + ".plist")
        try fm.createDirectory(at: legacyHome, withIntermediateDirectories: true)
        defer { for url in [legacy, current, other] { try? fm.removeItem(at: url) } }
        let sentinel = Data("leave me alone".utf8)
        try sentinel.write(to: legacy, options: .withoutOverwriting)
        try sentinel.write(to: other, options: .withoutOverwriting)
        var settings = mhyPlaySettings(url: mhyRuntime.settingsURL(id), bundleID: id)
        settings.deviceModel = "iPhone17,2"
        try fm.createSymbolicLink(at: current, withDestinationURL: legacy)
        XCTAssertThrowsError(try settings.preparePlayTools())
        try fm.removeItem(at: current)
        try settings.preparePlayTools()
        let saved = try Data(contentsOf: current)
        let info = try XCTUnwrap(PropertyListSerialization.propertyList(from: saved, format: nil) as? [String: Any])
        XCTAssertEqual(info["iosDeviceModel"] as? String, "iPhone17,2")
        XCTAssertEqual(info["bundleIdentifier"] as? String, id)
        XCTAssertEqual(try Data(contentsOf: legacy), sentinel)
        XCTAssertEqual(try Data(contentsOf: other), sentinel)
        XCTAssertThrowsError(try mhyPlaySettings(url: current, bundleID: "../escape").preparePlayTools())
    }

    // A tiny linked fixture tests the PlayTools layout without running a game or third-party plugin.
    func testEmbeddedPlayToolsPluginSyncKeepsWindowOptions() async throws {
        try mhyPaths.prepare()
        let fm = FileManager.default
        let id = "org.example.tools-" + UUID().uuidString
        let root = mhyPaths.root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let app = root.appendingPathComponent("Payload/ToolsFixture.app", isDirectory: true)
        let frameworks = app.appendingPathComponent("Frameworks", isDirectory: true)
        let package = mhyPaths.dump.appendingPathComponent(UUID().uuidString + ".ipa")
        try mhyPaths.create(frameworks)
        defer { try? fm.removeItem(at: root); try? fm.removeItem(at: package) }
        try PropertyListSerialization.data(fromPropertyList: [
            "CFBundleIdentifier": id, "CFBundleExecutable": "Fixture", "CFBundlePackageType": "APPL",
            "CFBundleShortVersionString": "1.0", "CFBundleVersion": "1", "KeepMe": "unchanged"
        ], format: .binary, options: 0).write(to: app.appendingPathComponent("Info.plist"))
        try Data("int example(void) { return 1; }".utf8).write(to: root.appendingPathComponent("example.c"))
        try Data("int example(void); int main(void) { return example() != 1; }".utf8).write(to: root.appendingPathComponent("main.c"))
        let clang = ["--sdk", "macosx", "clang", "-arch", "arm64"]
        let runtime = frameworks.appendingPathComponent("PlayTools.dylib")
        try tool("xcrun", clang + ["-dynamiclib", "example.c", "-install_name", "@executable_path/Frameworks/PlayTools.dylib", "-o", runtime.path], in: root)
        try tool("xcrun", clang + ["main.c", runtime.path, "-o", app.appendingPathComponent("Fixture").path], in: root)
        try tool("codesign", ["--force", "--sign", "-", "--timestamp=none", app.path], in: root)
        try tool("zip", ["-qr", package.path, "Payload"], in: root)
        try await mhyRuntime.install(package, expected: mhyRuntime.inspect(package), prepareLocalIOS: false)
        let entry = try XCTUnwrap(mhyInstallation.all().first { $0.id == id })
        XCTAssertFalse(mhyPlayTools.usesPrivateStorage(try XCTUnwrap(entry.readyGame)))
        // Do not silently replace the original or register a new game which could
        // start writing to a shared container on the first launch.
        do {
            try await mhyRuntime.install(package, expected: mhyRuntime.inspect(package))
            XCTFail("Shared third-party runtime must not be overwritten or treated as the private build")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("独立目录"))
            XCTAssertEqual(try mhyInstallation.load(id), entry)
            XCTAssertTrue(fm.fileExists(atPath: package.path))
        }
        var settings = mhyPlaySettings(url: mhyRuntime.settingsURL(id), bundleID: id)
        settings.deviceModel = "iPad16,6"
        settings["sensitivity", 50.0] = 72.0
        try settings.save()
        try settings.load()
        let config = mhyPaths.playToolsSettings.appendingPathComponent(id + ".plist")
        let shared = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Containers/io.playcover.PlayCover/App Settings/" + id + ".plist")
        XCTAssertFalse(fm.fileExists(atPath: shared.path))
        try settings.preparePlayTools()
        XCTAssertTrue(mhyPaths.contains(config, under: mhyPaths.playTools))
        XCTAssertFalse(fm.fileExists(atPath: shared.path))
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: config), format: nil) as? [String: Any])
        XCTAssertEqual(plist["bundleIdentifier"] as? String, id)
        XCTAssertEqual(plist["iosDeviceModel"] as? String, "iPad16,6")
        XCTAssertEqual(plist["sensitivity"] as? Double, 72)
        XCTAssertNil(plist["keymapping"])
        XCTAssertNil(plist["noKMOnInput"])
        let original = try mhyGameOptions(entry)
        XCTAssertTrue(original.hasPlayTools)
        XCTAssertFalse(original.supportsWindowMode)
        settings.launchNativeFullScreen = true
        try settings.save(for: entry)
        let library = mhyDesktopPlugin(bundleID: id)
        let file = root.appendingPathComponent("Example.dylib")
        try tool("xcrun", clang + ["-dynamiclib", "example.c", "-o", file.path], in: root)
        try library.importPlugin(from: file)
        XCTAssertTrue(try library.enabledNames().isEmpty)
        try library.setEnabled(true, named: "Example.dylib")
        XCTAssertEqual(try library.enabledNames(), ["Example.dylib"])
        try settings.load()
        let selection = try mhyGameOptions.pluginSelection(settings.enabledPlugins, id: id)
        XCTAssertTrue(selection.contains("Example.dylib"))
        XCTAssertThrowsError(try mhyGameOptions.pluginSelection(settings.enabledPlugins, id: id + "-other"))
        XCTAssertThrowsError(try mhyGameOptions.pluginSelection(["Example.dylib": Data(count: 32)], id: id))
        try library.setEnabled(false, named: "Example.dylib")
        XCTAssertTrue(try library.enabledNames().isEmpty)
        XCTAssertThrowsError(try library.importPlugin(from: file))
        XCTAssertNil(try library.storedFile())
        let second = root.appendingPathComponent("Another.dylib")
        try fm.copyItem(at: file, to: second)
        try library.importPlugin(from: second)
        XCTAssertEqual(try library.files().map(\.lastPathComponent), ["Another.dylib", "Example.dylib"])
        let changed = try mhyGameOptions.syncPlugins(library.files(), to: entry)
        let game = try XCTUnwrap(changed.readyGame)
        let options = try mhyGameOptions(changed)
        XCTAssertFalse(options.supportsWindowMode)
        XCTAssertEqual(options.synced, ["Another.dylib", "Example.dylib"])
        let target = game.url.appendingPathComponent("Frameworks/UserPlugins/Example.dylib")
        XCTAssertEqual(try Data(contentsOf: target), try Data(contentsOf: file))
        XCTAssertTrue(settings.launchNativeFullScreen)
        settings.launchNativeFullScreen = false
        XCTAssertThrowsError(try settings.save(for: entry), "Stale receipt")
        XCTAssertThrowsError(try mhyGameOptions.syncPlugins([file], to: changed), "Outside this game's library")
        XCTAssertEqual(try mhyGameOptions(changed).synced, options.synced)
        try library.remove(named: "Example.dylib")
        let final = try mhyGameOptions.syncPlugins(library.files(), to: changed)
        XCTAssertFalse(fm.fileExists(atPath: target.path))
        XCTAssertTrue(fm.fileExists(atPath: file.path))
        XCTAssertEqual(try mhyGameOptions(final).synced, ["Another.dylib"])
        let info = try Data(contentsOf: game.url.appendingPathComponent("Info.plist"))
        let values = try XCTUnwrap(PropertyListSerialization.propertyList(from: info, format: nil) as? [String: Any])
        XCTAssertNil(values["UILaunchToFullScreenByDefaultOnMac"])
        XCTAssertEqual(values["KeepMe"] as? String, "unchanged")
        try tool("codesign", ["--verify", "--strict", "--deep", game.url.path], in: root)
    }

    func testInstallLocalIOSAppWithEmbeddedFramework() async throws {
        try mhyPaths.prepare()
        let fm = FileManager.default
        let root = mhyPaths.root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let app = root.appendingPathComponent("Payload/Fixture.app", isDirectory: true)
        let framework = app.appendingPathComponent("Frameworks/Value.framework", isDirectory: true)
        let package = mhyPaths.dump.appendingPathComponent(UUID().uuidString + ".ipa")
        let id = "org.example.fixture-" + UUID().uuidString
        try mhyPaths.create(framework)
        defer {
            try? fm.removeItem(at: root)
            try? fm.removeItem(at: package)
        }
        func plist(_ dir: URL, _ name: String, _ type: String, _ identifier: String) throws {
            try PropertyListSerialization.data(fromPropertyList: [
                "CFBundleIdentifier": identifier, "CFBundleExecutable": name, "CFBundlePackageType": type,
                "CFBundleShortVersionString": "1.0", "CFBundleVersion": "1"
            ], format: .binary, options: 0).write(to: dir.appendingPathComponent("Info.plist"))
        }
        try plist(app, "Fixture", "APPL", id)
        try plist(framework, "Value", "FMWK", id + ".Value")
        try Data("int value(void) { return 42; }".utf8).write(to: root.appendingPathComponent("value.c"))
        try Data("int value(void); int main(void) { return value() != 42; }".utf8).write(to: root.appendingPathComponent("main.c"))
        let compiler = ["--sdk", "iphoneos", "clang", "-target", "arm64-apple-ios15.0"]
        let lib = framework.appendingPathComponent("Value")
        let main = app.appendingPathComponent("Fixture")
        try tool("xcrun", compiler + ["-dynamiclib", "value.c", "-install_name", "@rpath/Value.framework/Value", "-o", lib.path], in: root)
        try tool("xcrun", compiler + ["main.c", lib.path, "-Wl,-rpath,@executable_path/Frameworks", "-o", main.path], in: root)
        // An unrelated Intel slice must not be selected for the Apple Silicon install.
        try tool("xcrun", ["--sdk", "macosx", "clang", "-arch", "x86_64", "-dynamiclib", "value.c", "-o", "intel"], in: root)
        try tool("lipo", ["-create", "intel", lib.path, "-output", "universal"], in: root)
        _ = try fm.replaceItemAt(lib, withItemAt: root.appendingPathComponent("universal"))
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: main.path)
        try tool("zip", ["-qr", package.path, "Payload"], in: root)
        let original = try Data(contentsOf: package)
        let expected = try mhyRuntime.inspect(package)
        try await mhyRuntime.install(package, expected: expected, prepareLocalIOS: true)
        XCTAssertThrowsError(try mhyRuntime.validate(main), "The source must not pass the launch gate")
        let game = try XCTUnwrap(mhyRuntime.installed().first { $0.info.id == id })
        let executable = try mhyRuntime.launchURL(game)
        try mhyRuntime.validate(executable)
        try tool("codesign", ["--verify", "--strict", "--deep", game.url.path], in: root)
        XCTAssertEqual(try Data(contentsOf: package), original)
        // Check the actual packaged runtime without running third-party code.
        let installed = try XCTUnwrap(mhyInstallation.load(id))
        XCTAssertEqual(try mhyPlayTools.status(installed), .managed)
        XCTAssertTrue(mhyPlayTools.usesPrivateStorage(game))
        XCTAssertTrue(try mhyGameOptions(installed).supportsPlugins)
        let runtime = game.url.appendingPathComponent("Frameworks/PlayTools.framework/PlayTools")
        let window = game.url.appendingPathComponent("PlugIns/AKInterface.bundle/Contents/MacOS/AKInterface")
        for file in [runtime, window] {
            let bytes = try Data(contentsOf: file)
            XCTAssertNotNil(bytes.range(of: Data("MHY_PLAYTOOLS_ROOT".utf8)))
            XCTAssertNil(bytes.range(of: Data("/Library/Containers/io.playcover.PlayCover".utf8)))
        }
        let windowCode = try Data(contentsOf: window)
        XCTAssertNotNil(windowCode.range(of: Data("MHY_LAUNCH_WINDOW_MODE".utf8)))
        XCTAssertNil(windowCode.range(of: Data("MHY_LAUNCH_FULLSCREEN".utf8)))
        XCTAssertTrue(try mhyGameOptions(installed).supportsDeviceModel)
        XCTAssertTrue(try mhyGameOptions(installed).supportsWindowMode)
        let files = [game.url.appendingPathComponent("Info.plist"), executable, runtime, window,
                     game.url.appendingPathComponent("_CodeSignature/CodeResources")]
        let beforeSettings = try files.map { try Data(contentsOf: $0) }
        var preferences = mhyPlaySettings(url: mhyRuntime.settingsURL(id), bundleID: id)
        for value in [mhyPlaySettings.WindowMode.fullScreen, .normal] {
            preferences.windowMode = value
            try preferences.save(for: installed)
            try preferences.load()
            XCTAssertEqual(preferences.windowMode, value)
            XCTAssertEqual(try files.map { try Data(contentsOf: $0) }, beforeSettings)
            try mhyCatalyst.verifySignature(game.url)
        }

        // Existing installations can be managed without opening an external framework.
        XCTAssertThrowsError(try mhyPlayTools.bundledFramework(in: .main))
        let without = try await mhyPlayTools.remove(from: installed)
        XCTAssertEqual(try mhyPlayTools.status(without), .absent)
        XCTAssertFalse(fm.fileExists(atPath: runtime.path))
        let added = try await mhyPlayTools.install(to: without)
        XCTAssertEqual(try mhyPlayTools.status(added), .managed)
        XCTAssertThrowsError(try mhyPlayTools.status(installed))
        let refreshed = try XCTUnwrap(added.readyGame)
        let marker = refreshed.url.appendingPathComponent("MHYPlayTools.plist")
        let receipt = try Data(contentsOf: marker)
        do {
            _ = try await mhyPlayTools.install(to: added)
            XCTFail("The same framework must not be added twice")
        } catch { XCTAssertEqual(try mhyInstallation.load(id), added) }
        XCTAssertEqual(try Data(contentsOf: marker), receipt)

        // Simulate a locally signed, launcher-owned older version with a valid
        // receipt. A new build replaces only the owned assets, not the link.
        let older = runtime.deletingLastPathComponent()
        let infoURL = older.appendingPathComponent("Info.plist")
        var info = try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: infoURL), format: nil) as? [String: Any])
        info.removeValue(forKey: "MHYPrivateStorage")
        try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0).write(to: infoURL)
        try tool("codesign", ["--force", "--sign", "-", "--timestamp=none", older.path], in: root)
        var hashes = try PropertyListDecoder().decode([String: Data].self, from: receipt)
        hashes["Frameworks/PlayTools.framework"] = try mhyPlayTools.digest(older)
        try PropertyListEncoder().encode(hashes).write(to: marker)
        try tool("codesign", ["--force", "--sign", "-", "--timestamp=none", refreshed.url.path], in: root)
        XCTAssertEqual(try mhyPlayTools.status(added), .updateAvailable)
        XCTAssertFalse(mhyPlayTools.usesPrivateStorage(refreshed))
        let upgraded = try await mhyPlayTools.install(to: added)
        XCTAssertEqual(try mhyPlayTools.status(upgraded), .managed)
        XCTAssertTrue(mhyPlayTools.usesPrivateStorage(try XCTUnwrap(upgraded.readyGame)))
        try tool("codesign", ["--verify", "--strict", "--deep", game.url.path], in: root)

        // A failed update must leave the verified installation, receipt and selected IPA intact.
        let protected: [UInt32] = [MH_MAGIC_64, UInt32(CPU_TYPE_ARM64), 0, UInt32(MH_DYLIB), 2, 48, 0, 0,
                                   UInt32(LC_BUILD_VERSION), 24, UInt32(PLATFORM_IOS), 0, 0, 0,
                                   UInt32(LC_ENCRYPTION_INFO_64), 24, 4096, 4096, 1, 0]
        try protected.withUnsafeBytes { try Data($0).write(to: app.appendingPathComponent("Frameworks/Protected.dylib")) }
        let update = mhyPaths.dump.appendingPathComponent(UUID().uuidString + ".ipa")
        defer { try? fm.removeItem(at: update) }
        try tool("zip", ["-qr", update.path, "Payload"], in: root)
        let preserved = try Data(contentsOf: update)
        let before = try fm.attributesOfItem(atPath: game.url.path)[.systemFileNumber] as? NSNumber
        do {
            try await mhyRuntime.install(update, expected: expected)
            XCTFail("Protected embedded code must stop installation")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("受保护"), error.localizedDescription)
        }
        XCTAssertEqual(try Data(contentsOf: update), preserved)
        XCTAssertEqual(try mhyRuntime.launchURL(game), executable)
        XCTAssertEqual(try fm.attributesOfItem(atPath: game.url.path)[.systemFileNumber] as? NSNumber, before)
        try tool("codesign", ["--verify", "--strict", "--deep", game.url.path], in: root)
    }
}
