import SwiftUI
import SwiftData

@Model
final class Project {
    var name: String = ""
    /// Index into `ProjectPalette.colors`.
    var colorIndex: Int = 0
    /// SF Symbol name for the project's icon.
    var symbol: String = "folder"
    var createdAt: Date = Date.now
    var sortIndex: Double = 0

    /// The workspace this project belongs to (nil = ungrouped). Set as the
    /// inverse of `Workspace.projects`.
    var workspace: Workspace?

    /// Tasks belonging to this project. Deleting a project detaches its tasks
    /// (they fall back to "All Tasks") rather than deleting them.
    /// Optional because CloudKit requires every relationship to be optional;
    /// read through `allTasks` for the non-optional view.
    @Relationship(deleteRule: .nullify, inverse: \TaskItem.project)
    var tasks: [TaskItem]? = []

    init(
        name: String,
        colorIndex: Int = 0,
        symbol: String = "folder",
        createdAt: Date = .now,
        sortIndex: Double = 0
    ) {
        self.name = name
        self.colorIndex = colorIndex
        self.symbol = symbol
        self.createdAt = createdAt
        self.sortIndex = sortIndex
    }

    var color: Color { ProjectPalette.color(at: colorIndex) }

    var allTasks: [TaskItem] { tasks ?? [] }

    var activeCount: Int { allTasks.lazy.filter { !$0.isDone }.count }
}
