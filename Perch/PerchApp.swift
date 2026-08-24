import SwiftUI
import SwiftData

@main
struct PerchApp: App {
    /// Shared SwiftData store, synced through the user's private iCloud when
    /// possible and local-only otherwise.
    ///
    /// The project carries the iCloud → CloudKit capability wired to
    /// `iCloud.$(CFBundleIdentifier)`, so any properly signed build syncs out
    /// of the box. Settings ▸ Devices toggle, on by default; turning it off
    /// (or any CloudKit failure — signed out of iCloud, a build without the
    /// entitlement) falls back to local storage rather than taking the app
    /// down. See README → "Sync between your devices".
    static let iCloudSyncKey = "iCloudSyncEnabled"

    /// On unless the user explicitly switched it off.
    static var iCloudSyncEnabled: Bool {
        UserDefaults.standard.object(forKey: iCloudSyncKey) as? Bool ?? true
    }

    /// Whether the store actually came up CloudKit-backed this launch, and if
    /// not, why — so Settings ▸ Devices can say "syncing" or name the real
    /// problem instead of failing silently.
    static private(set) var syncActive = false
    static private(set) var syncStartupError: String?

    let sharedModelContainer: ModelContainer = {
        let schema = Schema([TaskItem.self, Project.self, Workspace.self, SlackAccount.self, TeamMember.self, AvailabilityRule.self, GoogleAccount.self, MeetingBooking.self, WhatsAppThread.self, MeetingRecap.self])

        // Try CloudKit first. Any failure (no capability, no iCloud account,
        // no network entitlement) falls through to local rather than taking
        // the app down — sync is an upgrade, never a requirement.
        if Self.iCloudSyncEnabled {
            let cloud = ModelConfiguration(
                schema: schema,
                isStoredInMemoryOnly: false,
                cloudKitDatabase: .automatic
            )
            do {
                let container = try ModelContainer(for: schema, configurations: [cloud])
                Self.syncActive = true
                return container
            } catch {
                Self.syncStartupError = error.localizedDescription
                print("Perch: iCloud sync unavailable, running locally — \(error)")
            }
        }

        // Explicitly `.none`: with the iCloud entitlement present, the default
        // would auto-detect CloudKit and re-run its schema rules — which is
        // exactly what this fallback must survive.
        let configuration = ModelConfiguration(
            schema: schema,
            isStoredInMemoryOnly: false,
            cloudKitDatabase: .none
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
