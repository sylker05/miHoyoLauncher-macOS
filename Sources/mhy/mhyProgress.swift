import SwiftUI

struct mhyTransfer {
    let received: Int64
    let total: Int64?
    let speed: Double?

    var fraction: Double? {
        guard let total, total > 0 else { return nil }
        return min(1, max(0, Double(received) / Double(total)))
    }

    var percent: String? {
        guard let total, let fraction else { return nil }
        // Round down, correcting representation errors such as 29 / 100 * 100 = 28.999…
        let value = received >= total ? 100 : min(99, Int((fraction * 100).nextUp))
        return "\(value)%"
    }

    private func size(_ bytes: Double) -> String {
        if bytes >= 1_073_741_824 { return String(format: "%.2f GB", bytes / 1_073_741_824) }
        if bytes >= 1_048_576 { return String(format: "%.1f MB", bytes / 1_048_576) }
        return String(format: "%.0f KB", bytes / 1024)
    }

    var amount: String {
        let receivedText = size(Double(max(0, received)))
        guard let total, total > 0 else { return receivedText }
        return receivedText + " / " + size(Double(total))
    }

    var rate: String? {
        guard let speed, speed.isFinite, speed > 0 else { return nil }
        return size(speed) + "/s"
    }

    var detail: String { [amount, rate].compactMap { $0 }.joined(separator: "   ") }
}

/// Progress belongs to the task, not the page: closing the page or switching games
/// must not restart the quiet interval. A speed-only poll isn't new progress.
struct mhyTaskProgress {
    let activity: String
    let transfer: mhyTransfer?
    private let changedAt: ContinuousClock.Instant

    init(_ activity: String, transfer: mhyTransfer? = nil, previous: Self? = nil,
         at now: ContinuousClock.Instant = .now) {
        self.activity = activity
        self.transfer = transfer
        if let previous, previous.activity == activity, previous.transfer?.received == transfer?.received {
            changedAt = previous.changedAt
        } else {
            changedAt = now
        }
    }

    var canCancelDownload: Bool {
        monitorsTransfer || activity == "准备下载" || activity == "检查已购记录" || activity == "清理失效安装包"
    }

    var monitorsTransfer: Bool {
        switch activity {
        case "正在提交任务", "等待任务同步", "等待下载进度", "等待传输", "下载中", "正在保存 IPA", "保存中": return true
        default: return false
        }
    }

    func quietSeconds(at now: ContinuousClock.Instant = .now) -> Int64 {
        max(0, changedAt.duration(to: now).components.seconds)
    }

    func waitMessage(at now: ContinuousClock.Instant = .now) -> String? {
        guard monitorsTransfer else { return nil }
        let seconds = quietSeconds(at: now)
        let time = String(format: "%02lld:%02lld", seconds / 60, seconds % 60)
        if seconds >= 30 { return "\(time) 未收到新进度" }
        return (transfer?.received ?? 0) == 0 ? "已等待 \(time)" : nil
    }
}

struct mhyProgressTrack: View {
    let fraction: Double?
    let animated: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let motion = animated && !reduceMotion
        let fill = LinearGradient(stops: [
            .init(color: mhyTheme.gold, location: 0),
            .init(color: mhyTheme.gold, location: 0.8),
            .init(color: mhyTheme.text, location: 1)
        ], startPoint: .leading, endPoint: .trailing)
        return GeometryReader { bounds in
            let width = bounds.size.width
            Capsule().fill(mhyTheme.track)
                .overlay(alignment: .leading) {
                    if let fraction {
                        Capsule().fill(fill).frame(width: width * fraction)
                            .animation(motion ? .easeOut(duration: 0.28) : nil, value: fraction)
                    } else if motion {
                        Capsule().fill(fill).frame(width: width * 0.28)
                            .phaseAnimator([false, true]) { stripe, end in
                                stripe.offset(x: end ? width * 0.72 : 0)
                            } animation: { _ in .easeInOut(duration: 1.1) }
                    } else {
                        // Unknown total, with motion disabled: no fixed fill that looks like a percentage.
                        Capsule().strokeBorder(mhyTheme.gold, style: StrokeStyle(lineWidth: 1.5, dash: [4, 4]))
                    }
                }
                .clipShape(Capsule())
        }.frame(height: 8).accessibilityHidden(true)
    }
}

struct mhyProgress: View {
    let title: String
    let transfer: mhyTransfer?
    let animated: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: mhyTheme.actionRadius)
        let value = [transfer?.percent, transfer?.detail].compactMap { $0 }.joined(separator: "，")
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer(minLength: 4)
                if let percent = transfer?.percent { Text(percent) }
            }.font(.system(size: 14, weight: .semibold))
            mhyProgressTrack(fraction: transfer?.fraction, animated: animated)
            if let transfer {
                HStack(spacing: 4) {
                    Text(transfer.amount)
                    Spacer(minLength: 0)
                    if let rate = transfer.rate { Text(rate) }
                }.font(.system(size: 12)).foregroundStyle(mhyTheme.text.opacity(0.8))
            }
        }
        .foregroundStyle(mhyTheme.text).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, alignment: .leading).frame(height: mhyTheme.actionHeight)
        .background(mhyTheme.panel.opacity(0.96), in: shape)
        .overlay { shape.strokeBorder(mhyTheme.separator) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title).accessibilityValue(value)
        .help(value.isEmpty ? title : "\(title)  \(value)")
    }
}
