import Foundation
import mhyStorage

/// Only the default China storefront is queried by the launcher's version checks.
/// Keep this snapshot separate from settings and from the account service's data.
struct mhyVersionCache {
    enum Record: Codable, Equatable {
        case available(String)
        case notPurchased

        // Only the on-disk representation uses a sentinel; it is never a downloadable version.
        private static let notPurchasedVersion = "-1"

        func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            switch self {
            case .available(let version): try container.encode(version)
            case .notPurchased: try container.encode(Self.notPurchasedVersion)
            }
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let version = try? container.decode(String.self) {
                self = version == Self.notPurchasedVersion ? .notPurchased : .available(version)
                return
            }
            // Older builds used Swift's synthesized enum format. Migrate on the next real change.
            enum Legacy: Decodable { case available(String), notPurchased }
            switch try container.decode(Legacy.self) {
            case .available(let version): self = .available(version)
            case .notPurchased: self = .notPurchased
            }
        }

        func matches(_ previous: Self?) -> Bool {
            if self == previous { return true }
            guard case .available(let version) = self, case .available(let old) = previous,
                  let parts = mhyGameState.versionParts(version) else { return false }
            return parts == mhyGameState.versionParts(old)
        }
    }

    let file: URL
    private let records: [String: Record]

    init(accountID: UUID) {
        file = mhyPaths.root.appendingPathComponent("Versions", isDirectory: true)
            .appendingPathComponent(accountID.uuidString + ".plist")
        if mhyPaths.contains(file), let data = try? Data(contentsOf: file),
           let decoded = try? PropertyListDecoder().decode([String: Record].self, from: data) {
            records = decoded
        } else {
            records = [:]
        }
    }

    subscript(game: mhyGame) -> Record? { records["cn.\(game.storeID)"] }

    static func save(_ result: Record, for game: mhyGame, accountID: UUID) throws {
        let current = Self(accountID: accountID)
        guard !result.matches(current[game]) else { return }
        let file = current.file
        var updated = current.records
        updated["cn.\(game.storeID)"] = result
        try mhyPaths.create(file.deletingLastPathComponent())
        try mhyPaths.require(file, allowMissing: true)
        try PropertyListEncoder().encode(updated).write(to: file, options: .atomic)
    }
}

/// Picker choices from earlier lookups. The local service may need to resolve Apple
/// metadata for a whole page on its first query, so showing the last known list
/// immediately (and refreshing it in the background) keeps reopening the picker instant.
struct mhyVersionListCache {
    struct Entry: Codable, Equatable {
        let versions: [String]
        let savedAt: Date
    }

    let file: URL
    private let entries: [String: Entry]

    init(accountID: UUID) {
        file = mhyPaths.root.appendingPathComponent("Versions", isDirectory: true)
            .appendingPathComponent(accountID.uuidString + "-lists.plist")
        if mhyPaths.contains(file), let data = try? Data(contentsOf: file),
           let decoded = try? PropertyListDecoder().decode([String: Entry].self, from: data) {
            entries = decoded
        } else {
            entries = [:]
        }
    }

    static func key(appID: Int64, region: String) -> String { "\(region).\(appID)" }

    subscript(appID: Int64, region: String) -> [String]? {
        entries[Self.key(appID: appID, region: region)]?.versions
    }

    static func save(_ versions: [String], appID: Int64, region: String, accountID: UUID) throws {
        guard !versions.isEmpty else { return }
        let current = Self(accountID: accountID)
        let key = Self.key(appID: appID, region: region)
        guard current.entries[key]?.versions != versions else { return }
        var updated = current.entries
        updated[key] = Entry(versions: versions, savedAt: Date())
        try mhyPaths.create(current.file.deletingLastPathComponent())
        try mhyPaths.require(current.file, allowMissing: true)
        try PropertyListEncoder().encode(updated).write(to: current.file, options: .atomic)
    }
}
