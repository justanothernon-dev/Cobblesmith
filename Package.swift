// swift-tools-version: 6.2

import PackageDescription

let lint: [Target.PluginUsage] = [
    .plugin(name: "SwiftLintBuildToolPlugin", package: "SwiftLintPlugins")
]

// Diarization is always on. FluidAudio's copyleft `TTS` trait is on only under this package's opt-in
// `MLAudioTTS` trait, and only `CobbleAudioRuntime` (linked by `cobble-ml`, never `cobble`) uses FluidAudio.
let fluidAudioTraits: Set<Package.Dependency.Trait> = [
    "Diarizer", .trait(name: "TTS", condition: .when(traits: ["MLAudioTTS"]))
]

let targets: [Target] = [
    .target(
        name: "SmithSQLite",
        dependencies: ["SmithCore"],
        linkerSettings: [.linkedLibrary("sqlite3")],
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
    // Zero-ML contract shared by `cobble` and `cobble-ml`: transcription DTOs, option groups and exporters.
    .target(
        name: "SmithMLContract",
        dependencies: [
            "SmithCore",
            .product(name: "ArgumentParser", package: "swift-argument-parser")
        ],
        plugins: lint
    ),
    .target(
        name: "CobbleVoiceMemos",
        dependencies: [
            "SmithCore",
            "SmithMLContract",
            .product(name: "TSRP", package: "TSRP")
        ],
        plugins: lint
    ),
    .target(
        name: "CobbleSemanticIndex",
        dependencies: ["SmithCore", "SmithSQLite", "SmithMLContract"],
        plugins: lint
    ),
    // Everything below this line links only into `cobble-ml`, never into `cobble` or the Permission Host.
    .target(
        name: "CobbleMLModels",
        dependencies: ["SmithCore", "SmithMLContract"],
        plugins: lint
    ),
    .target(
        name: "CobbleAudioRuntime",
        dependencies: [
            "SmithCore",
            "SmithMLContract",
            .product(name: "FluidAudio", package: "FluidAudio")
        ],
        plugins: lint
    ),
    .target(
        name: "CobbleModelListener",
        dependencies: [
            "SmithCore",
            "SmithMLContract",
            "CobbleMLModels",
            "CobbleAudioRuntime",
            .product(name: "Hummingbird", package: "hummingbird"),
            .product(name: "MultipartKit", package: "multipart-kit")
        ],
        plugins: lint
    ),
    .target(
        name: "CobbleCalendar",
        dependencies: ["SmithCore", "SmithIdentity"],
        plugins: lint
    ),
    .target(
        name: "CobbleContacts",
        dependencies: ["SmithCore", "SmithIdentity"],
        plugins: lint
    ),
    .target(
        name: "CReminderKit",
        publicHeadersPath: "include",
        cSettings: [.headerSearchPath("Internal"), .unsafeFlags(["-fobjc-arc-exceptions"])],
        linkerSettings: [.linkedFramework("Foundation")]
    ),
    .target(
        name: "CobbleMaps",
        dependencies: ["SmithCore"],
        linkerSettings: [
            .linkedFramework("MapKit"), .linkedFramework("CoreLocation"),
            .linkedFramework("AppKit"), .linkedFramework("ImageIO")
        ],
        plugins: lint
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
            .linkedFramework("MapKit"),
            .linkedFramework("CoreLocation")
        ],
        plugins: lint
    ),
    .target(
        name: "CobblePhotos",
        dependencies: ["SmithCore", "SmithSQLite", "SmithSubprocess"],
        plugins: lint
    ),
    .target(
        name: "SmithVision",
        dependencies: ["SmithCore"],
        linkerSettings: [.linkedFramework("Vision")],
        plugins: lint
    ),
    .target(
        name: "CNotesScriptingBridge",
        publicHeadersPath: "include",
        cSettings: [.headerSearchPath("Internal"), .unsafeFlags(["-fobjc-arc-exceptions"])],
        linkerSettings: [
            .linkedFramework("ScriptingBridge"),
            .linkedFramework("AppKit")
        ]
    ),
    .target(
        name: "CobbleNotes",
        dependencies: [
            "SmithCore",
            "SmithSQLite",
            "SmithSubprocess",
            "SmithVision",
            "CNotesScriptingBridge"
        ],
        linkerSettings: [
            .linkedLibrary("sqlite3"),
            .linkedLibrary("z"),
            .linkedFramework("AppKit"),
            .linkedFramework("ApplicationServices")
        ],
        plugins: lint
    ),
    .target(
        name: "CobblePhone",
        dependencies: ["SmithCore", "SmithSQLite", "SmithIdentity"],
        linkerSettings: [.linkedLibrary("sqlite3")],
        plugins: lint
    ),
    .target(
        name: "CobbleScreen", dependencies: ["SmithCore", "SmithVision"],
        linkerSettings: [
            .linkedFramework("ScreenCaptureKit"), .linkedFramework("CoreGraphics"), .linkedFramework("AVFoundation"),
            .linkedFramework("ImageIO"), .linkedFramework("UniformTypeIdentifiers")
        ],
        plugins: lint
    ),
    .executableTarget(
        name: "cobble",
        dependencies: [
            "SmithCore", "SmithIdentity", "SmithSubprocess", "CobbleMail", "CobbleMessages",
            "SmithMLContract", "CobbleVoiceMemos", "CobbleSemanticIndex", "CobbleCalendar", "CobbleContacts",
            "CobbleReminders", "CobbleMaps", "CobblePhotos", "CobbleNotes", "CobblePhone", "CobbleScreen",
            .product(name: "ArgumentParser", package: "swift-argument-parser")
        ],
        plugins: lint
    ),
    .executableTarget(
        name: "cobble-ml",
        dependencies: [
            "SmithCore",
            "SmithMLContract",
            "CobbleMLModels",
            "CobbleAudioRuntime",
            "CobbleModelListener",
            .product(name: "ArgumentParser", package: "swift-argument-parser")
        ],
        plugins: lint
    ),
    .target(
        name: "SmithTestSupport",
        dependencies: ["SmithCore", "SmithIdentity", "SmithMLContract", "CobbleCalendar", "CobbleVoiceMemos"],
        path: "Tests/SmithTestSupport",
        plugins: lint
    ),
    .testTarget(
        name: "SmithSQLiteTests",
        dependencies: ["SmithSQLite", "SmithCore", "SmithTestSupport"],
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
        name: "CobbleMLBoundaryTests",
        dependencies: ["SmithCore", "SmithTestSupport"],
        plugins: lint
    ),
    .testTarget(
        name: "CobbleVoiceMemosTests",
        dependencies: ["SmithCore", "SmithMLContract", "CobbleVoiceMemos", "SmithTestSupport"],
        plugins: lint
    ),
    .testTarget(
        name: "CobbleAudioRuntimeTests",
        dependencies: [
            "SmithCore", "SmithMLContract", "CobbleAudioRuntime", "CobbleVoiceMemos", "SmithTestSupport"
        ],
        plugins: lint
    ),
    .testTarget(
        name: "CobbleMLModelsTests",
        dependencies: ["SmithCore", "SmithMLContract", "CobbleMLModels", "SmithTestSupport"],
        plugins: lint
    ),
    .testTarget(
        name: "CobbleModelListenerTests",
        dependencies: [
            "SmithCore", "SmithMLContract", "CobbleMLModels", "CobbleAudioRuntime",
            "CobbleModelListener", "SmithTestSupport"
        ],
        plugins: lint
    ),
    .testTarget(
        name: "CobbleSemanticIndexTests", dependencies: [
            "cobble", "SmithCore", "SmithSQLite", "SmithMLContract", "CobbleSemanticIndex", "SmithTestSupport"
        ], plugins: lint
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
        dependencies: ["SmithCore", "SmithMLContract", "CobblePhotos", "SmithTestSupport"],
        plugins: lint
    ),
    .testTarget(
        name: "CobbleMapsTests",
        dependencies: ["CobbleMaps", "SmithCore", "SmithTestSupport"],
        plugins: lint
    ),
    .testTarget(
        name: "CobbleScreenTests", dependencies: ["CobbleScreen", "SmithCore", "SmithVision", "SmithTestSupport"],
        plugins: lint
    ),
    .testTarget(
        name: "CobbleSchemaContractTests",
        dependencies: [
            "SmithCore", "SmithIdentity", "SmithVision", "CobbleCalendar", "CobbleContacts", "CobbleMail",
            "CobbleMaps", "CobbleMessages", "CobbleNotes", "CobblePhone", "CobblePhotos", "CobbleReminders",
            "CobbleScreen", "SmithTestSupport"
        ],
        exclude: ["Fixtures"],
        plugins: lint
    ),
    .testTarget(
        name: "CobblePhoneTests",
        dependencies: [
            "CobblePhone", "SmithCore", "SmithSQLite", "SmithIdentity", "SmithMLContract", "SmithTestSupport"
        ],
        linkerSettings: [.linkedLibrary("sqlite3")],
        plugins: lint
    ),
    .testTarget(
        name: "CobbleMailTests",
        dependencies: ["CobbleMail", "SmithIdentity", "SmithCore", "SmithSQLite", "SmithTestSupport"],
        linkerSettings: [.linkedLibrary("sqlite3")],
        plugins: lint
    ),
    .testTarget(
        name: "SmithVisionTests",
        dependencies: ["SmithVision", "SmithCore"],
        plugins: lint
    ),
    .testTarget(
        name: "CobbleNotesTests",
        dependencies: ["CobbleNotes", "SmithCore", "SmithSQLite", "SmithVision", "SmithTestSupport"],
        linkerSettings: [.linkedLibrary("sqlite3")],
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
        .library(name: "CobbleMaps", targets: ["CobbleMaps"]),
        .library(name: "CobbleMail", targets: ["CobbleMail"]),
        .library(name: "CobbleMessages", targets: ["CobbleMessages"]),
        .library(name: "SmithMLContract", targets: ["SmithMLContract"]),
        .library(name: "CobbleVoiceMemos", targets: ["CobbleVoiceMemos"]),
        .library(name: "CobbleSemanticIndex", targets: ["CobbleSemanticIndex"]),
        .library(name: "CobbleMLModels", targets: ["CobbleMLModels"]),
        .library(name: "CobbleAudioRuntime", targets: ["CobbleAudioRuntime"]),
        .library(name: "CobbleModelListener", targets: ["CobbleModelListener"]),
        .library(name: "CobbleCalendar", targets: ["CobbleCalendar"]),
        .library(name: "CobbleContacts", targets: ["CobbleContacts"]),
        .library(name: "CobbleReminders", targets: ["CobbleReminders"]),
        .library(name: "CobblePhotos", targets: ["CobblePhotos"]),
        .library(name: "SmithVision", targets: ["SmithVision"]),
        .library(name: "CobbleNotes", targets: ["CobbleNotes"]),
        .library(name: "CobblePhone", targets: ["CobblePhone"]),
        .library(name: "CobbleScreen", targets: ["CobbleScreen"]),
        .executable(name: "cobble", targets: ["cobble"]),
        .executable(name: "cobble-ml", targets: ["cobble-ml"])
    ],
    traits: [
        // Opt-in text-to-speech for `cobble-ml`. It forwards to FluidAudio's `TTS` trait, which links
        // copyleft G2P resources, so it is off by default and never reaches `cobble`.
        .trait(name: "MLAudioTTS", description: "Text-to-speech in cobble-ml through FluidAudio's TTS trait."),
        .default(enabledTraits: [])
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.8.2"),
        .package(url: "https://github.com/PhoneNumberKit/PhoneNumberKit.git", exact: "5.0.15"),
        .package(url: "https://github.com/SimplyDanny/SwiftLintPlugins.git", from: "0.65.1"),
        .package(url: "https://github.com/beeper/platform-imessage.git", exact: "0.26.3"),
        .package(url: "https://github.com/FluidInference/FluidAudio.git", from: "0.18.5", traits: fluidAudioTraits),
                // Pin 2.18.1 with `traits: []`: Hummingbird enables `ConfigurationSupport` when `CI` is set,
        // pulling `swift-configuration` 1.x against 0.2.0 and crashing SwiftPM's PubGrub solver.
        .package(url: "https://github.com/hummingbird-project/hummingbird.git", exact: "2.18.1", traits: []),
        .package(url: "https://github.com/vapor/multipart-kit.git", from: "4.7.0"),
        .package(url: "https://github.com/mattt/TSRP.git", from: "0.1.2"),
        .package(url: "https://github.com/swiftlang/swift-subprocess.git", from: "1.0.2")
    ],
    targets: targets
)
