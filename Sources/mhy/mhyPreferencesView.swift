import mhyPlayCore
import mhyStorage
import SwiftUI
import mhyCore

enum mhySettingsStyle {
    static let foreground = mhyTheme.text
    static let body = foreground.opacity(0.8)

    static func heading(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(foreground)
            .frame(minHeight: 22)
            .accessibilityAddTraits(.isHeader)
    }
}

private struct mhySettingsCheckbox: ToggleStyle {
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
        let highlighted = hovered && enabled
        let foreground = highlighted ? mhyTheme.text : mhySettingsStyle.body
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 10) {
                ZStack {
                    if configuration.isOn {
                        shape.fill(highlighted ? mhyTheme.goldHover : mhyTheme.gold)
                        Image(systemName: "checkmark")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(mhyTheme.ink)
                    } else {
                        shape.strokeBorder(foreground.opacity(highlighted ? 1 : 0.65), lineWidth: 1.5)
                    }
                }.frame(width: 20, height: 20)
                configuration.label.frame(minHeight: 20).foregroundStyle(foreground)
            }
            .frame(minHeight: 32)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.55)
        .onHover { hovered = $0 }
        .accessibilityRepresentation { Toggle(configuration).toggleStyle(.checkbox) }
    }
}

struct mhySettingsSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double? = nil
    var suffix = ""
    @Environment(\.isEnabled) private var enabled
    @FocusState private var focused: Bool
    @State private var hovered = false

    // ImageRenderer cannot draw NSSlider. Keep it as the only input and accessibility element.
    private var track: some View {
        GeometryReader { geometry in
            let fraction = (value - range.lowerBound) / (range.upperBound - range.lowerBound)
            let filled = max(0, geometry.size.width - 16) * CGFloat(min(1, max(0, fraction)))
            ZStack(alignment: .leading) {
                Capsule().fill(mhyTheme.track)
                    .frame(height: 4)
                    .overlay(alignment: .leading) {
                        Capsule().fill(mhyTheme.gold).frame(width: filled)
                    }
                    .padding(.horizontal, 8)
                Circle().fill(hovered ? mhyTheme.goldHover : mhyTheme.gold)
                    .frame(width: 16, height: 16)
                    .overlay {
                        if focused { Circle().stroke(mhyTheme.text, lineWidth: 1.5).padding(-3) }
                    }
                    .offset(x: filled)
            }
            .frame(height: geometry.size.height)
        }
        .background(mhyTheme.panel)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder private var input: some View {
        if let step {
            Slider(value: $value, in: range, step: step) { Text(title) }
        } else {
            Slider(value: $value, in: range) { Text(title) }
        }
    }

    var body: some View {
        let display = value.formatted(.number.precision(.fractionLength(0))) + suffix
        HStack(spacing: 16) {
            Text(title).fixedSize().accessibilityHidden(true)
            input.labelsHidden().focused($focused)
                .frame(height: 32)
                .overlay { track }
                .onHover { hovered = $0 && enabled }
                .accessibilityValue(display)
            Text(display).monospacedDigit().foregroundStyle(mhyTheme.text)
                .frame(minWidth: 44, alignment: .trailing).fixedSize().accessibilityHidden(true)
        }
        .opacity(enabled ? 1 : 0.55)
    }
}

struct mhySettingsInput: ViewModifier {
    @FocusState private var focused: Bool
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        let outline = hovered && enabled ? mhyTheme.outlineHover : mhyTheme.separator
        content
            .textFieldStyle(.plain)
            .focused($focused)
            .foregroundStyle(mhySettingsStyle.foreground)
            .padding(.horizontal, 12)
            .frame(minHeight: 36)
            .background(.white.opacity(0.04), in: shape)
            .overlay {
                shape.strokeBorder(focused ? mhyTheme.gold : outline).allowsHitTesting(false)
            }
            .onHover { hovered = $0 }
    }
}

struct mhySettingsContent<Content: View>: View {
    var spacing: CGFloat = 16
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: spacing) { content }
                .font(.system(size: 14))
                .lineSpacing(3)
                .foregroundStyle(mhySettingsStyle.body)
                .toggleStyle(mhySettingsCheckbox())
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 32)
                .padding(.vertical, 20)
        }
    }
}

private struct mhySettingsDetail: View {
    let title: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).fontWeight(.semibold).foregroundStyle(mhyTheme.text).frame(minHeight: 20)
            Text(value).fixedSize(horizontal: false, vertical: true).frame(minHeight: 20)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct mhySettingsFolder: View {
    let title: String
    let url: URL
    var action = "打开目录"

    var body: some View {
        HStack(spacing: 16) {
            mhySettingsDetail(title: title, value: (url.path as NSString).abbreviatingWithTildeInPath)
                .help(url.path)
            Button(action) {
                if mhyPaths.contains(url, under: url) { NSWorkspace.shared.open(url) }
            }
                .buttonStyle(mhyActionStyle()).fixedSize()
                .disabled(!mhyPaths.contains(url, under: url))
                .accessibilityLabel("在访达中打开\(title)")
        }
    }
}

struct mhyAccountsView: View {
    @ObservedObject var account: mhyAccount
    @State private var email = ""
    @State private var password = ""
    @State private var code = ""
    @State private var adding = false

    private func loginField<Field: View>(_ title: String, @ViewBuilder field: () -> Field) -> some View {
        HStack(spacing: 12) {
            Text(title).frame(width: 72, alignment: .leading).accessibilityHidden(true)
            field().modifier(mhySettingsInput()).accessibilityLabel(title)
        }
    }

    private var login: some View {
        VStack(alignment: .leading, spacing: 12) {
            loginField("Apple 账号") { TextField("", text: $email) }
                .disabled(account.verification)
            loginField("密码") { SecureField("", text: $password) }
                .disabled(account.verification)
            HStack(spacing: 16) {
                if account.verification {
                    loginField("验证码") { TextField("", text: $code) }
                        .accessibilityHint("请输入双重认证验证码")
                } else {
                    Spacer()
                }
                if account.verification || adding {
                    Button("取消登录") {
                        account.disconnect()
                        password = ""
                        code = ""
                        adding = false
                    }.buttonStyle(mhyActionStyle()).disabled(account.busy)
                }
                Button(account.verification ? "提交验证码" : "登录") {
                    Task {
                        await account.login(email: email.trimmingCharacters(in: .whitespacesAndNewlines),
                                            password: password, code: code)
                        if !account.verification {
                            password = ""
                            code = ""
                            adding = false
                        }
                    }
                }
                .buttonStyle(mhyActionStyle(primary: true))
                .disabled(email.isEmpty || password.isEmpty || account.busy || (account.verification && code.isEmpty))
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    mhySettingsStyle.heading("Apple 账号")
                    Text("用于查询可用版本和下载已购游戏，账号须与所选商店区域一致。")
                        .font(.system(size: 12)).foregroundStyle(mhySettingsStyle.body)
                }
                if !account.availableAccounts.isEmpty {
                    Picker("Apple 账号", selection: Binding(
                        get: { account.selected?.id },
                        set: { id in account.select(account.availableAccounts.first { $0.id == id }) }
                    )) {
                        Text("未选择").tag(nil as UUID?)
                        ForEach(account.availableAccounts) { profile in
                            Text(profile.displayName).tag(Optional(profile.id))
                        }
                    }
                    .labelsHidden().pickerStyle(.menu).controlSize(.large)
                    .frame(maxWidth: .infinity)
                    .help(account.selected?.displayName ?? "未选择")
                    .disabled(account.busy || account.verification)
                }
            }
            if adding || account.selected == nil || account.selected?.needsLogin == true || account.verification {
                login
            } else {
                HStack(spacing: 16) {
                    Button("添加账号") { email = ""; adding = true }
                    Button("重新登录") { email = account.selected?.email ?? ""; adding = true }
                    Spacer()
                    Button("退出当前账号") { Task { await account.logout() } }
                }.buttonStyle(mhyActionStyle()).disabled(account.busy)
            }
            if let error = account.error {
                Text(error).fixedSize(horizontal: false, vertical: true).foregroundStyle(.red)
            }
        }
    }
}

/// Standalone mandatory login window shown when the launcher has no usable account.
struct mhyLoginGateView: View {
    @ObservedObject var account: mhyAccount
    @State private var email = ""
    @State private var password = ""
    @State private var code = ""

    private func loginField<Field: View>(_ title: String, @ViewBuilder field: () -> Field) -> some View {
        HStack(spacing: 12) {
            Text(title).frame(width: 72, alignment: .leading).accessibilityHidden(true)
            field().modifier(mhySettingsInput()).accessibilityLabel(title)
        }
    }

    private var appIcon: Image {
        if let url = Bundle.module.url(forResource: "launcher", withExtension: "png"),
           let image = NSImage(contentsOf: url) {
            return Image(nsImage: image)
        }
        return Image(systemName: "person.crop.circle.fill")
    }

    private var submit: () -> Void {
        {
            Task {
                await account.login(email: email.trimmingCharacters(in: .whitespacesAndNewlines),
                                    password: password, code: code)
                if !account.verification {
                    password = ""
                    code = ""
                }
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                appIcon.resizable().scaledToFit().frame(width: 52, height: 52)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    mhySettingsStyle.heading("登录 Apple 账号")
                    Text("用于查询可用版本和下载已购游戏，登录成功后才能使用启动器。")
                        .font(.system(size: 12)).foregroundStyle(mhySettingsStyle.body)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            mhyTheme.separator.frame(height: 1)
            VStack(alignment: .leading, spacing: 12) {
                loginField("Apple 账号") { TextField("", text: $email) }
                    .disabled(account.verification)
                loginField("密码") { SecureField("", text: $password) }
                    .disabled(account.verification)
                if account.verification {
                    loginField("验证码") { TextField("", text: $code) }
                        .accessibilityHint("请输入双重认证验证码")
                }
            }
            if let error = account.error {
                Text(error).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(.red)
            }
            Spacer(minLength: 0)
            HStack {
                Spacer()
                Button(account.verification ? "提交验证码" : "登录", action: submit)
                    .buttonStyle(mhyActionStyle(primary: true))
                    .keyboardShortcut(.defaultAction)
                    .disabled(email.isEmpty || password.isEmpty || account.busy
                              || (account.verification && code.isEmpty))
            }
        }
        .padding(30)
        .frame(width: 480, height: 420, alignment: .topLeading)
        .background(mhyTheme.panel)
        .preferredColorScheme(.dark)
        .tint(mhyTheme.gold)
        .onExitCommand {}
    }
}

enum mhySettingsPage: String, CaseIterable, Identifiable {
    case general = "常规设置"
    case downloads = "下载与安装"
    case account = "Apple 账号"
    var id: Self { self }
    var icon: String {
        switch self {
        case .general: return "slider.horizontal.3"
        case .downloads: return "arrow.down.circle"
        case .account: return "person.crop.circle"
        }
    }
}

struct mhyPreferencesView: View {
    @ObservedObject var library: mhyLibrary
    @ObservedObject var account: mhyAccount
    @State var page: mhySettingsPage = .general
    @State private var hoveredPage: mhySettingsPage?
    @Environment(\.dismiss) private var dismiss

    private func finish() {
        account.save()
        dismiss()
    }

    private var navigation: some View {
        VStack(spacing: 4) {
            ForEach(mhySettingsPage.allCases) { item in
                let selected = page == item
                let hovered = hoveredPage == item
                Button { page = item } label: {
                    HStack(spacing: 12) {
                        Image(systemName: item.icon).font(.system(size: 16)).frame(width: 20)
                            .accessibilityHidden(true)
                        Text(item.rawValue).font(.system(size: 14, weight: selected ? .semibold : .regular))
                        Spacer()
                    }
                    .padding(.horizontal, 20).frame(height: 44)
                    .foregroundStyle(selected ? mhyTheme.gold : mhySettingsStyle.foreground.opacity(hovered ? 1 : 0.8))
                    .background(.white.opacity(selected ? 0.08 : (hovered ? 0.04 : 0)),
                                in: RoundedRectangle(cornerRadius: 8))
                    .overlay(alignment: .leading) {
                        if selected { Capsule().fill(mhyTheme.gold).frame(width: 3, height: 20) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { active in
                    if active { hoveredPage = item }
                    else if hoveredPage == item { hoveredPage = nil }
                }
                .accessibilityAddTraits(selected ? .isSelected : [])
                .disabled(page == .account && (account.verification || account.busy))
            }
            Spacer()
        }
        .padding(.horizontal, 12).padding(.top, 16)
        .frame(width: 192)
        .background(mhyTheme.ink.opacity(0.5))
        .overlay(alignment: .trailing) { mhyTheme.separator.frame(width: 1) }
    }

    @ViewBuilder private var options: some View {
        switch page {
        case .general:
            mhySettingsStyle.heading("游戏背景")
            Picker("背景模式", selection: $account.preferences.home.mode) {
                ForEach(mhyBackgroundMode.allCases, id: \.self) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            mhySettingsSlider(title: "背景轮播间隔", value: $account.preferences.home.backgroundInterval,
                              range: 5...120, step: 5, suffix: " 秒")
            mhyTheme.separator.frame(height: 1)
            mhySettingsStyle.heading("资讯轮播图")
            Toggle("显示资讯轮播图", isOn: $account.preferences.home.showBanners)
            mhySettingsSlider(title: "资讯轮播间隔", value: $account.preferences.interval,
                              range: 3...12, step: 1, suffix: " 秒")
                .disabled(!account.preferences.home.showBanners)
            mhyTheme.separator.frame(height: 1)
            mhySettingsStyle.heading("公告列表")
            HStack {
                Toggle("显示公告", isOn: $account.preferences.home.showNotices)
                Spacer()
                Picker("显示条数", selection: $account.preferences.home.noticeCount) {
                    ForEach(1...4, id: \.self) { count in Text("\(count) 条").tag(count) }
                }
                .pickerStyle(.menu).fixedSize().disabled(!account.preferences.home.showNotices)
            }
        case .downloads:
            mhySettingsStyle.heading(page.rawValue)
            mhySettingsFolder(title: "应用目录", url: mhyPaths.applications)
            mhyTheme.separator.frame(height: 1)
            mhySettingsFolder(title: "下载目录", url: mhyPaths.downloads)
        case .account:
            mhyAccountsView(account: account).disabled(library.busy)
        }
    }

    var body: some View {
        mhyDialog("启动器设置", close: finish) {
            HStack(spacing: 0) {
                navigation
                mhySettingsContent(spacing: page == .general ? 14 : 20) { options }.id(page)
            }
        } footer: {
            Spacer()
            Button("完成", action: finish).buttonStyle(mhyActionStyle(primary: true))
                .keyboardShortcut(.defaultAction)
        }
        .frame(width: 800, height: 560)
        .onExitCommand(perform: finish)
        .onChange(of: account.availableAccounts.isEmpty) { _, empty in
            if empty { finish() }
        }
    }
}

/// The search text and public store metadata are never submitted as version choices.
struct mhyAcquisitionSelection {
    struct VersionContext: Hashable {
        let region: String
        let bundleID: String
        let appID: Int64?
        let accountID: UUID?
    }

    private let game: mhyGame
    private(set) var options: mhyAcquisition
    private(set) var selectedApp: mhyStoreApp?

    init(game: mhyGame) {
        self.game = game
        options = mhyAcquisition(game: game)
    }

    var bundleFieldValue: String {
        if selectedApp != nil { return options.identifier }
        return options.identifier.isEmpty ? "按游戏名称搜索…" : "\(game.name)（默认）"
    }

    func versionContext(accountID: UUID?) -> VersionContext {
        let appID = options.selectedStoreID ?? (options.usesDefaultListing(game) ? game.storeID : nil)
        return VersionContext(region: options.region, bundleID: options.identifier, appID: appID, accountID: accountID)
    }

    mutating func changeRegion(_ region: String) {
        guard region != options.region else { return }
        options.region = region
        options.bundleID = ""
        options.selectedStoreID = nil
        options.version = ""
        selectedApp = nil
    }

    mutating func select(_ app: mhyStoreApp, in region: String) {
        guard region == options.region, app.trackId > 0, let bundleID = app.bundleId else { return }
        var next = options
        next.bundleID = bundleID
        next.selectedStoreID = app.trackId
        next.version = ""
        guard next.validationError == nil else { return }
        selectedApp = app
        options = next
    }

    mutating func clearVersion() { options.version = "" }

    mutating func reconcileVersion(with available: [String], from context: VersionContext, accountID: UUID?) {
        guard let version = options.requestedVersion, !available.contains(version) else { return }
        setVersion(nil, from: context, accountID: accountID)
    }

    mutating func setVersion(_ version: String?, from context: VersionContext, accountID: UUID?) {
        // A popover may still deliver a click after SwiftUI replaced its source view.
        guard context == versionContext(accountID: accountID), context.appID != nil else { return }
        if let version {
            guard accountID != nil, mhyGameState.versionParts(version) != nil else { return }
        }
        options.version = version ?? ""
    }

    mutating func reset(for game: mhyGame) { self = Self(game: game) }
}

private struct mhyStoreIcon: View {
    let url: URL?
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().scaledToFit()
            } else {
                Image(systemName: "app").font(.system(size: 36))
            }
        }
        .frame(width: 56, height: 56)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .accessibilityHidden(true)
        .task(id: url) {
            image = nil
            guard let url, let (data, response) = try? await mhyStoreClient.session.data(from: url),
                  !Task.isCancelled, (response as? HTTPURLResponse)?.statusCode == 200 else { return }
            image = NSImage(data: data)
        }
    }
}

struct mhyStoreSearchCell: View {
    let app: mhyStoreApp
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            HStack(spacing: 12) {
                mhyStoreIcon(url: app.artworkURL)
                VStack(alignment: .leading, spacing: 4) {
                    Text(app.displayName).font(.system(size: 15, weight: .semibold))
                    if let seller = app.sellerName, !seller.isEmpty { Text(seller) }
                    Text(app.bundleId ?? "").monospaced().truncationMode(.middle)
                        .foregroundStyle(mhySettingsStyle.body)
                }
                Spacer(minLength: 0)
                VStack(alignment: .trailing, spacing: 4) {
                    if let version = app.version, !version.isEmpty { Text("v\(version)") }
                    if let price = app.formattedPrice { Text(price) }
                }.fixedSize()
                Image(systemName: "chevron.right").accessibilityHidden(true)
            }
            .font(.system(size: 12)).lineLimit(1).padding(.vertical, 10)
            .modifier(mhySettingsInput()).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(app.bundleId ?? app.displayName)
    }
}

struct mhyStoreSearchView: View {
    let region: String
    var query: (mhyStoreSearch) async throws -> [mhyStoreApp] = { try await $0.results() }
    let select: (mhyStoreApp, String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var phase: Phase = .idle

    private enum Phase {
        case idle, searching(mhyStoreSearch), results([mhyStoreApp]), failed(String)
    }

    private var request: mhyStoreSearch { mhyStoreSearch(text, region: region) }

    private func submit() {
        guard !request.term.isEmpty else { return }
        phase = .searching(request)
    }

    private func search(_ submitted: mhyStoreSearch) async {
        do {
            let apps = try await query(submitted)
            guard !Task.isCancelled, submitted == request else { return }
            phase = .results(apps)
        } catch {
            guard !Task.isCancelled, submitted == request else { return }
            phase = .failed(error.localizedDescription)
        }
    }

    @ViewBuilder private var results: some View {
        switch phase {
        case .idle:
            Text("输入游戏名称或完整包名，按回车或点击搜索。")
        case .searching(let query):
            ProgressView("正在搜索游戏…").task(id: query) { await search(query) }
        case .failed(let message):
            Text(message).foregroundStyle(.red).padding(.horizontal, 32)
        case .results(let apps):
            if apps.isEmpty {
                Text("当前商店未找到匹配的游戏，请核对名称、包名或商店区域。")
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(apps) { app in
                            mhyStoreSearchCell(app: app) {
                                select(app, region)
                                dismiss()
                            }
                        }
                    }.padding(.horizontal, 32).padding(.bottom, 16)
                }
            }
        }
    }

    var body: some View {
        mhyDialog("搜索游戏 · \(mhyStoreClient.regionName(for: region))商店", close: { dismiss() }) {
            VStack(spacing: 16) {
                HStack(spacing: 12) {
                    TextField("游戏名称", text: $text).modifier(mhySettingsInput())
                        .onSubmit(submit)
                        .onChange(of: request) { phase = .idle }
                    Button("搜索", action: submit).buttonStyle(mhyActionStyle(primary: true))
                        .disabled(request.term.isEmpty)
                }.padding(.horizontal, 32)
                results.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .font(.system(size: 14)).foregroundStyle(mhySettingsStyle.body).padding(.top, 20)
        } footer: {
            Spacer()
            Button("取消") { dismiss() }.buttonStyle(mhyActionStyle()).keyboardShortcut(.cancelAction)
        }
        .frame(width: 608, height: 496)
    }
}

private struct mhyStoreField: View {
    let title: String
    let value: String
    let icon: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Text(title).frame(width: 64, alignment: .leading)
                HStack(spacing: 8) {
                    Text(value).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                    Image(systemName: icon).accessibilityHidden(true)
                }.modifier(mhySettingsInput())
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(title).accessibilityValue(value)
    }
}

private struct mhyVersionPicker: View {
    let context: mhyAcquisitionSelection.VersionContext
    @ObservedObject var account: mhyAccount
    @Binding var selection: mhyAcquisitionSelection
    @Binding var loadedContext: mhyAcquisitionSelection.VersionContext?
    @State private var presented = false
    @State private var versions: [String]?
    @State private var issue: String?
    @State private var loadToken = 0

    private var requestedVersion: String? { selection.options.requestedVersion }
    private var fieldValue: String { requestedVersion ?? "-" }
    private static let unavailableMessage = "请先在苹果商店获取该游戏后才能获取版本号"

    private func apply(_ values: [String], context: mhyAcquisitionSelection.VersionContext) -> Bool {
        let current = selection.versionContext(accountID: account.selected?.id)
        guard context == current, account.selected?.id == context.accountID else { return false }
        selection.reconcileVersion(with: values, from: context, accountID: account.selected?.id)
        if values.isEmpty {
            versions = nil
            issue = Self.unavailableMessage
            if loadedContext == context { loadedContext = nil }
        } else {
            versions = values
            issue = nil
            if selection.options.requestedVersion == nil,
               let latest = values.first {
                selection.setVersion(latest, from: context, accountID: account.selected?.id)
            }
            loadedContext = context
        }
        return true
    }

    private func load() async {
        guard let appID = context.appID else { return }
        let accountID = account.selected?.id
        if let cached = account.cachedVersions(appID: appID, region: context.region, accountID: accountID) {
            guard apply(cached.versions, context: context) else { return }
            // Choices cached by an earlier launch are shown right away; refresh them
            // quietly and reconcile if the store list has changed since then.
            guard !cached.fresh else { return }
            if let values = try? await account.availableVersions(appID: appID, region: context.region,
                                                                 accountID: context.accountID, refreshing: true),
               !Task.isCancelled {
                _ = apply(values, context: context)
            }
            return
        }
        do {
            let values = try await account.availableVersions(appID: appID, region: context.region, accountID: context.accountID)
            guard !Task.isCancelled else { return }
            _ = apply(values, context: context)
        } catch {
            let current = selection.versionContext(accountID: account.selected?.id)
            guard !Task.isCancelled, context == current, account.selected?.id == context.accountID else { return }
            versions = nil
            issue = (error as? mhyService.ClientError) == .server("not_found")
                ? Self.unavailableMessage : error.localizedDescription
            if loadedContext == context { loadedContext = nil }
        }
    }

    private func choice(_ version: String) -> some View {
        let selected = requestedVersion == version
        return Button {
            selection.setVersion(version, from: context, accountID: account.selected?.id)
            presented = false
        } label: {
            HStack {
                Text(version).lineLimit(1)
                Spacer()
                if selected { Image(systemName: "checkmark").foregroundStyle(mhyTheme.gold) }
            }
            .frame(height: 32).padding(.horizontal, 12).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }

    var body: some View {
        mhyStoreField(title: "版本号", value: fieldValue, icon: "chevron.up.chevron.down") {
            // The store can add or remove versions even when the account and product stay the same.
            versions = nil
            issue = nil
            presented = true
            loadToken += 1
        }
        .disabled(context.appID == nil || account.busy || account.verification)
        .task(id: loadToken) {
            guard loadToken > 0 else { return }
            await load()
        }
        .popover(isPresented: $presented, arrowEdge: .bottom) {
            VStack(spacing: 4) {
                if let versions {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(versions, id: \.self) { version in choice(version) }
                        }
                    }.frame(height: min(256, CGFloat(versions.count) * 32))
                } else if let issue {
                    Text(issue).fixedSize(horizontal: false, vertical: true).padding(8)
                    Button("重试") { self.issue = nil; loadToken += 1 }.padding(.bottom, 8)
                } else {
                    ProgressView("正在获取可用版本…").padding(12)
                }
            }
            .padding(4).frame(width: 280)
        }
    }
}

struct mhyAcquireView: View {
    let index: Int
    @ObservedObject var library: mhyLibrary
    @ObservedObject var account: mhyAccount
    @Environment(\.dismiss) private var dismiss
    @State private var showLogin = false
    @State private var showIssue = false
    @State private var refreshedIndex: Int?
    @State private var showSearch = false
    @State private var selection: mhyAcquisitionSelection
    @State private var loadedVersionContext: mhyAcquisitionSelection.VersionContext?

    init(index: Int, library: mhyLibrary, account: mhyAccount) {
        self.index = index
        self.library = library
        self.account = account
        _selection = State(initialValue: mhyAcquisitionSelection(game: mhyGame.all[index]))
    }

    private var options: mhyAcquisition { selection.options }
    private var versionsReady: Bool {
        let context = selection.versionContext(accountID: account.selected?.id)
        return loadedVersionContext == context && options.requestedVersion != nil
    }
    private var needsLoginForm: Bool {
        showLogin || account.selected == nil || account.selected?.needsLogin == true || account.verification
    }
    // Changes when the product, region or account changes, or once the account is
    // free again after login/other requests, so the warm-up below can run then.
    private var prefetchKey: String {
        let context = selection.versionContext(accountID: account.selected?.id)
        return "\(context.region)|\(context.bundleID)|\(context.appID ?? 0)|\(context.accountID?.uuidString ?? "")|\(account.busy)|\(account.verification)"
    }

    private var gameOptions: some View {
        let game = library.games[index].game
        let context = selection.versionContext(accountID: account.selected?.id)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                mhyStoreField(title: "游戏包名", value: selection.bundleFieldValue,
                              icon: "magnifyingglass") { showSearch = true }
                    .help(selection.selectedApp == nil ? "按游戏名称搜索" : options.identifier)
                    .accessibilityHint("在所选商店按游戏名称搜索")
                Button("恢复默认") { selection.reset(for: game) }
                    .buttonStyle(mhyActionStyle()).fixedSize()
            }
            HStack(spacing: 12) {
                mhyVersionPicker(context: context, account: account, selection: $selection,
                                 loadedContext: $loadedVersionContext).id(context)
                Picker("商店区域", selection: Binding(
                    get: { options.region }, set: { selection.changeRegion($0) }
                )) {
                    ForEach(mhyStoreClient.regions) { region in Text(region.name).tag(region.code) }
                }.controlSize(.large).frame(width: 234)
            }
        }
        .sheet(isPresented: $showSearch) {
            mhyStoreSearchView(region: options.region) { app, region in
                selection.select(app, in: region)
            }.id(options.region)
        }
        .onChange(of: account.selected?.id) { selection.clearVersion() }
    }

    @ViewBuilder private var downloadAccount: some View {
        if needsLoginForm {
            mhyAccountsView(account: account)
        } else {
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Apple 账号").fontWeight(.semibold).foregroundStyle(mhySettingsStyle.foreground)
                    Text(account.selected?.displayName ?? "").fixedSize(horizontal: false, vertical: true)
                }.frame(maxWidth: .infinity, alignment: .leading)
                Button("切换 Apple 账号") { showLogin = true }
                    .buttonStyle(mhyActionStyle()).fixedSize()
            }
        }
    }

    var body: some View {
        let state = library.games[index]
        let scanning = refreshedIndex != index
        let local = library.localPackage(index, options: options)
        let original = options.usesDefaultListing(state.game)
        mhyDialog(original && state.needsUpdate ? "更新游戏" : (scanning || local == nil ? "获取游戏" : "安装游戏"),
                  close: { dismiss() }) {
            mhySettingsContent {
                HStack(spacing: 16) {
                    if original {
                        mhyArtwork("icon\(index)").resizable().frame(width: 56, height: 56)
                            .clipShape(RoundedRectangle(cornerRadius: 12)).accessibilityHidden(true)
                    } else {
                        Image(systemName: "app").font(.system(size: 40)).frame(width: 56, height: 56)
                            .accessibilityHidden(true)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        if original {
                            mhySettingsStyle.heading(state.game.name)
                            Text(state.summary)
                        } else {
                            mhySettingsStyle.heading(selection.selectedApp?.displayName ?? "请选择游戏").lineLimit(1)
                            Text(selection.selectedApp?.sellerName ?? "\(mhyStoreClient.regionName(for: options.region))商店")
                                .lineLimit(1)
                        }
                    }
                }
                gameOptions
                mhyTheme.separator.frame(height: 1)
                mhySettingsFolder(title: "游戏安装位置", url: state.installation?.folders.applications ?? mhyPaths.applications, action: "查看目录")
                if scanning {
                    ProgressView("正在检查本地安装包…")
                } else if let ipa = local {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("本地安装包").fontWeight(.semibold).foregroundStyle(mhySettingsStyle.foreground)
                            Spacer()
                            if !showLogin {
                                Button("管理版本查询账号") { showLogin = true }.buttonStyle(.link)
                            }
                        }
                        Text(ipa.lastPathComponent).textSelection(.enabled).help(ipa.path)
                        Text("安装验证成功后，将删除此安装包及匹配的同版本原版 IPA。")
                    }
                }
                if !scanning && (local == nil || showLogin) {
                    mhyTheme.separator.frame(height: 1)
                    downloadAccount
                }
            }
        } footer: {
            Spacer()
            Button("取消") { dismiss() }.buttonStyle(mhyActionStyle()).keyboardShortcut(.cancelAction)
            if !scanning {
                Button {
                    guard library.canBegin(index, options: options) else {
                        showIssue = true
                        return
                    }
                    library.begin(index, options: options)
                } label: {
                    if account.busy {
                        Text("正在处理账号…")
                    } else if local == nil {
                        Label("开始下载", systemImage: "arrow.down.to.line").labelStyle(.titleAndIcon)
                    } else {
                        Text("安装本地包")
                    }
                }
                .buttonStyle(mhyActionStyle(primary: true))
                .disabled(library.busy || account.busy || (local == nil && !versionsReady))
                .keyboardShortcut(.defaultAction)
                .alert(local == nil ? "尚不能开始下载" : "尚不能安装", isPresented: $showIssue) {
                    Button("确定", role: .cancel) {}
                } message: {
                    Text(library.acquisitionIssue(index, options: options) ?? "请重试。")
                }
            }
        }
        .frame(width: 672, height: scanning || (local != nil && !showLogin) ? 520 : (needsLoginForm ? 664 : 528))
        .onChange(of: index) {
            showSearch = false
            selection.reset(for: library.games[index].game)
        }
        .task(id: index) {
            refreshedIndex = nil
            await library.refreshPackages()
            guard !Task.isCancelled else { return }
            refreshedIndex = index
        }
        .task(id: prefetchKey) {
            let context = selection.versionContext(accountID: account.selected?.id)
            guard let appID = context.appID else { return }
            account.prefetchVersions(appID: appID, region: context.region, accountID: context.accountID)
        }
    }
}
