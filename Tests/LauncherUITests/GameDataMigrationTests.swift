import Darwin
import Foundation
import XCTest
import mhyStorage
@testable import mhyPlayCore

final class GameDataMigrationTests: XCTestCase {
    private func isolatedHome() throws -> URL {
        let home = FileManager.default.homeDirectoryForCurrentUser
        try XCTSkipUnless(home.lastPathComponent.hasPrefix("launcher-ui."),
                          "Run tests with a fresh CFFIXED_USER_HOME launcher-ui.XXXXXX home")
        let resolved: URL = home.path.withCString { path in
            guard let real = realpath(path, nil) else { return home }
            defer { free(real) }
            return URL(fileURLWithPath: String(cString: real), isDirectory: true)
        }
        return resolved
    }

    private func makeDirectories(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    private func write(_ text: String, to url: URL) throws {
        try makeDirectories(url.deletingLastPathComponent())
        try Data(text.utf8).write(to: url)
    }

    func testPrefersContainersAndCopiesContainerDataOnly() throws {
        let home = try isolatedHome()
        let id = "com.miHoYo.Test-" + UUID().uuidString
        let container = home.appendingPathComponent("Library/Containers/" + id, isDirectory: true)
        let support = home.appendingPathComponent("Library/Application Support/" + id, isDirectory: true)
        let target = mhyGameDataMigration.containerDirectory(for: id)
        defer {
            try? FileManager.default.removeItem(at: container)
            try? FileManager.default.removeItem(at: support)
            try? FileManager.default.removeItem(at: target)
        }
        try write("container-save", to: container.appendingPathComponent("Data/Documents/save.txt"))
        try write("support-save", to: support.appendingPathComponent("Documents/other.txt"))
        try makeDirectories(target.appendingPathComponent("Data", isDirectory: true))

        let source = try XCTUnwrap(mhyGameDataMigration.source(for: id, home: home))
        XCTAssertEqual(source.location, .containers)
        XCTAssertEqual(source.directory.standardizedFileURL, container.standardizedFileURL)
        try mhyGameDataMigration.migrate(id: id, from: source)

        let migrated = target.appendingPathComponent("Data/Documents/save.txt")
        XCTAssertEqual(try String(contentsOf: migrated, encoding: .utf8), "container-save")
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.appendingPathComponent("Data/Documents/other.txt").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: container.appendingPathComponent("Data/Documents/save.txt").path))
    }

    func testFallsBackToApplicationSupportFlatData() throws {
        let home = try isolatedHome()
        let id = "com.miHoYo.Test-" + UUID().uuidString
        let support = home.appendingPathComponent("Library/Application Support/" + id, isDirectory: true)
        let target = mhyGameDataMigration.containerDirectory(for: id)
        defer {
            try? FileManager.default.removeItem(at: support)
            try? FileManager.default.removeItem(at: target)
        }
        try write("flat-save", to: support.appendingPathComponent("Documents/flat.txt"))
        try makeDirectories(target.appendingPathComponent("Data", isDirectory: true))

        let source = try XCTUnwrap(mhyGameDataMigration.source(for: id, home: home))
        XCTAssertEqual(source.location, .applicationSupport)
        try mhyGameDataMigration.migrate(id: id, from: source)

        let migrated = target.appendingPathComponent("Data/Documents/flat.txt")
        XCTAssertEqual(try String(contentsOf: migrated, encoding: .utf8), "flat-save")
    }

    func testIgnoresEmptyOrMetadataOnlyDirectories() throws {
        let home = try isolatedHome()
        let id = "com.miHoYo.Test-" + UUID().uuidString
        let empty = home.appendingPathComponent("Library/Containers/" + id, isDirectory: true)
        let metadata = home.appendingPathComponent("Library/Application Support/" + id, isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: empty)
            try? FileManager.default.removeItem(at: metadata)
        }
        try makeDirectories(empty)
        try write("metadata", to: metadata.appendingPathComponent(".com.apple.containermanagerd.metadata.plist"))
        XCTAssertNil(mhyGameDataMigration.source(for: id, home: home))
    }
}
