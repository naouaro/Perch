import Foundation
import SQLite3
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// A conversation as it appears in the WhatsApp Desktop database.
struct WAChat: Identifiable, Hashable {
    let sessionPK: Int64
    let jid: String
    let name: String
    let unreadCount: Int
    let lastMessageAt: Date?
    let lastMessageText: String

    var id: String { jid }
    var isGroup: Bool { jid.hasSuffix("@g.us") }
    var phone: String? { isGroup ? nil : jid.split(separator: "@").first.map(String.init) }
}

struct WAMessage {
    let text: String
    let fromMe: Bool
    let date: Date
    /// Sender display name inside group chats; nil in one-to-one chats.
    let senderName: String?
}

enum WhatsAppStoreError: LocalizedError {
    case notAvailable
    case sqlite(String)

    var errorDescription: String? {
        switch self {
        case .notAvailable:
            return "WhatsApp Desktop isn't set up on this Mac. Install WhatsApp, sign in via Settings ▸ Linked Devices on your phone, and let it sync."
        case .sqlite(let message):
            return "Couldn't read the WhatsApp database: \(message)"
        }
    }
}

/// Read-only view over the **official WhatsApp Desktop app's** local message
/// store (`ChatStorage.sqlite` in its group container).
///
/// This is deliberately not a WhatsApp client: nothing here talks to
/// WhatsApp's servers, links a device, or sends a message. Perch reads what
/// the official app already synced to this Mac, and "sending" is always a
/// click-to-chat deep link that opens WhatsApp itself with the text
/// pre-filled — the user presses send. There is nothing for Meta to detect
/// because nothing observable happens.
///
/// The schema is Meta's internal one and undocumented; a future WhatsApp
/// update may change it, in which case reads fail cleanly and the feature
/// pauses until adapted. Failure mode is a disabled pillar, never a broken
/// account.
enum WhatsAppStore {
    /// Core Data reference date offset (2001-01-01) used by ZMESSAGEDATE.
    private static let coreDataEpoch: TimeInterval = 978_307_200

    static var storeURL: URL {
        URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/Group Containers/group.net.whatsapp.WhatsApp.shared/ChatStorage.sqlite")
    }

    static var isAvailable: Bool {
        FileManager.default.fileExists(atPath: storeURL.path)
    }

    /// When WhatsApp Desktop last wrote to its store — a stale date means the
    /// app hasn't been open/linked, and the analysis would be reading history.
    static var lastSyncedAt: Date? {
        let fm = FileManager.default
        return ["", "-wal"].compactMap {
            try? fm.attributesOfItem(atPath: storeURL.path + $0)[.modificationDate] as? Date
        }.max()
    }

    // MARK: - Queries

    /// Conversations ordered by their newest message. Ordering comes from
    /// `MAX(ZWAMESSAGE.ZMESSAGEDATE)` rather than the session's own
    /// last-message column, which carries junk sentinel dates on some rows.
    static func recentChats(limit: Int = 60) throws -> [WAChat] {
        let db = try openSnapshot()
        defer { close(db) }

        let sql = """
        SELECT s.Z_PK, s.ZCONTACTJID, s.ZPARTNERNAME, s.ZUNREADCOUNT,
               s.ZLASTMESSAGETEXT, MAX(m.ZMESSAGEDATE)
        FROM ZWACHATSESSION s
        JOIN ZWAMESSAGE m ON m.ZCHATSESSION = s.Z_PK
        WHERE s.ZCONTACTJID IS NOT NULL AND s.ZPARTNERNAME IS NOT NULL
        GROUP BY s.Z_PK
        ORDER BY MAX(m.ZMESSAGEDATE) DESC
        LIMIT ?
        """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw WhatsAppStoreError.sqlite(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int(statement, 1, Int32(limit))

        var chats: [WAChat] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            chats.append(WAChat(
                sessionPK: sqlite3_column_int64(statement, 0),
                jid: text(statement, 1) ?? "",
                name: text(statement, 2) ?? "",
                unreadCount: Int(sqlite3_column_int(statement, 3)),
                lastMessageAt: date(statement, 5),
                lastMessageText: text(statement, 4) ?? ""
            ))
        }
        return chats
    }

    /// The newest `limit` text messages of one conversation, oldest first —
    /// ready to become a transcript.
    static func messages(sessionPK: Int64, limit: Int = 20) throws -> [WAMessage] {
        let db = try openSnapshot()
        defer { close(db) }

        let sql = """
        SELECT ZTEXT, ZISFROMME, ZMESSAGEDATE, ZPUSHNAME
        FROM ZWAMESSAGE
        WHERE ZCHATSESSION = ? AND ZTEXT IS NOT NULL AND ZTEXT != ''
        ORDER BY ZMESSAGEDATE DESC
        LIMIT ?
        """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw WhatsAppStoreError.sqlite(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, sessionPK)
        sqlite3_bind_int(statement, 2, Int32(limit))

        var messages: [WAMessage] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            messages.append(WAMessage(
                text: text(statement, 0) ?? "",
                fromMe: sqlite3_column_int(statement, 1) != 0,
                date: date(statement, 2) ?? .distantPast,
                senderName: text(statement, 3)
            ))
        }
        return messages.reversed()
    }

    // MARK: - Sending (human-in-the-loop, official deep link)

    /// Opens WhatsApp with the message pre-filled in the compose box for that
    /// contact. The user reads, edits, and presses send — Perch never sends.
    /// Groups have no click-to-chat target, so they just open WhatsApp.
    static func openDraft(phone: String?, text draft: String) {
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

    // MARK: - Plumbing

    /// Copies the database (plus WAL sidecars) to a private location and opens
    /// the copy read-only, so the live store WhatsApp is writing to is never
    /// even opened. The copy is remade per call — reads are rare (a refresh),
    /// correctness beats cleverness.
    private static func openSnapshot() throws -> OpaquePointer {
        guard isAvailable else { throw WhatsAppStoreError.notAvailable }

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("perch-wa-snapshot", isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for suffix in ["", "-wal", "-shm"] {
            let source = URL(fileURLWithPath: storeURL.path + suffix)
            guard FileManager.default.fileExists(atPath: source.path) else { continue }
            try FileManager.default.copyItem(
                at: source,
                to: dir.appendingPathComponent("ChatStorage.sqlite" + suffix)
            )
        }

        var db: OpaquePointer?
        let path = dir.appendingPathComponent("ChatStorage.sqlite").path
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "open failed"
            throw WhatsAppStoreError.sqlite(message)
        }
        return db
    }

    private static func close(_ db: OpaquePointer) {
        sqlite3_close(db)
    }

    private static func text(_ statement: OpaquePointer?, _ column: Int32) -> String? {
        guard let cString = sqlite3_column_text(statement, column) else { return nil }
        let value = String(cString: cString)
        return value.isEmpty ? nil : value
    }

    private static func date(_ statement: OpaquePointer?, _ column: Int32) -> Date? {
        guard sqlite3_column_type(statement, column) != SQLITE_NULL else { return nil }
        var seconds = sqlite3_column_double(statement, column)
        // A handful of rows carry sentinel values thousands of years out;
        // treat anything more than a year in the future as milliseconds.
        if seconds > Date.now.timeIntervalSinceReferenceDate + 31_536_000 {
            seconds /= 1000
        }
        guard seconds > 0 else { return nil }
        return Date(timeIntervalSinceReferenceDate: seconds)
    }
}
