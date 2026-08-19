import SwiftUI

/// Fixed palette + icon set for projects, referenced by index so only a small
/// integer needs to be persisted.
enum ProjectPalette {
    static let colors: [Color] = [
        .blue, .purple, .pink, .red, .orange,
        .yellow, .green, .teal, .indigo, .brown
    ]

    static func color(at index: Int) -> Color {
        guard !colors.isEmpty else { return .blue }
        let wrapped = ((index % colors.count) + colors.count) % colors.count
        return colors[wrapped]
    }

    static let symbols: [String] = [
        "folder", "briefcase", "house", "book", "cart",
        "heart", "star", "flag", "leaf", "bolt",
        "paintbrush", "gamecontroller", "airplane", "graduationcap", "hammer",
        "music.note"
    ]
}
