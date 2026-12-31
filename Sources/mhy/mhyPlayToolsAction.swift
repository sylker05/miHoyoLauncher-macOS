import AppKit
import mhyPlayCore
import mhyStorage

// Manual management for an existing installation lives only in Game Settings.
@MainActor
enum mhyPlayToolsAction {
    struct SettingsAction {
        let entry: mhyInstallation
        let status: mhyPlayTools.Status?

        var title: String {
            switch status {
            case .absent: return "添加 PlayTools"
            case .managed: return "移除 PlayTools"
            case .updateAvailable: return "更新 PlayTools"
            case .external: return "游戏自带 PlayTools（不可移除）"
            case nil: return "管理 PlayTools…" // Retry the check on click; never assume absence.
            }
        }

        func isEnabled(for game: mhyGameState, busy: Bool) -> Bool {
            status != .external && !busy && !game.launchActive && game.task == nil &&
                game.installation == entry && game.installed != nil
        }
    }

    static func status(for entry: mhyInstallation) async throws -> mhyPlayTools.Status {
        try await Task.detached(priority: .userInitiated) { try mhyPlayTools.status(entry) }.value
    }

    static func run(for entry: mhyInstallation, title: String, library: mhyLibrary,
                    expecting expected: mhyPlayTools.Status? = nil) async throws -> mhyInstallation? {
        guard !library.busy, !mhyRuntime.isRunning(entry.id) else {
            throw mhyError("请先退出游戏并等待安装任务完成。")
        }
        let state = try await status(for: entry)
        guard expected == nil || state == expected else {
            throw mhyError("PlayTools 状态已变化，请重新打开游戏设置。")
        }
        let alert = NSAlert()
        alert.addButton(withTitle: "取消")
        switch state {
        case .absent, .updateAvailable:
            let verb = state == .absent ? "添加" : "更新"
            alert.messageText = "为「\(title)」\(verb)内置 PlayTools？"
            alert.informativeText = "将在游戏副本中\(verb)内置组件并重新本地签名，验证后再替换。配置只保存在启动器目录，不与 PlayCover 共用。"
            alert.addButton(withTitle: verb + " PlayTools")
            guard alert.runModal() == .alertSecondButtonReturn else { return nil }
            return try await library.addPlayTools(to: entry)
        case .managed:
            alert.messageText = "从「\(title)」移除 PlayTools？"
            alert.informativeText = "移除后，PlayTools 的机型、分辨率和缩放设置将不再生效。将重新本地签名，保留游戏存档、设置、插件库和外部框架。"
            alert.addButton(withTitle: "移除 PlayTools").hasDestructiveAction = true
            guard alert.runModal() == .alertSecondButtonReturn else { return nil }
            return try await library.removePlayTools(from: entry)
        case .external:
            throw mhyError("此游戏已自带 PlayTools，无法确认可安全移除，已保留原安装。")
        }
    }
}
