/// Keeps a set steady across noisy samples: an item joins once it has been reported twice
/// in a row, and leaves once it has been missing twice in a row. One odd sample changes
/// nothing.
public struct Steadier<Item: Hashable & Sendable>: Sendable {
    public private(set) var items: Set<Item> = []
    private var streaks: [Item: Int] = [:]

    private static var samplesToChange: Int {
        2
    }

    public init() {}

    /// Feeds one sample's items and returns the steady set.
    @discardableResult
    public mutating func update(_ reported: Set<Item>) -> Set<Item> {
        for item in reported.union(items) {
            guard reported.contains(item) != items.contains(item) else {
                streaks[item] = nil
                continue
            }
            let streak = (streaks[item] ?? 0) + 1
            if streak >= Self.samplesToChange {
                streaks[item] = nil
                if items.contains(item) { items.remove(item) } else { items.insert(item) }
            } else {
                streaks[item] = streak
            }
        }
        // An item reported once and then gone has no streak left to count.
        streaks = streaks.filter { reported.contains($0.key) || items.contains($0.key) }
        return items
    }

    /// Drops items at once, for when the question they answered has changed.
    public mutating func remove(where shouldRemove: (Item) -> Bool) {
        items = items.filter { !shouldRemove($0) }
        streaks = streaks.filter { !shouldRemove($0.key) }
    }
}
