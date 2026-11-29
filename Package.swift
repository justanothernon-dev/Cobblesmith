// swift-tools-version: 6.2

import PackageDescription

let lint: [Target.PluginUsage] = [
    .plugin(name: "SwiftLintBuildToolPlugin", package: "SwiftLintPlugins")
]

let package = Package(
    name: "GrannySwift",
    platforms: [.macOS("15.1")],
    products: [
        .library(name: "GrannyCore", targets: ["GrannyCore"]),
        .executable(name: "granny", targets: ["granny"])
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.8.2"),
        .package(url: "https://github.com/PhoneNumberKit/PhoneNumberKit.git", exact: "5.0.15"),
        .package(url: "https://github.com/SimplyDanny/SwiftLintPlugins.git", from: "0.65.1")
    ],
    targets: [
        .target(
            name: "GrannyCore",
            dependencies: [
                .product(name: "PhoneNumberKit", package: "PhoneNumberKit")
            ],
            plugins: lint
        ),
        .executableTarget(
            name: "granny",
            dependencies: [
                "GrannyCore",
                .product(name: "ArgumentParser", package: "swift-argument-parser")
            ],
            plugins: lint
        ),
        .testTarget(name: "GrannyCoreTests", dependencies: ["GrannyCore"], plugins: lint)
    ]
)
