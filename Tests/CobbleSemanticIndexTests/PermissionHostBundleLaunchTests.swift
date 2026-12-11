import Testing
@testable import cobble

@Suite("Permission Host app-bundle launch argument resolution")
struct PermissionHostBundleLaunchTests {
    @Test("Zero-argument and LaunchServices -psn launches inside Cobblesmith.app default to serve-host")
    func insideBundleEmptyOrPsnDefaultsToServeHost() throws {
        let emptyResolved = Cobble.resolvedLaunchArguments([], insidePermissionHost: true)
        #expect(emptyResolved == ["serve-host"])
        let parsedEmpty = try Cobble.parseAsRoot(emptyResolved)
        #expect(parsedEmpty is ServePermissionHost)

        let psnResolved = Cobble.resolvedLaunchArguments(["-psn_0_123456"], insidePermissionHost: true)
        #expect(psnResolved == ["serve-host"])
        let parsedPsn = try Cobble.parseAsRoot(psnResolved)
        #expect(parsedPsn is ServePermissionHost)
    }

    @Test("Explicit arguments inside Cobblesmith.app and zero arguments outside the bundle stay untouched")
    func explicitAndOutsideBundleArgumentsPreserved() {
        #expect(Cobble.resolvedLaunchArguments(["doctor"], insidePermissionHost: true) == ["doctor"])
        #expect(Cobble.resolvedLaunchArguments(["-psn_0_99", "doctor"], insidePermissionHost: true) == ["doctor"])
        #expect(Cobble.resolvedLaunchArguments([], insidePermissionHost: false).isEmpty)
        #expect(Cobble.resolvedLaunchArguments(["--help"], insidePermissionHost: false) == ["--help"])
    }
}
