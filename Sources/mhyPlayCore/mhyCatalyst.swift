import Foundation
import mhyStorage

// PlayCover's device -> Catalyst platform mapping, using Apple's command line tools.
// All inputs here are disposable copies in the private installation staging directory.
enum mhyCatalyst {
    private static let fm = FileManager.default

    static func prepare(_ bundle: URL, executable: URL, staging: URL) throws {
        guard case .iOS(let swiftUIKit) = try image(executable, main: true, staging: staging) else { return }
        var images = [(url: executable, swiftUIKit: swiftUIKit)]
        var signTargets = Set<URL>()

        // Preflight the embedded code too: do not convert or sign a partially protected app.
        for url in try codeCandidates(in: bundle, excluding: executable) {
            guard case .iOS(let needsUIKit) = try image(url, main: false, staging: staging) else { continue }
            images.append((url, needsUIKit))
            let parent = url.deletingLastPathComponent()
            let framework = parent.pathExtension == "framework" && parent.deletingPathExtension().lastPathComponent == url.lastPathComponent
            let nestedApp = ["appex", "app", "bundle", "xpc"].contains(parent.pathExtension) &&
                (try? mhyAppInfo.read(parent))?.executable == url.lastPathComponent
            signTargets.insert(framework || nestedApp ? parent : url)
        }

        for image in images {
            try replace(image.url, staging: staging, tool: "vtool", arguments: [
                "-set-build-version", "maccatalyst", "11.0", "14.0", "-replace"
            ])
            if image.swiftUIKit {
                try run("install_name_tool", ["-change", "@rpath/libswiftUIKit.dylib",
                                              "/System/iOSSupport/usr/lib/swift/libswiftUIKit.dylib", image.url.path])
            }
            guard case .desktop = try mhyMachO.read(image.url, main: image.url == executable) else {
                throw mhyError("未能验证 Mac Catalyst 平台适配结果。")
            }
        }
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        // Sign inside out; do not import entitlements or signing identities from the IPA.
        for target in signTargets.sorted(by: { $0.pathComponents.count > $1.pathComponents.count }) + [bundle] {
            try run("codesign", ["--force", "--sign", "-", "--timestamp=none", target.path])
        }
        try verifySignature(bundle)
    }

    // Walk the whole tree before changing any file. A failed directory read must not
    // silently omit a dependency, and links must not be traversed by the signing tools.
    static func codeCandidates(in bundle: URL, excluding main: URL) throws -> [URL] {
        var directories = [bundle]
        var candidates: [URL] = []
        let keys: Set<URLResourceKey> = [.isSymbolicLinkKey, .isDirectoryKey, .isRegularFileKey, .linkCountKey]
        while let folder = directories.popLast() {
            for entry in try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys)) {
                let file = try entry.resourceValues(forKeys: keys)
                guard file.isSymbolicLink == false,
                      file.isDirectory == true || (file.isRegularFile == true && file.linkCount == 1) else {
                    throw mhyError("游戏包内含链接或无效文件，无法进行平台适配。")
                }
                let url = folder.appendingPathComponent(entry.lastPathComponent, isDirectory: file.isDirectory == true)
                if file.isDirectory == true {
                    directories.append(url)
                } else if url.path != main.path && (url.pathExtension.isEmpty || ["dylib", "so"].contains(url.pathExtension)
                            || folder.deletingPathExtension().lastPathComponent == url.lastPathComponent) {
                    candidates.append(url)
                }
            }
        }
        return candidates
    }

    private static func image(_ url: URL, main: Bool, staging: URL) throws -> mhyMachO? {
        let image = try mhyMachO.read(url, main: main)
        guard case .universal = image else { return image }
        try replace(url, staging: staging, tool: "lipo", arguments: ["-thin", "arm64"])
        return try mhyMachO.read(url, main: main)
    }

    private static func replace(_ file: URL, staging: URL, tool: String, arguments: [String]) throws {
        let output = staging.appendingPathComponent(UUID().uuidString, isDirectory: false)
        try mhyPaths.require(output, allowMissing: true)
        try run(tool, arguments + ["-output", output.path, file.path])
        try mhyPaths.require(output)
        _ = try fm.replaceItemAt(file, withItemAt: output)
    }

    static func thinARM64(_ file: URL, to output: URL) throws {
        try run("lipo", ["-thin", "arm64", "-output", output.path, file.path])
    }

    static func verifySignature(_ url: URL) throws {
        try run("codesign", ["--verify", "--deep", "--strict", url.path])
    }

    static func signEditedCopy(_ bundle: URL, executable: URL) throws {
        _ = try codeCandidates(in: bundle, excluding: executable)
        try run("codesign", ["--force", "--sign", "-", "--timestamp=none", "--preserve-metadata=entitlements,flags", bundle.path])
        try verifySignature(bundle)
    }

    private static func run(_ tool: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/" + tool)
        process.arguments = arguments
        process.currentDirectoryURL = mhyPaths.playCover
        process.environment = ["HOME": mhyPaths.root.path, "CFFIXED_USER_HOME": mhyPaths.root.path,
                               "TMPDIR": mhyPaths.playCover.path, "PATH": "/usr/bin:/bin"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            if tool == "codesign" { throw mhyError("Mac Catalyst 本地签名或验证失败，已保留安装包。") }
            throw mhyError("Mac Catalyst 适配失败（\(tool)）。请确认已安装 Xcode 命令行工具，且安装包支持 ARM64。")
        }
    }
}
