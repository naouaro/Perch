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

    @StateObject private var analyzer = WhatsAppAnalyzer()
    @State private var recentChats: [WAChat] = []
    @State private var draftTarget: DraftTarget?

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
        .task { refreshRecent() }
        #endif
    }

    // MARK: - Mac header: availability, freshness, the read button

    #if os(macOS)
    @ViewBuilder
    private var headerSection: some View {
        Section {
            if !WhatsAppStore.isAvailable {
                Label {
                    Text("WhatsApp Desktop isn't set up on this Mac. Install it, link it from your phone (Settings ▸ Linked Devices), let it sync, then come back.")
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
            }
        }
    }

    private func refreshRecent() {
        recentChats = (try? WhatsAppStore.recentChats(limit: 60)) ?? []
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
                Button("Message") {
                    draftTarget = DraftTarget(thread: thread)
                }
                .buttonStyle(.borderless)

                if thread.needsTask {
                    Button("Add task") { addTask(for: thread) }
                        .buttonStyle(.borderless)
                }

                Spacer()

                Button(thread.isTracked ? "Untrack" : "Track") {
                    thread.isTracked.toggle()
                }
                .buttonStyle(.borderless)
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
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
        context.insert(TaskItem(title: title, notes: thread.detail))
        thread.needsTask = false
        try? context.save()
    }
}

// MARK: - Draft sheet

/// Who a draft goes to; carries the context the composer shows.
struct DraftTarget: Identifiable {
    let id = UUID()
    let name: String
    let phone: String?
    let contextLine: String

    init(thread: WhatsAppThread) {
        name = thread.name
        phone = thread.phone
        contextLine = thread.headline
    }

    #if os(macOS)
    init(chat: WAChat) {
        name = chat.name
        phone = chat.phone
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
            if target.phone == nil {
                Text("Group chats have no direct compose link — WhatsApp opens and you pick the group; your text is on the clipboard.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Button("Cancel") { dismiss() }
                Spacer()
                Button("Open in WhatsApp") {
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
                .keyboardShortcut(.defaultAction)
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && target.phone != nil)
            }
        }
        .padding()
        .frame(minWidth: 340)
    }
}
