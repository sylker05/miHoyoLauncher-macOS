import SwiftUI
import UniformTypeIdentifiers
import mhyPlayCore
import mhyStorage

struct mhyPluginManager: View {
    let title: String
    let plugin: mhyDesktopPlugin
    var runtime: mhyGameOptions? = nil
    var checkForUpdates = true
    var fetch: mhyDesktopPlugin.Fetch? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false
    @State private var files = [URL]()
    @State private var enabled = Set<String>()
    @State private var missing = Set<String>()
    @State private var report = [String: String]()
    @State private var desktop: URL?
    @State private var desktopVersion: String?
    @State private var release: mhyDesktopPlugin.Release?
    @State private var checkingVersion = true
    @State private var job: Task<Void, Never>?
    @State private var downloadProgress: Double?
    @State private var message = ""
    @State private var confirmation: Confirmation?

    private enum Confirmation: Identifiable {
        case download, remove(URL), enable(URL)
        var id: String { title }
        var title: String {
            switch self {
            case .enable(let file): return "启用「\(file.lastPathComponent)」？"
            case .download: return "下载第三方插件？"
            case .remove(let file): return "移除「\(file.lastPathComponent)」？"
            }
        }
    }

    private var busy: Bool { job != nil }

    var body: some View {
        mhyDialog((plugin.listing == .starRail ? plugin.listing.games : title) + " · 插件管理", close: { dismiss() }) {
            VStack(alignment: .leading, spacing: 10) {
                desktopRow
                HStack(spacing: 8) {
                    Text("本地插件 · \(files.count)").fontWeight(.semibold)
                    Spacer()
                    Text(runtime == nil ? "未连接游戏" : runtime?.supportsPlugins == true ? "启用后下次启动生效" : runtime?.hasPlayTools == true ? "请先在游戏设置更新 PlayTools" : "请先在游戏设置添加 PlayTools")
                        .foregroundStyle(.secondary).font(.caption)
                        .help("仅加载你明确启用的插件。启用或停用插件不改动游戏包。")
                }
                ScrollView {
                    if files.isEmpty {
                        Text("暂无插件，可导入本地 .dylib 文件。")
                            .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
                    } else {
                        VStack(spacing: 4) {
                            ForEach(files, id: \.self) { file in pluginRow(file) }
                        }
                    }
                }
                if !message.isEmpty {
                    Text(message).font(.callout).lineLimit(2).textSelection(.enabled).help(message)
                }
            }
            .font(.system(size: 14)).padding(.horizontal, 32).padding(.vertical, 12)
        } footer: {
            Button("导入插件", action: chooseFile).buttonStyle(mhyActionStyle()).disabled(busy)
            Spacer()
            Button(job == nil ? "完成" : "取消下载") {
                if let job { job.cancel() } else { dismiss() }
            }.buttonStyle(mhyActionStyle(primary: true)).keyboardShortcut(.cancelAction)
        }
        .frame(width: 600, height: 384)
        .onAppear { refresh() }
        .task {
            if checkForUpdates { release = try? await plugin.latestRelease(fetch: fetch) }
            checkingVersion = false
        }
        .onDisappear { job?.cancel() }
        .alert(item: $confirmation, content: alert)
    }

    private var versionText: String {
        if let release { return "最新版本 \(release.version)" }
        return checkingVersion ? "正在获取版本…" : "版本暂不可用"
    }

    private var desktopRow: some View {
        ZStack(alignment: .trailing) {
            Button { openURL(plugin.listing.releases) } label: {
                HStack(spacing: 14) {
                    Image(systemName: "puzzlepiece.extension.fill").font(.system(size: 24)).foregroundStyle(mhyTheme.gold)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(plugin.listing.title).font(.headline)
                        Text("\(plugin.listing.owner) · \(plugin.listing.games) · \(versionText)")
                            .font(.callout).lineLimit(1).truncationMode(.middle).opacity(hovered ? 1 : 0.67)
                    }
                    .foregroundStyle(hovered ? mhyTheme.gold : mhyTheme.text)
                    Spacer(minLength: 4)
                }
                .padding(.leading, 16).padding(.trailing, 156)
                .frame(maxWidth: .infinity).frame(height: 74).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help("打开插件发布页 · " + versionText).accessibilityAddTraits(.isLink)
            .background(HandCursor()).onHover { hovered = $0 }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: hovered)
            Group {
                if job != nil {
                    VStack(spacing: 5) {
                        ProgressView(value: downloadProgress).progressViewStyle(.linear).frame(width: 112)
                        Text(downloadProgress.map { "正在下载 · \(Int($0 * 100))%" } ?? "正在准备下载…").font(.caption)
                    }.frame(width: 132)
                } else if let desktop {
                    Button("在访达中显示") { reveal(desktop) }
                } else {
                    Button("下载并添加") { confirmation = .download }.disabled(checkingVersion)
                }
            }.buttonStyle(mhyActionStyle()).padding(.trailing, 14)
        }
        .background(.white.opacity(hovered ? 0.09 : 0.055), in: RoundedRectangle(cornerRadius: 10))
    }

    static func loadResult(_ code: String?) -> String {
        switch code {
        case "loaded": return "最近启动：已加载"
        case "pending": return "最近启动：尚未收到加载结果"
        case "changed": return "文件已变化，请停用后重新确认"
        case "signature": return "加载失败：系统未接受插件签名"
        case "dependency": return "加载失败：缺少依赖库或符号"
        case "platform": return "加载失败：平台或架构不兼容"
        case "failed": return "加载失败：请检查插件兼容性"
        default: return "下次启动时尝试加载"
        }
    }

    private func status(_ name: String) -> String {
        if missing.contains(name) { return "文件缺失，请先停用" }
        guard enabled.contains(name) else { return "未启用" }
        guard runtime?.supportsPlugins == true else { return "已启用 · 需要支持插件的内置 PlayTools" }
        guard runtime?.supportsPluginReports == true else { return "已启用 · 更新 PlayTools 可查看加载结果" }
        return "已启用 · " + Self.loadResult(report[name])
    }

    private func pluginRow(_ file: URL) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Button { reveal(file) } label: {
                        Label(file.lastPathComponent, systemImage: "doc").lineLimit(1).truncationMode(.middle)
                    }.help("在访达中显示 · " + file.lastPathComponent)
                    if file == desktop, let desktopVersion {
                        Text(verbatim: desktopVersion).font(.caption).lineLimit(1).truncationMode(.middle)
                            .foregroundStyle(.secondary).help("本地版本 " + desktopVersion)
                    }
                }
                Text(status(file.lastPathComponent)).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if enabled.contains(file.lastPathComponent) {
                Button("停用") { change(false, file: file) }.disabled(busy)
            } else {
                Button("启用") { confirmation = .enable(file) }
                    .disabled(busy || runtime?.supportsPlugins != true)
            }
            Button("移除") { confirmation = .remove(file) }.foregroundStyle(mhyTheme.gold).disabled(busy)
        }.buttonStyle(.plain).padding(.vertical, 4)
    }

    private func alert(_ action: Confirmation) -> Alert {
        let text: String
        let button: Alert.Button
        switch action {
        case .enable(let file):
            text = "插件将在这款游戏的进程中执行，可访问游戏数据。仅启用你信任的文件，重启游戏后生效。"
            button = .default(Text("启用")) { change(true, file: file) }
        case .download:
            text = "将下载 \(plugin.listing.owner) 发布的 \(plugin.listing.title)（\(plugin.listing.filename)）。插件包含可执行代码，请仅添加信任的来源。"
            button = .default(Text("下载并添加"), action: download)
        case .remove(let file):
            text = "只移除插件库中的副本，不修改原文件或游戏包。"
            button = .destructive(Text("移除")) {
                do {
                    try plugin.remove(named: file.lastPathComponent)
                    message = "已从插件库移除。"
                } catch { message = "移除失败，请检查文件权限。" }
                refresh()
            }
        }
        return Alert(title: Text(action.title), message: Text(text), primaryButton: button, secondaryButton: .cancel(Text("取消")))
    }

    private func change(_ active: Bool, file: URL) {
        do {
            try plugin.setEnabled(active, named: file.lastPathComponent)
            message = active ? "已启用，重启游戏后生效。" : "已停用，重启游戏后生效。"
        } catch { message = active ? "无法启用，请检查插件格式和签名。" : error.localizedDescription }
        refresh()
    }

    private func refresh() {
        do {
            files = try plugin.files()
            enabled = try plugin.enabledNames()
            // Keep missing approvals visible so the user can disable them.
            report = mhyGameOptions.pluginReport(id: plugin.bundleID)
            missing = enabled.subtracting(files.map(\.lastPathComponent))
            files += missing.sorted().map { mhyPaths.playToolsPlugins.appendingPathComponent(plugin.bundleID).appendingPathComponent($0) }
            desktop = try plugin.storedFile()
            desktopVersion = try plugin.storedVersion()
        } catch {
            files = []; desktop = nil; desktopVersion = nil
            message = "插件库路径不可用，请检查文件和目录。"
        }
    }

    private func reveal(_ file: URL) {
        if let url = try? plugin.storedFile(named: file.lastPathComponent) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else { refresh() }
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.title = "导入插件"
        panel.message = "请选择信任的 ARM64 动态库。导入只复制文件，不会运行插件。"
        panel.allowedContentTypes = [UTType(filenameExtension: "dylib") ?? .data]
        panel.resolvesAliases = false
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        var errors = [String]()
        for url in panel.urls {
            do { try plugin.importPlugin(from: url) }
            catch { errors.append((error as? mhyError)?.localizedDescription ?? "无法读取或保存所选插件。") }
        }
        refresh()
        let count = panel.urls.count - errors.count
        message = "已导入 \(count) 个插件。" + (errors.first.map { "\(errors.count) 个失败：" + $0 } ?? "")
    }

    private func download() {
        guard !busy else { return }
        message = ""
        downloadProgress = nil
        job = Task { @MainActor in
            defer { job = nil; downloadProgress = nil; refresh() }
            do {
                if release == nil { release = try await plugin.latestRelease(fetch: fetch) }
                let version = try await plugin.add(release: release, progress: { downloadProgress = $0 }, fetch: fetch)
                message = "\(version) · 已校验，点击「启用」后生效。"
            } catch {
                if Task.isCancelled { message = "已取消下载。" }
                else if let issue = error as? mhyError { message = issue.localizedDescription }
                else { message = "下载或保存失败，请检查网络和目录权限后重试。" }
            }
        }
    }
}

// AppKit owns the cursor lifetime, including when the sheet closes under the mouse.
private struct HandCursor: NSViewRepresentable {
    final class CursorView: NSView {
        override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    func makeNSView(context: Context) -> CursorView { CursorView() }
    func updateNSView(_ nsView: CursorView, context: Context) {}
}
