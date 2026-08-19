import SwiftUI
import SwiftData

/// Full read-out for one teammate: the call, the reasoning, and the quotes it
/// came from — plus a one-tap way to turn "they're waiting on you" into a task.
struct MemberDetailView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query private var tasks: [TaskItem]

    let member: TeamMember

    @State private var didCreateTask = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 12) {
                        MemberAvatarView(member: member, size: 52)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(member.bestName)
                                .font(.headline)
                            if !member.displayName.isEmpty, member.displayName != member.bestName {
                                Text("@\(member.displayName)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            statusPill
                        }
                        Spacer()
                    }
                    .padding(.vertical, 4)
                }

                if !member.headline.isEmpty || !member.detail.isEmpty {
                    Section("Status") {
                        if !member.headline.isEmpty {
                            Text(member.headline).font(.body.weight(.medium))
                        }
                        if !member.detail.isEmpty {
                            Text(member.detail)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if !member.evidence.isEmpty {
                    Section("From Slack") {
                        ForEach(Array(member.evidence.enumerated()), id: \.offset) { _, quote in
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: "quote.opening")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                                Text(quote)
                                    .font(.callout)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }

                Section {
                    Button {
                        createFollowUpTask()
                    } label: {
                        Label(
                            didCreateTask ? "Added to your board" : "Add follow-up task (no message)",
                            systemImage: didCreateTask ? "checkmark.circle.fill" : "plus.circle"
                        )
                    }
                    .disabled(didCreateTask || member.followUpTitle.isEmpty)
                } footer: {
                    Text(footerText + " · Use Follow up in the table to also send a Slack DM.")
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Teammate")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 380, minHeight: 460)
        #endif
    }

    private var statusPill: some View {
        HStack(spacing: 5) {
            Image(systemName: member.status.symbol)
                .font(.caption2)
            Text(member.status.title)
                .font(.caption.weight(.medium))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Capsule().fill(member.status.color.opacity(0.16)))
        .foregroundStyle(member.status.color)
    }

    private var footerText: String {
        var parts: [String] = ["\(member.confidence.title) confidence"]
        if let last = member.lastMessageAt {
            parts.append("last posted \(last.formatted(date: .abbreviated, time: .shortened))")
        }
        if let mine = member.lastReplyFromMeAt {
            parts.append("you replied \(mine.formatted(date: .abbreviated, time: .shortened))")
        }
        if let updated = member.statusUpdatedAt {
            parts.append("read \(updated.formatted(date: .abbreviated, time: .shortened))")
        }
        return parts.joined(separator: " · ")
    }

    /// Drops the teammate's ask onto the task board, high priority when they're
    /// actually blocked on you.
    private func createFollowUpTask() {
        let nextIndex = (tasks.map(\.sortIndex).max() ?? 0) + 1
        let task = TaskItem(
            title: member.followUpTitle,
            notes: member.detail,
            priority: member.waitingOnMe ? .high : .normal,
            sortIndex: nextIndex,
            requesterSlackUserID: member.slackUserID,
            requesterName: member.bestName
        )
        context.insert(task)
        didCreateTask = true
    }
}
