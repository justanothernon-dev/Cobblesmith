/// First-seen order-preserving entity deduplication helpers.
public enum GrannyDeduplication {
    public static func deduplicate<Element: Identifiable>(
        _ elements: [Element]
    ) -> [Element] where Element.ID: Hashable {
        deduplicate(elements, by: \.id)
    }

    public static func deduplicate<Element, Key: Hashable>(
        _ elements: [Element],
        by keyPath: KeyPath<Element, Key>
    ) -> [Element] {
        var seen = Set<Key>()
        seen.reserveCapacity(elements.count)
        var result: [Element] = []
        result.reserveCapacity(elements.count)

        for element in elements {
            let key = element[keyPath: keyPath]
            if seen.insert(key).inserted {
                result.append(element)
            }
        }
        return result
    }
}
