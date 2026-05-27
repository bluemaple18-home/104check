// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "TimecardAgent",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "presence-native", targets: ["PresenceNative"])
    ],
    targets: [
        .executableTarget(
            name: "PresenceNative",
            path: "Sources/PresenceNative",
            linkerSettings: [
                .unsafeFlags([
                    "-Xlinker", "-sectcreate",
                    "-Xlinker", "__TEXT",
                    "-Xlinker", "__info_plist",
                    "-Xlinker", "Sources/PresenceNative/Info.plist"
                ])
            ]
        )
    ]
)
