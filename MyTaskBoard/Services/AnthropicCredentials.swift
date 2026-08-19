import Foundation

/// How the app reaches Claude.
enum AnthropicAuthMode: String, CaseIterable, Identifiable {
    /// Your **Claude subscription**, via the Claude Code CLI in headless mode.
    /// No API credits involved. macOS only — iOS can't run a subprocess.
    case claudeSubscription
    /// Your Anthropic **API organization**, borrowed from the `ant` CLI's
    /// stored OAuth profile. Spends API credits. macOS only.
    case account
    /// An API key pasted into settings and kept in the Keychain. Spends API
    /// credits. The only option on iPhone and iPad.
    case apiKey

    var id: String { rawValue }

    /// Key the mode is persisted under, shared by the settings UI and the
    /// analyzer (which has no `@AppStorage` of its own).
    static let defaultsKey = "anthropicAuthMode"

    static var current: AnthropicAuthMode {
        AnthropicAuthMode(rawValue: UserDefaults.standard.string(forKey: defaultsKey) ?? "") ?? .apiKey
    }

    var title: String {
        switch self {
        case .claudeSubscription: return "Claude subscription"
        case .account:            return "Anthropic account"
        case .apiKey:             return "API key"
        }
    }

    /// What the mode actually draws on, spelled out — the difference caused
    /// enough confusion to be worth stating in the UI.
    var billingNote: String {
        switch self {
        case .claudeSubscription: return "Runs on your Claude plan. No API credits used."
        case .account, .apiKey:   return "Spends Anthropic API credits."
        }
    }

    var requiresSubprocess: Bool { self != .apiKey }

    var isAvailableHere: Bool {
        #if os(macOS)
        return true
        #else
        return !requiresSubprocess
        #endif
    }
}

/// A resolved credential, ready to be turned into request headers.
enum AnthropicCredential {
    case apiKey(String)
    case oauth(String)
}

enum AnthropicAuthError: LocalizedError {
    case missingAPIKey
    case cliNotFound
    case notSignedIn(String)
    case unsupportedPlatform

    var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return "Add your Anthropic API key in Team ▸ Settings before refreshing."
        case .cliNotFound:
            return """
                Couldn't find the `ant` CLI. Install it with \
                `brew install anthropics/tap/ant`, then run `ant auth login`.
                """
        case .notSignedIn(let detail):
            let base = "Your Anthropic account isn't signed in. Run `ant auth login` in Terminal."
            return detail.isEmpty ? base : base + "\n\n\(detail)"
        case .unsupportedPlatform:
            return "That option needs a command-line tool, which only runs on macOS. Use an API key on iPhone and iPad."
        }
    }
}

/// Resolves whichever credential the current auth mode calls for.
///
/// The account path shells out to `ant auth print-credentials --access-token`,
/// which mints a short-lived bearer token (and silently refreshes it when
/// needed), so there is no long-lived secret for this app to store.
enum AnthropicCredentials {
    /// Builds whichever engine the current mode calls for.
    static func engine(mode: AnthropicAuthMode = .current) async throws -> TeamStatusEngine {
        switch mode {
        case .claudeSubscription:
            #if os(macOS)
            guard ClaudeCodeClient.locateCLI() != nil else { throw ClaudeCodeError.cliNotFound }
            return ClaudeCodeClient()
            #else
            throw AnthropicAuthError.unsupportedPlatform
            #endif

        case .account, .apiKey:
            return ClaudeClient(credential: try await resolve(mode: mode))
        }
    }

    static func resolve(mode: AnthropicAuthMode = .current) async throws -> AnthropicCredential {
        switch mode {
        case .claudeSubscription:
            throw AnthropicAuthError.unsupportedPlatform

        case .apiKey:
            guard let key = KeychainStore.read(account: KeychainStore.anthropicKeyAccount) else {
                throw AnthropicAuthError.missingAPIKey
            }
            return .apiKey(key)

        case .account:
            #if os(macOS)
            return .oauth(try await accessToken())
            #else
            throw AnthropicAuthError.unsupportedPlatform
            #endif
        }
    }

    #if os(macOS)

    /// A GUI app launched from Finder gets a bare `PATH`, so Homebrew's bin
    /// directory isn't on it — look in the usual places, then fall back to
    /// asking a login shell.
    private static let candidatePaths = [
        "/opt/homebrew/bin/ant",
        "/usr/local/bin/ant",
        NSHomeDirectory() + "/.local/bin/ant",
        NSHomeDirectory() + "/go/bin/ant"
    ]

    static func locateCLI() -> String? {
        let fileManager = FileManager.default
        if let known = candidatePaths.first(where: { fileManager.isExecutableFile(atPath: $0) }) {
            return known
        }
        guard let resolved = try? run("/bin/zsh", ["-lc", "command -v ant"]),
              fileManager.isExecutableFile(atPath: resolved)
        else { return nil }
        return resolved
    }

    /// Mints a fresh short-lived token. Cheap enough to call once per refresh,
    /// which also sidesteps having to track expiry ourselves.
    static func accessToken() async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            guard let cli = locateCLI() else { throw AnthropicAuthError.cliNotFound }
            do {
                let token = try run(cli, ["auth", "print-credentials", "--access-token"])
                guard !token.isEmpty else { throw AnthropicAuthError.notSignedIn("") }
                return token
            } catch let error as SubprocessError {
                throw AnthropicAuthError.notSignedIn(error.output)
            }
        }.value
    }

    /// One-shot check for the settings screen: can we actually get a token?
    static func verifyAccount() async -> Result<String, Error> {
        do {
            _ = try await accessToken()
            let path = locateCLI() ?? "ant"
            return .success("Signed in — using \(path)")
        } catch {
            return .failure(error)
        }
    }

    // MARK: - Subprocess

    private struct SubprocessError: Error {
        let output: String
    }

    private static func run(_ launchPath: String, _ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: launchPath)
        process.arguments = arguments

        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr

        try process.run()
        let outData = stdout.fileHandleForReading.readDataToEndOfFile()
        let errData = stderr.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        let out = String(decoding: outData, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let err = String(decoding: errData, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard process.terminationStatus == 0 else {
            throw SubprocessError(output: err.isEmpty ? out : err)
        }
        return out
    }

    #endif
}
