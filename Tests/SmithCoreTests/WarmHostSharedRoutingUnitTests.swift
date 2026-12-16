import SmithTestSupport
import Foundation
import SmithCore
import Testing

struct WarmHostSharedRoutingUnitTests {
    @Test func cliSendsPermissionedCommandsAndCallerContextToTheWarmSocket() async throws {
        let executable = try TestCLI.executable()
        let home = try HostTestFixture.makeShortDir(prefix: "route")
        defer { try? FileManager.default.removeItem(at: home) }
        let cwd = FileManager.default.currentDirectoryPath
        let paths = PermissionHostPaths.default(environment: ["HOME": home.path])
        let server = PermissionHostServer(paths: paths) { request, context in
            #expect(request.lane == .concurrent)
            #expect(context.callerCwd == cwd)
            #expect(!context.callerInteractiveTTY)
            return .init(exitCode: 0, stdout: try JSONEncoder().encode(request.arguments))
        }
        try server.start()
        do {
            for args in [
                ["doctor"], ["contacts", "list", "--query", "Fixture"], ["calendar", "calendars"],
                ["memos", "export", "fixture-id", "--out", "audio.m4a"],
                ["transcribe", "--engine", "apple", "--memo", "fixture-id", "--out-dir", "transcripts"]
            ] {
                let reply = try await TestCLI.run(executable, args, home: home.path)
                #expect(reply.exitCode == 0)
                #expect(try JSONDecoder().decode([String].self, from: Data(reply.stdout.utf8)) == args)
            }

            let denied = try await TestCLI.run(
                executable, ["authorize"], home: home.path
            )
            #expect(denied.exitCode == SmithExitCode.permissionOrGuardBlocked.rawValue)
            #expect(denied.stdout.contains("interactive_tty_required"))
        } catch {
            await server.stop()
            throw error
        }
        await server.stop()
    }
}
