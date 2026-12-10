import Foundation
import SmithCore
import SmithTestSupport
import Testing

extension CobblePhotosSuite {
    @Suite("Photos scoring child lifetime")
    struct PhotosScoreStreamChildTests {
        @Test(arguments: ["exit", "grace", "timeout"])
        func checksTheChildAfterItsLastBatch(behavior: String) async throws {
            let home = URL(fileURLWithPath: "/tmp/score-\(UUID().uuidString.prefix(8))")
            let files = FileManager.default
            try files.createDirectory(at: home, withIntermediateDirectories: true)
            defer { try? files.removeItem(at: home) }
            let executable = home.appendingPathComponent("cobble")
            try files.copyItem(at: TestCLI.executable(), to: executable)
            let runtime = home.appendingPathComponent("cobble-ml")
            let script = """
            #!/bin/sh
            if [ "$1" = status ]; then
                echo '{"version":"1","commit":"fixture","traits":[],"cachedModels":[]}'
                exit 0
            fi
            read -r request || exit 1
            if [ "$SCORE_CHILD_TEST" = timeout ]; then exec /bin/sleep 180; fi
            echo '{"results":[]}'
            if [ "$SCORE_CHILD_TEST" = grace ]; then exec /bin/sleep 180; fi
            exit 7
            """
            try script.write(to: runtime, atomically: true, encoding: .utf8)
            try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: runtime.path)
            var environment = ProcessInfo.processInfo.environment
            environment.merge(["HOME": home.path, "COBBLE_BUILD_COMMIT": "fixture", "SCORE_CHILD_TEST": behavior,
                               "COBBLE_APP_BUNDLE": home.appendingPathComponent("absent.app").path]) { _, new in new }
            let host = PermissionHostServer(paths: .default(environment: environment), buildCommit: "fixture") { _, _ in
                PermissionHostOneShotResult(exitCode: 0, stdout: Data(#"{"results":[]}"#.utf8))
            }
            try host.start()
            let result: TestProcessOutput
            do {
                result = try await TestProcess.run(
                    executable: executable, arguments: ["photos", "score", "--ids", "sample", "--labels", "receipt"],
                    environment: environment, timeout: .seconds(140)
                )
            } catch {
                await host.stop()
                throw error
            }
            await host.stop()
            #expect(result.exitCode == (behavior == "grace" ? 0 : 5))
            if behavior != "grace" {
                #expect(result.stdout.contains(behavior == "timeout" ? "ml_runtime_timeout" : "ml_runtime_failed"))
            }
        }
    }
}
