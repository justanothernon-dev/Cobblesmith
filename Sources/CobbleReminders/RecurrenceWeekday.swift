import EventKit

/// A Gregorian weekday and optional ordinal, represented in JSON as an RFC 5545 BYDAY token.
struct RecurrenceWeekday {
    private static let codes = ["SU", "MO", "TU", "WE", "TH", "FR", "SA"]
    private static let names = [
        ["sun", "sunday"], ["mon", "monday"], ["tue", "tues", "tuesday"], ["wed", "wednesday"],
        ["thu", "thur", "thurs", "thursday"], ["fri", "friday"], ["sat", "saturday"]
    ]

    let day: Int
    let weekNumber: Int

    init?(day: Int, weekNumber: Int) {
        guard (1...Self.codes.count).contains(day), (-53...53).contains(weekNumber) else { return nil }
        self.day = day
        self.weekNumber = weekNumber
    }

    init?(token: String) {
        let text = token.lowercased()
        if let match = text.wholeMatch(of: /([+-]?[0-9]+)?([a-z]{2})/),
           let day = Self.codes.firstIndex(of: match.2.uppercased()) {
            let weekNumber: Int
            if let digits = match.1 {
                guard let parsed = Int(digits), parsed != 0 else { return nil }
                weekNumber = parsed
            } else {
                weekNumber = 0
            }
            self.init(day: day + 1, weekNumber: weekNumber)
        } else if let match = text.wholeMatch(of: /([+-]?[0-9]+):([a-z]+)/) {
            self.init(name: match.2, weekNumber: Int(match.1))
        } else if let match = text.wholeMatch(of: /([0-9]+)(?:st|nd|rd|th)?-([a-z]+)/) {
            self.init(name: match.2, weekNumber: Int(match.1))
        } else if text.hasPrefix("last-") {
            self.init(name: text.dropFirst("last-".count), weekNumber: -1)
        } else {
            guard let day = Self.day(named: text[...]) else { return nil }
            self.init(day: day, weekNumber: 0)
        }
    }

    private init?(name: Substring, weekNumber: Int?) {
        guard let day = Self.day(named: name), let weekNumber, weekNumber != 0 else { return nil }
        self.init(day: day, weekNumber: weekNumber)
    }

    private static func day(named name: Substring) -> Int? {
        names.firstIndex(where: { $0.contains(String(name)) }).map { $0 + 1 }
    }

    func isValid(in frequency: String) -> Bool {
        switch frequency {
        case "weekly": weekNumber == 0
        case "monthly": (-5...5).contains(weekNumber)
        case "yearly": true
        default: false
        }
    }

    func eventKitDay(in frequency: String) -> EKRecurrenceDayOfWeek? {
        guard isValid(in: frequency), let weekday = EKWeekday(rawValue: day) else { return nil }
        return EKRecurrenceDayOfWeek(dayOfTheWeek: weekday, weekNumber: weekNumber)
    }

    static func tokens(from rule: EKRecurrenceRule) -> [String] {
        (rule.daysOfTheWeek ?? []).compactMap {
            RecurrenceWeekday(day: $0.dayOfTheWeek.rawValue, weekNumber: $0.weekNumber)?.token
        }
    }

    var token: String {
        let code = Self.codes[day - 1]
        return weekNumber == 0 ? code : "\(weekNumber)\(code)"
    }
}
