import Foundation
import SwiftData

/// A record of what Perch did about a meeting request, on your behalf.
///
/// Every automated action lands here — booked or declined — so nothing the app
/// did in your name is invisible. `seenAt` drives the unread badge.
@Model
final class MeetingBooking {
    enum Outcome: String, Codable {
        /// Slot found, event created, requester told.
        case booked
        /// No slot this week; requester asked for the agenda instead.
        case deferred
        /// Something went wrong; the requester was not messaged.
        case failed
    }

    var requesterSlackUserID: String = ""
    var requesterName: String = ""
    var requesterEmail: String?
    var workspaceName: String = ""
    var topic: String = ""
    var outcomeRaw: String = Outcome.failed.rawValue

    var start: Date?
    var end: Date?
    var meetLink: String?
    var calendarAccountEmail: String?
    /// Exactly what was sent to them, so you can see what they read.
    var messageSent: String?
    var failureReason: String?

    var createdAt: Date = Date.now
    var seenAt: Date?

    init(
        requesterSlackUserID: String,
        requesterName: String,
        requesterEmail: String? = nil,
        workspaceName: String,
        topic: String,
        outcome: Outcome,
        start: Date? = nil,
        end: Date? = nil,
        meetLink: String? = nil,
        calendarAccountEmail: String? = nil,
        messageSent: String? = nil,
        failureReason: String? = nil,
        createdAt: Date = .now
    ) {
        self.requesterSlackUserID = requesterSlackUserID
        self.requesterName = requesterName
        self.requesterEmail = requesterEmail
        self.workspaceName = workspaceName
        self.topic = topic
        self.outcomeRaw = outcome.rawValue
        self.start = start
        self.end = end
        self.meetLink = meetLink
        self.calendarAccountEmail = calendarAccountEmail
        self.messageSent = messageSent
        self.failureReason = failureReason
        self.createdAt = createdAt
    }

    var outcome: Outcome {
        get { Outcome(rawValue: outcomeRaw) ?? .failed }
        set { outcomeRaw = newValue.rawValue }
    }

    var isUnseen: Bool { seenAt == nil }

    var headline: String {
        switch outcome {
        case .booked:
            guard let start else { return "Booked with \(requesterName)" }
            return "\(requesterName) — \(start.formatted(.dateTime.weekday(.abbreviated).hour().minute()))"
        case .deferred:
            return "\(requesterName) — asked for the agenda"
        case .failed:
            return "\(requesterName) — booking failed"
        }
    }

    var symbol: String {
        switch outcome {
        case .booked:   return "checkmark.circle.fill"
        case .deferred: return "questionmark.circle.fill"
        case .failed:   return "exclamationmark.triangle.fill"
        }
    }
}
