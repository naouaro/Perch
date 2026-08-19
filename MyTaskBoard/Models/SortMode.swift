import Foundation

enum SortMode: String, CaseIterable, Identifiable {
    case manual = "Manual"
    case priority = "Priority"
    case dueDate = "Due Date"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .manual:   return "line.3.horizontal"
        case .priority: return "exclamationmark.triangle"
        case .dueDate:  return "calendar"
        }
    }
}
