import SwiftUI

/// What a teammate appears to be doing, inferred from their recent Slack
/// activity. `rawValue` doubles as the sort order, so the statuses that need
/// something from *you* float to the top of the Team tab.
enum MemberStatus: Int, Codable, CaseIterable, Identifiable {
    case waitingOnYou = 0
    case blocked = 1
    case working = 2
    case idle = 3
    case unknown = 4
    /// No recent Slack signal and nothing assigned — available to take work.
    /// Appended rather than inserted so previously stored raw values keep
    /// meaning; display order lives in `sortRank`.
    case available = 5

    var id: Int { rawValue }

    /// Display order: what needs you first, then who can take work.
    var sortRank: Int {
        switch self {
        case .waitingOnYou: return 0
        case .blocked:      return 1
        case .working:      return 2
        case .available:    return 3
        case .idle:         return 4
        case .unknown:      return 5
        }
    }

    var title: String {
        switch self {
        case .waitingOnYou: return "Waiting on you"
        case .blocked:      return "Blocked"
        case .working:      return "Working"
        case .idle:         return "Idle"
        case .unknown:      return "No signal"
        case .available:    return "Free"
        }
    }

    var color: Color {
        switch self {
        case .waitingOnYou: return .orange
        case .blocked:      return .red
        case .working:      return .green
        case .idle:         return .blue
        case .unknown:      return .gray
        case .available:    return .mint
        }
    }

    var symbol: String {
        switch self {
        case .waitingOnYou: return "hand.raised"
        case .blocked:      return "exclamationmark.octagon"
        case .working:      return "bolt.fill"
        case .idle:         return "moon.zzz"
        case .unknown:      return "questionmark"
        case .available:    return "person.badge.clock"
        }
    }

    /// The string the model emits in the `status` field of its JSON response.
    /// Kept separate from `rawValue` so the sort order can change without
    /// breaking the schema the model is constrained to.
    var wireValue: String {
        switch self {
        case .waitingOnYou: return "waiting_on_you"
        case .blocked:      return "blocked"
        case .working:      return "working"
        case .idle:         return "idle"
        case .unknown:      return "unknown"
        case .available:    return "available"
        }
    }

    /// Every value the model is allowed to return, for the JSON schema's `enum`.
    ///
    /// `available` is excluded deliberately: it's derived locally from "this
    /// person said nothing in the window", which the app knows for certain and
    /// the model would only be guessing at.
    static var wireValues: [String] {
        allCases.filter { $0 != .available }.map(\.wireValue)
    }

    static func from(wire: String) -> MemberStatus {
        allCases.first { $0.wireValue == wire } ?? .unknown
    }
}

/// How strongly the transcript backed up the model's call.
enum StatusConfidence: String, Codable, CaseIterable {
    case low
    case medium
    case high

    var title: String { rawValue.capitalized }

    static var wireValues: [String] { allCases.map(\.rawValue) }

    static func from(wire: String) -> StatusConfidence {
        StatusConfidence(rawValue: wire) ?? .low
    }
}
