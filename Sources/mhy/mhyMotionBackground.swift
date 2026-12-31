import SwiftUI
import WebKit
import mhyStorage

// The official video and the poster belong to a single catalog entry. Never probe
// other files in the cache when an entry has no video or playback fails.
struct mhyMotionBackground: NSViewRepresentable {
    let poster: URL
    let video: URL?
    let online: Bool

    func makeNSView(context: Context) -> MovieView {
        let view = MovieView(frame: .zero)
        view.wantsLayer = true
        return view
    }

    func updateNSView(_ view: MovieView, context: Context) {
        view.source = Source(poster: poster, video: video, online: online)
    }

    static func dismantleNSView(_ view: MovieView, coordinator: ()) {
        view.source = nil
    }

    struct Source: Equatable {
        let poster: URL
        let video: URL?
        let online: Bool
    }

    final class MovieView: NSView, WKNavigationDelegate {
        var source: Source? { didSet { refresh() } }
        private var active: Source?
        private var loading: Task<Void, Never>?
        private var player: WKWebView?
        private var frames: CALayer?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            for name in [NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification,
                         NSWindow.didChangeOcclusionStateNotification] {
                center.removeObserver(self, name: name, object: nil)
                if let window {
                    center.addObserver(self, selector: #selector(windowChanged), name: name, object: window)
                }
            }
            refresh()
        }

        @objc private func windowChanged() { refresh() }

        private func refresh() {
            let visible = window?.occlusionState.contains(.visible) == true && window?.isMiniaturized == false
            let target = visible ? source : nil
            guard target != active else { return }
            active = target
            loading?.cancel()
            loading = nil
            stopPlayer()
            frames?.removeFromSuperlayer()
            frames = nil
            guard let target else { return }
            loading = Task { [weak self] in
                if let url = target.video,
                   let file = await mhyMediaSource.cachedMovie(url, in: target.poster.deletingLastPathComponent(),
                                                               online: target.online),
                   !Task.isCancelled, self?.play(file) == true { return }
                guard !Task.isCancelled, let decoder = await mhyWebPSequence.open(target.poster) else { return }
                var deadline = ContinuousClock.now
                while let frame = await decoder.next() {
                    guard !Task.isCancelled, self != nil else { return }
                    self?.display(frame.image)
                    deadline = max(deadline + frame.delay, .now)
                    do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
                }
            }
        }

        private func display(_ image: CGImage) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if frames == nil {
                let canvas = CALayer()
                canvas.contentsGravity = .resizeAspectFill
                canvas.frame = bounds
                canvas.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
                layer?.addSublayer(canvas)
                frames = canvas
            }
            frames?.contents = image
            CATransaction.commit()
        }

        private func stopPlayer() {
            player?.navigationDelegate = nil
            player?.pauseAllMediaPlayback(completionHandler: nil)
            player?.stopLoading()
            player?.removeFromSuperview()
            player = nil
        }

        // AVPlayer cannot reliably decode the launcher's VP9/WebM clips. WebKit reads
        // only this game's cache, never a remote page. The HTML contains no API data.
        private func play(_ file: URL) -> Bool {
            let folder = file.deletingLastPathComponent()
            let page = folder.appendingPathComponent(".player.html")
            let html = """
            <!doctype html><meta http-equiv="Content-Security-Policy" content="default-src 'none'; media-src file:; style-src 'unsafe-inline'">
            <style>body{margin:0;overflow:hidden}video{width:100vw;height:100vh;object-fit:cover}</style>
            <video muted loop playsinline disablepictureinpicture></video>
            """
            guard mhyPaths.contains(file), mhyPaths.contains(page, allowMissing: true),
                  (try? Data(html.utf8).write(to: page, options: .atomic)) != nil else { return false }
            let configuration = WKWebViewConfiguration()
            configuration.websiteDataStore = .nonPersistent()
            configuration.defaultWebpagePreferences.allowsContentJavaScript = false
            configuration.mediaTypesRequiringUserActionForPlayback = []
            let web = WKWebView(frame: bounds, configuration: configuration)
            web.autoresizingMask = [.width, .height]
            web.alphaValue = 0
            web.navigationDelegate = self
            addSubview(web)
            player = web
            web.loadFileURL(page, allowingReadAccessTo: folder)
            return true
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard webView === player, let name = active?.video?.lastPathComponent else { return }
            // Keep the static poster visible until a frame has actually been decoded.
            webView.callAsyncJavaScript("""
                const video = document.querySelector('video');
                video.muted = true;
                video.src = encodeURIComponent(name);
                return await new Promise(resolve => {
                    video.onerror = () => resolve(false);
                    video.requestVideoFrameCallback(() => resolve(true));
                    video.play().catch(() => resolve(false));
                    setTimeout(() => resolve(false), 10000);
                });
                """, arguments: ["name": name], in: nil, in: .defaultClient) { [weak self, weak webView] result in
                    guard let self, let webView, webView === self.player else { return }
                    if case .success(let ready) = result, ready as? Bool == true { webView.alphaValue = 1 }
                    else { self.stopPlayer() }
                }
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            if webView === player { stopPlayer() }
        }
    }
}
