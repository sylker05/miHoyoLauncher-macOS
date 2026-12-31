import Darwin
import Foundation
import mhyPlayCore
import mhyStorage

struct mhyPackageCleanup {
    let app: mhyAppInfo
    private let source: Package
    private let original: Package?

    init(file: URL, game: mhyGame) async throws {
        try mhyPaths.require(file)
        try await self.init(file: file, dumpDirectory: mhyPaths.dump, originalDirectory: mhyPaths.original,
                            originalFile: { version in
                                guard let url = mhyDownloads.matchingOriginal(for: game, version: version),
                                      mhyPaths.contains(url) else { return nil }
                                return url
                            }, inspect: mhyDownloads.readIPA)
    }

    // Snapshot both candidates before installation. The inspector runs mhyRuntime.inspect off the main thread.
    init(file: URL, dumpDirectory: URL, originalDirectory: URL, originalFile: (String) -> URL?,
         inspect: (URL) async throws -> mhyAppInfo) async throws {
        guard let source = Package(file, in: dumpDirectory) else {
            throw mhyError("请选择 Downloads/dump 中的普通 IPA 文件，不能使用链接。")
        }
        let app = try await inspect(file)
        try Task.checkCancellation()
        self.source = source
        self.app = app

        if let originalURL = originalFile(app.version), let candidate = Package(originalURL, in: originalDirectory),
           let info = try? await inspect(candidate.url), info.id == app.id, info.version == app.version,
           candidate.isCurrent {
            original = candidate
        } else {
            original = nil
        }
        try checkSource()
    }

    // A standalone local import may have no original. Automatic hand-off after a
    // download requires the exact original inspected for this bundle ID and version.
    func confirmsOriginal(_ file: URL) -> Bool {
        guard let original else { return false }
        return original.url == file && original.isCurrent
    }

    func checkSource() throws {
        try Task.checkCancellation()
        guard source.isCurrent else { throw mhyError("所选 IPA 已发生变化，请重新选择。") }
    }

    // Only called after install returned successfully and the library rescanned its registered apps.
    // Throw only for cancellation or an unverified install; cleanup itself is best effort.
    func finish(registered: mhyAppInfo?) throws -> Bool {
        try Task.checkCancellation()
        guard let registered, registered.id == app.id, registered.version == app.version else {
            throw mhyError("未能验证安装后的游戏包 ID 和版本。")
        }
        guard source.removeIfCurrent() else { return false }
        return original?.removeIfCurrent() ?? true
    }

    private final class Package {
        let url: URL
        private let descriptor: Int32
        private let snapshot: stat

        init?(_ url: URL, in directory: URL) {
            let name = url.lastPathComponent
            guard url.isFileURL, !url.hasDirectoryPath, url.pathExtension.lowercased() == "ipa",
                  !name.contains("\0"), !name.contains("/"),
                  url.path == directory.appendingPathComponent(name, isDirectory: false).path else { return nil }
            // Keep the inode alive even if another task replaces the path while the installer runs.
            let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW_ANY)
            guard fd >= 0 else { return nil }
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else {
                close(fd)
                return nil
            }
            self.url = url
            descriptor = fd
            snapshot = info
        }

        deinit { close(descriptor) }

        private func matches(_ directory: Int32, _ name: String, moved: Bool = false) -> Bool {
            var current = stat()
            guard fstatat(directory, name, &current, AT_SYMLINK_NOFOLLOW) == 0,
                  current.st_mode & S_IFMT == S_IFREG, current.st_nlink == 1,
                  current.st_dev == snapshot.st_dev, current.st_ino == snapshot.st_ino,
                  current.st_size == snapshot.st_size,
                  current.st_mtimespec.tv_sec == snapshot.st_mtimespec.tv_sec,
                  current.st_mtimespec.tv_nsec == snapshot.st_mtimespec.tv_nsec else { return false }
            // Renaming the file can itself change ctime.
            return moved || (current.st_ctimespec.tv_sec == snapshot.st_ctimespec.tv_sec &&
                             current.st_ctimespec.tv_nsec == snapshot.st_ctimespec.tv_nsec)
        }

        private func withCurrentFile(_ action: (Int32, String) -> Bool) -> Bool {
            let directory = open(url.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY)
            guard directory >= 0 else { return false }
            defer { close(directory) }
            let name = url.lastPathComponent
            return matches(directory, name) && action(directory, name)
        }

        var isCurrent: Bool { withCurrentFile { _, _ in true } }

        func removeIfCurrent() -> Bool {
            withCurrentFile { directory, name in
                // Claim a unique name without overwriting anything, then recheck what actually moved.
                // Never unlink the public filename or recursively remove a directory.
                let claimed = ".cleanup-\(UUID().uuidString)"
                guard renameatx_np(directory, name, directory, claimed, UInt32(RENAME_EXCL)) == 0 else { return false }
                if matches(directory, claimed, moved: true), unlinkat(directory, claimed, 0) == 0 { return true }
                _ = renameatx_np(directory, claimed, directory, name, UInt32(RENAME_EXCL))
                return false
            }
        }
    }
}
