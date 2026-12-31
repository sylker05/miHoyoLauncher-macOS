import Foundation
import mhyStorage

package struct mhyAppInfo: Equatable {
    package let id: String
    package let name: String
    package let version: String
    package let executable: String

    package init(data: Data) throws {
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil)
        guard let values = plist as? [String: Any],
              let id = values["CFBundleIdentifier"] as? String,
              !id.isEmpty, !id.hasPrefix("."), !id.contains(".."), id.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" }),
              let version = values["CFBundleShortVersionString"] as? String, !version.isEmpty,
              let executable = values["CFBundleExecutable"] as? String,
              !executable.isEmpty, !executable.contains("/"), !executable.hasPrefix(".") else {
            throw mhyError("无法识别游戏的 Info.plist。")
        }
        self.id = id
        self.version = version
        self.executable = executable
        name = values["CFBundleDisplayName"] as? String ?? values["CFBundleName"] as? String ?? ""
    }

    static func read(_ bundle: URL, under scope: URL = mhyPaths.root) throws -> Self {
        let url = bundle.appendingPathComponent("Info.plist")
        guard mhyPaths.contains(url, under: scope) else { throw mhyError("游戏信息文件缺失或路径无效。") }
        return try Self(data: Data(contentsOf: url))
    }
}

package struct mhyInstalledGame: Equatable {
    package init(info: mhyAppInfo, url: URL, scope: URL = mhyPaths.root) {
        self.info = info
        self.url = url
        self.scope = scope
    }

    package let info: mhyAppInfo
    package let url: URL
    let scope: URL

    package func check() throws {
        let current = try mhyAppInfo.read(url, under: scope)
        guard current.id == info.id, current.version == info.version, current.executable == info.executable else {
            throw mhyError("游戏安装信息已变化，请刷新后重试。")
        }
        let executable = url.appendingPathComponent(current.executable)
        guard mhyPaths.contains(executable, under: scope),
              FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw mhyError("游戏可执行文件缺失或不可执行，请重新安装游戏。")
        }
    }
}

