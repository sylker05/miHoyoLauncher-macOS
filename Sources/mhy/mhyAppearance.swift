import SwiftUI

enum mhyTheme {
    private static func rgb(_ value: Int) -> Color {
        Color(.sRGB, red: Double(value >> 16) / 255,
              green: Double((value >> 8) & 255) / 255, blue: Double(value & 255) / 255)
    }

    static let gold = rgb(0xFFDB29)
    static let goldHover = rgb(0xFFD014)
    static let goldPressed = rgb(0xF5C400)
    static let ink = rgb(0x16171A)
    static let panel = rgb(0x24262B)
    static let panelSecondary = rgb(0x212429)
    static let launchPressed = rgb(0x0D0D0F)
    static let menuPlate = rgb(0x32353B)
    static let menuOpen = rgb(0x292C30)
    static let hubPlate = rgb(0x303030)
    static let text = rgb(0xFBFBFB)
    static let secondaryLabel = rgb(0xE5E5E5)
    static let outline = rgb(0x6A6A6A)
    static let outlineHover = rgb(0x828282)
    static let separator = text.opacity(0.10)
    static let actionWidth: CGFloat = 188
    static let actionHeight: CGFloat = 56
    static let actionRadius: CGFloat = 28
    static let track = text.opacity(0.24)
}

struct mhyActionStyle: ButtonStyle {
    enum Kind { case secondary, primary, game }
    let kind: Kind
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    init(_ kind: Kind = .secondary) { self.kind = kind }
    init(primary: Bool) { self.kind = primary ? .primary : .secondary }

    func makeBody(configuration: Configuration) -> some View {
        let game = kind == .game
        let primary = kind != .secondary
        let shape = RoundedRectangle(cornerRadius: game ? mhyTheme.actionRadius : 8)
        // Official HyvLaunchButton: 188×56 capsule, 18/700 label, gold by default,
        // dark hover/pressed pills with gold label, no drop shadow.
        let dialogFill = !enabled ? mhyTheme.outline.opacity(0.35)
            : (configuration.isPressed ? mhyTheme.goldPressed : (hovered ? mhyTheme.goldHover : mhyTheme.gold))
        let gameFill = !enabled ? mhyTheme.gold
            : (configuration.isPressed ? mhyTheme.launchPressed
               : (hovered ? mhyTheme.panelSecondary : mhyTheme.gold))
        let fill = game ? gameFill : dialogFill
        let dialogForeground = enabled ? (primary ? mhyTheme.ink : mhyTheme.secondaryLabel)
            : mhyTheme.secondaryLabel.opacity(0.55)
        let gameForeground = !enabled ? mhyTheme.ink.opacity(0.36)
            : (configuration.isPressed || hovered ? mhyTheme.gold : mhyTheme.ink)
        let foreground = game ? gameForeground : dialogForeground
        configuration.label
            .font(.system(size: game ? 18 : 14, weight: game ? .bold : .semibold))
            .tracking(0)
            .lineLimit(1)
            .foregroundStyle(foreground)
            .padding(.horizontal, game ? 12 : 20)
            .frame(minWidth: 68, maxWidth: game ? .infinity : nil)
            .frame(height: game ? mhyTheme.actionHeight : 36)
            .background(primary ? fill : .clear, in: shape)
            .overlay {
                if !primary {
                    shape.strokeBorder(hovered && enabled ? mhyTheme.outlineHover : mhyTheme.outline, lineWidth: 2)
                        .opacity(enabled ? (configuration.isPressed ? 0.65 : 1) : 0.36)
                }
            }
            .contentShape(shape)
            .onHover { hovered = $0 }
    }
}

struct mhyDialog<Content: View, Footer: View>: View {
    let title: String
    let close: () -> Void
    private let content: Content
    private let footer: Footer
    @State private var hoveringClose = false

    init(_ title: String, close: @escaping () -> Void,
         @ViewBuilder content: () -> Content, @ViewBuilder footer: () -> Footer) {
        self.title = title
        self.close = close
        self.content = content()
        self.footer = footer()
    }

    var body: some View {
        VStack(spacing: 0) {
            Text(title).font(.system(size: 18, weight: .semibold)).foregroundStyle(mhyTheme.text)
                .frame(height: 24).padding(.horizontal, 32)
                .frame(maxWidth: .infinity, alignment: .leading).frame(height: 72)
                .overlay(alignment: .topTrailing) {
                    Button(action: close) {
                        Image(systemName: "xmark").font(.system(size: 13, weight: .medium))
                            .foregroundStyle(mhyTheme.text.opacity(hoveringClose ? 1 : 0.8))
                            .frame(width: 28, height: 28)
                            .background(.white.opacity(hoveringClose ? 0.10 : 0), in: RoundedRectangle(cornerRadius: 6))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).onHover { hoveringClose = $0 }
                    .help("关闭").accessibilityLabel("关闭")
                    .padding(.top, 10).padding(.trailing, 16)
                }
            mhyTheme.separator.frame(height: 1)
            content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            mhyTheme.separator.frame(height: 1)
            HStack(spacing: 16) { footer }
                .padding(.horizontal, 32).padding(.top, 16).padding(.bottom, 32)
        }
        .background(mhyTheme.panel)
        .preferredColorScheme(.dark)
        .tint(mhyTheme.gold)
    }
}
