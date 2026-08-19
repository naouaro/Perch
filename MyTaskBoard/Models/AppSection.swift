import SwiftUI

/// The app's top-level tabs. Persisted through `@AppStorage("appSection")` so
/// the shell reopens on whichever one you left it on.
enum AppSection: String, CaseIterable, Identifiable {
    case tasks
    case team

    var id: String { rawValue }

    var title: String {
        switch self {
        case .tasks: return "Tasks"
        case .team:  return "Team"
        }
    }

    var symbol: String {
        switch self {
        case .tasks: return "checklist"
        case .team:  return "person.2"
        }
    }
}
