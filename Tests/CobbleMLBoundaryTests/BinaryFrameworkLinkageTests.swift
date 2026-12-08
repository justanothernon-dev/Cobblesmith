import Foundation
import SmithTestSupport
import Testing

@Suite("Cobble Dynamic Framework Linkage Boundary")
struct BinaryFrameworkLinkageTests {
    @Test("Built cobble binary neither links CoreML/Metal dylibs nor imports undefined ML symbols")
    func cobbleDoesNotDynamicallyLinkCoreMLOrMetal() async throws {
        let cobbleBinary = try await TestCLI.buildIfMissing()
        let otoolRun = try await TestPackageInspection.shared.otoolLinks(for: cobbleBinary)
        #expect(otoolRun.exitCode == 0)
        #expect(!otoolRun.stdout.contains("CoreML.framework"))
        #expect(!otoolRun.stdout.contains("Metal.framework"))

        let nmUndefRun = try await TestPackageInspection.shared.nmOutput(flags: ["-u"], for: cobbleBinary)
        #expect(nmUndefRun.exitCode == 0)
        for forbidden in ["FluidAudio", "MLModel", "NIOCore", "NIOPosix", "Hummingbird"] {
            #expect(!nmUndefRun.stdout.contains(forbidden), "Unexpected undefined symbol containing \(forbidden)")
        }
    }
}
