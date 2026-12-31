import CryptoKit
import Foundation
import MachO
import Security
import mhyStorage

// PlayCover's self-contained layout, but keep the complete signed framework. A
// detached copy of its binary alone loses the signed Info.plist and resources.
package enum mhyPlayTools {
    package enum Status: Equatable { case absent, managed, updateAvailable, external }

    private static let fm = FileManager.default
    private static let embedded = "Frameworks/PlayTools.framework"
    private static let dependency = "@executable_path/" + embedded + "/PlayTools"
    private static let component = "PlugIns/AKInterface.bundle"
    private static let receipt = "MHYPlayTools.plist"
    private static let unsafeRemoval = mhyError("现有 PlayTools 存在其他依赖或来源不明，无法安全移除。")
    private static let invalidSource = mhyError("内置 PlayTools 组件缺失或签名无效，请重新安装启动器。")

    static func bundledFramework(in resources: Bundle = .module) throws -> URL {
        guard let root = resources.resourceURL?.resolvingSymlinksInPath() else { throw invalidSource }
        let framework = root.appendingPathComponent("PlayTools/PlayTools.framework", isDirectory: true)
        let window = framework.appendingPathComponent(component, isDirectory: true)
        guard mhyPaths.contains(window, under: root), isPrivateFramework(framework), validSignature(framework) else {
            throw invalidSource
        }
        return framework
    }

    private static func isPrivateFramework(_ framework: URL) -> Bool {
        let file = framework.appendingPathComponent("Info.plist")
        guard mhyPaths.contains(file, under: framework), let data = try? Data(contentsOf: file),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return false }
        return info["MHYPrivateStorage"] as? Int == 1
    }

    static func supports(_ feature: String, in game: mhyInstalledGame) -> Bool {
        let file = game.url.appendingPathComponent(embedded + "/Info.plist")
        guard mhyPaths.contains(file, under: game.url), let data = try? Data(contentsOf: file),
              let fields = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return false }
        return fields[feature] as? Bool == true && usesPrivateStorage(game)
    }

    static func supportsDeviceModel(_ game: mhyInstalledGame) -> Bool {
        supports("MHYDeviceModel", in: game)
    }

    package static func supportsPlugins(_ game: mhyInstalledGame) -> Bool {
        supports("MHYApprovedPlugins", in: game)
    }

    static func usesPrivateStorage(_ game: mhyInstalledGame) -> Bool {
        let framework = game.url.appendingPathComponent(embedded)
        let window = game.url.appendingPathComponent(component)
        return isPrivateFramework(framework) && mhyPaths.contains(window, under: game.url) &&
            (try? Header(game).linksPrivateFramework) == true
    }

    // Compare only the runtime owned by a previous launcher installation. A
    // third-party link never establishes permission to replace its resources.
    private static func needsUpdate(_ game: mhyInstalledGame, source: URL) throws -> Bool {
        let marker = game.url.appendingPathComponent(receipt)
        guard mhyPaths.contains(marker, under: game.url) else { return false }
        let hashes = try PropertyListDecoder().decode([String: Data].self, from: Data(contentsOf: marker))
        return try hashes[embedded] != digest(source)
    }

    // Only an eligible, locally signed Catalyst copy in the installer staging area.
    // No second replacement transaction and no mutation of a running or registered app.
    static func installBundledIfNeeded(in game: mhyInstalledGame) throws {
        guard mhyPaths.contains(game.url, under: mhyPaths.playCover),
              game.url.deletingLastPathComponent().lastPathComponent == "Payload" else {
            throw mhyError("自动安装 PlayTools 只处理安装暂存目录中的游戏副本。")
        }
        let header = try Header(game)
        guard header.catalyst, mhyGameOptions.isLocallySigned(game.url) else { return }
        let state = try header.status(in: game)
        guard state == .absent || state == .managed else { return }
        let source = try bundledFramework()
        if state == .managed, try !needsUpdate(game, source: source) { return }
        try editCopy(game, header: header, source: source, upgrading: state == .managed)
    }

    package static func status(_ entry: mhyInstallation) throws -> Status {
        let game = try registeredGame(entry)
        let state = try Header(game).status(in: game)
        if state == .managed, try needsUpdate(game, source: bundledFramework()) { return .updateAvailable }
        return state
    }

    package static func install(to entry: mhyInstallation) async throws -> mhyInstallation {
        try await change(entry, source: bundledFramework())
    }

    package static func remove(from entry: mhyInstallation) async throws -> mhyInstallation {
        try await change(entry, source: nil)
    }

    private static func registeredGame(_ entry: mhyInstallation) throws -> mhyInstalledGame {
        guard try mhyInstallation.load(entry.id) == entry, let game = entry.readyGame else {
            throw mhyError("游戏安装记录或路径已变化，请重新打开游戏设置。")
        }
        return game
    }

    private static func change(_ entry: mhyInstallation, source: URL?) async throws -> mhyInstallation {
        let running = mhyError("请先退出游戏再更改 PlayTools。")
        guard await !mhyRuntime.isRunning(entry.id) else { throw running }
        return try await Task.detached(priority: .userInitiated) {
            let original = try registeredGame(entry)
            let main = try mhyRuntime.launchURL(original)
            _ = try mhyCatalyst.codeCandidates(in: original.url, excluding: main)
            try mhyGameOptions.requireLocalSignature(original.url)
            return try mhyRuntime.replaceBundle(entry.folders, version: entry.version, previous: entry) { copy in
                try fm.copyItem(at: original.url, to: copy)
                let game = mhyInstalledGame(info: original.info, url: copy, scope: copy)
                try game.check()
                let header = try Header(game)
                let status = try header.status(in: game)
                let upgrading: Bool
                if let source, status == .managed {
                    upgrading = try needsUpdate(game, source: source)
                } else { upgrading = false }
                guard upgrading || status == (source == nil ? .managed : .absent) else {
                    throw source == nil ? unsafeRemoval : mhyError("游戏已有 PlayTools，未重复添加。")
                }
                try editCopy(game, header: header, source: source, upgrading: upgrading)
                // replaceBundle rechecks the receipt immediately after this closure.
                guard !DispatchQueue.main.sync(execute: { mhyRuntime.isRunning(entry.id) }) else { throw running }
            }
        }.value
    }

    private static func editCopy(_ game: mhyInstalledGame, header: Header, source: URL?, upgrading: Bool = false) throws {
        let copy = game.url
        let executable = copy.appendingPathComponent(game.info.executable)
        if source != nil && !header.catalyst { throw mhyError("内置 PlayTools 仅支持 Mac Catalyst 游戏。") }
        let scratch = copy.deletingLastPathComponent()
        try checkNestedCode(in: copy, excluding: executable, scratch: scratch)
        try mhyGameOptions.requireLocalSignature(copy)
        if upgrading || source == nil { try removeAssets(in: copy) }
        if let source { try addAssets(from: source, to: copy, scratch: scratch) }
        if !upgrading { try header.apply(to: game, adding: source != nil) }
        try mhyCatalyst.signEditedCopy(copy, executable: executable)
        guard try mhyGameOptions.checkRuntime(game) == (source != nil),
              try Header(game).status(in: game) == (source == nil ? .absent : .managed) else {
            throw mhyError("PlayTools 变更验证失败，已保留原包。")
        }
    }

    private static func validSignature(_ framework: URL) -> Bool {
        let identity = "identifier \"io.playcover.PlayTools\""
        var code: SecStaticCode?
        var requirement: SecRequirement?
        let flags = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures |
                               kSecCSCheckNestedCode | SecCSFlags.noNetworkAccess.rawValue)
        return SecStaticCodeCreateWithPath(framework as CFURL, [], &code) == errSecSuccess &&
            SecRequirementCreateWithString(identity as CFString, [], &requirement) == errSecSuccess &&
            code != nil && requirement != nil && SecStaticCodeCheckValidity(code!, flags, requirement) == errSecSuccess
    }

    // Use only the actual Versions/A directory. Never copy or follow a framework's
    // top-level convenience symlinks, or allow a link anywhere inside the payload.
    private static func payload(_ framework: URL) throws -> URL {
        guard framework.lastPathComponent == "PlayTools.framework", mhyGameFolders.isDirectory(framework) else {
            throw invalidSource
        }
        let versions = framework.appendingPathComponent("Versions")
        guard mhyPaths.contains(versions, under: framework, allowMissing: true) else { throw invalidSource }
        let root = fm.fileExists(atPath: versions.path) ? versions.appendingPathComponent("A") : framework
        let binary = root.appendingPathComponent("PlayTools")
        guard mhyPaths.contains(binary, under: framework), fm.isExecutableFile(atPath: binary.path) else { throw invalidSource }
        _ = try mhyCatalyst.codeCandidates(in: root, excluding: binary)
        return root
    }

    private static func checkNestedCode(in root: URL, excluding main: URL, scratch: URL) throws {
        for file in try mhyCatalyst.codeCandidates(in: root, excluding: main) {
            var referenced = false
            func inspect(_ file: URL, under scope: URL) throws -> mhyMachO? {
                try mhyMachO.read(file, main: false, under: scope) { if isPlayTools($0) { referenced = true } }
            }
            var kind = try inspect(file, under: root)
            if case .universal = kind {
                let temp = scratch.appendingPathComponent(UUID().uuidString)
                defer { try? fm.removeItem(at: temp) }
                try mhyCatalyst.thinARM64(file, to: temp)
                kind = try inspect(temp, under: scratch)
            }
            guard !referenced else { throw unsafeRemoval }
            if let kind, case .desktop = kind { continue }
            if kind != nil { throw mhyError("游戏内含不支持的嵌入代码，已保留原包。") }
        }
    }

    private static func addAssets(from source: URL, to app: URL, scratch: URL) throws {
        let root = try payload(source)
        var owned = [String: Data]()
        func copy(_ item: URL, as name: String) throws -> URL {
            let target = app.appendingPathComponent(name)
            guard mhyPaths.contains(item, under: root), mhyPaths.contains(target, under: app, allowMissing: true),
                  !fm.fileExists(atPath: target.path) else { throw mhyError("游戏内已有同名文件或无效路径，未覆盖。") }
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: item, to: target)
            return target
        }
        let framework = try copy(root, as: embedded)
        let binary = framework.appendingPathComponent("PlayTools")
        try checkNestedCode(in: framework, excluding: binary, scratch: scratch)
        guard validSignature(framework) else { throw invalidSource }
        if case .universal = try mhyMachO.read(binary, main: false, under: framework) {
            let thin = scratch.appendingPathComponent(UUID().uuidString)
            defer { try? fm.removeItem(at: thin) }
            try mhyCatalyst.thinARM64(binary, to: thin)
            // Keep the file's original permissions and extended attributes.
            try Data(contentsOf: thin, options: .mappedIfSafe).write(to: binary)
        }
        guard case .desktop = try mhyMachO.read(binary, main: false, under: framework, dylibOnly: true),
              validSignature(framework) else { throw invalidSource }
        owned[embedded] = try digest(framework)
        let plugin = root.appendingPathComponent(component)
        if fm.fileExists(atPath: plugin.path) {
            let target = try copy(plugin, as: component)
            try mhyCatalyst.verifySignature(target)
            owned[component] = try digest(target)
        }
        let resources = root.appendingPathComponent("Resources")
        let directory = fm.fileExists(atPath: resources.path) ? resources : root
        for locale in try fm.contentsOfDirectory(atPath: directory.path) where locale.hasSuffix(".lproj") {
            let name = locale + "/Playtools.strings"
            let item = directory.appendingPathComponent(name)
            if fm.fileExists(atPath: item.path) { owned[name] = try digest(copy(item, as: name)) }
        }
        try PropertyListEncoder().encode(owned).write(to: app.appendingPathComponent(receipt), options: .withoutOverwriting)
    }

    private static func removeAssets(in app: URL) throws {
        let marker = app.appendingPathComponent(receipt)
        // PlayCover's pre-existing link is detachable only; never claim ownership
        // of resources installed by someone else, including shared frameworks.
        guard fm.fileExists(atPath: marker.path) else { return }
        guard mhyPaths.contains(marker, under: app),
              let owned = try? PropertyListDecoder().decode([String: Data].self, from: Data(contentsOf: marker)),
              owned[embedded] != nil else { throw unsafeRemoval }
        for (path, expected) in owned {
            let parts = path.components(separatedBy: "/")
            let locale = parts.count == 2 && parts[0].hasSuffix(".lproj") && parts[1] == "Playtools.strings"
            let url = app.appendingPathComponent(path)
            guard path == embedded || path == component || locale, mhyPaths.contains(url, under: app),
                  try digest(url) == expected else { throw mhyError("PlayTools 的配套文件已变化，未删除。") }
            try fm.removeItem(at: url)
        }
        try fm.removeItem(at: marker)
    }

    // Include every child name and content, so even an extra file in a previously
    // deployed bundle prevents its recursive removal. Links were rejected above.
    static func digest(_ item: URL) throws -> Data {
        let values = try item.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .fileSizeKey])
        var hash = SHA256()
        if values.isDirectory == true {
            hash.update(data: Data([1]))
            for name in try fm.contentsOfDirectory(atPath: item.path).sorted() {
                hash.update(data: Data(name.utf8) + Data([0]))
                hash.update(data: try digest(item.appendingPathComponent(name)))
            }
        } else {
            guard values.isRegularFile == true, (values.fileSize ?? Int.max) <= 128 * 1024 * 1024 else { throw invalidSource }
            hash.update(data: Data([0]))
            hash.update(data: try Data(contentsOf: item, options: .mappedIfSafe))
        }
        return Data(hash.finalize())
    }

    private static func isPlayTools(_ path: String) -> Bool {
        path.hasSuffix("/PlayTools.framework/PlayTools") || path.hasSuffix("/PlayTools.dylib")
    }

    // There is deliberately no configurable load path or standalone file editor.
    // Only the registered copy's final dependency can change; earlier library
    // ordinals, segment offsets, and code/data bytes must remain untouched.
    private struct Header {
        let catalyst: Bool
        private let bytes: Data
        private let count: UInt32
        private let links: [(name: String, range: Range<Int>)]
        private let firstSection: Int
        private static let invalid = mhyError("游戏入口不支持安全更改 PlayTools，已保留原包。")

        init(_ game: mhyInstalledGame) throws {
            let main = game.url.appendingPathComponent(game.info.executable)
            try mhyRuntime.validate(main, under: game.url)
            let handle = try FileHandle(forReadingFrom: main)
            defer { try? handle.close() }
            func word(_ data: Data, _ offset: Int) -> UInt32 {
                data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self) }
            }
            guard let head = try handle.read(upToCount: 32), head.count == 32 else { throw Self.invalid }
            let length = Int(word(head, 20))
            count = word(head, 16)
            guard length > 0, length < 16 * 1024 * 1024,
                  let data = try handle.read(upToCount: length), data.count == length,
                  case .desktop = try mhyMachO.parse(data, count: count) else { throw Self.invalid }
            var offset = 0, first = Int.max
            var isCatalyst = false
            var libraries = [(String, Range<Int>)]()
            while offset < length {
                let cmd = word(data, offset), size = Int(word(data, offset + 4))
                switch cmd {
                case UInt32(LC_BUILD_VERSION):
                    isCatalyst = word(data, offset + 8) == UInt32(PLATFORM_MACCATALYST)
                case UInt32(LC_LOAD_DYLIB), LC_LOAD_WEAK_DYLIB, LC_REEXPORT_DYLIB, LC_LOAD_UPWARD_DYLIB, UInt32(LC_LAZY_LOAD_DYLIB):
                    guard size >= 24 else { throw Self.invalid }
                    let start = Int(word(data, offset + 8))
                    guard (24..<size).contains(start), let end = data[(offset + start)..<(offset + size)].firstIndex(of: 0),
                          let name = String(data: data[(offset + start)..<end], encoding: .utf8) else { throw Self.invalid }
                    libraries.append((name, offset..<(offset + size)))
                case UInt32(LC_SEGMENT_64):
                    guard size >= 72 else { throw Self.invalid }
                    let sections = Int(word(data, offset + 64))
                    guard sections <= (size - 72) / 80 else { throw Self.invalid }
                    for index in 0..<sections {
                        let position = Int(word(data, offset + 72 + index * 80 + 48))
                        if position > 0 { first = min(first, position) }
                    }
                default: break
                }
                offset += size
            }
            catalyst = isCatalyst
            links = libraries
            firstSection = first
            bytes = data
        }

        var linksPrivateFramework: Bool {
            links.filter { isPlayTools($0.name) }.map(\.name) == [dependency]
        }

        func status(in game: mhyInstalledGame) throws -> Status {
            let matches = links.filter { isPlayTools($0.name) }
            let marker = game.url.appendingPathComponent(receipt)
            guard mhyPaths.contains(marker, under: game.url, allowMissing: true) else { throw unsafeRemoval }
            let tracked = fm.fileExists(atPath: marker.path)
            if matches.isEmpty { return tracked ? .external : .absent }
            guard matches.count == 1, let link = matches.first, link.range == links.last?.range,
                  try mhyGameOptions.checkRuntime(game) else { return .external }
            if tracked { return link.name == dependency ? .managed : .external }
            guard link.name == "@executable_path/Frameworks/PlayTools.dylib",
                  unusedByMain(game) else { return .external }
            return .managed
        }

        // Only pre-existing PlayCover links need an import check. MacOS's dyld
        // reader handles both chained fixups and legacy bindings. Fail closed
        // when it cannot prove there are no imports/re-exports from PlayTools.
        private func unusedByMain(_ game: mhyInstalledGame) -> Bool {
            let task = Process(), pipe = Pipe()
            task.executableURL = URL(fileURLWithPath: "/usr/bin/dyld_info")
            task.currentDirectoryURL = mhyPaths.playCover
            task.environment = ["PATH": "/usr/bin:/bin", "HOME": mhyPaths.root.path]
            task.arguments = ["-arch", "arm64", "-imports", "-exports", game.url.appendingPathComponent(game.info.executable).path]
            task.standardInput = FileHandle.nullDevice
            task.standardOutput = pipe
            task.standardError = FileHandle.nullDevice
            do { try task.run() } catch { return false }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            task.waitUntilExit()
            let report = String(decoding: data, as: UTF8.self).split(separator: "\n").dropFirst()
            return task.terminationStatus == 0 && report.contains { $0.contains("-imports:") } &&
                report.contains { $0.contains("-exports:") } && !report.contains { $0.localizedCaseInsensitiveContains("playtools") }
        }

        func apply(to game: mhyInstalledGame, adding: Bool) throws {
            let handle = try FileHandle(forUpdating: game.url.appendingPathComponent(game.info.executable))
            defer { try? handle.close() }
            guard let last = links.last else { throw Self.invalid }
            var edited = bytes
            if adding {
                let size = (24 + dependency.utf8.count + 1 + 7) & ~7
                guard firstSection != Int.max, 32 + bytes.count + size <= firstSection else {
                    throw mhyError("游戏入口没有足够的预留空间，未添加 PlayTools。")
                }
                try handle.seek(toOffset: UInt64(32 + bytes.count))
                guard try handle.read(upToCount: size) == Data(count: size) else { throw Self.invalid }
                let fields: [UInt32] = [UInt32(LC_LOAD_DYLIB), UInt32(size), 24, 0, 0, 0]
                var command = fields.withUnsafeBytes { Data($0) } + Data(dependency.utf8)
                command.append(Data(count: size - command.count))
                edited.insert(contentsOf: command, at: last.range.upperBound)
            } else {
                guard isPlayTools(last.name), unusedByMain(game) else { throw unsafeRemoval }
                edited.removeSubrange(last.range)
            }
            let header = [adding ? count + 1 : count - 1, UInt32(edited.count)]
            if !adding { edited.append(Data(count: bytes.count - edited.count)) }
            try handle.seek(toOffset: 16)
            try handle.write(contentsOf: header.withUnsafeBytes { Data($0) })
            try handle.seek(toOffset: 32)
            try handle.write(contentsOf: edited)
        }
    }
}
