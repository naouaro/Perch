#if os(macOS)
import Foundation

/// Reads events from, and creates Meet-backed events on, a connected Google
/// calendar.
struct GoogleCalendarClient {
    let account: GoogleAccount

    private static let base = "https://www.googleapis.com/calendar/v3"

    // MARK: - Reading

    /// Events between two dates, expanded so recurring meetings appear as
    /// individual occurrences rather than a rule.
    func events(from start: Date, to end: Date) async throws -> [CalendarEvent] {
        let token = try await GoogleAuth.accessToken(for: account)
        var components = URLComponents(
            string: "\(Self.base)/calendars/\(GoogleAuth.percentEncoded(account.calendarID))/events"
        )!
        components.queryItems = [
            .init(name: "timeMin", value: Self.iso.string(from: start)),
            .init(name: "timeMax", value: Self.iso.string(from: end)),
            .init(name: "singleEvents", value: "true"),
            .init(name: "orderBy", value: "startTime"),
            .init(name: "maxResults", value: "250")
        ]

        var request = URLRequest(url: components.url!)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw GoogleError.badResponse }
        guard http.statusCode == 200 else {
            throw GoogleError.http(http.statusCode, GoogleAuth.errorMessage(in: data))
        }

        let payload = try JSONDecoder().decode(EventList.self, from: data)
        return payload.items.compactMap { $0.normalised(accountEmail: account.email) }
    }

    // MARK: - Writing

    /// Creates an event with a Google Meet link attached.
    ///
    /// The Meet link is requested via `conferenceData.createRequest`, which
    /// only takes effect when `conferenceDataVersion=1` is sent — omit it and
    /// the event is created silently without a link.
    func createMeeting(
        title: String,
        description: String?,
        start: Date,
        end: Date,
        attendeeEmails: [String]
    ) async throws -> CalendarEvent {
        let token = try await GoogleAuth.accessToken(for: account)
        var components = URLComponents(
            string: "\(Self.base)/calendars/\(GoogleAuth.percentEncoded(account.calendarID))/events"
        )!
        components.queryItems = [
            .init(name: "conferenceDataVersion", value: "1"),
            .init(name: "sendUpdates", value: "all")
        ]

        var body: [String: Any] = [
            "summary": title,
            "start": ["dateTime": Self.iso.string(from: start), "timeZone": TimeZone.current.identifier],
            "end": ["dateTime": Self.iso.string(from: end), "timeZone": TimeZone.current.identifier],
            "conferenceData": [
                "createRequest": [
                    "requestId": UUID().uuidString,
                    "conferenceSolutionKey": ["type": "hangoutsMeet"]
                ]
            ]
        ]
        if let description, !description.isEmpty { body["description"] = description }
        if !attendeeEmails.isEmpty {
            body["attendees"] = attendeeEmails.map { ["email": $0] }
        }

        var request = URLRequest(url: components.url!)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw GoogleError.badResponse }
        guard http.statusCode == 200 || http.statusCode == 201 else {
            throw GoogleError.http(http.statusCode, GoogleAuth.errorMessage(in: data))
        }

        let created = try JSONDecoder().decode(Event.self, from: data)
        guard let normalised = created.normalised(accountEmail: account.email) else {
            throw GoogleError.badResponse
        }
        return normalised
    }

    // MARK: - Wire types

    private struct EventList: Decodable { let items: [Event] }

    private struct Event: Decodable {
        struct When: Decodable {
            let dateTime: String?
            let date: String?
        }
        struct Attendee: Decodable {
            let email: String?
            let responseStatus: String?
            let self_: Bool?
            enum CodingKeys: String, CodingKey {
                case email, responseStatus
                case self_ = "self"
            }
        }
        struct ConferenceData: Decodable {
            struct EntryPoint: Decodable {
                let entryPointType: String?
                let uri: String?
            }
            let entryPoints: [EntryPoint]?
        }

        let id: String
        let summary: String?
        let status: String?
        let transparency: String?
        let start: When?
        let end: When?
        let hangoutLink: String?
        let conferenceData: ConferenceData?
        let attendees: [Attendee]?

        func normalised(accountEmail: String) -> CalendarEvent? {
            guard status != "cancelled" else { return nil }
            guard let startDate = start.flatMap(GoogleCalendarClient.date(from:)),
                  let endDate = end.flatMap(GoogleCalendarClient.date(from:))
            else { return nil }

            // "transparent" means the organiser marked it as free time, and a
            // meeting you declined shouldn't stop anyone booking you either.
            let declined = attendees?.first { $0.self_ == true }?.responseStatus == "declined"
            let blocks = transparency != "transparent" && !declined

            let link = hangoutLink ?? conferenceData?.entryPoints?
                .first { $0.entryPointType == "video" }?.uri

            return CalendarEvent(
                id: id,
                title: summary ?? "(no title)",
                start: startDate,
                end: endDate,
                meetLink: link,
                attendees: attendees?.compactMap(\.email) ?? [],
                accountEmail: accountEmail,
                blocksTime: blocks
            )
        }
    }

    private static func date(from when: Event.When) -> Date? {
        if let stamp = when.dateTime { return iso.date(from: stamp) ?? isoPlain.date(from: stamp) }
        // All-day events carry a bare date; treat them as starting at midnight.
        if let day = when.date { return dayOnly.date(from: day) }
        return nil
    }

    private static let iso: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let isoPlain: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    private static let dayOnly: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()
}

/// Fetches and merges events across every connected account.
@MainActor
final class CalendarStore: ObservableObject {
    static let shared = CalendarStore()

    @Published private(set) var events: [CalendarEvent] = []
    @Published private(set) var isLoading = false
    @Published var lastError: String?

    func reload(accounts: [GoogleAccount], from start: Date, to end: Date) async {
        let enabled = accounts.filter(\.isEnabled)
        guard !enabled.isEmpty else { events = []; return }

        isLoading = true
        defer { isLoading = false }

        var collected: [CalendarEvent] = []
        var failures: [String] = []

        for account in enabled {
            do {
                let found = try await GoogleCalendarClient(account: account).events(from: start, to: end)
                collected.append(contentsOf: found)
                account.lastSyncedAt = .now
                account.lastError = nil
            } catch {
                account.lastError = error.localizedDescription
                failures.append("\(account.email): \(error.localizedDescription)")
            }
        }

        events = collected.sorted { $0.start < $1.start }
        lastError = failures.isEmpty ? nil : failures.joined(separator: "\n")
    }

    /// Records an event we just created so it counts as busy straight away.
    ///
    /// Without this, anything computing free slots from the list loaded at the
    /// start of a batch keeps offering a slot that has just been taken — which
    /// is how two people end up booked into the same half hour.
    func add(_ event: CalendarEvent) {
        guard !events.contains(where: { $0.id == event.id }) else { return }
        events.append(event)
        events.sort { $0.start < $1.start }
    }

    /// Slots that don't collide with anything already on a calendar.
    func free(_ slots: [MeetingSlot]) -> [MeetingSlot] {
        let busy = events.filter(\.blocksTime)
        return slots.filter { slot in
            !busy.contains { $0.overlaps(start: slot.start, end: slot.end) }
        }
    }
}
#endif
