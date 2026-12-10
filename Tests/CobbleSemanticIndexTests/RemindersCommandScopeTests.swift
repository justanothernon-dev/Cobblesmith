@testable import cobble
import CobbleReminders
import SmithCore
import Testing

struct RemindersCommandScopeTests {
    @Test func recentlyDeletedTakesConcurrentHostRouteAndRestoreTakesWriteLane() throws {
        let deletedRoute = try CommandRoutingPolicy.hostRoute(Cobble.parseAsRoot(["reminders", "deleted"]))
        #expect(deletedRoute.domain?.id == "reminders")
        #expect(deletedRoute.lane(.default).isSerializedWrite == false)

        let restore = ["reminders", "restore", "AAAAAAAA-0000-4000-8000-000000000001", "--to-list", "Studio Ops"]
        let restoreRoute = try CommandRoutingPolicy.hostRoute(Cobble.parseAsRoot(restore))
        #expect(restoreRoute.domain?.id == "reminders")
        #expect(restoreRoute.lane(.default).isSerializedWrite == true)
    }
}
