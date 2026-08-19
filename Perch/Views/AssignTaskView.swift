import SwiftUI
import SwiftData

/// Creates a task for a teammate and, optionally, DMs them about it.
///
/// Serves both directions of the same interaction: handing someone new work
/// (`.assign`) and coming back to someone about theirs (`.followUp`). Only the
/// wording differs — the task-then-notify mechanics are identical.
///
/// The message is sent with your own user token, so it lands as a normal
/// direct message *from you* rather than from a bot. It is shown in full and
/// stays editable before sending — nothing goes out that you haven't seen.
struct AssignTaskView: View {
    enum Mode: String {
        /// Giving them something new.
        case assign
        /// Coming back to them about something already in flight.
        case followUp

        var navigationTitle: String {
            switch self {
            case .assign:   return "Assign work"
            case .followUp: return "Follow up"
            }
        }

        var taskFieldPrompt: String {
            switch self {
            case .assign:   return "What should they pick up?"
            case .followUp: return "What do you owe them?"
            }
        }

        func confirmTitle(notifying: Bool, creatingTask: Bool) -> String {
            switch self {
            case .assign:
                return notifying ? "Assign & notify" : "Assign"
            case .followUp:
                if !creatingTask { return "Send reply" }
                return notifying ? "Save & send" : "Save"
            }
        }
    }

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query private var tasks: [TaskItem]
    @Query(sort: [SortDescriptor(\Project.sortIndex)]) private var projects: [Project]

    let member: TeamMember
    var mode: Mode = .assign

    @State private var title: String
    @State private var priority: Priority
    @State private var hasDueDate = false
    @State private var dueDate = Calendar.current.date(byAdding: .day, value: 1, to: .now) ?? .now
    @State private var projectID: PersistentIdentifier?

    /// Follow-ups split two ways: some need tracking, most are just an answer.
    /// Remembered between uses so the common case is one click.
    @AppStorage("followUpCreatesTask") private var followUpCreatesTask = true
    @State private var notifyOnSlack = true
    @State private var message = ""
    @State private var messageEdited = false
    @State private var isSending = false
    @State private var sendError: String?

    init(member: TeamMember, mode: Mode = .assign) {
        self.member = member
        self.mode = mode
        switch mode {
        case .assign:
            // Nothing sensible to guess for someone who's free.
            _title = State(initialValue: member.status == .available ? "" : member.headline)
        case .followUp:
            _title = State(initialValue: member.followUpTitle)
        }
        _priority = State(initialValue: member.waitingOnMe ? .high : .normal)
    }

    private var trimmedTitle: String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Regenerated as you type the task, until you edit the message yourself.
    private var suggestedMessage: String {
        let first = member.bestName.split(separator: " ").first.map(String.init) ?? member.bestName

        switch mode {
        case .assign:
            var lines = ["Hi \(first) — I've assigned you a task: \(trimmedTitle.isEmpty ? "…" : trimmedTitle)"]
            if hasDueDate {
                lines.append("Due \(dueDate.formatted(date: .abbreviated, time: .shortened)).")
            }
            if priority == .high { lines.append("Flagged high priority.") }
            return lines.joined(separator: "\n")

        case .followUp:
            // They're waiting on you, so this opens as *your reply*, not a nudge.
            let subject = member.headline.isEmpty ? "" : " on \(member.headline)"
            return member.waitingOnMe
                ? "Hi \(first) — coming back to you\(subject):"
                : "Hi \(first) — quick check-in\(subject):"
        }
    }

    private var canSend: Bool { member.account != nil }

    /// Assigning is inherently a task; replying need not be.
    private var createsTask: Bool { mode == .assign || followUpCreatesTask }

    /// Reply-only has nothing to save, so a message is the whole point.
    private var isSendMandatory: Bool { !createsTask }

    private var trimmedMessage: String {
        message.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canConfirm: Bool {
        if isSendMandatory { return canSend && !trimmedMessage.isEmpty }
        return !trimmedTitle.isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 12) {
                        MemberAvatarView(member: member, size: 40)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(member.bestName).font(.headline)
                            StatusPill(status: member.status)
                        }
                        Spacer()
                    }
                    .padding(.vertical, 2)
                }

                if mode == .followUp {
                    Section {
                        Picker("Kind", selection: $followUpCreatesTask) {
                            Text("Reply only").tag(false)
                            Text("Reply + task").tag(true)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                    } footer: {
                        Text(followUpCreatesTask
                             ? "Adds a task to your board so you can close the loop later, and they get told when you complete it."
                             : "Sends the message and nothing else — no task, no follow-up to close.")
                    }
                }

                if createsTask {
                Section("Task") {
                    TextField(mode.taskFieldPrompt, text: $title, axis: .vertical)
                        .lineLimit(1...3)

                    Picker("Priority", selection: $priority) {
                        ForEach(Priority.allCases) { level in
                            Label(level.title, systemImage: level.symbol).tag(level)
                        }
                    }

                    Picker("Project", selection: $projectID) {
                        Text("None").tag(PersistentIdentifier?.none)
                        ForEach(projects) { project in
                            Text(project.name).tag(Optional(project.persistentModelID))
                        }
                    }

                    Toggle("Due date", isOn: $hasDueDate.animation())
                    if hasDueDate {
                        DatePicker("Due", selection: $dueDate, displayedComponents: [.date, .hourAndMinute])
                    }
                }
                }

                Section {
                    if !isSendMandatory {
                        Toggle("Send a Slack DM", isOn: $notifyOnSlack.animation())
                            .disabled(!canSend)
                    }

                    if (notifyOnSlack || isSendMandatory) && canSend {
                        TextField("Message", text: $message, axis: .vertical)
                            .lineLimit(2...6)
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
                         ? "Sent as a direct message from your own Slack account, not a bot. Needs chat:write on the workspace token."
                         : "This teammate isn't linked to a connected workspace, so no message can be sent.")
                }
            }
            .formStyle(.grouped)
            .navigationTitle(mode.navigationTitle)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(isSending)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(action: assign) {
                        HStack(spacing: 6) {
                            if isSending { ProgressView().controlSize(.small) }
                            Text(isSending
                                 ? "Sending…"
                                 : mode.confirmTitle(
                                     notifying: notifyOnSlack && canSend,
                                     creatingTask: createsTask))
                        }
                    }
                    .disabled(!canConfirm || isSending)
                }
            }
            .onAppear { if message.isEmpty { message = suggestedMessage } }
            .onChange(of: trimmedTitle) { _, _ in if !messageEdited { message = suggestedMessage } }
            .onChange(of: hasDueDate) { _, _ in if !messageEdited { message = suggestedMessage } }
            .onChange(of: priority) { _, _ in if !messageEdited { message = suggestedMessage } }
        }
        #if os(macOS)
        .frame(minWidth: 440, minHeight: 520)
        #endif
    }

    // MARK: - Actions

    private func assign() {
        guard canConfirm else { return }
        sendError = nil

        // Any task is created first and unconditionally: a Slack outage must
        // never cost you the work item you just made.
        var task: TaskItem?
        if createsTask {
            let nextIndex = (tasks.map(\.sortIndex).max() ?? 0) + 1
            let created = TaskItem(
                title: trimmedTitle,
                dueDate: hasDueDate ? dueDate : nil,
                priority: priority,
                sortIndex: nextIndex,
                project: projects.first { $0.persistentModelID == projectID },
                assigneeSlackUserID: mode == .assign ? member.slackUserID : nil,
                assigneeName: mode == .assign ? member.bestName : nil,
                requesterSlackUserID: mode == .followUp ? member.slackUserID : nil,
                requesterName: mode == .followUp ? member.bestName : nil
            )
            context.insert(created)
            task = created
        }

        guard notifyOnSlack || isSendMandatory, canSend else { dismiss(); return }

        let text = trimmedMessage
        guard !text.isEmpty else { dismiss(); return }
        guard let tokenKey = member.account?.tokenKey,
              let token = KeychainStore.read(account: tokenKey)
        else {
            sendError = "Couldn't find the Slack token for this workspace."
            return
        }

        let userID = member.slackUserID
        isSending = true

        Task {
            defer { isSending = false }
            do {
                try await SlackClient(token: token).sendDirectMessage(to: userID, text: text)
                task?.assigneeNotifiedAt = .now

                // A reply-only follow-up leaves no task behind, so nothing else
                // would clear the "waiting on you" flag. With a task, the "On
                // it" pill depends on that flag staying set — so only do this
                // when the reply *is* the whole response.
                if mode == .followUp, task == nil, member.waitingOnMe {
                    member.waitingOnMe = false
                    if member.status == .waitingOnYou {
                        member.status = .idle
                        member.headline = "You replied \(Date.now.formatted(date: .abbreviated, time: .shortened))"
                    }
                }
                dismiss()
            } catch {
                sendError = task == nil
                    ? "The DM failed: \(error.localizedDescription)"
                    : "Task saved, but the DM failed: \(error.localizedDescription)"
            }
        }
    }
}
