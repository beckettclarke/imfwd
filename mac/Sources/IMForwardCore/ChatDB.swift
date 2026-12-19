import Foundation
import SQLite3

public enum ChatDBError: Error, CustomStringConvertible {
    case cannotOpen(path: String, reason: String)
    case queryFailed(String)
    case schemaUnsupported(String)

    public var description: String {
        switch self {
        case .cannotOpen(let path, let reason): return "cannot open \(path): \(reason)"
        case .queryFailed(let message): return "query failed: \(message)"
        case .schemaUnsupported(let message): return "unsupported schema: \(message)"
        }
    }
    /// macOS refuses the open until the app has Full Disk Access.
    public var isPermissionDenied: Bool {
        if case .cannotOpen(_, let reason) = self { return reason.contains("authorization denied") }
        return false
    }
}

public enum SQLValue: Equatable, Sendable {
    case null
    case integer(Int64)
    case real(Double)
    case text(String)
    case blob(Data)

    public var string: String? {
        if case .text(let value) = self { return value }
        return nil
    }

    public var int: Int64? {
        switch self {
        case .integer(let value): return value
        case .real(let value): return Int64(value)
        case .text(let value): return Int64(value)
        default: return nil
        }
    }

    public var data: Data? {
        if case .blob(let value) = self { return value }
        return nil
    }

    public var bool: Bool { (int ?? 0) != 0 }
}

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Read-only access to `~/Library/Messages/chat.db`.
///
/// Opening read-only on a WAL database needs write access to the `-shm` sidecar.
/// When that is unavailable (or the volume is read-only), the connection is
/// reopened with `immutable=1`, which skips the WAL entirely. Nothing here ever
/// writes to the database.
public final class ChatDB: @unchecked Sendable {
    public static let defaultPath = NSHomeDirectory() + "/Library/Messages/chat.db"

    public let path: String
    private var db: OpaquePointer?
    private let lock = NSLock()

    public init(path: String = ChatDB.defaultPath) throws {
        self.path = path
        try open()
    }

    deinit {
        sqlite3_close(db)
    }

    private func open() throws {
        let encoded = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path
        var handle: OpaquePointer?
        var rc = sqlite3_open_v2("file:\(encoded)?mode=ro", &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil)

        if rc != SQLITE_OK {
            sqlite3_close(handle)
            handle = nil
            rc = sqlite3_open_v2("file:\(encoded)?immutable=1&mode=ro", &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil)
        }

        guard rc == SQLITE_OK, let handle else {
            let reason = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "sqlite code \(rc)"
            throw ChatDBError.cannotOpen(path: path, reason: reason)
        }

        db = handle
        sqlite3_busy_timeout(db, 2_000)
        try? exec("PRAGMA query_only = 1")
    }

    public func exec(_ sql: String) throws {
        var message: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(db, sql, nil, nil, &message) == SQLITE_OK else {
            let text = message.map { String(cString: $0) } ?? "unknown error"
            sqlite3_free(message)
            throw ChatDBError.queryFailed(text)
        }
    }

    public func rows(_ sql: String, _ bind: [SQLValue] = []) throws -> [[String: SQLValue]] {
        lock.lock()
        defer { lock.unlock() }

        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw ChatDBError.queryFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(statement) }

        for (offset, value) in bind.enumerated() {
            let index = Int32(offset + 1)
            switch value {
            case .null:
                sqlite3_bind_null(statement, index)
            case .integer(let number):
                sqlite3_bind_int64(statement, index, number)
            case .real(let number):
                sqlite3_bind_double(statement, index, number)
            case .text(let string):
                sqlite3_bind_text(statement, index, string, -1, sqliteTransient)
            case .blob(let bytes):
                _ = bytes.withUnsafeBytes {
                    sqlite3_bind_blob(statement, index, $0.baseAddress, Int32(bytes.count), sqliteTransient)
                }
            }
        }

        var result: [[String: SQLValue]] = []
        let count = sqlite3_column_count(statement)

        while true {
            let rc = sqlite3_step(statement)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW else {
                throw ChatDBError.queryFailed(String(cString: sqlite3_errmsg(db)))
            }

            var row: [String: SQLValue] = [:]
            for column in 0..<count {
                let name = String(cString: sqlite3_column_name(statement, column))
                row[name] = Self.read(statement, column)
            }
            result.append(row)
        }

        return result
    }

    private static func read(_ statement: OpaquePointer?, _ column: Int32) -> SQLValue {
        switch sqlite3_column_type(statement, column) {
        case SQLITE_INTEGER:
            return .integer(sqlite3_column_int64(statement, column))
        case SQLITE_FLOAT:
            return .real(sqlite3_column_double(statement, column))
        case SQLITE_TEXT:
            return .text(String(cString: sqlite3_column_text(statement, column)))
        case SQLITE_BLOB:
            let length = Int(sqlite3_column_bytes(statement, column))
            guard let pointer = sqlite3_column_blob(statement, column), length > 0 else { return .blob(Data()) }
            return .blob(Data(bytes: pointer, count: length))
        default:
            return .null
        }
    }
}

/// How `message` rows link to `chat` rows. Ventura moved the foreign key into a
/// join table, so this is detected at runtime rather than assumed.
public enum ChatLink: Sendable {
    case joinTable
    case directColumn
    case none
}

public struct Schema: Sendable {
    public let tables: Set<String>
    public let messageColumns: Set<String>
    public let hasChatIDColumn: Bool
    public let hasChatMessageJoin: Bool

    public var chatLink: ChatLink {
        if hasChatMessageJoin { return .joinTable }
        if hasChatIDColumn { return .directColumn }
        return .none
    }

    public static func probe(_ db: ChatDB) throws -> Schema {
        let tables = try db.rows("select name from sqlite_master where type = 'table'")
        let names = Set(tables.compactMap { $0["name"]?.string })

        let columns = try db.rows("pragma table_info(message)")
        let columnNames = Set(columns.compactMap { $0["name"]?.string })

        return Schema(
            tables: names,
            messageColumns: columnNames,
            hasChatIDColumn: columnNames.contains("chat_id"),
            hasChatMessageJoin: names.contains("chat_message_join")
        )
    }
}
