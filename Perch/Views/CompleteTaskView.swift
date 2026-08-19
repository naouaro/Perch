import SwiftUI
import SwiftData

/// Closes a task that someone is waiting on, and tells them what happened.
///
/// The completion report is required rather than optional: it *is* the update
/// the requester receives, so a blank one would mean closing the loop with
/// silence. Completing the task and sending the DM are separable — the task
/// always closes, and a Slack failure is reported without undoing that.
struct CompleteTaskView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query private var members: [TeamMember]

    let task: TaskItem

    @State private var report = ""
    @State private var notifyOnSlack = true
    @State private var message = ""
    @State private var messageEdited = false
    @State private var isSending = false
    @State private var sendError: String?

    private var trimmedReport: String {
        report.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The teammate record, needed for the token and to clear their status.
    private var requester: TeamMember? {
        guard let id = task.requesterSlackUserID else { return nil }
        return members.first { $0.slackUserID == id }
    }

    private var canSend: Bool { requester?.account != nil }

    private var suggestedMessage: String {
        let name = task.requesterName ?? requester?.bestName ?? ""
        let first = name.split(separator: " ").first.map(String.init) ?? name
        let body = trimmedReport.isEmpty ? "…" : trimmedReport
        return "Hi \(first) — done: \(task.title)\n\n\(body)"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(task.title).font(.headline)
                        if let name = task.requesterName ?? requester?.bestName {
                            Text("\(name) is waiting on this")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 2)
                }

                Section {
                    TextField("What did you do?", text: $report, axis: .vertical)
                        .lineLimit(3...8)
                } header: {
                    Text("Completion report")
                } footer: {
                    Text("Required — this is what they'll receive, and it's kept on the task as its record.")
                }

                Section {
                    Toggle("Send the update on Slack", isOn: $notifyOnSlack.animation())
                        .disabled(!canSend)

                    if notifyOnSlack && canSend {
                        TextField("Message", text: $message, axis: .vertical)
                            .lineLimit(3...8)
                            .onChange(of: message) { _, _ in messageEdited = true }
                    }

                    if let sendError {
                        Text(sendError)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } header: {
                    Text("Notify")
                } footer: {
                    Text(canSend
                         ? "Sent as a direct message from your own Slack account."
                         : "This teammate isn't linked to a connected workspace, so the task will just be closed.")
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Complete task")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(isSending)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(action: complete) {
                        HStack(spacing: 6) {
                            if isSending { ProgressView().controlSize(.small) }
                            Text(isSending
                                 ? "Sending…"
                                 : (notifyOnSlack && canSend ? "Complete & notify" : "Complete"))
                        }
                    }
                    .disabled(trimmedReport.isEmpty || isSending)
                }
            }
            .onAppear { if message.isEmpty { message = suggestedMessage } }
            .onChange(of: trimmedReport) { _, _ in if !messageEdited { message = suggestedMessage } }
        }
        #if os(macOS)
        .frame(minWidth: 440, minHeight: 480)
        #endif
    }

    private func complete() {
        guard !trimmedReport.isEmpty else { return }
        sendError = nil

        task.completionReport = trimmedReport
        task.isDone = true
        ReminderCenter.shared.refresh(for: task)

        // They're no longer blocked on you. The next refresh re-derives this
        // from Slack; this just keeps the board honest in the meantime.
        if let requester {
            requester.waitingOnMe = false
            if requester.status == .waitingOnYou {
                requester.status = .idle
                requester.headline = "You closed: \(task.title)"
            }
        }

        guard notifyOnSlack, canSend else { dismiss(); return }

        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty,
              let member = requester,
              let tokenKey = member.account?.tokenKey,
              let token = KeychainStore.read(account: tokenKey)
        else {
            sendError = "Task completed, but no Slack token was available to send the update."
            return
        }

        let userID = member.slackUserID
        isSending = true

        Task {
            defer { isSending = false }
            do {
                try await SlackClient(token: token).sendDirectMessage(to: userID, text: text)
                task.completionNotifiedAt = .now
                dismiss()
            } catch {
                sendError = "Task completed, but the DM failed: \(error.localizedDescription)"
            }
        }
    }
}
