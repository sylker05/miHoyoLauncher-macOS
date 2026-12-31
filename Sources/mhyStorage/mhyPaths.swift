import Foundation
import Darwin

package enum mhyPaths {
    package static let root = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/miHoyoLauncher", isDirectory: true)
    package static let applications = root.appendingPathComponent("Applications", isDirectory: true)
    package static let containers = root.appendingPathComponent("Containers", isDirectory: true)
    package static let gameSettings = root.appendingPathComponent("Preferences", isDirectory: true)
    package static let playCover = root.appendingPathComponent("PlayCover", isDirectory: true)
    package static let playTools = root.appendingPathComponent("PlayTools", isDirectory: true)
    package static let playToolsSettings = playTools.appendingPathComponent("App Settings", isDirectory: true)
    package static let playToolsPlugins = playTools.appendingPathComponent("UserPlugins", isDirectory: true)
    package static let downloads = root.appendingPathComponent("Downloads", isDirectory: true)
    package static let original = downloads.appendingPathComponent("original", isDirectory: true)
    package static let dump = downloads.appendingPathComponent("dump", isDirectory: true)
    package static let accounts = root.appendingPathComponent("Accounts", isDirectory: true)
    package static let media = root.appendingPathComponent("Media", isDirectory: true)
    package static let preferences = root.appendingPathComponent("Settings.plist")

    package static let installations = playCover.appendingPathComponent("Installations", isDirectory: true)

    // Check each component with lstat before any read, including Info.plist.
    // Resolving the whole path first would already follow external links.
    package static func contains(_ url: URL, allowMissing: Bool = false) -> Bool {
        contains(url, under: root, allowMissing: allowMissing)
    }

    // Only game files use an explicit scope. Downloads, credentials, settings and
    // receipts always use the original launcher root, even with an external game.
    package static func contains(_ url: URL, under scope: URL, allowMissing: Bool = false) -> Bool {
        let base = scope.path
        let path = url.path
        guard scope.isFileURL, base.hasPrefix("/"), base != "/",
              url.isFileURL, (url.host ?? "").isEmpty, !path.contains("\0"),
              !url.pathComponents.contains(where: { $0 == "." || $0 == ".." }),
              path == base || path.hasPrefix(base + "/") else { return false }
        // External paths have no trusted home prefix. Walk every component from /.
        let managed = base == root.path || base.hasPrefix(root.path + "/")
        var current = managed ? FileManager.default.homeDirectoryForCurrentUser.path : ""
        let parts = path.dropFirst(current.count).split(separator: "/")
        for part in (managed ? [""] : []) + parts.map(String.init) {
            if !part.isEmpty { current += "/" + part }
            var info = stat()
            guard lstat(current, &info) == 0 else { return allowMissing && errno == ENOENT }
            let type = info.st_mode & S_IFMT
            guard type == S_IFDIR || (type == S_IFREG && info.st_nlink == 1 && current == path) else {
                return false
            }
        }
        return true
    }

    package static func require(_ url: URL, allowMissing: Bool = false) throws {
        guard contains(url, allowMissing: allowMissing) else {
            throw mhyError("拒绝访问启动器目录外的文件或链接。")
        }
    }

    package static func create(_ directory: URL) throws {
        try require(directory, allowMissing: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try require(directory)
    }

    package static func prepare() throws {
        let fm = FileManager.default
        try create(root)
        // Save or migrate preferences on demand; don't recreate an empty folder after uninstall.
        try require(gameSettings, allowMissing: true)
        for directory in [applications, containers, playCover, installations, playToolsSettings, downloads,
                          original, dump, accounts, media] {
            try create(directory)
        }
        // Only migrate the launcher's own legacy library, never PlayCover's home.
        let plugins = playCover.appendingPathComponent("PlayTools/UserPlugins", isDirectory: true)
        if contains(plugins), contains(playToolsPlugins, allowMissing: true), !fm.fileExists(atPath: playToolsPlugins.path) {
            try fm.moveItem(at: plugins, to: playToolsPlugins)
        }
        try create(playToolsPlugins)
        let old = root.appendingPathComponent("Games")
        for (name, destination) in [("Data", containers), ("App Settings", gameSettings)] {
            let source = old.appendingPathComponent(name)
            guard contains(source) else { continue }
            for item in try fm.contentsOfDirectory(at: source, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) {
                let target = destination.appendingPathComponent(item.lastPathComponent)
                guard contains(item), contains(target, allowMissing: true), !fm.fileExists(atPath: target.path) else { continue }
                try create(destination)
                try fm.moveItem(at: item, to: target)
            }
        }
    }
}
