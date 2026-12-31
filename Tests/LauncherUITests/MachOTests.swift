import Foundation
import MachO
import XCTest
@testable import mhyPlayCore

final class MachOTests: XCTestCase {
    private func words(_ fields: UInt32...) -> Data {
        fields.withUnsafeBytes { Data($0) }
    }

    private func build(_ platform: Int32) -> Data {
        words(UInt32(LC_BUILD_VERSION), 24, UInt32(platform), 0, 0, 0)
    }

    func testDeviceAndLegacyVersionsAreInstallOnly() throws {
        let old = words(UInt32(LC_VERSION_MIN_IPHONEOS), 16, 0, 0)
        for command in [build(PLATFORM_IOS), old] {
            guard case .iOS(swiftUIKit: false) = try mhyMachO.parse(command, count: 1) else {
                return XCTFail("iOS must require preparation")
            }
        }
        for command in [build(PLATFORM_MACOS), build(PLATFORM_MACCATALYST),
                        words(UInt32(LC_VERSION_MIN_MACOSX), 16, 0, 0)] {
            guard case .desktop = try mhyMachO.parse(command, count: 1) else {
                return XCTFail("Already compatible: do not convert")
            }
        }
    }

    func testRefusesProtectedCodeRegardlessOfPlatformCommandOrder() {
        let protection = words(UInt32(LC_ENCRYPTION_INFO_64), 24, 4096, 4096, 1, 0)
        for command in [build(PLATFORM_IOS), build(PLATFORM_MACCATALYST)] {
            for data in [protection + command, command + protection] {
                XCTAssertThrowsError(try mhyMachO.parse(data, count: 2)) {
                    XCTAssertTrue($0.localizedDescription.contains("受保护"))
                }
            }
        }
    }

    func testUnsupportedAndMalformedPlatformsFailClosed() {
        let valid = build(PLATFORM_IOS)
        for data in [build(PLATFORM_IOSSIMULATOR), build(PLATFORM_TVOS), Data(), valid.dropLast(),
                     words(UInt32(LC_BUILD_VERSION), 24, UInt32(PLATFORM_IOS), 0, 0, 2)] {
            XCTAssertThrowsError(try mhyMachO.parse(data, count: 1))
        }
        for extra in [words(UInt32(LC_ENCRYPTION_INFO_64), 8), build(PLATFORM_MACOS), words(0, 0)] {
            XCTAssertThrowsError(try mhyMachO.parse(valid + extra, count: 2))
        }
        XCTAssertThrowsError(try mhyMachO.parse(valid, count: 0))
    }

    func testOnlyMatchingUIKitLoadCommandsNeedPathAdjustment() throws {
        for command in [UInt32(LC_LOAD_DYLIB), LC_LOAD_WEAK_DYLIB] {
            let load = words(command, 56, 24, 0, 0, 0)
            for lib in ["@rpath/libswiftUIKit.dylib", "@rpath/Other.dylib"] {
                let name = Data(lib.utf8) + Data(count: 32 - lib.utf8.count)
                let commands = build(PLATFORM_IOS) + load + name
                guard case .iOS(let needsUIKit) = try mhyMachO.parse(commands, count: 2) else {
                    return XCTFail("Expected iOS device image")
                }
                XCTAssertEqual(needsUIKit, lib.contains("swiftUIKit"))
            }
        }
    }
}
