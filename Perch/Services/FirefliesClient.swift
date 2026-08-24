import Foundation

/// Read-only client for the Fireflies.ai GraphQL API — pulls the meeting
/// transcripts Fireflies records, plus the AI summary and action items it
/// already derives from each. Perch turns those into a recap and tasks.
///
/// The API key lives in the Keychain (`Self.keychainAccount`); nothing is
/// stored in the clear. Fireflies is queried on demand (an import), never in a
/// tight loop, so it stays well inside rate limits.
struct FirefliesClient {
    static let keychainAccount = "fireflies.apiKey"
    private static let endpoint = URL(string: "https://api.fireflies.ai/graphql")!

    let apiKey: String

    enum FirefliesError: LocalizedError {
        case noKey
        case http(Int, String?)
        case graphQL(String)
        case badResponse

        var errorDescription: String? {
            switch self {
            case .noKey: return "Add your Fireflies API key first (Fireflies → Settings → Developer)."
            case .http(let code, let body): return "Fireflies returned HTTP \(code)\(body.map { ": \($0)" } ?? "")."
            case .graphQL(let message): return "Fireflies: \(message)"
            case .badResponse: return "Couldn't read Fireflies' response."
            }
        }
    }

    /// One recorded meeting, with the fields Perch needs to build a recap.
    struct Transcript: Decodable {
        let id: String
        let title: String?
        let date: Double?          // epoch milliseconds
        let duration: Double?      // minutes
        let transcript_url: String?
        let meeting_attendees: [Attendee]?
        let summary: Summary?

        struct Attendee: Decodable { let name: String?; let email: String? }
        struct Summary: Decodable {
            let overview: String?
            let action_items: String?   // Fireflies returns this as one string
            let keywords: [String]?
        }

        var meetingDate: Date? { date.map { Date(timeIntervalSince1970: $0 / 1000) } }
        var attendeeNames: [String] { (meeting_attendees ?? []).compactMap { $0.name ?? $0.email } }
    }

    /// Most recent transcripts, newest first.
    func recentTranscripts(limit: Int = 25) async throws -> [Transcript] {
        let query = """
        query Transcripts($limit: Int) {
          transcripts(limit: $limit) {
            id title date duration transcript_url
            meeting_attendees { name email }
            summary { overview action_items keywords }
          }
        }
        """
        let payload: [String: Any] = ["query": query, "variables": ["limit": limit]]

        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "POST"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw FirefliesError.badResponse }
        guard http.statusCode == 200 else {
            throw FirefliesError.http(http.statusCode, String(data: data, encoding: .utf8)?.prefix(200).description)
        }

        // GraphQL puts errors in the body even on a 200.
        struct Envelope: Decodable {
            let data: DataField?
            let errors: [GQLError]?
            struct DataField: Decodable { let transcripts: [Transcript]? }
            struct GQLError: Decodable { let message: String }
        }
        let envelope = try JSONDecoder().decode(Envelope.self, from: data)
        if let message = envelope.errors?.first?.message { throw FirefliesError.graphQL(message) }
        return envelope.data?.transcripts ?? []
    }

    /// Splits Fireflies' `action_items` string into individual, actionable
    /// lines. Fireflies formats it as markdown — often "**Owner**" headers
    /// followed by bullet lines — so we track the current owner and attach it.
    static func parseActionItems(_ raw: String?) -> [(title: String, owner: String?)] {
        guard let raw, !raw.isEmpty else { return [] }
        var items: [(String, String?)] = []
        var owner: String?

        for rawLine in raw.split(separator: "\n") {
            var line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }

            // "**Name**" or "Name:" on its own line sets the owner for the
            // bullets that follow.
            if let name = ownerHeader(line) { owner = name; continue }

            // Strip a leading bullet / number.
            for prefix in ["- ", "• ", "* ", "– "] where line.hasPrefix(prefix) {
                line = String(line.dropFirst(prefix.count)); break
            }
            if let dot = line.firstIndex(of: "."), line[line.startIndex..<dot].allSatisfy(\.isNumber) {
                line = String(line[line.index(after: dot)...]).trimmingCharacters(in: .whitespaces)
            }
            line = line.replacingOccurrences(of: "**", with: "").trimmingCharacters(in: .whitespaces)
            if line.count > 2 { items.append((line, owner)) }
        }
        return items
    }

    private static func ownerHeader(_ line: String) -> String? {
        let stripped = line.replacingOccurrences(of: "**", with: "").trimmingCharacters(in: .whitespaces)
        // A short line with no verb-y bullet, ending in ":" or fully bold, is a name header.
        if line.hasPrefix("**"), line.hasSuffix("**"), !stripped.isEmpty, stripped.count < 40 { return stripped }
        if stripped.hasSuffix(":"), stripped.count < 40, !stripped.contains(" the ") {
            return String(stripped.dropLast())
        }
        return nil
    }
}
