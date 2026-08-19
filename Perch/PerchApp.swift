import SwiftUI
import SwiftData

@main
struct PerchApp: App {
    /// Shared SwiftData store.
    ///
    /// Right now this is **local, on-device** storage. To turn on iCloud sync
    /// across Mac / iPad / iPhone later, build the `ModelConfiguration` with
    /// `cloudKitDatabase: .automatic` and add the iCloud + CloudKit capability
    /// in the target's Signing & Capabilities.
    let sharedModelContainer: ModelContainer = {
        let schema = Schema([TaskItem.self, Project.self, SlackAccount.self, TeamMember.self, AvailabilityRule.self, GoogleAccount.self, MeetingBooking.self])
        let configuration = ModelConfiguration(
            schema: schema,
            isStoredInMemoryOnly: false
            // , cloudKitDatabase: .automatic   // <-- flip this on to enable iCloud sync
        )
        do {
            return try ModelContainer(for: schema, configurations: [configuration])
        } catch {
            // The schema is still evolving during development. Rather than crash
            // on an incompatible on-disk store, reset it and try once more.
            // (Remove this fallback once real migrations / iCloud are in place.)
            resetStore(at: configuration.url)
            do {
                return try ModelContainer(for: schema, configurations: [configuration])
            } catch {
                fatalError("Could not create ModelContainer: \(error)")
            }
        }
    }()

    var body: some Scene {
        WindowGroup {
            RootView()
                .task { ReminderCenter.shared.requestAuthorizationIfNeeded() }
        }
        .modelContainer(sharedModelContainer)
        #if os(macOS)
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 360, height: 560)
        .commands {
            CommandGroup(replacing: .newItem) {}
        }
        #endif
    }
}

/// Delete the SwiftData store files (main + WAL/SHM sidecars) so a fresh one
/// can be created after an incompatible schema change.
private func resetStore(at url: URL) {
    let fm = FileManager.default
    for suffix in ["", "-wal", "-shm"] {
        let sidecar = url.deletingLastPathComponent()
            .appendingPathComponent(url.lastPathComponent + suffix)
        try? fm.removeItem(at: sidecar)
    }
}
