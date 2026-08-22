import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// A WhatsApp conversation, as surfaced by the Baileys bridge.
struct WAChat: Identifiable, Hashable {
    let jid: String
    let name: String
    let unreadCount: Int
    let lastMessageAt: Date?
    let lastMessageText: String

    var id: String { jid }
    var isGroup: Bool { jid.hasSuffix("@g.us") }
    /// Digits for a click-to-chat link; nil for groups, which have no number.
    var phone: String? { isGroup ? nil : jid.split(separator: "@").first.map(String.init) }
}

/// One message inside a conversation.
struct WAMessage {
    let text: String
    let fromMe: Bool
    let date: Date
    /// Sender name inside a group; nil in one-to-one chats.
    let senderName: String?
}

/// Opens the WhatsApp app with a message pre-filled in the compose box via the
/// official click-to-chat link. Used on iPhone/iPad, which reflect the Mac's
/// board but can't send through the (Mac-only) bridge — so the phone hands off
/// to the WhatsApp app and the person taps send. Groups have no click-to-chat
/// target, so WhatsApp just opens.
enum WhatsAppDraft {
    static func open(phone: String?, text draft: String) {
        var components = URLComponents()
        components.scheme = "whatsapp"
        components.host = "send"
        var items: [URLQueryItem] = []
        if let phone { items.append(URLQueryItem(name: "phone", value: phone)) }
        if !draft.isEmpty { items.append(URLQueryItem(name: "text", value: draft)) }
        components.queryItems = items.isEmpty ? nil : items
        guard let url = components.url else { return }
        #if os(macOS)
        NSWorkspace.shared.open(url)
        #else
        UIApplication.shared.open(url)
        #endif
    }
}
