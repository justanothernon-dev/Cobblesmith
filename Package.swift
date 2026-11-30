// swift-tools-version: 6.2

import PackageDescription

let lint: [Target.PluginUsage] = [
    .plugin(name: "SwiftLintBuildToolPlugin", package: "SwiftLintPlugins")
]

let targets: [Target] = [
    .target(
        name: "GrannyCore",
        dependencies: [
            .product(name: "PhoneNumberKit", package: "PhoneNumberKit")
        ],
        plugins: lint
    ),
    .target(
        name: "GrannyMessages",
        dependencies: [
            "GrannyCore",
            .product(name: "IMessage", package: "platform-imessage"),
            .product(name: "PlatformSDK", package: "platform-imessage")
        ],
        plugins: lint
    ),
    .target(
        name: "GrannyTranscription",
        dependencies: [
            "GrannyCore",
            .product(name: "FluidAudio", package: "FluidAudio"),
            .product(name: "TSRP", package: "TSRP")
        ],
        plugins: lint
    ),
    .target(
        name: "GrannyCalendar",
        dependencies: [
            "GrannyCore"
        ],
        plugins: lint
    ),
    .target(
        name: "GrannyContacts",
        dependencies: [
            "GrannyCore"
        ],
        plugins: lint
    ),
    .target(
        name: "CReminderKit",
        publicHeadersPath: "include",
        cSettings: [
            .headerSearchPath("Internal"),
            .unsafeFlags(["-fobjc-arc-exceptions"])
        ],
        linkerSettings: [
            .linkedFramework("Foundation")
        ]
    ),
    .target(
        name: "GrannyReminders",
        dependencies: [
            "GrannyCore",
            "CReminderKit"
        ],
        linkerSettings: [
            .linkedFramework("EventKit"),
            .linkedFramework("CoreLocation"),
            .linkedLibrary("sqlite3")
        ],
        plugins: lint
    ),
    .target(
        name: "GrannyPhotos",
        dependencies: [
            "GrannyCore"
        ],
        plugins: lint
    ),
    .executableTarget(
        name: "granny",
        dependencies: [
            "GrannyCore",
            "GrannyMessages",
            "GrannyTranscription",
            "GrannyCalendar",
            "GrannyContacts",
            "GrannyReminders",
            "GrannyPhotos",
            .product(name: "ArgumentParser", package: "swift-argument-parser")
        ],
        plugins: lint
    ),
    .target(name: "GrannyTestSupport", path: "Tests/GrannyTestSupport", plugins: lint),
    .testTarget(name: "GrannyCoreTests", dependencies: ["GrannyCore", "GrannyTestSupport"], plugins: lint),
    .testTarget(
        name: "GrannyMessagesTests",
        dependencies: ["GrannyMessages", "GrannyCore", "GrannyTestSupport"],
        plugins: lint
    ),
    .testTarget(
        name: "GrannyTranscriptionTests",
        dependencies: ["GrannyCore", "GrannyTranscription", "GrannyTestSupport"],
        plugins: lint
    ),
    .testTarget(
        name: "GrannyCalendarTests",
        dependencies: ["GrannyCore", "GrannyCalendar", "GrannyTestSupport"],
        plugins: lint
    ),
    .testTarget(
        name: "GrannyContactsTests",
        dependencies: ["GrannyCore", "GrannyContacts", "GrannyTestSupport"],
        plugins: lint
    ),
    .testTarget(
        name: "GrannyRemindersTests",
        dependencies: ["GrannyCore", "GrannyReminders", "CReminderKit"],
        plugins: lint
    ),
    .testTarget(
        name: "GrannyPhotosTests",
        dependencies: ["GrannyCore", "GrannyPhotos"],
        plugins: lint
    )
]

let package = Package(
    name: "GrannySwift",
    platforms: [.macOS("15.1")],
    products: [
        .library(name: "GrannyCore", targets: ["GrannyCore"]),
        .library(name: "GrannyMessages", targets: ["GrannyMessages"]),
        .library(name: "GrannyTranscription", targets: ["GrannyTranscription"]),
        .library(name: "GrannyCalendar", targets: ["GrannyCalendar"]),
        .library(name: "GrannyContacts", targets: ["GrannyContacts"]),
        .library(name: "GrannyReminders", targets: ["GrannyReminders"]),
        .library(name: "GrannyPhotos", targets: ["GrannyPhotos"]),
        .executable(name: "granny", targets: ["granny"])
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.8.2"),
        .package(url: "https://github.com/PhoneNumberKit/PhoneNumberKit.git", exact: "5.0.15"),
        .package(url: "https://github.com/SimplyDanny/SwiftLintPlugins.git", from: "0.65.1"),
        .package(url: "https://github.com/beeper/platform-imessage.git", exact: "0.26.2"),
        .package(url: "https://github.com/FluidInference/FluidAudio.git", from: "0.18.4", traits: ["Diarizer"]),
        .package(url: "https://github.com/mattt/TSRP.git", from: "0.1.2")
    ],
    targets: targets
)
