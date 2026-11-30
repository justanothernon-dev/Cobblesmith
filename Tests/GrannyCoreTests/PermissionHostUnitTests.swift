import Darwin
import Foundation
import GrannyCore
import Testing

@Suite("PermissionHost Unit Tests")
struct PermissionHostUnitTests {
    @Test("Context detects the Permission Host from bundle, executable path, or environment")
    func contextDetectsPermissionHost() {
        let home = URL(fileURLWithPath: "/tmp/granny-unit-home", isDirectory: true)
        let plainBundle = URL(fileURLWithPath: "/tmp/granny-unit/bin", isDirectory: true)
        func inside(_ environment: [String: String], _ arguments: [String], _ bundle: URL) -> Bool {
            PermissionHostContext.current(
                environment: environment,
                arguments: arguments,
                bundleURL: bundle,
                homeDirectoryURL: home
            ).isRunningInsidePermissionHost
        }

        #expect(!inside([:], ["/tmp/granny-unit/bin/granny", "doctor"], plainBundle))
        #expect(inside([:], ["granny"], URL(fileURLWithPath: "/tmp/granny-unit/Granny.app", isDirectory: true)))
        #expect(inside([:], ["/tmp/granny-unit/Granny.app/Contents/MacOS/granny"], plainBundle))
        #expect(inside(["GRANNY_IN_PERMISSION_HOST": "1"], ["granny"], plainBundle))
        #expect(!inside(["GRANNY_IN_PERMISSION_HOST": "0"], ["granny"], plainBundle))
    }

    @Test("Context resolves the installed bundle from GRANNY_APP_BUNDLE, then the home Applications folder")
    func contextResolvesInstalledBundle() throws {
        let home = try Fixture.makeTempRoot("home")
        defer { try? FileManager.default.removeItem(at: home) }
        let homeApp = home.appendingPathComponent("Applications/Granny.app", isDirectory: true)
        let systemApp = URL(fileURLWithPath: "/Applications/Granny.app", isDirectory: true)
        func resolved(_ environment: [String: String]) -> String? {
            PermissionHostContext.current(
                environment: environment,
                arguments: ["granny"],
                bundleURL: home,
                homeDirectoryURL: home
            ).installedAppBundleURL?.standardizedFileURL.path
        }

        #expect(resolved(["GRANNY_APP_BUNDLE": "/tmp/granny-unit/Custom.app"]) == "/tmp/granny-unit/Custom.app")

        if !FileManager.default.fileExists(atPath: systemApp.path) {
            #expect(resolved([:]) == homeApp.standardizedFileURL.path)
        }

        try FileManager.default.createDirectory(at: homeApp, withIntermediateDirectories: true)
        #expect(resolved([:]) == homeApp.standardizedFileURL.path)
    }
}

private enum Fixture {
    static func makeTempRoot(_ label: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("granny-unit-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
