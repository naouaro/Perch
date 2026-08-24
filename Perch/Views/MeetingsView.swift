import SwiftUI
import SwiftData

/// The Meetings tab. First job: define when you're available and how long a
/// meeting is, then show the concrete slots that fall out of it.
struct MeetingsView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: [SortDescriptor(\AvailabilityRule.startMinutes)])
    private var rules: [AvailabilityRule]

    @AppStorage(MeetingsView.slotMinutesKey) private var slotMinutes = 30
    @AppStorage(MeetingsView.bufferMinutesKey) private var bufferMinutes = 0
    @AppStorage(MeetingsView.previewDaysKey) private var previewDays = 7
    @AppStorage("didSeedAvailability") private var didSeedAvailability = false

    static let slotMinutesKey = "meetingSlotMinutes"
    static let bufferMinutesKey = "meetingBufferMinutes"
    static let previewDaysKey = "meetingPreviewDays"

    private var upcoming: [SlotDay] {
        SlotPlanner.plan(
            rules: rules,
            slotMinutes: slotMinutes,
            bufferMinutes: bufferMinutes,
            days: previewDays
        )
    }

    private var weeklyCapacity: Int {
        SlotPlanner.slotsPerWeek(rules: rules, slotMinutes: slotMinutes, bufferMinutes: bufferMinutes)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    slotLengthCard
                    availabilityCard
                    previewCard
                    FirefliesRecapsView()
                }
                .padding(14)
            }
        }
        .background(platformBackground)
        .task {
            // A blank week is a worse starting point than a normal one you edit.
            if rules.isEmpty && !didSeedAvailability {
                seedWorkingWeek()
                didSeedAvailability = true
            }
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "calendar")
                .foregroundStyle(.tint)
                .font(.title3)
            Text("Availability")
                .font(.headline)
            Spacer()
            Text(weeklyCapacity == 0 ? "No slots" : "\(weeklyCapacity) slots/week")
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    // MARK: - Slot length

    private var slotLengthCard: some View {
        Card(title: "Meeting length", subtitle: "How long one slot runs, and the gap left after it.") {
            VStack(alignment: .leading, spacing: 12) {
                Picker("Slot length", selection: $slotMinutes) {
                    ForEach(SlotPlanner.lengthOptions, id: \.self) { minutes in
                        Text(minutes >= 60 && minutes % 60 == 0
                             ? "\(minutes / 60) hr"
                             : "\(minutes) min").tag(minutes)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                HStack {
                    Text("Buffer between meetings")
                        .font(.callout)
                    Spacer()
                    Picker("Buffer", selection: $bufferMinutes) {
                        ForEach(SlotPlanner.bufferOptions, id: \.self) { minutes in
                            Text(minutes == 0 ? "None" : "\(minutes) min").tag(minutes)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
            }
        }
    }

    // MARK: - Weekly availability

    private var availabilityCard: some View {
        Card(title: "Weekly hours", subtitle: "Add a second block to a day to carve out a lunch break.") {
            VStack(spacing: 0) {
                ForEach(ClockTime.orderedWeekdays, id: \.self) { weekday in
                    DayRow(
                        weekday: weekday,
                        rules: rules.filter { $0.weekday == weekday },
                        onAdd: { addRule(to: weekday) },
                        onDelete: { context.delete($0) }
                    )
                    if weekday != ClockTime.orderedWeekdays.last { Divider().opacity(0.4) }
                }
            }
        }
    }

    // MARK: - Preview

    private var previewCard: some View {
        Card(
            title: "Next \(previewDays) days",
            subtitle: upcoming.isEmpty
                ? "Nothing bookable — check your hours above."
                : "The actual slots these rules produce."
        ) {
            VStack(alignment: .leading, spacing: 12) {
                Picker("Range", selection: $previewDays) {
                    Text("7 days").tag(7)
                    Text("14 days").tag(14)
                    Text("30 days").tag(30)
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                if upcoming.isEmpty {
                    Text("No slots in this range.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 12)
                } else {
                    ForEach(upcoming) { day in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(day.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(day.isToday ? Color.accentColor : .primary)
                                Spacer()
                                Text("\(day.slots.count)")
                                    .font(.caption)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                            SlotFlow(slots: day.slots)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Actions

    private func addRule(to weekday: Int) {
        // Start the new block after the last one, so two blocks never overlap
        // by default.
        let existing = rules.filter { $0.weekday == weekday }
        let start = (existing.map(\.endMinutes).max() ?? (9 * 60 - 60)) + 60
        let clampedStart = min(start, 22 * 60)
        let rule = AvailabilityRule(
            weekday: weekday,
            startMinutes: clampedStart,
            endMinutes: min(clampedStart + 3 * 60, 23 * 60 + 59)
        )
        context.insert(rule)
    }

    private func seedWorkingWeek() {
        for weekday in 2...6 {   // Monday…Friday in Calendar numbering
            context.insert(AvailabilityRule(weekday: weekday))
        }
    }

    private var platformBackground: some ShapeStyle {
        #if os(macOS)
        return AnyShapeStyle(.background)
        #else
        return AnyShapeStyle(Color(.systemGroupedBackground))
        #endif
    }
}

// MARK: - Day row

private struct DayRow: View {
    let weekday: Int
    let rules: [AvailabilityRule]
    let onAdd: () -> Void
    let onDelete: (AvailabilityRule) -> Void

    private var isOff: Bool { rules.isEmpty || rules.allSatisfy { !$0.isEnabled } }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text(ClockTime.weekdayName(weekday))
                .font(.callout.weight(.medium))
                .foregroundStyle(isOff ? .secondary : .primary)
                .frame(width: 96, alignment: .leading)

            VStack(alignment: .leading, spacing: 6) {
                if rules.isEmpty {
                    Text("Unavailable")
                        .font(.callout)
                        .foregroundStyle(.tertiary)
                } else {
                    ForEach(rules) { rule in
                        RangeRow(rule: rule, onDelete: { onDelete(rule) })
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button(action: onAdd) {
                Image(systemName: "plus.circle")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Add hours to \(ClockTime.weekdayName(weekday))")
        }
        .padding(.vertical, 8)
    }
}

private struct RangeRow: View {
    @Bindable var rule: AvailabilityRule
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Toggle("", isOn: $rule.isEnabled)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)

            DatePicker("", selection: Binding(
                get: { ClockTime.date(fromMinutes: rule.startMinutes) },
                set: { rule.startMinutes = ClockTime.minutes(from: $0) }
            ), displayedComponents: .hourAndMinute)
            .labelsHidden()

            Text("–").foregroundStyle(.secondary)

            DatePicker("", selection: Binding(
                get: { ClockTime.date(fromMinutes: rule.endMinutes) },
                set: { rule.endMinutes = ClockTime.minutes(from: $0) }
            ), displayedComponents: .hourAndMinute)
            .labelsHidden()

            if !rule.isValid {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .help("The end time must be after the start time")
            }

            Button(action: onDelete) {
                Image(systemName: "minus.circle")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .opacity(rule.isEnabled ? 1 : 0.45)
    }
}

// MARK: - Slot chips

private struct SlotFlow: View {
    let slots: [MeetingSlot]

    private let columns = [GridItem(.adaptive(minimum: 78), spacing: 6)]

    var body: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 6) {
            ForEach(slots) { slot in
                Text(slot.label)
                    .font(.caption.monospacedDigit())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 6)
                            .fill(Color.accentColor.opacity(0.12))
                    )
                    .foregroundStyle(Color.accentColor)
                    .help(slot.rangeLabel)
            }
        }
    }
}

// MARK: - Card

private struct Card<Content: View>: View {
    let title: String
    var subtitle: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold))
                if let subtitle {
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(.quaternary.opacity(0.35))
        )
    }
}
