import SwiftUI

/// Occupies the game canvas; leaving this page does not change the library's task.
struct mhyDownloadPage: View {
    let game: Int
    let progress: mhyTaskProgress
    let animated: Bool
    let cancel: () -> Void
    let minimize: () -> Void
    private var transfer: mhyTransfer? { progress.transfer }

    private var hint: String {
        switch progress.activity {
        case "正在取消": return "正在停止当前下载，请稍候。"
        case "正在提交任务": return "正在等待下载服务确认任务。"
        case "清理失效安装包": return "安装包已丢失，清理当前版本的下载记录后将自动重新下载。"
        case "等待任务同步": return "正在等待下载服务同步任务，每 2 秒检查一次，无需重复提交。"
        case "等待下载进度": return "已找到任务，下载服务尚未返回已接收的大小。"
        case "等待传输": return "下载服务已确认任务，正在等待首批数据。"
        case "检查已购记录": return "正在确认已购记录和可用版本。"
        case "检查 IPA": return "正在检查安装包和游戏版本。"
        case "检查本地安装包": return "正在检查 Downloads/dump 中是否已有可安装包。"
        case "安装中": return "正在安装到 Applications。游戏安装并验证成功后，将自动打开插件管理页面。"
        case "正在保存 IPA": return "正在准备将原版 IPA 保存到 Downloads/original。"
        default: return "返回游戏主页后，任务会在后台继续。"
        }
    }

    private var details: some View {
        HStack(spacing: 18) {
            if let transfer, transfer.received > 0 {
                Text(transfer.amount)
                if transfer.fraction == nil { Text("总大小未知") }
            } else {
                Text(hint)
            }
            Spacer(minLength: 10)
            if progress.monitorsTransfer {
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    let now = ContinuousClock.now
                    if let message = progress.waitMessage(at: now) {
                        Label(message, systemImage: "clock")
                            .foregroundStyle(progress.quietSeconds(at: now) >= 30 ? mhyTheme.gold : mhyTheme.secondaryLabel)
                    } else if let rate = transfer?.rate {
                        Label(rate, systemImage: "arrow.down")
                    }
                }
            }
        }
        .font(.system(size: 15)).foregroundStyle(mhyTheme.secondaryLabel)
        .lineLimit(1).minimumScaleFactor(0.85)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: minimize) {
                Label("返回游戏主页", systemImage: "chevron.left")
                    .font(.system(size: 14, weight: .medium))
                    .padding(.horizontal, 16).frame(height: 38)
                    .background(mhyTheme.ink.opacity(0.76), in: Capsule())
                    .contentShape(Capsule())
            }
            .help("收起进度页，任务在后台继续 (Esc)")
            .padding(.leading, 28).padding(.top, 28)
            Spacer()
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .bottom, spacing: 18) {
                    mhyArtwork("icon\(game)").resizable().frame(width: 66, height: 66)
                        .clipShape(RoundedRectangle(cornerRadius: 15)).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(games[game]).font(.system(size: 26, weight: .semibold))
                        Text(progress.activity).font(.system(size: 16, weight: .medium))
                            .foregroundStyle(mhyTheme.secondaryLabel)
                    }
                    Spacer()
                    if let percent = transfer?.percent {
                        Text(percent).font(.system(size: 38, weight: .semibold))
                    }
                    if progress.canCancelDownload {
                        Button(action: cancel) {
                            Label("取消下载", systemImage: "stop.circle.fill")
                        }
                        .buttonStyle(mhyActionStyle())
                        .accessibilityLabel("取消当前下载")
                        .accessibilityHint("立即停止当前下载任务")
                        .help("立即停止当前下载")
                    }
                }.padding(.bottom, 10)
                mhyProgressTrack(fraction: transfer?.fraction, animated: animated)
                details
            }
            .monospacedDigit().accessibilityElement(children: .contain)
            .help([progress.activity, transfer?.percent, transfer?.detail].compactMap { $0 }.joined(separator: "  "))
            .padding(.horizontal, 56).padding(.bottom, 48)
        }
        .foregroundStyle(mhyTheme.text)
        .background(LinearGradient(stops: [
            .init(color: .clear, location: 0.40),
            .init(color: mhyTheme.ink.opacity(0.84), location: 0.72),
            .init(color: mhyTheme.ink, location: 1)
        ], startPoint: .top, endPoint: .bottom))
    }
}
