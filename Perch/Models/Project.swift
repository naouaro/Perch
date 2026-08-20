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

    /// Tasks belonging to this project. Deleting a project detaches its tasks
    /// (they fall back to "All Tasks") rather than deleting them.
    @Relationship(deleteRule: .nullify, inverse: \TaskItem.project)
    var tasks: [TaskItem] = []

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

    var activeCount: Int { tasks.lazy.filter { !$0.isDone }.count }
}
