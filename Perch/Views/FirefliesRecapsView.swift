import SwiftUI
import SwiftData

/// Meeting recaps imported from Fireflies: paste an API key once, then import
/// pulls each recorded meeting's summary and turns its action items into tasks.
struct FirefliesRecapsView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: [SortDescriptor(\MeetingRecap.meetingDate, order: .reverse)])
    private var recaps: [MeetingRecap]

    @StateObject private var importer = FirefliesImporter()
    @State private var apiKeyField = ""
    @State private var hasKey = KeychainStore.has(account: FirefliesClient.keychainAccount)
    @State private var keyError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "waveform.badge.mic").foregroundStyle(.tint)
                Text("Meeting recaps").font(.headline)
                Spacer()
                if hasKey {
                    Button {
                        Task { await importer.importRecent(context: context) }
                    } label: {
                        Label(importer.isRunning ? (importer.progressNote.isEmpty ? "Importing…" : importer.progressNote) : "Import from Fireflies",
                              systemImage: "square.and.arrow.down")
                    }
                    .disabled(importer.isRunning)
                }
            }

            if !hasKey {
                keyEntry
            } else {
                if importer.recapsImported > 0 || importer.tasksCreated > 0 {
                    Label("Imported \(importer.recapsImported) meeting\(importer.recapsImported == 1 ? "" : "s"), created \(importer.tasksCreated) task\(importer.tasksCreated == 1 ? "" : "s")", systemImage: "checkmark.circle")
                        .font(.caption).foregroundStyle(.green)
                }
                if let error = importer.lastError {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
                if recaps.isEmpty && !importer.isRunning {
                    Text("No recaps yet. Fireflies records your meetings automatically — press Import to pull their summaries and turn action items into tasks.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                ForEach(recaps.prefix(20)) { recap in recapRow(recap) }

                Button("Disconnect Fireflies") {
                    _ = KeychainStore.delete(account: FirefliesClient.keychainAccount)
                    hasKey = false
                }
                .buttonStyle(.borderless).font(.caption).foregroundStyle(.secondary)
                .padding(.top, 4)
            }
        }
        .padding(14)
        .background(cardBackground)
    }

    // MARK: - Key entry

    private var keyEntry: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Connect Fireflies to import meeting summaries and action items. Get a key from Fireflies → Settings → Developer Settings → API Key.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                SecureField("Fireflies API key", text: $apiKeyField)
                    .textFieldStyle(.roundedBorder)
                Button("Save") { saveKey() }
                    .disabled(apiKeyField.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if let keyError { Text(keyError).font(.caption).foregroundStyle(.red) }
        }
    }

    private func saveKey() {
        let key = apiKeyField.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try KeychainStore.save(key, account: FirefliesClient.keychainAccount)
            apiKeyField = ""
            keyError = nil
            hasKey = true
            Task { await importer.importRecent(context: context) }
        } catch {
            keyError = "Couldn't save the key: \(error.localizedDescription)"
        }
    }

    // MARK: - Recap row

    private func recapRow(_ recap: MeetingRecap) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(recap.title).font(.subheadline.weight(.semibold))
                Spacer()
                if let date = recap.meetingDate {
                    Text(date.formatted(.dateTime.day().month(.abbreviated))).font(.caption2).foregroundStyle(.secondary)
                }
            }
            if !recap.attendeesLine.isEmpty {
                Text(recap.attendeesLine).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            if !recap.overview.isEmpty {
                Text(recap.overview).font(.caption).foregroundStyle(.secondary).lineLimit(4)
            }
            HStack(spacing: 10) {
                if recap.tasksCreated > 0 {
                    Label("\(recap.tasksCreated) task\(recap.tasksCreated == 1 ? "" : "s")", systemImage: "checklist")
                        .font(.caption2).foregroundStyle(.tint)
                }
                if let urlString = recap.transcriptURL, let url = URL(string: urlString) {
                    Link(destination: url) {
                        Label("Transcript", systemImage: "arrow.up.right.square").font(.caption2)
                    }
                }
            }
        }
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(Divider(), alignment: .bottom)
    }

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: 10).fill(.quaternary.opacity(0.4))
    }
}
