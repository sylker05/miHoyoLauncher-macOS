// Direct mouse support for the standalone Catalyst runtime. Keyboard, text input,
// controllers and secondary mouse buttons stay with the game and the system.
import UIKit

// Desktop mode owns native input for the whole launch. Ask UIKit to read the
// game's preference again on return; never force a lock or synthesize a click.
final class DesktopPointer: NSObject, UIGestureRecognizerDelegate {
    static let shared = DesktopPointer()
    private let hover = UIHoverGestureRecognizer()
    private var refreshPending = false

    func install() {
        hover.addTarget(self, action: #selector(hoverChanged))
        hover.cancelsTouchesInView = false
        hover.delaysTouchesEnded = false
        hover.delegate = self
        for name in [UIApplication.didBecomeActiveNotification, UIScene.didActivateNotification,
                     UIWindow.didBecomeKeyNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(didGainFocus), name: name, object: nil)
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool { true }

    @objc private func hoverChanged(_ recognizer: UIHoverGestureRecognizer) {
        // Moving across windows need not change the active app or key window.
        if recognizer.state == .began { scheduleRefresh() }
    }

    @objc private func didGainFocus(_ notification: Notification) { scheduleRefresh() }

    private func scheduleRefresh() {
        guard !refreshPending else { return }
        refreshPending = true
        DispatchQueue.main.async {
            self.refreshPending = false
            // Resolve the foreground scene's key window *after* the transition.
            guard let window = screen.window, !window.isHidden, window.windowLevel == .normal else { return }
            if self.hover.view !== window { window.addGestureRecognizer(self.hover) }
            window.rootViewController?.setNeedsUpdateOfPrefersPointerLocked()
        }
    }
}

final class MouseInput {
    private var contact = -1
    private var lastPoint = CGPoint.zero
    private weak var window: UIWindow?
    private weak var view: UIView?
    private var endScroll: DispatchWorkItem?

    func install() {
        guard let plugin = AKInterface.shared else { return }
        plugin.setupMouseButton(left: true, right: false) { _, down in
            if !down { return self.endScroll == nil && self.finish(.ended) }
            self.finish(.cancelled)
            return self.begin()
        }
        if settings.enableScrollWheel {
            plugin.setupScrollWheel { self.scroll(dx: $0, dy: $1) }
        }
        plugin.setupMouseMoved { _, _ in
            guard self.contact >= 0, self.endScroll == nil, let point = self.position() else { return false }
            self.send(.moved, at: point)
            return true
        }
        NotificationCenter.default.addObserver(forName: UIWindow.didResignKeyNotification,
                                                object: nil, queue: .main) { note in
            if let window = note.object as? UIWindow, window === self.window { self.finish(.cancelled) }
        }
    }

    private func begin() -> Bool {
        guard let window = screen.keyWindow, let point = position(),
              let hit = window.hitTest(point, with: nil), !(hit is UITextInput) else { return false }
        self.window = window
        view = hit
        send(.began, at: point)
        return contact >= 0
    }

    // A wheel gesture is a short drag, never a keyboard shortcut or a second
    // contact during a click. Leave native input alone outside the game view.
    private func scroll(dx: CGFloat, dy: CGFloat) -> Bool {
        let scale = CGFloat(settings.sensitivity) * 8
        guard scale > 0, dx != 0 || dy != 0, endScroll != nil || (contact < 0 && begin()) else { return false }
        endScroll?.cancel()
        let next = CGPoint(x: min(max(0, lastPoint.x + dx * scale), screen.width),
                           y: min(max(0, lastPoint.y - dy * scale), screen.height))
        // Let the run loop deliver .began before the first movement.
        if endScroll == nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(16)) { [weak self] in
                if let self, self.endScroll != nil { self.send(.moved, at: self.lastPoint) }
            }
        } else {
            send(.moved, at: next)
        }
        lastPoint = next
        let end = DispatchWorkItem { [weak self] in _ = self?.finish(.ended) }
        endScroll = end
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(120), execute: end)
        return true
    }

    private func position() -> CGPoint? {
        guard let plugin = AKInterface.shared else { return nil }
        let p = plugin.mousePoint, size = plugin.windowFrame.size
        let rect = screen.screenRect
        guard size.width > 0, size.height > 0 else { return nil }
        let margin: CGFloat = screen.resizable && !screen.fullscreen ? 10 : 0
        guard CGRect(origin: .zero, size: size).insetBy(dx: margin, dy: margin).contains(p) else { return nil }
        let scale = max(rect.width / size.width, rect.height / size.height)
        let point = CGPoint(x: (p.x - size.width / 2) * scale + rect.midX,
                            y: (size.height / 2 - p.y) * scale + rect.midY)
        return rect.contains(point) ? point : nil
    }

    private func send(_ phase: UITouch.Phase, at point: CGPoint) {
        contact = PTFakeMetaTouch.fakeTouchId(contact, at: point, with: phase, in: window, on: view)
        lastPoint = point
    }

    @discardableResult
    private func finish(_ phase: UITouch.Phase) -> Bool {
        endScroll?.cancel()
        endScroll = nil
        guard contact >= 0 else { return false }
        send(phase, at: lastPoint)
        return true
    }
}
