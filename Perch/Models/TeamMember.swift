import SwiftUI
import SwiftData

/// What a teammate's named time actually refers to. A start date and a
/// delivery date deserve different follow-ups.
enum PromiseKind: String, Codable {
    case completion
    case start
    case update

    var verb: String {
        switch self {
        case .completion: return "finishes"
        case .start:      return "starts"
        case .update:     return "reports back"
        }
    }

    var symbol: String {
        switch self {
        case .completion: return "hourglass"
        case .start:      return "play.circle"
        case .update:     return "bubble.left"
        }
    }
}

/// A teammate in a connected workspace, plus the most recent status the model
/// inferred for them. Only the *derived* status is persisted — raw Slack
/// message text is used to build the prompt and then discarded.
@Model
final class TeamMember {
    var slackUserID: String = ""
    var displayName: String = ""
    var realName: String = ""
    var avatarURL: String?
    /// From Slack, when `users:read.email` is granted. Used to invite them.
    var email: String?
    /// Untracked members are fetched but hidden from the board.
    var isTracked: Bool = true

    var statusRaw: Int = MemberStatus.unknown.rawValue
    var headline: String = ""
    var detail: String = ""
    var evidence: [String] = []
    var confidenceRaw: String = StatusConfidence.low.rawValue
    /// True when the model judged that they're blocked specifically on you.
    var waitingOnMe: Bool = false
    /// The model's read on whether clearing this needs scheduled work.
    var needsTask: Bool = false
    /// Every distinct task from their request(s), so one message asking for
    /// several things becomes several tasks. `suggestedTask` is the first.
    var suggestedTasks: [String] = []
    /// Its suggested title for that work.
    var suggestedTask: String = ""
    /// They asked for time with you rather than an answer.
    var wantsMeeting: Bool = false
    var meetingTopic: String = ""

    /// Timestamp of their most recent message inside the analyzed window.
    var lastMessageAt: Date?
    /// When *you* last wrote to them in a direct message. Compared against
    /// `lastMessageAt`, this settles most "have I already answered?" questions.
    var lastReplyFromMeAt: Date?
    var statusUpdatedAt: Date?
    /// When you last asked them what they're working on.
    var lastCheckInAt: Date?
    /// When you last asked how long something would take.
    var lastEtaAskAt: Date?
    /// A deadline they committed to, resolved from their own words.
    var promisedAt: Date?
    /// The words they used, kept so the commitment is auditable and so the
    /// claim can be checked against the transcript before it's trusted.
    var promisedQuote: String = ""
    /// completion · start · update
    var promisedKindRaw: String = ""

    var account: SlackAccount?

    init(
        slackUserID: String,
        displayName: String,
        realName: String,
        avatarURL: String? = nil,
        isTracked: Bool = true,
        status: MemberStatus = .unknown,
        headline: String = "",
        detail: String = "",
        evidence: [String] = [],
        confidence: StatusConfidence = .low,
        waitingOnMe: Bool = false
    ) {
        self.slackUserID = slackUserID
        self.displayName = displayName
        self.realName = realName
        self.avatarURL = avatarURL
        self.isTracked = isTracked
        self.statusRaw = status.rawValue
        self.headline = headline
        self.detail = detail
        self.evidence = evidence
        self.confidenceRaw = confidence.rawValue
        self.waitingOnMe = waitingOnMe
    }

    var status: MemberStatus {
        get { MemberStatus(rawValue: statusRaw) ?? .unknown }
        set { statusRaw = newValue.rawValue }
    }

    var confidence: StatusConfidence {
        get { StatusConfidence(rawValue: confidenceRaw) ?? .low }
        set { confidenceRaw = newValue.rawValue }
    }

    /// Best available human name.
    var bestName: String {
        if !realName.isEmpty { return realName }
        if !displayName.isEmpty { return displayName }
        return slackUserID
    }

    /// What they said would happen at `promisedAt`.
    var promisedKind: PromiseKind { PromiseKind(rawValue: promisedKindRaw) ?? .completion }

    /// Deep link that opens this person's DM in the Slack app.
    var slackURL: URL? {
        guard let teamID = account?.teamID else { return nil }
        return URL(string: "slack://user?team=\(teamID)&id=\(slackUserID)")
    }

    /// Title for a task created off the back of this status.
    var followUpTitle: String {
        let subject = headline.isEmpty ? status.title : headline
        return waitingOnMe
            ? "Reply to \(bestName): \(subject)"
            : "Follow up with \(bestName): \(subject)"
    }

    /// Two-letter fallback for the avatar circle.
    var initials: String {
        let parts = bestName
            .split(separator: " ")
            .prefix(2)
            .compactMap { $0.first.map(String.init) }
        return parts.isEmpty ? "?" : parts.joined().uppercased()
    }
}
