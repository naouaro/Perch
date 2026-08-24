import SwiftUI
import SwiftData

/// A top-level container that owns projects. A workspace is tied to the Slack
/// account that owns it (`slackTeamID`), so work is organised the way your
/// teams are: Workspace → Projects → Tasks.
///
/// All properties are optional-or-defaulted and the relationship is optional,
/// per CloudKit's schema rules.
@Model
final class Workspace {
    var name: String = ""
    /// The owning Slack account's `teamID`. nil for a workspace not tied to a
    /// Slack team.
    var slackTeamID: String?
    var colorIndex: Int = 0
    var symbol: String = "building.2"
    var sortIndex: Double = 0
    var createdAt: Date = Date.now

    /// Projects in this workspace. Deleting a workspace detaches its projects
    /// (they fall back to "No workspace") rather than deleting them.
    @Relationship(deleteRule: .nullify, inverse: \Project.workspace)
    var projects: [Project]? = []

    init(name: String, slackTeamID: String? = nil, colorIndex: Int = 0, symbol: String = "building.2", sortIndex: Double = 0) {
        self.name = name
        self.slackTeamID = slackTeamID
        self.colorIndex = colorIndex
        self.symbol = symbol
        self.sortIndex = sortIndex
    }

    var allProjects: [Project] { projects ?? [] }
    var color: Color { ProjectPalette.color(at: colorIndex) }
    var activeCount: Int { allProjects.reduce(0) { $0 + $1.activeCount } }
}
