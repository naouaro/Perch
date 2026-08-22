import SwiftUI

/// The app's top-level tabs. Persisted through `@AppStorage("appSection")` so
/// the shell reopens on whichever one you left it on.
enum AppSection: String, CaseIterable, Identifiable {
    case tasks
    case team
    case whatsapp
    case meetings
    case calendar

    var id: String { rawValue }

    var title: String {
        switch self {
        case .tasks: return "Tasks"
        case .team:  return "Team"
        case .whatsapp: return "WhatsApp"
        case .meetings: return "Meetings"
        case .calendar: return "Calendar"
        }
    }

    var symbol: String {
        switch self {
        case .tasks: return "checklist"
        case .team:  return "person.2"
        case .whatsapp: return "bubble.left.and.text.bubble.right"
        case .meetings: return "clock"
        case .calendar: return "calendar"
        }
    }
}
