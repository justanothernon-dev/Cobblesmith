@testable import cobble
import CobbleReminders
import SmithCore
import Testing

struct RemindersCommandScopeTests {
    @Test func recentlyDeletedTakesReadScopeAndConcurrentHostRoute() throws {
        let registry = DomainRegistry(descriptors: [CobbleRemindersDomain.descriptor])
        let deleted = ["reminders", "deleted"]
        let read = try #require(CommandScope.accessRequest(deleted, registry: registry))
        #expect(read.domainId == "reminders" && read.requiredLevel == "r")
        let route = try CommandScope.hostRoute(Cobble.parseAsRoot(deleted), deleted)
        #expect(route.lane(.default).isSerializedWrite == false)

        let restore = ["reminders", "restore", "AAAAAAAA-0000-4000-8000-000000000001", "--to-list", "Studio Ops"]
        let write = try #require(CommandScope.accessRequest(restore, registry: registry))
        #expect(write.domainId == "reminders" && write.requiredLevel == "rw")
    }
}
