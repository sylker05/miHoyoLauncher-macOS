import Foundation
import XCTest
import mhyCore
import mhyStorage
@testable import mhy

final class AccountLogoutTests: XCTestCase {
    private var directories: [URL] = []

    override func tearDown() {
        for directory in directories {
            try? FileManager.default.removeItem(at: directory)
        }
        directories.removeAll()
        super.tearDown()
    }

    private func temporaryAccountDirectory() throws -> URL {
        let directory = mhyPaths.accounts.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try mhyPaths.create(directory)
        directories.append(directory)
        return directory
    }

    private func serviceBinary() throws -> URL {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let bundle = root.appendingPathComponent(
            ".build/out/Products/Debug/miHoYoLauncher_mhyCore.bundle/Contents/Resources/service")
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: bundle.path))
        return bundle
    }

    func testSignedOutProfileDecodesLegacyAndStaysHidden() throws {
        let legacy = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
        <key>accounts</key><array><dict>
        <key>id</key><string>11111111-1111-1111-1111-111111111111</string>
        <key>email</key><string>player@example.com</string>
        </dict></array>
        <key>game</key><integer>0</integer><key>interval</key><real>5</real><key>expanded</key><false/>
        <key>backgrounds</key><dict/>
        </dict></plist>
        """
        var preferences = try PropertyListDecoder().decode(mhyPreferences.self, from: Data(legacy.utf8))
        XCTAssertEqual(preferences.accounts.count, 1)
        XCTAssertNil(preferences.accounts[0].signedOut)
        XCTAssertFalse(preferences.accounts[0].needsLogin)

        preferences.accounts[0].signedOut = true
        preferences.selected = nil
        let saved = try PropertyListEncoder().encode(preferences)
        let reloaded = try PropertyListDecoder().decode(mhyPreferences.self, from: saved)
        XCTAssertEqual(reloaded.accounts[0].signedOut, true)
        XCTAssertTrue(reloaded.accounts[0].needsLogin)
        XCTAssertNil(reloaded.selected)
    }

    func testLaunchReusesSignedOutServiceOnSameAccountDirectory() async throws {
        let directory = try temporaryAccountDirectory()
        let owned = try await mhyService.launch(dataDirectory: directory, expectedEmail: "player@example.com")
        defer { owned.terminate() }
        let state = try await owned.state()
        XCTAssertNil(state.account)

        let reused = try await mhyService.launch(dataDirectory: directory, expectedEmail: "player@example.com")
        XCTAssertTrue(reused.isShared)
        let reusedState = try await reused.state()
        XCTAssertNil(reusedState.account)
    }

    func testLaunchCleansOrphanedServiceFromExitedLauncher() async throws {
        let directory = try temporaryAccountDirectory()
        let binary = try serviceBinary()
        // Pick a port outside the default first choice so the fresh service is easy to distinguish.
        let port: UInt16 = 18119
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.arguments = ["-c",
            "exec \"$0\" --http 127.0.0.1:\(port) --https off --data \"$1\" "
            + "</dev/null >/dev/null 2>&1 &",
            binary.path, directory.path]
        try shell.run()
        shell.waitUntilExit()

        let lock = directory.appendingPathComponent(".lock")
        var orphanPID: Int32 = 0
        let deadline = Date().addingTimeInterval(6)
        while Date() < deadline {
            let lsof = Process()
            lsof.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
            lsof.arguments = ["-t", lock.path]
            let pipe = Pipe()
            lsof.standardOutput = pipe
            lsof.standardError = FileHandle.nullDevice
            try lsof.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            lsof.waitUntilExit()
            if let pid = Int32(String(decoding: data, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)) {
                let health = Process()
                health.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
                health.arguments = ["-fsS", "--max-time", "1", "http://127.0.0.1:\(port)/api/state"]
                health.standardOutput = FileHandle.nullDevice
                health.standardError = FileHandle.nullDevice
                try? health.run()
                health.waitUntilExit()
                if health.terminationStatus == 0 {
                    orphanPID = pid
                    break
                }
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        let pid = try XCTUnwrap(orphanPID > 0 ? orphanPID : nil)
        defer {
            if kill(pid, 0) == 0 { kill(pid, SIGKILL) }
        }
        // The shell exited, so launchd owns the leftover service.
        let parent = Process()
        parent.executableURL = URL(fileURLWithPath: "/bin/ps")
        parent.arguments = ["-o", "ppid=", "-p", String(pid)]
        let parentPipe = Pipe()
        parent.standardOutput = parentPipe
        try parent.run()
        let parentData = parentPipe.fileHandleForReading.readDataToEndOfFile()
        parent.waitUntilExit()
        XCTAssertEqual(Int32(String(decoding: parentData, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)), 1)

        let launched = try await mhyService.launch(dataDirectory: directory, expectedEmail: "player@example.com")
        defer { launched.terminate() }
        XCTAssertFalse(launched.isShared)
        let state = try await launched.state()
        XCTAssertNil(state.account)
        XCTAssertNotEqual(kill(pid, 0), 0, "orphaned service should be terminated before starting a fresh one")
    }
}
