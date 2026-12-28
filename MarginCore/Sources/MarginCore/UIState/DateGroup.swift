import Foundation

/// The dates Home's documents are grouped by, once there are enough of them to get lost in (UX-106).
public enum DateGroup: String, Sendable, CaseIterable {
    case today, yesterday, lastWeek, earlier

    /// The same days `RecencyLabel` names by their weekday.
    public init(_ date: Date, now: Date = .now, calendar: Calendar = .current) {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        self = days <= 0 ? .today : days == 1 ? .yesterday : days < 7 ? .lastWeek : .earlier
    }

    public var title: String {
        switch self {
        case .today: "Today"
        case .yesterday: "Yesterday"
        case .lastWeek: "Last 7 Days"
        case .earlier: "Earlier"
        }
    }

    /// Below this many documents the headings would only take room.
    public static let fewest = 9

    /// `items`, sorted by date either way, cut where the group changes. nil: too few, or all of one group.
    public static func sections<Item>(_ items: [Item], date: (Item) -> Date, now: Date = .now,
                                      calendar: Calendar = .current) -> [DateSection<Item>]? {
        guard items.count >= fewest else { return nil }
        var sections: [DateSection<Item>] = []
        for item in items {
            let group = DateGroup(date(item), now: now, calendar: calendar)
            if sections.last?.group == group { sections[sections.count - 1].items.append(item) } else { sections.append(DateSection(group: group, items: [item])) }
        }
        return sections.count > 1 ? sections : nil
    }
}

public struct DateSection<Item>: Identifiable {
    public let group: DateGroup
    public internal(set) var items: [Item]
    public var id: DateGroup { group }
}
