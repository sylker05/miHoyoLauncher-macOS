import Foundation
import mhyStorage
import Darwin

/// Drives the bundled local service over its loopback HTTP API.
public final class mhyService: @unchecked Sendable {
    public struct mhyAccountInfo: Codable, Equatable, Sendable {
        public let email: String
        public let id: String
        public let storefront: String?
        public let country: String?
        public let name: String?
        public let signedInAt: String?

        // Accept ISO-2, ISO-3 and Apple's numeric storefront. Conflicting fields fail closed.
        public var storeRegion: String? {
            let aliases = ["143465": "cn", "143463": "hk", "143470": "tw", "143441": "us",
                           "143462": "jp", "143466": "kr", "143464": "sg", "143444": "gb",
                           "143443": "de", "143442": "fr", "143455": "ca", "143460": "au",
                           "chn": "cn", "hkg": "hk", "twn": "tw", "usa": "us", "jpn": "jp",
                           "kor": "kr", "sgp": "sg", "gbr": "gb", "deu": "de", "fra": "fr",
                           "can": "ca", "aus": "au"]
            let fields = [country, storefront?.components(separatedBy: "-").first].compactMap { value -> String? in
                guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                      !value.isEmpty else { return nil }
                return aliases[value] ?? value
            }
            guard let region = fields.first, fields.allSatisfy({ $0 == region }),
                  mhyStoreClient.regions.contains(where: { $0.code == region }) else { return nil }
            return region
        }

        public var isChinaStore: Bool { storeRegion == "cn" }
    }

    public struct mhyStateInfo: Codable, Sendable {
        public let csrf: String
        public let account: mhyAccountInfo?
    }

    public struct mhyDRMStatus: Codable, Sendable {
        public let status: String
        public let error: String?
        public let userHex: String?
        public let keyIds: [Int64]?
    }

    public struct mhyProfileInfo: Codable, Sendable {
        public let drm: mhyDRMStatus
    }

    public struct mhyDRMKeySummary: Codable, Sendable {
        public let dsid: String
        public let label: String?
        public let userHex: String
        public let keyIds: [Int64]?
        public let current: Bool
    }

    public struct mhyDRMKeyList: Codable, Sendable {
        public let items: [mhyDRMKeySummary]
    }

    public struct mhyDRMKeyExport: Codable, Sendable {
        public let token: String
        public let json: String
        public let filename: String
    }

    /// An app owned by the account (catalog = purchase history).
    public struct CatalogItem: Codable, Sendable, Identifiable {
        public let id: String
        public let name: String?
        public let size: Int64?
        public let inLibrary: Bool?
        public let delisted: Bool?
    }

    public struct CatalogPage: Codable, Sendable {
        public let total: Int?
        public let items: [CatalogItem]?
    }

    public struct AppVersion: Codable, Sendable, Identifiable {
        public let id: String
        public let cursor: String?
        public let version: String
        public let latest: Bool?
        public let inLibrary: Bool?
        public let minimumOs: String?
    }

    public struct VersionPage: Codable, Sendable {
        public let total: Int?
        public let name: String?
        public let items: [AppVersion]?
        public let revision: String?
        public let next: Bool?
    }

    public struct LibraryItem: Codable, Sendable {
        public let id: String
        public let appId: String?
        public let name: String?
        public let version: String?
        public let status: String?
        public let error: String?
        public let bundle: String?
        public let received: Int64?
        public let total: Int64?
        public let speed: Double?
    }

    public struct LibraryPage: Codable, Sendable {
        public let total: Int?
        public let items: [LibraryItem]?
    }

    private struct ExportBody: Codable {
        let url: String
    }

    public enum LoginOutcome: Sendable {
        case twoFactorRequired
        case account(mhyAccountInfo)
    }

    public enum ClientError: Error, LocalizedError, Equatable {
        case launchFailed(String)
        case notHealthy
        case invalidResponse(Int)
        case http(Int)
        case server(String)
        case malformedResponse

        public var errorDescription: String? {
            switch self {
            case .launchFailed(let message): return "本地服务启动失败：\(message)"
            case .notHealthy: return "本地服务未就绪"
            case .invalidResponse(let code): return "无效响应（\(code)）"
            case .http(let code): return "HTTP 请求失败（\(code)）"
            case .server(let code): return code
            case .malformedResponse: return "响应不是预期的 JSON"
            }
        }
    }

    private struct ErrorBody: Codable {
        let code: String
    }

    private struct HealthBody: Codable {
        let ok: Bool
    }

    public let baseURL: URL
    private let process: Process?
    private let session: URLSession

    private init(port: UInt16, process: Process?) {
        self.baseURL = URL(string: "http://127.0.0.1:\(port)")!
        self.process = process
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.timeoutIntervalForRequest = 120
        config.timeoutIntervalForResource = 600
        self.session = URLSession(configuration: config)
    }

    // MARK: - Launch / shutdown

    /// Use an isolated data directory and a loopback port owned by this process.
    public static func launch(dataDirectory: URL, expectedEmail: String) async throws -> mhyService {
        try Task.checkCancellation()
        guard let binary = Bundle.module.url(forResource: "service", withExtension: nil),
              FileManager.default.isExecutableFile(atPath: binary.path) else {
            throw ClientError.launchFailed("内置下载服务不可用。")
        }
        let fm = FileManager.default
        try mhyPaths.create(dataDirectory)
        if let existing = try await reuse(dataDirectory, expectedEmail: expectedEmail) {
            return existing
        }
        var lastError = "no free port"
        for port in UInt16(18080)...UInt16(18120) {
            // Opening the acquisition sheet interrupts the background version check.
            try Task.checkCancellation()
            if !isPortFree(port) { continue }
            let proc = Process()
            proc.executableURL = binary
            proc.arguments = ["--http", "127.0.0.1:\(port)", "--https", "off", "--data", dataDirectory.path]
            proc.currentDirectoryURL = dataDirectory
            proc.environment = ["HOME": dataDirectory.path, "CFFIXED_USER_HOME": dataDirectory.path,
                                "TMPDIR": dataDirectory.path, "PATH": "/usr/bin:/bin"]
            proc.standardOutput = FileHandle.nullDevice
            let logFile = dataDirectory.appendingPathComponent("mhy-service-\(port).log")
            try mhyPaths.require(logFile, allowMissing: true)
            fm.createFile(atPath: logFile.path, contents: nil)
            var logHandle: FileHandle? = try? FileHandle(forWritingTo: logFile)
            proc.standardError = logHandle ?? FileHandle.nullDevice
            do {
                try proc.run()
            } catch {
                lastError = error.localizedDescription
                try? logHandle?.close()
                continue
            }
            let client = mhyService(port: port, process: proc)
            if await client.waitHealthy(timeout: 6.0) {
                try? logHandle?.close()
                try? fm.removeItem(at: logFile)
                return client
            }
            if proc.isRunning {
                proc.terminate()
                proc.waitUntilExit()
            }
            try? logHandle?.close()
            logHandle = nil
            let detail = ((try? String(contentsOf: logFile, encoding: .utf8)) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            try? fm.removeItem(at: logFile)
            try Task.checkCancellation()
            if detail.contains("already in use") {
                if let existing = try await reuse(dataDirectory, expectedEmail: expectedEmail) {
                    return existing
                }
                lastError = "本账号目录仍被占用，无法确认现有服务身份。请退出其他 miHoYoLauncher 实例后重试。"
                break
            }
            lastError = "本地服务未能在端口 \(port) 就绪" + (detail.isEmpty ? "" : "：\(detail)")
        }
        throw ClientError.launchFailed(lastError)
    }

    private struct ServiceEndpoint: Sendable {
        let port: UInt16
        let pid: Int32
        let orphaned: Bool
    }

    // Only inspect the lock in this profile, then the executable and listener of its holder.
    // Never attach to an arbitrary service just because it answers on localhost.
    private static func serviceEndpoint(_ directory: URL) -> ServiceEndpoint? {
        func fields(_ args: [String]) -> [String] {
            let command = Process()
            command.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
            command.arguments = ["-nP"] + args
            let pipe = Pipe()
            command.standardOutput = pipe
            command.standardError = FileHandle.nullDevice
            do { try command.run() } catch { return [] }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            command.waitUntilExit()
            return String(decoding: data, as: UTF8.self).components(separatedBy: "\n")
        }
        let lock = directory.appendingPathComponent(".lock")
        guard mhyPaths.contains(lock) else { return nil }
        let holders = fields(["-Fp", lock.path]).filter { $0.hasPrefix("p") }
        guard holders.count == 1, let pid = Int32(holders[0].dropFirst()), pid > 0 else { return nil }
        let process = ["-a", "-p", String(pid)]
        let binary = fields(process + ["-d", "txt", "-Fn"])
        guard let binaryLine = binary.first(where: {
            $0.hasPrefix("n") && $0.hasSuffix("/miHoYoLauncher_mhyCore.bundle/Contents/Resources/service")
        }) else { return nil }
        let binaryPath = String(binaryLine.dropFirst())
        let listeners = fields(process + ["-iTCP", "-sTCP:LISTEN", "-Fn"])
        let ports = listeners.compactMap { line -> UInt16? in
            let prefix = "n127.0.0.1:"
            guard line.hasPrefix(prefix), let port = UInt16(line.dropFirst(prefix.count)),
                  (18080...18120).contains(port) else { return nil }
            return port
        }
        guard ports.count == 1 else { return nil }
        let parent = parentPID(pid)
        // A service whose launcher exited (reparented to launchd) or whose app bundle was
        // deleted has no owner left to shut it down, so treat it as an orphan to clean up.
        let orphaned = parent == 1
            || (parent < 0 && !FileManager.default.isExecutableFile(atPath: binaryPath))
        return ServiceEndpoint(port: ports[0], pid: pid, orphaned: orphaned)
    }

    private static func parentPID(_ pid: Int32) -> Int32 {
        let command = Process()
        command.executableURL = URL(fileURLWithPath: "/bin/ps")
        command.arguments = ["-o", "ppid=", "-p", String(pid)]
        let pipe = Pipe()
        command.standardOutput = pipe
        command.standardError = FileHandle.nullDevice
        do { try command.run() } catch { return -1 }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        command.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return Int32(text) ?? -1
    }

    private static func stopOrphan(_ endpoint: ServiceEndpoint) async {
        guard endpoint.pid > 0, kill(endpoint.pid, SIGTERM) == 0 || errno == ESRCH else { return }
        let deadline = Date().addingTimeInterval(2)
        while Date() < deadline {
            if kill(endpoint.pid, 0) != 0 { return }
            try? await Task.sleep(for: .milliseconds(50))
        }
        kill(endpoint.pid, SIGKILL)
        let reapDeadline = Date().addingTimeInterval(1)
        while Date() < reapDeadline, kill(endpoint.pid, 0) == 0 {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    private static func reuse(_ directory: URL, expectedEmail: String) async throws -> mhyService? {
        let endpoint = await Task.detached(priority: .utility) { serviceEndpoint(directory) }.value
        guard let endpoint else { return nil }
        let client = mhyService(port: endpoint.port, process: nil)
        guard await client.waitHealthy(timeout: 2) else {
            client.terminate()
            return nil
        }
        if endpoint.orphaned {
            // Leftover from a crashed/old launcher: shut it down and launch a service we own.
            client.terminate()
            await stopOrphan(endpoint)
            return nil
        }
        let state = try await client.state()
        if let email = state.account?.email, email.caseInsensitiveCompare(expectedEmail) != .orderedSame {
            client.terminate()
            throw mhyError("现有下载服务的账号与所选账号不一致，请关闭另一个启动器后重试。")
        }
        // A signed-out service on the same account directory is safe to reuse: the caller
        // will report that the Apple account needs to log in again, and login works on it.
        return client
    }

    /// True when 127.0.0.1:<port> can be bound (so no other process is listening there).
    private static func isPortFree(_ port: UInt16) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        if fd < 0 { return false }
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let result = withUnsafePointer(to: &addr) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                bind(fd, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return result == 0
    }

    deinit { terminate() }

    public func terminate() {
        session.invalidateAndCancel()
        guard let process else { return }
        if process.isRunning {
            process.terminate()
            let deadline = Date().addingTimeInterval(2)
            while process.isRunning && Date() < deadline {
                usleep(20_000)
            }
            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
            }
        }
        process.waitUntilExit()
    }

    /// True when this client owns a running process (false when reusing another instance's service).
    public var isRunning: Bool { process?.isRunning ?? true }
    public var isShared: Bool { process == nil }

    private func waitHealthy(timeout: TimeInterval) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !Task.isCancelled && Date() < deadline {
            if let process, !process.isRunning { return false }
            if let ok = try? await health(), ok { return !Task.isCancelled }
            do { try await Task.sleep(for: .milliseconds(200)) }
            catch { return false }
        }
        return false
    }

    // MARK: - HTTP

    private func send(
        _ method: String,
        _ path: String,
        body: [String: Any]? = nil,
        csrf: String? = nil,
        timeout: TimeInterval = 120
    ) async throws -> (Data, HTTPURLResponse) {
        let url = URL(string: baseURL.absoluteString + path)!
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = timeout
        if let csrf {
            // The local service computes its expected Origin as https://<host> whenever --https is off
            // (reverse-proxy mode). We do not send an Origin header at all: the server only
            // validates Origin when it is present, so omitting it works for both http and https.
            request.setValue(csrf, forHTTPHeaderField: "X-CSRF-Token")
        }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ClientError.malformedResponse
        }
        return (data, http)
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw ClientError.malformedResponse
        }
    }

    private func serverError(from data: Data, status: Int) -> Error {
        if let body = try? JSONDecoder().decode(ErrorBody.self, from: data) {
            return ClientError.server(body.code)
        }
        return ClientError.http(status)
    }

    public func health() async throws -> Bool {
        let (data, http) = try await send("GET", "/api/health")
        guard http.statusCode == 200 else { return false }
        return (try? decode(HealthBody.self, from: data).ok) ?? false
    }

    public func state() async throws -> mhyStateInfo {
        let (data, http) = try await send("GET", "/api/state")
        guard http.statusCode == 200 else { throw serverError(from: data, status: http.statusCode) }
        return try decode(mhyStateInfo.self, from: data)
    }

    public func profile() async throws -> mhyProfileInfo {
        let (data, http) = try await send("GET", "/api/profile")
        guard http.statusCode == 200 else { throw serverError(from: data, status: http.statusCode) }
        return try decode(mhyProfileInfo.self, from: data)
    }

    public func drmKeys() async throws -> mhyDRMKeyList {
        let (data, http) = try await send("GET", "/api/drm-keys")
        guard http.statusCode == 200 else { throw serverError(from: data, status: http.statusCode) }
        return try decode(mhyDRMKeyList.self, from: data)
    }

    public func exportDRMKey(dsid: String, csrf: String) async throws -> mhyDRMKeyExport {
        guard !dsid.isEmpty, dsid.allSatisfy(\.isNumber) else {
            throw mhyError("Apple 账号的 DRM 密钥标识无效。")
        }
        let (data, http) = try await send("POST", "/api/drm-keys/\(dsid)/export", csrf: csrf)
        guard http.statusCode == 200 else { throw serverError(from: data, status: http.statusCode) }
        return try decode(mhyDRMKeyExport.self, from: data)
    }

    public func retryDRMKey(csrf: String) async throws {
        let (data, http) = try await send("POST", "/api/drm-keys/retry", csrf: csrf)
        guard http.statusCode == 200 || http.statusCode == 202 else {
            throw serverError(from: data, status: http.statusCode)
        }
    }

    public func login(email: String, password: String, code: String, csrf: String) async throws -> LoginOutcome {
        let body: [String: Any] = [
            "email": email,
            "password": password,
            "code": code,
            "remember": true
        ]
        let (data, http) = try await send("POST", "/api/login", body: body, csrf: csrf)
        if http.statusCode == 200 {
            return .account(try decode(mhyAccountInfo.self, from: data))
        }
        if let errorBody = try? JSONDecoder().decode(ErrorBody.self, from: data) {
            if errorBody.code == "two_factor_required" { return .twoFactorRequired }
            throw ClientError.server(errorBody.code)
        }
        throw ClientError.http(http.statusCode)
    }

    /// Apps owned by the signed-in account (purchase history).
    public func catalog(limit: Int = 1024) async throws -> CatalogPage {
        let (data, http) = try await send("GET", "/api/catalog?limit=\(limit)")
        guard http.statusCode == 200 else { throw serverError(from: data, status: http.statusCode) }
        return try decode(CatalogPage.self, from: data)
    }

    /// The catalog endpoint serves the local account snapshot. A newly signed-in
    /// account can have an empty snapshot until its purchase history is synced.
    public func refreshCatalog(csrf: String) async throws -> Bool {
        let (data, response) = try await send("POST", "/api/catalog/refresh", body: [:], csrf: csrf)
        guard (200...299).contains(response.statusCode) else {
            throw serverError(from: data, status: response.statusCode)
        }
        return response.statusCode == 202
    }

    /// Version list of an owned app; may take 20-60 s (Apple Store metadata lookup).
    public func versions(appId: String, csrf: String, limit: Int = 100, allPages: Bool = false) async throws -> VersionPage {
        func read(revision: String, cursor: String) async throws -> VersionPage {
            let body: [String: Any] = ["move": cursor.isEmpty ? "" : "next", "revision": revision,
                                       "cursor": cursor, "limit": limit]
            // A first lookup can resolve metadata for a whole page of versions on Apple's side,
            // which legitimately takes longer than ordinary API calls (server limit: 3 minutes).
            let (data, http) = try await send("POST", "/api/catalog/\(appId)/versions", body: body, csrf: csrf, timeout: 300)
            guard http.statusCode == 200 else { throw serverError(from: data, status: http.statusCode) }
            return try decode(VersionPage.self, from: data)
        }
        let first = try await read(revision: "", cursor: "")
        guard allPages else { return first }
        return try await Self.collectVersions(first, read: read)
    }

    // Continue the same snapshot using the last row's cursor, not its download ID.
    package static func collectVersions(_ first: VersionPage,
                                        read: (String, String) async throws -> VersionPage) async throws -> VersionPage {
        var page = first
        var items = first.items ?? []
        var cursors = Set<String>()
        let incomplete = mhyError("版本列表未完整加载，请重试。")
        while page.next ?? (items.count < (first.total ?? 0)) {
            try Task.checkCancellation()
            guard let revision = first.revision, !revision.isEmpty,
                  let cursor = page.items?.last?.cursor, !cursor.isEmpty,
                  cursors.insert(cursor).inserted else { throw incomplete }
            page = try await read(revision, cursor)
            guard page.revision == revision, let more = page.items, !more.isEmpty else { throw incomplete }
            items += more
            if let total = first.total, items.count > total { throw incomplete }
        }
        if let total = first.total, items.count != total { throw incomplete }
        return VersionPage(total: first.total, name: first.name, items: items, revision: first.revision, next: false)
    }

    /// Queue one app version for download (app must be in the account catalog).
    public func queueDownload(appId: String, versionId: String, csrf: String, region: String = "cn") async throws {
        guard try await state().account?.storeRegion == region else {
            throw mhyError("当前 Apple 账号与所选商店区域不一致，请切换账号或区域。")
        }
        let body: [String: Any] = [
            "selection": ["ids": [appId]],
            "versions": [["appId": appId, "versionId": versionId]]
        ]
        let (data, http) = try await send("POST", "/api/downloads", body: body, csrf: csrf)
        guard http.statusCode == 202 || http.statusCode == 200 else {
            throw serverError(from: data, status: http.statusCode)
        }
    }

    public func cancelDownload(id: String, csrf: String) async throws {
        guard !id.isEmpty, id != ".", id != "..",
              let component = id.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-_."))) else {
            throw ClientError.malformedResponse
        }
        let (data, http) = try await send("POST", "/api/downloads/\(component)/cancel", csrf: csrf, timeout: 5)
        guard (200..<300).contains(http.statusCode) else { throw serverError(from: data, status: http.statusCode) }
    }

    public func library(limit: Int = 500, timeout: TimeInterval = 120) async throws -> LibraryPage {
        let (data, http) = try await send("GET", "/api/library?limit=\(limit)", timeout: timeout)
        guard http.statusCode == 200 else { throw serverError(from: data, status: http.statusCode) }
        return try decode(LibraryPage.self, from: data)
    }

    public func exportLibraryItem(id: String, csrf: String) async throws -> String {
        let body: [String: Any] = ["ids": [id], "mode": "account", "targetDsid": ""]
        let (data, http) = try await send("POST", "/api/library/export", body: body, csrf: csrf)
        guard http.statusCode == 200 || http.statusCode == 201 else {
            throw serverError(from: data, status: http.statusCode)
        }
        return try decode(ExportBody.self, from: data).url
    }

    /// Delete library entries and the cached package files they own.
    public func deleteLibraryItems(ids: [String], csrf: String) async throws {
        guard !ids.isEmpty else { return }
        let (data, http) = try await send("POST", "/api/library/delete", body: ["ids": ids], csrf: csrf)
        guard (200..<300).contains(http.statusCode) else {
            throw serverError(from: data, status: http.statusCode)
        }
    }

    /// Download the exported IPA to `destination`.
    @discardableResult
    public func downloadExport(_ relativeURL: String, to destination: URL,
                               progress: (Int64, Int64?) async -> Void) async throws -> URL {
        guard let url = URL(string: relativeURL, relativeTo: baseURL)?.absoluteURL,
              url.host == baseURL.host, url.port == baseURL.port, url.scheme == baseURL.scheme else {
            throw ClientError.malformedResponse
        }
        let (bytes, response) = try await session.bytes(from: url)
        guard let http = response as? HTTPURLResponse else { throw ClientError.malformedResponse }
        guard http.statusCode == 200 else {
            // Preserve structured errors such as missing_package without buffering a large response.
            var body = Data()
            for try await byte in bytes.prefix(4096) { body.append(byte) }
            throw serverError(from: body, status: http.statusCode)
        }
        let fm = FileManager.default
        try mhyPaths.create(destination.deletingLastPathComponent())
        try mhyPaths.require(destination, allowMissing: true)

        guard fm.createFile(atPath: destination.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw ClientError.malformedResponse
        }
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        let total = response.expectedContentLength > 0 ? response.expectedContentLength : nil
        var received: Int64 = 0
        var lastReport = Date.distantPast
        var chunk = Data()
        chunk.reserveCapacity(512 * 1024)
        for try await byte in bytes {
            chunk.append(byte)
            if chunk.count == 512 * 1024 {
                try Task.checkCancellation()
                try output.write(contentsOf: chunk)
                received += Int64(chunk.count)
                chunk.removeAll(keepingCapacity: true)
                if Date().timeIntervalSince(lastReport) >= 0.25 {
                    lastReport = Date()
                    await progress(received, total)
                }
            }
        }
        try Task.checkCancellation()
        try output.write(contentsOf: chunk)
        await progress(received + Int64(chunk.count), total)
        return destination
    }

    public func logout(csrf: String) async throws {
        let (data, http) = try await send("POST", "/api/logout", csrf: csrf)
        guard http.statusCode == 200 || http.statusCode == 204 else {
            throw serverError(from: data, status: http.statusCode)
        }
    }
}
