// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Dotmix",
    platforms: [.macOS("14.4")],
    targets: [
        .executableTarget(
            name: "Dotmix",
            path: "Sources/Dotmix",
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("ServiceManagement"),
            ]
        ),
    ]
)
