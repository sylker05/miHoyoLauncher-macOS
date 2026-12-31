import Foundation
import XCTest
import mhyStorage
@testable import mhyPlayCore
@testable import mhy

final class ExistingApplicationTests: XCTestCase {
    override func setUpWithError() throws {
        let home = FileManager.default.homeDirectoryForCurrentUser
        guard home.lastPathComponent.hasPrefix("launcher-ui.") else {
            throw XCTSkip("Set CFFIXED_USER_HOME to a fresh launcher-ui.* home")
        }
        try mhyPaths.prepare()
    }

    private func makeApp(_ folders: mhyGameFolders, version: String = "1.0", executable: Bool = true) throws {
        try mhyPaths.create(folders.bundle)
        let plist: [String: Any] = [
            "CFBundleIdentifier": folders.id,
            "CFBundleShortVersionString": version,
            "CFBundleExecutable": "Fixture"
        ]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
            .write(to: folders.bundle.appendingPathComponent("Info.plist"))
        guard executable else { return }
        let binary = folders.bundle.appendingPathComponent("Fixture")
        try Data([0xCF, 0xFA, 0xED, 0xFE]).write(to: binary)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
    }

    private func clean(_ folders: mhyGameFolders) {
        for url in [folders.bundle, folders.directory, mhyInstallation.receiptURL(folders.id)] {
            try? FileManager.default.removeItem(at: url)
        }
    }

    @MainActor
    func testAdoptsValidApplicationInApplicationsWithoutReceipt() throws {
        let id = "org.example.adopt-" + UUID().uuidString
        let folders = mhyGameFolders(id: id)
        defer { clean(folders) }
        try makeApp(folders, version: "2.3.0")
        XCTAssertNil(try mhyInstallation.load(id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folders.directory.path))

        let adopted = mhyInstallation.adoptExisting()
        XCTAssertTrue(adopted.contains { $0.id == id })
        let entry = try XCTUnwrap(mhyInstallation.load(id))
        XCTAssertEqual(entry.version, "2.3.0")
        XCTAssertEqual(entry.readyGame?.info.version, "2.3.0")
        XCTAssertTrue(mhyGameFolders.isDirectory(folders.dataDirectory))
        // A second scan must not replace the receipt or duplicate the entry.
        XCTAssertTrue(mhyInstallation.adoptExisting().isEmpty)
        XCTAssertEqual(try mhyInstallation.load(id), entry)
    }

    @MainActor
    func testDoesNotAdoptBrokenOrMismatchedApplications() throws {
        let brokenID = "org.example.broken-" + UUID().uuidString
        let broken = mhyGameFolders(id: brokenID)
        let mismatchID = "org.example.mismatch-" + UUID().uuidString
        let mismatch = mhyGameFolders(id: mismatchID)
        defer { clean(broken); clean(mismatch) }
        try makeApp(broken, executable: false)
        // Info.plist names a different bundle than the folder.
        try mhyPaths.create(mismatch.bundle)
        let plist: [String: Any] = [
            "CFBundleIdentifier": mismatchID + "-other",
            "CFBundleShortVersionString": "1.0",
            "CFBundleExecutable": "Fixture"
        ]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
            .write(to: mismatch.bundle.appendingPathComponent("Info.plist"))
        let binary = mismatch.bundle.appendingPathComponent("Fixture")
        try Data([0xCF, 0xFA, 0xED, 0xFE]).write(to: binary)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)

        let adopted = mhyInstallation.adoptExisting()
        XCTAssertFalse(adopted.contains { $0.id == brokenID || $0.id == mismatchID })
        XCTAssertNil(try mhyInstallation.load(brokenID))
        XCTAssertNil(try mhyInstallation.load(mismatchID))
    }

    @MainActor
    func testLibraryTreatsExistingApplicationAsInstalledOnLaunch() throws {
        let id = "org.example.library-" + UUID().uuidString
        let folders = mhyGameFolders(id: id)
        defer { clean(folders) }
        try makeApp(folders, version: "1.0")

        let account = mhyAccount()
        let library = mhyLibrary(account: account, catalog: [mhyGame("示例", 90004, id)])
        let state = try XCTUnwrap(library.games.first)
        XCTAssertEqual(state.installed?.info.id, id)
        XCTAssertEqual(state.summary, "已安装 v1.0")
        XCTAssertEqual(state.button, "开始游戏")
    }

    func testVersionListCacheRoundTrip() throws {
        let account = UUID()
        let cache = mhyVersionListCache(accountID: account)
        defer { try? FileManager.default.removeItem(at: cache.file) }
        try mhyVersionListCache.save(["9.2.0", "9.1.0"], appID: 1143402987, region: "cn", accountID: account)
        let reloaded = mhyVersionListCache(accountID: account)
        XCTAssertEqual(reloaded[1143402987, "cn"], ["9.2.0", "9.1.0"])
        XCTAssertNil(reloaded[1143402987, "us"])
        XCTAssertNil(reloaded[1, "cn"])
    }
}
