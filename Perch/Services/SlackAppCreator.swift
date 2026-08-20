import SwiftUI

/// Creates the user's Slack app for them, via Slack's App Manifest API.
///
/// The old onboarding asked people to visit api.slack.com, paste a manifest,
/// and click through app creation. This collapses that to: paste one app
/// configuration token, and Perch creates the app — correct name, all twelve
/// scopes, no checkboxes — then opens the exact page where the user clicks
/// "Install to Workspace" and copies the resulting token.
///
/// Facts this design rests on (verified Aug 2026):
/// - `apps.manifest.create` takes the config token plus the manifest as a
///   JSON-ENCODED STRING in a `manifest` field, and returns `app_id` and a
///   `credentials` object (client_id / client_secret).
/// - Creating and dashboard-installing a single-workspace app does NOT touch
///   public distribution, so the app stays in Slack's internal class with
///   full-speed rate limits. Never enable public distribution.
/// - Slack's OAuth redirects are HTTPS-only with no loopback exception, so a
///   fully automatic token exchange needs a hosted bounce page — that's why
///   this flow ends with one manual token paste. The credentials returned at
///   creation are stored in the Keychain anyway: they cannot be re-fetched
///   later, and a future hosted-redirect upgrade will need them.
/// - Config tokens live 12 hours and are bound to one user + one WORKSPACE —
///   the app is created in whichever workspace was chosen at generation time.
enum SlackAppCreator {

    struct CreatedApp {
        let appID: String
        let clientID: String?
        let clientSecret: String?
        /// False when the Keychain refused the credential save — they cannot
        /// be re-fetched, so the UI should say so rather than stay silent.
        var credentialsBanked = true

        /// The page with both the "Install to Workspace" button and, after
        /// installing, the "User OAuth Token" — one page for the whole rest
        /// of the flow.
        var oauthPageURL: URL {
            URL(string: "https://api.slack.com/apps/\(appID)/oauth")!
        }
    }

    /// Where users generate an app configuration token (the section titled
    /// "Your App Configuration Tokens", below the app list).
    static let configTokenPageURL = URL(string: "https://api.slack.com/apps")!

    // MARK: - The manifest

    /// Canonical manifest, kept in sync with setup/slack-app-manifest.yaml and
    /// the manual copy in WelcomeView. Deliberately has NO bot_user: with only
    /// user scopes a bot is not required, and including one plants an unwanted
    /// bot presence in the workspace.
    static let manifest: [String: Any] = [
        "display_information": [
            "name": "Perch",
            "description": "Tells you who on your team is waiting on you.",
            "background_color": "#2b2d42",
        ],
        "oauth_config": [
            "scopes": [
                "user": [
                    "channels:history", "channels:read",
                    "groups:history", "groups:read",
                    "im:history", "im:read",
                    "mpim:history", "mpim:read",
                    "users:read", "users:read.email",
                    "chat:write", "im:write",
                ],
            ],
        ],
        // All false so the granted xoxp token is non-expiring — token rotation
        // would break the paste-once experience.
        "settings": [
            "org_deploy_enabled": false,
            "socket_mode_enabled": false,
            "token_rotation_enabled": false,
        ],
    ]

    // MARK: - API

    static func create(configToken: String) async throws -> CreatedApp {
        let manifestData = try JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys])
        guard let manifestJSON = String(data: manifestData, encoding: .utf8) else {
            throw CreatorError.internalError
        }

        var request = URLRequest(url: URL(string: "https://slack.com/api/apps.manifest.create")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = formEncode([
            "token": configToken.trimmingCharacters(in: .whitespacesAndNewlines),
            "manifest": manifestJSON,
        ])

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw CreatorError.badResponse
        }

        let payload = try JSONDecoder().decode(CreateResponse.self, from: data)
        guard payload.ok, let appID = payload.appID else {
            throw CreatorError.from(payload)
        }

        // The credentials can never be re-fetched via the API. A future hosted
        // OAuth flow needs them, so bank them now — and say so if that fails.
        var banked = true
        if let clientID = payload.credentials?.clientID,
           let secret = payload.credentials?.clientSecret {
            do {
                try KeychainStore.save(
                    "\(clientID)\n\(secret)",
                    account: "slack.appcreds.\(appID)"
                )
            } catch {
                banked = false
            }
        }

        return CreatedApp(
            appID: appID,
            clientID: payload.credentials?.clientID,
            clientSecret: payload.credentials?.clientSecret,
            credentialsBanked: banked
        )
    }

    private static func formEncode(_ fields: [String: String]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return fields
            .map { key, value in
                let encoded = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
                return "\(key)=\(encoded)"
            }
            .joined(separator: "&")
            .data(using: .utf8) ?? Data()
    }

    // MARK: - Wire types

    fileprivate struct CreateResponse: Decodable {
        struct Credentials: Decodable {
            let clientID: String?
            let clientSecret: String?
            enum CodingKeys: String, CodingKey {
                case clientID = "client_id"
                case clientSecret = "client_secret"
            }
        }
        struct ManifestError: Decodable {
            let message: String?
            let pointer: String?
        }

        let ok: Bool
        let error: String?
        let appID: String?
        let credentials: Credentials?
        let errors: [ManifestError]?

        enum CodingKeys: String, CodingKey {
            case ok, error, credentials, errors
            case appID = "app_id"
        }
    }

    enum CreatorError: LocalizedError {
        case invalidToken
        case invalidManifest(String)
        case rateLimited
        case appLimitReached
        case api(String)
        case badResponse
        case internalError

        fileprivate static func from(_ response: CreateResponse) -> CreatorError {
            switch response.error {
            case "invalid_auth", "not_authed", "token_expired", "invalid_app_config_token":
                return .invalidToken
            case "invalid_manifest":
                let details = (response.errors ?? [])
                    .compactMap { e -> String? in
                        guard let message = e.message else { return nil }
                        return e.pointer.map { "\(message) (\($0))" } ?? message
                    }
                    .joined(separator: " · ")
                return .invalidManifest(details.isEmpty ? "unknown manifest problem" : details)
            case "ratelimited":
                return .rateLimited
            case "managed_app_limit_reached":
                return .appLimitReached
            case let other?:
                return .api(other)
            case nil:
                return .badResponse
            }
        }

        var errorDescription: String? {
            switch self {
            case .invalidToken:
                return "That configuration token is invalid or expired — they only last 12 hours. Generate a fresh one and paste it again."
            case .invalidManifest(let detail):
                return "Slack rejected the app configuration: \(detail)"
            case .rateLimited:
                return "Slack is rate limiting. Wait a minute and try again."
            case .appLimitReached:
                return "This workspace has reached its app limit — remove an unused app at api.slack.com/apps first."
            case .api(let code):
                return "Slack error: \(code)"
            case .badResponse, .internalError:
                return "Couldn't read Slack's response. Try again."
            }
        }
    }
}

// MARK: - Reusable UI

/// The "create my Slack app for me" flow, embedded by both the first-run
/// wizard and the settings sheet. Ends at the point where the host view's own
/// token field takes over: the user copies the xoxp token from the page this
/// opens, and pastes it where they were already going to paste it.
struct SlackAppCreatorSection: View {
    @Environment(\.openURL) private var openURL

    private enum Phase: Equatable {
        case idle
        case creating
        case created(appID: String)
    }

    @State private var configToken = ""
    @State private var phase = Phase.idle
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch phase {
            case .idle, .creating:
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Text("1.").font(.caption.weight(.bold)).foregroundStyle(.secondary)
                        Link("Open Slack's token page", destination: SlackAppCreator.configTokenPageURL)
                            .font(.callout)
                    }
                    Text("Scroll to **Your App Configuration Tokens**, click **Generate Token**, and pick the workspace — the app is created in the workspace you choose. Copy the token (starts `xoxe`).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 6) {
                        Text("2.").font(.caption.weight(.bold)).foregroundStyle(.secondary)
                        SecureField("xoxe.xoxp-…", text: $configToken)
                    }

                    Button {
                        createApp()
                    } label: {
                        HStack(spacing: 6) {
                            if phase == .creating { ProgressView().controlSize(.small) }
                            Text(phase == .creating ? "Creating your Slack app…" : "Create my Slack app")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(phase == .creating || configToken.trimmingCharacters(in: .whitespaces).isEmpty)
                }

            case .created(let appID):
                VStack(alignment: .leading, spacing: 8) {
                    Label("App created — all permissions set", systemImage: "checkmark.seal.fill")
                        .foregroundStyle(.green)
                        .font(.callout)
                    Text("A browser page just opened. Click **Install to Workspace**, then **Allow**. The **User OAuth Token** (starts `xoxp`) appears on that same page — copy it and paste it below.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Reopen the install page") {
                        openURL(URL(string: "https://api.slack.com/apps/\(appID)/oauth")!)
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                }
            }

            if let error {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func createApp() {
        phase = .creating
        error = nil
        let token = configToken

        Task {
            do {
                let app = try await SlackAppCreator.create(configToken: token)
                configToken = ""
                phase = .created(appID: app.appID)
                if !app.credentialsBanked {
                    error = "The app was created, but its credentials couldn't be saved to the Keychain — future automatic sign-in upgrades won't cover this app."
                }
                openURL(app.oauthPageURL)
            } catch {
                phase = .idle
                self.error = error.localizedDescription
            }
        }
    }
}
