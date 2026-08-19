import Foundation

// MARK: - Wire types

struct SlackAuth: Decodable {
    let team: String
    let teamID: String
    let user: String
    let userID: String

    enum CodingKeys: String, CodingKey {
        case team
        case teamID = "team_id"
        case user
        case userID = "user_id"
    }
}

struct SlackUser: Decodable {
    struct Profile: Decodable {
        let displayName: String?
        let realName: String?
        let image72: String?
        /// Requires the `users:read.email` scope; nil without it.
        let email: String?

        enum CodingKeys: String, CodingKey {
            case displayName = "display_name"
            case realName = "real_name"
            case image72 = "image_72"
            case email
        }
    }

    let id: String
    let name: String?
    let realName: String?
    let deleted: Bool?
    let isBot: Bool?
    let profile: Profile?

    enum CodingKeys: String, CodingKey {
        case id, name, deleted, profile
        case realName = "real_name"
        case isBot = "is_bot"
    }

    /// Real people only — bots, apps, and deactivated accounts add noise
    /// without telling you anything about your team.
    var isHuman: Bool {
        (deleted != true) && (isBot != true) && id != "USLACKBOT"
    }

    var bestDisplayName: String {
        profile?.displayName.flatMap { $0.isEmpty ? nil : $0 } ?? name ?? id
    }

    var bestRealName: String {
        realName ?? profile?.realName ?? bestDisplayName
    }

    var email: String? { profile?.email }

    /// Placeholder for a sender we couldn't look up. Showing an opaque ID is
    /// far better than dropping the person and their request entirely.
    init(unknownID: String) {
        self.id = unknownID
        self.name = unknownID
        self.realName = "Unknown member (\(unknownID))"
        self.deleted = false
        self.isBot = false
        self.profile = nil
    }

    /// Memberwise init isn't synthesised once a custom one exists.
    init(id: String, name: String?, realName: String?, deleted: Bool?, isBot: Bool?, profile: Profile?) {
        self.id = id
        self.name = name
        self.realName = realName
        self.deleted = deleted
        self.isBot = isBot
        self.profile = profile
    }
}

struct SlackConversation: Decodable {
    let id: String
    let name: String?
    let isIM: Bool?
    let isMPIM: Bool?
    let isPrivate: Bool?
    let isArchived: Bool?
    /// Present on IMs: the other person in the conversation.
    let user: String?

    enum CodingKeys: String, CodingKey {
        case id, name, user
        case isIM = "is_im"
        case isMPIM = "is_mpim"
        case isPrivate = "is_private"
        case isArchived = "is_archived"
    }

    var isDirect: Bool { isIM == true || isMPIM == true }
}

struct SlackMessage: Decodable {
    struct Attachment: Decodable {
        let fallback: String?
        let text: String?
        let title: String?
    }
    struct File: Decodable {
        let name: String?
        let title: String?
    }

    let type: String?
    let subtype: String?
    let user: String?
    let botID: String?
    let text: String?
    let attachments: [Attachment]?
    let files: [File]?
    let ts: String
    let threadTS: String?
    let replyCount: Int?
    let latestReply: String?

    enum CodingKeys: String, CodingKey {
        case type, subtype, user, text, ts, attachments, files
        case botID = "bot_id"
        case threadTS = "thread_ts"
        case replyCount = "reply_count"
        case latestReply = "latest_reply"
    }

    var date: Date { SlackClient.date(fromTS: ts) }

    /// Housekeeping events carry no signal about what anyone is working on.
    ///
    /// This is a denylist on purpose: the previous allowlist ("no subtype, or
    /// thread_broadcast/file_share") silently discarded ordinary messages that
    /// happen to carry any other subtype, which is exactly how a real request
    /// goes missing.
    private static let noiseSubtypes: Set<String> = [
        "channel_join", "channel_leave", "channel_topic", "channel_purpose",
        "channel_name", "channel_archive", "channel_unarchive",
        "group_join", "group_leave", "group_topic", "group_purpose", "group_name",
        "bot_message", "message_deleted", "pinned_item", "unpinned_item",
        "reminder_add", "bot_add", "bot_remove"
    ]

    /// Readable content, wherever Slack put it. A screenshot with no caption or
    /// a Block Kit message carries empty `text`, and treating those as blank
    /// made real messages disappear.
    var bodyText: String {
        let base = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !base.isEmpty { return base }
        if let fromAttachment = attachments?
            .compactMap({ $0.fallback ?? $0.text ?? $0.title })
            .first(where: { !$0.isEmpty }) {
            return fromAttachment
        }
        if let file = files?
            .compactMap({ $0.title ?? $0.name })
            .first(where: { !$0.isEmpty }) {
            return "[shared a file: \(file)]"
        }
        return ""
    }

    var isSubstantive: Bool {
        guard botID == nil, let user, !user.isEmpty else { return false }
        if let subtype, Self.noiseSubtypes.contains(subtype) { return false }
        return !bodyText.isEmpty
    }
}

// MARK: - Errors

enum SlackError: LocalizedError {
    case api(String)
    case http(Int)
    case rateLimited
    case badResponse

    var errorDescription: String? {
        switch self {
        case .api(let code):
            switch code {
            case "invalid_auth", "not_authed", "token_revoked":
                return "Slack rejected the token. Reinstall the app in your workspace and paste a fresh one."
            case "missing_scope", "not_allowed_token_type":
                return """
                    The token is missing a required scope. To send messages, add \
                    chat:write and im:write to your Slack app's User Token Scopes, \
                    reinstall it, and paste the new token.
                    """
            case "cannot_dm_bot":
                return "You can't send a direct message to that account."
            case "restricted_action", "no_permission":
                return "Your Slack workspace policy blocked that message."
            case "account_inactive":
                return "That Slack account is deactivated."
            default:
                return "Slack error: \(code)"
            }
        case .http(let status):    return "Slack returned HTTP \(status)."
        case .rateLimited:         return "Slack is rate limiting this token. Try again in a minute."
        case .badResponse:         return "Could not read Slack's response."
        }
    }
}

// MARK: - Client

/// Thin async wrapper over the handful of Slack Web API read methods this
/// feature needs. An actor so the retry/backoff state stays serialized and we
/// never hammer a rate-limited workspace from two tasks at once.
actor SlackClient {
    private let token: String
    private let session: URLSession

    private static let base = URL(string: "https://slack.com/api/")!

    init(token: String) {
        self.token = token
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.httpAdditionalHeaders = ["Accept": "application/json"]
        self.session = URLSession(configuration: configuration)
    }

    static func date(fromTS ts: String) -> Date {
        Date(timeIntervalSince1970: Double(ts) ?? 0)
    }

    static func ts(from date: Date) -> String {
        String(format: "%.6f", date.timeIntervalSince1970)
    }

    // MARK: Endpoints

    func authTest() async throws -> SlackAuth {
        try await call("auth.test", parameters: [:], as: AuthEnvelope.self).auth
    }

    /// Everyone in the workspace, bots and deactivated accounts filtered out.
    func humans() async throws -> [SlackUser] {
        var results: [SlackUser] = []
        var cursor: String?
        for _ in 0..<10 {
            var parameters = ["limit": "200"]
            parameters["cursor"] = cursor
            let page = try await call("users.list", parameters: parameters, as: UsersEnvelope.self)
            results.append(contentsOf: page.members)
            guard let next = page.responseMetadata?.nextCursor, !next.isEmpty else { break }
            cursor = next
        }
        return results.filter(\.isHuman)
    }

    /// Fetches one user by ID. Used for senders missing from `users.list` —
    /// guests, external Slack Connect contacts, or anyone past its page cap.
    func userInfo(id: String) async throws -> SlackUser {
        try await call("users.info", parameters: ["user": id], as: UserEnvelope.self).user
    }

    /// Conversations the token's own user belongs to.
    func conversations(scope: SlackChannelScope) async throws -> [SlackConversation] {
        var results: [SlackConversation] = []
        var cursor: String?
        for _ in 0..<10 {
            var parameters = [
                "types": scope.slackTypes,
                "exclude_archived": "true",
                "limit": "200"
            ]
            parameters["cursor"] = cursor
            let page = try await call("users.conversations", parameters: parameters, as: ConversationsEnvelope.self)
            results.append(contentsOf: page.channels)
            guard let next = page.responseMetadata?.nextCursor, !next.isEmpty else { break }
            cursor = next
        }
        return results.filter { $0.isArchived != true }
    }

    func history(channel: String, since: Date, limit: Int = 200) async throws -> [SlackMessage] {
        let page = try await call(
            "conversations.history",
            parameters: [
                "channel": channel,
                "oldest": Self.ts(from: since),
                "limit": String(limit)
            ],
            as: MessagesEnvelope.self
        )
        return page.messages
    }

    /// Opens (or reuses) the 1:1 DM channel with a user. Needs `im:write`.
    func openDM(userID: String) async throws -> String {
        let response = try await post("conversations.open", body: ["users": userID], as: OpenEnvelope.self)
        return response.channel.id
    }

    /// Posts a message. With a user token this sends **as you**, so it reads as
    /// a normal DM rather than a bot notification. Needs `chat:write`.
    @discardableResult
    func postMessage(channel: String, text: String) async throws -> String {
        let response = try await post(
            "chat.postMessage",
            body: ["channel": channel, "text": text],
            as: PostEnvelope.self
        )
        return response.ts
    }

    /// DMs a user, preferring the explicit channel open and falling back to
    /// addressing them by ID — which works with only `chat:write` on many
    /// workspaces, so a missing `im:write` isn't automatically fatal.
    @discardableResult
    func sendDirectMessage(to userID: String, text: String) async throws -> String {
        do {
            let channel = try await openDM(userID: userID)
            return try await postMessage(channel: channel, text: text)
        } catch SlackError.api(let code) where code == "missing_scope" || code == "not_allowed_token_type" {
            return try await postMessage(channel: userID, text: text)
        }
    }

    func replies(channel: String, threadTS: String, limit: Int = 100) async throws -> [SlackMessage] {
        let page = try await call(
            "conversations.replies",
            parameters: [
                "channel": channel,
                "ts": threadTS,
                "limit": String(limit)
            ],
            as: MessagesEnvelope.self
        )
        // The first element is the thread parent, already in `history`.
        return Array(page.messages.dropFirst())
    }

    // MARK: Transport

    /// Slack's write methods want JSON bodies, unlike the read methods above.
    private func post<T: Decodable>(
        _ method: String,
        body: [String: Any],
        as type: T.Type
    ) async throws -> T {
        var request = URLRequest(url: Self.base.appendingPathComponent(method))
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw SlackError.badResponse }
        if http.statusCode == 429 { throw SlackError.rateLimited }
        guard http.statusCode == 200 else { throw SlackError.http(http.statusCode) }

        let status = try JSONDecoder().decode(StatusEnvelope.self, from: data)
        guard status.ok else { throw SlackError.api(status.error ?? "unknown_error") }
        return try JSONDecoder().decode(T.self, from: data)
    }

    private func call<T: Decodable>(
        _ method: String,
        parameters: [String: String?],
        as type: T.Type
    ) async throws -> T {
        var components = URLComponents(
            url: Self.base.appendingPathComponent(method),
            resolvingAgainstBaseURL: false
        )
        components?.queryItems = parameters
            .compactMap { key, value in value.map { URLQueryItem(name: key, value: $0) } }
            .sorted { $0.name < $1.name }

        guard let url = components?.url else { throw SlackError.badResponse }

        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        for attempt in 0..<3 {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw SlackError.badResponse }

            if http.statusCode == 429 || (500..<600).contains(http.statusCode) {
                guard attempt < 2 else {
                    throw http.statusCode == 429 ? SlackError.rateLimited : SlackError.http(http.statusCode)
                }
                let retryAfter = http.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init) ?? 2
                try await Task.sleep(nanoseconds: UInt64(min(retryAfter, 30) * 1_000_000_000))
                continue
            }

            guard http.statusCode == 200 else { throw SlackError.http(http.statusCode) }

            let status = try JSONDecoder().decode(StatusEnvelope.self, from: data)
            guard status.ok else { throw SlackError.api(status.error ?? "unknown_error") }

            return try JSONDecoder().decode(T.self, from: data)
        }

        throw SlackError.rateLimited
    }
}

// MARK: - Envelopes

private struct StatusEnvelope: Decodable {
    let ok: Bool
    let error: String?
}

private struct ResponseMetadata: Decodable {
    let nextCursor: String?
    enum CodingKeys: String, CodingKey { case nextCursor = "next_cursor" }
}

private struct AuthEnvelope: Decodable {
    let team: String
    let teamID: String
    let user: String
    let userID: String

    enum CodingKeys: String, CodingKey {
        case team, user
        case teamID = "team_id"
        case userID = "user_id"
    }

    var auth: SlackAuth {
        SlackAuth(team: team, teamID: teamID, user: user, userID: userID)
    }
}

private struct UserEnvelope: Decodable {
    let user: SlackUser
}

private struct UsersEnvelope: Decodable {
    let members: [SlackUser]
    let responseMetadata: ResponseMetadata?
    enum CodingKeys: String, CodingKey {
        case members
        case responseMetadata = "response_metadata"
    }
}

private struct ConversationsEnvelope: Decodable {
    let channels: [SlackConversation]
    let responseMetadata: ResponseMetadata?
    enum CodingKeys: String, CodingKey {
        case channels
        case responseMetadata = "response_metadata"
    }
}

private struct MessagesEnvelope: Decodable {
    let messages: [SlackMessage]
}

private struct OpenEnvelope: Decodable {
    struct Channel: Decodable { let id: String }
    let channel: Channel
}

private struct PostEnvelope: Decodable {
    let ts: String
}
