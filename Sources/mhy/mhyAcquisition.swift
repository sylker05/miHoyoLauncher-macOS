import Foundation
import mhyCore
import mhyStorage

/// Options belong to one sheet, not to the launcher's permanent game mapping.
struct mhyAcquisition {
    var bundleID: String
    // Keep the product chosen in search paired with its bundle through the final lookup.
    var selectedStoreID: Int64?
    var version = ""
    var region = "cn"

    init(game: mhyGame) { bundleID = game.knownBundleID ?? "" }

    var identifier: String { bundleID.trimmingCharacters(in: .whitespacesAndNewlines) }
    var requestedVersion: String? {
        let value = version.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    static func validBundleID(_ identifier: String) -> Bool {
        let fields = identifier.components(separatedBy: ".")
        return identifier.utf8.count <= 255 && fields.count >= 2 && fields.allSatisfy { part in
            !part.isEmpty && part.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        }
    }

    var validationError: String? {
        if identifier.isEmpty { return "请先在当前商店搜索并选择游戏。" }
        guard Self.validBundleID(identifier) else { return "请选择有效的游戏包名，例如 com.miHoYo.Yuanshen。" }
        if let requestedVersion, mhyGameState.versionParts(requestedVersion) == nil {
            return "请选择有效的版本号或最新版。"
        }
        guard mhyStoreClient.regions.contains(where: { $0.code == region }) else { return "请选择商店区域。" }
        return nil
    }

    func usesDefaultListing(_ game: mhyGame) -> Bool {
        region == "cn" && identifier == game.knownBundleID && (selectedStoreID == nil || selectedStoreID == game.storeID)
    }

    func resolve(_ game: mhyGame, lookup: (String, String) async throws -> [mhyStoreApp] = mhyStoreClient.lookup) async throws -> mhyGame {
        if let validationError { throw mhyError(validationError) }
        if usesDefaultListing(game) { return game }
        let results = try await lookup(identifier, region)
        let exact = results.filter { $0.bundleId == identifier && $0.trackId > 0 }
        guard exact.count == 1, let app = exact.first else {
            throw mhyError("在\(mhyStoreClient.regionName(for: region))商店未能唯一匹配该包名，请核对包名和区域。")
        }
        if let selectedStoreID, selectedStoreID != app.trackId {
            throw mhyError("商店商品编号已变更，请重新搜索游戏并选择版本。")
        }
        return mhyGame(app.displayName, app.trackId, identifier)
    }
}

/// Search and lookup both use the sheet's storefront, never the system locale.
struct mhyStoreSearch: Equatable {
    let term: String
    let region: String

    init(_ text: String, region: String) {
        self.term = text.trimmingCharacters(in: .whitespacesAndNewlines)
        self.region = region
    }

    typealias Query = (String, String) async throws -> [mhyStoreApp]

    func results(search: Query = { try await mhyStoreClient.search(term: $0, country: $1) },
                 lookup: Query = mhyStoreClient.lookup) async throws -> [mhyStoreApp] {
        guard !term.isEmpty else { return [] }
        guard mhyStoreClient.regions.contains(where: { $0.code == region }) else { throw mhyError("请选择商店区域。") }
        var apps: [mhyStoreApp] = []
        if mhyAcquisition.validBundleID(term) {
            apps = try await lookup(term, region).filter { $0.trackId > 0 && $0.bundleId == term }
            try Task.checkCancellation()
        }
        // Dotted game titles can also be syntactically valid bundle identifiers.
        if apps.isEmpty {
            apps = try await search(term, region)
            try Task.checkCancellation()
        }
        var seen = Set<Int64>()
        return apps.filter { app in
            guard app.trackId > 0, let bundle = app.bundleId, mhyAcquisition.validBundleID(bundle) else { return false }
            return seen.insert(app.trackId).inserted
        }
    }
}
