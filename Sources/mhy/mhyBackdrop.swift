import SwiftUI

struct mhyBackdrop: View {
    let game: Int
    let backdrop: mhyMedia.Backdrop?
    let online: Bool
    private var image: NSImage? { backdrop?.image }
    let animated: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Composition {
        let focus: UnitPoint
        let logo, news, settings, actions: Double
    }

    // Tuned to the bundled 16:9 art. A replacement for the same game can have a different subject.
    private var composition: Composition {
        let neutral = Composition(focus: .center, logo: 0.20, news: 0.15, settings: 0.17, actions: 0.23)
        guard image == nil else { return neutral }
        switch game {
        case 0: return .init(focus: .init(x: 0.69, y: 0.42), logo: 0.17, news: 0.15, settings: 0.11, actions: 0.30)
        case 1: return .init(focus: .init(x: 0.65, y: 0.42), logo: 0.20, news: 0.20, settings: 0.22, actions: 0.27)
        case 2: return .init(focus: .init(x: 0.55, y: 0.48), logo: 0.10, news: 0.08, settings: 0.08, actions: 0.14)
        case 3: return .init(focus: .init(x: 0.49, y: 0.43), logo: 0.26, news: 0.18, settings: 0.06, actions: 0.25)
        case 4: return .init(focus: .init(x: 0.45, y: 0.44), logo: 0.26, news: 0.13, settings: 0.09, actions: 0.13)
        case 5: return .init(focus: .init(x: 0.51, y: 0.52), logo: 0.12, news: 0.10, settings: 0.20, actions: 0.20)
        default: return neutral
        }
    }

    private func shade(_ opacity: Double, at center: UnitPoint, radius: CGFloat) -> some View {
        RadialGradient(stops: [
            .init(color: .black, location: 0),
            .init(color: .black.opacity(0.82), location: 0.28),
            .init(color: .black.opacity(0.22), location: 0.68),
            .init(color: .clear, location: 1)
        ], center: center, startRadius: 0, endRadius: radius)
        .opacity(opacity)
    }

    @Environment(\.colorSchemeContrast) private var contrast

    private func lighting(_ layout: Composition) -> some View {
        // The art moves under fixed pools of shadow. Leave the central subject unfiltered.
        ZStack {
            LinearGradient(colors: [mhyTheme.ink.opacity(0.56), mhyTheme.ink.opacity(0.12), .clear],
                           startPoint: .leading, endPoint: .init(x: 0.22, y: 0.5))
            shade(layout.logo, at: .init(x: 0.15, y: 0.08), radius: 265)
            shade(layout.settings, at: .init(x: 0.96, y: 0.065), radius: 175)
            shade(layout.news, at: .init(x: 0.20, y: 0.72), radius: 345)
            shade(layout.actions, at: .init(x: 0.86, y: 0.90), radius: 340)
            LinearGradient(stops: [
                .init(color: .clear, location: 0),
                .init(color: mhyTheme.ink.opacity(0.08), location: 0.56),
                .init(color: mhyTheme.ink.opacity(contrast == .increased ? 0.60 : 0.34), location: 1)
            ], startPoint: .init(x: 0.5, y: 0.72), endPoint: .bottom)
        }
    }

    var body: some View {
        let motion = animated && !reduceMotion
        // 原神背景左上角带内嵌字标，保持画面静止，避免缩放呼吸导致字标偏离覆盖标题。
        let breathing = motion && !(game == 4 && image != nil)
        let layout = composition
        let dissolve: Animation? = motion ? .easeInOut(duration: 0.38) : nil
        let artwork = (image.map { Image(nsImage: $0) } ?? mhyArtwork("background\(game)"))
            .resizable().interpolation(.high).scaledToFill()
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
            .contentTransition(motion ? .opacity : .identity)
        ZStack {
            if breathing {
                artwork.phaseAnimator([false, true]) { frame, end in
                    frame.scaleEffect(end ? 1.025 : 1, anchor: layout.focus)
                } animation: { _ in .easeInOut(duration: 22) }
            } else {
                artwork
            }
            if motion, let backdrop {
                mhyMotionBackground(poster: backdrop.file, video: backdrop.scene.video, online: online)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(.identity)
                    .transaction { $0.animation = nil }
            }
            lighting(layout)
        }
        .clipped()
        .animation(dissolve, value: game)
        .animation(dissolve, value: image.map { ObjectIdentifier($0) })
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

struct mhyPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1)
            .brightness(configuration.isPressed ? -0.08 : 0)
            .animation(.spring(response: 0.24, dampingFraction: 0.8), value: configuration.isPressed)
    }
}
