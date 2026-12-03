import Darwin
import Foundation
import SmithCore
import Synchronization
import Testing

private struct RejectingPeerVerifier: PeerCodeVerifier {
    let reason: String

    func verifyPeer(socketDescriptor: Int32) throws -> PeerAuditIdentity {
        throw PeerVerificationError.untrustedPeer(reason: reason)
    }
}

private final class Gate: Sendable {
    private let state = Mutex<(opened: Bool, continuations: [CheckedContinuation<Void, Never>])>((false, []))

    func wait() async {
        await withCheckedContinuation { continuation in
            let resumeNow = state.withLock { box -> Bool in
                if box.opened { return true }
                box.continuations.append(continuation)
                return false
            }
            if resumeNow { continuation.resume() }
        }
    }

    func open() {
        let pending = state.withLock { box -> [CheckedContinuation<Void, Never>] in
            box.opened = true
            let list = box.continuations
            box.continuations.removeAll()
            return list
        }
        for continuation in pending {
            continuation.resume()
        }
    }
}

private final class OrderLog: Sendable {
    private let state = Mutex<[String]>([])

    func append(_ entry: String) {
        state.withLock { $0.append(entry) }
    }

    var values: [String] {
        state.withLock { $0 }
    }
}

@Suite("Permission Host Per-Domain Write Lanes and Peer Verification Acceptance")
struct HostWriteLanesAndPeerAcceptanceTests {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    @Test("Cross-domain writes execute concurrently while same-domain writes serialize with per-lane busy timeouts")
    func crossDomainConcurrentAndSameDomainSerializedWriteLanes() async throws {
        let home = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("cbl-lanes-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let paths = PermissionHostPaths.default(environment: ["HOME": home.path])
        let photosStarted = Gate()
        let messagesEnteredWhilePhotosActive = Gate()
        let holdMessages1 = Gate()
        let messages1Started = Gate()
        let orderLog = OrderLog()

        let server = PermissionHostServer(
            paths: paths,
            buildCommit: "lane-v2",
            busyWaitMilliseconds: 220,
            oneShotHandler: { request, _ in
                let tag = request.arguments.first ?? ""
                switch tag {
                case "photos-write":
                    photosStarted.open()
                    await messagesEnteredWhilePhotosActive.wait()
                case "messages-parallel":
                    messagesEnteredWhilePhotosActive.open()
                case "msg-1":
                    orderLog.append("msg-1-start")
                    messages1Started.open()
                    await holdMessages1.wait()
                    orderLog.append("msg-1-end")
                case "msg-2":
                    orderLog.append("msg-2-start")
                default:
                    orderLog.append(tag)
                }
                return PermissionHostOneShotResult(exitCode: 0, stdout: Data(tag.utf8))
            }
        )
        try server.start()
        defer { Task { await server.stop() } }

        let client = PermissionHostClient(paths: paths, buildCommit: "lane-v2")
        try await verifyCrossDomainConcurrency(client: client, photosStarted: photosStarted, cwd: home.path)
        try await verifySameDomainSerialization(
            client: client,
            messages1Started: messages1Started,
            holdMessages1: holdMessages1,
            orderLog: orderLog,
            cwd: home.path
        )
    }

    private func verifyCrossDomainConcurrency(
        client: PermissionHostClient,
        photosStarted: Gate,
        cwd: String
    ) async throws {
        async let photosRes = client.sendOneShot(PermissionHostWireRequest(
            kind: .oneShot,
            lane: .serializedWrite(domain: "photos"),
            buildCommit: "lane-v2",
            callerCwd: cwd,
            callerInteractiveTTY: false,
            arguments: ["photos-write"]
        ))
        await photosStarted.wait()
        let messagesRes = try await client.sendOneShot(PermissionHostWireRequest(
            kind: .oneShot,
            lane: .serializedWrite(domain: "messages"),
            buildCommit: "lane-v2",
            callerCwd: cwd,
            callerInteractiveTTY: false,
            arguments: ["messages-parallel"]
        ))
        let settledPhotos = try await photosRes
        #expect(messagesRes.exitCode == 0 && settledPhotos.exitCode == 0)
    }

    private func verifySameDomainSerialization(
        client: PermissionHostClient,
        messages1Started: Gate,
        holdMessages1: Gate,
        orderLog: OrderLog,
        cwd: String
    ) async throws {
        async let msg1 = client.sendOneShot(PermissionHostWireRequest(
            kind: .oneShot,
            lane: .serializedWrite(domain: "messages"),
            buildCommit: "lane-v2",
            callerCwd: cwd,
            callerInteractiveTTY: false,
            arguments: ["msg-1"]
        ))
        await messages1Started.wait()

        let readWhileWriting = try await client.sendOneShot(PermissionHostWireRequest(
            kind: .oneShot,
            lane: .concurrent,
            buildCommit: "lane-v2",
            callerCwd: cwd,
            callerInteractiveTTY: false,
            arguments: ["concurrent-read"]
        ))
        #expect(readWhileWriting.exitCode == 0)

        async let msg2 = client.sendOneShot(PermissionHostWireRequest(
            kind: .oneShot,
            lane: .serializedWrite(domain: "messages"),
            buildCommit: "lane-v2",
            callerCwd: cwd,
            callerInteractiveTTY: false,
            arguments: ["msg-2"]
        ))
        try await Task.sleep(for: .milliseconds(50))
        #expect(!orderLog.values.contains("msg-2-start"))
        holdMessages1.open()

        let out1 = try await msg1
        let out2 = try await msg2
        #expect(out1.exitCode == 0 && out2.exitCode == 0)
        let recorded = orderLog.values
        let endIdx = recorded.firstIndex(of: "msg-1-end") ?? -1
        let startIdx = recorded.firstIndex(of: "msg-2-start") ?? -1
        #expect(endIdx >= 0 && startIdx > endIdx)
    }

    @Test("Listener and client enforce PeerCodeVerifier via LOCAL_PEERTOKEN before exchanging request payloads")
    func listenerAndClientEnforcePeerCodeVerification() async throws {
        var pair: [Int32] = [0, 0]
        #expect(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0)
        defer {
            close(pair[0])
            close(pair[1])
        }
        let identity = try LivePeerCodeVerifier().verifyPeer(socketDescriptor: pair[0])
        #expect(identity.auditTokenData.count == MemoryLayout<audit_token_t>.size)
        #expect(identity.pid == getpid())

        try await assertServerRejectsUntrustedPeer()
        try await assertClientRejectsUntrustedHost()
    }

    private func assertServerRejectsUntrustedPeer() async throws {
        let home = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("cbl-peer-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let paths = PermissionHostPaths.default(environment: ["HOME": home.path])

        let handlerCalls = Mutex(0)
        let rejectingServer = PermissionHostServer(
            paths: paths,
            buildCommit: "peer-v2",
            peerVerifier: RejectingPeerVerifier(reason: "unsigned_peer"),
            oneShotHandler: { _, _ in
                handlerCalls.withLock { $0 += 1 }
                return PermissionHostOneShotResult(exitCode: 0)
            }
        )
        try rejectingServer.start()
        let normalClient = PermissionHostClient(paths: paths, buildCommit: "peer-v2")
        let req = PermissionHostWireRequest(
            kind: .oneShot,
            lane: .concurrent,
            buildCommit: "peer-v2",
            callerCwd: home.path,
            callerInteractiveTTY: false,
            arguments: ["doctor"]
        )
        await #expect(throws: (any Error).self) {
            _ = try await normalClient.sendOneShot(req)
        }
        #expect(handlerCalls.withLock { $0 } == 0)
        await rejectingServer.stop()
    }

    private func assertClientRejectsUntrustedHost() async throws {
        let home = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("cbl-peer2-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let paths = PermissionHostPaths.default(environment: ["HOME": home.path])
        let handlerCalls = Mutex(0)
        let acceptingServer = PermissionHostServer(
            paths: paths,
            buildCommit: "peer-v2",
            oneShotHandler: { _, _ in
                handlerCalls.withLock { $0 += 1 }
                return PermissionHostOneShotResult(exitCode: 0)
            }
        )
        try acceptingServer.start()
        defer { Task { await acceptingServer.stop() } }

        let req = PermissionHostWireRequest(
            kind: .oneShot,
            lane: .concurrent,
            buildCommit: "peer-v2",
            callerCwd: home.path,
            callerInteractiveTTY: false,
            arguments: ["doctor"]
        )
        let rejectingClient = PermissionHostClient(
            paths: paths,
            buildCommit: "peer-v2",
            peerVerifier: RejectingPeerVerifier(reason: "wrong_host_signature")
        )
        do {
            _ = try await rejectingClient.sendOneShot(req)
            Issue.record("Expected client to reject untrusted Permission Host listener")
        } catch let error as SmithError {
            #expect(error.code == "untrusted_permission_host")
        }
        #expect(handlerCalls.withLock { $0 } == 0)
    }

    @Test("ServePermissionHost builds server neutrally from DomainRegistry rather than MessagesHostWiring.makeServer")
    func neutralPermissionHostStartupAndWriteLaneDescriptors() throws {
        let cobbleSource = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/cobble/Cobble.swift"),
            encoding: .utf8
        )
        #expect(!cobbleSource.contains("messages.makeServer"))
    }
}
