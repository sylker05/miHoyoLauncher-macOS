import Darwin
import Foundation
import mhyStorage

// Copies game data left by a previous App Store / container installation into the
// launcher's own container. Sources are read-only and remain untouched.
package enum mhyGameDataMigration {
    package enum Location: String, Sendable {
        case containers = "Containers"
        case applicationSupport = "Application Support"
    }

    package struct Source: Equatable, Sendable {
        package let directory: URL
        package let location: Location
    }

    private static func validID(_ id: String) -> Bool {
        !id.isEmpty && !id.hasPrefix(".") && !id.contains("..") &&
            id.allSatisfy { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" }
    }

    private static func isDirectory(_ url: URL) -> Bool {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return false }
        return info.st_mode & S_IFMT == S_IFDIR
    }

    private static func isSymlink(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFLNK
    }

    private static func hasContent(_ directory: URL) -> Bool {
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return false }
        return entries.contains { !$0.hasPrefix(".") && $0 != "tmp" }
    }

    package static func containerDirectory(for id: String) -> URL {
        mhyGameFolders(id: id).item(.containers)
    }

    /// Finds existing game data for this bundle ID, preferring Containers over
    /// Application Support when both exist.
    package static func source(for id: String, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Source? {
        guard validID(id) else { return nil }
        let locations: [(Location, String)] = [
            (.containers, "Library/Containers"),
            (.applicationSupport, "Library/Application Support")
        ]
        for (location, relative) in locations {
            let parent = home.appendingPathComponent(relative, isDirectory: true)
            let directory = parent.appendingPathComponent(id, isDirectory: true)
            guard mhyPaths.contains(directory, under: parent), isDirectory(directory), hasContent(directory) else {
                continue
            }
            return Source(directory: directory, location: location)
        }
        return nil
    }

    private static func payloadHome(_ source: URL) throws -> URL {
        let data = source.appendingPathComponent("Data", isDirectory: true)
        var info = stat()
        guard lstat(data.path, &info) == 0 else { return source }
        guard info.st_mode & S_IFMT == S_IFDIR, mhyPaths.contains(data, under: source) else {
            throw mhyError("本机游戏数据目录无效或包含链接，无法迁移。")
        }
        return data
    }

    private static func copyContents(from source: URL, to target: URL, created: inout [URL]) throws {
        let fm = FileManager.default
        for name in try fm.contentsOfDirectory(atPath: source.path) {
            let item = source.appendingPathComponent(name)
            let destination = target.appendingPathComponent(name)
            if isSymlink(item) {
                guard !fm.fileExists(atPath: destination.path) else {
                    throw mhyError("启动器数据目录中已存在同名文件或目录。")
                }
                try fm.copyItem(at: item, to: destination)
                created.append(destination)
            } else if isDirectory(item) {
                if fm.fileExists(atPath: destination.path) {
                    guard !isSymlink(destination), isDirectory(destination) else {
                        throw mhyError("启动器数据目录中已存在同名文件或目录。")
                    }
                    try copyContents(from: item, to: destination, created: &created)
                } else {
                    try fm.copyItem(at: item, to: destination)
                    created.append(destination)
                }
            } else {
                guard !fm.fileExists(atPath: destination.path) else {
                    throw mhyError("启动器数据目录中已存在同名文件或目录。")
                }
                try fm.copyItem(at: item, to: destination)
                created.append(destination)
            }
        }
    }

    /// Copies the selected source's game home into the launcher's container. The
    /// source is never modified; a failed copy rolls back everything it created.
    package static func migrate(id: String, from source: Source) throws {
        guard validID(id) else { throw mhyError("游戏标识无效。") }
        let parent = source.directory.deletingLastPathComponent()
        guard mhyPaths.contains(source.directory, under: parent), isDirectory(source.directory) else {
            throw mhyError("无法读取本机游戏数据。")
        }
        let folders = mhyGameFolders(id: id)
        let base = folders.directory
        try mhyPaths.require(base)
        guard isDirectory(base), FileManager.default.isWritableFile(atPath: base.path) else {
            throw mhyError("找不到启动器的游戏数据目录。")
        }
        let home: URL
        let data = folders.dataDirectory
        var info = stat()
        if lstat(data.path, &info) == 0 {
            guard info.st_mode & S_IFMT == S_IFDIR, mhyPaths.contains(data, under: base) else {
                throw mhyError("启动器的游戏数据目录无效。")
            }
            home = data
        } else if hasContent(base) {
            home = base
        } else {
            try mhyPaths.create(data)
            home = data
        }
        let existing = try FileManager.default.contentsOfDirectory(atPath: home.path)
        guard !existing.contains(where: { !$0.hasPrefix(".") }) else {
            throw mhyError("启动器中已有游戏数据，无法迁移。")
        }
        let sourceHome = try payloadHome(source.directory)
        guard sourceHome.path != home.path,
              !home.path.hasPrefix(sourceHome.path + "/"),
              !sourceHome.path.hasPrefix(home.path + "/") else {
            throw mhyError("本机游戏数据与启动器目录重叠，无法迁移。")
        }
        var created: [URL] = []
        do {
            try copyContents(from: sourceHome, to: home, created: &created)
        } catch {
            let fm = FileManager.default
            for url in created.reversed() { try? fm.removeItem(at: url) }
            throw error
        }
    }
}
