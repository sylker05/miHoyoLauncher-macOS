import Foundation
import mhyStorage

public enum mhyIPADownError: Error, LocalizedError {
    case decryptionFailed(String)
    case invalidOutput(String)
    case noSINF
    case invalidSINF(String)
    case missingDRMKey
    case accountMismatch(user: UInt32, selector: UInt32)
    case keyMismatch(UInt32)

    public var errorDescription: String? {
        switch self {
        case .decryptionFailed(let detail):
            return "FairPlay 砸壳失败：\(detail)"
        case .invalidOutput(let detail):
            return "无法解析砸壳结果：\(detail)"
        case .noSINF:
            return "原版 IPA 中没有找到 SC_Info/*.sinf，无法匹配 Apple 账号密钥。"
        case .invalidSINF(let detail):
            return "IPA 的 SINF 格式无效：\(detail)"
        case .missingDRMKey:
            return "没有找到当前 Apple 账号的 FairPlay 密钥。请先在 App Store 获取任意一个 App 后重试。"
        case .accountMismatch(let user, let selector):
            return String(format: "Apple 账号密钥 user（0x%08x）与 IPA 的 SINF（0x%08x）不属于同一账号。", user, selector)
        case .keyMismatch(let key):
            return "当前 Apple 账号密钥中没有匹配 IPA 的 model key（key_id=\(key)）。"
        }
    }
}

/// A verified output produced by the bundled ipadown FairPlay helper.
public struct mhyIPADownOutcome: Sendable {
    public let outputURL: URL
    public let outputSHA256: String
    public let encryptedImages: Int
    public let decryptedPages: Int
    public let reportURL: URL?

    public init(outputURL: URL, outputSHA256: String, encryptedImages: Int,
                decryptedPages: Int, reportURL: URL?) {
        self.outputURL = outputURL
        self.outputSHA256 = outputSHA256
        self.encryptedImages = encryptedImages
        self.decryptedPages = decryptedPages
        self.reportURL = reportURL
    }
}

/// The launcher-side bridge to the local ipadown implementation.
///
/// It uses the already bundled local service for the selected Apple account,
/// creates the FairPlay credential only in a private temporary directory, and
/// leaves the generated IPA beside the verified original. The caller decides
/// when to move that output into Downloads/dump and install it.
public enum mhyIPADown {
    public static func decrypt(
        ipa: URL,
        client: mhyService,
        progress: @escaping @Sendable (String) async -> Void = { _ in }
    ) async throws -> mhyIPADownOutcome {
        try mhyPaths.require(ipa)

        let state = try await client.state()
        guard let account = state.account else {
            throw mhyError("请先登录 Apple 账号。")
        }
        await progress("正在读取 IPA 的 SINF 信息")
        let selector = try await Task.detached(priority: .userInitiated) {
            try mhyIPADown.mainSelector(ipa: ipa)
        }.value

        try await waitForDRMReady(client: client, csrf: state.csrf, progress: progress)
        let keyList = try await client.drmKeys()
        guard let key = keyList.items.first(where: { $0.current })
                ?? keyList.items.first(where: { $0.dsid == account.id })
                ?? keyList.items.first else {
            throw mhyIPADownError.missingDRMKey
        }

        await progress("正在导出 Apple 账号 FairPlay 密钥")
        let exported = try await client.exportDRMKey(dsid: key.dsid, csrf: state.csrf)
        let payload = try parseDRMExport(exported.json)
        let payloadUser = try userValue(from: payload.user)
        guard payloadUser == selector.user else {
            throw mhyIPADownError.accountMismatch(user: payloadUser, selector: selector.user)
        }
        guard let entry = payload.keys.first(where: { $0.id == selector.keyId }) else {
            throw mhyIPADownError.keyMismatch(selector.keyId)
        }
        let modelKey = try hexData(entry.key)
        guard modelKey.count == 16 else { throw mhyIPADownError.keyMismatch(selector.keyId) }
        let credential = try buildCredential(user: selector.user, keyId: selector.keyId, modelKey: modelKey)

        await progress("凭据已在内存中生成，正在砸壳")
        let result = try await Task.detached(priority: .userInitiated) {
            try runDecryptor(ipa: ipa, credential: credential)
        }.value
        let output = URL(fileURLWithPath: result.outputPath).standardizedFileURL
        let inputDirectory = ipa.deletingLastPathComponent().standardizedFileURL
        guard output.deletingLastPathComponent() == inputDirectory,
              output.pathExtension.lowercased() == "ipa",
              output != ipa.standardizedFileURL,
              mhyPaths.contains(output) else {
            throw mhyIPADownError.invalidOutput("砸壳结果不在启动器管理的原版目录中。")
        }
        let report = result.reportPath.map { URL(fileURLWithPath: $0).standardizedFileURL }
        return mhyIPADownOutcome(outputURL: output, outputSHA256: result.sha,
                                 encryptedImages: result.encryptedImages,
                                 decryptedPages: result.decryptedPages, reportURL: report)
    }

    private struct DRMExport: Decodable {
        let user: String
        let keys: [DRMKey]
    }

    private struct DRMKey: Decodable {
        let id: UInt32
        let key: String
    }

    private struct DecryptResult {
        let outputPath: String
        let sha: String
        let encryptedImages: Int
        let decryptedPages: Int
        let reportPath: String?
    }

    private struct Atom {
        let tag: String
        let start: Int
        let end: Int
    }

    private struct Selector {
        let user: UInt32
        let keyId: UInt32
    }

    private static func parseDRMExport(_ json: String) throws -> DRMExport {
        guard let data = json.data(using: .utf8),
              let value = try? JSONDecoder().decode(DRMExport.self, from: data) else {
            throw mhyIPADownError.invalidOutput("DRM 密钥导出 JSON 无效。")
        }
        return value
    }

    private static func hexData(_ value: String) throws -> Data {
        let hex = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard hex.count.isMultiple(of: 2) else {
            throw mhyIPADownError.invalidOutput("DRM model key 不是有效十六进制。")
        }
        var result = Data(capacity: hex.count / 2)
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else {
                throw mhyIPADownError.invalidOutput("DRM model key 不是有效十六进制。")
            }
            result.append(byte)
            index = next
        }
        return result
    }

    private static func userValue(from value: String) throws -> UInt32 {
        let data = try hexData(value)
        guard data.count == 4 else { throw mhyIPADownError.invalidOutput("DRM user 字段无效。") }
        return data.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }.bigEndian
    }

    private static func littleEndian32(_ value: UInt32) -> Data {
        Data([UInt8(value & 0xff), UInt8((value >> 8) & 0xff),
              UInt8((value >> 16) & 0xff), UInt8((value >> 24) & 0xff)])
    }

    private static func buildCredential(user: UInt32, keyId: UInt32, modelKey: Data) throws -> Data {
        guard modelKey.count == 16 else { throw mhyIPADownError.invalidOutput("DRM model key 长度无效。") }
        let identity = "a3aa881749848636d88a8b0ec02adb35b77101d0a001dea6a0671696d8595402"
        guard let identityData = Data(hexString: identity) else {
            throw mhyIPADownError.invalidOutput("内置 DRM model identity 无效。")
        }
        let total = 4184
        var result = Data(capacity: total)
        result.append(Data("FPSENR2\u{0}".utf8))
        result.append(littleEndian32(2))
        result.append(littleEndian32(UInt32(total)))
        result.append(identityData)
        result.append(littleEndian32(user))
        result.append(littleEndian32(keyId))
        result.append(modelKey)
        result.append(Data(repeating: 0, count: 16))
        let row = Data((0..<256).map(UInt8.init))
        for _ in 0..<16 { result.append(row) }
        return result
    }

    private static func waitForDRMReady(
        client: mhyService,
        csrf: String,
        progress: @escaping @Sendable (String) async -> Void
    ) async throws {
        let deadline = Date().addingTimeInterval(300)
        var retried = false
        while Date() < deadline {
            try Task.checkCancellation()
            let drm = try await client.profile().drm
            if drm.status == "ready" { return }
            if drm.status == "limit_reached" || drm.error == "drm_slot_limit" {
                throw mhyError("Apple 的 5 台授权电脑名额已满，请先取消一台旧设备授权后重试。")
            }
            if drm.error == "drm_no_account_keys" {
                throw mhyError("这个 Apple 账号还没有可用的 DRM 密钥，请先在 App Store 获取任意一个 App 后重试。")
            }
            if drm.status == "failed" {
                if !retried {
                    retried = true
                    try? await client.retryDRMKey(csrf: csrf)
                } else {
                    throw mhyError("获取 FairPlay 密钥失败：\(drm.error ?? "unknown")。请重试。")
                }
            } else if drm.status == "absent" && !retried {
                retried = true
                try? await client.retryDRMKey(csrf: csrf)
            }
            await progress("正在等待 Apple FairPlay 密钥（\(drm.status)）")
            try await Task.sleep(for: .seconds(2))
        }
        throw mhyError("等待 FairPlay 密钥超时（5 分钟），请重试。")
    }

    private static func runDecryptor(ipa: URL, credential: Data) throws -> DecryptResult {
        do {
            let result = try mhyFairPlay.decrypt(ipa: ipa, credential: [UInt8](credential))
            return DecryptResult(outputPath: result.outputURL.path, sha: result.outputSHA256,
                                 encryptedImages: result.encryptedImages,
                                 decryptedPages: result.decryptedPages, reportPath: nil)
        } catch let error as mhyFairPlayError {
            throw mhyIPADownError.decryptionFailed(error.message)
        } catch {
            throw mhyIPADownError.decryptionFailed(error.localizedDescription)
        }
    }

    private final class LockedData: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        var value: Data { lock.lock(); defer { lock.unlock() }; return data }
        func set(_ value: Data) { lock.lock(); data = value; lock.unlock() }
    }

    private static func mainSelector(ipa: URL) throws -> Selector {
        let listing = try String(data: unzip(["-Z1", ipa.path]), encoding: .utf8) ?? ""
        let entries = listing.split(separator: "\n").map(String.init)
        guard entries.allSatisfy({ !$0.hasPrefix("/") && !$0.contains("\\") &&
            !$0.split(separator: "/").contains("..") }) else {
            throw mhyIPADownError.invalidSINF("IPA 包含无效路径。")
        }
        let candidates = entries.filter {
            $0.lowercased().hasSuffix(".sinf") && $0.contains("/SC_Info/")
        }.sorted { lhs, rhs in
            let leftMain = isMainSINF(lhs)
            let rightMain = isMainSINF(rhs)
            return leftMain == rightMain ? lhs < rhs : leftMain
        }
        guard let member = candidates.first else { throw mhyIPADownError.noSINF }
        return try parseSelector(try unzip(["-p", ipa.path, member]))
    }

    private static func isMainSINF(_ member: String) -> Bool {
        let parts = member.split(separator: "/")
        return parts.count == 4 && parts[0] == "Payload" && parts[1].hasSuffix(".app") && parts[2] == "SC_Info"
    }

    private static func parseSelector(_ data: Data) throws -> Selector {
        let bytes = [UInt8](data)
        func atoms(_ start: Int, _ end: Int) throws -> [Atom] {
            guard start >= 0, start <= end, end <= bytes.count else {
                throw mhyIPADownError.invalidSINF("atom 边界无效。")
            }
            var result: [Atom] = []
            var cursor = start
            while cursor < end {
                guard end - cursor >= 8 else { throw mhyIPADownError.invalidSINF("atom 被截断。") }
                let size = Int(UInt32(bytes[cursor]) << 24 | UInt32(bytes[cursor + 1]) << 16 |
                               UInt32(bytes[cursor + 2]) << 8 | UInt32(bytes[cursor + 3]))
                guard size >= 8, size <= end - cursor,
                      let tag = String(bytes: bytes[(cursor + 4)..<(cursor + 8)], encoding: .ascii) else {
                    throw mhyIPADownError.invalidSINF("atom 大小或标签无效。")
                }
                result.append(Atom(tag: tag, start: cursor, end: cursor + size))
                cursor += size
            }
            return result
        }
        func unique(_ list: [Atom], _ tag: String) -> Atom? {
            let matches = list.filter { $0.tag == tag }
            return matches.count == 1 ? matches[0] : nil
        }
        let root = try atoms(0, bytes.count)
        guard root.count == 1, root[0].tag == "sinf" else {
            throw mhyIPADownError.invalidSINF("缺少 sinf 根 atom。")
        }
        let outer = try atoms(root[0].start + 8, root[0].end)
        guard let schi = unique(outer, "schi") else {
            throw mhyIPADownError.invalidSINF("缺少 schi atom。")
        }
        let scheme = try atoms(schi.start + 8, schi.end)
        guard let user = unique(scheme, "user"), let key = unique(scheme, "key "),
              user.end - user.start == 12, key.end - key.start == 12 else {
            throw mhyIPADownError.invalidSINF("缺少有效的 user/key selector。")
        }
        func be32(_ atom: Atom) -> UInt32 {
            let offset = atom.start + 8
            return UInt32(bytes[offset]) << 24 | UInt32(bytes[offset + 1]) << 16 |
                UInt32(bytes[offset + 2]) << 8 | UInt32(bytes[offset + 3])
        }
        return Selector(user: be32(user), keyId: be32(key))
    }

    private static func unzip(_ arguments: [String]) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = arguments
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        try process.run()
        let group = DispatchGroup()
        let outBox = LockedData()
        let errBox = LockedData()
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            outBox.set(outPipe.fileHandleForReading.readDataToEndOfFile())
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            errBox.set(errPipe.fileHandleForReading.readDataToEndOfFile())
            group.leave()
        }
        group.wait()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw mhyIPADownError.invalidSINF(String(decoding: errBox.value, as: UTF8.self))
        }
        return outBox.value
    }
}

private extension Data {
    init?(hexString: String) {
        let value = hexString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.count.isMultiple(of: 2) else { return nil }
        self.init(capacity: value.count / 2)
        var index = value.startIndex
        while index < value.endIndex {
            let next = value.index(index, offsetBy: 2)
            guard let byte = UInt8(value[index..<next], radix: 16) else { return nil }
            append(byte)
            index = next
        }
    }
}
