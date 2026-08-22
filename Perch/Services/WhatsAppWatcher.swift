#if os(macOS)
import Foundation
import Combine
import SwiftData

/// Keeps the WhatsApp bridge alive and turns new inbound messages into
/// notifications and re-analysis — the WhatsApp counterpart of SlackWatcher.
///
/// Baileys pushes messages in real time, so unlike the Slack watcher this
/// doesn't poll on a timer: it subscribes to the bridge's `new-message`
/// stream. It still throttles *analysis* on a cooldown so a burst of messages
/// costs one model call, not one per message.
@MainActor
final class WhatsAppWatcher: ObservableObject {
    static let shared = WhatsAppWatcher()
    private init() {}

    @Published private(set) var pendingSenders: [String] = []
    @Published private(set) var pendingMessageCount = 0
    @Published var lastError: String?

    static let autoAnalyzeKey = "whatsappAutoAnalyze"
    static let cooldownKey = "whatsappAnalyzeCooldownMinutes"
    static let cooldownOptions = [5, 15, 30, 60]

    static var autoAnalyze: Bool {
        UserDefaults.standard.object(forKey: autoAnalyzeKey) as? Bool ?? true
    }
    static var cooldownMinutes: Int {
        UserDefaults.standard.object(forKey: cooldownKey) as? Int ?? 15
    }

    private var subscription: AnyCancellable?
    private var context: ModelContext?
    private var lastAnalyzedAt: Date?
    private let analyzer = WhatsAppAnalyzer()

    /// Called on app launch. If WhatsApp is linked, brings the bridge up (so it
    /// keeps syncing and receiving in the background) and wires notifications.
    func start(context: ModelContext) {
        self.context = context
        guard WhatsAppBaileysClient.shared.isLinked else { return }

        Task {
            do {
                // Refreshes index.js from the bundle, then launches the sidecar.
                try await WhatsAppBaileysClient.shared.ensureInstalled()
                WhatsAppBaileysClient.shared.start()
            } catch {
                lastError = error.localizedDescription
            }
        }

        guard subscription == nil else { return }
        subscription = WhatsAppBaileysClient.shared.incoming
            .receive(on: RunLoop.main)
            .sink { [weak self] message in self?.handle(message) }
    }

    func clearPending() {
        pendingSenders = []
        pendingMessageCount = 0
    }

    private func handle(_ message: WhatsAppBaileysClient.Incoming) {
        pendingMessageCount += 1
        let label = message.isGroup ? "\(message.name) (group)" : message.name
        pendingSenders = Array(Set(pendingSenders + [label]).prefix(20))
        notify(message)
        maybeAnalyze()
    }

    private func notify(_ message: WhatsAppBaileysClient.Incoming) {
        let preview = message.text.count > 80
            ? String(message.text.prefix(80)) + "…"
            : message.text
        ReminderCenter.shared.notify(
            title: "WhatsApp — \(message.name)",
            body: preview.isEmpty ? "New message" : preview
        )
    }

    /// Re-derive WhatsApp statuses after new messages, throttled so a burst is
    /// one model call. The reply someone just sent is now in the store, so the
    /// analysis picks it up — the same "their reply updates their status by
    /// itself" behaviour the Slack pillar has.
    private func maybeAnalyze() {
        guard Self.autoAnalyze, let context else { return }
        if let last = lastAnalyzedAt,
           Date().timeIntervalSince(last) < TimeInterval(Self.cooldownMinutes * 60) {
            return
        }
        lastAnalyzedAt = .now
        Task { await analyzer.analyzeUnread(context: context) }
    }
}
#endif
