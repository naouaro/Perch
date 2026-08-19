import SwiftUI
import SwiftData

/// The Team tab: everyone Slack has heard from lately, grouped by whether they
/// need something from you, are moving, or have gone quiet.
struct TeamView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: [SortDescriptor(\SlackAccount.createdAt)]) private var accounts: [SlackAccount]
    @Query(sort: [SortDescriptor(\TeamMember.statusRaw), SortDescriptor(\TeamMember.realName)])
    private var allMembers: [TeamMember]
    @Query private var allTasks: [TaskItem]

    @ObservedObject private var analyzer = TeamAnalyzer.shared
    @AppStorage("teamLookbackDays") private var lookbackDays = 3
    @AppStorage(TeamView.doneMessageKey) private var doneMessage = TeamView.defaultDoneMessage

    /// Wording for the one-click Done, editable in settings.
    static let doneMessageKey = "doneMessageTemplate"
    static let defaultDoneMessage = "Done ✅"

    @State private var sendingDone: Set<String> = []
    @State private var actionError: String?

    /// One binding for both sheets. Two stacked `.sheet` modifiers on the same
    /// view silently lose one of them, so they share a single presentation.
    private enum Sheet: Identifiable {
        case settings
        case member(TeamMember)
        case compose(TeamMember, AssignTaskView.Mode)

        var id: String {
            switch self {
            case .settings:          return "settings"
            case .member(let member): return "m" + String(describing: member.persistentModelID)
            case .compose(let member, let mode):
                return "c" + mode.rawValue + String(describing: member.persistentModelID)
            }
        }
    }

    @State private var sheet: Sheet?

    private var visibleMembers: [TeamMember] {
        allMembers.filter { $0.isTracked && $0.account?.isEnabled == true }
    }

    /// Open tasks per assignee, so the table can show who has room.
    private var openTaskCounts: [String: Int] {
        var counts: [String: Int] = [:]
        for task in allTasks where !task.isDone {
            guard let assignee = task.assigneeSlackUserID else { continue }
            counts[assignee, default: 0] += 1
        }
        return counts
    }

    /// Open follow-ups you own per requester — "I've already picked this up".
    private var openFollowUpCounts: [String: Int] {
        var counts: [String: Int] = [:]
        for task in allTasks where !task.isDone {
            guard let requester = task.requesterSlackUserID else { continue }
            counts[requester, default: 0] += 1
        }
        return counts
    }

    private var lastSynced: Date? {
        accounts.compactMap(\.lastSyncedAt).max()
    }

    // MARK: - Body

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            if analyzer.isRunning { progressBar }
            if let error = analyzer.lastError { errorBanner(error) }
            if let actionError { errorBanner(actionError) }
            Divider()
            content
        }
        .background(platformBackground)
        .sheet(item: $sheet) { presented in
            switch presented {
            case .settings:           SlackAccountsView()
            case .member(let member): MemberDetailView(member: member)
            case .compose(let member, let mode): AssignTaskView(member: member, mode: mode)
            }
        }
    }

    // MARK: - Chrome

    private var headerBar: some View {
        HStack(spacing: 8) {
            Button(action: refresh) {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.clockwise.circle.fill")
                        .foregroundStyle(.tint)
                        .font(.title3)
                    Text(analyzer.isRunning ? "Refreshing…" : "Refresh")
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(analyzer.isRunning || accounts.isEmpty)

            Spacer()

            Menu {
                Picker("Look back", selection: $lookbackDays) {
                    Text("Last 24 hours").tag(1)
                    Text("Last 3 days").tag(3)
                    Text("Last 7 days").tag(7)
                }
            } label: {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
            .menuIndicator(.hidden)
            .fixedSize()
            .help("How far back to read")

            Button {
                sheet = .settings
            } label: {
                Image(systemName: "gearshape")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Slack workspaces and API key")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private var progressBar: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(analyzer.progressNote)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    // MARK: - List

    @ViewBuilder
    private var content: some View {
        if accounts.isEmpty {
            emptyState(
                symbol: "person.2.badge.plus",
                message: "No Slack workspaces connected.\nConnect one to see what your team is on.",
                actionTitle: "Connect Slack"
            ) { sheet = .settings }
        } else if visibleMembers.isEmpty {
            emptyState(
                symbol: "sparkles",
                message: "Nothing read yet.\nRefresh to pull the last \(lookbackDays) day(s) of Slack.",
                actionTitle: "Refresh"
            ) { refresh() }
        } else {
            VStack(spacing: 0) {
                TeamTableView(
                    members: visibleMembers,
                    openTasks: openTaskCounts,
                    openFollowUps: openFollowUpCounts,
                    sendingDone: sendingDone,
                    onSelect: { sheet = .member($0) },
                    onFollowUp: { sheet = .compose($0, .followUp) },
                    onAssign: { sheet = .compose($0, .assign) },
                    onMarkDone: markDone
                )
                if let footer = footerText {
                    Divider()
                    Text(footer)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .background(.bar)
                }
            }
        }
    }

    private var footerText: String? {
        guard let lastSynced else { return nil }
        var parts = ["Last read \(lastSynced.formatted(date: .abbreviated, time: .shortened))"]
        if let summary = analyzer.scanSummary { parts.append(summary) }
        if let usage = analyzer.lastUsage {
            parts.append("\(usage.totalInput) in / \(usage.outputTokens ?? 0) out tokens")
        }
        if let cost = analyzer.lastCostUSD {
            parts.append(String(format: "$%.3f", cost))
        }
        return parts.joined(separator: " · ")
    }

    private func emptyState(
        symbol: String,
        message: String,
        actionTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        VStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 40))
                .foregroundStyle(.secondary)
            Text(message)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button(actionTitle, action: action)
                .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }

    private var platformBackground: some ShapeStyle {
        #if os(macOS)
        return AnyShapeStyle(.background)
        #else
        return AnyShapeStyle(Color(.systemGroupedBackground))
        #endif
    }

    // MARK: - Actions

    /// One click: tell them it's handled, clear the request, and close any
    /// follow-up task that was tracking it. No composer, no task created.
    private func markDone(_ member: TeamMember) {
        let text = doneMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            actionError = "Set a Done message in Team ▸ Settings first."
            return
        }
        guard let tokenKey = member.account?.tokenKey,
              let token = KeychainStore.read(account: tokenKey)
        else {
            actionError = "No Slack token for \(member.bestName)'s workspace."
            return
        }

        let userID = member.slackUserID
        sendingDone.insert(userID)
        actionError = nil

        Task {
            defer { sendingDone.remove(userID) }
            do {
                try await SlackClient(token: token).sendDirectMessage(to: userID, text: text)

                member.waitingOnMe = false
                if member.status == .waitingOnYou {
                    member.status = .idle
                    member.headline = "You marked this done \(Date.now.formatted(date: .omitted, time: .shortened))"
                }

                // If a follow-up task was tracking this, closing the request
                // should close that too — otherwise it lingers as phantom work.
                for task in allTasks
                where !task.isDone && task.requesterSlackUserID == userID {
                    task.isDone = true
                    if (task.completionReport ?? "").isEmpty { task.completionReport = text }
                    task.completionNotifiedAt = .now
                    ReminderCenter.shared.refresh(for: task)
                }
            } catch {
                actionError = "Couldn't message \(member.bestName): \(error.localizedDescription)"
            }
        }
    }

    private func refresh() {
        let snapshot = accounts
        let days = lookbackDays
        Task { await analyzer.refresh(accounts: snapshot, context: context, lookbackDays: days) }
    }
}

// MARK: - Row

/// One teammate: avatar, name, and the one-line answer to "what are they on?".
struct MemberRowView: View {
    let member: TeamMember

    var body: some View {
        HStack(spacing: 10) {
            MemberAvatarView(member: member)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(member.bestName)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                    if member.waitingOnMe {
                        Image(systemName: "hand.raised.fill")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                            .help("Blocked on you")
                    }
                }
                if !member.headline.isEmpty {
                    Text(member.headline)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }

            Spacer(minLength: 4)

            Circle()
                .fill(member.status.color)
                .frame(width: 8, height: 8)
                .help(member.status.title)
        }
        .padding(.vertical, 3)
    }
}

/// Slack profile photo when there is one, status-tinted initials when not.
struct MemberAvatarView: View {
    let member: TeamMember
    var size: CGFloat = 32

    var body: some View {
        ZStack {
            Circle().fill(member.status.color.opacity(0.18))
            Text(member.initials)
                .font(.system(size: size * 0.36, weight: .semibold))
                .foregroundStyle(member.status.color)

            if let urlString = member.avatarURL, let url = URL(string: urlString) {
                AsyncImage(url: url) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Color.clear
                }
                .clipShape(Circle())
            }
        }
        .frame(width: size, height: size)
        .overlay {
            Circle().strokeBorder(member.status.color.opacity(0.35), lineWidth: 1.5)
        }
    }
}
