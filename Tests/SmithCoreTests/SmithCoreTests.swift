import Testing
@testable import SmithCore

@Test func versionIsSet() {
    #expect(!SmithCore.version.isEmpty)
}
