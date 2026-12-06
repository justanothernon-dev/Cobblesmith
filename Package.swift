// swift-tools-version: 6.2

import PackageDescription

let lint: [Target.PluginUsage] = [
    .plugin(name: "SwiftLintBuildToolPlugin", package: "SwiftLintPlugins")
]

let targets: [Target] = [
    .target(
        name: "SmithSQLite",
        linkerSettings: [
            .linkedLibrary("sqlite3")
        ],
        plugins: lint
    ),
    .target(
        name: "SmithCore",
        dependencies: [],
        plugins: lint
    ),
    .target(
        name: "SmithIdentity",
        dependencies: [
            "SmithCore",
            .product(name: "PhoneNumberKit", package: "PhoneNumberKit")
        ],
        plugins: lint
    ),
    .target(
        name: "SmithSubprocess",
        dependencies: [
            "SmithCore",
            .product(name: "Subprocess", package: "swift-subprocess")
        ],
        plugins: lint
    ),
    .target(
        name: "CobbleMail",
        dependencies: ["SmithCore", "SmithSQLite", "SmithIdentity"],
        linkerSettings: [
            .linkedLibrary("sqlite3"),
            .linkedFramework("Security")
        ],
        plugins: lint
    ),
    .target(
        name: "CobbleMessages",
        dependencies: [
            "SmithCore",
            "SmithSQLite",
            "SmithIdentity",
            .product(name: "IMessage", package: "platform-imessage"),
            .product(name: "PlatformSDK", package: "platform-imessage")
        ],
        plugins: lint
    ),
    .target(
        name: "CobbleTranscription",
        dependencies: [
            "SmithCore",
            .product(name: "FluidAudio", package: "FluidAudio"),
            .product(name: "TSRP", package: "TSRP")
        ],
        plugins: lint
    ),
    .target(
        name: "CobbleCalendar",
        dependencies: [
            "SmithCore",
            "SmithIdentity"
        ],
        plugins: lint
    ),
    .target(
        name: "CobbleContacts",
        dependencies: [
            "SmithCore",
            "SmithIdentity"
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
        name: "CobbleReminders",
        dependencies: [
            "SmithCore",
            "SmithSQLite",
            "SmithIdentity",
            "CReminderKit"
        ],
        linkerSettings: [
            .linkedFramework("EventKit"),
            .linkedFramework("CoreLocation")
        ],
        plugins: lint
    ),
    .target(
        name: "CobblePhotos",
        dependencies: [
            "SmithCore",
            "SmithSQLite",
            "SmithSubprocess"
        ],
        plugins: lint
    ),
    .executableTarget(
        name: "cobble",
        dependencies: [
            "SmithCore",
            "SmithIdentity",
            "SmithSubprocess",
            "CobbleMail",
            "CobbleMessages",
            "CobbleTranscription",
            "CobbleCalendar",
            "CobbleContacts",
            "CobbleReminders",
            "CobblePhotos",
            .product(name: "ArgumentParser", package: "swift-argument-parser")
        ],
        plugins: lint
    ),
    .target(name: "SmithTestSupport", dependencies: ["SmithCore", "SmithIdentity", "CobbleCalendar"],
            path: "Tests/SmithTestSupport", plugins: lint),
    .testTarget(
        name: "SmithSQLiteTests",
        dependencies: ["SmithSQLite"],
        plugins: lint
    ),
    .testTarget(
        name: "SmithIdentityTests",
        dependencies: ["SmithIdentity", "SmithTestSupport"],
        plugins: lint
    ),
    .testTarget(
        name: "SmithCoreTests",
        dependencies: ["SmithCore", "SmithSubprocess", "SmithTestSupport"],
        plugins: lint
    ),
    .testTarget(
        name: "CobbleMessagesTests",
        dependencies: ["CobbleMessages", "SmithCore", "SmithIdentity", "SmithTestSupport"],
        plugins: lint
    ),
    .testTarget(
        name: "CobbleTranscriptionTests",
        dependencies: ["SmithCore", "CobbleTranscription", "SmithTestSupport"],
        plugins: lint
    ),
    .testTarget(
        name: "CobbleCalendarTests",
        dependencies: ["SmithCore", "SmithIdentity", "CobbleCalendar", "SmithTestSupport"],
        plugins: lint
    ),
    .testTarget(
        name: "CobbleContactsTests",
        dependencies: ["SmithCore", "SmithIdentity", "CobbleContacts", "SmithTestSupport"],
        plugins: lint
    ),
    .testTarget(
        name: "CobbleRemindersTests",
        dependencies: ["SmithCore", "SmithIdentity", "CobbleReminders", "CReminderKit", "SmithTestSupport"],
        plugins: lint
    ),
    .testTarget(
        name: "CobblePhotosTests",
        dependencies: ["SmithCore", "CobblePhotos", "SmithTestSupport"],
        plugins: lint
    ),
    .testTarget(
        name: "CobbleSchemaContractTests",
        dependencies: [
            "SmithCore", "SmithIdentity", "CobbleCalendar", "CobbleContacts", "CobbleMail",
            "CobbleMessages", "CobblePhotos", "CobbleReminders", "SmithTestSupport"
        ],
        exclude: ["Fixtures"],
        plugins: lint
    ),
    .testTarget(
        name: "CobbleMailTests",
        dependencies: ["CobbleMail", "SmithIdentity", "SmithCore", "SmithSQLite", "SmithTestSupport"],
        linkerSettings: [
            .linkedLibrary("sqlite3")
        ],
        plugins: lint
    )
]

let package = Package(
    name: "Cobblesmith",
    platforms: [.macOS("27.0")],
    products: [
        .library(name: "SmithCore", targets: ["SmithCore"]),
        .library(name: "SmithSQLite", targets: ["SmithSQLite"]),
        .library(name: "SmithIdentity", targets: ["SmithIdentity"]),
        .library(name: "CobbleMail", targets: ["CobbleMail"]),
        .library(name: "CobbleMessages", targets: ["CobbleMessages"]),
        .library(name: "CobbleTranscription", targets: ["CobbleTranscription"]),
        .library(name: "CobbleCalendar", targets: ["CobbleCalendar"]),
        .library(name: "CobbleContacts", targets: ["CobbleContacts"]),
        .library(name: "CobbleReminders", targets: ["CobbleReminders"]),
        .library(name: "CobblePhotos", targets: ["CobblePhotos"]),
        .executable(name: "cobble", targets: ["cobble"])
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.8.2"),
        .package(url: "https://github.com/PhoneNumberKit/PhoneNumberKit.git", exact: "5.0.15"),
        .package(url: "https://github.com/SimplyDanny/SwiftLintPlugins.git", from: "0.65.1"),
        .package(url: "https://github.com/beeper/platform-imessage.git", exact: "0.26.3"),
        .package(url: "https://github.com/FluidInference/FluidAudio.git", from: "0.18.4", traits: ["Diarizer"]),
        .package(url: "https://github.com/mattt/TSRP.git", from: "0.1.2"),
        .package(url: "https://github.com/swiftlang/swift-subprocess.git", from: "1.0.2")
    ],
    targets: targets
)
