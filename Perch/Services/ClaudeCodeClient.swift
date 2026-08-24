#if os(macOS)
import Foundation

enum ClaudeCodeError: LocalizedError {
    case cliNotFound
    case notSignedIn
    case failed(String)
    case timedOut(Int)
    case unparseable(String)

    var errorDescription: String? {
        switch self {
        case .cliNotFound:
            return """
                Couldn't find the `claude` CLI. Install Claude Code and sign in \
                with your Claude subscription, then try again.
                """
        case .notSignedIn:
            return "Claude Code isn't signed in. Run `claude` in Terminal and log in with your Claude account."
        case .failed(let detail):
            return "Claude Code couldn't complete the read: \(detail)"
        case .timedOut(let seconds):
            return "Claude Code didn't answer within \(seconds)s. Try a shorter look-back window."
        case .unparseable(let snippet):
            return "Claude Code replied with something other than the expected JSON: \(snippet)"
        }
    }
}

/// Runs the status read through the **Claude Code CLI** in headless mode, so it
/// draws on your Claude subscription instead of API credits.
///
/// The tradeoff versus `ClaudeClient`: there is no `output_config.format` here,
/// so the JSON shape is requested in the system prompt rather than enforced by
/// the API. Tools are switched off and the turn count is pinned to 1, which
/// keeps it behaving like a single classification call rather than an agent.
struct ClaudeCodeClient: TeamStatusEngine {
    /// Generous, because a large transcript on a busy workspace is slow.
    var timeoutSeconds: Int = 600

    private static let candidatePaths = [
        "/opt/homebrew/bin/claude",
        "/usr/local/bin/claude",
        NSHomeDirectory() + "/.claude/local/claude",
        NSHomeDirectory() + "/.local/bin/claude"
    ]

    /// A GUI app doesn't inherit the shell `PATH`, so check the usual homes
    /// first and only then pay for a login shell.
    static func locateCLI() -> String? {
        let fileManager = FileManager.default
        if let known = candidatePaths.first(where: { fileManager.isExecutableFile(atPath: $0) }) {
            return known
        }
        guard let resolved = try? runCapturing("/bin/zsh", ["-lc", "command -v claude"], stdin: nil, timeout: 20),
              case let path = resolved.trimmingCharacters(in: .whitespacesAndNewlines),
              fileManager.isExecutableFile(atPath: path)
        else { return nil }
        return path
    }

    func analyze(system: String, transcript: String) async throws -> TeamStatusResult {
        let timeout = timeoutSeconds
        return try await Task.detached(priority: .userInitiated) {
            guard let cli = Self.locateCLI() else { throw ClaudeCodeError.cliNotFound }

            // The system prompt goes through a file: it is far too long for a
            // comfortable argv, and this keeps it out of the process list.
            let promptFile = URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("perch-team-\(UUID().uuidString).txt")
            try (system + Self.jsonContract).write(to: promptFile, atomically: true, encoding: .utf8)
            defer { try? FileManager.default.removeItem(at: promptFile) }

            let arguments = [
                "-p",
                "--system-prompt-file", promptFile.path,
                // No tools: this is a single classification, not an agent run.
                // The denylist covers the built-ins; the empty strict MCP
                // config keeps the USER'S own MCP servers (mail senders, DB
                // bridges…) from ever loading into this context.
                "--disallowed-tools", "Bash,Read,Write,Edit,Glob,Grep,WebSearch,WebFetch,Task",
                "--strict-mcp-config", "--mcp-config", "{\"mcpServers\":{}}",
                "--max-turns", "1",
                "--output-format", "json"
            ]

            // The transcript goes on stdin so its size never bumps ARG_MAX.
            let output = try Self.runCapturing(cli, arguments, stdin: transcript, timeout: timeout)
            return try Self.decode(output)
        }.value
    }

    /// The API path gets its shape from `output_config.format`; here the shape
    /// has to be asked for, or the model reasonably answers in Markdown.
    private static let jsonContract = """


    ## Output format

    Reply with a single JSON object and nothing else. No preamble, no commentary,
    no Markdown headings, no ``` fence. The very first character of your reply
    must be `{` and the last must be `}`.

    {"members":[{"slack_user_id":"U123","status":"waiting_on_you","headline":"…",\
    "detail":"…","waiting_on_you":true,"confidence":"high","evidence":["#chan: …"],\
    "needs_task":true,"suggested_task":"…","suggested_tasks":["…","…"],"meeting_request":false,"meeting_topic":"","meeting_request_quote":"","promised_deadline":"","promised_quote":"","promised_kind":""}]}

    `status` is one of: waiting_on_you, blocked, working, idle, unknown.
    `confidence` is one of: low, medium, high.
    `suggested_tasks` is one imperative title per DISTINCT thing they've asked you to do — split several requests in one message into several items. `suggested_task` is the single most important of them.
    Exactly one entry per roster member.
    """

    // MARK: - Envelope

    private struct Envelope: Decodable {
        let isError: Bool?
        let subtype: String?
        let result: String?
        let totalCostUSD: Double?
        let usage: ClaudeUsage?

        enum CodingKeys: String, CodingKey {
            case subtype, result, usage
            case isError = "is_error"
            case totalCostUSD = "total_cost_usd"
        }
    }

    private static func decode(_ output: String) throws -> TeamStatusResult {
        guard let data = output.data(using: .utf8),
              let envelope = try? JSONDecoder().decode(Envelope.self, from: data)
        else { throw ClaudeCodeError.unparseable(String(output.prefix(300))) }

        guard envelope.isError != true, let body = envelope.result else {
            throw ClaudeCodeError.failed(envelope.result ?? envelope.subtype ?? "unknown error")
        }

        guard let reportData = extractJSON(from: body) else {
            throw ClaudeCodeError.unparseable(String(body.prefix(300)))
        }

        do {
            let report = try JSONDecoder().decode(TeamStatusReport.self, from: reportData)
            return TeamStatusResult(
                report: report,
                usage: envelope.usage,
                costUSD: envelope.totalCostUSD
            )
        } catch {
            throw ClaudeCodeError.unparseable(String(body.prefix(300)))
        }
    }

    /// Without structured outputs the reply is *usually* bare JSON, but a
    /// fenced block or a stray sentence is always possible — so fall back to
    /// the outermost braces rather than failing the whole refresh.
    private static func extractJSON(from body: String) -> Data? {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("{"), let data = trimmed.data(using: .utf8),
           (try? JSONSerialization.jsonObject(with: data)) != nil {
            return data
        }
        guard let start = trimmed.firstIndex(of: "{"),
              let end = trimmed.lastIndex(of: "}"), start < end
        else { return nil }
        let slice = String(trimmed[start...end])
        guard let data = slice.data(using: .utf8),
              (try? JSONSerialization.jsonObject(with: data)) != nil
        else { return nil }
        return data
    }

    // MARK: - Subprocess

    @discardableResult
    fileprivate static func runCapturing(
        _ launchPath: String,
        _ arguments: [String],
        stdin: String?,
        timeout: Int
    ) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: launchPath)
        process.arguments = arguments
        // Run somewhere neutral so Claude Code doesn't pick up a project's
        // CLAUDE.md or repo context and fold it into the prompt.
        process.currentDirectoryURL = URL(fileURLWithPath: NSTemporaryDirectory())

        let inPipe = Pipe()
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardInput = inPipe
        process.standardOutput = outPipe
        process.standardError = errPipe

        try process.run()

        // Write on a background queue: a large transcript can exceed the pipe
        // buffer, and blocking here while nobody drains stdout would deadlock.
        if let stdin {
            DispatchQueue.global(qos: .userInitiated).async {
                inPipe.fileHandleForWriting.write(Data(stdin.utf8))
                try? inPipe.fileHandleForWriting.close()
            }
        } else {
            try? inPipe.fileHandleForWriting.close()
        }

        var timedOut = false
        let watchdog = DispatchWorkItem {
            if process.isRunning {
                timedOut = true
                process.terminate()
            }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(timeout), execute: watchdog)

        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        watchdog.cancel()

        if timedOut { throw ClaudeCodeError.timedOut(timeout) }

        let out = String(decoding: outData, as: UTF8.self)
        let err = String(decoding: errData, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard process.terminationStatus == 0 else {
            if err.localizedCaseInsensitiveContains("log in")
                || err.localizedCaseInsensitiveContains("authenticat") {
                throw ClaudeCodeError.notSignedIn
            }
            throw ClaudeCodeError.failed(err.isEmpty ? "exit \(process.terminationStatus)" : err)
        }
        return out
    }
}
#endif
