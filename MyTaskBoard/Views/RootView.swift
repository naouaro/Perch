import SwiftUI
import SwiftData

/// Chooses the right shell per platform.
///
/// - macOS: a floating, always-on-top panel with a custom top bar, a project
///   picker, and the "minimize in place" (shrink-to-pill) behavior.
/// - iOS / iPadOS: a `NavigationSplitView` with a projects sidebar and the
///   board as the detail.
struct RootView: View {
    @Environment(\.modelContext) private var context
    @AppStorage("didSeedSampleData") private var didSeedSampleData = false

    var body: some View {
        shell
            .task {
                ReminderCenter.shared.requestAuthorizationIfNeeded()
                if !didSeedSampleData {
                    SampleData.seedIfEmpty(context)
                    didSeedSampleData = true
                }
            }
    }

    @ViewBuilder
    private var shell: some View {
        #if os(macOS)
        MacFloatingRoot()
        #else
        MobileRootView()
        #endif
    }
}
