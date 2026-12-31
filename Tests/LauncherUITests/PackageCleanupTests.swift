import Darwin
import Foundation
import XCTest
import mhyPlayCore
@testable import mhy

final class PackageCleanupTests: XCTestCase {
    private let files = FileManager.default
    private var root: URL!
    private var dump: URL { root.appendingPathComponent("dump", isDirectory: true) }
    private var original: URL { root.appendingPathComponent("original", isDirectory: true) }
    private var source: URL { dump.appendingPathComponent("selected.ipa", isDirectory: false) }
    private var counterpart: URL { original.appendingPathComponent("42-1.2.3.ipa", isDirectory: false) }

    // Binary plist dictionaries may serialize in a different key order each time.
    // Check preservation against the actual bytes written, not a new serialization.
    private var baseline = Data()

    override func setUpWithError() throws {
        baseline = try payload()
        // O_NOFOLLOW_ANY also rejects aliases such as /var and /tmp on macOS.
        let path = try XCTUnwrap(realpath(files.temporaryDirectory.path, nil))
        defer { free(path) }
        let folder = URL(fileURLWithPath: String(cString: path), isDirectory: true)
            .appendingPathComponent("package-cleanup-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try FileManager.default.removeItem(at: folder) }
        root = folder
        try files.createDirectory(at: dump, withIntermediateDirectories: false)
        try files.createDirectory(at: original, withIntermediateDirectories: false)
        try baseline.write(to: source)
        try baseline.write(to: counterpart)
    }

    private func payload(id: String = "example.game", version: String = "1.2.3") throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: [
            "CFBundleIdentifier": id, "CFBundleShortVersionString": version, "CFBundleExecutable": "Example"
        ], format: .binary, options: 0)
    }

    // Only synthetic plists inside the per-test directory; no launcher home, account, or installer.
    private func prepare() async throws -> mhyPackageCleanup {
        try await mhyPackageCleanup(file: source, dumpDirectory: dump, originalDirectory: original,
                                    originalFile: { self.original.appendingPathComponent("42-\($0).ipa", isDirectory: false) },
                                    inspect: { try mhyAppInfo(data: Data(contentsOf: $0)) })
    }

    func testAutomaticSelectionRequiresTheSameVerifiedOriginal() async throws {
        let game = mhyGame("示例", 42)
        XCTAssertEqual(mhyDownloads.matchingOriginal(for: game, version: "1.2.3")?.lastPathComponent, "42-1.2.3.ipa")
        XCTAssertNil(mhyDownloads.matchingOriginal(for: game, version: "../../outside"))
        XCTAssertNil(mhyDownloads.matchingOriginal(for: game, version: ""))
        let plan = try await prepare()
        XCTAssertTrue(plan.confirmsOriginal(counterpart))
        XCTAssertFalse(plan.confirmsOriginal(original.appendingPathComponent("42-1.2.4.ipa")))
        try payload(id: "example.other").write(to: counterpart, options: .atomic)
        XCTAssertFalse(plan.confirmsOriginal(counterpart))
        let mismatched = try await prepare()
        XCTAssertFalse(mismatched.confirmsOriginal(counterpart))
        XCTAssertTrue(files.fileExists(atPath: source.path))
    }

    func testVerifiedSuccessRemovesOnlyTheTwoSelectedFiles() async throws {
        let other = [dump.appendingPathComponent("other.ipa"), original.appendingPathComponent("42-1.2.4.ipa"),
                     original.appendingPathComponent("43-1.2.3.ipa"), original.appendingPathComponent("42-1.2.3.ipa.part")]
        for url in other { try baseline.write(to: url) }
        let plan = try await prepare()
        XCTAssertTrue(try plan.finish(registered: plan.app))
        XCTAssertFalse(files.fileExists(atPath: source.path))
        XCTAssertFalse(files.fileExists(atPath: counterpart.path))
        for url in other { XCTAssertEqual(try Data(contentsOf: url), baseline) }
    }

    func testNoCommitOrUnverifiedRegistrationPreservesBothFiles() async throws {
        let plan = try await prepare()
        try plan.checkSource()
        XCTAssertEqual(try Data(contentsOf: source), baseline)
        XCTAssertEqual(try Data(contentsOf: counterpart), baseline)
        XCTAssertThrowsError(try plan.finish(registered: nil))
        let wrongGame = try mhyAppInfo(data: payload(id: "example.other"))
        let wrongVersion = try mhyAppInfo(data: payload(version: "1.2.4"))
        XCTAssertThrowsError(try plan.finish(registered: wrongGame))
        XCTAssertThrowsError(try plan.finish(registered: wrongVersion))
        XCTAssertEqual(try Data(contentsOf: source), baseline)
        XCTAssertEqual(try Data(contentsOf: counterpart), baseline)
    }

    func testCancellationBeforeCommitPreservesBothFiles() async throws {
        let plan = try await prepare()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try plan.finish(registered: plan.app)
        }
        do {
            _ = try await task.value
            XCTFail("A cancelled install must not commit cleanup")
        } catch is CancellationError {}
        XCTAssertEqual(try Data(contentsOf: source), baseline)
        XCTAssertEqual(try Data(contentsOf: counterpart), baseline)
    }

    func testUnconfirmedOriginalIsNeverRemoved() async throws {
        for data in [try payload(id: "example.other"), try payload(version: "1.2.4"), Data()] {
            try baseline.write(to: source)
            try data.write(to: counterpart)
            let plan = try await prepare()
            XCTAssertTrue(try plan.finish(registered: plan.app))
            XCTAssertFalse(files.fileExists(atPath: source.path))
            XCTAssertEqual(try Data(contentsOf: counterpart), data)
        }
    }

    func testLinkedOrMisplacedSourceIsRejectedBeforeInspection() async throws {
        try files.removeItem(at: source)
        try files.createSymbolicLink(at: source, withDestinationURL: counterpart)
        for file in [source, counterpart] {
            do {
                _ = try await mhyPackageCleanup(file: file, dumpDirectory: dump, originalDirectory: original,
                                                originalFile: { _ in nil }, inspect: { _ in
                    XCTFail("Unsafe input must not reach the inspector")
                    throw CancellationError()
                })
                XCTFail("Expected source rejection")
            } catch {}
        }
        XCTAssertEqual(try Data(contentsOf: counterpart), baseline)
    }

    func testOriginalAppearingDuringInstallationIsNotSelected() async throws {
        try files.removeItem(at: counterpart)
        let plan = try await prepare()
        try baseline.write(to: counterpart)
        XCTAssertTrue(try plan.finish(registered: plan.app))
        XCTAssertEqual(try Data(contentsOf: counterpart), baseline)
    }

    func testSameNameSourceReplacementAbortsCleanupEvenWithIdenticalMetadata() async throws {
        let plan = try await prepare()
        try files.moveItem(at: source, to: dump.appendingPathComponent("saved.ipa"))
        try baseline.write(to: source)
        XCTAssertThrowsError(try plan.checkSource())
        XCTAssertFalse(try plan.finish(registered: plan.app))
        XCTAssertEqual(try Data(contentsOf: source), baseline)
        XCTAssertEqual(try Data(contentsOf: counterpart), baseline)
    }

    func testChangedOriginalReportsIncompleteCleanupNotInstallationFailure() async throws {
        let plan = try await prepare()
        let handle = try FileHandle(forWritingTo: counterpart)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data([1]))
        try handle.close()
        XCTAssertFalse(try plan.finish(registered: plan.app))
        XCTAssertFalse(files.fileExists(atPath: source.path))
        XCTAssertTrue(files.fileExists(atPath: counterpart.path))
    }

    func testDirectoryAndLinksAreNotCleanupCandidates() async throws {
        let target = root.appendingPathComponent("target.ipa")
        try baseline.write(to: target)
        try files.removeItem(at: counterpart)
        try files.createSymbolicLink(at: counterpart, withDestinationURL: target)
        var plan = try await prepare()
        XCTAssertTrue(try plan.finish(registered: plan.app))
        XCTAssertTrue(files.fileExists(atPath: counterpart.path))
        try files.removeItem(at: counterpart)
        try files.linkItem(at: target, to: counterpart)
        try baseline.write(to: source)
        plan = try await prepare()
        XCTAssertTrue(try plan.finish(registered: plan.app))
        XCTAssertTrue(files.fileExists(atPath: counterpart.path))
        XCTAssertEqual(try Data(contentsOf: target), baseline)
        try files.removeItem(at: counterpart)
        try files.createDirectory(at: counterpart, withIntermediateDirectories: false)
        let child = counterpart.appendingPathComponent("preserve")
        try baseline.write(to: child)
        try baseline.write(to: source)
        plan = try await prepare()
        XCTAssertTrue(try plan.finish(registered: plan.app))
        XCTAssertEqual(try Data(contentsOf: child), baseline)
    }

    func testLinkedParentAfterSnapshotIsNotFollowed() async throws {
        let plan = try await prepare()
        let moved = root.appendingPathComponent("moved", isDirectory: true)
        try files.moveItem(at: original, to: moved)
        try files.createSymbolicLink(at: original, withDestinationURL: moved)
        XCTAssertFalse(try plan.finish(registered: plan.app))
        XCTAssertEqual(try Data(contentsOf: moved.appendingPathComponent(counterpart.lastPathComponent)), baseline)
    }
}
