import Foundation
import SwiftData

/// A WhatsApp conversation Perch has analyzed or the user chose to track.
///
/// Only the *derived* reading is persisted — raw chat text is assembled into
/// one prompt on the Mac, sent, and discarded, exactly like the Slack pillar.
/// Persisting these (rather than rendering live from the WhatsApp database)
/// is what lets the iPhone and iPad see the results through iCloud sync: the
/// Mac is the workstation that reads, everything else reflects.
///
/// All properties are optional-or-defaulted and relationships absent, per
/// CloudKit's schema rules.
@Model
final class WhatsAppThread {
    /// WhatsApp's stable chat identifier: `<digits>@s.whatsapp.net` for a
    /// person, `<id>@g.us` for a group.
    var jid: String = ""
    var name: String = ""
    var isGroup: Bool = false
    var unreadCount: Int = 0
    var lastMessageAt: Date?
    var lastMessageText: String = ""

    var statusRaw: Int = MemberStatus.unknown.rawValue
    var headline: String = ""
    var detail: String = ""
    var evidence: [String] = []
    var waitingOnMe: Bool = false
    var needsTask: Bool = false
    var suggestedTask: String = ""

    var analyzedAt: Date?
    /// Kept on the board even when there's nothing unread — the user picked
    /// this person off the recent list to watch, WhatsApp's version of being
    /// on the team roster.
    var isTracked: Bool = false
    var createdAt: Date = Date.now

    init(jid: String, name: String, isGroup: Bool = false) {
        self.jid = jid
        self.name = name
        self.isGroup = isGroup
    }

    var status: MemberStatus {
        get { MemberStatus(rawValue: statusRaw) ?? .unknown }
        set { statusRaw = newValue.rawValue }
    }

    /// Digits suitable for WhatsApp's click-to-chat link; nil for groups,
    /// which have no phone number to deep-link to.
    var phone: String? {
        isGroup ? nil : jid.split(separator: "@").first.map(String.init)
    }
}
