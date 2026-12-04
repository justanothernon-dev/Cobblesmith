import Foundation
import SmithCore
@testable import CobblePhotos
import Testing

private struct FakeSpotlightRunner: SubprocessRunner {
    let outcome: Result<SubprocessResult, SubprocessFailure>

    func run(_ invocation: SubprocessInvocation) async throws -> SubprocessResult {
        #expect(invocation.executablePath == "/usr/bin/mdfind")
        #expect(invocation.timeout == .seconds(5))
        return try outcome.get()
    }
}

extension CobblePhotosSuite.PhotosHardeningUnitTests {
    private func discovery(_ outcome: Result<SubprocessResult, SubprocessFailure>) throws -> PhotosLibraryDiscovery {
        let home = try Stage2WritesSupport.makeTempDir(prefix: "spotlight")
        return PhotosLibraryDiscovery(
            config: PhotosDiscoveryConfig(homeDirectory: home),
            subprocessRunner: FakeSpotlightRunner(outcome: outcome)
        )
    }

    @Test func spotlightTimeoutReportsSpotlightUnavailable() throws {
        let discovery = try discovery(.failure(.timedOut(executablePath: "/usr/bin/mdfind", timeout: .seconds(5))))
        defer { try? FileManager.default.removeItem(at: discovery.config.homeDirectory) }
        let error = #expect(throws: SmithError.self) { _ = try discovery.discover(searchRoots: []) }
        #expect(error?.code == "spotlight_unavailable")
        #expect(error?.message == "Spotlight search timed out.")
        #expect(error?.exitCode == .runtimeOrUncertainFailure)
    }

    @Test func spotlightLaunchFailureAndNonZeroExitReportSpotlightUnavailable() throws {
        let outcomes: [Result<SubprocessResult, SubprocessFailure>] = [
            .failure(.launchFailed(executablePath: "/usr/bin/mdfind", message: "missing")),
            .success(SubprocessResult(exitCode: 1, stderr: Data("index disabled".utf8)))
        ]
        for outcome in outcomes {
            let discovery = try discovery(outcome)
            defer { try? FileManager.default.removeItem(at: discovery.config.homeDirectory) }
            let error = #expect(throws: SmithError.self) { _ = try discovery.discover(searchRoots: []) }
            #expect(error?.code == "spotlight_unavailable")
            #expect(error?.message == "Spotlight could not search for Photo Libraries.")
            #expect(error?.exitCode == .runtimeOrUncertainFailure)
        }
    }

    @Test func spotlightResultsBecomeLibraryCandidates() throws {
        let listed = "/Volumes/Archive/Trips.photoslibrary\0/Volumes/Archive/notes.txt\0"
        let discovery = try discovery(.success(SubprocessResult(exitCode: 0, stdout: Data(listed.utf8))))
        defer { try? FileManager.default.removeItem(at: discovery.config.homeDirectory) }
        let libraries = try discovery.discover(searchRoots: [])
        #expect(libraries.map(\.name) == ["Trips"])
        #expect(libraries.first?.sources == ["spotlight"])
        #expect(libraries.first?.exists == false)
    }
}
