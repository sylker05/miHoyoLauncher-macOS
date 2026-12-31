// swift-tools-version: 5.10
import PackageDescription

let packageRoot = String(#filePath.dropLast("Package.swift".count))
let infoPlist = packageRoot + "Sources/mhy/Info.plist"

let package = Package(
    name: "miHoYoLauncher",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "miHoYoLauncher", targets: ["mhy"])
    ],
    targets: [
        .target(name: "mhyStorage"),
        .target(name: "mhyPlayCore", dependencies: ["mhyStorage"], resources: [.copy("Resources/PlayTools")]),
        .target(name: "mhyCore", dependencies: ["mhyStorage"], resources: [.copy("Resources/service"), .copy("Resources/decrypt.py")]),
        .executableTarget(
            name: "mhy",
            dependencies: ["mhyCore", "mhyPlayCore", "mhyStorage"],
            exclude: ["Info.plist"],
            resources: [.process("Assets")],
            linkerSettings: [
                .unsafeFlags([
                    "-Xlinker", "-sectcreate",
                    "-Xlinker", "__TEXT",
                    "-Xlinker", "__info_plist",
                    "-Xlinker", infoPlist
                ])
            ]
        ),
        .testTarget(name: "LauncherUITests", dependencies: ["mhy"])
    ]
)
