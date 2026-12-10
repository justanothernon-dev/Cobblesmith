import Foundation

// Official list emblems collected by remctl (MIT License).
// Copyright (c) 2026 RemCTL contributors.
enum ReminderAppearanceCatalog {
    /// Symbolic list colors `ReminderKit` accepts besides a `#RRGGBB` hex value.
    static let colors: Set<String> = [
        "red", "orange", "yellow", "green", "blue", "purple", "brown", "gray", "cyan", "teal"
    ]

    static let emblems: Set<String> = [
        "default", "bookmarks1", "bookmarks2", "celebration1",
        "celebration2", "education1", "education2", "education3",
        "education4", "education5", "finance1", "finance2",
        "finance3", "fitness", "sport1", "sport2",
        "food", "wine", "health1", "health2",
        "lifestyle1", "location1", "location2", "location3",
        "vacation", "media1", "media2", "media3",
        "media4", "media5", "nature1", "nature2",
        "people1", "people2", "people3", "pet1",
        "pet2", "pet3", "shopping1", "shopping2",
        "shopping3", "shopping4", "sport3", "sport4",
        "sport5", "sport6", "lifestyle2", "transport1",
        "transport2", "transport3", "transport4", "weather1",
        "weather2", "weather3", "weather4", "weather5",
        "concept1", "work1", "work2", "work3",
        "concept2", "symbol1", "concept3", "symbol2",
        "symbol3", "symbol4", "symbol5", "symbol6",
        "symbol7", "work4", "work5"
    ]

    static func validate(_ input: ReminderListAppearanceInput?) throws {
        guard let input else { return }
        _ = try RemindersChecks.color(input.color)
        if let emblem = input.emblem, !emblems.contains(emblem) || input.emoji != nil {
            throw RemindersChecks.usage("invalid_emblem", "Select one official emblem or an emoji badge.")
        }
        if let emoji = input.emoji,
            emoji.count != 1 || !emoji.unicodeScalars.contains(where: { $0.properties.isEmoji }) {
            throw RemindersChecks.usage("invalid_emoji", "Supply one emoji for the list badge.")
        }
    }
}
