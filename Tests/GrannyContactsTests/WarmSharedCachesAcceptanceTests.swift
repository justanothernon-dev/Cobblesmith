import Foundation
import GrannyContacts
import GrannyCore
import Testing

@Suite("Warm Shared Contacts Cache Acceptance")
struct WarmSharedCachesAcceptanceTests {
    @Test("Shared ContactResolver preserves phone and email labels and serves Contacts and Handle reads in one scan")
    func sharedCatalogPreservesLabelsAndSharesSingleEnumeration() throws {
        let store = FixtureContactStore(status: .granted, cards: [
            ContactCard(
                id: "card-1", displayName: "Jordan Rivera", givenName: "Jordan", familyName: "Rivera",
                labeledPhones: [
                    ContactLabeledPhone(label: "mobile", value: "(415) 555-0190"),
                    ContactLabeledPhone(label: "work", value: "+1 415 555 0191")
                ],
                labeledEmails: [ContactLabeledEmail(label: "work", value: "jordan@example.invalid")]
            ),
            ContactCard(
                id: "card-2", displayName: "Jordan Duplicate", givenName: "Jordan", familyName: "Duplicate",
                labeledPhones: [ContactLabeledPhone(label: "home", value: "+14155550190")]
            )
        ])

        let resolver = ContactResolver(store: store)
        let service = ContactsService(repository: LiveContactsRepository(contactResolver: resolver),
                                      contactResolver: resolver)

        let cards = try resolver.allCards()
        let first = try #require(cards.first(where: { $0.id == "card-1" }))
        #expect(cards.count == 2 && first.labeledPhones.map(\.label) == ["mobile", "work"])
        #expect(first.labeledPhones.map(\.normalized) == ["+14155550190", "+14155550191"])
        #expect(first.labeledEmails.map(\.label) == ["work"])

        let found = try service.find(query: "Jordan")
        #expect(found.results.count == 2)
        #expect(found.results.first(where: { $0.id == "card-1" })?.phones.map(\.label) == ["mobile", "work"])
        #expect(try service.duplicates().results.first?.handle == "+14155550190")
        #expect(try resolver.resolveHandle("+14155550191").contact?.id == "card-1")
        #expect(store.enumerateCallCount == 1)

        store.updateCards([
            ContactCard(
                id: "card-3", displayName: "Taylor Updated", givenName: "Taylor", familyName: "Updated",
                labeledPhones: [ContactLabeledPhone(label: "mobile", value: "+14155550192")]
            )
        ], notify: true)

        #expect(try service.find(query: "Taylor").results.map(\.id) == ["card-3"])
        #expect(try resolver.resolveHandle("+14155550192").contact?.displayName == "Taylor Updated")
        #expect(store.enumerateCallCount == 2)

        resolver.invalidate()
        _ = try resolver.allCards()
        #expect(store.enumerateCallCount == 3)
    }

    @Test("Contacts writes invalidate the shared ContactResolver synchronously while dry-run leaves cache warm")
    func contactsWritesInvalidateSharedResolverSynchronously() throws {
        let store = FixtureContactStore(status: .granted, cards: [
            ContactCard(
                id: "card-existing",
                displayName: "Morgan Lee",
                givenName: "Morgan",
                familyName: "Lee",
                labeledPhones: [ContactLabeledPhone(label: "mobile", value: "+14155550181")]
            )
        ])
        let resolver = ContactResolver(store: store)
        let repo = FixtureContactsRepository(status: .granted, cards: [
            ContactsFullCard(
                id: "card-existing",
                displayName: "Morgan Lee",
                givenName: "Morgan",
                familyName: "Lee",
                phones: [ContactsLabeledPhone(label: "mobile", value: "+14155550181", normalized: "+14155550181")]
            )
        ])
        let service = ContactsService(repository: repo, contactResolver: resolver)

        _ = try resolver.allCards()
        #expect(store.enumerateCallCount == 1)

        _ = try service.create(ContactsCreateRequest(givenName: "Preview", familyName: "Only", dryRun: true))
        _ = try resolver.allCards()
        #expect(store.enumerateCallCount == 1)

        let created = try service.create(ContactsCreateRequest(givenName: "Casey", familyName: "New"))
        let createdID = try #require(created.results.first?.id)
        _ = try resolver.allCards()
        #expect(store.enumerateCallCount == 2)

        _ = try service.update(ContactsUpdateRequest(id: createdID, nickname: "Case"))
        _ = try resolver.allCards()
        #expect(store.enumerateCallCount == 3)

        _ = try service.delete(id: createdID)
        _ = try resolver.allCards()
        #expect(store.enumerateCallCount == 4)
    }

    @Test("Warm host serves doctor over socket while non-TTY authorize, --direct, and zero-permission bypass host")
    func warmHostRoutingAndDirectOrZeroPermissionBypass() async throws {
        let binaryURL = try WarmContactsCLI.executable()
        let tempHome = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("gwc-\(UUID().uuidString.prefix(6))", isDirectory: true)
        try FileManager.default.createDirectory(at: tempHome, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempHome) }

        let socketURL = PermissionHostPaths.default(environment: ["HOME": tempHome.path]).socketURL

        let auth = try WarmContactsCLI.run(binaryURL, args: ["authorize"], home: tempHome.path)
        #expect(auth.exitCode == GrannyExitCode.permissionOrGuardBlocked.rawValue)
        #expect(auth.stdout.contains("interactive_tty_required"))
        #expect(!FileManager.default.fileExists(atPath: socketURL.path))

        let directDoctor = try WarmContactsCLI.run(binaryURL, args: ["doctor", "--direct"], home: tempHome.path)
        #expect(directDoctor.exitCode == 0)
        #expect(directDoctor.stdout.contains(#""executionMode":"direct""#))
        #expect(!FileManager.default.fileExists(atPath: socketURL.path))

        let version = try WarmContactsCLI.run(binaryURL, args: ["--version"], home: tempHome.path)
        #expect(version.exitCode == 0 && !FileManager.default.fileExists(atPath: socketURL.path))

        let host = Process()
        host.executableURL = binaryURL
        host.arguments = ["serve-host"]
        host.environment = ProcessInfo.processInfo.environment.merging(["HOME": tempHome.path]) { _, new in new }
        host.standardOutput = FileHandle.nullDevice
        host.standardError = FileHandle.nullDevice
        try host.run()
        defer { if host.isRunning { host.terminate() } }

        let client = PermissionHostClient(paths: PermissionHostPaths.default(environment: ["HOME": tempHome.path]))
        let deadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < deadline, (try? client.isListening()) != true {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(try client.isListening())

        let doctorOverSocket = try await client.sendOneShot(PermissionHostWireRequest(
            kind: .oneShot, lane: .concurrent, buildCommit: GrannyCore.buildCommit,
            callerCwd: tempHome.path, callerInteractiveTTY: false, arguments: ["doctor"]
        ))
        let stdout = String(data: doctorOverSocket.stdout, encoding: .utf8) ?? ""
        #expect(doctorOverSocket.exitCode == 0)
        #expect(stdout.contains(#""command":"doctor""#))
        #expect(stdout.contains(#""executionMode":"permission_host""#))

        _ = try await client.stopHostAsync()
    }
}

private enum WarmContactsCLI {
    static func executable() throws -> URL {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        for path in [".build/arm64-apple-macosx/debug/granny", ".build/debug/granny"] {
            let binary = root.appendingPathComponent(path)
            if FileManager.default.isExecutableFile(atPath: binary.path) { return binary }
        }
        throw GrannyError(code: "binary_not_found", message: "Built granny executable not found.")
    }

    static func run(_ executable: URL, args: [String], home: String) throws -> (exitCode: Int32, stdout: String) {
        let process = Process()
        process.executableURL = executable
        process.arguments = args
        process.environment = ProcessInfo.processInfo.environment.merging(["HOME": home]) { _, new in new }
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(data: data, encoding: .utf8) ?? "")
    }
}
