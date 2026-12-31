import mhyStorage
import SwiftUI
import mhyCore

struct mhyProfile: Identifiable, Codable, Equatable {
    let id: UUID
    let email: String
    /// Apple 账号昵称（App Store 账号摘要里的 nickname），旧配置里没有此字段。
    var name: String? = nil
    /// 退出登录后保留目录以便重新登录，但不再作为可用账号显示。旧配置里没有此字段。
    var signedOut: Bool? = nil
    var needsLogin: Bool { signedOut == true }
    var displayName: String {
        guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return email }
        return name
    }
    var directory: URL { mhyPaths.accounts.appendingPathComponent(id.uuidString) }
}

enum mhyBackgroundMode: String, Codable, CaseIterable {
    case preferred = "动态优先"
    case dynamic = "仅动态"
    case still = "仅静态"
}

struct mhyHomeSettings: Codable, Equatable {
    var mode = mhyBackgroundMode.preferred
    var backgroundInterval = 30.0
    var showBanners = true
    var showNotices = true
    var noticeCount = 2
}

struct mhyPreferences: Codable {
    var accounts: [mhyProfile] = []
    var selected: UUID?
    var game = 0
    var interval = 5.0
    var expanded = false
    var backgrounds: [String: String] = [:]
    // Older plists have no home section. Keep their games, accounts and banner interval.
    var homeSettings: mhyHomeSettings?
    var home: mhyHomeSettings {
        get { homeSettings ?? mhyHomeSettings() }
        set { homeSettings = newValue }
    }
}

@MainActor
final class mhyAccount: ObservableObject {
    @Published var preferences: mhyPreferences
    @Published var error: String?
    @Published var busy = false
    @Published var verification = false
    private var client: mhyService?
    private var pending: mhyProfile?
    private var signedIn: mhyProfile?
    private var nicknameChecked = Set<UUID>()
    private struct VersionKey: Hashable {
        let accountID: UUID
        let region: String
        let appID: Int64
    }
    private var versionResults: [VersionKey: [String]] = [:]
    private var versionRequests: [VersionKey: Task<[String], Error>] = [:]

    init() {
        do {
            try mhyPaths.prepare()
            try mhyPaths.require(mhyPaths.preferences, allowMissing: true)
            if FileManager.default.fileExists(atPath: mhyPaths.preferences.path) {
                preferences = try PropertyListDecoder().decode(mhyPreferences.self,
                                                               from: Data(contentsOf: mhyPaths.preferences))
            } else { preferences = mhyPreferences() }
        } catch {
            preferences = mhyPreferences()
            self.error = error.localizedDescription
        }
    }

    var selected: mhyProfile? {
        preferences.accounts.first { $0.id == preferences.selected && !$0.needsLogin }
    }

    /// Accounts shown in the picker. Profiles signed out are hidden until they log in again.
    var availableAccounts: [mhyProfile] {
        preferences.accounts.filter { !$0.needsLogin }
    }

    func save() {
        do {
            try mhyPaths.require(mhyPaths.preferences, allowMissing: true)
            let data = try PropertyListEncoder().encode(preferences)
            try data.write(to: mhyPaths.preferences, options: .atomic)
        } catch { self.error = error.localizedDescription }
    }

    func select(_ profile: mhyProfile?) {
        guard !busy else { return }
        disconnect()
        preferences.selected = profile?.id
        save()
    }

    /// Keep the account directory for later login, but hide the signed-out profile from the picker.
    private func markSignedOut(_ profile: mhyProfile) {
        guard let index = preferences.accounts.firstIndex(where: { $0.id == profile.id }) else { return }
        preferences.accounts[index].signedOut = true
        if preferences.selected == profile.id { preferences.selected = nil }
        if pending?.id == profile.id { pending = nil }
        if signedIn?.id == profile.id { signedIn = nil }
        save()
    }

    func disconnect() {
        client?.terminate()
        client = nil
        pending = nil
        signedIn = nil
        verification = false
        nicknameChecked.removeAll()
    }

    /// Remember the Apple nickname reported by the service so pickers keep showing it offline.
    private func remember(_ name: String?, for profile: mhyProfile) -> mhyProfile {
        guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty,
              name != profile.name else { return profile }
        var updated = profile
        updated.name = name
        if let index = preferences.accounts.firstIndex(where: { $0.id == profile.id }) {
            preferences.accounts[index] = updated
            save()
        }
        if pending?.id == profile.id { pending = updated }
        if signedIn?.id == profile.id { signedIn = updated }
        return updated
    }

    /// The service already running and signed in for the selected account, if any.
    func activeService() -> mhyService? {
        guard let client, client.isRunning, let profile = selected, signedIn == profile else { return nil }
        return client
    }

    private func service(for profile: mhyProfile) async throws -> mhyService {
        if let client, client.isRunning, pending == profile || signedIn == profile {
            if !client.isShared { return client }
            if (try? await client.health()) == true { return client }
        }
        disconnect()
        let service = try await mhyService.launch(dataDirectory: profile.directory, expectedEmail: profile.email)
        client = service
        pending = profile
        return service
    }

    func session(region: String = "cn") async throws -> mhyService {
        guard let profile = selected else { throw mhyError("请在设置中选择 Apple 账号。") }
        let service = try await service(for: profile)
        var state = try await service.state()
        guard state.account?.email.caseInsensitiveCompare(profile.email) == .orderedSame else {
            if state.account == nil { markSignedOut(profile) }
            throw mhyError("当前 Apple 账号需要重新登录。")
        }
        guard state.account?.storeRegion == region else {
            throw mhyError("请选择\(mhyStoreClient.regionName(for: region))商店的 Apple 账号，或调整商店区域。")
        }
        // 每次启动让服务刷新一次 Apple 账号名，避免长期显示旧昵称。
        if nicknameChecked.insert(profile.id).inserted,
           (try? await service.profile()) != nil,
           let refreshed = try? await service.state(),
           refreshed.account?.email.caseInsensitiveCompare(profile.email) == .orderedSame {
            state = refreshed
        }
        signedIn = remember(state.account?.name, for: profile)
        return service
    }

    /// Last known picker choices: this session's result is fresh, a result saved by an
    /// earlier launch should be shown immediately and refreshed in the background.
    func cachedVersions(appID: Int64, region: String, accountID: UUID?) -> (versions: [String], fresh: Bool)? {
        guard let accountID, appID > 0 else { return nil }
        let key = VersionKey(accountID: accountID, region: region, appID: appID)
        if let versions = versionResults[key] { return (versions, true) }
        if let versions = mhyVersionListCache(accountID: accountID)[appID, region], !versions.isEmpty {
            return (versions, false)
        }
        return nil
    }

    /// Start resolving versions as soon as the acquisition sheet is shown, without
    /// selecting a version or changing what the sheet displays. When the user later
    /// clicks the version field, the result is already cached or still in flight.
    func prefetchVersions(appID: Int64, region: String, accountID: UUID?) {
        guard let accountID, appID > 0, selected?.id == accountID, !busy, !verification else { return }
        let key = VersionKey(accountID: accountID, region: region, appID: appID)
        if versionResults[key] != nil || versionRequests[key] != nil { return }
        if let cached = mhyVersionListCache(accountID: accountID)[appID, region], !cached.isEmpty { return }
        Task { [weak self] in
            _ = try? await self?.availableVersions(appID: appID, region: region, accountID: accountID)
        }
    }

    /// Fetch every valid version returned for the selected App Store product.
    /// Pass `refreshing: true` to bypass this session's cached choices.
    func availableVersions(appID: Int64, region: String, accountID: UUID?,
                           refreshing: Bool = false) async throws -> [String] {
        guard appID > 0 else { throw mhyError("所选游戏没有有效的商店商品编号。") }
        guard let profile = selected, profile.id == accountID else {
            throw mhyError("请先选择与商店区域一致的 Apple 账号。")
        }
        try Task.checkCancellation()
        let key = VersionKey(accountID: profile.id, region: region, appID: appID)
        if !refreshing, let cached = versionResults[key] { return cached }
        if let pending = versionRequests[key] {
            return try await pending.value
        }
        // The request is shared by prefetch and the picker, and is not tied to the
        // lifetime of the popover: closing the picker must not cancel a lookup.
        let request = Task { [self] in
            try await fetchVersions(appID: appID, region: region, profile: profile)
        }
        versionRequests[key] = request
        do {
            let versions = try await request.value
            versionResults[key] = versions
            try? mhyVersionListCache.save(versions, appID: appID, region: region, accountID: profile.id)
            if versionRequests[key] == request { versionRequests[key] = nil }
            return versions
        } catch {
            if versionRequests[key] == request { versionRequests[key] = nil }
            throw error
        }
    }

    private func fetchVersions(appID: Int64, region: String, profile: mhyProfile) async throws -> [String] {
        try Task.checkCancellation()
        let service = try await session(region: region)
        try Task.checkCancellation()
        let state = try await service.state()
        guard selected == profile, state.account?.storeRegion == region,
              state.account?.email.caseInsensitiveCompare(profile.email) == .orderedSame else {
            throw mhyError("账号或商店区域已变更，请重新查询版本。")
        }
        // Only the newest page is needed for the picker: resolving a full history's metadata
        // on a first lookup is slow and can time out or be cancelled by the user.
        let page = try await service.versions(appId: String(appID), csrf: state.csrf, limit: 30, allPages: false)
        try Task.checkCancellation()
        guard selected == profile else { throw CancellationError() }
        return Self.versionChoices(from: page)
    }

    nonisolated static func versionChoices(from page: mhyService.VersionPage) -> [String] {
        var seen = Set<String>()
        var latest: [String] = []
        var other: [String] = []
        for item in page.items ?? [] {
            guard !item.id.isEmpty, mhyGameState.versionParts(item.version) != nil,
                  seen.insert(item.version).inserted else { continue }
            if item.latest == true { latest.append(item.version) } else { other.append(item.version) }
        }
        return latest + other
    }

    func login(email: String, password: String, code: String) async {
        guard !busy, !email.isEmpty, !password.isEmpty else { return }
        busy = true
        error = nil
        defer { busy = false }
        let profile = preferences.accounts.first { $0.email.caseInsensitiveCompare(email) == .orderedSame }
            ?? (pending?.email == email ? pending : nil) ?? mhyProfile(id: UUID(), email: email)
        do {
            let service = try await service(for: profile)
            let state = try await service.state()
            switch try await service.login(email: email, password: password, code: code, csrf: state.csrf) {
            case .twoFactorRequired:
                verification = true
            case .account(let user):
                guard user.email.caseInsensitiveCompare(email) == .orderedSame else {
                    throw mhyError("登录账号与所选账号不一致。")
                }
                guard user.storeRegion != nil else {
                    disconnect()
                    throw mhyError("无法确认该 Apple 账号的商店区域，或该区域暂不支持。")
                }
                var named = remember(user.name, for: profile)
                named.signedOut = nil
                if let index = preferences.accounts.firstIndex(where: { $0.id == named.id }) {
                    preferences.accounts[index] = named
                } else {
                    preferences.accounts.append(named)
                }
                preferences.selected = named.id
                pending = nil
                signedIn = named
                verification = false
                save()
            }
        } catch { self.error = error.localizedDescription }
    }

    func logout() async {
        guard !busy, let profile = selected else { return }
        busy = true
        defer { busy = false }
        do {
            let service = try await service(for: profile)
            let state = try await service.state()
            if state.account != nil { try await service.logout(csrf: state.csrf) }
            disconnect()
            markSignedOut(profile)
            self.error = nil
        } catch { self.error = error.localizedDescription }
    }
}
