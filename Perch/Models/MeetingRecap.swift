import Foundation
import SwiftData

/// A recap of one recorded meeting, imported from Fireflies: the AI summary
/// and the tasks Perch created from its action items. Persisted (and synced)
/// so the recap is on every device and re-imports don't duplicate it.
///
/// All properties are optional-or-defaulted and there are no relationships,
/// per CloudKit's schema rules.
@Model
final class MeetingRecap {
    /// Fireflies' transcript id — the de-duplication key.
    var sourceID: String = ""
    var title: String = ""
    var meetingDate: Date?
    var overview: String = ""
    var participants: [String] = []
    var transcriptURL: String?
    var durationMinutes: Int = 0
    var tasksCreated: Int = 0
    var importedAt: Date = Date.now

    init(sourceID: String, title: String) {
        self.sourceID = sourceID
        self.title = title
    }

    var attendeesLine: String {
        participants.isEmpty ? "" : participants.prefix(6).joined(separator: ", ")
    }
}
