import Foundation

/// The model's verdict on one teammate, exactly as constrained by the JSON
/// schema below.
struct MemberVerdict: Decodable {
    let slackUserID: String
    let status: String
    let headline: String
    let detail: String
    let waitingOnYou: Bool
    let confidence: String
    let evidence: [String]
    /// Whether clearing this needs scheduled work, or just a reply.
    let needsTask: Bool
    /// Imperative title for that work; empty when a reply suffices.
    let suggestedTask: String
    /// One title per DISTINCT thing they've asked you to do — so several
    /// requests in a single message become several tasks. Optional so an older
    /// model reply that omits it still decodes.
    let suggestedTasks: [String]?

    /// The distinct tasks, from the array when present, else the single one.
    var tasks: [String] {
        let list = (suggestedTasks ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if !list.isEmpty { return list }
        let single = suggestedTask.trimmingCharacters(in: .whitespacesAndNewlines)
        return single.isEmpty ? [] : [single]
    }
    /// They are asking for time with you, not just an answer.
    let meetingRequest: Bool
    /// What the meeting would be about, for the invite title.
    let meetingTopic: String
    /// The exact words in which they asked for time. Verified against the
    /// transcript before any booking happens — a claim that can't be quoted
    /// isn't a claim.
    let meetingRequestQuote: String
    /// ISO-8601 datetime they committed to, or empty.
    let promisedDeadline: String
    /// Their verbatim words expressing it.
    let promisedQuote: String
    /// What happens at that time: completion, start, or an update.
    let promisedKind: String

    enum CodingKeys: String, CodingKey {
        case slackUserID = "slack_user_id"
        case status, headline, detail, confidence, evidence
        case waitingOnYou = "waiting_on_you"
        case needsTask = "needs_task"
        case suggestedTask = "suggested_task"
        case suggestedTasks = "suggested_tasks"
        case meetingRequest = "meeting_request"
        case meetingTopic = "meeting_topic"
        case meetingRequestQuote = "meeting_request_quote"
        case promisedDeadline = "promised_deadline"
        case promisedQuote = "promised_quote"
        case promisedKind = "promised_kind"
    }
}

struct TeamStatusReport: Decodable {
    let members: [MemberVerdict]
}

/// Token accounting for the last run, so the Team tab can show what a refresh
/// actually cost.
struct ClaudeUsage: Decodable {
    let inputTokens: Int?
    let outputTokens: Int?
    let cacheReadInputTokens: Int?
    let cacheCreationInputTokens: Int?

    enum CodingKeys: String, CodingKey {
        case inputTokens = "input_tokens"
        case outputTokens = "output_tokens"
        case cacheReadInputTokens = "cache_read_input_tokens"
        case cacheCreationInputTokens = "cache_creation_input_tokens"
    }

    var totalInput: Int {
        (inputTokens ?? 0) + (cacheReadInputTokens ?? 0) + (cacheCreationInputTokens ?? 0)
    }
}

/// What a status read produced, whichever engine produced it.
struct TeamStatusResult {
    let report: TeamStatusReport
    let usage: ClaudeUsage?
    /// Dollar cost, when the engine reports one (Claude Code does; the raw
    /// API does not).
    var costUSD: Double?
}

/// Something that can turn a transcript into per-teammate statuses. Two
/// implementations: the Messages API over HTTP, and the Claude Code CLI.
protocol TeamStatusEngine {
    func analyze(system: String, transcript: String) async throws -> TeamStatusResult
}

enum ClaudeError: LocalizedError {
    case missingAPIKey
    case refused(String?)
    case http(Int, String?)
    case badResponse
    case decoding(String)

    var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return "Add your Anthropic API key in Team ▸ Settings before refreshing."
        case .refused(let explanation):
            return "Claude declined this request" + (explanation.map { ": \($0)" } ?? ".")
        case .http(let status, let message):
            if status == 401 { return "Claude rejected the credentials (401). Check Team ▸ Settings — an account token may have expired, in which case run `ant auth login` again." }
            if status == 429 { return "Claude API rate limit hit (429). Try again shortly." }
            return "Claude API returned HTTP \(status)" + (message.map { ": \($0)" } ?? ".")
        case .badResponse:
            return "Could not read Claude's response."
        case .decoding(let detail):
            return "Claude's response did not match the expected shape: \(detail)"
        }
    }
}

/// Calls the Anthropic Messages API directly over `URLSession`.
///
/// The response is constrained with `output_config.format` (structured
/// outputs), so the reply is guaranteed-valid JSON matching `statusSchema` —
/// no prompt-level "reply with only JSON" pleading, no brittle parsing.
struct ClaudeClient: TeamStatusEngine {
    /// Latest and most capable Claude model. Thinking is on by default here,
    /// and `max_tokens` caps thinking *plus* the reply — hence the headroom.
    static let model = "claude-opus-5"
    private static let endpoint = URL(string: "https://api.anthropic.com/v1/messages")!
    private static let maxTokens = 16_000

    /// Either a pasted API key or a short-lived OAuth token from the `ant`
    /// CLI — the two go in different headers.
    let credential: AnthropicCredential

    /// Reasoning depth. `medium` is a good fit for structured extraction like
    /// this; raise to `high` if the calls read as shallow on busy workspaces.
    var effort: String = "medium"

    func analyze(system: String, transcript: String) async throws -> TeamStatusResult {
        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 300
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        request.setValue("application/json", forHTTPHeaderField: "content-type")

        // Server-side fallback: if a safety classifier declines the request,
        // Anthropic re-runs it on the recommended fallback model in the same
        // call instead of handing back a refusal.
        var betas = ["server-side-fallback-2026-07-01"]

        switch credential {
        case .apiKey(let key):
            request.setValue(key, forHTTPHeaderField: "x-api-key")
        case .oauth(let token):
            // OAuth tokens ride `Authorization: Bearer`, never `x-api-key`,
            // and /v1/messages rejects them without this beta.
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            betas.append("oauth-2025-04-20")
        }

        request.setValue(betas.joined(separator: ","), forHTTPHeaderField: "anthropic-beta")

        let body: [String: Any] = [
            "model": Self.model,
            "max_tokens": Self.maxTokens,
            "fallbacks": "default",
            // The system prompt is stable across refreshes, so cache it: repeat
            // runs read it back at ~10% of input price.
            "system": [[
                "type": "text",
                "text": system,
                "cache_control": ["type": "ephemeral"]
            ]],
            "output_config": [
                "effort": effort,
                "format": ["type": "json_schema", "schema": Self.statusSchema]
            ],
            "messages": [["role": "user", "content": transcript]]
        ]

        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ClaudeError.badResponse }

        guard http.statusCode == 200 else {
            throw ClaudeError.http(http.statusCode, Self.errorMessage(in: data))
        }

        let message = try JSONDecoder().decode(MessageResponse.self, from: data)

        // Check the stop reason before touching `content` — a refusal can come
        // back with an empty content array.
        if message.stopReason == "refusal" {
            throw ClaudeError.refused(message.stopDetails?.explanation)
        }

        guard let json = message.content.first(where: { $0.type == "text" })?.text,
              let jsonData = json.data(using: .utf8)
        else { throw ClaudeError.badResponse }

        do {
            let report = try JSONDecoder().decode(TeamStatusReport.self, from: jsonData)
            return TeamStatusResult(report: report, usage: message.usage)
        } catch {
            throw ClaudeError.decoding(error.localizedDescription)
        }
    }

    // MARK: - Response shape

    private struct MessageResponse: Decodable {
        struct Block: Decodable {
            let type: String
            let text: String?
        }
        struct StopDetails: Decodable {
            let category: String?
            let explanation: String?
        }

        let content: [Block]
        let stopReason: String?
        let stopDetails: StopDetails?
        let usage: ClaudeUsage?

        enum CodingKeys: String, CodingKey {
            case content, usage
            case stopReason = "stop_reason"
            case stopDetails = "stop_details"
        }
    }

    private static func errorMessage(in data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let error = object["error"] as? [String: Any]
        else { return String(data: data, encoding: .utf8) }
        return error["message"] as? String
    }

    // MARK: - Output schema

    /// Structured-output schema. Every object needs `additionalProperties:
    /// false` and an explicit `required` list.
    static let statusSchema: [String: Any] = [
        "type": "object",
        "additionalProperties": false,
        "required": ["members"],
        "properties": [
            "members": [
                "type": "array",
                "items": [
                    "type": "object",
                    "additionalProperties": false,
                    "required": [
                        "slack_user_id", "status", "headline",
                        "detail", "waiting_on_you", "confidence", "evidence",
                        "needs_task", "suggested_task", "suggested_tasks",
                        "meeting_request", "meeting_topic", "meeting_request_quote",
                        "promised_deadline", "promised_quote", "promised_kind"
                    ],
                    "properties": [
                        "slack_user_id": [
                            "type": "string",
                            "description": "The teammate's Slack user ID, copied from the roster."
                        ],
                        "status": [
                            "type": "string",
                            "enum": MemberStatus.wireValues,
                            "description": "Their current state."
                        ],
                        "headline": [
                            "type": "string",
                            "description": "Under ten words: what they're on, or what they need from you."
                        ],
                        "detail": [
                            "type": "string",
                            "description": "One or two sentences of specifics."
                        ],
                        "waiting_on_you": [
                            "type": "boolean",
                            "description": "True only if they are blocked on something you owe them."
                        ],
                        "confidence": [
                            "type": "string",
                            "enum": StatusConfidence.wireValues,
                            "description": "How strongly the transcript supports this call."
                        ],
                        "evidence": [
                            "type": "array",
                            "description": "Up to three short verbatim quotes, each prefixed with the channel.",
                            "items": ["type": "string"]
                        ],
                        "needs_task": [
                            "type": "boolean",
                            "description": "True when clearing this takes scheduled work, not just a reply."
                        ],
                        "suggested_task": [
                            "type": "string",
                            "description": "The single most important task title, or an empty string. (suggested_tasks holds the full list.)"
                        ],
                        "suggested_tasks": [
                            "type": "array",
                            "description": "One imperative title (under ten words) per DISTINCT thing they've asked you to do. When one message contains several requests, split them into separate items here. Empty when a reply suffices.",
                            "items": ["type": "string"]
                        ],
                        "meeting_request": [
                            "type": "boolean",
                            "description": "True only when they are asking for synchronous time with you."
                        ],
                        "meeting_topic": [
                            "type": "string",
                            "description": "Short subject line for the meeting, or an empty string."
                        ],
                        "meeting_request_quote": [
                            "type": "string",
                            "description": "Verbatim words from the transcript asking for time. Empty unless meeting_request is true."
                        ],
                        "promised_deadline": [
                            "type": "string",
                            "description": "ISO-8601 datetime with offset that they committed to, e.g. 2026-08-21T15:00:00+03:00. Empty when they committed to nothing."
                        ],
                        "promised_quote": [
                            "type": "string",
                            "description": "Verbatim words expressing that commitment. Empty when there is none."
                        ],
                        "promised_kind": [
                            "type": "string",
                            "enum": ["completion", "start", "update", ""],
                            "description": "What happens at that time. Empty when there is no committed date."
                        ]
                    ]
                ]
            ]
        ]
    ]
}
