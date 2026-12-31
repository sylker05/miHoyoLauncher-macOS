import mhyPlayCore
import AppKit

struct mhyGame {
    let name: String
    let storeID: Int64
    let knownBundleID: String?

    init(_ name: String, _ storeID: Int64, _ knownBundleID: String? = nil) {
        self.name = name
        self.storeID = storeID
        self.knownBundleID = knownBundleID
    }

    static let starRail = mhyGame("崩坏：星穹铁道", 1523037824, "com.miHoYo.hkrpg")

    static let all = [
        mhyGame("星布谷地", 6776623426, "com.miHoYo.Planet"),
        mhyGame("崩坏：因缘精灵", 6745814493, "com.miHoYo.abc"),
        mhyGame("绝区零", 1606359076, "com.miHoYo.Nap"),
        starRail,
        mhyGame("原神", 1467190251, "com.miHoYo.Yuanshen"),
        mhyGame("崩坏3", 1143402987, "com.miHoYo.bh3")
    ]

    func matches(_ app: mhyAppInfo, store: mhyStoreInfo?) -> Bool {
        if let expectedID = knownBundleID ?? store?.bundleId {
            return expectedID == app.id
        }
        // Offline detection for games whose store identifier has not been resolved yet.
        let normalized = app.name.replacingOccurrences(of: ":", with: "：")
        return app.id.lowercased().hasPrefix("com.mihoyo.") && normalized == name
    }
}

