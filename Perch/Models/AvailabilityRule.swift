import Foundation
import SwiftData

/// One block of bookable time on a given weekday, e.g. "Tuesdays, 09:00–12:00".
///
/// A weekday can hold several rules, which is how a lunch break is expressed:
/// two blocks either side of it rather than one block with a hole in it.
/// Times are minutes from midnight in the user's own time zone — simple to
/// compare and sort, and free of date-arithmetic edge cases.
@Model
final class AvailabilityRule {
    /// `Calendar` weekday numbering: 1 = Sunday … 7 = Saturday.
    var weekday: Int = 2
    var startMinutes: Int = 9 * 60
    var endMinutes: Int = 17 * 60
    var isEnabled: Bool = true
    var createdAt: Date = Date.now

    init(
        weekday: Int,
        startMinutes: Int = 9 * 60,
        endMinutes: Int = 17 * 60,
        isEnabled: Bool = true,
        createdAt: Date = .now
    ) {
        self.weekday = weekday
        self.startMinutes = startMinutes
        self.endMinutes = endMinutes
        self.isEnabled = isEnabled
        self.createdAt = createdAt
    }

    var duration: Int { max(0, endMinutes - startMinutes) }

    var isValid: Bool { endMinutes > startMinutes }
}

// MARK: - Time helpers

enum ClockTime {
    /// "09:30" for 570, respecting the user's 12/24-hour setting.
    static func label(_ minutes: Int) -> String {
        var components = DateComponents()
        components.hour = minutes / 60
        components.minute = minutes % 60
        let date = Calendar.current.date(from: components) ?? .now
        return date.formatted(date: .omitted, time: .shortened)
    }

    /// A `Date` carrying only this time of day, for binding to a `DatePicker`.
    static func date(fromMinutes minutes: Int) -> Date {
        Calendar.current.date(
            bySettingHour: minutes / 60,
            minute: minutes % 60,
            second: 0,
            of: .now
        ) ?? .now
    }

    static func minutes(from date: Date) -> Int {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
        return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
    }

    /// Weekday names in the user's own week order — Monday-first in most of
    /// Europe, Sunday-first in the US.
    static var orderedWeekdays: [Int] {
        let first = Calendar.current.firstWeekday
        return (0..<7).map { ((first - 1 + $0) % 7) + 1 }
    }

    static func weekdayName(_ weekday: Int) -> String {
        let symbols = Calendar.current.weekdaySymbols
        return symbols[(weekday - 1 + symbols.count) % symbols.count]
    }

    static func shortWeekdayName(_ weekday: Int) -> String {
        let symbols = Calendar.current.shortWeekdaySymbols
        return symbols[(weekday - 1 + symbols.count) % symbols.count]
    }
}
