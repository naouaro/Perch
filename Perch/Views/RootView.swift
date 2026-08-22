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
    @AppStorage("didFinishWelcome") private var didFinishWelcome = false
    @State private var showingWelcome = false

    var body: some View {
        shell
            .sheet(isPresented: $showingWelcome) { WelcomeView() }
            .task {
                // First run: walk them through it rather than leaving an empty
                // board and a gear icon to find.
                if !didFinishWelcome { showingWelcome = true }
                ReminderCenter.shared.requestAuthorizationIfNeeded()
                if !didSeedSampleData {
                    SampleData.seedIfEmpty(context)
                    didSeedSampleData = true
                }
                #if os(macOS)
                // Bring the WhatsApp bridge up if linked, so it keeps syncing
                // and notifies on new messages even when the tab isn't open.
                WhatsAppWatcher.shared.start(context: context)
                #endif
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
