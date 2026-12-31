import SwiftUI

struct mhyGameHub: View {
    let states: [mhyGameState]
    let media: mhyMedia
    let animated: Bool
    let select: (Int) -> Void
    let close: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focused: Int?

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 20), count: 3)
    private let rowSpacing: CGFloat = 22

    var body: some View {
        let cardFocus = $focused
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Capsule().fill(mhyTheme.gold).frame(width: 4, height: 24)
                Text("全部游戏").font(.system(size: 26, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button(action: close) {
                    Label("返回游戏主页", systemImage: "chevron.left")
                }
                .buttonStyle(mhyActionStyle())
                .help("返回游戏主页 (Esc)")
            }
            .padding(.trailing, 62).frame(height: 94)

            GeometryReader { area in
                let rows = max(1, (states.count + columns.count - 1) / columns.count)
                let cardHeight = (area.size.height - CGFloat(rows - 1) * rowSpacing) / CGFloat(rows)
                LazyVGrid(columns: columns, spacing: rowSpacing) {
                    ForEach(states.indices, id: \.self) { index in
                        mhyGamePoster(state: states[index], index: index, display: media.display(for: index),
                                      focused: focused == index,
                                      animated: animated && !reduceMotion) { select(index) }
                            .frame(height: cardHeight)
                            .focusable()
                            .focused(cardFocus, equals: index)
                            .focusEffectDisabled()
                    }
                }
            }
            .padding(.bottom, 36)
            .onAppear { focused = states.indices.first }
            .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow, .return], phases: .down) { key in
                guard let index = focused, states.indices.contains(index) else { return .ignored }
                let width = columns.count
                switch key.key {
                case .leftArrow where index % width > 0: focused = index - 1
                case .rightArrow where index % width < width - 1 && index + 1 < states.count: focused = index + 1
                case .upArrow where index >= width: focused = index - width
                case .downArrow where index + width < states.count: focused = index + width
                case .return: select(index)
                default: break
                }
                return .handled
            }
        }
        .padding(.leading, 114).padding(.trailing, 34)
        .foregroundStyle(mhyTheme.text)
        .background(LinearGradient(colors: [mhyTheme.panel, mhyTheme.ink], startPoint: .top, endPoint: .bottom))
    }
}

private struct mhyGamePoster: View {
    let state: mhyGameState
    let index: Int
    let display: mhyMedia.Display?
    let focused: Bool
    let animated: Bool
    let open: () -> Void
    @State private var hovered = false

    private var status: String {
        if let task = state.task {
            if let transfer = task.transfer, transfer.percent == nil, transfer.received > 0 {
                return task.activity + " · " + transfer.amount
            }
            return state.button
        }
        if state.needsPathRepair || state.checking || state.versionIssue != nil { return state.summary }
        if state.needsUpdate, let latest = state.latest { return "有可用更新 · v" + latest }
        if state.installed == nil && state.pendingIPA != nil { return "本地安装包已就绪" }
        return state.summary
    }

    private var artwork: some View {
        mhyCatalogArt(game: index, source: display?.background?.url, fallback: "background").scaledToFill()
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
            .scaleEffect(hovered && animated ? 1.045 : 1)
            .clipped()
            .overlay(RadialGradient(colors: [.black.opacity(0.48), .clear], center: .topLeading,
                                    startRadius: 0, endRadius: 190))
            .overlay(alignment: .topLeading) {
                mhyCatalogArt(game: index, source: display?.top_left_logo?.url, fallback: "logo").scaledToFit()
                    .frame(width: 118, height: 56, alignment: .topLeading)
                    .shadow(color: .black.opacity(0.6), radius: 4, y: 1)
                    .padding(16)
            }
            .overlay(alignment: .bottom) {
                LinearGradient(colors: [.clear, mhyTheme.panel], startPoint: .top, endPoint: .bottom)
                    .frame(height: 46)
            }
            .accessibilityHidden(true)
    }

    var body: some View {
        let active = hovered || focused
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        Button(action: open) {
            VStack(spacing: 0) {
                artwork
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(state.game.name).font(.system(size: 19, weight: .semibold))
                        Text(status).font(.system(size: 13, weight: .medium)).monospacedDigit()
                            .foregroundStyle(state.task != nil || state.needsUpdate ? mhyTheme.gold : mhyTheme.secondaryLabel)
                            .lineLimit(1).minimumScaleFactor(0.85)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.system(size: 14, weight: .bold))
                        .foregroundStyle(active ? mhyTheme.ink : mhyTheme.text)
                        .frame(width: 32, height: 32)
                        .background(active ? mhyTheme.gold : mhyTheme.separator, in: Circle())
                }
                .padding(.horizontal, 18).padding(.bottom, 8).frame(height: 72)
            }
            .background(mhyTheme.panel).clipShape(shape)
            .overlay { shape.strokeBorder(active ? mhyTheme.gold : mhyTheme.separator, lineWidth: active ? 2 : 1) }
            .contentShape(shape)
            .shadow(color: .black.opacity(0.2), radius: 8, y: 4)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .animation(animated ? .easeOut(duration: 0.18) : nil, value: hovered)
        .accessibilityLabel(state.game.name).accessibilityValue(status)
        .accessibilityHint("进入游戏主页")
        .help("进入「\(state.game.name)」主页")
    }
}
