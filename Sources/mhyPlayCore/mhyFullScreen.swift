import CryptoKit
import Foundation
import mhyStorage

// Recovery only for installations modified by the previous launcher. Native
// full-screen startup never edits the app or calls this recovery operation.
enum mhyFullScreen {
    static let backupKey = "fullScreenPlistBackup"

    static func canRestore(game: mhyInstalledGame, backup: [String: Data]) -> Bool {
        guard let hash = backup["editedHash"], let saved = backup["original"],
              (try? mhyAppInfo(data: saved)) == game.info else { return false }
        let file = game.url.appendingPathComponent("Info.plist")
        guard mhyPaths.contains(file), let current = try? Data(contentsOf: file) else { return false }
        return Data(SHA256.hash(data: current)) == hash
    }

    @MainActor static func restore(_ entry: mhyInstallation, backup: [String: Data]) throws {
        guard !mhyRuntime.isRunning(entry.id), try mhyInstallation.load(entry.id) == entry,
              let game = entry.readyGame, canRestore(game: game, backup: backup),
              let saved = backup["original"] else {
            throw mhyError("请先退出游戏，并确认安装和旧版备份未变化。")
        }
        let file = game.url.appendingPathComponent("Info.plist")
        let current = try Data(contentsOf: file)
        guard Data(SHA256.hash(data: current)) == backup["editedHash"] else {
            throw mhyError("游戏文件已变化，未覆盖。")
        }
        try saved.write(to: file, options: .atomic)
        do { try mhyCatalyst.verifySignature(game.url) }
        catch {
            if mhyPaths.contains(file), try Data(contentsOf: file) == saved {
                try current.write(to: file, options: .atomic)
            }
            throw error
        }
    }
}
