import Foundation
import SwiftData

/// Seeds a small, realistic example the first time the app runs so the
/// projects / priorities / reminders features are visible immediately.
/// Runs once (guarded by the caller) and only when the store is empty.
enum SampleData {
    static func seedIfEmpty(_ context: ModelContext) {
        let projectCount = (try? context.fetchCount(FetchDescriptor<Project>())) ?? 0
        let taskCount = (try? context.fetchCount(FetchDescriptor<TaskItem>())) ?? 0
        guard projectCount == 0, taskCount == 0 else { return }

        // Projects: name, colorIndex (ProjectPalette), SF Symbol.
        let work = Project(name: "Work", colorIndex: 0, symbol: "briefcase", sortIndex: 0)
        let personal = Project(name: "Personal", colorIndex: 6, symbol: "house", sortIndex: 1)
        let study = Project(name: "Study", colorIndex: 1, symbol: "graduationcap", sortIndex: 2)
        [work, personal, study].forEach(context.insert)

        var order = 0.0
        func makeTask(
            _ title: String,
            notes: String = "",
            project: Project?,
            priority: Priority,
            due: Date? = nil,
            remind: Bool = false
        ) -> TaskItem {
            let task = TaskItem(
                title: title,
                notes: notes,
                dueDate: due,
                priority: priority,
                sortIndex: order,
                project: project,
                hasReminder: remind
            )
            order += 1
            context.insert(task)
            if remind { ReminderCenter.shared.refresh(for: task) }
            return task
        }

        _ = makeTask("Finish quarterly report",
                     notes: "Pull Q2 numbers from the dashboard, add the summary slide, send to Sam for review.",
                     project: work, priority: .high,
                     due: at(hour: 9, daysFromNow: 1), remind: true)
        _ = makeTask("Reply to client email", project: work, priority: .normal)
        _ = makeTask("Prep Monday standup", project: work, priority: .low)

        _ = makeTask("Call the plumber", project: personal, priority: .normal,
                     due: Date.now.addingTimeInterval(2 * 3600), remind: true)
        _ = makeTask("Buy groceries", project: personal, priority: .low)

        _ = makeTask("Submit assignment", project: study, priority: .high,
                     due: at(hour: 17, daysFromNow: 3), remind: true)
        _ = makeTask("Read chapter 5", project: study, priority: .normal)

        _ = makeTask("Water the plants", project: nil, priority: .low)
    }

    /// A date `daysFromNow` days ahead at the given hour (minute 0).
    private static func at(hour: Int, daysFromNow: Int) -> Date {
        let cal = Calendar.current
        let base = cal.date(byAdding: .day, value: daysFromNow, to: .now) ?? .now
        return cal.date(bySettingHour: hour, minute: 0, second: 0, of: base) ?? base
    }
}
