import SwiftUI
import SwiftData

/// The WhatsApp pillar.
///
/// On the Mac (the workstation) it reads the official WhatsApp Desktop
/// database, analyzes unread chats, and offers recent conversations to track.
/// On iPhone/iPad it reflects the synced verdicts. Sending is human-in-the-
/// loop everywhere: every action drafts into WhatsApp's own compose box via
/// the official click-to-chat link, and the user presses send there.
struct WhatsAppView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: [SortDescriptor(\WhatsAppThread.analyzedAt, order: .reverse)])
    private var threads: [WhatsAppThread]
    @Query private var allTasks: [TaskItem]

    @StateObject private var analyzer = WhatsAppAnalyzer()
    @State private var recentChats: [WAChat] = []
    @State private var draftTarget: DraftTarget?
    @State private var showingLink = false
    @State private var busy: Set<String> = []
    @State private var actionError: String?

    // Reuse the Slack action templates so configured wording applies to both.
    @AppStorage(TeamView.doneMessageKey) private var doneMessage = TeamView.defaultDoneMessage
    @AppStorage(TeamView.checkInMessageKey) private var checkInMessage = TeamView.defaultCheckInMessage
    @AppStorage(TeamView.etaMessageKey) private var etaMessage = TeamView.defaultEtaMessage

    #if os(macOS)
    @ObservedObject private var baileys = WhatsAppBaileysClient.shared
    #endif

    private var needsYou: [WhatsAppThread] {
        threads.filter { $0.waitingOnMe }
    }
    private var analyzed: [WhatsAppThread] {
        threads.filter { !$0.waitingOnMe && ($0.analyzedAt != nil || $0.isTracked) }
    }
    /// Recent chats not already on the board, offered as Team candidates.
    private var candidates: [WAChat] {
        let known = Set(threads.filter(\.isTracked).map(\.jid))
        return recentChats.filter { !known.contains($0.jid) }
    }

    var body: some View {
        List {
            #if os(macOS)
            headerSection
            #endif

            if !needsYou.isEmpty {
                Section("Needs you") {
                    ForEach(needsYou) { thread in threadRow(thread) }
                }
            }
            if !analyzed.isEmpty {
                Section("Conversations") {
                    ForEach(analyzed) { thread in threadRow(thread) }
                }
            }

            #if os(macOS)
            if !candidates.isEmpty {
                Section("Recent — add people to the board") {
                    ForEach(candidates.prefix(30)) { chat in candidateRow(chat) }
                }
            }
            #else
            if threads.isEmpty {
                Section {
                    Text("Run “Read unread” on your Mac — results sync here, and every row can draft a reply straight into WhatsApp on this phone.")
                        .foregroundStyle(.secondary)
                }
            }
            #endif
        }
        .sheet(item: $draftTarget) { target in
            DraftMessageView(target: target)
        }
        #if os(macOS)
        .sheet(isPresented: $showingLink) { WhatsAppLinkView() }
        .task { refreshRecent() }
        .onChange(of: baileys.connectionState) { _, state in
            if state.isConnected { refreshRecent() }
        }
        #endif
    }

    // MARK: - Mac header: availability, freshness, the read button

    #if os(macOS)
    @ViewBuilder
    private var headerSection: some View {
        Section {
            sourceRow
            if WhatsAppAnalyzer.activeSource == nil {
                Label {
                    Text("No WhatsApp source yet. Either link WhatsApp directly (reads all chats and can send), or install WhatsApp Desktop and let it sync (read-only).")
                } icon: {
                    Image(systemName: "exclamationmark.bubble")
                }
                .foregroundStyle(.orange)
            } else {
                if let synced = WhatsAppStore.lastSyncedAt,
                   synced < Calendar.current.date(byAdding: .day, value: -1, to: .now)! {
                    Label {
                        Text("WhatsApp Desktop last synced \(synced.formatted(.relative(presentation: .named))). Open WhatsApp so it catches up, or the analysis reads history.")
                    } icon: {
                        Image(systemName: "clock.badge.exclamationmark")
                    }
                    .foregroundStyle(.orange)
                    .font(.caption)
                }

                HStack {
                    Button {
                        Task {
                            await analyzer.analyzeUnread(context: context)
                            refreshRecent()
                        }
                    } label: {
                        Label(
                            analyzer.isRunning ? analyzer.progressNote : "Read unread",
                            systemImage: "text.magnifyingglass"
                        )
                    }
                    .disabled(analyzer.isRunning)

                    Spacer()

                    if let cost = analyzer.lastCostUSD {
                        Text(cost, format: .currency(code: "USD"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                if analyzer.skippedChats > 0 {
                    Text("\(analyzer.skippedChats) more unread chats beyond this run's budget — run again to continue.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let error = analyzer.lastError {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
                if let actionError {
                    Text(actionError).font(.caption).foregroundStyle(.red)
                }
            }
        }
    }

    @ViewBuilder
    private var sourceRow: some View {
        HStack {
            switch WhatsAppAnalyzer.activeSource {
            case .baileys:
                Label("WhatsApp linked directly", systemImage: "link.circle.fill")
                    .foregroundStyle(.green)
                Spacer()
                Button("Unlink") { Task { await baileys.unlink() } }
                    .buttonStyle(.borderless).font(.caption).foregroundStyle(.secondary)
            case .desktop:
                Label("Reading WhatsApp Desktop (read-only)", systemImage: "bubble.left")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Link directly instead") { showingLink = true }
                    .buttonStyle(.borderless).font(.caption)
            case .none:
                Button {
                    showingLink = true
                } label: {
                    Label("Link WhatsApp", systemImage: "link")
                }
            }
        }
    }

    private func refreshRecent() {
        if WhatsAppAnalyzer.activeSource == .baileys {
            Task {
                recentChats = (try? await baileys.chats(limit: 60)) ?? []
            }
        } else {
            recentChats = (try? WhatsAppStore.recentChats(limit: 60)) ?? []
        }
    }
    #endif

    // MARK: - Rows

    private func threadRow(_ thread: WhatsAppThread) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(thread.name).font(.headline)
                if thread.isGroup {
                    Image(systemName: "person.3").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text(thread.status.title)
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(thread.status.color.opacity(0.18), in: Capsule())
                    .foregroundStyle(thread.status.color)
            }
            if !thread.headline.isEmpty {
                Text(thread.headline)
            }
            if !thread.detail.isEmpty {
                Text(thread.detail).font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 12) {
                if busy.contains(thread.jid) {
                    ProgressView().controlSize(.small)
                }

                #if os(macOS)
                // Done clears a "waiting on you" with one tap, exactly like the
                // Slack board: sends the done message and closes any task that
                // was tracking this conversation.
                if thread.waitingOnMe && canSendDirectly {
                    Button("Done") { markDone(thread) }
                        .buttonStyle(.borderless)
                        .disabled(busy.contains(thread.jid))
                }
                #endif

                Button(canSendDirectly ? "Reply" : "Message") {
                    draftTarget = DraftTarget(thread: thread)
                }
                .buttonStyle(.borderless)

                if thread.needsTask {
                    Button("Add task") { addTask(for: thread) }
                        .buttonStyle(.borderless)
                }

                #if os(macOS)
                // The rest of the Slack action set, when linked directly.
                if canSendDirectly {
                    Menu {
                        Button("Ask what they're on") { askWhatOn(thread) }
                        Button("Ask for an ETA") { askEta(thread) }
                        Button("Assign a task…") { assign(thread) }
                        Divider()
                        Button(thread.isTracked ? "Untrack" : "Track") {
                            thread.isTracked.toggle()
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                } else {
                    trackButton(thread)
                }
                #else
                trackButton(thread)
                #endif

                Spacer()
            }
        }
        .padding(.vertical, 2)
    }

    private func trackButton(_ thread: WhatsAppThread) -> some View {
        Button(thread.isTracked ? "Untrack" : "Track") {
            thread.isTracked.toggle()
        }
        .buttonStyle(.borderless)
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    /// Direct send is available only when linked through Baileys; the Desktop
    /// reader can only hand off to the WhatsApp app.
    private var canSendDirectly: Bool {
        #if os(macOS)
        return WhatsAppBaileysClient.shared.connectionState.isConnected
        #else
        return false
        #endif
    }

    #if os(macOS)
    private func candidateRow(_ chat: WAChat) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(chat.name)
                    if chat.isGroup {
                        Image(systemName: "person.3").font(.caption).foregroundStyle(.secondary)
                    }
                    if chat.unreadCount > 0 {
                        Text("\(chat.unreadCount)")
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.green.opacity(0.2), in: Capsule())
                    }
                }
                Text(chat.lastMessageText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Button("Add") { track(chat) }
                .buttonStyle(.borderless)
            Button("Message") {
                draftTarget = DraftTarget(chat: chat)
            }
            .buttonStyle(.borderless)
        }
    }

    private func track(_ chat: WAChat) {
        let thread = WhatsAppThread(jid: chat.jid, name: chat.name, isGroup: chat.isGroup)
        thread.isTracked = true
        thread.unreadCount = chat.unreadCount
        thread.lastMessageAt = chat.lastMessageAt
        thread.lastMessageText = chat.lastMessageText
        context.insert(thread)
        try? context.save()
    }
    #endif

    private func addTask(for thread: WhatsAppThread) {
        let title = thread.suggestedTask.isEmpty ? "Reply to \(thread.name)" : thread.suggestedTask
        let task = TaskItem(title: title, notes: thread.detail)
        // Link it to the conversation (JID rides in the requester field) so
        // marking the thread Done later can close it, like the Slack pillar.
        task.requesterSlackUserID = thread.jid
        task.requesterName = thread.name
        context.insert(task)
        thread.needsTask = false
        try? context.save()
    }

    // MARK: - Slack-parity actions (real sends via Baileys)

    #if os(macOS)
    /// Fills {name}/{first} in a template the way TeamView does.
    private func fill(_ template: String, _ thread: WhatsAppThread, task: String = "") -> String {
        let first = thread.name.split(separator: " ").first.map(String.init) ?? thread.name
        return template
            .replacingOccurrences(of: "{first}", with: first)
            .replacingOccurrences(of: "{name}", with: thread.name)
            .replacingOccurrences(of: "{task}", with: task)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func perform(_ thread: WhatsAppThread, _ body: @escaping () async throws -> Void) {
        busy.insert(thread.jid)
        actionError = nil
        Task {
            defer { busy.remove(thread.jid) }
            do { try await body() }
            catch { actionError = "Couldn't message \(thread.name): \(error.localizedDescription)" }
        }
    }

    private func markDone(_ thread: WhatsAppThread) {
        let text = doneMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { actionError = "Set a Done message in Team ▸ Settings first."; return }
        perform(thread) {
            try await WhatsAppBaileysClient.shared.send(jid: thread.jid, text: text)
            try? await WhatsAppBaileysClient.shared.markRead(jid: thread.jid)
            thread.waitingOnMe = false
            if thread.status == .waitingOnYou {
                thread.status = .idle
                thread.headline = "You marked this done \(Date.now.formatted(date: .omitted, time: .shortened))"
            }
            for task in allTasks where !task.isDone && task.requesterSlackUserID == thread.jid {
                task.isDone = true
                if (task.completionReport ?? "").isEmpty { task.completionReport = text }
                task.completionNotifiedAt = .now
                ReminderCenter.shared.refresh(for: task)
            }
            try? context.save()
        }
    }

    private func askWhatOn(_ thread: WhatsAppThread) {
        let text = fill(checkInMessage, thread)
        guard !text.isEmpty else { actionError = "Set a check-in message in Team ▸ Settings first."; return }
        perform(thread) { try await WhatsAppBaileysClient.shared.send(jid: thread.jid, text: text) }
    }

    private func askEta(_ thread: WhatsAppThread) {
        let openTask = allTasks
            .filter { !$0.isDone && $0.assigneeSlackUserID == thread.jid }
            .sorted { $0.createdAt > $1.createdAt }.first
        let subject = openTask?.title ?? (thread.headline.isEmpty ? "what you're working on" : thread.headline)
        let text = fill(etaMessage, thread, task: subject)
        guard !text.isEmpty else { actionError = "Set an ETA message in Team ▸ Settings first."; return }
        perform(thread) { try await WhatsAppBaileysClient.shared.send(jid: thread.jid, text: text) }
    }

    /// Assign a task to this contact and tell them. Creates the task now;
    /// the draft sheet lets you word the message.
    private func assign(_ thread: WhatsAppThread) {
        let title = thread.suggestedTask.isEmpty ? "Follow up with \(thread.name)" : thread.suggestedTask
        let task = TaskItem(title: title)
        task.assigneeSlackUserID = thread.jid
        task.assigneeName = thread.name
        context.insert(task)
        try? context.save()
        draftTarget = DraftTarget(thread: thread)
    }
    #endif
}

// MARK: - Draft sheet

/// Who a draft goes to; carries the context the composer shows.
struct DraftTarget: Identifiable {
    let id = UUID()
    let name: String
    let phone: String?
    /// Full WhatsApp JID, needed to send directly through Baileys.
    let jid: String
    let contextLine: String

    init(thread: WhatsAppThread) {
        name = thread.name
        phone = thread.phone
        jid = thread.jid
        contextLine = thread.headline
    }

    #if os(macOS)
    init(chat: WAChat) {
        name = chat.name
        phone = chat.phone
        jid = chat.jid
        contextLine = chat.lastMessageText
    }
    #endif
}

/// Compose in Perch, send in WhatsApp. The button opens WhatsApp with the
/// text pre-filled in the real compose box; nothing is sent from here.
private struct DraftMessageView: View {
    let target: DraftTarget
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var sending = false
    @State private var sendError: String?

    /// When WhatsApp is linked directly, Perch can send the message itself.
    /// Otherwise it hands off to the WhatsApp app via a deep link.
    private var canSendDirectly: Bool {
        #if os(macOS)
        return WhatsAppBaileysClient.shared.connectionState.isConnected
        #else
        return false
        #endif
    }

    private var isEmpty: Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Message \(target.name)").font(.headline)
            if !target.contextLine.isEmpty {
                Text(target.contextLine)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            TextEditor(text: $text)
                .frame(minHeight: 100)
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary))

            if !canSendDirectly && target.phone == nil {
                Text("Group chats have no direct compose link — WhatsApp opens and you pick the group; your text is on the clipboard.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let sendError {
                Text(sendError).font(.caption).foregroundStyle(.red)
            }

            HStack {
                Button("Cancel") { dismiss() }
                Spacer()
                if canSendDirectly {
                    Button(sending ? "Sending…" : "Send on WhatsApp") {
                        Task { await sendDirect() }
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(isEmpty || sending)
                } else {
                    Button("Open in WhatsApp") { handOff() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(isEmpty && target.phone != nil)
                }
            }
        }
        .padding()
        .frame(minWidth: 340)
    }

    private func sendDirect() async {
        #if os(macOS)
        sending = true; sendError = nil
        do {
            try await WhatsAppBaileysClient.shared.send(jid: target.jid, text: text)
            try? await WhatsAppBaileysClient.shared.markRead(jid: target.jid)
            dismiss()
        } catch {
            sendError = error.localizedDescription
        }
        sending = false
        #endif
    }

    private func handOff() {
        if target.phone == nil {
            #if os(macOS)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            #else
            UIPasteboard.general.string = text
            #endif
        }
        WhatsAppStore.openDraft(phone: target.phone, text: text)
        dismiss()
    }
}
