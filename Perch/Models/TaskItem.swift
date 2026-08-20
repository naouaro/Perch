import Foundation
import SwiftData

// Every stored attribute in every model carries a default value: CloudKit
// sync (optional, see PerchApp) requires attributes to be optional or
// defaulted so records can materialise in any order on another device.
@Model
final class TaskItem {
    var title: String = ""
    var notes: String = ""
    var isDone: Bool = false
    var createdAt: Date = Date.now
    var dueDate: Date?
    /// Stored raw value for `Priority`. SwiftData persists the primitive; the
    /// `priority` computed property gives a typed view of it.
    var priorityRaw: Int = Priority.normal.rawValue
    /// Manual ordering index for drag-to-reorder.
    var sortIndex: Double = 0

    /// The project this task belongs to (nil = no project / "All Tasks").
    var project: Project?

    /// Slack user this task is assigned to, if any. Stored as plain IDs rather
    /// than a relationship so the task survives a teammate being re-synced.
    var assigneeSlackUserID: String?
    /// Denormalized for display, so a task still reads correctly if the
    /// teammate row is gone.
    var assigneeName: String?
    /// When the Slack DM about this assignment actually went out. Nil means
    /// they were never told.
    var assigneeNotifiedAt: Date?

    /// The teammate who is *waiting on you* for this — the mirror of
    /// `assignee`. A follow-up task is your work on their behalf, so it counts
    /// against your load, not theirs.
    var requesterSlackUserID: String?
    var requesterName: String?
    /// What you actually did. Required before a task with a requester can be
    /// completed, because it becomes the update they receive.
    var completionReport: String?
    /// When the "this is done" DM went out.
    var completionNotifiedAt: Date?
    /// Created by the analyzer rather than by hand.
    var autoCreated: Bool = false

    /// When true and a `dueDate` is set, a local notification is scheduled.
    var hasReminder: Bool = false
    /// Identifier of the scheduled `UNNotificationRequest`, so it can be updated
    /// or cancelled later. `nil` until a reminder is first scheduled.
    var reminderID: String?

    init(
        title: String,
        notes: String = "",
        isDone: Bool = false,
        createdAt: Date = .now,
        dueDate: Date? = nil,
        priority: Priority = .normal,
        sortIndex: Double = 0,
        project: Project? = nil,
        hasReminder: Bool = false,
        assigneeSlackUserID: String? = nil,
        assigneeName: String? = nil,
        requesterSlackUserID: String? = nil,
        requesterName: String? = nil
    ) {
        self.title = title
        self.notes = notes
        self.isDone = isDone
        self.createdAt = createdAt
        self.dueDate = dueDate
        self.priorityRaw = priority.rawValue
        self.sortIndex = sortIndex
        self.project = project
        self.hasReminder = hasReminder
        self.assigneeSlackUserID = assigneeSlackUserID
        self.assigneeName = assigneeName
        self.requesterSlackUserID = requesterSlackUserID
        self.requesterName = requesterName
        self.reminderID = nil
    }

    var priority: Priority {
        get { Priority(rawValue: priorityRaw) ?? .normal }
        set { priorityRaw = newValue.rawValue }
    }

    /// A task that owes someone an update when it closes.
    var hasRequester: Bool {
        !(requesterSlackUserID ?? "").isEmpty
    }

    /// True when a due date exists and is in the past (and the task isn't done).
    var isOverdue: Bool {
        guard let dueDate, !isDone else { return false }
        return dueDate < .now
    }

    /// Whether a reminder should currently be scheduled for this task.
    var reminderIsEligible: Bool {
        guard hasReminder, !isDone, let dueDate else { return false }
        return dueDate > .now
    }
}
