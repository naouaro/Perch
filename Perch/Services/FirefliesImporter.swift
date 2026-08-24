import Foundation
import SwiftData

/// Imports Fireflies meeting transcripts into Perch: one `MeetingRecap` per
/// meeting (from Fireflies' AI summary), and a task per action item. Skips
/// meetings already imported so re-running never duplicates.
@MainActor
final class FirefliesImporter: ObservableObject {
    @Published var isRunning = false
    @Published var progressNote = ""
    @Published var lastError: String?
    @Published var lastRunAt: Date?
    @Published var recapsImported = 0
    @Published var tasksCreated = 0

    func importRecent(limit: Int = 25, context: ModelContext) async {
        guard !isRunning else { return }
        guard let key = KeychainStore.read(account: FirefliesClient.keychainAccount), !key.isEmpty else {
            lastError = FirefliesClient.FirefliesError.noKey.errorDescription
            return
        }

        isRunning = true
        lastError = nil
        recapsImported = 0
        tasksCreated = 0
        defer { isRunning = false; progressNote = "" }

        do {
            progressNote = "Fetching meetings from Fireflies…"
            let transcripts = try await FirefliesClient(apiKey: key).recentTranscripts(limit: limit)

            let existing = (try? context.fetch(FetchDescriptor<MeetingRecap>())) ?? []
            let alreadyImported = Set(existing.map(\.sourceID))
            let members = (try? context.fetch(FetchDescriptor<TeamMember>())) ?? []
            let openTasks = (try? context.fetch(FetchDescriptor<TaskItem>())) ?? []
            var nextIndex = (openTasks.map(\.sortIndex).max() ?? 0) + 1

            for transcript in transcripts where !alreadyImported.contains(transcript.id) {
                let recap = MeetingRecap(
                    sourceID: transcript.id,
                    title: transcript.title ?? "Untitled meeting"
                )
                recap.meetingDate = transcript.meetingDate
                recap.overview = transcript.summary?.overview ?? ""
                recap.participants = transcript.attendeeNames
                recap.transcriptURL = transcript.transcript_url
                recap.durationMinutes = Int(transcript.duration ?? 0)
                context.insert(recap)
                recapsImported += 1

                // One task per action item, owner matched to a teammate when
                // the name lines up, and linked back to the meeting title.
                let items = FirefliesClient.parseActionItems(transcript.summary?.action_items)
                for item in items {
                    let task = TaskItem(
                        title: item.title,
                        notes: "From meeting: \(recap.title)",
                        priority: .normal,
                        sortIndex: nextIndex
                    )
                    if let owner = item.owner,
                       let member = members.first(where: { $0.bestName.localizedCaseInsensitiveContains(owner) || owner.localizedCaseInsensitiveContains($0.bestName) }) {
                        task.assigneeSlackUserID = member.slackUserID
                        task.assigneeName = member.bestName
                    } else if let owner = item.owner {
                        task.assigneeName = owner
                    }
                    task.autoCreated = true
                    context.insert(task)
                    nextIndex += 1
                    tasksCreated += 1
                    recap.tasksCreated += 1
                }
            }

            try? context.save()
            lastRunAt = .now
            if recapsImported == 0 {
                progressNote = ""
                lastError = transcripts.isEmpty
                    ? "No meetings found in Fireflies yet."
                    : nil
            }
        } catch {
            lastError = error.localizedDescription
        }
    }
}
