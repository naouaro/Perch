import SwiftUI
import SwiftData

/// How much of a workspace to read when building the transcript. Narrower
/// scopes mean fewer API calls, less noise, and a cheaper model call.
enum SlackChannelScope: Int, Codable, CaseIterable, Identifiable {
    case directMessages = 0
    case directAndPrivate = 1
    case everything = 2

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .directMessages:   return "DMs only"
        case .directAndPrivate: return "DMs + private channels"
        case .everything:       return "Everything I'm in"
        }
    }

    /// The `types` parameter for `users.conversations`.
    var slackTypes: String {
        switch self {
        case .directMessages:   return "im,mpim"
        case .directAndPrivate: return "im,mpim,private_channel"
        case .everything:       return "im,mpim,private_channel,public_channel"
        }
    }
}

/// One connected Slack workspace.
///
/// The OAuth token itself is **not** stored here — it lives in the Keychain
/// under `tokenKey`, so the SwiftData store never contains a credential.
@Model
final class SlackAccount {
    /// Slack's team ID (`T…`). Used to recognize a re-connected workspace.
    var teamID: String = ""
    var teamName: String = ""
    /// The user the token belongs to — the "you" in "waiting on you".
    var authedUserID: String = ""
    var authedUserName: String = ""
    /// Keychain lookup key for this account's token.
    var tokenKey: String = ""
    var isEnabled: Bool = true
    var scopeRaw: Int = SlackChannelScope.directAndPrivate.rawValue
    var lastSyncedAt: Date?
    var lastSyncError: String?
    var createdAt: Date = Date.now

    /// Teammates seen in this workspace. Removing the account removes them.
    /// Optional because CloudKit requires every relationship to be optional;
    /// read through `allMembers` for the non-optional view.
    @Relationship(deleteRule: .cascade, inverse: \TeamMember.account)
    var members: [TeamMember]? = []

    init(
        teamID: String,
        teamName: String,
        authedUserID: String,
        authedUserName: String,
        tokenKey: String,
        isEnabled: Bool = true,
        scope: SlackChannelScope = .directAndPrivate,
        createdAt: Date = .now
    ) {
        self.teamID = teamID
        self.teamName = teamName
        self.authedUserID = authedUserID
        self.authedUserName = authedUserName
        self.tokenKey = tokenKey
        self.isEnabled = isEnabled
        self.scopeRaw = scope.rawValue
        self.createdAt = createdAt
    }

    var scope: SlackChannelScope {
        get { SlackChannelScope(rawValue: scopeRaw) ?? .directAndPrivate }
        set { scopeRaw = newValue.rawValue }
    }

    var allMembers: [TeamMember] { members ?? [] }

    /// Members with a status worth showing, most actionable first.
    var sortedMembers: [TeamMember] {
        allMembers.sorted {
            $0.statusRaw != $1.statusRaw
                ? $0.statusRaw < $1.statusRaw
                : $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
        }
    }
}
