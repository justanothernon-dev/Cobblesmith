import Foundation
import Testing

/// Opt-in round trips against real EventKit through the installed, signed `cobble` and its Permission Host.
/// Run with `COBBLE_LIVE_CALENDAR_TESTS=1 COBBLE_LIVE_CALENDAR_NAME=<writable test Calendar>`.
@Suite(
    "Calendar live EventKit",
    .serialized,
    .enabled(if: ProcessInfo.processInfo.environment["COBBLE_LIVE_CALENDAR_TESTS"] == "1"
        && ProcessInfo.processInfo.environment["COBBLE_LIVE_CALENDAR_NAME"]?.isEmpty == false)
)
struct CalendarLiveEventKitTests {
    private let calendarName = ProcessInfo.processInfo.environment["COBBLE_LIVE_CALENDAR_NAME"] ?? ""

    @Test("A multi-day all-day Event round-trips with one exclusive end")
    func allDayRoundTrip() throws {
        let title = "[TEST - all-day \(UUID().uuidString.prefix(8))]"
        defer { removeEvents(titled: title) }

        let created = try receipt([
            "create", "--title", title, "--calendar", calendarName, "--all-day",
            "--start", "2030-01-14", "--end", "2030-01-16"
        ])
        let end = try #require(created["end"] as? String)
        #expect(end.hasPrefix("2030-01-17T00:00:00"))
        let id = try #require(created["id"] as? String)
        #expect(try results(["get", id]).first?["end"] as? String == end)
        #expect(try events(titled: title).first?["end"] as? String == end)

        let updated = try receipt(["update", id, "--end", "2030-01-17"])
        let newEnd = try #require(updated["end"] as? String)
        #expect(newEnd.hasPrefix("2030-01-18T00:00:00"))
        #expect(try events(titled: title).first?["end"] as? String == newEnd)
    }

    @Test("--span this and --span future split a series, and each next read sees the saved state")
    func recurringSpans() throws {
        let title = "[TEST - series \(UUID().uuidString.prefix(8))]"
        defer { removeEvents(titled: title) }

        _ = try receipt([
            "create", "--title", title, "--calendar", calendarName, "--start", "2030-02-04T15:00:00Z",
            "--end", "2030-02-04T16:00:00Z", "--repeat", "weekly", "--repeat-count", "4"
        ])
        var series = try events(titled: title)
        try #require(series.count == 4)

        let second = try #require(series[1]["id"] as? String)
        _ = try receipt(["update", second, "--span", "this", "--title", "\(title) one"])
        series = try events(titled: title)
        #expect(series.compactMap { $0["title"] as? String } == [title, "\(title) one", title, title])

        let third = try #require(series[2]["id"] as? String)
        _ = try receipt(["update", third, "--span", "future", "--title", "\(title) later"])
        series = try events(titled: title)
        #expect(series.compactMap { $0["title"] as? String }
            == [title, "\(title) one", "\(title) later", "\(title) later"])
    }

    private func receipt(_ arguments: [String]) throws -> [String: Any] {
        try #require(try results(arguments).first)
    }

    private func events(titled title: String) throws -> [[String: Any]] {
        try results([
            "events", "--calendar", calendarName, "--from", "2030-01-01", "--to", "2030-04-01", "--all"
        ]).filter { ($0["title"] as? String)?.hasPrefix(title) == true }
    }

    /// Deletes one match at a time and re-reads, because a delete can change the IDs that remain.
    private func removeEvents(titled title: String) {
        do {
            for _ in 0..<10 {
                guard let id = try events(titled: title).first?["id"] as? String else { return }
                _ = try results(["delete", id, "--span", "future"])
            }
            Issue.record("Test Events remain; delete every Event titled \(title)")
        } catch {
            Issue.record("Cleanup failed; delete every Event titled \(title): \(error)")
        }
    }

    /// Synchronous so that `defer` can run cleanup.
    private func results(_ arguments: [String]) throws -> [[String: Any]] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["cobble", "calendar"] + arguments
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0, "\(String(bytes: data, encoding: .utf8) ?? "")")
        let root = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try #require(root["results"] as? [[String: Any]])
    }
}
