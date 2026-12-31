import Combine
import SwiftUI
import mhyPlayCore

let games = mhyGame.all.map { $0.name }

// Standalone SwiftPM PNGs aren't cached by Image(named:). Download ticks also redraw the launcher.
private let artworkCache: NSCache<NSString, NSImage> = {
    let cache = NSCache<NSString, NSImage>()
    cache.totalCostLimit = 64 * 1024 * 1024
    return cache
}()

func mhyArtwork(_ name: String) -> Image {
    let key = name as NSString
    if let cached = artworkCache.object(forKey: key) { return Image(nsImage: cached) }
    guard let url = Bundle.module.url(forResource: name, withExtension: "png"),
          let image = NSImage(contentsOf: url) else {
        return Image(systemName: "photo")
    }
    let pixels = image.representations.first.map { $0.pixelsWide * $0.pixelsHigh } ?? 0
    artworkCache.setObject(image, forKey: key, cost: pixels * 4)
    return Image(nsImage: image)
}

struct mhyGameInfo: Decodable {
    struct mhyPost: Decodable, Identifiable {
        let id, title, date, type, link: String
    }
    struct mhyBanner: Decodable {
        let name, link: String
    }
    let intro: String
    let posts: [mhyPost]
    let banners: [mhyBanner]

    static let all: [mhyGameInfo] = {
        let url = Bundle.module.url(forResource: "games", withExtension: "json")!
        return try! JSONDecoder().decode([mhyGameInfo].self, from: Data(contentsOf: url))
    }()
}

struct mhyGameAction: View {
    let state: mhyGameState
    let animated: Bool
    let run: () -> Void

    // The symbol's cutouts reveal the current button fill, including hover and press.
    private func icon(_ name: String) -> some View {
        Image(systemName: name)
            .resizable().symbolRenderingMode(.monochrome).scaledToFit()
            .frame(width: 32, height: 32)
            .accessibilityHidden(true)
    }

    var body: some View {
        Group {
            if let task = state.task {
                Button(action: run) {
                    mhyProgress(title: task.activity, transfer: task.transfer, animated: animated)
                }
                .buttonStyle(.plain)
                .accessibilityHint("打开任务进度页")
            } else if state.running {
                Button(action: run) {
                    HStack(spacing: 8) {
                        icon("pause.circle.fill")
                        Text("运行中…").minimumScaleFactor(0.8)
                    }
                }
                .buttonStyle(mhyActionStyle(.game))
                .help("关闭游戏")
                .accessibilityHint("确认后立即关闭游戏")
            } else {
                Button(action: run) {
                    HStack(spacing: 8) {
                        if state.offersDownload || state.showsStart {
                            icon(state.showsStart ? "play.circle.fill" : "arrow.down.circle.fill")
                        }
                        Text(state.button)
                    }
                }
                .buttonStyle(mhyActionStyle(.game))
            }
        }
        .frame(width: mhyTheme.actionWidth)
    }
}

struct mhyLauncher: View {
    static let defaultSize = NSSize(width: 1280, height: 720)
    static let minimumSize = NSSize(width: 900, height: 600)

    @StateObject private var media = mhyMedia()
    private var selectedMedia: mhyMedia? { media.selection?.game == game ? media : nil }

    private var info: mhyGameInfo { selectedMedia?.info ?? mhyGameInfo.all[game] }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var animated: Bool { !reduceMotion }
    private var home: mhyHomeSettings { account.preferences.home }
    private var newsRequest: mhyMedia.NewsRequest {
        .init(selection: media.selection, banners: home.showBanners, notices: home.showNotices)
    }
    @State private var details = false
    @ObservedObject var account: mhyAccount
    @ObservedObject var library: mhyLibrary
    @State private var game: Int
    @State private var versionRequest = 0
    @State private var showingHub: Bool
    private let loadOnlineMedia: Bool
    init(library: mhyLibrary, showingHub: Bool = false, loadOnlineMedia: Bool = true) {
        self.library = library
        self.account = library.account
        self.loadOnlineMedia = loadOnlineMedia
        _showingHub = State(initialValue: showingHub)
        let selection = library.account.preferences.game
        _game = State(initialValue: games.indices.contains(selection) ? selection : 0)
    }
    var expanded: Bool { account.preferences.expanded }
    private func toggleSidebar() {
        withAnimation(animated ? .easeInOut(duration: 0.22) : nil) {
            account.preferences.expanded.toggle()
        }
        account.save()
    }
    @State private var settings: mhySettingsPage?
    @State private var gameSettings = false
    private var state: mhyGameState { library.games[game] }
    @State private var hover = -1
    @State private var menuHovered = false
    @State private var settingsHovered = false
    @State private var brandHovered = false
    @State private var hubHovered = false
    @State private var taskMinimized = false
    private var showingTask: Bool { !showingHub && state.task != nil && !taskMinimized }

    // Keep the request pending until the current sheet or installation notice closes.
    private var postInstallSheet: Binding<mhyLibrary.PluginRequest?> {
        guard !details, settings == nil, !gameSettings, library.acquisition == nil,
              library.closeRequest == nil, !library.showPathAlert, library.message == nil else {
            return .constant(nil)
        }
        return $library.postInstallPlugins
    }

    private func toggleHub() {
        withAnimation(animated ? .easeInOut(duration: 0.22) : nil) {
            showingHub.toggle()
            if expanded {
                account.preferences.expanded = false
                account.save()
            }
        }
    }

    private var otherTask: Int? {
        library.games.indices.first { $0 != game && library.games[$0].task != nil }
    }

    private func icon(_ index: Int) -> some View {
        mhyCatalogArt(game: index, source: media.display(for: index)?.icon?.url, fallback: "icon")
    }

    func select(_ index: Int) {
        withAnimation(animated ? .easeInOut(duration: 0.38) : nil) {
            account.preferences.expanded = false
            showingHub = false
            taskMinimized = false
            game = index
            media.select(game: index, account: account)
        }
        account.preferences.game = index
        account.save()
        versionRequest += 1
    }

    private var gameMenu: some View {
        Menu {
            Button("游戏设置") { gameSettings = true }.disabled(state.installation == nil)
            if let installed = state.installed, state.needsUpdate {
                Button("启动已安装版本") { library.launch(installed) }
                    .disabled(state.launchActive || state.task != nil)
            }
            Button("卸载游戏", role: .destructive) { library.confirmUninstall(game) }
                .disabled(state.installation == nil || library.busy)
        } label: {
            Image(systemName: "line.3.horizontal").font(.system(size: 20, weight: .semibold))
                .foregroundStyle(mhyTheme.secondaryLabel.opacity(menuHovered ? 1 : 0.56))
                .frame(width: 56, height: mhyTheme.actionHeight)
                .contentShape(Circle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .frame(width: 56, height: mhyTheme.actionHeight)
        .background(menuHovered ? mhyTheme.menuOpen : mhyTheme.menuPlate,
                    in: RoundedRectangle(cornerRadius: mhyTheme.actionRadius))
        .onHover { menuHovered = $0 }
        .help("游戏选项").accessibilityLabel("游戏选项")
    }

    private var gameActions: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let index = otherTask {
                Button { select(index) } label: {
                    HStack(spacing: 8) {
                        icon(index).frame(width: 24, height: 24)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                        Text(games[index]).lineLimit(1)
                        Text(library.games[index].button).monospacedDigit().fixedSize()
                        Image(systemName: "chevron.right").font(.caption)
                    }
                    .font(.system(size: 13, weight: .medium))
                    .padding(6).padding(.trailing, 6)
                    .background(mhyTheme.panel.opacity(0.92), in: RoundedRectangle(cornerRadius: 10))
                }.help("查看进行中的任务")
            }
            HStack(spacing: 8) {
                Button { details = true } label: {
                    HStack(spacing: 5) {
                        Text(state.actionSummary).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
                        Image(systemName: "chevron.right").font(.caption)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(mhyTheme.ink.opacity(0.58), in: Capsule())
                }.help("游戏详情")
                if state.task?.canCancelDownload == true {
                    Spacer(minLength: 0)
                    Button { library.cancelDownload(game) } label: {
                        Label("取消下载", systemImage: "stop.circle.fill").fixedSize()
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .background(mhyTheme.ink.opacity(0.82), in: Capsule())
                    }
                    .accessibilityLabel("取消当前下载")
                    .help("立即停止当前下载")
                }
            }
            .font(.system(size: 13, weight: .medium))
            HStack(spacing: 8) {
                mhyGameAction(state: state, animated: animated) {
                    if state.task != nil { taskMinimized = false }
                    else { library.run(game) }
                }
                .disabled(state.launching || (otherTask != nil && !state.showsStart && !state.running))
                gameMenu
            }
        }
        .frame(width: mhyTheme.actionWidth + 8 + 56, alignment: .leading)
        // Official .hyp-launcher-page .content .launch-button: bottom 60, right 60.
        .offset(x: -26, y: -28)
    }

    @ViewBuilder private var gameContent: some View {
        if showingHub {
            mhyGameHub(states: library.games, media: media, animated: animated, select: select, close: toggleHub)
        } else if let task = state.task, !taskMinimized {
            mhyDownloadPage(game: game, progress: task, animated: animated,
                            cancel: { library.cancelDownload(game) }) {
                taskMinimized = true
            }
            .padding(.leading, 80)
        } else {
            VStack {
                Spacer()
                HStack(alignment: .bottom) {
                    if home.showBanners || home.showNotices {
                        mhyNewsPanel(info: info, game: game, interval: account.preferences.interval, settings: home,
                                     images: selectedMedia?.banners ?? [:], animated: animated,
                                     promotion: selectedMedia?.promotion)
                            .id(game).transition(.opacity.combined(with: .offset(y: 12)))
                    }
                    Spacer()
                    gameActions
                }
            }.padding(.leading, 108).padding(.trailing, 34).padding(.top, 29).padding(.bottom, 32)
        }
    }

    private var brandButton: some View {
        Button(action: toggleSidebar) {
            HStack(spacing: 15) {
                mhyArtwork("sidebar-mark").resizable().interpolation(.high).scaledToFit()
                    .frame(width: 48, height: 48)
                    .accessibilityHidden(true)
                if expanded {
                    Text("米哈游启动器 macOS 版").font(.system(size: 16, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.75)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.left").font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(mhyTheme.secondaryLabel)
                        .padding(.trailing, 8)
                }
            }
            .padding(.horizontal, 8)
            .frame(width: expanded ? 239 : 64, height: 56, alignment: .leading)
            .background(.white.opacity(brandHovered ? 0.09 : 0), in: RoundedRectangle(cornerRadius: 12))
            .contentShape(Rectangle())
        }
        .padding(.horizontal, 8)
        .onHover { brandHovered = $0 }
        .help(expanded ? "收起游戏列表" : "展开游戏列表")
        .accessibilityLabel(expanded ? "米哈游启动器 macOS 版，收起游戏列表" : "米哈游启动器 macOS 版，展开游戏列表")
    }

    private func sidebarButton(_ title: String, selected: Bool, action: @escaping () -> Void,
                               @ViewBuilder icon: () -> some View) -> some View {
        Button(action: action) {
            HStack(spacing: 15) {
                // Keep the smaller grid centered in the same 48pt slot as the game artwork.
                icon().frame(width: 48, height: 48)
                if expanded {
                    Text(title).font(.system(size: 15, weight: .medium)).lineLimit(1)
                        .foregroundStyle(selected ? mhyTheme.gold : mhyTheme.text)
                }
            }
            .padding(.horizontal, 16)
            .frame(width: expanded ? 255 : 80, alignment: .leading)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func gameButton(_ index: Int) -> some View {
        let selected = !showingHub && game == index
        let tile = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return sidebarButton(games[index], selected: selected, action: { select(index) }) {
            icon(index)
                .clipShape(tile)
                .overlay { tile.strokeBorder(selected ? mhyTheme.gold : .clear, lineWidth: 2) }
        }
        .opacity(selected || hover == index ? 1 : 0.74)
        .animation(animated ? .easeOut(duration: 0.16) : nil, value: hover)
        .onHover { hover = $0 ? index : -1 }
        .help(games[index])
    }

    private var hubButton: some View {
        let tint = showingHub ? mhyTheme.gold : Color.white.opacity(hubHovered ? 1 : 0.8)
        return sidebarButton("全部游戏", selected: showingHub, action: toggleHub) {
            VStack(spacing: 3) {
                ForEach(0..<2) { _ in
                    HStack(spacing: 3) {
                        ForEach(0..<2) { _ in
                            RoundedRectangle(cornerRadius: 1.75, style: .circular)
                                .frame(width: 8.5, height: 8.5)
                        }
                    }
                }
            }
            .foregroundStyle(tint)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(mhyTheme.hubPlate, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            .animation(animated ? .easeOut(duration: 0.16) : nil, value: hubHovered)
        }
        .onHover { hubHovered = $0 }
        .help(showingHub ? "返回游戏主页" : "全部游戏")
    }

    var body: some View {
        ZStack {
            // Keep the backdrop across task changes, but don't play a movie behind the hub.
            if !showingHub {
                mhyBackdrop(game: game, backdrop: selectedMedia?.background, online: loadOnlineMedia,
                            animated: animated && home.mode != .still)
            }
            gameContent.animation(animated ? .easeInOut(duration: 0.22) : nil, value: showingTask)
                .overlay(alignment: .topTrailing) {
                    Button { settings = .general } label: {
                        Image(systemName: "gearshape").font(.system(size: 18, weight: .medium))
                            .frame(width: 36, height: 36)
                            .background(mhyTheme.ink.opacity(settingsHovered ? 0.72 : 0.46), in: Circle())
                            .contentShape(Circle())
                    }
                    .onHover { settingsHovered = $0 }
                    .help("启动器设置").accessibilityLabel("启动器设置")
                    .keyboardShortcut(",", modifiers: .command)
                    .padding(.top, 29).padding(.trailing, 34)
                }
            if !showingHub, !showingTask, media.available.count > 1 {
                mhyNextBackground(scene: media.background?.scene, interval: home.backgroundInterval,
                                  paused: settings != nil || expanded || reduceMotion) {
                    media.advance(account: account)
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            if expanded {
                Color.black.opacity(0.2).onTapGesture { toggleSidebar() }.transition(.opacity)
            }
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 16) {
                    brandButton
                    VStack(alignment: .leading, spacing: 16) {
                        ForEach(games.indices, id: \.self) { index in gameButton(index) }
                        mhyTheme.text.opacity(0.22)
                            .frame(width: expanded ? 223 : 48, height: 1).padding(.horizontal, 16)
                        hubButton
                    }
                    .frame(maxHeight: .infinity, alignment: .bottom)
                }.font(.system(size: 17)).padding(.top, 45).padding(.bottom, 20)
                    .background(mhyTheme.ink.opacity(expanded ? 0.97 : 0.78))
                    .overlay(alignment: .trailing) { mhyTheme.separator.frame(width: 1) }
                Spacer()
            }
        }
        .frame(minWidth: Self.minimumSize.width, idealWidth: Self.defaultSize.width, maxWidth: .infinity,
               minHeight: Self.minimumSize.height, idealHeight: Self.defaultSize.height, maxHeight: .infinity)
        .background(Color.black)
        .ignoresSafeArea(.container, edges: .top)
        .foregroundColor(.white).buttonStyle(mhyPressStyle())
        .onAppear {
            guard media.selection == nil else { return }
            let previous = account.preferences.backgrounds
            media.select(game: game, account: account)
            if account.preferences.backgrounds != previous { account.save() }
        }
        .task(id: media.selection) { [selection = media.selection] in
            if loadOnlineMedia, let selection { await media.load(selection, account: account) }
        }
        .task(id: newsRequest) { [newsRequest] in
            if loadOnlineMedia { await media.loadNews(newsRequest) }
        }
        .onChange(of: home.mode) {
            media.select(game: game, account: account)
        }
        .onKeyPress(.upArrow) {
            guard !showingHub else { return .ignored }
            select((game + games.count - 1) % games.count)
            return .handled
        }
        .onKeyPress(.downArrow) {
            guard !showingHub else { return .ignored }
            select((game + 1) % games.count)
            return .handled
        }
        .onChange(of: state.task != nil) { _, active in
            if !active { taskMinimized = false }
        }
        .onExitCommand {
            if expanded { toggleSidebar() }
            else if showingHub { toggleHub() }
            else if showingTask { taskMinimized = true }
        }
        .sheet(isPresented: $details) {
            mhyDialog("游戏详情", close: { details = false }) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        HStack(spacing: 14) {
                            icon(game).frame(width: 60, height: 60)
                                .clipShape(RoundedRectangle(cornerRadius: 14))
                            VStack(alignment: .leading, spacing: 6) {
                                Text(games[game]).font(.title2.bold())
                                Text(state.summary).foregroundStyle(.secondary)
                            }
                        }
                        Text(info.intro).lineSpacing(5)
                        if let entry = state.installation { Text(entry.id).foregroundStyle(.secondary) }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(24)
                }
            } footer: {
                Spacer()
                Button("完成") { details = false }.buttonStyle(mhyActionStyle(primary: true))
                    .keyboardShortcut(.defaultAction)
            }.frame(width: 550, height: 420)
        }
        .sheet(item: $settings) { page in
            mhyPreferencesView(library: library, account: account, page: page)
        }
        .sheet(isPresented: Binding(get: { library.acquisition != nil },
                                    set: { if !$0 { library.acquisition = nil } })) {
            if let index = library.acquisition {
                mhyAcquireView(index: index, library: library, account: account)
            }
        }
        .sheet(isPresented: $gameSettings) {
            if let entry = state.installation {
                mhyGameSettings(entry: entry, title: games[game], library: library)
            }
        }
        .sheet(item: postInstallSheet) { request in
            mhyPluginManager(title: request.title, plugin: mhyDesktopPlugin(bundleID: request.entry.id),
                             runtime: try? mhyGameOptions(request.entry), checkForUpdates: loadOnlineMedia)
        }
        .alert(item: $library.closeRequest) { request in
            Alert(title: Text("立即关闭「\(library.games[request.index].game.name)」？"),
                  message: Text("游戏将被强制关闭，未保存的进度可能会丢失。"),
                  primaryButton: .destructive(Text("立即关闭")) { library.closeGame(request) },
                  secondaryButton: .cancel(Text("取消")))
        }
        .alert("找不到游戏路径", isPresented: $library.showPathAlert) {
            Button("游戏设置") { gameSettings = true }
            Button("取消", role: .cancel) {}
        } message: {
            Text("请在游戏设置中检查标红的路径。旧版外置目录需先连接硬盘，再迁回启动器目录。")
        }
        .alert("米哈游启动器 macOS 版", isPresented: Binding(
            get: { library.message != nil },
            set: { if !$0 { library.message = nil } }
        )) {
            Button("确定") { library.message = nil }
        } message: { Text(library.message ?? "") }
        .task { await library.refreshPackages() }
        .task(id: versionRequest) {
            // Restoring the last page is not a click, even when it is already selected.
            guard versionRequest > 0 else { return }
            await library.refresh()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in library.scan() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in library.scan() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await library.refreshPackages() }
        }
    }
}

private final class mhyLauncherWindow: NSWindow {
    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown, event.clickCount == 2,
           !styleMask.contains(.fullScreen), attachedSheet == nil,
           isTitleStrip(event.locationInWindow) {
            // Use zoom even when the system title-bar preference is set to minimize.
            performZoom(nil)
            return
        }
        super.sendEvent(event)
    }

    private func isTitleStrip(_ point: NSPoint) -> Bool {
        // The first 28pt are reserved above all SwiftUI controls, including the back button.
        guard point.y >= frame.height - 28, point.y < frame.height, (0..<frame.width).contains(point.x) else {
            return false
        }
        for type in [ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            if let button = standardWindowButton(type), button.convert(button.bounds, to: nil).contains(point) {
                return false
            }
        }
        return true
    }
}

/// Dedicated login window: ignores user/AppKit close attempts until login succeeds.
private final class mhyLockedWindow: NSWindow {
    var allowsClose = false

    override func performClose(_ sender: Any?) {
        guard allowsClose else { return }
        super.performClose(sender)
    }

    override func close() {
        guard allowsClose else { return }
        super.close()
    }
}

@main
final class mhyApp: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var window: NSWindow?
    private var loginWindow: NSWindow?
    private var library: mhyLibrary?
    private var loginAllowsClose = false
    private var accountObservation: AnyCancellable?

    static func main() {
        let app = NSApplication.shared
        let delegate = mhyApp()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) {
            app.run()
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let url = Bundle.module.url(forResource: "launcher", withExtension: "png"),
           let image = NSImage(contentsOf: url) {
            NSApp.applicationIconImage = mhyDockIcon.make(from: image)
        }
        let menu = NSMenu()
        let appItem = menu.addItem(withTitle: "米哈游启动器 macOS 版", action: nil, keyEquivalent: "")
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "退出米哈游启动器 macOS 版", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        let windowItem = menu.addItem(withTitle: "窗口", action: nil, keyEquivalent: "")
        let windowMenu = NSMenu(title: "窗口")
        windowMenu.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "缩放", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windowMenu.addItem(withTitle: "关闭", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowItem.submenu = windowMenu
        NSApp.mainMenu = menu

        let library = mhyLibrary(account: mhyAccount())
        self.library = library
        let window = Self.makeLauncherWindow(mhyLauncher(library: library))
        window.delegate = self
        self.window = window

        accountObservation = library.account.$preferences
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in self?.syncLoginWindow() }
            }
        if library.account.availableAccounts.isEmpty {
            presentLoginWindow()
        } else {
            window.makeKeyAndOrderFront(nil)
        }
        NSApp.activate()
    }

    @MainActor
    static func makeLauncherWindow(_ launcher: mhyLauncher) -> NSWindow {
        var size = mhyLauncher.defaultSize
        if let available = NSScreen.main?.visibleFrame.size {
            size.width = max(mhyLauncher.minimumSize.width, min(size.width, available.width))
            size.height = max(mhyLauncher.minimumSize.height, min(size.height, available.height))
        }
        let window = mhyLauncherWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "米哈游启动器 macOS 版"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.backgroundColor = .black
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false

        let host = NSHostingView(rootView: launcher)
        host.safeAreaRegions = []
        // AppKit owns the window size; changing SwiftUI pages must not resize it.
        host.sizingOptions = []
        window.contentView = host
        window.contentMinSize = mhyLauncher.minimumSize
        window.setContentSize(size)
        window.center()
        return window
    }

    @MainActor
    private func makeLoginWindow(account: mhyAccount) -> NSWindow {
        let size = NSSize(width: 480, height: 420)
        let login = mhyLockedWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        login.title = "登录 Apple 账号"
        login.titleVisibility = .hidden
        login.titlebarAppearsTransparent = true
        login.titlebarSeparatorStyle = .none
        login.backgroundColor = NSColor(red: 0x24 / 255, green: 0x26 / 255, blue: 0x2B / 255, alpha: 1)
        login.level = .modalPanel
        login.isMovableByWindowBackground = true
        login.isReleasedWhenClosed = false
        login.delegate = self
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            login.standardWindowButton(button)?.isHidden = true
        }
        let host = NSHostingView(rootView: mhyLoginGateView(account: account))
        host.safeAreaRegions = []
        login.contentView = host
        login.setContentSize(size)
        login.center()
        return login
    }

    @MainActor
    private func presentLoginWindow() {
        guard let library else { return }
        if loginWindow == nil {
            loginWindow = makeLoginWindow(account: library.account)
        }
        window?.ignoresMouseEvents = true
        loginWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    @MainActor
    private func syncLoginWindow() {
        guard let library else { return }
        if library.account.availableAccounts.isEmpty {
            presentLoginWindow()
            return
        }
        guard let login = loginWindow else { return }
        loginAllowsClose = true
        if let locked = login as? mhyLockedWindow { locked.allowsClose = true }
        login.close()
        loginWindow = nil
        loginAllowsClose = false
        window?.ignoresMouseEvents = false
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func windowWillUseStandardFrame(_ window: NSWindow, defaultFrame newFrame: NSRect) -> NSRect {
        window.screen?.visibleFrame ?? newFrame
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if sender === loginWindow { return loginAllowsClose }
        // Keep the main window alive while the mandatory login is still outstanding.
        if loginWindow != nil { return false }
        return true
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if let loginWindow {
            loginWindow.makeKeyAndOrderFront(nil)
        } else if let window {
            window.makeKeyAndOrderFront(nil)
        }
        NSApp.activate()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        library?.account.disconnect()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}
