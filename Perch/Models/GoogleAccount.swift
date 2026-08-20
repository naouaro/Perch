import Foundation
import SwiftData

/// One connected Google account.
///
/// Several can be connected at once, which is the point: a workspace's Slack
/// identity usually maps to a work Google account, and people commonly have
/// more than one. Matching is by email — `emailMatches` is how a Slack
/// teammate's address is resolved to the calendar that should host the meeting.
///
/// Only the refresh token is secret and it lives in the Keychain under
/// `tokenKey`; nothing sensitive is stored here.
@Model
final class GoogleAccount {
    /// Google's stable subject identifier for the user.
    var subject: String = ""
    var email: String = ""
    var displayName: String = ""
    /// Keychain lookup key for the refresh token.
    var tokenKey: String = ""
    var isEnabled: Bool = true
    /// Calendar to write to. "primary" unless the user picks another.
    var calendarID: String = "primary"
    var lastSyncedAt: Date?
    var lastError: String?
    var createdAt: Date = Date.now

    init(
        subject: String,
        email: String,
        displayName: String,
        tokenKey: String,
        isEnabled: Bool = true,
        calendarID: String = "primary",
        createdAt: Date = .now
    ) {
        self.subject = subject
        self.email = email
        self.displayName = displayName
        self.tokenKey = tokenKey
        self.isEnabled = isEnabled
        self.calendarID = calendarID
        self.createdAt = createdAt
    }

    /// Case-insensitive match, since Slack and Google disagree about casing.
    func emailMatches(_ other: String?) -> Bool {
        guard let other, !other.isEmpty else { return false }
        return email.compare(other, options: .caseInsensitive) == .orderedSame
    }

    var domain: String {
        email.split(separator: "@").last.map(String.init) ?? ""
    }
}

/// A meeting on a connected calendar, normalised across accounts.
struct CalendarEvent: Identifiable, Hashable {
    let id: String
    let title: String
    let start: Date
    let end: Date
    let meetLink: String?
    let attendees: [String]
    /// Email of the account whose calendar this came from.
    let accountEmail: String
    /// Events the user declined or that are marked free don't block a slot.
    let blocksTime: Bool

    var timeLabel: String {
        "\(start.formatted(date: .omitted, time: .shortened))–\(end.formatted(date: .omitted, time: .shortened))"
    }

    func overlaps(start otherStart: Date, end otherEnd: Date) -> Bool {
        start < otherEnd && otherStart < end
    }
}
