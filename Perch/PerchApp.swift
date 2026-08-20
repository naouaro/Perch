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
    /// Settings toggle. Only takes effect when the build also carries the
    /// iCloud → CloudKit capability (Signing & Capabilities, your own team) —
    /// the public repo ships team-free, so cloners stay local unless they add
    /// it. See README → "Sync between your devices".
    static let iCloudSyncKey = "iCloudSyncEnabled"

    let sharedModelContainer: ModelContainer = {
        let schema = Schema([TaskItem.self, Project.self, SlackAccount.self, TeamMember.self, AvailabilityRule.self, GoogleAccount.self, MeetingBooking.self])

        // Opted in: try CloudKit first. Any failure (no capability, no iCloud
        // account, no network entitlement) falls through to local rather than
        // taking the app down — sync is an upgrade, never a requirement.
        if UserDefaults.standard.bool(forKey: Self.iCloudSyncKey) {
            let cloud = ModelConfiguration(
                schema: schema,
                isStoredInMemoryOnly: false,
                cloudKitDatabase: .automatic
            )
            if let container = try? ModelContainer(for: schema, configurations: [cloud]) {
                return container
            }
        }

        let configuration = ModelConfiguration(
            schema: schema,
            isStoredInMemoryOnly: false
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
