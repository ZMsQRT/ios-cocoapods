import Foundation
import SQLCipher

/// `SQLITE_TRANSIENT` is not exposed to Swift; this is the documented workaround.
let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Thin SQLite wrapper that replaces Floor + sqflite from the Flutter project.
///
/// One file per signed-in user (`<appName>_<uid>.sqlite`), same naming as
/// `DatabaseClient.init(userId:)`. All statements run on a private serial queue,
/// so the type is safe to share across actors.
public final class EncryptedDatabase: @unchecked Sendable {

    private var handle: OpaquePointer?
    private let queue = DispatchQueue(label: "encryptedstoragekit.database")
    private let keyProvider: @Sendable (String, Bool) throws -> Data
    private let removeFile: @Sendable (String) throws -> Void
    // Serializes session replacement with generation commits. The recursive
    // lock permits the scoped operation to call the existing DAO methods.
    private let sessionLock = NSRecursiveLock()
    private var connectionGeneration = UUID()
    private var refreshGeneration = UUID()
    private var mutationGeneration = UUID()
    private var preparedTables = Set<String>()

    public private(set) var filePath: String?
    public private(set) var currentUserID: String?

    public init(keyProvider: @escaping @Sendable (String, Bool) throws -> Data,
                removeFile: @escaping @Sendable (String) throws -> Void = { try FileManager.default.removeItem(atPath: $0) }) {
        self.keyProvider = keyProvider
        self.removeFile = removeFile
    }

    deinit { close() }

    public var isOpen: Bool { sessionLock.withLock { queue.sync { handle != nil } } }

    // MARK: - Lifecycle

    /// Mirrors `DatabaseClient.init(userId:)`.
    @discardableResult
    public func open(userID: String, appName: String) throws -> EncryptedDatabase {
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("\(appName)_\(userID).sqlite")
        try open(path: url.path, userID: userID)
        return self
    }

    public func open(path: String) throws {
        try open(path: path, userID: nil)
    }

    public func open(path: String, userID: String?) throws {
        sessionLock.lock()
        defer { sessionLock.unlock() }
        // 不同数据库实例可能同时恢复同一账号；迁移期间必须串行判断和替换文件。
        DatabaseEncryption.openLock.lock()
        defer { DatabaseEncryption.openLock.unlock() }
        queue.sync {
            lastError = nil
            closeLocked()
            var connection: OpaquePointer?
            do {
                let key = try DatabaseEncryption.prepare(path: path, keyProvider: keyProvider)
                let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
                guard sqlite3_open_v2(path, &connection, flags, nil) == SQLITE_OK, let opened = connection else {
                    throw DatabaseError(message: "Unable to open the database")
                }
                try DatabaseEncryption.configure(opened, key: key)
                handle = opened
                connection = nil
                filePath = path
                currentUserID = userID
                preparedTables.removeAll()
                _ = try? executeLocked("PRAGMA journal_mode = WAL;")
                _ = try? executeLocked("PRAGMA foreign_keys = ON;")
            } catch {
                if let connection { sqlite3_close(connection) }
                lastError = error.localizedDescription
            }
        }
        if let lastError { throw DatabaseError(message: lastError) }
    }

    public func close() {
        sessionLock.withLock { queue.sync { closeLocked() } }
    }

    /// 先关闭当前连接再清理磁盘文件；删除失败时保留路径，供后续定位和重试。
    public func delete() throws {
        sessionLock.lock()
        defer { sessionLock.unlock() }
        let path: String? = queue.sync {
            let path = filePath
            closeLocked()
            return path
        }
        guard let path else { return }
        try removeDatabaseFiles(at: path)
        filePath = nil
        currentUserID = nil
    }

    /// 在会话锁内检查并删除已关闭的数据库，避免清理与数据库打开操作交错。
    /// 若目标数据库仍在使用，则抛出错误并让调用方保留重试记录。
    public func deleteClosedDatabase(at path: String) throws {
        try sessionLock.withLock {
            if isOpen, filePath == path { throw DatabaseError(message: "The database is currently open.") }
            try removeDatabaseFiles(at: path)
            if filePath == path { filePath = nil }
        }
    }

    private func removeDatabaseFiles(at path: String) throws {
        guard path != ":memory:" else { return }
        // 主库、WAL 和共享内存文件都要尝试删除；文件不存在视为已清理。
        // 其他错误记录第一个并在遍历结束后抛出，让剩余文件仍有机会被清理。
        var firstError: Error?
        for item in [path, "\(path)-wal", "\(path)-shm"] {
            do { try removeFile(item) }
            catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileNoSuchFileError { continue }
            catch { if firstError == nil { firstError = error } }
        }
        if let firstError { throw firstError }
    }

    private func closeLocked() {
        connectionGeneration = UUID()
        refreshGeneration = UUID()
        mutationGeneration = UUID()
        if let handle { sqlite3_close(handle) }
        handle = nil
        currentUserID = nil
        preparedTables.removeAll()
    }

    public struct ConnectionScope: Equatable, Sendable {
        fileprivate let connection: UUID
        fileprivate let refresh: UUID
        fileprivate let mutation: UUID
        public let accountID: String?
    }

    public func connectionScope(startRefresh: Bool = false) -> ConnectionScope {
        sessionLock.withLock {
            if startRefresh { refreshGeneration = UUID() }
            return ConnectionScope(connection: connectionGeneration, refresh: refreshGeneration,
                                  mutation: mutationGeneration, accountID: currentUserID)
        }
    }

    public func hasConnection(_ scope: ConnectionScope) -> Bool {
        sessionLock.withLock { connectionGeneration == scope.connection }
    }

    /// Keep a session-bound read or write on the connection captured before an async request.
    public func withSessionConnection<T>(_ scope: ConnectionScope, _ body: () throws -> T) throws -> T {
        try sessionLock.withLock {
            guard connectionGeneration == scope.connection, !Task.isCancelled else { throw CancellationError() }
            guard isOpen else { throw DatabaseError(message: "The database is not open.") }
            return try body()
        }
    }

    /// The connection cannot be replaced between validation and the write.
    public func withConnectionScope<T>(_ scope: ConnectionScope, mutation: Bool = false,
                               _ body: () throws -> T) throws -> T {
        try sessionLock.withLock {
            guard connectionGeneration == scope.connection,
                  mutation || (refreshGeneration == scope.refresh && mutationGeneration == scope.mutation),
                  !Task.isCancelled else { throw CancellationError() }
            guard isOpen else { throw DatabaseError(message: "The database is not open.") }
            // A successful remote change invalidates old list snapshots even
            // when the following local write fails.
            if mutation { mutationGeneration = UUID() }
            return try body()
        }
    }

    // MARK: - Statements

    private var lastError: String?

    public func execute(_ sql: String, _ parameters: [Any?] = []) throws {
        try sessionLock.withLock {
            var failure: String?
            queue.sync {
                do { try executeLocked(sql, parameters) } catch { failure = error.localizedDescription }
            }
            if let failure { throw DatabaseError(message: failure) }
        }
    }

    public func query(_ sql: String, _ parameters: [Any?] = []) throws -> [[String: Any]] {
        try sessionLock.withLock {
            var result: [[String: Any]] = []
            var failure: String?
            queue.sync {
                do { result = try queryLocked(sql, parameters) } catch { failure = error.localizedDescription }
            }
            if let failure { throw DatabaseError(message: failure) }
            return result
        }
    }

    public func scalarInt(_ sql: String, _ parameters: [Any?] = []) throws -> Int {
        let rows = try query(sql, parameters)
        guard let first = rows.first, let value = first.values.first else { return 0 }
        if let int = value as? Int { return int }
        if let number = value as? NSNumber { return number.intValue }
        if let text = value as? String { return Int(text) ?? 0 }
        return 0
    }

    /// Runs `body` inside `BEGIN`/`COMMIT`, rolling back on any thrown error.
    public func transaction(_ body: () throws -> Void) throws {
        try sessionLock.withLock {
            try execute("BEGIN IMMEDIATE TRANSACTION;")
            do {
                try body()
                try execute("COMMIT;")
            } catch {
                try? execute("ROLLBACK;")
                throw error
            }
        }
    }

    // MARK: - Locked primitives

    private func executeLocked(_ sql: String, _ parameters: [Any?] = []) throws {
        guard let handle else { throw DatabaseError(message: "The database is not open.") }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else {
            throw DatabaseError(message: String(cString: sqlite3_errmsg(handle)))
        }
        defer { sqlite3_finalize(statement) }
        try bind(parameters, to: statement)
        let step = sqlite3_step(statement)
        guard step == SQLITE_DONE || step == SQLITE_ROW else {
            throw DatabaseError(message: String(cString: sqlite3_errmsg(handle)))
        }
    }

    private func queryLocked(_ sql: String, _ parameters: [Any?] = []) throws -> [[String: Any]] {
        guard let handle else { throw DatabaseError(message: "The database is not open.") }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else {
            throw DatabaseError(message: String(cString: sqlite3_errmsg(handle)))
        }
        defer { sqlite3_finalize(statement) }
        try bind(parameters, to: statement)

        var rows: [[String: Any]] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            var row: [String: Any] = [:]
            let count = sqlite3_column_count(statement)
            for index in 0..<count {
                let name = String(cString: sqlite3_column_name(statement, index))
                switch sqlite3_column_type(statement, index) {
                case SQLITE_INTEGER: row[name] = Int(sqlite3_column_int64(statement, index))
                case SQLITE_FLOAT: row[name] = sqlite3_column_double(statement, index)
                case SQLITE_TEXT: row[name] = String(cString: sqlite3_column_text(statement, index))
                case SQLITE_NULL: row[name] = NSNull()
                default: row[name] = NSNull()
                }
            }
            rows.append(row)
        }
        return rows
    }

    private func bind(_ parameters: [Any?], to statement: OpaquePointer?) throws {
        for (offset, parameter) in parameters.enumerated() {
            let index = Int32(offset + 1)
            switch parameter {
            case let value as String:
                sqlite3_bind_text(statement, index, value, -1, sqliteTransient)
            case let value as Int:
                sqlite3_bind_int64(statement, index, Int64(value))
            case let value as Int64:
                sqlite3_bind_int64(statement, index, value)
            case let value as Double:
                sqlite3_bind_double(statement, index, value)
            case let value as Bool:
                sqlite3_bind_int(statement, index, value ? 1 : 0)
            case let value as NSNumber:
                sqlite3_bind_double(statement, index, value.doubleValue)
            case .none:
                sqlite3_bind_null(statement, index)
            default:
                sqlite3_bind_text(statement, index, String(describing: parameter!), -1, sqliteTransient)
            }
        }
    }

    // MARK: - Tables

    public func markTablePrepared(_ table: String) {
        _ = sessionLock.withLock { queue.sync { preparedTables.insert(table) } }
    }

    public func isTablePrepared(_ table: String) -> Bool {
        sessionLock.withLock { queue.sync { preparedTables.contains(table) } }
    }
}

public struct DatabaseError: LocalizedError {
    public let message: String
    public init(message: String) { self.message = message }
    public var errorDescription: String? { message }
}
