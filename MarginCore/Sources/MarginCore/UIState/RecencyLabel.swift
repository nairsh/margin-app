import Foundation

/// Short "when" labels for lists: "Now", "5m", "2h", "Yesterday", "Mon", "Nov 28", "Nov 28, 2024".
/// Today shows minutes or hours, the past week a weekday, older dates the day and month (plus the year when it isn't this year).
public enum RecencyLabel {
    public static func short(_ date: Date, now: Date = .now, calendar: Calendar = .current, locale: Locale = .current) -> String {
        let seconds = now.timeIntervalSince(date)
        if seconds < 60 { return "Now" }
        if calendar.isDate(date, inSameDayAs: now) {
            return seconds < 3600 ? "\(Int(seconds / 60))m" : "\(Int(seconds / 3600))h"
        }
        return day(date, now: now, calendar: calendar, locale: locale)
    }

    /// "Today, 14:02" today (or just "Today" with `time: false`), otherwise `day`.
    public static func dated(_ date: Date, time: Bool = true, now: Date = .now, calendar: Calendar = .current, locale: Locale = .current) -> String {
        guard calendar.isDate(date, inSameDayAs: now) else { return day(date, now: now, calendar: calendar, locale: locale) }
        return time ? "Today, \(clock(date, calendar: calendar, locale: locale))" : "Today"
    }

    /// "14:02" today, otherwise `day`.
    public static func timeOrDay(_ date: Date, now: Date = .now, calendar: Calendar = .current, locale: Locale = .current) -> String {
        calendar.isDate(date, inSameDayAs: now) ? clock(date, calendar: calendar, locale: locale) : day(date, now: now, calendar: calendar, locale: locale)
    }

    /// The label for a date before today: "Yesterday", a weekday this week, "Nov 28", or "Nov 28, 2024" in another year.
    public static func day(_ date: Date, now: Date = .now, calendar: Calendar = .current, locale: Locale = .current) -> String {
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) { return "Yesterday" }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        let style = format(calendar, locale)
        if days >= 0 && days < 7 { return date.formatted(style.weekday(.abbreviated)) }
        if calendar.component(.year, from: date) == calendar.component(.year, from: now) {
            return date.formatted(style.month(.abbreviated).day())
        }
        return date.formatted(style.month(.abbreviated).day().year())
    }

    private static func clock(_ date: Date, calendar: Calendar, locale: Locale) -> String {
        date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: locale, calendar: calendar, timeZone: calendar.timeZone))
    }

    private static func format(_ calendar: Calendar, _ locale: Locale) -> Date.FormatStyle {
        Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
    }
}
