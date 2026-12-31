import Foundation
import MachO
import mhyStorage

// Installation may prepare an iOS device build. Launch and repair may only inspect it.
enum mhyMachO {
    case universal
    case desktop
    case iOS(swiftUIKit: Bool)

    private static let invalid = mhyError("游戏入口格式无效。")

    static func read(_ url: URL, main: Bool, under scope: URL = mhyPaths.root,
                     dylibOnly: Bool = false, dependency: (String) -> Void = { _ in }) throws -> Self? {
        guard mhyPaths.contains(url, under: scope) else { throw mhyError("游戏入口路径无效。") }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let header = try file.read(upToCount: 32) ?? Data()
        guard header.count >= 4 else { return nil }
        switch word(header, 0) {
        case FAT_CIGAM, FAT_MAGIC, FAT_CIGAM_64, FAT_MAGIC_64: return .universal
        case MH_MAGIC_64: break
        default: return nil // Non-code files in the app can also lack a file extension.
        }
        guard header.count == 32, word(header, 4) == UInt32(CPU_TYPE_ARM64) else {
            throw mhyError("需要 Apple Silicon 兼容的游戏包。")
        }
        let type = word(header, 12)
        guard !main || type == MH_EXECUTE, !dylibOnly || type == MH_DYLIB else { throw invalid }
        guard type == MH_EXECUTE || type == MH_DYLIB || type == MH_BUNDLE else { return nil }
        let size = Int(word(header, 20))
        guard size > 0, size < 16 * 1024 * 1024,
              let commands = try file.read(upToCount: size), commands.count == size else { throw invalid }
        return try parse(commands, count: word(header, 16), dependency: dependency)
    }

    private static func word(_ bytes: Data, _ offset: Int) -> UInt32 {
        bytes.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self) }
    }

    static func parse(_ commands: Data, count: UInt32, dependency: (String) -> Void = { _ in }) throws -> Self {
        var offset = 0
        var platforms = Set<Int32>()
        var swiftUIKit = false
        for _ in 0..<count {
            guard offset + 8 <= commands.count else { throw invalid }
            let command = word(commands, offset)
            let size = Int(word(commands, offset + 4))
            guard size >= 8, size.isMultiple(of: 8), offset + size <= commands.count else { throw invalid }
            switch command {
            case UInt32(LC_ENCRYPTION_INFO_64), UInt32(LC_ENCRYPTION_INFO):
                guard size >= 24 else { throw invalid }
                guard word(commands, offset + 16) == 0 else {
                    throw mhyError("此 IPA 受保护，已保留原包。仅支持已授权、无需解密的本地安装包。")
                }
            case UInt32(LC_BUILD_VERSION):
                guard size >= 24, Int(word(commands, offset + 20)) <= (size - 24) / 8 else { throw invalid }
                platforms.insert(Int32(bitPattern: word(commands, offset + 8)))
            case UInt32(LC_VERSION_MIN_IPHONEOS), UInt32(LC_VERSION_MIN_MACOSX):
                guard size >= 16 else { throw invalid }
                platforms.insert(command == LC_VERSION_MIN_IPHONEOS ? PLATFORM_IOS : PLATFORM_MACOS)
            case UInt32(LC_VERSION_MIN_TVOS), UInt32(LC_VERSION_MIN_WATCHOS):
                throw mhyError("不支持 tvOS 或 watchOS 安装包。")
            case UInt32(LC_LOAD_DYLIB), LC_LOAD_WEAK_DYLIB:
                guard size >= 24 else { throw invalid }
                let start = Int(word(commands, offset + 8))
                guard start >= 24, start < size else { throw invalid }
                let bytes = commands[(offset + start)..<(offset + size)]
                guard let end = bytes.firstIndex(of: 0) else { throw invalid }
                let name = String(decoding: bytes[..<end], as: UTF8.self)
                if name == "@rpath/libswiftUIKit.dylib" { swiftUIKit = true }
                dependency(name)
            default: break
            }
            offset += size
        }
        guard offset == commands.count else { throw invalid }
        if platforms == [PLATFORM_IOS] { return .iOS(swiftUIKit: swiftUIKit) }
        guard !platforms.isEmpty, platforms.isSubset(of: [PLATFORM_MACOS, PLATFORM_MACCATALYST]) else {
            throw mhyError("不支持此运行平台。请选择 ARM64 iOS 真机、macOS 或 Mac Catalyst 安装包。")
        }
        return .desktop
    }
}
