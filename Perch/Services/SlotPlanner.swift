import Foundation

/// A single bookable slot on a concrete date.
struct MeetingSlot: Identifiable, Hashable {
    let start: Date
    let end: Date

    var id: Date { start }

    var label: String {
        start.formatted(date: .omitted, time: .shortened)
    }

    var rangeLabel: String {
        "\(start.formatted(date: .omitted, time: .shortened))–\(end.formatted(date: .omitted, time: .shortened))"
    }
}

/// One day's worth of generated slots.
struct SlotDay: Identifiable {
    let date: Date
    let slots: [MeetingSlot]

    var id: Date { date }

    var isToday: Bool { Calendar.current.isDateInToday(date) }

    var title: String {
        if isToday { return "Today" }
        if Calendar.current.isDateInTomorrow(date) { return "Tomorrow" }
        return date.formatted(.dateTime.weekday(.wide).day().month(.abbreviated))
    }
}

/// Turns weekly availability rules into concrete slots on real dates.
///
/// Kept separate from the views because it's the piece everything later depends
/// on — proposing times in Slack, honouring existing calendar events, letting
/// someone book — and it's the piece worth testing on its own.
enum SlotPlanner {
    /// Slot lengths offered in the UI, in minutes.
    static let lengthOptions = [15, 20, 30, 45, 60, 90]
    /// Gaps between consecutive slots, in minutes.
    static let bufferOptions = [0, 5, 10, 15]

    static func plan(
        rules: [AvailabilityRule],
        slotMinutes: Int,
        bufferMinutes: Int,
        days: Int,
        from now: Date = .now,
        calendar: Calendar = .current
    ) -> [SlotDay] {
        guard slotMinutes > 0, days > 0 else { return [] }

        let active = rules.filter { $0.isEnabled && $0.isValid }
        guard !active.isEmpty else { return [] }

        let byWeekday = Dictionary(grouping: active, by: \.weekday)
        var result: [SlotDay] = []

        for offset in 0..<days {
            guard let day = calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: now)) else {
                continue
            }
            let weekday = calendar.component(.weekday, from: day)
            guard let dayRules = byWeekday[weekday]?.sorted(by: { $0.startMinutes < $1.startMinutes }) else {
                continue
            }

            var slots: [MeetingSlot] = []
            for rule in dayRules {
                var cursor = rule.startMinutes
                // A slot must fit entirely inside the block; the buffer sits
                // between slots, so it never pushes the last one past the end.
                while cursor + slotMinutes <= rule.endMinutes {
                    guard let start = calendar.date(
                        bySettingHour: cursor / 60, minute: cursor % 60, second: 0, of: day
                    ), let end = calendar.date(byAdding: .minute, value: slotMinutes, to: start) else { break }

                    if start > now { slots.append(MeetingSlot(start: start, end: end)) }
                    cursor += slotMinutes + bufferMinutes
                }
            }

            if !slots.isEmpty {
                result.append(SlotDay(date: day, slots: slots.sorted { $0.start < $1.start }))
            }
        }
        return result
    }

    /// Weekly capacity, ignoring the calendar — useful as an at-a-glance sanity
    /// check on the rules themselves.
    static func slotsPerWeek(rules: [AvailabilityRule], slotMinutes: Int, bufferMinutes: Int) -> Int {
        guard slotMinutes > 0 else { return 0 }
        return rules
            .filter { $0.isEnabled && $0.isValid }
            .reduce(0) { total, rule in
                var count = 0
                var cursor = rule.startMinutes
                while cursor + slotMinutes <= rule.endMinutes {
                    count += 1
                    cursor += slotMinutes + bufferMinutes
                }
                return total + count
            }
    }
}
