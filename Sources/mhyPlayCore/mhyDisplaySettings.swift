import AppKit
import mhyStorage

// Shared by the editor and the launch-time PlayTools configuration. The mode
// numbers, logical dimensions and independent scale match PlayCover GraphicsView.
package struct mhyDisplaySettings: Equatable {
    package static let modes = ["应用默认", "自动（跟随显示器）", "1080p", "1440p", "4K", "自定义", "可调整窗口"]
    package static let ratios = [(4, 3), (16, 9), (16, 10)]
    package static let defaultAspectRatio = 1
    package static let defaultMode = 6
    package static let defaultResizeMode = 0
    static let keys = ["resolution", "aspectRatio", "windowWidth", "windowHeight", "customScaler",
                       "resizableAspectRatioType", "resizableAspectRatioWidth", "resizableAspectRatioHeight"]
    package var mode = Self.defaultMode
    package var aspect = Self.defaultAspectRatio
    package var width = 1920
    package var height = 1080
    package var scale = 2.0
    package var resizeMode = Self.defaultResizeMode
    package var ratioWidth = 16
    package var ratioHeight = 9

    package init() {}

    package init(_ settings: mhyPlaySettings) {
        let savedMode = settings["resolution", Self.defaultMode]
        let savedAspect = settings["aspectRatio", Self.defaultAspectRatio]
        let savedResizeMode = settings["resizableAspectRatioType", Self.defaultResizeMode]
        if Self.modes.indices.contains(savedMode) { mode = savedMode }
        if Self.ratios.indices.contains(savedAspect) { aspect = savedAspect }
        if (0...4).contains(savedResizeMode) { resizeMode = savedResizeMode }
        width = settings["windowWidth", 1920]
        height = settings["windowHeight", 1080]
        let savedScale = settings["customScaler", 2.0]
        if savedScale.isFinite, savedScale >= 0.5 { scale = savedScale }
        if resizeMode == 1 {
            ratioWidth = settings["resizableAspectRatioWidth", 16]
            ratioHeight = settings["resizableAspectRatioHeight", 9]
        }
    }

    package func dimensions(screen: CGSize) -> (width: Int, height: Int) {
        switch mode {
        case 1: return (Int(screen.width), Int(screen.height))
        case 2...4:
            let h = [1080, 1440, 2160][mode - 2]
            let ratio = Self.ratios[aspect]
            return (h / ratio.1 * ratio.0, h)
        case 5: return (width, height)
        default: return (1920, 1080)
        }
    }

    // With a baseline, persist only edited controls and their derived dimensions.
    // Without one, emit all required fields for PlayTools' strict plist decoder.
    package func apply(to settings: inout mhyPlaySettings, screen: CGSize,
                       changesFrom initial: Self? = nil) throws {
        guard initial != self else { return }
        let modeChanged = initial?.mode != mode
        let scaleChanged = initial?.scale != scale
        let aspectChanged = (2...4).contains(mode) && initial?.aspect != aspect
        let customChanged = mode == 5 && (initial?.width != width || initial?.height != height)
        let ratioChanged = mode == 6 && (modeChanged || initial?.resizeMode != resizeMode ||
            (resizeMode == 1 && (initial?.ratioWidth != ratioWidth || initial?.ratioHeight != ratioHeight)))
        guard Self.modes.indices.contains(mode), Self.ratios.indices.contains(aspect), (0...4).contains(resizeMode) else {
            throw mhyError("无效的分辨率选项。")
        }
        if scaleChanged && (!scale.isFinite || scale < 0.5 || !(scale * 10).isFinite) {
            throw mhyError("分辨率缩放不能低于 0.5 倍。")
        }
        if mode == 5 && (modeChanged || customChanged) && (!(320...8192).contains(width) || !(240...8192).contains(height)) {
            throw mhyError("请填写有效的窗口宽度和高度。")
        }
        if ratioChanged && resizeMode == 1 && (!(1...8192).contains(ratioWidth) || !(1...8192).contains(ratioHeight)) {
            throw mhyError("请填写有效的窗口长宽比。")
        }
        if modeChanged { settings.set("resolution", mode) }
        if initial == nil || aspectChanged { settings.set("aspectRatio", aspect) }
        if modeChanged || aspectChanged || customChanged {
            let size = dimensions(screen: screen)
            settings.set("windowWidth", size.width)
            settings.set("windowHeight", size.height)
        }
        if scaleChanged { settings.set("customScaler", (scale * 10).rounded() / 10) }
        if initial == nil || ratioChanged {
            let ratio = resizeMode == 0 ? (0, 0) : resizeMode == 1 ? (ratioWidth, ratioHeight) : Self.ratios[resizeMode - 2]
            settings.set("resizableAspectRatioType", resizeMode)
            settings.set("resizableAspectRatioWidth", ratio.0)
            settings.set("resizableAspectRatioHeight", ratio.1)
        }
    }

    package static func autoResolution(_ frame: CGSize, notch: Bool) -> CGSize {
        let ratio = frame.height * 16 / frame.width
        if notch && ratio > 10.3 && ratio < 10.4 {
            return CGSize(width: frame.width, height: (frame.width * 10 / 16).rounded(.down))
        }
        return frame
    }

    @MainActor package static var hasNotch: Bool { NSScreen.screens.contains { $0.safeAreaInsets.top != 0 } }

    @MainActor package static var screenSize: CGSize {
        autoResolution(NSScreen.main?.frame.size ?? CGSize(width: 1920, height: 1080), notch: hasNotch)
    }
}
