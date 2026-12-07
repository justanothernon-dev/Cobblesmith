import Foundation
import SmithTestSupport
import Testing

@Suite("Cobble Dynamic Framework Linkage Boundary")
struct BinaryFrameworkLinkageTests {
    @Test("Built cobble binary neither links CoreML/Metal dylibs nor imports undefined ML symbols")
    func cobbleDoesNotDynamicallyLinkCoreMLOrMetal() async throws {
        let cobbleBinary = try await TestCLI.buildIfMissing()
        let otoolRun = try await TestProcess.run(
            executable: URL(fileURLWithPath: "/usr/bin/otool"),
            arguments: ["-L", cobbleBinary.path],
            standardInput: .nullDevice
        )
        #expect(otoolRun.exitCode == 0)
        #expect(!otoolRun.stdout.contains("CoreML.framework"))
        #expect(!otoolRun.stdout.contains("Metal.framework"))

        let nmUndefRun = try await TestProcess.run(
            executable: URL(fileURLWithPath: "/usr/bin/nm"),
            arguments: ["-u", cobbleBinary.path],
            standardInput: .nullDevice
        )
        #expect(nmUndefRun.exitCode == 0)
        for forbidden in ["FluidAudio", "MLModel", "NIOCore", "NIOPosix", "Hummingbird"] {
            #expect(!nmUndefRun.stdout.contains(forbidden), "Unexpected undefined symbol containing \(forbidden)")
        }
    }
}
