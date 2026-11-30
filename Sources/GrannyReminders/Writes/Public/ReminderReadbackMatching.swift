import Foundation
import GrannyCore

/// Pure post-save readback comparisons shared by the EventKit store, kept free of EventKit objects.
enum ReminderReadbackMatching {
    static func alarm(_ expected: ReminderAlarmRecord, actual: ReminderAlarmRecord) -> Bool {
        guard expected.kind == actual.kind else { return false }
        switch expected.kind {
        case "relative":
            return expected.relativeOffsetSeconds == actual.relativeOffsetSeconds
        case "location":
            return expected.proximity == actual.proximity
                && abs((expected.latitude ?? 0) - (actual.latitude ?? 0)) < 0.0001
                && abs((expected.longitude ?? 0) - (actual.longitude ?? 0)) < 0.0001
                && geofenceDetailsMatch(expected, actual: actual)
        default:
            return expected.absoluteDate == actual.absoluteDate
        }
    }

    /// A requested radius or title must come back; an unrequested one is left to the store's default.
    private static func geofenceDetailsMatch(_ expected: ReminderAlarmRecord, actual: ReminderAlarmRecord) -> Bool {
        if let radius = expected.radiusMeters {
            guard let saved = actual.radiusMeters, abs(saved - radius) < 1 else { return false }
        }
        if let title = expected.locationTitle, actual.locationTitle != title { return false }
        return true
    }

    /// Compares a requested list color with the saved one, allowing color-space rounding of two steps per channel.
    static func listColor(requested: String?, savedHex: String?) -> Bool {
        guard let requested,
              let wanted = channels(EventKitReminderMapping.colorHex(EventKitReminderMapping.color(named: requested)))
        else { return true }
        guard let saved = channels(savedHex) else { return false }
        return zip(wanted, saved).allSatisfy { abs($0 - $1) <= 2 }
    }

    private static func channels(_ hex: String?) -> [Int]? {
        guard let hex, hex.hasPrefix("#"), hex.count == 7, let value = Int(hex.dropFirst(), radix: 16) else {
            return nil
        }
        return [16, 8, 0].map { (value >> $0) & 0xFF }
    }

    /// Returns why a deletion is still in doubt, or nil when the post-delete lookup proves the target is gone.
    /// Only the store's own not-found error is proof; any other lookup failure leaves the outcome unknown.
    static func deletionDoubt(notFoundCode: String, lookup: () throws -> Void) -> String? {
        do {
            try lookup()
            return "remained present after deletion"
        } catch let error as GrannyError where error.code == notFoundCode {
            return nil
        } catch {
            return "could not be confirmed deleted on readback"
        }
    }
}
