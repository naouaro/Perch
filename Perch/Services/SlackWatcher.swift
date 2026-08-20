import Foundation
import SwiftData

/// Watches Slack in the background so new messages find you, rather than you
/// having to press Refresh.
///
/// Polling rather than push, and not by choice: Socket Mode and the Events API
/// deliver to a *bot*, which cannot see your one-to-one DMs. The user token
/// that can see them has no push channel, so a cheap poll is the only honest
/// mechanism.
///
/// The poll itself never calls the model. It only asks "is there anything
/// new?", which is a handful of Slack calls and costs nothing. Analysis is a
/// separate, rate-limited decision — otherwise every idle chat message would
/// spend real money.
@MainActor
final class SlackWatcher: ObservableObject {
    static let shared = SlackWatcher()

    @Published private(set) var isWatching = false
    @Published private(set) var isChecking = false
    @Published private(set) var lastCheckedAt: Date?
    /// Messages seen since the last analysis ran.
    @Published private(set) var pendingMessageCount = 0
    @Published private(set) var pendingSenders: [String] = []
    @Published var lastError: String?

    // MARK: - Settings

    static let enabledKey = "slackWatchEnabled"
    static let intervalKey = "slackWatchIntervalMinutes"
    static let autoAnalyzeKey = "slackWatchAutoAnalyze"
    static let cooldownKey = "slackWatchCooldownMinutes"

    static let intervalOptions = [2, 5, 15, 30]
    static let cooldownOptions = [5, 15, 30, 60]

    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
    }
    static var intervalMinutes: Int {
        UserDefaults.standard.object(forKey: intervalKey) as? Int ?? 5
    }
    static var autoAnalyzes: Bool {
        UserDefaults.standard.object(forKey: autoAnalyzeKey) as? Bool ?? true
    }
    static var cooldownMinutes: Int {
        UserDefaults.standard.object(forKey: cooldownKey) as? Int ?? 15
    }

    // MARK: - State

    private var task: Task<Void, Never>?
    private var context: ModelContext?
    private var accounts: [SlackAccount] = []
    private var lastAnalysisAt: Date?
    /// Channels are polled less often than DMs — most requests arrive by DM,
    /// and channels are the bulk of the call budget.
    private var cycle = 0

    private var cursors: [String: String] {
        get {
            guard let data = UserDefaults.standard.data(forKey: "slackWatchCursors"),
                  let decoded = try? JSONDecoder().decode([String: String].self, from: data)
            else { return [:] }
            return decoded
        }
        set {
            guard let data = try? JSONEncoder().encode(newValue) else { return }
            UserDefaults.standard.set(data, forKey: "slackWatchCursors")
        }
    }

    // MARK: - Lifecycle

    func start(accounts: [SlackAccount], context: ModelContext) {
        self.accounts = accounts
        self.context = context

        guard Self.isEnabled, !accounts.filter(\.isEnabled).isEmpty else { stop(); return }
        guard task == nil else { return }

        isWatching = true
        task = Task { [weak self] in
            while !Task.isCancelled {
                await self?.check()
                let minutes = Self.intervalMinutes
                try? await Task.sleep(nanoseconds: UInt64(minutes) * 60 * 1_000_000_000)
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        isWatching = false
    }

    /// Re-reads settings; called when the user changes them.
    func restart(accounts: [SlackAccount], context: ModelContext) {
        stop()
        start(accounts: accounts, context: context)
    }

    /// Called after a manual or automatic analysis, so the badge resets.
    func clearPending() {
        pendingMessageCount = 0
        pendingSenders = []
    }

    // MARK: - The poll

    private func check() async {
        guard !isChecking, !TeamAnalyzer.shared.isRunning else { return }
        let enabled = accounts.filter(\.isEnabled)
        guard !enabled.isEmpty else { return }

        isChecking = true
        defer { isChecking = false; lastCheckedAt = .now; cycle += 1 }

        // Channels every third pass; DMs every pass.
        let includeChannels = cycle % 3 == 0
        var found = 0
        var senders: Set<String> = []
        var failure: String?

        for account in enabled {
            guard let token = KeychainStore.read(account: account.tokenKey) else { continue }
            let client = SlackClient(token: token)

            do {
                let conversations = try await client.conversations(scope: account.scope)
                let watched = conversations.filter { includeChannels || $0.isDirect }

                for conversation in watched.prefix(includeChannels ? 60 : 40) {
                    let key = "\(account.teamID)|\(conversation.id)"
                    let since = cursors[key].map(SlackClient.date(fromTS:))
                        ?? Date().addingTimeInterval(-3600)

                    let messages = try await client.history(
                        channel: conversation.id, since: since, limit: 20
                    )
                    guard let newest = messages.map(\.ts).max(by: { ($0 as NSString).doubleValue < ($1 as NSString).doubleValue }) else {
                        continue
                    }

                    let fresh = messages.filter {
                        $0.isSubstantive
                            && $0.user != account.authedUserID
                            && $0.date > since
                    }
                    if !fresh.isEmpty {
                        found += fresh.count
                        for message in fresh {
                            if let user = message.user { senders.insert(user) }
                        }
                    }
                    cursors[key] = newest
                }
                account.lastSyncError = nil
            } catch {
                failure = "\(account.teamName): \(error.localizedDescription)"
            }
        }

        lastError = failure

        guard found > 0 else { return }

        pendingMessageCount += found
        pendingSenders = Array(
            Set(pendingSenders).union(names(for: senders))
        ).sorted().prefix(4).map { $0 }

        notify(count: found)

        if Self.autoAnalyzes, canAnalyzeNow() {
            await runAnalysis()
        }
    }

    private func names(for ids: Set<String>) -> [String] {
        guard let context else { return [] }
        let members = (try? context.fetch(FetchDescriptor<TeamMember>())) ?? []
        return ids.compactMap { id in
            members.first { $0.slackUserID == id }?.bestName
        }
    }

    private func notify(count: Int) {
        let who = pendingSenders.isEmpty ? "" : " — " + pendingSenders.prefix(3).joined(separator: ", ")
        ReminderCenter.shared.notify(
            title: count == 1 ? "New Slack message\(who)" : "\(count) new Slack messages\(who)",
            body: Self.autoAnalyzes && canAnalyzeNow()
                ? "Reading them now."
                : "Open Perch to refresh."
        )
    }

    // MARK: - Analysis

    /// Analysis costs real money, so it is rate limited independently of the
    /// poll — a busy morning shouldn't run it twenty times.
    private func canAnalyzeNow() -> Bool {
        guard let last = lastAnalysisAt else { return true }
        return Date().timeIntervalSince(last) > TimeInterval(Self.cooldownMinutes * 60)
    }

    private func runAnalysis() async {
        guard let context else { return }
        lastAnalysisAt = .now
        let days = UserDefaults.standard.object(forKey: "teamLookbackDays") as? Int ?? 3
        await TeamAnalyzer.shared.refresh(
            accounts: accounts, context: context, lookbackDays: days
        )
        clearPending()
    }

    /// Human-readable state for the Team tab header.
    var statusLabel: String {
        guard isWatching else { return "Watching off" }
        if isChecking { return "Checking…" }
        guard let lastCheckedAt else { return "Watching" }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return "Checked \(formatter.localizedString(for: lastCheckedAt, relativeTo: .now))"
    }
}
