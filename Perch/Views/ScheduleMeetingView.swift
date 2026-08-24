#if os(macOS)
import SwiftUI
import SwiftData

/// Book a meeting with a teammate: Perch proposes the earliest slot that's
/// genuinely free, you adjust if you want, and confirming creates the Google
/// Meet and sends them the details.
///
/// The same machinery the automatic handler uses, with you in the loop — which
/// is why it searches two weeks rather than only the current one, and skips the
/// once-per-person guard. A deliberate booking needs no rate limiting.
struct ScheduleMeetingView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss

    @Query(sort: [SortDescriptor(\AvailabilityRule.startMinutes)]) private var rules: [AvailabilityRule]
    @Query(sort: [SortDescriptor(\GoogleAccount.createdAt)]) private var googleAccounts: [GoogleAccount]

    @AppStorage(MeetingsView.slotMinutesKey) private var slotMinutes = 30
    @AppStorage(MeetingsView.bufferMinutesKey) private var bufferMinutes = 0

    let member: TeamMember

    enum Mode: Hashable { case schedule, now }
    @State private var mode: Mode = .schedule

    @State private var slots: [MeetingSlot] = []
    @State private var selectedSlot: MeetingSlot?
    @State private var title = ""
    @State private var message = ""
    @State private var messageEdited = false
    @State private var accountID: PersistentIdentifier?
    @State private var isLoading = true
    @State private var isSending = false
    @State private var error: String?

    /// Two weeks: far enough that "nothing free" is a real answer rather than
    /// an artefact of a short window.
    private let searchDays = 14

    private var chosenAccount: GoogleAccount? {
        googleAccounts.first { $0.persistentModelID == accountID }
            ?? preferredAccount
    }

    /// A calendar on the same domain as the teammate is usually the right one.
    private var preferredAccount: GoogleAccount? {
        let enabled = googleAccounts.filter(\.isEnabled)
        if let email = member.email, let domain = email.split(separator: "@").last.map(String.init),
           let match = enabled.first(where: { $0.domain.compare(domain, options: .caseInsensitive) == .orderedSame }) {
            return match
        }
        return enabled.first
    }

    private var trimmedTitle: String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 12) {
                        MemberAvatarView(member: member, size: 40)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(member.bestName).font(.headline)
                            Text(member.email ?? "No email — they won't get a calendar invite")
                                .font(.caption)
                                .foregroundStyle(member.email == nil ? .orange : .secondary)
                        }
                        Spacer()
                    }
                    .padding(.vertical, 2)
                }

                Section {
                    Picker("Mode", selection: $mode) {
                        Text("Schedule").tag(Mode.schedule)
                        Text("Meet now").tag(Mode.now)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                } footer: {
                    Text(mode == .now
                         ? "Creates a Google Meet starting now and sends them the link to hop on right away."
                         : "Finds the earliest free slot and books it on your calendar.")
                }

                if mode == .schedule { slotSection }
                detailsSection
                notifySection
            }
            .formStyle(.grouped)
            .navigationTitle(mode == .now ? "Meet now" : "Schedule a meeting")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(isSending)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(action: book) {
                        HStack(spacing: 6) {
                            if isSending { ProgressView().controlSize(.small) }
                            Text(isSending
                                 ? (mode == .now ? "Starting…" : "Booking…")
                                 : (mode == .now ? "Start & send" : "Book & send"))
                        }
                    }
                    .disabled(trimmedTitle.isEmpty || isSending || (mode == .schedule && selectedSlot == nil))
                }
            }
            .task { await loadSlots() }
            // Changing the slot or mode must refresh the time in the message —
            // otherwise an edited message could go out stating a slot you no
            // longer booked. Reset the "edited" flag so the template rebuilds
            // with the correct time.
            .onChange(of: selectedSlot) { _, _ in messageEdited = false; regenerateMessage() }
            .onChange(of: mode) { _, _ in messageEdited = false; regenerateMessage() }
            .onChange(of: trimmedTitle) { _, _ in regenerateMessage() }
        }
        .frame(minWidth: 460, minHeight: 580)
    }

    // MARK: - Sections

    @ViewBuilder
    private var slotSection: some View {
        Section {
            if isLoading {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Checking your calendar…").foregroundStyle(.secondary)
                }
            } else if slots.isEmpty {
                Label(
                    rules.isEmpty
                        ? "Set your weekly hours in Meetings first."
                        : "Nothing free in the next \(searchDays) days.",
                    systemImage: "calendar.badge.exclamationmark"
                )
                .foregroundStyle(.orange)
            } else {
                Picker("Time", selection: $selectedSlot) {
                    ForEach(slots.prefix(20)) { slot in
                        Text(label(for: slot)).tag(Optional(slot))
                    }
                }
                .labelsHidden()
                .pickerStyle(.inline)
            }
        } header: {
            Text("First available")
        } footer: {
            if let selectedSlot, selectedSlot.id == slots.first?.id {
                Text("The earliest slot inside your hours that isn't already booked.")
            } else if !slots.isEmpty {
                Text("Showing the next \(min(slots.count, 20)) free slots.")
            }
        }
    }

    private var detailsSection: some View {
        Section("Details") {
            TextField("What's it about?", text: $title, axis: .vertical)
                .lineLimit(1...2)

            if googleAccounts.filter(\.isEnabled).count > 1 {
                Picker("Calendar", selection: Binding(
                    get: { chosenAccount?.persistentModelID },
                    set: { accountID = $0 }
                )) {
                    ForEach(googleAccounts.filter(\.isEnabled)) { account in
                        Text(account.email).tag(Optional(account.persistentModelID))
                    }
                }
            } else if let account = chosenAccount {
                LabeledContent("Calendar", value: account.email)
            } else {
                Label("No Google account connected", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
        }
    }

    private var notifySection: some View {
        Section {
            TextField("Message", text: $message, axis: .vertical)
                .lineLimit(3...8)
                .onChange(of: message) { _, _ in messageEdited = true }

            if let error {
                Text(error).font(.caption).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text("Slack message")
        } footer: {
            Text("Sent as a direct message from your own account once the invite is created. The Meet link is added automatically.")
        }
    }

    // MARK: - Loading

    private func loadSlots() async {
        isLoading = true
        defer { isLoading = false }

        if title.isEmpty {
            title = bestAgenda()
        }

        let enabled = googleAccounts.filter(\.isEnabled)
        let end = Calendar.current.date(byAdding: .day, value: searchDays, to: .now) ?? .now
        // Free-slot maths is only honest once real events are loaded.
        await CalendarStore.shared.reload(accounts: enabled, from: .now, to: end)

        let earliest = Date().addingTimeInterval(TimeInterval(MeetingBooker.minimumNoticeMinutes * 60))
        let planned = SlotPlanner.plan(
            rules: rules, slotMinutes: slotMinutes,
            bufferMinutes: bufferMinutes, days: searchDays
        )
        .flatMap(\.slots)
        .filter { $0.start >= earliest }

        slots = CalendarStore.shared.free(planned)
        selectedSlot = slots.first
        regenerateMessage()
    }

    /// The meeting's agenda, from the most specific context available rather
    /// than a generic "you & me": what they explicitly asked to meet about,
    /// then an open task tied to them (the thing that prompted the meeting),
    /// then the analysis's read on what they need, and only then a fallback.
    private func bestAgenda() -> String {
        if !member.meetingTopic.isEmpty { return member.meetingTopic }

        let tasks = (try? context.fetch(FetchDescriptor<TaskItem>())) ?? []
        if let task = tasks
            .filter({ !$0.isDone
                && ($0.requesterSlackUserID == member.slackUserID
                    || $0.assigneeSlackUserID == member.slackUserID) })
            .sorted(by: { $0.createdAt > $1.createdAt })
            .first {
            return task.title
        }

        if !member.headline.isEmpty { return member.headline }
        return "\(member.bestName) & you"
    }

    private func label(for slot: MeetingSlot) -> String {
        let day = slot.start.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
        return "\(day) · \(slot.rangeLabel)"
    }

    private func regenerateMessage() {
        guard !messageEdited else { return }
        if mode == .now {
            let about = trimmedTitle.isEmpty ? "" : " about \(trimmedTitle)"
            message = "Hi \(member.bestName), do you have a few minutes for a quick call now\(about)? Here's the link:"
            return
        }
        guard let slot = selectedSlot else { return }
        message = MeetingBooker.bookedMessage(
            name: member.bestName, slot: slot, topic: trimmedTitle, link: nil
        )
        // The link only exists after the event is created, so drop the
        // placeholder line from the preview.
        message = message.replacingOccurrences(of: "\n\n", with: "\n")
    }

    // MARK: - Booking

    private func book() {
        guard !trimmedTitle.isEmpty else { return }

        // "Now" starts immediately for one slot's length; "Schedule" uses the
        // chosen future slot.
        let start: Date
        let end: Date
        if mode == .now {
            start = Date()
            end = start.addingTimeInterval(TimeInterval(slotMinutes * 60))
        } else {
            guard let slot = selectedSlot else { return }
            start = slot.start
            end = slot.end
        }

        guard let google = chosenAccount else {
            error = "Connect a Google account in Calendar settings first."
            return
        }
        guard let tokenKey = member.account?.tokenKey,
              let token = KeychainStore.read(account: tokenKey) else {
            error = "Couldn't find the Slack token for this workspace."
            return
        }

        isSending = true
        error = nil

        Task {
            defer { isSending = false }
            do {
                let event = try await GoogleCalendarClient(account: google).createMeeting(
                    title: trimmedTitle,
                    description: mode == .now ? "Instant meeting from Perch." : "Scheduled from Perch.",
                    start: start,
                    end: end,
                    attendeeEmails: [member.email].compactMap { $0 }
                )

                // The link only exists now, so append it unless the user
                // already pasted one into their own wording.
                var text = message.trimmingCharacters(in: .whitespacesAndNewlines)
                if let link = event.meetLink, !text.contains(link) {
                    text += "\n\(link)"
                }

                try await SlackClient(token: token).sendDirectMessage(
                    to: member.slackUserID, text: text
                )

                context.insert(MeetingBooking(
                    requesterSlackUserID: member.slackUserID,
                    requesterName: member.bestName,
                    requesterEmail: member.email,
                    workspaceName: member.account?.teamName ?? "",
                    topic: trimmedTitle,
                    outcome: .booked,
                    start: start,
                    end: end,
                    meetLink: event.meetLink,
                    calendarAccountEmail: google.email,
                    messageSent: text
                ))

                // Count it as busy immediately, so the next sheet — or an
                // automatic booking — can't offer the same slot again.
                CalendarStore.shared.add(event)

                // They asked for time and now have it. The Scheduled pill is
                // derived from the booking, so this only needs to stop the row
                // claiming they're still blocked.
                member.wantsMeeting = false
                member.waitingOnMe = false
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
#endif
