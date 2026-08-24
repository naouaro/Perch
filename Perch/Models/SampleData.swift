import Foundation
import SwiftData

/// Perch used to seed example projects and tasks on first run. It no longer
/// does — a new install starts clean. This now only *removes* that old sample
/// data, once, matched narrowly so real work is never touched.
enum SampleData {
    /// The exact first-run seed, used to recognise and delete it.
    private static let seedProjects: [(name: String, symbol: String)] = [
        ("Work", "briefcase"), ("Personal", "house"), ("Study", "graduationcap")
    ]
    private static let seedTaskTitles: Set<String> = [
        "Finish quarterly report", "Reply to client email", "Prep Monday standup",
        "Call the plumber", "Buy groceries", "Submit assignment",
        "Read chapter 5", "Water the plants"
    ]

    static func purge(_ context: ModelContext) {
        // Seed projects: match name AND icon so a real project you named "Work"
        // isn't mistaken for the sample. Deleting nullifies (doesn't delete)
        // any tasks under them.
        let projects = (try? context.fetch(FetchDescriptor<Project>())) ?? []
        for project in projects
        where seedProjects.contains(where: { $0.name == project.name && $0.symbol == project.symbol }) {
            context.delete(project)
        }

        // Seed tasks: exact title, and only if not auto-created (so a real
        // "Buy groceries" task Perch made from a message survives).
        let tasks = (try? context.fetch(FetchDescriptor<TaskItem>())) ?? []
        for task in tasks where seedTaskTitles.contains(task.title) && !task.autoCreated {
            context.delete(task)
        }

        try? context.save()
    }
}
