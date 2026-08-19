#if os(macOS)
import Foundation

/// Minimal ODBC binding.
///
/// The driver manager is loaded at **runtime** with `dlopen` rather than linked
/// at build time. The app is one multiplatform target, so a linker flag for
/// unixODBC would break every iOS build; this way the dependency exists only
/// where it can actually work, and a missing driver is a readable error instead
/// of a launch failure.
enum ODBC {

    // MARK: - C types (LP64: SQLLEN/SQLULEN are 64-bit)

    typealias SQLSMALLINT = Int16
    typealias SQLUSMALLINT = UInt16
    typealias SQLINTEGER = Int32
    typealias SQLLEN = Int
    typealias SQLRETURN = Int16
    typealias SQLHANDLE = UnsafeMutableRawPointer?
    typealias SQLPOINTER = UnsafeMutableRawPointer?

    // Handle types
    static let SQL_HANDLE_ENV: SQLSMALLINT = 1
    static let SQL_HANDLE_DBC: SQLSMALLINT = 2
    static let SQL_HANDLE_STMT: SQLSMALLINT = 3

    // Return codes
    static let SQL_SUCCESS: SQLRETURN = 0
    static let SQL_SUCCESS_WITH_INFO: SQLRETURN = 1
    static let SQL_NO_DATA: SQLRETURN = 100

    // Attributes / options
    static let SQL_ATTR_ODBC_VERSION: SQLINTEGER = 200
    static let SQL_OV_ODBC3: Int = 3
    static let SQL_DRIVER_NOPROMPT: SQLUSMALLINT = 0
    static let SQL_NTS: SQLINTEGER = -3
    static let SQL_C_CHAR: SQLSMALLINT = 1

    static func succeeded(_ code: SQLRETURN) -> Bool {
        code == SQL_SUCCESS || code == SQL_SUCCESS_WITH_INFO
    }

    // MARK: - Dynamic loading

    private typealias AllocHandle = @convention(c) (SQLSMALLINT, SQLHANDLE, UnsafeMutablePointer<SQLHANDLE>) -> SQLRETURN
    private typealias FreeHandle = @convention(c) (SQLSMALLINT, SQLHANDLE) -> SQLRETURN
    private typealias SetEnvAttr = @convention(c) (SQLHANDLE, SQLINTEGER, SQLPOINTER, SQLINTEGER) -> SQLRETURN
    private typealias DriverConnect = @convention(c) (
        SQLHANDLE, SQLHANDLE, UnsafePointer<UInt8>, SQLSMALLINT,
        UnsafeMutablePointer<UInt8>?, SQLSMALLINT, UnsafeMutablePointer<SQLSMALLINT>?, SQLUSMALLINT
    ) -> SQLRETURN
    private typealias Disconnect = @convention(c) (SQLHANDLE) -> SQLRETURN
    private typealias ExecDirect = @convention(c) (SQLHANDLE, UnsafePointer<UInt8>, SQLINTEGER) -> SQLRETURN
    private typealias Fetch = @convention(c) (SQLHANDLE) -> SQLRETURN
    private typealias GetData = @convention(c) (
        SQLHANDLE, SQLUSMALLINT, SQLSMALLINT, SQLPOINTER, SQLLEN, UnsafeMutablePointer<SQLLEN>?
    ) -> SQLRETURN
    private typealias NumResultCols = @convention(c) (SQLHANDLE, UnsafeMutablePointer<SQLSMALLINT>) -> SQLRETURN
    private typealias GetDiagRec = @convention(c) (
        SQLSMALLINT, SQLHANDLE, SQLSMALLINT, UnsafeMutablePointer<UInt8>,
        UnsafeMutablePointer<SQLINTEGER>, UnsafeMutablePointer<UInt8>, SQLSMALLINT,
        UnsafeMutablePointer<SQLSMALLINT>?
    ) -> SQLRETURN

    /// Where Homebrew puts the driver manager, plus the system location.
    private static let libraryPaths = [
        "/opt/homebrew/lib/libodbc.dylib",
        "/usr/local/lib/libodbc.dylib",
        "/usr/lib/libodbc.dylib",
        "libodbc.dylib"
    ]

    private static let handle: UnsafeMutableRawPointer? = {
        for path in libraryPaths {
            if let handle = dlopen(path, RTLD_LAZY) { return handle }
        }
        return nil
    }()

    static var isAvailable: Bool { handle != nil }

    /// Path the driver manager was loaded from, for the settings screen.
    static var loadedPath: String? {
        guard handle != nil else { return nil }
        return libraryPaths.first { FileManager.default.fileExists(atPath: $0) }
    }

    private static func symbol<T>(_ name: String, as type: T.Type) throws -> T {
        guard let handle else { throw ODBCError.driverManagerMissing }
        guard let pointer = dlsym(handle, name) else {
            throw ODBCError.symbolMissing(name)
        }
        return unsafeBitCast(pointer, to: type)
    }

    // MARK: - Diagnostics

    /// Pulls the driver's own error text — far more useful than a bare code.
    static func diagnostics(handleType: SQLSMALLINT, handle: SQLHANDLE) -> String {
        guard let getDiagRec = try? symbol("SQLGetDiagRec", as: GetDiagRec.self) else {
            return "no diagnostics available"
        }
        var messages: [String] = []
        var record: SQLSMALLINT = 1

        while record < 8 {
            var state = [UInt8](repeating: 0, count: 8)
            var native: SQLINTEGER = 0
            var text = [UInt8](repeating: 0, count: 1024)
            var textLength: SQLSMALLINT = 0

            let code = getDiagRec(handleType, handle, record, &state, &native, &text, 1024, &textLength)
            guard succeeded(code) else { break }

            let stateText = String(cString: state)
            let message = String(decoding: text.prefix(Int(max(textLength, 0))), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !message.isEmpty { messages.append("[\(stateText)] \(message)") }
            record += 1
        }
        return messages.isEmpty ? "unknown ODBC error" : messages.joined(separator: " · ")
    }

    // MARK: - Connection

    /// One live ODBC connection. Not thread-safe: use it from a single task.
    final class Connection {
        private var environment: SQLHANDLE
        private var connection: SQLHANDLE
        private var connected = false

        init(connectionString: String) throws {
            guard ODBC.isAvailable else { throw ODBCError.driverManagerMissing }

            let allocHandle = try ODBC.symbol("SQLAllocHandle", as: AllocHandle.self)
            let setEnvAttr = try ODBC.symbol("SQLSetEnvAttr", as: SetEnvAttr.self)
            let driverConnect = try ODBC.symbol("SQLDriverConnect", as: DriverConnect.self)

            var env: SQLHANDLE = nil
            guard ODBC.succeeded(allocHandle(ODBC.SQL_HANDLE_ENV, nil, &env)) else {
                throw ODBCError.connectionFailed("could not allocate an ODBC environment")
            }
            self.environment = env

            let version = UnsafeMutableRawPointer(bitPattern: ODBC.SQL_OV_ODBC3)
            _ = setEnvAttr(env, ODBC.SQL_ATTR_ODBC_VERSION, version, 0)

            var dbc: SQLHANDLE = nil
            guard ODBC.succeeded(allocHandle(ODBC.SQL_HANDLE_DBC, env, &dbc)) else {
                throw ODBCError.connectionFailed(ODBC.diagnostics(handleType: ODBC.SQL_HANDLE_ENV, handle: env))
            }
            self.connection = dbc

            var bytes = Array(connectionString.utf8)
            bytes.append(0)
            let code = bytes.withUnsafeBufferPointer { buffer in
                driverConnect(dbc, nil, buffer.baseAddress!, ODBC.SQLSMALLINT(ODBC.SQL_NTS),
                              nil, 0, nil, ODBC.SQL_DRIVER_NOPROMPT)
            }
            guard ODBC.succeeded(code) else {
                let detail = ODBC.diagnostics(handleType: ODBC.SQL_HANDLE_DBC, handle: dbc)
                throw ODBCError.connectionFailed(detail)
            }
            connected = true
        }

        deinit { close() }

        func close() {
            guard let freeHandle = try? ODBC.symbol("SQLFreeHandle", as: FreeHandle.self) else { return }
            if connected, let disconnect = try? ODBC.symbol("SQLDisconnect", as: Disconnect.self) {
                _ = disconnect(connection)
                connected = false
            }
            if connection != nil { _ = freeHandle(ODBC.SQL_HANDLE_DBC, connection); connection = nil }
            if environment != nil { _ = freeHandle(ODBC.SQL_HANDLE_ENV, environment); environment = nil }
        }

        /// Runs a statement that returns no rows.
        func execute(_ sql: String) throws {
            let statement = try makeStatement()
            defer { freeStatement(statement) }
            try run(sql, on: statement)
        }

        /// Runs a query and returns every row as an array of column strings.
        @discardableResult
        func query(_ sql: String) throws -> [[String?]] {
            let statement = try makeStatement()
            defer { freeStatement(statement) }
            try run(sql, on: statement)

            let numResultCols = try ODBC.symbol("SQLNumResultCols", as: NumResultCols.self)
            let fetch = try ODBC.symbol("SQLFetch", as: Fetch.self)
            let getData = try ODBC.symbol("SQLGetData", as: GetData.self)

            var columns: SQLSMALLINT = 0
            guard ODBC.succeeded(numResultCols(statement, &columns)), columns > 0 else { return [] }

            var rows: [[String?]] = []
            while fetch(statement) == ODBC.SQL_SUCCESS {
                var row: [String?] = []
                for column in 1...columns {
                    var buffer = [UInt8](repeating: 0, count: 4096)
                    var indicator: SQLLEN = 0
                    let code = buffer.withUnsafeMutableBytes { raw in
                        getData(statement, SQLUSMALLINT(column), ODBC.SQL_C_CHAR,
                                raw.baseAddress, SQLLEN(raw.count), &indicator)
                    }
                    if ODBC.succeeded(code), indicator >= 0 {
                        row.append(String(cString: buffer))
                    } else {
                        row.append(nil)
                    }
                }
                rows.append(row)
            }
            return rows
        }

        // MARK: Statement plumbing

        private func makeStatement() throws -> SQLHANDLE {
            let allocHandle = try ODBC.symbol("SQLAllocHandle", as: AllocHandle.self)
            var statement: SQLHANDLE = nil
            guard ODBC.succeeded(allocHandle(ODBC.SQL_HANDLE_STMT, connection, &statement)) else {
                throw ODBCError.statementFailed(
                    ODBC.diagnostics(handleType: ODBC.SQL_HANDLE_DBC, handle: connection)
                )
            }
            return statement
        }

        private func freeStatement(_ statement: SQLHANDLE) {
            if let freeHandle = try? ODBC.symbol("SQLFreeHandle", as: FreeHandle.self) {
                _ = freeHandle(ODBC.SQL_HANDLE_STMT, statement)
            }
        }

        private func run(_ sql: String, on statement: SQLHANDLE) throws {
            let execDirect = try ODBC.symbol("SQLExecDirect", as: ExecDirect.self)
            var bytes = Array(sql.utf8)
            bytes.append(0)
            let code = bytes.withUnsafeBufferPointer { buffer in
                execDirect(statement, buffer.baseAddress!, ODBC.SQL_NTS)
            }
            guard ODBC.succeeded(code) || code == ODBC.SQL_NO_DATA else {
                throw ODBCError.statementFailed(
                    ODBC.diagnostics(handleType: ODBC.SQL_HANDLE_STMT, handle: statement)
                )
            }
        }
    }

    // MARK: - Literals

    /// Escapes a value for a T-SQL string literal.
    ///
    /// Everything written here can contain Slack text, so it is attacker-
    /// influenced. T-SQL has exactly one escape inside a string literal — a
    /// doubled quote — and no backslash escaping, so doubling quotes and
    /// wrapping in `N'…'` is complete. NUL bytes are stripped because they
    /// would truncate the C string handed to the driver.
    static func literal(_ value: String?) -> String {
        guard let value else { return "NULL" }
        let cleaned = value.replacingOccurrences(of: "\0", with: "")
        return "N'" + cleaned.replacingOccurrences(of: "'", with: "''") + "'"
    }

    static func literal(_ value: Date?) -> String {
        guard let value else { return "NULL" }
        return "'" + iso.string(from: value) + "'"
    }

    static func literal(_ value: Bool) -> String { value ? "1" : "0" }

    private static let iso: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()
}

enum ODBCError: LocalizedError {
    case driverManagerMissing
    case symbolMissing(String)
    case connectionFailed(String)
    case statementFailed(String)

    var errorDescription: String? {
        switch self {
        case .driverManagerMissing:
            return """
                unixODBC isn't installed. Run `brew install unixodbc` and \
                `brew install microsoft/mssql-release/msodbcsql18`.
                """
        case .symbolMissing(let name):
            return "The installed ODBC driver manager is missing \(name)."
        case .connectionFailed(let detail):
            return "Couldn't connect to SQL Server: \(detail)"
        case .statementFailed(let detail):
            return "SQL Server rejected a statement: \(detail)"
        }
    }
}
#endif
