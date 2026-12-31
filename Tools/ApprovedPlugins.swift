// Compiled into the private Catalyst runtime. Importing a file does not authorize it.
import Foundation
import CryptoKit
import Darwin

enum MHYApprovedPlugins {
    // Decided once during launch, before PlayInput installs any event handlers.
    private(set) static var desktopModeLoaded = false

    static func start() {
        let env = ProcessInfo.processInfo.environment
        guard let id = Bundle.main.bundleIdentifier, let root = env["MHY_PLAYTOOLS_ROOT"],
              let selection = env["MHY_ENABLED_PLUGINS"],
              let approved = try? JSONDecoder().decode([String: Data].self, from: Data(selection.utf8)) else { return }
        let folder = URL(fileURLWithPath: root).appendingPathComponent("UserPlugins").appendingPathComponent(id)
        let status = URL(fileURLWithPath: root).appendingPathComponent("Plugin Status")
            .appendingPathComponent(id + ".plist")
        for name in approved.keys.sorted() {
            guard let digest = approved[name] else { continue }
            let result = load(name, digest: digest, in: folder)
            if name == "libUnityDesktopModeSkeleton.dylib", result == "loaded" {
                desktopModeLoaded = true
            }
            // Only update pending entries from this launch. Never persist dyld errors or paths.
            guard let launch = env["MHY_PLUGIN_LAUNCH_ID"], status.lastPathComponent == id + ".plist",
                  status.resolvingSymlinksInPath().path == status.path,
                  let data = try? Data(contentsOf: status),
                  var report = try? PropertyListDecoder().decode([String: String].self, from: data),
                  report["launchID"] == launch, report[name] == "pending" else { continue }
            report[name] = result
            try? PropertyListEncoder().encode(report).write(to: status, options: .atomic)
        }
    }

    static func load(_ name: String, digest: Data, in directory: URL) -> String {
        guard !name.hasPrefix("."), !name.contains("/"), !name.contains("\0"), name.lowercased().hasSuffix(".dylib") else { return "changed" }
        let file = directory.appendingPathComponent(name)
        var info = stat()
        guard file.resolvingSymlinksInPath().path == file.path,
              lstat(file.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              (1...64 * 1024 * 1024).contains(info.st_size),
              let data = try? Data(contentsOf: file, options: .mappedIfSafe),
              Data(SHA256.hash(data: data)) == digest else { return "changed" }
        // Preserve the handle for the lifetime of the game, as in PlayTools.
        if dlopen(file.path, RTLD_NOW | RTLD_LOCAL) != nil { return "loaded" }
        let reason = dlerror().map { String(cString: $0).lowercased() } ?? ""
        if reason.contains("signature") || reason.contains("not valid for use") { return "signature" }
        if reason.contains("library not loaded") || reason.contains("symbol not found") { return "dependency" }
        if reason.contains("platform") || reason.contains("architecture") { return "platform" }
        return "failed"
    }
}
