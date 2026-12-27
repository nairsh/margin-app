import Foundation
import Testing
@testable import MarginCore

@Test func recencyLabels() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Europe/Zurich")!
    let locale = Locale(identifier: "en_US")
    // Friday 11 December 2026, 15:00.
    let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: 15))!
    func label(_ d: DateComponents) -> String {
        RecencyLabel.short(calendar.date(from: d)!, now: now, calendar: calendar, locale: locale)
    }
    #expect(RecencyLabel.short(now.addingTimeInterval(-20), now: now, calendar: calendar, locale: locale) == "Now")
    #expect(label(DateComponents(year: 2026, month: 12, day: 11, hour: 14, minute: 55)) == "5m")
    #expect(label(DateComponents(year: 2026, month: 12, day: 11, hour: 13)) == "2h")
    #expect(label(DateComponents(year: 2026, month: 12, day: 10, hour: 23)) == "Yesterday")
    #expect(label(DateComponents(year: 2026, month: 12, day: 7, hour: 9)) == "Mon")
    #expect(label(DateComponents(year: 2026, month: 11, day: 28)) == "Nov 28")
    #expect(label(DateComponents(year: 2025, month: 11, day: 28)) == "Nov 28, 2025")
}

@Test func datedLabels() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Europe/Zurich")!
    let locale = Locale(identifier: "en_GB")
    let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: 15))!
    let today = calendar.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: 14, minute: 2))!
    let older = calendar.date(from: DateComponents(year: 2026, month: 11, day: 28))!
    #expect(RecencyLabel.dated(today, now: now, calendar: calendar, locale: locale) == "Today, 14:02")
    #expect(RecencyLabel.dated(today, time: false, now: now, calendar: calendar, locale: locale) == "Today")
    #expect(RecencyLabel.timeOrDay(today, now: now, calendar: calendar, locale: locale) == "14:02")
    #expect(RecencyLabel.timeOrDay(older, now: now, calendar: calendar, locale: locale) == "28 Nov")
    #expect(RecencyLabel.dated(older, now: now, calendar: calendar, locale: locale) == "28 Nov")
}
