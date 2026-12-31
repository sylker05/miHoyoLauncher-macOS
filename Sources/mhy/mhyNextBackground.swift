import SwiftUI

struct mhyNextBackground: View {
    let scene: mhyScene?
    let interval: Double
    let paused: Bool
    let next: () -> Void
    @State private var active = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false
    @FocusState private var focused: Bool

    private struct TimerKey: Equatable {
        let scene: mhyScene?
        let interval: Double
        let paused: Bool
    }

    var body: some View {
        let visible = hovering || focused
        let tick = TimerKey(scene: scene, interval: interval, paused: paused || !active || hovering)
        ZStack(alignment: .trailing) {
            Color.clear
            Button(action: next) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 76)
                    .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 12))
                    .opacity(visible ? 1 : 0)
                    .offset(x: visible || reduceMotion ? 0 : 10)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("下一张背景")
            .help("下一张背景")
            .focused($focused)
            .padding(.trailing, 16)
        }
        .frame(width: 88, height: 320)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in active = false }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in active = true }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: visible)
        // Changing scenes, manually or automatically, always starts a full new interval.
        .task(id: tick) {
            guard !tick.paused else { return }
            do { try await Task.sleep(for: .seconds(min(120, max(5, tick.interval)))) } catch { return }
            if !Task.isCancelled { next() }
        }
    }
}
