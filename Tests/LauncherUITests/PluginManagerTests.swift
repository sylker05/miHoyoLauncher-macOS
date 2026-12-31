import Foundation
import SwiftUI
import XCTest
import mhyStorage
@testable import mhy

extension LocalRenderTests {
    // The asset is the inert three-byte SHA-256 test vector, never executable code.
    var pluginRelease: Data {
        Data(#"""
        {"tag_name":"v1.2.3","assets":[
          {"name":"other.zip","size":100,
           "browser_download_url":"https://github.com/hauntek/PlayCoverUnityDesktopMode/releases/download/v1.2.3/other.zip"},
          {"name":"libUnityDesktopModeSkeleton.dylib","size":3,
           "digest":"sha256:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
           "browser_download_url":"https://github.com/hauntek/PlayCoverUnityDesktopMode/releases/download/v1.2.3/libUnityDesktopModeSkeleton.dylib"}
        ]}
        """#.utf8)
    }

    var starRailRelease: Data {
        let json = String(decoding: pluginRelease, as: UTF8.self)
            .replacingOccurrences(of: "hauntek/PlayCoverUnityDesktopMode", with: "buerstrd/HSR-PlayTools")
            .replacingOccurrences(of: "libUnityDesktopModeSkeleton.dylib", with: "HSRPlayTools.dylib")
            .replacingOccurrences(of: "v1.2.3", with: "1.0.7")
            .replacingOccurrences(of: "other.zip", with: "other.dylib")
        return Data(json.utf8)
    }

    func testPluginStarRailUsesVerifiedAssetAndSeparateApproval() async throws {
        let plugin = mhyDesktopPlugin(bundleID: "com.miHoYo.hkrpg")
        let unity = mhyDesktopPlugin(bundleID: "org.example.other-" + UUID().uuidString)
        XCTAssertEqual(plugin.listing.title, "HSR-PlayTools")
        XCTAssertEqual(plugin.listing.games, "崩坏:星穹铁道")
        let preview = try await plugin.latestRelease { url, _ in
            XCTAssertEqual(url.absoluteString, "https://api.github.com/repos/buerstrd/HSR-PlayTools/releases/latest")
            return self.starRailRelease
        }
        do {
            _ = try await unity.add(release: preview, progress: { _ in }) { _, _ in
                XCTFail("Wrong game must not download the Star Rail release")
                return Data()
            }
            XCTFail("Accepted a preview from a different repository")
        } catch is mhyError {}
        let tag = try await plugin.add(release: preview, progress: { _ in }) { url, size in
            XCTAssertEqual(url.absoluteString, "https://github.com/buerstrd/HSR-PlayTools/releases/download/1.0.7/HSRPlayTools.dylib")
            XCTAssertEqual(size, 3)
            return Data("abc".utf8)
        }
        defer { try? plugin.remove() }
        XCTAssertEqual(tag, "1.0.7")
        XCTAssertEqual(try plugin.storedFile()?.lastPathComponent, "HSRPlayTools.dylib")
        XCTAssertEqual(try plugin.storedVersion(), tag)
        XCTAssertNil(try plugin.storedFile(named: "libUnityDesktopModeSkeleton.dylib"))
        XCTAssertTrue(try plugin.enabledNames().isEmpty)
        XCTAssertNil(try unity.storedFile())
    }

    func testPluginLibraryAddsOnlyVerifiedReleaseForSelectedGame() async throws {
        let plugin = mhyDesktopPlugin(bundleID: "org.example.plugin-" + UUID().uuidString)
        let other = mhyDesktopPlugin(bundleID: "org.example.other-" + UUID().uuidString)
        XCTAssertNil(try plugin.storedFile())
        var requests = [URL]()
        let preview = try await plugin.latestRelease { url, _ in
            requests.append(url)
            return self.pluginRelease
        }
        XCTAssertEqual(preview.version, "v1.2.3")
        XCTAssertEqual(requests.count, 1)
        XCTAssertNil(try plugin.storedVersion())
        let tag = try await plugin.add(release: preview, progress: { _ in }) { url, limit in
            requests.append(url)
            XCTAssertEqual(limit, 3)
            return Data("abc".utf8)
        }
        XCTAssertEqual(tag, "v1.2.3")
        XCTAssertEqual(try mhyDesktopPlugin(bundleID: plugin.bundleID).storedVersion(), tag)
        XCTAssertNil(try other.storedVersion())
        XCTAssertEqual(requests.map(\.absoluteString), [
            "https://api.github.com/repos/hauntek/PlayCoverUnityDesktopMode/releases/latest",
            "https://github.com/hauntek/PlayCoverUnityDesktopMode/releases/download/v1.2.3/libUnityDesktopModeSkeleton.dylib"
        ])
        let file = try XCTUnwrap(plugin.storedFile())
        XCTAssertTrue(mhyPaths.contains(file, under: mhyPaths.playTools))
        XCTAssertEqual(file.deletingLastPathComponent().lastPathComponent, plugin.bundleID)
        XCTAssertNil(try other.storedFile())
        do {
            _ = try await plugin.add { _, _ in XCTFail("Do not overwrite an existing file"); return Data() }
            XCTFail("Duplicate add succeeded")
        } catch is mhyError {}
        XCTAssertEqual(try Data(contentsOf: file), Data("abc".utf8))
        try plugin.remove()
        XCTAssertNil(try plugin.storedFile())
        XCTAssertNil(try plugin.storedVersion())
        try Data("other".utf8).write(to: file, options: .withoutOverwriting)
        defer { try? plugin.remove() }
        XCTAssertNil(try plugin.storedVersion(), "A same-name local file must not inherit a release version")
    }

    func testPluginRejectsInvalidMetadataAndCorruptContent() async throws {
        let plugin = mhyDesktopPlugin(bundleID: "org.example.plugin-" + UUID().uuidString)
        let json = String(decoding: pluginRelease, as: UTF8.self)
        for malformed in [json.replacingOccurrences(of: "v1.2.3", with: "../bad"),
                          json.replacingOccurrences(of: "sha256:", with: "missing"),
                          json.replacingOccurrences(of: "hauntek/", with: "another/"),
                          json.replacingOccurrences(of: "\"size\":3", with: "\"size\":999999999")] {
            do {
                _ = try await plugin.add { url, _ in
                    XCTAssertEqual(url.host, "api.github.com")
                    return Data(malformed.utf8)
                }
                XCTFail("Invalid metadata accepted")
            } catch is mhyError {}
        }
        do {
            _ = try await plugin.add { url, _ in
                url.host == "api.github.com" ? self.pluginRelease : Data("bad".utf8)
            }
            XCTFail("Incorrect digest accepted")
        } catch is mhyError {}
        XCTAssertNil(try plugin.storedFile())
    }

    func testPluginLibraryRejectsLinksAndTraversal() throws {
        XCTAssertThrowsError(try mhyDesktopPlugin(bundleID: "../other").storedFile())
        let plugin = mhyDesktopPlugin(bundleID: "org.example.plugin-" + UUID().uuidString)
        let base = mhyPaths.playToolsPlugins
        try mhyPaths.create(base)
        let link = base.appendingPathComponent(plugin.bundleID)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: mhyPaths.root)
        defer { try? FileManager.default.removeItem(at: link) }
        XCTAssertThrowsError(try plugin.storedFile())
        XCTAssertThrowsError(try plugin.remove())
    }

    func testPluginImportRejectsInvalidFilesAndLinks() throws {
        let plugin = mhyDesktopPlugin(bundleID: "org.example.import-" + UUID().uuidString)
        let folder = mhyPaths.root.appendingPathComponent(UUID().uuidString)
        try mhyPaths.create(folder)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("fake.dylib")
        try Data("not a dynamic library".utf8).write(to: file)
        let link = folder.appendingPathComponent("link.dylib")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        XCTAssertThrowsError(try plugin.importPlugin(from: link))
        XCTAssertThrowsError(try plugin.importPlugin(from: file))
        XCTAssertThrowsError(try plugin.remove(named: "../fake.dylib"))
        XCTAssertTrue(try plugin.files().isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
    }

    @MainActor
    func testPluginManagerRendersWithoutDownloading() throws {
        let plugin = mhyDesktopPlugin(bundleID: "org.example.plugin-" + UUID().uuidString)
        let view = mhyPluginManager(title: "测试游戏", plugin: plugin, fetch: { url, _ in
            XCTAssertEqual(url.host, "api.github.com")
            return self.pluginRelease
        })
        let image = try XCTUnwrap(ImageRenderer(content: view.environment(\.colorScheme, .dark)).cgImage)
        XCTAssertEqual(image.width, 600)
        XCTAssertEqual(image.height, 384)
        XCTAssertNil(try plugin.storedFile())
    }
}
