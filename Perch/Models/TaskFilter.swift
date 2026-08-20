import Foundation

enum TaskFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case active = "Active"
    /// Open work parked on a date — a teammate's committed time, or a due date
    /// you set. This is where a postponed item lives until it comes back round.
    case waiting = "Waiting"
    case done = "Done"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .all:     return "tray.full"
        case .active:  return "circle"
        case .waiting: return "hourglass"
        case .done:    return "checkmark.circle"
        }
    }
}
