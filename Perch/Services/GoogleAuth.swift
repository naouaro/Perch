#if os(macOS)
import Foundation
import CryptoKit
import Network
import AppKit

/// OAuth 2.0 for Google, using the installed-app flow: authorization code with
/// PKCE, redirected to a loopback address this app listens on.
///
/// Loopback rather than a custom URL scheme because the scheme would need to be
/// registered in an Info.plist the project doesn't have, and Google explicitly
/// supports `http://127.0.0.1:<port>` for desktop clients.
///
/// Each user supplies their **own** Google Cloud client credentials. That's
/// deliberate: a shared client ID in a public repo would be neither secret nor
/// safe, and Google's verification requirements are per-project.
enum GoogleAuth {
    static let clientIDKey = "googleClientID"
    static let clientSecretAccount = "google.client-secret"

    /// `calendar.events` covers both reading and writing events, which is all
    /// this app needs — it never touches calendar settings or sharing.
    static let scopes = [
        "openid",
        "email",
        "profile",
        "https://www.googleapis.com/auth/calendar.events"
    ]

    static var clientID: String {
        UserDefaults.standard.string(forKey: clientIDKey) ?? ""
    }

    static var clientSecret: String? {
        KeychainStore.read(account: clientSecretAccount)
    }

    static var isConfigured: Bool {
        !clientID.isEmpty && !(clientSecret ?? "").isEmpty
    }

    // MARK: - Sign in

    struct SignInResult {
        let subject: String
        let email: String
        let name: String
        let refreshToken: String
        let accessToken: String
        let expiresAt: Date
    }

    /// Opens the system browser, waits for the redirect, and exchanges the code.
    static func signIn() async throws -> SignInResult {
        guard isConfigured else { throw GoogleError.notConfigured }

        let verifier = randomURLSafeString(64)
        let challenge = codeChallenge(for: verifier)
        // CSRF guard: the callback must echo this exact value or it is
        // rejected — anyone can poke a localhost port while the flow is open.
        let state = randomURLSafeString(32)

        let listener = try LoopbackListener(expectedState: state)
        let port = try listener.start()
        let redirect = "http://127.0.0.1:\(port)"

        var components = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        components.queryItems = [
            .init(name: "client_id", value: clientID),
            .init(name: "redirect_uri", value: redirect),
            .init(name: "response_type", value: "code"),
            .init(name: "scope", value: scopes.joined(separator: " ")),
            .init(name: "code_challenge", value: challenge),
            .init(name: "code_challenge_method", value: "S256"),
            // Google only returns a refresh token when it is forced to.
            .init(name: "access_type", value: "offline"),
            .init(name: "prompt", value: "consent select_account"),
            .init(name: "state", value: state)
        ]
        guard let url = components.url else { throw GoogleError.notConfigured }

        NSWorkspace.shared.open(url)
        let code = try await listener.awaitCode()

        let tokens = try await exchange(code: code, verifier: verifier, redirect: redirect)
        guard let refresh = tokens.refreshToken else { throw GoogleError.noRefreshToken }
        let profile = try await userInfo(accessToken: tokens.accessToken)

        return SignInResult(
            subject: profile.sub,
            email: profile.email,
            name: profile.name ?? profile.email,
            refreshToken: refresh,
            accessToken: tokens.accessToken,
            expiresAt: Date().addingTimeInterval(TimeInterval(tokens.expiresIn ?? 3600))
        )
    }

    // MARK: - Access tokens

    /// Short-lived tokens, cached in memory only — the refresh token in the
    /// Keychain is the durable credential.
    private static var cache: [String: (token: String, expires: Date)] = [:]
    private static let cacheLock = NSLock()

    static func accessToken(for account: GoogleAccount) async throws -> String {
        cacheLock.lock()
        let hit = cache[account.tokenKey]
        cacheLock.unlock()
        if let hit, hit.expires > Date().addingTimeInterval(60) { return hit.token }

        guard isConfigured else { throw GoogleError.notConfigured }
        guard let refresh = KeychainStore.read(account: account.tokenKey) else {
            throw GoogleError.signedOut(account.email)
        }

        let tokens = try await refreshTokens(refreshToken: refresh)
        let expires = Date().addingTimeInterval(TimeInterval(tokens.expiresIn ?? 3600))

        cacheLock.lock()
        cache[account.tokenKey] = (tokens.accessToken, expires)
        cacheLock.unlock()
        return tokens.accessToken
    }

    static func forgetCachedToken(for account: GoogleAccount) {
        cacheLock.lock(); cache[account.tokenKey] = nil; cacheLock.unlock()
    }

    // MARK: - Token endpoints

    private struct TokenResponse: Decodable {
        let accessToken: String
        let refreshToken: String?
        let expiresIn: Int?

        enum CodingKeys: String, CodingKey {
            case accessToken = "access_token"
            case refreshToken = "refresh_token"
            case expiresIn = "expires_in"
        }
    }

    private static func exchange(code: String, verifier: String, redirect: String) async throws -> TokenResponse {
        try await postForm(to: "https://oauth2.googleapis.com/token", fields: [
            "client_id": clientID,
            "client_secret": clientSecret ?? "",
            "code": code,
            "code_verifier": verifier,
            "grant_type": "authorization_code",
            "redirect_uri": redirect
        ])
    }

    private static func refreshTokens(refreshToken: String) async throws -> TokenResponse {
        try await postForm(to: "https://oauth2.googleapis.com/token", fields: [
            "client_id": clientID,
            "client_secret": clientSecret ?? "",
            "refresh_token": refreshToken,
            "grant_type": "refresh_token"
        ])
    }

    private static func postForm(to urlString: String, fields: [String: String]) async throws -> TokenResponse {
        var request = URLRequest(url: URL(string: urlString)!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = fields
            .map { "\($0.key)=\(percentEncoded($0.value))" }
            .joined(separator: "&")
            .data(using: .utf8)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw GoogleError.badResponse }
        guard http.statusCode == 200 else {
            throw GoogleError.http(http.statusCode, errorMessage(in: data))
        }
        return try JSONDecoder().decode(TokenResponse.self, from: data)
    }

    private struct Profile: Decodable {
        let sub: String
        let email: String
        let name: String?
    }

    private static func userInfo(accessToken: String) async throws -> Profile {
        var request = URLRequest(url: URL(string: "https://www.googleapis.com/oauth2/v3/userinfo")!)
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw GoogleError.badResponse
        }
        return try JSONDecoder().decode(Profile.self, from: data)
    }

    // MARK: - PKCE helpers

    private static func randomURLSafeString(_ length: Int) -> String {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return String((0..<length).map { _ in alphabet[Int.random(in: 0..<alphabet.count)] })
    }

    private static func codeChallenge(for verifier: String) -> String {
        let digest = SHA256.hash(data: Data(verifier.utf8))
        return Data(digest).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func percentEncoded(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    static func errorMessage(in data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return String(data: data, encoding: .utf8)
        }
        if let error = object["error"] as? [String: Any] { return error["message"] as? String }
        if let description = object["error_description"] as? String { return description }
        if let error = object["error"] as? String { return error }
        return nil
    }
}

// MARK: - Loopback listener

/// A single-shot HTTP listener that captures the OAuth redirect.
private final class LoopbackListener {
    private var listener: NWListener?
    private var continuation: CheckedContinuation<String, Error>?
    private let lock = NSLock()
    private let expectedState: String

    init(expectedState: String) throws {
        self.expectedState = expectedState
    }

    func start() throws -> UInt16 {
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        // Loopback only: without this the listener binds every interface and
        // is briefly reachable from the LAN (and trips the macOS firewall
        // prompt for an app that claims to listen locally).
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(
            host: .ipv4(.loopback), port: .any
        )
        let listener = try NWListener(using: parameters)
        self.listener = listener

        listener.newConnectionHandler = { [weak self] connection in
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, _, _ in
                let request = data.map { String(decoding: $0, as: UTF8.self) } ?? ""
                self?.handle(request: request, on: connection)
            }
        }

        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { state in
            if case .ready = state { ready.signal() }
            if case .failed = state { ready.signal() }
        }
        listener.start(queue: .global())
        _ = ready.wait(timeout: .now() + 5)

        guard let port = listener.port?.rawValue else { throw GoogleError.listenerFailed }
        return port
    }

    private func handle(request: String, on connection: NWConnection) {
        // "GET /?code=...&scope=... HTTP/1.1"
        let line = request.split(separator: "\r\n").first.map(String.init) ?? ""
        let path = line.split(separator: " ").dropFirst().first.map(String.init) ?? ""
        let components = URLComponents(string: "http://127.0.0.1\(path)")
        let items = components?.queryItems ?? []
        var code = items.first { $0.name == "code" }?.value
        var error = items.first { $0.name == "error" }?.value
        let returnedState = items.first { $0.name == "state" }?.value

        // A callback that can't echo our state is not our callback.
        if code != nil, returnedState != expectedState {
            code = nil
            error = error ?? "state_mismatch"
        }

        let message = code != nil
            ? "Perch is connected. You can close this tab."
            : "Sign-in failed\(error.map { ": \($0)" } ?? ". You can close this tab.")"
        let body = """
        <!doctype html><meta charset="utf-8">
        <title>Perch</title>
        <body style="font:16px -apple-system,system-ui,sans-serif;padding:3rem;text-align:center">
        <h2>\(message)</h2></body>
        """
        let response = """
        HTTP/1.1 200 OK\r
        Content-Type: text/html; charset=utf-8\r
        Content-Length: \(body.utf8.count)\r
        Connection: close\r
        \r
        \(body)
        """
        connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in
            connection.cancel()
        })

        lock.lock()
        let waiting = continuation
        continuation = nil
        lock.unlock()

        listener?.cancel()
        if let code {
            waiting?.resume(returning: code)
        } else {
            waiting?.resume(throwing: GoogleError.deniedOrCancelled(error))
        }
    }

    func awaitCode() async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            lock.lock(); self.continuation = continuation; lock.unlock()
        }
    }
}

// MARK: - Errors

enum GoogleError: LocalizedError {
    case notConfigured
    case listenerFailed
    case deniedOrCancelled(String?)
    case noRefreshToken
    case signedOut(String)
    case http(Int, String?)
    case badResponse

    var errorDescription: String? {
        switch self {
        case .notConfigured:
            return """
                Add a Google OAuth client ID and secret in Calendar settings first. \
                Create one at console.cloud.google.com under APIs & Services ▸ \
                Credentials, choosing "Desktop app", and enable the Google \
                Calendar API for the project.
                """
        case .listenerFailed:
            return "Couldn't open a local port to receive Google's redirect."
        case .deniedOrCancelled(let reason):
            return "Google sign-in didn't complete" + (reason.map { ": \($0)" } ?? ".")
        case .noRefreshToken:
            return """
                Google didn't return a refresh token. Remove Perch from your \
                account's third-party access list and connect again.
                """
        case .signedOut(let email):
            return "\(email) needs to be reconnected in Calendar settings."
        case .http(let status, let message):
            if status == 401 || status == 403 {
                return "Google rejected the request (\(status))" + (message.map { ": \($0)" } ?? ". Check the account's access.")
            }
            return "Google API error \(status)" + (message.map { ": \($0)" } ?? ".")
        case .badResponse:
            return "Couldn't read Google's response."
        }
    }
}
#endif
