import Foundation
import mhyStorage

package struct mhyPlaySettings {
    private let url: URL
    private let bundleID: String
    private var entries: [String: Any] = [:]
    private var changes: [String: Any] = [:]
    package var hasChanges: Bool { !changes.isEmpty }

    package init(url: URL, bundleID: String) {
        self.url = url
        self.bundleID = bundleID
    }

    private func read() throws -> [String: Any] {
        try mhyPaths.require(url, allowMissing: true)
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
        let data = try Data(contentsOf: url)
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil)
        guard let fields = plist as? [String: Any],
              fields["bundleIdentifier"] as? String == bundleID else {
            throw mhyError("配置文件与当前游戏不匹配。")
        }
        return fields
    }

    package mutating func load() throws {
        entries = try read()
        changes.removeAll()
    }

    package func canRestoreFullScreen(for game: mhyInstalledGame?) -> Bool {
        guard let game, game.info.id == bundleID else { return false }
        let backup = self[mhyFullScreen.backupKey, [String: Data]()]
        return mhyFullScreen.canRestore(game: game, backup: backup)
    }

    package subscript<T: Equatable>(key: String, fallback: T) -> T {
        get { (changes[key] ?? entries[key]) as? T ?? fallback }
        set { set(key, newValue, fallback: fallback) }
    }

    // A control returning to its original (possibly implicit) value is not an edit.
    mutating func set<T: Equatable>(_ key: String, _ value: T, fallback: T? = nil) {
        let original = entries[key] as? T ?? fallback
        changes[key] = original == value ? nil : value
    }

    package static let defaultDevice = "iPad16,6"

    package var enabledPlugins: [String: Data] {
        get { self["enabledPlugins", [:]] }
        set { self["enabledPlugins", [:]] = newValue }
    }

    // An existing, even empty, legacy selection may reflect a deliberate disable.
    package var desktopPluginDecided: Bool {
        get { self["desktopPluginDecided", entries["enabledPlugins"] != nil] }
        set { set("desktopPluginDecided", newValue) }
    }

    package enum WindowMode: String { case normal, fullScreen }

    // Only an explicit native full-screen choice may change the window at launch.
    // Retired maximization settings are inert; never migrate them to full screen.
    package var windowMode: WindowMode {
        get { WindowMode(rawValue: self["launchWindowMode", WindowMode.normal.rawValue]) ?? .normal }
        set { set("launchWindowMode", newValue.rawValue, fallback: WindowMode.normal.rawValue) }
    }

    package var launchNativeFullScreen: Bool {
        get { windowMode == .fullScreen }
        set { windowMode = newValue ? .fullScreen : .normal }
    }

    package var metalHUD: Bool {
        get { self["metalHUD", false] }
        set { self["metalHUD", false] = newValue }
    }

    package var deviceModel: String {
        get { self["iosDeviceModel", Self.defaultDevice] }
        set { self["iosDeviceModel", Self.defaultDevice] = newValue }
    }

    // Preserve custom identifiers in preferences, but never export arbitrary
    // plist text (including embedded NULs) to the process environment.
    package var launchDeviceModel: String? {
        let id = deviceModel
        guard id.utf8.count <= 13,
              id.range(of: #"\A(?:iPad|iPhone)[1-9][0-9]{0,2},[1-9][0-9]{0,2}\z"#, options: .regularExpression) != nil
        else { return nil }
        return id
    }

    package mutating func ensureDeviceDefault() {
        if entries["iosDeviceModel"] == nil && changes["iosDeviceModel"] == nil {
            set("iosDeviceModel", Self.defaultDevice)
        }
    }

    @MainActor package func restoreLegacyFullScreen(for entry: mhyInstallation) throws {
        guard entry.id == bundleID, url == mhyRuntime.settingsURL(entry.id),
              let backup = try read()[mhyFullScreen.backupKey] as? [String: Data] else {
            throw mhyError("未找到对应游戏的旧版备份。")
        }
        try mhyFullScreen.restore(entry, backup: backup)
    }

    package mutating func save(for entry: mhyInstallation) throws {
        guard bundleID == entry.id, url == mhyRuntime.settingsURL(entry.id),
              try mhyInstallation.load(entry.id) == entry, entry.readyGame != nil else {
            throw mhyError("游戏路径已变化，请重新打开游戏设置。")
        }
        try save()
    }

    package mutating func save() throws {
        guard hasChanges else { return }
        var fields = try read()
        fields["bundleIdentifier"] = bundleID
        fields.merge(changes) { _, new in new }
        let data = try PropertyListSerialization.data(fromPropertyList: fields, format: .xml, options: 0)
        try mhyPaths.create(url.deletingLastPathComponent())
        try mhyPaths.require(url, allowMissing: true)
        try data.write(to: url, options: .atomic)
        entries = fields
        changes.removeAll()
    }

    // PlayTools v4 decodes all non-optional fields at once. A sparse preferences
    // dictionary causes it to ignore even valid resolution and customScaler values.
    private static let toolsDefaults: [String: Any] = [
        "sensitivity": 50.0, "disableTimeout": false, "displayRotation": 0,
        "bypass": false, "version": "3.0.0", "playChain": false, "playChainDebugging": false,
        "inverseScreenValues": false, "windowFixMethod": 0, "rootWorkDir": true,
        "enableScrollWheel": true, "hideTitleBar": false, "floatingWindow": false,
        "checkMicPermissionSync": false, "limitMotionUpdateFrequency": false,
        "disableBuiltinMouse": false, "blockSleepSpamming": false, "ignoreUnityKeyboardInitializationError": false
    ]

    // Only used on an explicit launch with PlayTools, never on a settings save.
    func preparePlayTools(screen: CGSize = CGSize(width: 1920, height: 1080), notch: Bool = false) throws {
        let directory = mhyPaths.playToolsSettings
        let file = directory.appendingPathComponent(bundleID + ".plist")
        let invalid = mhyError("PlayTools 设置路径或文件无效，未覆盖原设置。")
        guard !bundleID.isEmpty, !bundleID.hasPrefix("."), !bundleID.contains(".."),
              file.lastPathComponent == bundleID + ".plist" else { throw invalid }
        try mhyPaths.create(directory)
        try mhyPaths.require(file, allowMissing: true)
        let fm = FileManager.default
        var format = PropertyListSerialization.PropertyListFormat.xml
        let previous = fm.fileExists(atPath: file.path) ? try Data(contentsOf: file) : nil
        var values: [String: Any] = [:]
        if let previous {
            guard let fields = try PropertyListSerialization.propertyList(from: previous, format: &format) as? [String: Any],
                  fields["bundleIdentifier"] == nil || fields["bundleIdentifier"] as? String == bundleID else { throw invalid }
            values = fields
        }
        let original = values
        values.merge(Self.toolsDefaults) { existing, _ in existing }
        var discord = values["discordActivity"] as? [String: Any] ?? [:]
        discord.merge(["enable": false, "applicationID": "", "details": "", "state": "", "image": ""]) { existing, _ in existing }
        values["discordActivity"] = discord
        values["bundleIdentifier"] = bundleID
        values["notch"] = notch
        values["iosDeviceModel"] = deviceModel
        for key in ["sensitivity", "enableScrollWheel", "inverseScreenValues", "windowFixMethod", "displayRotation"] {
            if let value = changes[key] ?? entries[key] { values[key] = value }
        }
        let display = mhyDisplaySettings(self)
        var snapshot = self
        try display.apply(to: &snapshot, screen: screen)
        for key in mhyDisplaySettings.keys {
            values[key] = snapshot.changes[key] ?? snapshot.entries[key]
        }
        guard !(values as NSDictionary).isEqual(to: original) else { return }
        try mhyPaths.require(file, allowMissing: true)
        guard (fm.fileExists(atPath: file.path) ? try Data(contentsOf: file) : nil) == previous else { throw invalid }
        let data = try PropertyListSerialization.data(fromPropertyList: values, format: format, options: 0)
        try data.write(to: file, options: .atomic)
    }
}
