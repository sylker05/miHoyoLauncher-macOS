import CryptoKit
import Darwin
import Foundation
import mhyStorage
import mhyPlayCore

// This is the launcher's per-game plugin library, not an application's bundle.
struct mhyDesktopPlugin {
    let bundleID: String

    struct Listing: Equatable {
        let owner: String
        let project: String
        let title: String
        let games: String
        let filename: String

        var repository: String { "\(owner)/\(project)" }
        var releases: URL { URL(string: "https://github.com/\(repository)/releases/latest")! }
        var api: URL { URL(string: "https://api.github.com/repos/\(repository)/releases/latest")! }

        static let unity = Listing(owner: "hauntek", project: "PlayCoverUnityDesktopMode",
                                   title: "PlayCover Unity Desktop Mode", games: "原神、绝区零",
                                   filename: "libUnityDesktopModeSkeleton.dylib")
        static let starRail = Listing(owner: "buerstrd", project: "HSR-PlayTools",
                                      title: "HSR-PlayTools", games: "崩坏:星穹铁道",
                                      filename: "HSRPlayTools.dylib")
    }

    var listing: Listing { bundleID == mhyGame.starRail.knownBundleID ? .starRail : .unity }

    typealias Fetch = (URL, Int) async throws -> Data

    struct Release {
        fileprivate let listing: Listing
        let version: String
        fileprivate let source: URL
        fileprivate let size: Int
        fileprivate let digest: String
    }

    private struct ReleaseResponse: Decodable {
        struct Asset: Decodable {
            let name: String
            let size: Int
            let digest: String?
            let browser_download_url: String
        }
        let tag_name: String
        let assets: [Asset]
    }

    private static let versionAttribute = "com.mihoyolauncher.desktop-plugin-version"

    private static func validTag(_ tag: String) -> Bool {
        !tag.isEmpty && tag.utf8.count <= 80 && !tag.contains("..") && tag.first != "." &&
            tag.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || ".-_".contains($0)) }
    }

    // The downloaded version belongs to this file, not to its name or the latest release.
    func storedVersion() throws -> String? {
        guard let file = try storedFile() else { return nil }
        var bytes = [UInt8](repeating: 0, count: 80)
        let count = bytes.withUnsafeMutableBytes {
            getxattr(file.path, Self.versionAttribute, $0.baseAddress, $0.count, 0, XATTR_NOFOLLOW)
        }
        guard count > 0 else { return nil }
        let tag = String(decoding: bytes.prefix(count), as: UTF8.self)
        return Self.validTag(tag) ? tag : nil
    }

    private func pluginDirectory() throws -> URL {
        guard !bundleID.isEmpty, !bundleID.hasPrefix("."), !bundleID.contains(".."),
              bundleID.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" }) else {
            throw mhyError("游戏标识无效。")
        }
        let url = mhyPaths.playToolsPlugins
            .appendingPathComponent(bundleID, isDirectory: true)
        try mhyPaths.require(url, allowMissing: true)
        return url
    }

    private func destination(filename: String) throws -> URL {
        guard !filename.hasPrefix("."), filename.utf8.count <= 255, filename.lowercased().hasSuffix(".dylib"),
              filename.allSatisfy({ $0.isLetter || $0.isNumber || " .-_()".contains($0) }) else {
            throw mhyError("插件文件名无效，请选择 .dylib 文件。")
        }
        let url = try pluginDirectory().appendingPathComponent(filename, isDirectory: false)
        try mhyPaths.require(url, allowMissing: true)
        return url
    }

    func storedFile(named name: String? = nil) throws -> URL? {
        let file = try destination(filename: name ?? listing.filename)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        guard try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw mhyError("插件路径不是普通文件。")
        }
        return file
    }

    func files() throws -> [URL] {
        let directory = try pluginDirectory()
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        // Rebuild URLs from the checked parent: directory enumeration can expand HOME aliases.
        return try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
            .filter { !$0.hasPrefix(".") && $0.lowercased().hasSuffix(".dylib") }
            .compactMap { try storedFile(named: $0) }
    }

    private func preferences() throws -> mhyPlaySettings {
        _ = try pluginDirectory()
        var settings = mhyPlaySettings(url: mhyRuntime.settingsURL(bundleID), bundleID: bundleID)
        try settings.load()
        return settings
    }

    func enabledNames() throws -> Set<String> { Set(try preferences().enabledPlugins.keys) }

    // Only offer the desktop plugin, never every dylib in the directory. Capture
    // the content before showing the dialog; launch rechecks the same digest.
    func confirmDesktopPluginIfNeeded(_ confirm: (String) -> Bool) throws {
        guard let file = try? storedFile() else { return }
        var settings = try preferences()
        guard !settings.desktopPluginDecided, settings.enabledPlugins[listing.filename] == nil,
              let digest = try? mhyGameOptions.approvedDigest(file, id: bundleID) else { return }
        let accepted = confirm(listing.filename)
        try saveApproval(accepted ? digest : nil, named: listing.filename, settings: &settings)
    }

    func setEnabled(_ enabled: Bool, named name: String) throws {
        let file = try destination(filename: name)
        var settings = try preferences()
        let digest = enabled ? try mhyGameOptions.approvedDigest(file, id: bundleID) : nil
        try saveApproval(digest, named: name, settings: &settings)
    }

    private func saveApproval(_ digest: Data?, named name: String, settings: inout mhyPlaySettings) throws {
        settings.desktopPluginDecided = name == listing.filename || settings.desktopPluginDecided
        settings.enabledPlugins[name] = digest
        if settings.hasChanges {
            try? mhyGameOptions.resetPluginReport(id: bundleID, named: name)
            try settings.save()
        }
    }

    func remove(named filename: String? = nil) throws {
        let name = filename ?? listing.filename
        try setEnabled(false, named: name)
        if let url = try storedFile(named: name) { try FileManager.default.removeItem(at: url) }
    }

    func importPlugin(from source: URL) throws {
        let name = source.lastPathComponent
        let file = try destination(filename: name)
        guard try storedFile(named: name) == nil else { throw mhyError("已有同名插件，未覆盖原文件。") }
        guard mhyPaths.contains(source, under: source),
              let size = try source.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]).fileSize,
              (1...64 * 1024 * 1024).contains(size),
              try source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw mhyError("请选择不超过 64 MB 的 .dylib 文件，不支持链接。")
        }
        try store(file) { copy in
            try FileManager.default.copyItem(at: source, to: copy)
            do { try mhyGameOptions.validatePlugin(copy) }
            catch { throw mhyError("插件格式无效，请选择 ARM64 macOS 或 Mac Catalyst 动态库。") }
        }
    }

    private func store(_ file: URL, prepare: (URL) throws -> Void) throws {
        let directory = file.deletingLastPathComponent()
        try mhyPaths.create(directory)
        let staging = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: staging) }
        let temporary = staging.appendingPathComponent(file.lastPathComponent)
        try prepare(temporary)
        try Task.checkCancellation()
        try mhyPaths.require(file, allowMissing: true)
        try fm.moveItem(at: temporary, to: file)
    }

    // Preview only the metadata. A confirmed download uses this same verified asset.
    func latestRelease(fetch: Fetch? = nil) async throws -> Release {
        let metadataFetch = fetch ?? { url, limit in
            try await Self.fetch(url, limit: limit, progress: { _ in })
        }
        let metadata = try await metadataFetch(listing.api, 512 * 1024)
        guard let release = try? JSONDecoder().decode(ReleaseResponse.self, from: metadata),
              Self.validTag(release.tag_name),
              let asset = release.assets.first(where: { $0.name == listing.filename }),
              (1...16 * 1024 * 1024).contains(asset.size), let digest = asset.digest,
              digest.hasPrefix("sha256:"), digest.count == 71,
              let source = URL(string: asset.browser_download_url), source.scheme == "https",
              source.host == "github.com", source.user == nil, source.password == nil,
              source.port == nil, source.query == nil, source.fragment == nil,
              source.path == "/\(listing.repository)/releases/download/\(release.tag_name)/\(asset.name)" else {
            throw mhyError("最新版本中没有可校验的桌面模式插件。")
        }
        return Release(listing: listing, version: release.tag_name, source: source, size: asset.size, digest: digest)
    }

    func add(fetch: Fetch? = nil) async throws -> String {
        try await add(progress: { _ in }, fetch: fetch)
    }

    func add(release preview: Release? = nil, progress: @escaping @MainActor (Double?) -> Void,
             fetch: Fetch? = nil) async throws -> String {
        guard try storedFile() == nil else { throw mhyError("插件已存在，未覆盖原文件。") }
        let release: Release
        if let preview {
            guard preview.listing == listing else { throw mhyError("插件来源与所选游戏不匹配。") }
            release = preview
        } else {
            release = try await latestRelease(fetch: fetch)
        }
        try Task.checkCancellation()
        let assetFetch = fetch ?? { url, limit in
            try await Self.fetch(url, limit: limit, progress: progress)
        }
        let data = try await assetFetch(release.source, release.size)
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard data.count == release.size, release.digest == "sha256:" + hash else {
            throw mhyError("插件大小或 SHA-256 校验失败，未添加文件。")
        }
        try Task.checkCancellation()
        try store(destination(filename: listing.filename)) { file in
            try data.write(to: file, options: .withoutOverwriting)
            // Optional display metadata: unsupported extended attributes must not block installation.
            _ = release.version.withCString {
                setxattr(file.path, Self.versionAttribute, $0, release.version.utf8.count, 0, XATTR_NOFOLLOW)
            }
        }
        return release.version
    }

    private final class Redirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            let permitted = ["release-assets.githubusercontent.com", "objects.githubusercontent.com"]
            guard let url = request.url, url.scheme == "https", permitted.contains(url.host ?? ""),
                  url.user == nil, url.password == nil, url.port == nil else { return completionHandler(nil) }
            completionHandler(request)
        }
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 90
        return URLSession(configuration: config, delegate: Redirects(), delegateQueue: nil)
    }()

    private static func fetch(_ url: URL, limit: Int,
                              progress: @escaping @MainActor (Double?) -> Void) async throws -> Data {
        var request = URLRequest(url: url)
        request.setValue("DesktopPluginManager", forHTTPHeaderField: "User-Agent")
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw mhyError("GitHub 未返回插件信息或文件，请稍后重试。")
        }
        let expected = response.expectedContentLength
        guard expected <= Int64(limit) else { throw mhyError("插件下载超出大小限制。") }
        if expected > 0 { await progress(0) }
        var result = Data()
        var reported = 0
        for try await byte in bytes {
            guard result.count < limit else { throw mhyError("插件下载超出大小限制。") }
            result.append(byte)
            if expected > 0, result.count - reported >= 16 * 1024 {
                reported = result.count
                await progress(min(1, Double(result.count) / Double(expected)))
            }
        }
        if expected > 0 { await progress(1) }
        return result
    }
}
