#if os(macOS)
import Foundation
import Combine

/// Supervises the Node "bridge" sidecar (whatsapp-bridge/index.js) that links
/// to WhatsApp through Baileys, and speaks its newline-delimited JSON protocol.
///
/// This is the WhatsApp source: it links a device (unofficially) and can both
/// read and send. It is opt-in, per-user, and the linking UI states the
/// account-ban trade-off before any QR is scanned.
/// Only the Mac runs it — a phone can't spawn Node — which is why the Mac is
/// the workstation and the phone reflects it.
///
/// Lifecycle: `start()` spawns and supervises the process; `connectionState`
/// and `qrString` drive the pairing UI; requests are async and resolve when
/// the sidecar answers the matching `id`.
@MainActor
final class WhatsAppBaileysClient: ObservableObject {
    static let shared = WhatsAppBaileysClient()

    enum ConnectionState: Equatable {
        case stopped
        case starting
        case awaitingScan
        case connecting
        case connected
        case loggedOut
        case nodeMissing
        case failed(String)

        var isConnected: Bool { self == .connected }
    }

    @Published private(set) var connectionState: ConnectionState = .stopped
    @Published private(set) var qrString: String?
    @Published private(set) var knownChatCount = 0

    /// WhatsApp streams history in chunks over several minutes after a fresh
    /// link. These track it so the UI can show progress and tell the user to
    /// wait rather than relink (which restarts the sync from zero).
    @Published private(set) var historyProgress: Int?      // 0–100, nil once done/idle
    @Published private(set) var historySyncComplete = false

    /// A genuinely new inbound WhatsApp message, forwarded from the sidecar's
    /// `new-message` event. WhatsAppWatcher subscribes to drive notifications
    /// and re-analysis — the mirror of SlackWatcher reacting to new Slack DMs.
    struct Incoming { let jid: String; let name: String; let text: String; let isGroup: Bool }
    let incoming = PassthroughSubject<Incoming, Never>()

    private var process: Process?
    private var stdinHandle: FileHandle?
    private var lineBuffer = Data()
    private var nextID = 1
    private var pending: [Int: CheckedContinuation<Any?, Error>] = [:]

    enum BridgeError: LocalizedError {
        case nodeMissing
        case notRunning
        case bridgeMissing
        case remote(String)

        var errorDescription: String? {
            switch self {
            case .nodeMissing:
                return "Node.js isn't installed. Install it (e.g. `brew install node`) and reopen Perch — the WhatsApp bridge needs it."
            case .notRunning:
                return "The WhatsApp bridge isn't running. Link WhatsApp from Settings first."
            case .bridgeMissing:
                return "The WhatsApp bridge files are missing from this build."
            case .remote(let message):
                return message
            }
        }
    }

    // MARK: - Node & bridge discovery

    private static let nodeCandidates: [String] = {
        var paths = ["/opt/homebrew/bin/node", "/usr/local/bin/node"]
        // nvm installs live under ~/.nvm/versions/node/<v>/bin/node; pick the
        // newest present. A GUI app sees none of this on its PATH.
        let nvm = NSHomeDirectory() + "/.nvm/versions/node"
        if let versions = try? FileManager.default.contentsOfDirectory(atPath: nvm) {
            for version in versions.sorted(by: >) {
                paths.append("\(nvm)/\(version)/bin/node")
            }
        }
        return paths
    }()

    static func locateNode() -> String? {
        let fileManager = FileManager.default
        if let known = nodeCandidates.first(where: { fileManager.isExecutableFile(atPath: $0) }) {
            return known
        }
        // Last resort: a login shell, which sources nvm/asdf/etc.
        let probe = Process()
        probe.executableURL = URL(fileURLWithPath: "/bin/zsh")
        probe.arguments = ["-lc", "command -v node"]
        let pipe = Pipe()
        probe.standardOutput = pipe
        try? probe.run()
        probe.waitUntilExit()
        let path = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return fileManager.isExecutableFile(atPath: path) ? path : nil
    }

    /// The bridge is copied into Application Support on first run (so its
    /// node_modules can be installed there); the pristine copy ships in the
    /// app bundle's Resources.
    static var bridgeInstallDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Perch/whatsapp-bridge", isDirectory: true)
        return base
    }

    static var dataDir: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Perch/whatsapp-data", isDirectory: true)
    }

    /// Where the pristine bridge sources sit in the app bundle. Xcode's
    /// synchronized-group resource copy flattens `whatsapp-bridge/index.js`
    /// to the Resources root, so accept either layout: prefer a real
    /// subfolder, else fall back to index.js's own directory.
    static var bundledBridgeDir: URL? {
        let fileManager = FileManager.default
        if let dir = Bundle.main.url(forResource: "whatsapp-bridge", withExtension: nil),
           fileManager.fileExists(atPath: dir.appendingPathComponent("index.js").path) {
            return dir
        }
        if let index = Bundle.main.url(forResource: "index", withExtension: "js") {
            return index.deletingLastPathComponent()
        }
        return nil
    }

    var isLinked: Bool {
        FileManager.default.fileExists(atPath: Self.dataDir.appendingPathComponent("auth/creds.json").path)
    }

    // MARK: - First-run install

    @Published private(set) var installProgress: String?

    var isInstalled: Bool {
        let dir = Self.bridgeInstallDir
        return FileManager.default.fileExists(atPath: dir.appendingPathComponent("index.js").path)
            && FileManager.default.fileExists(atPath: dir.appendingPathComponent("node_modules").path)
    }

    /// Copies the bundled bridge into Application Support and installs its
    /// dependencies there (so `node_modules` never bloats the app bundle).
    /// Needs the network once. Safe to call repeatedly — it no-ops when the
    /// installed `index.js` already matches the bundled one.
    func ensureInstalled() async throws {
        guard let source = Self.bundledBridgeDir else { throw BridgeError.bridgeMissing }
        guard let node = Self.locateNode() else { throw BridgeError.nodeMissing }
        let fileManager = FileManager.default
        let dir = Self.bridgeInstallDir
        try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)

        for file in ["index.js", "package.json"] {
            let from = source.appendingPathComponent(file)
            let to = dir.appendingPathComponent(file)
            if fileManager.fileExists(atPath: to.path) { try? fileManager.removeItem(at: to) }
            try fileManager.copyItem(at: from, to: to)
        }

        guard !isInstalled else { return }

        // npm's home is the parent of node; give the subprocess a PATH that
        // finds it, since a GUI app inherits none.
        let npm = URL(fileURLWithPath: node).deletingLastPathComponent().appendingPathComponent("npm")
        installProgress = "Installing WhatsApp bridge (one-time)…"
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: node)
        proc.arguments = [npm.path, "install", "--omit=dev", "--no-audit", "--no-fund"]
        proc.currentDirectoryURL = dir
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = URL(fileURLWithPath: node).deletingLastPathComponent().path + ":/usr/bin:/bin"
        proc.environment = env
        let errPipe = Pipe()
        proc.standardError = errPipe
        proc.standardOutput = Pipe()
        try proc.run()
        proc.waitUntilExit()
        installProgress = nil
        guard proc.terminationStatus == 0 else {
            let err = String(decoding: errPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            throw BridgeError.remote("npm install failed: \(err.suffix(300))")
        }
    }

    // MARK: - Lifecycle

    func start() {
        guard process == nil else { return }
        guard let node = Self.locateNode() else {
            connectionState = .nodeMissing
            return
        }
        let indexJS = Self.bridgeInstallDir.appendingPathComponent("index.js")
        guard FileManager.default.fileExists(atPath: indexJS.path) else {
            connectionState = .failed(BridgeError.bridgeMissing.errorDescription ?? "bridge missing")
            return
        }

        connectionState = .starting
        qrString = nil
        historyProgress = nil
        historySyncComplete = false

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: node)
        proc.arguments = [indexJS.path, Self.dataDir.path]
        proc.currentDirectoryURL = Self.bridgeInstallDir

        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        proc.standardInput = stdin
        proc.standardOutput = stdout
        proc.standardError = stderr
        stdinHandle = stdin.fileHandleForWriting

        stdout.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            Task { @MainActor in self?.ingest(data) }
        }
        // stderr is drained so the pipe can't fill and stall the child; the
        // sidecar keeps stdout clean, so anything here is diagnostic only.
        stderr.fileHandleForReading.readabilityHandler = { handle in _ = handle.availableData }

        proc.terminationHandler = { [weak self] _ in
            Task { @MainActor in self?.handleTermination() }
        }

        do {
            try proc.run()
            process = proc
        } catch {
            connectionState = .failed(error.localizedDescription)
        }
    }

    func stop() {
        process?.terminationHandler = nil
        process?.terminate()
        process = nil
        stdinHandle = nil
        for (_, continuation) in pending { continuation.resume(throwing: BridgeError.notRunning) }
        pending.removeAll()
        connectionState = .stopped
    }

    private func handleTermination() {
        process = nil
        stdinHandle = nil
        for (_, continuation) in pending { continuation.resume(throwing: BridgeError.notRunning) }
        pending.removeAll()
        if connectionState.isConnected || connectionState == .connecting {
            // Unexpected drop — let the UI offer a retry rather than looping.
            connectionState = .failed("The WhatsApp bridge stopped. Reopen to reconnect.")
        }
    }

    // MARK: - Protocol I/O

    private func ingest(_ data: Data) {
        lineBuffer.append(data)
        while let newline = lineBuffer.firstIndex(of: 0x0A) {
            let lineData = lineBuffer[lineBuffer.startIndex..<newline]
            lineBuffer.removeSubrange(lineBuffer.startIndex...newline)
            guard !lineData.isEmpty,
                  let object = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any]
            else { continue }
            route(object)
        }
    }

    private func route(_ object: [String: Any]) {
        if let event = object["event"] as? String {
            handleEvent(event, data: object["data"])
            return
        }
        guard let id = object["id"] as? Int else { return }
        guard let continuation = pending.removeValue(forKey: id) else { return }
        if let error = object["error"] as? String {
            continuation.resume(throwing: BridgeError.remote(error))
        } else {
            continuation.resume(returning: object["result"])
        }
    }

    private func handleEvent(_ event: String, data: Any?) {
        switch event {
        case "qr":
            qrString = data as? String
            connectionState = .awaitingScan
        case "connection":
            switch data as? String {
            case "connecting": connectionState = .connecting
            case "open":       connectionState = .connected; qrString = nil
            case "logged-out": connectionState = .loggedOut; qrString = nil
            case "error":      connectionState = .failed("Bridge connection error.")
            default: break
            }
        case "ready":
            connectionState = .connected
            qrString = nil
        case "store-updated":
            if let count = data as? Int { knownChatCount = count }
        case "history-progress":
            if let dict = data as? [String: Any] {
                let isLatest = dict["isLatest"] as? Bool ?? false
                if let total = dict["total"] as? Int { knownChatCount = total }
                if isLatest {
                    historyProgress = nil
                    historySyncComplete = true
                } else {
                    historyProgress = dict["progress"] as? Int
                    historySyncComplete = false
                }
            }
        case "new-message":
            if let dict = data as? [String: Any], let jid = dict["jid"] as? String {
                incoming.send(Incoming(
                    jid: jid,
                    name: dict["name"] as? String ?? jid,
                    text: dict["text"] as? String ?? "",
                    isGroup: dict["isGroup"] as? Bool ?? false
                ))
            }
        default:
            break
        }
    }

    private func call(_ method: String, _ params: [String: Any] = [:]) async throws -> Any? {
        guard let stdinHandle else { throw BridgeError.notRunning }
        let id = nextID; nextID += 1
        var request: [String: Any] = ["id": id, "method": method]
        if !params.isEmpty { request["params"] = params }
        let line = try JSONSerialization.data(withJSONObject: request) + Data([0x0A])
        return try await withCheckedThrowingContinuation { continuation in
            pending[id] = continuation
            stdinHandle.write(line)
        }
    }

    // MARK: - Public API (chats/messages/send for the analyzer and views)

    func chats(limit: Int = 100) async throws -> [WAChat] {
        let raw = try await call("listChats", ["limit": limit]) as? [[String: Any]] ?? []
        return raw.map(Self.decodeChat)
    }

    func messages(jid: String, limit: Int = 20) async throws -> [WAMessage] {
        let raw = try await call("getMessages", ["jid": jid, "limit": limit]) as? [[String: Any]] ?? []
        return raw.map { row in
            WAMessage(
                text: row["text"] as? String ?? "",
                fromMe: row["fromMe"] as? Bool ?? false,
                date: Date(timeIntervalSince1970: (row["ts"] as? Double) ?? 0),
                senderName: row["senderName"] as? String
            )
        }
    }

    @discardableResult
    func send(jid: String, text: String) async throws -> Bool {
        (try await call("sendMessage", ["jid": jid, "text": text]) as? Bool) ?? false
    }

    func markRead(jid: String) async throws {
        _ = try await call("markRead", ["jid": jid])
    }

    func unlink() async {
        _ = try? await call("logout")
        stop()
        try? FileManager.default.removeItem(at: Self.dataDir)
    }

    private static func decodeChat(_ row: [String: Any]) -> WAChat {
        let jid = row["jid"] as? String ?? ""
        let ts = (row["lastTs"] as? Double) ?? 0
        return WAChat(
            jid: jid,
            name: row["name"] as? String ?? jid.split(separator: "@").first.map(String.init) ?? jid,
            unreadCount: (row["unreadCount"] as? Int) ?? 0,
            lastMessageAt: ts > 0 ? Date(timeIntervalSince1970: ts) : nil,
            lastMessageText: row["lastText"] as? String ?? ""
        )
    }
}
#endif
