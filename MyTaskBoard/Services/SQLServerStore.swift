import Foundation

/// Connection settings for the remote SQL Server. The password is the only
/// secret and lives in the Keychain; everything here is safe in `UserDefaults`.
struct SQLServerSettings: Codable, Equatable {
    var isEnabled = false
    var host = ""
    var port = 1433
    var database = ""
    var username = ""
    /// Public VPS instances usually carry a self-signed certificate, so this
    /// defaults on. Turn it off if the host presents a CA-issued cert.
    var trustServerCertificate = true

    static let defaultsKey = "sqlServerSettings"
    static let passwordAccount = "sqlserver.password"

    static var current: SQLServerSettings {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode(SQLServerSettings.self, from: data)
        else { return SQLServerSettings() }
        return decoded
    }

    func save() {
        guard let data = try? JSONEncoder().encode(self) else { return }
        UserDefaults.standard.set(data, forKey: Self.defaultsKey)
    }

    var isComplete: Bool {
        !host.isEmpty && !database.isEmpty && !username.isEmpty
    }

    /// ODBC wraps values containing `;` or spaces in braces, and a literal `}`
    /// inside such a value has to be doubled.
    private func braced(_ value: String) -> String {
        "{" + value.replacingOccurrences(of: "}", with: "}}") + "}"
    }

    func connectionString(password: String) -> String {
        [
            "DRIVER=\(braced("ODBC Driver 18 for SQL Server"))",
            "SERVER=\(host),\(port)",
            "DATABASE=\(braced(database))",
            "UID=\(braced(username))",
            "PWD=\(braced(password))",
            "Encrypt=yes",
            "TrustServerCertificate=\(trustServerCertificate ? "yes" : "no")",
            "Connection Timeout=15"
        ].joined(separator: ";") + ";"
    }
}

#if os(macOS)

/// Writes team statuses to SQL Server so they outlive the local cache and can
/// be reported on elsewhere.
///
/// Two tables: an append-only history (every observation, for trends) and a
/// current-state table kept up to date with `MERGE`.
enum SQLServerStore {

    static var isConfigured: Bool {
        let settings = SQLServerSettings.current
        return settings.isEnabled
            && settings.isComplete
            && KeychainStore.has(account: SQLServerSettings.passwordAccount)
    }

    // MARK: - Schema

    static let schemaSQL = """
    IF OBJECT_ID('dbo.TeamStatusHistory', 'U') IS NULL
    CREATE TABLE dbo.TeamStatusHistory (
        Id              BIGINT IDENTITY(1,1) PRIMARY KEY,
        WorkspaceId     NVARCHAR(32)   NOT NULL,
        WorkspaceName   NVARCHAR(200)  NULL,
        SlackUserId     NVARCHAR(32)   NOT NULL,
        DisplayName     NVARCHAR(200)  NULL,
        RealName        NVARCHAR(200)  NULL,
        Status          NVARCHAR(32)   NOT NULL,
        Headline        NVARCHAR(400)  NULL,
        Detail          NVARCHAR(MAX)  NULL,
        Evidence        NVARCHAR(MAX)  NULL,
        Confidence      NVARCHAR(16)   NULL,
        WaitingOnMe     BIT            NOT NULL,
        LastMessageAt   DATETIME2      NULL,
        ObservedAt      DATETIME2      NOT NULL
    );

    IF OBJECT_ID('dbo.TeamMemberCurrent', 'U') IS NULL
    CREATE TABLE dbo.TeamMemberCurrent (
        WorkspaceId     NVARCHAR(32)   NOT NULL,
        SlackUserId     NVARCHAR(32)   NOT NULL,
        WorkspaceName   NVARCHAR(200)  NULL,
        DisplayName     NVARCHAR(200)  NULL,
        RealName        NVARCHAR(200)  NULL,
        Status          NVARCHAR(32)   NOT NULL,
        Headline        NVARCHAR(400)  NULL,
        Detail          NVARCHAR(MAX)  NULL,
        Evidence        NVARCHAR(MAX)  NULL,
        Confidence      NVARCHAR(16)   NULL,
        WaitingOnMe     BIT            NOT NULL,
        LastMessageAt   DATETIME2      NULL,
        ObservedAt      DATETIME2      NOT NULL,
        CONSTRAINT PK_TeamMemberCurrent PRIMARY KEY (WorkspaceId, SlackUserId)
    );

    IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = 'IX_TeamStatusHistory_Observed')
    CREATE INDEX IX_TeamStatusHistory_Observed
        ON dbo.TeamStatusHistory (WorkspaceId, SlackUserId, ObservedAt DESC);
    """

    // MARK: - Operations

    /// Opens a connection, runs the schema bootstrap, and reports the server
    /// version — used by the **Test connection** button.
    static func verify() async throws -> String {
        try await withConnection { connection in
            try connection.execute(schemaSQL)
            let rows = try connection.query("SELECT @@VERSION;")
            let version = rows.first?.first.flatMap { $0 } ?? "connected"
            return version
                .split(separator: "\n")
                .first
                .map(String.init) ?? version
        }
    }

    /// Upserts one workspace's statuses and appends them to the history table.
    static func save(
        rows: [Row],
        workspaceID: String,
        workspaceName: String,
        observedAt: Date = .now
    ) async throws {
        guard !rows.isEmpty else { return }

        try await withConnection { connection in
            try connection.execute(schemaSQL)
            for row in rows {
                try connection.execute(row.historyInsert(
                    workspaceID: workspaceID,
                    workspaceName: workspaceName,
                    observedAt: observedAt
                ))
                try connection.execute(row.currentMerge(
                    workspaceID: workspaceID,
                    workspaceName: workspaceName,
                    observedAt: observedAt
                ))
            }
        }
    }

    /// One teammate's status, decoupled from SwiftData so the store layer has
    /// no opinion about the local cache.
    struct Row {
        let slackUserID: String
        let displayName: String
        let realName: String
        let status: String
        let headline: String
        let detail: String
        let evidence: String
        let confidence: String
        let waitingOnMe: Bool
        let lastMessageAt: Date?

        func historyInsert(workspaceID: String, workspaceName: String, observedAt: Date) -> String {
            """
            INSERT INTO dbo.TeamStatusHistory
                (WorkspaceId, WorkspaceName, SlackUserId, DisplayName, RealName, Status,
                 Headline, Detail, Evidence, Confidence, WaitingOnMe, LastMessageAt, ObservedAt)
            VALUES (\(ODBC.literal(workspaceID)), \(ODBC.literal(workspaceName)),
                    \(ODBC.literal(slackUserID)), \(ODBC.literal(displayName)),
                    \(ODBC.literal(realName)), \(ODBC.literal(status)),
                    \(ODBC.literal(headline)), \(ODBC.literal(detail)),
                    \(ODBC.literal(evidence)), \(ODBC.literal(confidence)),
                    \(ODBC.literal(waitingOnMe)), \(ODBC.literal(lastMessageAt)),
                    \(ODBC.literal(observedAt)));
            """
        }

        func currentMerge(workspaceID: String, workspaceName: String, observedAt: Date) -> String {
            """
            MERGE dbo.TeamMemberCurrent AS target
            USING (SELECT \(ODBC.literal(workspaceID)) AS WorkspaceId,
                          \(ODBC.literal(slackUserID)) AS SlackUserId) AS source
              ON target.WorkspaceId = source.WorkspaceId
             AND target.SlackUserId = source.SlackUserId
            WHEN MATCHED THEN UPDATE SET
                WorkspaceName = \(ODBC.literal(workspaceName)),
                DisplayName   = \(ODBC.literal(displayName)),
                RealName      = \(ODBC.literal(realName)),
                Status        = \(ODBC.literal(status)),
                Headline      = \(ODBC.literal(headline)),
                Detail        = \(ODBC.literal(detail)),
                Evidence      = \(ODBC.literal(evidence)),
                Confidence    = \(ODBC.literal(confidence)),
                WaitingOnMe   = \(ODBC.literal(waitingOnMe)),
                LastMessageAt = \(ODBC.literal(lastMessageAt)),
                ObservedAt    = \(ODBC.literal(observedAt))
            WHEN NOT MATCHED THEN INSERT
                (WorkspaceId, SlackUserId, WorkspaceName, DisplayName, RealName, Status,
                 Headline, Detail, Evidence, Confidence, WaitingOnMe, LastMessageAt, ObservedAt)
            VALUES (\(ODBC.literal(workspaceID)), \(ODBC.literal(slackUserID)),
                    \(ODBC.literal(workspaceName)), \(ODBC.literal(displayName)),
                    \(ODBC.literal(realName)), \(ODBC.literal(status)),
                    \(ODBC.literal(headline)), \(ODBC.literal(detail)),
                    \(ODBC.literal(evidence)), \(ODBC.literal(confidence)),
                    \(ODBC.literal(waitingOnMe)), \(ODBC.literal(lastMessageAt)),
                    \(ODBC.literal(observedAt)));
            """
        }
    }

    // MARK: - Plumbing

    /// ODBC calls block, so every connection runs off the main actor.
    private static func withConnection<T: Sendable>(
        _ work: @escaping @Sendable (ODBC.Connection) throws -> T
    ) async throws -> T {
        let settings = SQLServerSettings.current
        guard settings.isComplete else { throw SQLServerError.notConfigured }
        guard let password = KeychainStore.read(account: SQLServerSettings.passwordAccount) else {
            throw SQLServerError.missingPassword
        }
        let connectionString = settings.connectionString(password: password)

        return try await Task.detached(priority: .utility) {
            let connection = try ODBC.Connection(connectionString: connectionString)
            defer { connection.close() }
            return try work(connection)
        }.value
    }
}

enum SQLServerError: LocalizedError {
    case notConfigured
    case missingPassword

    var errorDescription: String? {
        switch self {
        case .notConfigured:  return "Fill in the SQL Server host, database, and user first."
        case .missingPassword: return "Save the SQL Server password before connecting."
        }
    }
}
#endif
