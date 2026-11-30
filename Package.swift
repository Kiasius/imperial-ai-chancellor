// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ImperialAIChancellor",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(
            name: "ImperialAIChancellor",
            targets: ["ImperialAIChancellor"]
        )
    ],
    targets: [
        .executableTarget(
            name: "ImperialAIChancellor",
            path: "Sources/ImperialAIChancellor",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("Carbon"),
                .linkedFramework("WebKit"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("Security")
            ]
        ),
        .testTarget(
            name: "ImperialAIChancellorTests",
            dependencies: ["ImperialAIChancellor"],
            path: "Tests/ImperialAIChancellorTests"
        )
    ]
)
