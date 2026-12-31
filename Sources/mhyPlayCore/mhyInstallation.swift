import Foundation
import mhyStorage

// The two editable paths are parent directories. Only the child named for this
// bundle belongs to the game; never move or delete the selected parent itself.
package struct mhyGameFolders: Equatable {
    package enum Kind: String, CaseIterable { case applications = "Applications", containers = "Containers" }
    let id: String
    package var applications = mhyPaths.applications
    package var containers = mhyPaths.containers

    package func parent(_ kind: Kind) -> URL { kind == .applications ? applications : containers }
    package func item(_ kind: Kind) -> URL {
        parent(kind).appendingPathComponent(id + (kind == .applications ? ".app" : ""), isDirectory: true)
    }
    var bundle: URL { item(.applications) }
    var directory: URL { item(.containers) }

    static func isDirectory(_ url: URL) -> Bool {
        var directory: ObjCBool = false
        return mhyPaths.contains(url, under: url) &&
            FileManager.default.fileExists(atPath: url.path, isDirectory: &directory) && directory.boolValue
    }

    var hasContainer: Bool {
        Self.isDirectory(directory) && FileManager.default.isReadableFile(atPath: directory.path) &&
            FileManager.default.isWritableFile(atPath: directory.path)
    }

    // Relocation and uninstall own the whole container. Only the game's home is
    // nested under Data. Do not shadow an older, populated flat home on upgrade.
    var dataDirectory: URL { directory.appendingPathComponent("Data", isDirectory: true) }

    func prepareContainer() throws -> (home: URL, temporary: URL) {
        try mhyPaths.require(directory)
        guard hasContainer else { throw mhyError("找不到 Containers 路径，请先填写。") }
        let fm = FileManager.default
        try mhyPaths.require(dataDirectory, allowMissing: true)
        let home: URL
        if fm.fileExists(atPath: dataDirectory.path) {
            guard Self.isDirectory(dataDirectory), fm.isReadableFile(atPath: dataDirectory.path),
                  fm.isWritableFile(atPath: dataDirectory.path) else {
                throw mhyError("游戏的 Data 目录无效或不可读写。")
            }
            home = dataDirectory
        } else if try fm.contentsOfDirectory(atPath: directory.path).contains(where: { !$0.hasPrefix(".") }) {
            home = directory
        } else {
            try mhyPaths.create(dataDirectory)
            home = dataDirectory
        }
        let temp = home.appendingPathComponent("tmp", isDirectory: true)
        for path in [temp, home.appendingPathComponent("Documents"),
                     home.appendingPathComponent("Library/Preferences"),
                     home.appendingPathComponent("Library/Application Support")] {
            try mhyPaths.create(path)
        }
        return (home, temp)
    }
}

// Keep the receipt on the internal disk. Existing receipts have no overrides or
// volume UUID; they continue to use the original device/inode and default paths.
package struct mhyInstallation: Codable, Equatable {
    package let id: String
    package let version: String
    private let device: UInt64
    private let inode: UInt64
    private let volume: String?
    private let applicationsPath: String?
    private let containersPath: String?

    package var folders: mhyGameFolders {
        var paths = mhyGameFolders(id: id)
        if let applicationsPath { paths.applications = URL(fileURLWithPath: applicationsPath, isDirectory: true) }
        if let containersPath { paths.containers = URL(fileURLWithPath: containersPath, isDirectory: true) }
        return paths
    }

    static func receiptURL(_ id: String) -> URL {
        mhyPaths.installations.appendingPathComponent(id + ".plist", isDirectory: false)
    }

    static func load(_ id: String) throws -> Self? {
        guard !id.isEmpty, !id.hasPrefix("."), !id.contains(".."),
              id.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" }) else {
            throw mhyError("游戏标识无效。")
        }
        let url = receiptURL(id)
        try mhyPaths.require(url, allowMissing: true)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let saved = try PropertyListDecoder().decode(Self.self, from: Data(contentsOf: url))
        guard saved.id == id, [saved.applicationsPath, saved.containersPath].compactMap({ $0 }).allSatisfy({
            $0.hasPrefix("/") && !$0.contains("\0") && !$0.split(separator: "/").contains("..")
        }) else { throw mhyError("游戏安装记录无效。") }
        return saved
    }

    package static func all() -> [Self] {
        guard mhyPaths.contains(mhyPaths.installations),
              let names = try? FileManager.default.contentsOfDirectory(atPath: mhyPaths.installations.path) else { return [] }
        return names.filter { $0.hasSuffix(".plist") }.compactMap { try? load(String($0.dropLast(6))) }
    }

    // The Applications folder is authoritative: an app that is already there
    // without a receipt (records cleared, restored backup, manual copy) is still an
    // installed game. Adopt it instead of making the library claim it is missing.
    @discardableResult
    package static func adoptExisting(in directory: URL = mhyPaths.applications) -> [Self] {
        let fm = FileManager.default
        guard directory.standardizedFileURL.path == mhyPaths.applications.path,
              mhyPaths.contains(directory),
              let names = try? fm.contentsOfDirectory(atPath: directory.path) else { return [] }
        var adopted: [Self] = []
        for name in names.sorted() where name.hasSuffix(".app") && !name.hasPrefix(".") {
            let bundle = directory.appendingPathComponent(name, isDirectory: true)
            guard mhyPaths.contains(bundle), let info = try? mhyAppInfo.read(bundle),
                  name == info.id + ".app",
                  (try? mhyInstalledGame(info: info, url: bundle).check()) != nil else { continue }
            guard !fm.fileExists(atPath: receiptURL(info.id).path) else { continue }
            var paths = mhyGameFolders(id: info.id)
            paths.applications = directory
            do {
                // A restored app may not have its data directory yet; seed it like a new install.
                if !fm.fileExists(atPath: paths.directory.path) {
                    try mhyPaths.create(paths.dataDirectory)
                }
                let entry = try record(paths, version: info.version)
                try entry.save()
                adopted.append(entry)
            } catch {
                continue
            }
        }
        return adopted
    }

    /// Installed games known to the launcher, first adopting valid apps that exist
    /// in `Applications` without an installation receipt.
    package static func discover() -> [Self] {
        _ = adoptExisting()
        return all()
    }

    private static func volumeID(_ url: URL) -> String? {
        try? url.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
    }

    static func record(_ paths: mhyGameFolders, version: String) throws -> Self {
        try mhyPaths.require(paths.bundle)
        try mhyPaths.require(paths.directory)
        guard mhyGameFolders.isDirectory(paths.bundle), paths.hasContainer else {
            throw mhyError("无法确认游戏安装目录。")
        }
        let attributes = try FileManager.default.attributesOfItem(atPath: paths.bundle.path)
        guard let device = attributes[.systemNumber] as? NSNumber,
              let inode = attributes[.systemFileNumber] as? NSNumber else {
            throw mhyError("无法确认游戏安装来源。")
        }
        let entry = Self(id: paths.id, version: version, device: device.uint64Value, inode: inode.uint64Value,
                         volume: volumeID(paths.bundle),
                         applicationsPath: paths.applications.path == mhyPaths.applications.path ? nil : paths.applications.path,
                         containersPath: paths.containers.path == mhyPaths.containers.path ? nil : paths.containers.path)
        guard entry.readyGame != nil else { throw mhyError("游戏安装验证失败。") }
        return entry
    }

    func save() throws {
        let url = Self.receiptURL(id)
        try mhyPaths.require(url, allowMissing: true)
        try PropertyListEncoder().encode(self).write(to: url, options: .atomic)
    }

    // A remounted volume can have a different device number. Never trust a new
    // application solely because it happens to have the same filename or ID.
    private func registeredApp(at bundle: URL) -> mhyInstalledGame? {
        guard mhyGameFolders.isDirectory(bundle),
              let attributes = try? FileManager.default.attributesOfItem(atPath: bundle.path),
              (attributes[.systemFileNumber] as? NSNumber)?.uint64Value == inode else { return nil }
        if let volume {
            guard Self.volumeID(bundle) == volume else { return nil }
        } else if (attributes[.systemNumber] as? NSNumber)?.uint64Value != device { return nil }
        guard let info = try? mhyAppInfo.read(bundle, under: bundle), info.id == id, info.version == version else { return nil }
        let game = mhyInstalledGame(info: info, url: bundle, scope: bundle)
        return (try? game.check()) != nil ? game : nil
    }

    package var application: mhyInstalledGame? { registeredApp(at: folders.bundle) }
    // Keep legacy receipts so an explicit move back into the launcher is possible.
    package var readyGame: mhyInstalledGame? {
        guard mhyPaths.contains(folders.bundle), mhyPaths.contains(folders.directory), folders.hasContainer else { return nil }
        return application
    }

    private func resolve(_ kind: mhyGameFolders.Kind, _ input: String) throws -> URL {
        let missing = mhyError("找不到路径，请先填写。")
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix("/") || text.hasPrefix("~/"), !text.contains("\0"),
              !text.split(separator: "/").contains("..") else { throw missing }
        let target = URL(fileURLWithPath: (text as NSString).expandingTildeInPath, isDirectory: true)
        guard mhyPaths.contains(target, allowMissing: true) else {
            throw mhyError("请在 miHoyoLauncher 目录内选择不含链接的路径。")
        }
        guard mhyGameFolders.isDirectory(target) else { throw missing }
        let source = folders.item(kind)
        let child = target.appendingPathComponent(source.lastPathComponent, isDirectory: true)
        let validSource = kind == .applications ? application != nil : folders.hasContainer
        if child.path == source.path {
            guard validSource else { throw missing }
            return target
        }
        for item in [folders.bundle, folders.directory] {
            guard target.path != item.path, !target.path.hasPrefix(item.path + "/") else {
                throw mhyError("不能将游戏移入自身目录。")
            }
        }
        guard mhyPaths.contains(child, under: target, allowMissing: true) else {
            throw mhyError("请选择不含链接的目录。")
        }
        if FileManager.default.fileExists(atPath: child.path) {
            // Reconnect a moved directory, but never merge or overwrite two copies.
            if kind == .applications {
                guard registeredApp(at: child) != nil else { throw mhyError("此目录中的应用与安装记录不符。") }
            } else {
                guard !validSource, mhyGameFolders.isDirectory(child), FileManager.default.isWritableFile(atPath: child.path) else {
                    throw mhyError("目标已有游戏数据，不能覆盖。")
                }
            }
        } else {
            guard validSource else { throw missing }
            guard FileManager.default.isWritableFile(atPath: target.path) else { throw mhyError("目标目录不可写。") }
        }
        return target
    }

    package func pathError(_ kind: mhyGameFolders.Kind, _ text: String) -> String? {
        do { _ = try resolve(kind, text); return nil } catch { return error.localizedDescription }
    }

    package func relocate(applications: String, containers: String) throws -> Self {
        guard try Self.load(id) == self else { throw mhyError("安装记录已变化，请重新打开游戏设置。") }
        let target = try mhyGameFolders(id: id, applications: resolve(.applications, applications),
                                        containers: resolve(.containers, containers))
        guard target != folders else { return self }
        let fm = FileManager.default
        var moved: [(URL, URL)] = []
        do {
            for kind in mhyGameFolders.Kind.allCases {
                let old = folders.item(kind), new = target.item(kind)
                guard old.path != new.path else { continue }
                if fm.fileExists(atPath: new.path) {
                    guard kind == .applications ? registeredApp(at: new) != nil : !folders.hasContainer else {
                        throw mhyError("目标目录已变化，请重新选择。")
                    }
                    continue
                }
                guard kind == .applications ? application != nil : folders.hasContainer else {
                    throw mhyError("找不到路径，请先填写。")
                }
                try fm.moveItem(at: old, to: new)
                moved.append((old, new))
            }
            let updated = try Self.record(target, version: version)
            guard try Self.load(id) == self else { throw mhyError("安装记录已变化。") }
            try updated.save()
            return updated
        } catch {
            for (old, new) in moved.reversed() { try? fm.moveItem(at: new, to: old) }
            throw error
        }
    }
}
