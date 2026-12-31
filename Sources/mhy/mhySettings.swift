import mhyPlayCore
import mhyStorage
import SwiftUI
import mhyCore

// PlayCover stores the hardware identifier, not the localized picker title.
struct mhyDeviceModel: Identifiable {
    let id: String
    let title: String

    static let tablets = [
        Self(id: "iPad6,7", title: "iPad Pro 12.9 英寸（第 1 代） · A9X · 4 GB"),
        Self(id: "iPad8,6", title: "iPad Pro 12.9 英寸（第 3 代） · A12X · 4 GB"),
        Self(id: "iPad13,8", title: "iPad Pro 12.9 英寸（第 5 代） · M1 · 8 GB"),
        Self(id: "iPad14,5", title: "iPad Pro 12.9 英寸（第 6 代） · M2 · 8 GB"),
        Self(id: "iPad16,6", title: "iPad Pro 13 英寸（第 7 代） · M4 · 8 GB")
    ]
    static let phones = [
        Self(id: "iPhone14,3", title: "iPhone 13 Pro Max · A15 · 6 GB"),
        Self(id: "iPhone15,3", title: "iPhone 14 Pro Max · A16 · 6 GB"),
        Self(id: "iPhone16,2", title: "iPhone 15 Pro Max · A17 Pro · 8 GB"),
        Self(id: "iPhone17,2", title: "iPhone 16 Pro Max · A18 Pro · 8 GB")
    ]
}

struct mhyControllerStatus: View {
    @ObservedObject var session: mhyControllerSession

    static func unavailable(for game: mhyGameState?) -> String {
        if game?.launching == true { return "游戏正在启动，等待手柄状态…" }
        if game?.running == true { return "本次启动未提供手柄状态，请检查内置 PlayTools 版本。" }
        return "请先开始游戏才能查看手柄状态"
    }

    static func details(_ count: mhyControllerSession.Snapshot?) -> String {
        guard let count else { return "正在等待游戏报告手柄状态…" }
        let current = count.connected == 0 ? "当前未检测到手柄" : "当前连接：\(count.connected) 个手柄"
        return """
        \(current)　支持扩展按键和摇杆：\(count.extended) 个
        启动时首次检测：\(count.initial) 个　游戏激活：\(count.activations) 次
        本次连接：\(count.connections) 次　断开：\(count.disconnections) 次
        """
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: Self.details(session.snapshot)).lineSpacing(6).textSelection(.enabled)
            if session.snapshot != nil {
                Text("以上是游戏进程检测到的设备，不代表游戏内已开放手柄选项。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct mhyGameSettings: View {
    @State private var entry: mhyInstallation
    let title: String
    @ObservedObject var library: mhyLibrary
    @Environment(\.dismiss) private var dismiss
    @State private var settings: mhyPlaySettings
    @State private var applications: String
    @State private var containers: String
    @State private var applicationError: String?
    @State private var containerError: String?
    @State private var status = ""
    @State private var checkPassed = false
    @FocusState private var deviceHeadingFocused: Bool
    @State private var showingPlugins = false
    @State private var ready = false
    @State private var saving = false
    @State private var editingTools = false
    @State private var toolsAction: mhyPlayToolsAction.SettingsAction?

    init(entry: mhyInstallation, title: String, library: mhyLibrary) {
        _entry = State(initialValue: entry)
        self.title = title
        self.library = library
        _applications = State(initialValue: entry.folders.applications.path)
        _containers = State(initialValue: entry.folders.containers.path)
        _settings = State(initialValue: mhyPlaySettings(
            url: mhyRuntime.settingsURL(entry.id), bundleID: entry.id
        ))
    }

    private func binding<T: Equatable>(_ key: String, _ value: T) -> Binding<T> {
        Binding(get: { settings[key, value] }, set: { settings[key, value] = $0 })
    }

    @State private var display = mhyDisplaySettings()
    @State private var gameOptions: mhyGameOptions?

    private var pathsChanged: Bool {
        applications != entry.folders.applications.path || containers != entry.folders.containers.path
    }

    private func validatePaths() {
        checkPassed = false
        applicationError = entry.pathError(.applications, applications)
        containerError = entry.pathError(.containers, containers)
    }

    private func pathRow(_ kind: mhyGameFolders.Kind, text: Binding<String>, error: String?) -> some View {
        let standard = kind == .applications ? mhyPaths.applications : mhyPaths.containers
        let custom = text.wrappedValue != standard.path
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Text(kind.rawValue).fontWeight(.semibold)
                    .foregroundStyle(error == nil ? mhyTheme.text : Color.red)
                Text(custom ? "自定义" : "默认").font(.caption)
                if checkPassed && !pathsChanged {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        .accessibilityLabel(kind.rawValue + " 路径检查通过")
                }
                Spacer()
                if custom {
                    Button("恢复默认") { text.wrappedValue = standard.path }
                        .buttonStyle(.link).help(standard.path)
                        .accessibilityLabel("恢复默认 " + kind.rawValue + " 路径")
                }
            }
            HStack(spacing: 10) {
                TextField(standard.path, text: text).modifier(mhySettingsInput())
                    .accessibilityLabel(kind.rawValue + " 路径")
                    .help(text.wrappedValue)
                    .overlay {
                        if error != nil {
                            RoundedRectangle(cornerRadius: 8).strokeBorder(Color.red, lineWidth: 1.5)
                                .allowsHitTesting(false)
                        }
                    }
                Button("选择目录") {
                    let panel = NSOpenPanel()
                    panel.title = "选择 " + kind.rawValue + " 目录"
                    panel.canChooseDirectories = true
                    panel.canChooseFiles = false
                    panel.canCreateDirectories = false
                    panel.allowsMultipleSelection = false
                    panel.directoryURL = error == nil ? entry.folders.parent(kind) : standard
                    if panel.runModal() == .OK, let folder = panel.url { text.wrappedValue = folder.path }
                }
                .buttonStyle(mhyActionStyle()).fixedSize()
                .accessibilityLabel("选择 " + kind.rawValue + " 目录")
            }
            if let error { Text(error).foregroundStyle(.red).font(.system(size: 13)) }
            else if custom {
                Text("默认：" + (standard.path as NSString).abbreviatingWithTildeInPath)
                    .font(.caption).textSelection(.enabled)
            }
        }
    }

    private func checkInstallation() {
        status = ""
        validatePaths()
        guard let game = entry.readyGame else { return }
        do {
            _ = try mhyRuntime.launchURL(game)
            checkPassed = true
        } catch { status = error.localizedDescription }
    }

    private var toolsEntry: mhyInstallation? {
        gameOptions != nil && !editingTools ? entry : nil
    }

    private func manageTools(_ action: mhyPlayToolsAction.SettingsAction) {
        guard !editingTools, !pathsChanged, action.entry == entry else { return }
        editingTools = true
        status = ""
        Task { @MainActor in
            defer { editingTools = false }
            do {
                guard let updated = try await mhyPlayToolsAction.run(for: entry, title: title, library: library,
                                                                   expecting: action.status) else { return }
                entry = updated
                checkPassed = false
                gameOptions = try mhyGameOptions(updated)
                status = gameOptions?.hasPlayTools == true ? "已安装内置 PlayTools，下次启动生效。" : "已移除 PlayTools。"
            } catch { status = error.localizedDescription }
        }
    }

    private func save() {
        guard ready, !saving, !editingTools, !library.busy else { return }
        var pending = settings
        do {
            let initial = mhyDisplaySettings(settings)
            if display != initial {
                try display.apply(to: &pending, screen: mhyDisplaySettings.screenSize, changesFrom: initial)
            }
            if !pathsChanged {
                if pending.hasChanges { try library.saveSettings(&pending, for: entry) }
                dismiss()
                return
            }
        } catch {
            status = error.localizedDescription
            return
        }
        guard !mhyRuntime.isRunning(entry.id) else { status = "请先退出游戏，再保存设置。"; return }
        validatePaths()
        guard applicationError == nil, containerError == nil else { status = ""; return }
        let alert = NSAlert()
        alert.messageText = "更改「" + title + "」的游戏路径？"
        alert.informativeText = "仅移动这款游戏的程序或数据到所选目录，不覆盖已有文件。若是重新连接原目录，只更新路径记录。移动完成前请勿拔出硬盘。"
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "确认更改")
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        saving = true
        status = ""
        Task { @MainActor in
            defer { saving = false }
            do {
                let saved = try await library.relocate(entry, applications: applications, containers: containers)
                entry = saved
                if pending.hasChanges { try library.saveSettings(&pending, for: saved) }
                dismiss()
            } catch {
                validatePaths()
                status = error.localizedDescription
            }
        }
    }

    private var deviceWarning: String? {
        guard let gameOptions else { return "请先连接游戏所在磁盘并检查安装。" }
        guard gameOptions.supportsDeviceModel else {
            switch toolsAction?.status {
            case .absent: return "机型未生效。请先添加 PlayTools。"
            case .updateAvailable: return "机型未生效。请退出游戏，点下方「更新 PlayTools」。"
            case .external: return "无法确认游戏自带的 PlayTools 支持机型设置。"
            case .managed: return "当前内置 PlayTools 不支持机型设置，请更新启动器。"
            case nil: return "尚未确认 PlayTools 支持机型设置。"
            }
        }
        return settings.launchDeviceModel == nil ? "机型编号无效，请重新选择。" : nil
    }

    private var windowOptions: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 16) {
                Picker("iOS 机型", selection: $settings.deviceModel) {
                    ForEach(mhyDeviceModel.tablets) { Text($0.title).tag($0.id) }
                    Divider()
                    ForEach(mhyDeviceModel.phones) { Text($0.title).tag($0.id) }
                    if !(mhyDeviceModel.tablets + mhyDeviceModel.phones).contains(where: { $0.id == settings.deviceModel }) {
                        Divider()
                        Text("其他机型（\(settings.deviceModel)）").tag(settings.deviceModel)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .disabled(gameOptions?.supportsDeviceModel != true)
                Picker("分辨率", selection: $display.mode) {
                    ForEach(mhyDisplaySettings.modes.indices, id: \.self) { i in
                        Text(mhyDisplaySettings.modes[i]).tag(i)
                    }
                }.frame(width: 226)
            }
            .pickerStyle(.menu).controlSize(.large)
            if let deviceWarning {
                Text(deviceWarning).font(.caption).foregroundStyle(mhySettingsStyle.foreground)
            }
            mhyResolutionOptions(display: $display)
            HStack(spacing: 32) {
                Toggle("全屏启动", isOn: $settings.launchNativeFullScreen)
                    .help("等待游戏主窗口稳定后进入 macOS 原生全屏空间。")
                    .disabled(gameOptions?.supportsWindowMode != true)
                Toggle("性能面板", isOn: $settings.metalHUD)
                    .help("下次启动这款游戏时显示帧率和 GPU 等性能信息。")
            }
            if gameOptions?.supportsWindowMode != true {
                Text(gameOptions == nil ? "启动窗口设置需要连接游戏所在磁盘。" :
                     gameOptions?.hasPlayTools == true ? "全屏启动需要更新内置 PlayTools。" : "全屏启动需要添加内置 PlayTools。")
                    .font(.caption).foregroundStyle(mhySettingsStyle.foreground)
            }
            if settings.canRestoreFullScreen(for: entry.readyGame) {
                Button("恢复旧版全屏修改") {
                    let alert = NSAlert()
                    alert.messageText = "恢复旧版全屏设置修改前的游戏信息文件？"
                    alert.informativeText = "仅还原与备份匹配的 Info.plist 并验证签名。不会重新签名或更改全屏启动设置。"
                    alert.addButton(withTitle: "取消")
                    alert.addButton(withTitle: "恢复")
                    guard alert.runModal() == .alertSecondButtonReturn else { return }
                    do {
                        try settings.restoreLegacyFullScreen(for: entry)
                        status = "已恢复原始 Info.plist，签名校验通过。"
                    } catch { status = error.localizedDescription }
                }.buttonStyle(mhyActionStyle()).disabled(pathsChanged || library.busy)
            }
        }
    }

    var body: some View {
        mhyDialog(title + " · 游戏设置", close: { dismiss() }) {
            ScrollViewReader { reader in
                mhySettingsContent {
                    HStack(spacing: 16) {
                        mhySettingsStyle.heading("设备与窗口").fixedSize()
                            .focusable().focused($deviceHeadingFocused).focusEffectDisabled()
                        Spacer(minLength: 0)
                        Text(entry.id + "   v" + entry.version).textSelection(.enabled)
                    }
                    windowOptions.disabled(!ready)
                    mhyTheme.separator.frame(height: 1)
                    mhySettingsStyle.heading("游戏路径")
                    pathRow(.applications, text: $applications, error: applicationError)
                    pathRow(.containers, text: $containers, error: containerError)
                        .id("containers")
                    mhyTheme.separator.frame(height: 1)
                    mhySettingsStyle.heading("鼠标")
                    Toggle("鼠标滚轮", isOn: binding("enableScrollWheel", true)).disabled(!ready)
                    mhySettingsSlider(title: "鼠标灵敏度", value: binding("sensitivity", 50.0), range: 0...100)
                        .disabled(!ready)
                    mhyTheme.separator.frame(height: 1)
                    mhySettingsStyle.heading("手柄")
                    let game = library.games.first { $0.installation?.id == entry.id }
                    if let session = game?.controllers {
                        mhyControllerStatus(session: session)
                    } else {
                        Text(verbatim: mhyControllerStatus.unavailable(for: game))
                    }
                    if !status.isEmpty {
                        Text(status).foregroundStyle(mhySettingsStyle.foreground)
                            .textSelection(.enabled).id("status")
                    }
                }
                .onChange(of: checkPassed) { _, passed in
                    if passed { reader.scrollTo("containers", anchor: .bottom) }
                }
                .onChange(of: status) { _, value in if !value.isEmpty { reader.scrollTo("status", anchor: .bottom) } }
            }
        } footer: {
            if saving || editingTools {
                ProgressView().controlSize(.small)
                Text(editingTools ? "正在处理内置 PlayTools…" : "正在保存，请勿断开硬盘…")
                Spacer()
            } else {
                Button("检查安装", action: checkInstallation)
                    .buttonStyle(mhyActionStyle()).disabled(pathsChanged)
                Button("插件管理") { showingPlugins = true }.buttonStyle(mhyActionStyle())
                if let action = toolsAction, action.entry == toolsEntry {
                    Button(action.title, role: action.status == .managed ? .destructive : nil) { manageTools(action) }
                        .buttonStyle(mhyActionStyle())
                        .disabled(pathsChanged || !library.games.contains {
                            action.isEnabled(for: $0, busy: library.busy)
                        })
                }
                Spacer()
                Button("取消") { dismiss() }.buttonStyle(mhyActionStyle()).keyboardShortcut(.cancelAction)
                Button("保存", action: save).buttonStyle(mhyActionStyle(primary: true))
                    .disabled(!ready || library.busy).keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: 752, height: 628)
        .defaultFocus($deviceHeadingFocused, true)
        .disabled(saving || editingTools).interactiveDismissDisabled(saving || editingTools)
        .task(id: toolsEntry) { [toolsEntry] in
            toolsAction = nil
            guard let entry = toolsEntry else { return }
            let state = try? await mhyPlayToolsAction.status(for: entry)
            guard !Task.isCancelled else { return }
            toolsAction = .init(entry: entry, status: state)
        }
        .sheet(isPresented: $showingPlugins) {
            mhyPluginManager(title: title, plugin: mhyDesktopPlugin(bundleID: entry.id),
                             runtime: gameOptions)
        }
        .onAppear {
            guard !ready else { return }
            validatePaths()
            do {
                gameOptions = try? mhyGameOptions(entry)
                try settings.load()
                display = mhyDisplaySettings(settings)
                ready = true
            } catch { status = error.localizedDescription }
        }
        .onChange(of: applications) {
            checkPassed = false
            applicationError = entry.pathError(.applications, applications)
        }
        .onChange(of: containers) {
            checkPassed = false
            containerError = entry.pathError(.containers, containers)
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in
            validatePaths()
            if gameOptions == nil, let options = try? mhyGameOptions(entry) {
                gameOptions = options
            }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in
            validatePaths()
            if entry.application == nil { gameOptions = nil }
        }
    }
}
