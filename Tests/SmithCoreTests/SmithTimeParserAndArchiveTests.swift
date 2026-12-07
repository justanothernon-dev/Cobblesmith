import Foundation
import SmithCore
import Testing

@Suite("SmithTimeParser and SmithPropertyArchive Unit Tests")
struct SmithTimeParserAndArchiveTests {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func makeUTCReferenceCalendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: -5 * 3600) ?? .gmt
        return calendar
    }

    @Test("S-06: SmithTimeParser parses relative, calendar-day, and ISO-8601 inputs and expands date-only upper bounds")
    func timeParserLowerAndUpperBounds() throws {
        let calendar = makeUTCReferenceCalendar()
        let formatter = ISO8601DateFormatter()
        let now = try #require(formatter.date(from: "2026-12-07T15:00:00-05:00"))

        let relative = try SmithTimeParser.parse("2h", now: now, calendar: calendar)
        #expect(relative == now.addingTimeInterval(-7_200))

        let todayStart = try SmithTimeParser.parse("today", now: now, calendar: calendar)
        #expect(todayStart == calendar.startOfDay(for: now))

        let dateLower = try SmithTimeParser.parse("2026-12-01", now: now, calendar: calendar)
        let dateUpper = try SmithTimeParser.parseUpperBound("2026-12-01", now: now, calendar: calendar)
        let expectedNextDay = try #require(calendar.date(byAdding: .day, value: 1, to: dateLower))
        #expect(dateUpper == expectedNextDay)

        let todayUpper = try SmithTimeParser.parseUpperBound("today", now: now, calendar: calendar)
        let expectedTomorrow = try #require(calendar.date(byAdding: .day, value: 1, to: todayStart))
        #expect(todayUpper == expectedTomorrow)

        let exactISO = "2026-12-01T14:30:00Z"
        let parsedISO = try SmithTimeParser.parse(exactISO, now: now, calendar: calendar)
        let upperISO = try SmithTimeParser.parseUpperBound(exactISO, now: now, calendar: calendar)
        #expect(parsedISO == upperISO)

        do {
            _ = try SmithTimeParser.parse("not-a-timestamp", now: now, calendar: calendar)
            Issue.record("Expected usage_error on invalid timestamp")
        } catch let error as SmithError {
            #expect(error.code == "usage_error")
            #expect(error.exitCode == .usageError)
        }
    }

    @Test("S-10: SmithPropertyArchive resolves NSKeyedArchiver graphs with shared DAG nodes and migrates Reminders")
    func propertyArchiveDAGResolutionAndRemindersMigration() throws {
        let dictToArchive: NSDictionary = [
            "transcriptionString": "Hello from shared archive",
            "ckSymbolicColorName": "blue",
            "payload": Data([0x01, 0x02, 0x03]),
            "tags": ["first", "first", "second"] as NSArray
        ]
        let validData = try NSKeyedArchiver.archivedData(withRootObject: dictToArchive, requiringSecureCoding: false)
        let archive = try SmithPropertyArchive(data: validData)
        #expect(archive.string(for: "transcriptionString") == "Hello from shared archive")
        #expect(archive.string(for: "ckSymbolicColorName") == "blue")
        #expect(archive.data(for: "payload") == Data([0x01, 0x02, 0x03]))
        #expect(archive.strings(for: "tags") == ["first", "first", "second"])

        let arrayToArchive: NSArray = ["segment-one", "segment-one", "segment-two"]
        let arrayData = try NSKeyedArchiver.archivedData(withRootObject: arrayToArchive, requiringSecureCoding: false)
        let decodedRoot = try SmithPropertyArchive.decodeRootObject(from: arrayData)
        let passesRootShape = decodedRoot is [Any] || decodedRoot is [String: Any]
        #expect(passesRootShape)

        let remindersMeta = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/CobbleReminders/Reads/RemindersSQLiteMetadata.swift"),
            encoding: .utf8
        )
        #expect(remindersMeta.contains("SmithPropertyArchive"))
        #expect(!remindersMeta.contains("CobbleArchiveUID"))
    }

    @Test("S-10: SmithPropertyArchive rejects cyclic and depth > 32 $objects graphs cleanly")
    func propertyArchiveRejectsCyclesAndExcessiveDepth() throws {
        let cyclicBinary = try makeBinaryArchiveFromXML(objectsBody: """
            <string>$null</string>
            <dict><key>next</key><dict><key>CF$UID</key><integer>2</integer></dict></dict>
            <dict><key>back</key><dict><key>CF$UID</key><integer>1</integer></dict></dict>
            """)
        do {
            _ = try SmithPropertyArchive.decodeRootObject(from: cyclicBinary)
            Issue.record("Expected cycleDetected error on cyclic $objects graph")
        } catch let error as SmithPropertyArchiveError {
            if case .cycleDetected = error {
                // Expected.
            } else {
                Issue.record("Expected cycleDetected, got \(error)")
            }
        }

        var objectEntries = ["<string>$null</string>"]
        for index in 1..<40 {
            objectEntries.append(
                "<dict><key>child</key><dict><key>CF$UID</key><integer>\(index + 1)</integer></dict></dict>"
            )
        }
        objectEntries.append("<dict><key>leaf</key><string>end</string></dict>")
        let deepBinary = try makeBinaryArchiveFromXML(objectsBody: objectEntries.joined(separator: "\n"))
        do {
            _ = try SmithPropertyArchive.decodeRootObject(from: deepBinary)
            Issue.record("Expected maxDepthExceeded error on 40-level $objects chain")
        } catch let error as SmithPropertyArchiveError {
            #expect(error == .maxDepthExceeded(limit: 32))
        }
    }

    private func makeBinaryArchiveFromXML(objectsBody: String) throws -> Data {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>$archiver</key><string>NSKeyedArchiver</string>
            <key>$objects</key><array>\(objectsBody)</array>
            <key>$top</key><dict><key>root</key><dict><key>CF$UID</key><integer>1</integer></dict></dict>
            <key>$version</key><integer>100000</integer>
        </dict>
        </plist>
        """
        let plist = try PropertyListSerialization.propertyList(from: Data(xml.utf8), format: nil)
        return try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
    }
}
