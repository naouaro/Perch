#if os(macOS)
import Foundation
import SwiftData

/// Acts on meeting requests the analyzer found.
///
/// Two paths, both of which end in the requester hearing back:
///
/// - A free slot exists **this week** → create a Google Meet event, invite
///   them, send the time and link, and notify you.
/// - Nothing free this week → tell them so and ask what the meeting is
///   actually for, so it can collapse into a question or a task instead of a
///   held half-hour next week.
///
/// Every outcome is written to a `MeetingBooking` and raises a local
/// notification, because this acts in your name while you aren't looking.
@MainActor
enum MeetingBooker {
    /// Never book something starting within the hour — a meeting you find out
    /// about ten minutes beforehand is worse than no booking.
    static let minimumNoticeMinutes = 60

    static let autoBookKey = "autoBookMeetings"

    /// Off by default: autonomous DMs and calendar invites are something a
    /// user should knowingly enable, and the Slack app description promises
    /// nothing is sent automatically unless they do.
    static var autoBooks: Bool {
        UserDefaults.standard.object(forKey: autoBookKey) as? Bool ?? false
    }

    struct Request {
        let member: TeamMember
        let topic: String
    }

    /// Handles every outstanding request for one workspace. Returns how many
    /// were acted on, for the refresh summary.
    @discardableResult
    static func handle(
        requests: [Request],
        account: SlackAccount,
        googleAccounts: [GoogleAccount],
        rules: [AvailabilityRule],
        slotMinutes: Int,
        bufferMinutes: Int,
        context: ModelContext
    ) async -> Int {
        guard !requests.isEmpty else { return 0 }
        guard let slackToken = KeychainStore.read(account: account.tokenKey) else { return 0 }

        let slack = SlackClient(token: slackToken)
        var handled = 0
        var claimed: [MeetingSlot] = []

        // Perch can only book when both are set up: a connected calendar (to
        // create the Meet) and availability rules (to know when). If either is
        // missing, the honest move is to stay quiet toward the requester and
        // tell the user to finish setup — never send "no free slot this week",
        // which is false when the real problem is configuration.
        let hasCalendar = googleAccounts.contains { $0.isEnabled }
        let hasAvailability = rules.contains { $0.isEnabled && $0.isValid }

        for request in requests {
            // Don't act twice on the same person's request.
            if hasRecentBooking(for: request.member.slackUserID, context: context) { continue }

            if !hasCalendar {
                await defer_(request: request, account: account, slack: slack,
                             reason: .noCalendar, context: context)
                handled += 1
                continue
            }
            if !hasAvailability {
                await defer_(request: request, account: account, slack: slack,
                             reason: .notConfigured, context: context)
                handled += 1
                continue
            }

            let slot = firstFreeSlotThisWeek(
                rules: rules, slotMinutes: slotMinutes,
                bufferMinutes: bufferMinutes, excluding: claimed
            )

            if let slot, let google = pickCalendar(for: request.member, from: googleAccounts) {
                claimed.append(slot)
                await book(
                    slot: slot, request: request, account: account,
                    google: google, slack: slack, context: context
                )
            } else {
                // Calendar + availability are set, but the week is genuinely
                // full — the one case where deferring to next week is honest.
                await defer_(
                    request: request, account: account, slack: slack,
                    reason: .noSlot, context: context
                )
            }
            handled += 1
        }
        return handled
    }

    // MARK: - Slot selection

    /// The first free slot between now and the end of this week, with the
    /// notice window respected and real calendar events subtracted.
    static func firstFreeSlotThisWeek(
        rules: [AvailabilityRule],
        slotMinutes: Int,
        bufferMinutes: Int,
        excluding claimed: [MeetingSlot] = [],
        now: Date = .now,
        calendar: Calendar = .current
    ) -> MeetingSlot? {
        guard let week = calendar.dateInterval(of: .weekOfYear, for: now) else { return nil }
        let daysLeft = max(1, (calendar.dateComponents([.day], from: now, to: week.end).day ?? 0) + 1)
        let earliest = now.addingTimeInterval(TimeInterval(minimumNoticeMinutes * 60))

        let planned = SlotPlanner.plan(
            rules: rules, slotMinutes: slotMinutes,
            bufferMinutes: bufferMinutes, days: daysLeft, from: now
        )
        let candidates = planned
            .flatMap(\.slots)
            .filter { $0.start >= earliest && $0.start < week.end }
            .sorted { $0.start < $1.start }

        // `claimed` covers slots booked earlier in this same batch — real
        // bookings that may not have reached the calendar list yet.
        return CalendarStore.shared.free(candidates).first { candidate in
            !claimed.contains { taken in
                taken.start < candidate.end && candidate.start < taken.end
            }
        }
    }

    /// Prefer a calendar on the requester's own email domain — that's usually
    /// the account that shares a workspace with them.
    private static func pickCalendar(
        for member: TeamMember,
        from accounts: [GoogleAccount]
    ) -> GoogleAccount? {
        let enabled = accounts.filter(\.isEnabled)
        guard !enabled.isEmpty else { return nil }
        if let email = member.email, let domain = email.split(separator: "@").last.map(String.init),
           let match = enabled.first(where: { $0.domain.compare(domain, options: .caseInsensitive) == .orderedSame }) {
            return match
        }
        return enabled.first
    }

    // MARK: - Booking

    private static func book(
        slot: MeetingSlot,
        request: Request,
        account: SlackAccount,
        google: GoogleAccount,
        slack: SlackClient,
        context: ModelContext
    ) async {
        let member = request.member
        let title = request.topic.isEmpty
            ? "\(member.bestName) & you"
            : request.topic

        do {
            let event = try await GoogleCalendarClient(account: google).createMeeting(
                title: title,
                description: "Booked by Perch from a Slack request from \(member.bestName).",
                start: slot.start,
                end: slot.end,
                attendeeEmails: [member.email].compactMap { $0 }
            )

            // Before anything else: make this slot busy. The next request in
            // the same batch recomputes free slots from this list.
            CalendarStore.shared.add(event)

            let message = bookedMessage(
                name: member.bestName, slot: slot,
                topic: request.topic, link: event.meetLink
            )
            try await slack.sendDirectMessage(to: member.slackUserID, text: message)

            let record = MeetingBooking(
                requesterSlackUserID: member.slackUserID,
                requesterName: member.bestName,
                requesterEmail: member.email,
                workspaceName: account.teamName,
                topic: title,
                outcome: .booked,
                start: slot.start,
                end: slot.end,
                meetLink: event.meetLink,
                calendarAccountEmail: google.email,
                messageSent: message
            )
            context.insert(record)

            // They asked for time and now have it — the row must stop saying
            // they're waiting. The durable version of this is derived from the
            // booking record; this just makes it immediate.
            member.wantsMeeting = false
            member.waitingOnMe = false

            ReminderCenter.shared.notify(
                title: "Meeting booked — \(member.bestName)",
                body: "\(slot.start.formatted(.dateTime.weekday(.wide).hour().minute())) · \(title)"
            )
        } catch {
            let record = MeetingBooking(
                requesterSlackUserID: member.slackUserID,
                requesterName: member.bestName,
                requesterEmail: member.email,
                workspaceName: account.teamName,
                topic: title,
                outcome: .failed,
                failureReason: error.localizedDescription
            )
            context.insert(record)

            ReminderCenter.shared.notify(
                title: "Couldn't book with \(member.bestName)",
                body: error.localizedDescription
            )
        }
    }

    // MARK: - Deferral

    private enum DeferReason { case noSlot, noCalendar, notConfigured }

    private static func defer_(
        request: Request,
        account: SlackAccount,
        slack: SlackClient,
        reason: DeferReason,
        context: ModelContext
    ) async {
        let member = request.member

        // Setup gaps (no calendar, or no availability) can't be booked and
        // aren't the requester's problem — record it and tell the *user* what
        // to fix, staying silent toward the requester rather than sending a
        // false "no slot" note.
        guard reason == .noSlot else {
            let failureReason: String
            let note: String
            if reason == .notConfigured {
                failureReason = "No meeting availability configured, so nothing could be booked."
                note = "Set your meeting availability (Meetings tab) so Perch can book — nothing was sent to them."
            } else {
                failureReason = "No Google account connected, so nothing could be booked."
                note = "Connect a Google calendar (Calendar tab) so Perch can book — nothing was sent to them."
            }
            context.insert(MeetingBooking(
                requesterSlackUserID: member.slackUserID,
                requesterName: member.bestName,
                requesterEmail: member.email,
                workspaceName: account.teamName,
                topic: request.topic,
                outcome: .failed,
                failureReason: failureReason
            ))
            ReminderCenter.shared.notify(
                title: "\(member.bestName) asked to meet",
                body: note
            )
            return
        }

        let message = deferredMessage(name: member.bestName, topic: request.topic)
        var outcome = MeetingBooking.Outcome.deferred
        var failure: String?

        do {
            try await slack.sendDirectMessage(to: member.slackUserID, text: message)
        } catch {
            outcome = .failed
            failure = error.localizedDescription
        }

        context.insert(MeetingBooking(
            requesterSlackUserID: member.slackUserID,
            requesterName: member.bestName,
            requesterEmail: member.email,
            workspaceName: account.teamName,
            topic: request.topic,
            outcome: outcome,
            messageSent: outcome == .deferred ? message : nil,
            failureReason: failure
        ))

        ReminderCenter.shared.notify(
            title: "\(member.bestName) asked to meet",
            body: outcome == .deferred
                ? "Nothing free this week — asked them what it's about."
                : "Couldn't reply: \(failure ?? "unknown error")"
        )
    }

    // MARK: - Messages

    static func bookedMessage(name: String, slot: MeetingSlot, topic: String, link: String?) -> String {
        let first = name.split(separator: " ").first.map(String.init) ?? name
        let when = slot.start.formatted(.dateTime.weekday(.wide).day().month(.abbreviated))
        // Always state the timezone: a teammate in another region reading a
        // bare "Wednesday 12:00" can otherwise book the wrong day. The calendar
        // invite shows their local time; this makes the words agree with it.
        let zone = slot.start.formatted(.dateTime.timeZone(.genericName(.short)))
        var lines = ["Hi \(first) — I've put us down for \(when) at \(slot.rangeLabel) (\(zone))."]
        if !topic.isEmpty { lines.append("Topic: \(topic)") }
        if let link { lines.append(link) }
        lines.append("The invite is in your calendar. If that time doesn't work, say so and I'll move it.")
        return lines.joined(separator: "\n")
    }

    static func deferredMessage(name: String, topic: String) -> String {
        let first = name.split(separator: " ").first.map(String.init) ?? name
        let subject = topic.isEmpty ? "this" : topic
        return """
        Hi \(first) — I don't have a free slot left this week for \(subject).

        Before I book time next week: what do you need out of it specifically? \
        If it's a question I can answer or something I can just action, I'd \
        rather do that now than hold half an hour. If it does need a \
        conversation, tell me roughly how long and I'll find the earliest slot.
        """
    }

    // MARK: - Guards

    /// One automated action per person per day, so a person who keeps asking
    /// doesn't get booked repeatedly.
    private static func hasRecentBooking(for slackUserID: String, context: ModelContext) -> Bool {
        let cutoff = Date().addingTimeInterval(-24 * 60 * 60)
        let existing = (try? context.fetch(FetchDescriptor<MeetingBooking>())) ?? []
        return existing.contains {
            $0.requesterSlackUserID == slackUserID && $0.createdAt > cutoff
        }
    }
}
#endif
