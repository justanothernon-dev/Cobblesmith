import Foundation
import GrannyCore
import Testing

@Suite("Permission Host config reload")
struct PermissionHostConfigReloadTests {
    @Test("Creation, invalid replacement and deletion affect only requests that see each revision")
    func configRevisions() async throws {
        let dir = try HostTestFixture.makeShortDir(prefix: "revisions")
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = HostTestFixture.paths(in: dir)
        let config = dir.appendingPathComponent("config.json")
        let host = PermissionHostServer(paths: paths, configURL: config, buildCommit: "fixture") { _, context in
            let seconds = context.config.resolvedHostIdleSeconds.map(String.init) ?? "never"
            return .init(exitCode: 0, stdout: Data(seconds.utf8))
        }
        try host.start()
        let client = PermissionHostClient(paths: paths, buildCommit: "fixture")
        let request = HostTestFixture.readRequest(commit: "fixture", cwd: dir.path)
        #expect(try await client.sendOneShot(request).stdout == Data("7200".utf8))
        try Data(#"{"hostIdleTimeout":"never"}"#.utf8).write(to: config, options: .atomic)
        #expect(try await client.sendOneShot(request).stdout == Data("never".utf8))
        try Data(#"{"hostIdleTimeout":"invalid"}"#.utf8).write(to: config, options: .atomic)
        let malformed = await #expect(throws: GrannyError.self) { try await client.sendOneShot(request) }
        #expect(malformed?.code == "invalid_config" && malformed?.exitCode == .usageError)

        try FileManager.default.removeItem(at: config)
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: false)
        let unreadable = await #expect(throws: GrannyError.self) { try await client.sendOneShot(request) }
        #expect(unreadable?.code == "invalid_config" && unreadable?.exitCode == .usageError)
        try FileManager.default.removeItem(at: config)
        #expect(try await client.sendOneShot(request).stdout == Data("7200".utf8))
        await host.stop()
    }

    @Test("A live idle-time change also takes effect when the triggering request has no registered handler")
    func idleAfterUnsupportedRequest() async throws {
        let dir = try HostTestFixture.makeShortDir(prefix: "rearm")
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = HostTestFixture.paths(in: dir)
        let config = dir.appendingPathComponent("config.json")
        let host = PermissionHostServer(paths: paths, configURL: config, buildCommit: "fixture") { _, _ in
            .init(exitCode: 0)
        }
        try host.start()
        try Data(#"{"hostIdleTimeout":"0s"}"#.utf8).write(to: config, options: .atomic)
        let client = PermissionHostClient(paths: paths, buildCommit: "fixture")
        let request = HostTestFixture.streamRequest(commit: "fixture", cwd: dir.path)
        let failure = await #expect(throws: GrannyError.self) { try await client.sendStreaming(request) { _ in } }
        #expect(failure?.code == "unsupported_stream")
        #expect(try await HostTestFixture.waitUntil(timeout: .seconds(1)) { (try? client.isListening()) == false })
        await host.stop()
    }
}
