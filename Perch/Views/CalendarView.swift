import SwiftUI
import SwiftData

/// The Calendar tab: a month to navigate, the selected day's meetings, and the
/// slots still genuinely free once real events are subtracted.
struct CalendarView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: [SortDescriptor(\AvailabilityRule.startMinutes)])
    private var rules: [AvailabilityRule]

    @AppStorage(MeetingsView.slotMinutesKey) private var slotMinutes = 30
    @AppStorage(MeetingsView.bufferMinutesKey) private var bufferMinutes = 0

    @State private var month: Date = Calendar.current.startOfDay(for: .now)
    @State private var selected: Date = Calendar.current.startOfDay(for: .now)
    @State private var showingSettings = false
    @Query(sort: [SortDescriptor(\MeetingBooking.createdAt, order: .reverse)])
    private var bookings: [MeetingBooking]

    #if os(macOS)
    @Query(sort: [SortDescriptor(\GoogleAccount.createdAt)]) private var accounts: [GoogleAccount]
    @ObservedObject private var store = CalendarStore.shared
    #endif

    private let calendar = Calendar.current

    var body: some View {
        VStack(spacing: 0) {
            header
            #if os(macOS)
            if let error = store.lastError { errorBanner(error) }
            #endif
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if !recentBookings.isEmpty { bookingLog }
                    monthGrid
                    dayDetail
                }
                .padding(14)
            }
        }
        .background(platformBackground)
        #if os(macOS)
        .sheet(isPresented: $showingSettings) { GoogleAccountsView() }
        .task(id: monthKey) { await reload() }
        #endif
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 8) {
            Button { step(-1) } label: { Image(systemName: "chevron.left") }
                .buttonStyle(.plain)

            Text(month.formatted(.dateTime.month(.wide).year()))
                .font(.headline)
                .frame(minWidth: 150)

            Button { step(1) } label: { Image(systemName: "chevron.right") }
                .buttonStyle(.plain)

            Button("Today") {
                let today = calendar.startOfDay(for: .now)
                month = today; selected = today
            }
            .buttonStyle(.borderless)
            .font(.caption)

            Spacer()

            #if os(macOS)
            if store.isLoading { ProgressView().controlSize(.small) }
            Button { showingSettings = true } label: {
                Image(systemName: "gearshape").foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Google accounts")
            #endif
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(message).font(.caption).foregroundStyle(.secondary).lineLimit(3)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.bottom, 8)
    }

    // MARK: - What Perch did

    private var recentBookings: [MeetingBooking] {
        let cutoff = Date().addingTimeInterval(-7 * 24 * 60 * 60)
        return bookings.filter { $0.createdAt > cutoff }
    }

    private var bookingLog: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Handled for you", systemImage: "sparkles")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if recentBookings.contains(where: \.isUnseen) {
                    Button("Mark all read") {
                        for booking in recentBookings where booking.isUnseen {
                            booking.seenAt = .now
                        }
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                }
            }

            ForEach(recentBookings.prefix(6)) { booking in
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: booking.symbol)
                        .foregroundStyle(colour(for: booking))
                        .font(.callout)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(booking.headline)
                            .font(.callout.weight(booking.isUnseen ? .semibold : .regular))
                        if let message = booking.messageSent {
                            Text(message)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        } else if let failure = booking.failureReason {
                            Text(failure)
                                .font(.caption2).foregroundStyle(.red).lineLimit(2)
                        }
                    }
                    Spacer(minLength: 4)
                    if let link = booking.meetLink, let url = URL(string: link) {
                        Link(destination: url) {
                            Image(systemName: "video.fill").font(.caption)
                        }
                    }
                }
                .padding(8)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(booking.isUnseen ? Color.accentColor.opacity(0.08) : Color.clear)
                )
                .onTapGesture { booking.seenAt = .now }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(.quaternary.opacity(0.35)))
    }

    private func colour(for booking: MeetingBooking) -> Color {
        switch booking.outcome {
        case .booked:   return .green
        case .deferred: return .orange
        case .failed:   return .red
        }
    }

    // MARK: - Month

    private var monthGrid: some View {
        VStack(spacing: 6) {
            HStack(spacing: 0) {
                ForEach(ClockTime.orderedWeekdays, id: \.self) { weekday in
                    Text(ClockTime.shortWeekdayName(weekday))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 7), spacing: 4) {
                ForEach(Array(monthDays.enumerated()), id: \.offset) { _, day in
                    if let day {
                        DayCell(
                            date: day,
                            isSelected: calendar.isDate(day, inSameDayAs: selected),
                            isToday: calendar.isDateInToday(day),
                            meetingCount: meetings(on: day).count,
                            hasAvailability: !slots(on: day).isEmpty
                        )
                        .onTapGesture { selected = day }
                    } else {
                        Color.clear.frame(height: 34)
                    }
                }
            }
        }
    }

    /// Days of the visible month, padded so the first lands under its weekday.
    private var monthDays: [Date?] {
        guard let interval = calendar.dateInterval(of: .month, for: month) else { return [] }
        let first = interval.start
        let count = calendar.range(of: .day, in: .month, for: month)?.count ?? 30
        let firstWeekday = calendar.component(.weekday, from: first)
        let leading = (firstWeekday - calendar.firstWeekday + 7) % 7

        var days: [Date?] = Array(repeating: nil, count: leading)
        for offset in 0..<count {
            days.append(calendar.date(byAdding: .day, value: offset, to: first))
        }
        while days.count % 7 != 0 { days.append(nil) }
        return days
    }

    // MARK: - Selected day

    private var dayDetail: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(selected.formatted(.dateTime.weekday(.wide).day().month(.wide)))
                .font(.subheadline.weight(.semibold))

            let booked = meetings(on: selected)
            if booked.isEmpty {
                Text("No meetings.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                VStack(spacing: 6) {
                    ForEach(booked, id: \.id) { event in
                        MeetingRow(event: event)
                    }
                }
            }

            Divider().opacity(0.4)

            let open = slots(on: selected)
            HStack {
                Text("Free slots")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("\(open.count)")
                    .font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }

            if open.isEmpty {
                Text(rules.isEmpty
                     ? "Set your weekly hours in the Meetings tab first."
                     : "Nothing free — either outside your hours or already booked.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 78), spacing: 6)],
                    alignment: .leading, spacing: 6
                ) {
                    ForEach(open) { slot in
                        Text(slot.label)
                            .font(.caption.monospacedDigit())
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(RoundedRectangle(cornerRadius: 6).fill(Color.accentColor.opacity(0.12)))
                            .foregroundStyle(Color.accentColor)
                            .help(slot.rangeLabel)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Data

    private func meetings(on day: Date) -> [CalendarEvent] {
        #if os(macOS)
        store.events.filter { calendar.isDate($0.start, inSameDayAs: day) }
        #else
        []
        #endif
    }

    /// Availability minus anything already on the calendar.
    private func slots(on day: Date) -> [MeetingSlot] {
        let offset = calendar.dateComponents([.day], from: calendar.startOfDay(for: .now), to: calendar.startOfDay(for: day)).day ?? 0
        guard offset >= 0 else { return [] }
        let planned = SlotPlanner.plan(
            rules: rules, slotMinutes: slotMinutes, bufferMinutes: bufferMinutes,
            days: offset + 1
        )
        let forDay = planned.first { calendar.isDate($0.date, inSameDayAs: day) }?.slots ?? []
        #if os(macOS)
        return store.free(forDay)
        #else
        return forDay
        #endif
    }

    private var monthKey: String {
        month.formatted(.dateTime.year().month())
    }

    private func step(_ months: Int) {
        if let next = calendar.date(byAdding: .month, value: months, to: month) {
            month = next
        }
    }

    #if os(macOS)
    private func reload() async {
        guard let interval = calendar.dateInterval(of: .month, for: month) else { return }
        await store.reload(accounts: accounts, from: interval.start, to: interval.end)
    }
    #endif

    private var platformBackground: some ShapeStyle {
        #if os(macOS)
        return AnyShapeStyle(.background)
        #else
        return AnyShapeStyle(Color(.systemGroupedBackground))
        #endif
    }
}

// MARK: - Cells

private struct DayCell: View {
    let date: Date
    let isSelected: Bool
    let isToday: Bool
    let meetingCount: Int
    let hasAvailability: Bool

    var body: some View {
        VStack(spacing: 2) {
            Text(date.formatted(.dateTime.day()))
                .font(.caption.weight(isToday ? .bold : .regular))
                .foregroundStyle(isSelected ? Color.white : (isToday ? Color.accentColor : .primary))
            HStack(spacing: 2) {
                ForEach(0..<min(meetingCount, 3), id: \.self) { _ in
                    Circle()
                        .fill(isSelected ? Color.white : Color.accentColor)
                        .frame(width: 3, height: 3)
                }
            }
            .frame(height: 3)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 34)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(isSelected ? Color.accentColor
                      : (hasAvailability ? Color.accentColor.opacity(0.08) : Color.clear))
        )
        .contentShape(Rectangle())
    }
}

private struct MeetingRow: View {
    let event: CalendarEvent

    var body: some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 2)
                .fill(Color.accentColor)
                .frame(width: 3, height: 30)

            VStack(alignment: .leading, spacing: 1) {
                Text(event.title).font(.callout.weight(.medium)).lineLimit(1)
                Text("\(event.timeLabel) · \(event.accountEmail)")
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }

            Spacer(minLength: 4)

            if let link = event.meetLink, let url = URL(string: link) {
                Link(destination: url) {
                    Label("Join", systemImage: "video.fill").font(.caption)
                }
                .buttonStyle(.borderless)
            }
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 8)
        .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.3)))
    }
}
