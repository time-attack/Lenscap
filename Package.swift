// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Lenscap",
    platforms: [.macOS("15.0")],
    targets: [
        .executableTarget(
            name: "Lenscap",
            path: "Sources/Lenscap",
            swiftSettings: [.unsafeFlags(["-Onone"], .when(configuration: .debug))],
            linkerSettings: [
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("Vision"),
                .linkedFramework("AVKit"),
                .linkedFramework("Carbon"),
            ]
        )
    ]
)
