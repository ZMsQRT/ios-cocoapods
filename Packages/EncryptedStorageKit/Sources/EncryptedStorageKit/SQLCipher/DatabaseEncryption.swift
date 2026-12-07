import Darwin
import Foundation
import SQLCipher

/// SQLCipher database setup and migration. A plaintext database is never
/// replaced until export, close, reopening and an integrity check succeed.
enum DatabaseEncryption {
    static let openLock = NSRecursiveLock()
    private static let sqliteHeader = Data("SQLite format 3\0".utf8)

    static func prepare(path: String, keyProvider: (String, Bool) throws -> Data) throws -> Data? {
        guard path != ":memory:" else { return nil }
        let url = URL(fileURLWithPath: path)
        let exists = FileManager.default.fileExists(atPath: path)
        var header = Data()
        if exists {
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            header = try file.read(upToCount: sqliteHeader.count) ?? Data()
        }
        let plaintext = header.starts(with: sqliteHeader)
        // Existing ciphertext must never trigger creation of a replacement key.
        let key = try keyProvider(url.lastPathComponent, !exists || header.isEmpty || plaintext)
        guard key.count == 32 else { throw DatabaseError(message: "Database key must contain 32 bytes") }
        if plaintext { try migratePlaintext(path: path, key: key) }
        return key
    }

    static func configure(_ database: OpaquePointer, key: Data?) throws {
        if let key {
            // The target's linker flag pulls the SQLCipher implementation in;
            // system SQLite also exposes sqlite3_key, so the version check below
            // remains necessary to detect an incorrectly linked build.
            let rawKey = "x'\(hex(key))'"
            let status = rawKey.utf8CString.withUnsafeBufferPointer {
                sqlite3_key(database, $0.baseAddress, Int32($0.count - 1))
            }
            guard status == SQLITE_OK else { throw DatabaseError(message: "Unable to set database key (\(status))") }
        }
        // Check the actual linked implementation, not merely the presence of
        // PRAGMA key, which system SQLite would silently ignore.
        guard let version = try scalar(database, "PRAGMA cipher_version;"), !version.isEmpty else {
            throw DatabaseError(message: "SQLCipher is unavailable")
        }
        if key != nil {
            // This forces a page read and verifies the key before the caller
            // can create or change any tables.
            _ = try scalar(database, "SELECT count(*) FROM sqlite_master;")
        }
    }

    private static func migratePlaintext(path: String, key: Data) throws {
        let temporary = path + ".encrypted-" + UUID().uuidString
        defer {
            for suffix in ["", "-wal", "-shm", "-journal"] {
                try? FileManager.default.removeItem(atPath: temporary + suffix)
            }
        }
        try exportPlaintext(path: path, temporary: temporary, key: key)
        try verifyEncrypted(path: temporary, key: key)
        // The source connection is closed and its WAL checkpointed before
        // this atomic rename. On any earlier failure the source is untouched.
        guard rename(temporary, path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    private static func exportPlaintext(path: String, temporary: String, key: Data) throws {
        // ATTACH must be allowed to create the new encrypted destination.
        let source = try open(path, flags: SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX)
        defer { sqlite3_close(source) }
        try configure(source, key: nil)
        guard try scalar(source, "PRAGMA journal_mode=DELETE;")?.lowercased() == "delete" else {
            throw DatabaseError(message: "Unable to checkpoint plaintext database")
        }
        guard try scalar(source, "PRAGMA integrity_check;") == "ok" else {
            throw DatabaseError(message: "Plaintext database integrity check failed")
        }
        let version = Int(try scalar(source, "PRAGMA user_version;") ?? "0") ?? 0
        let applicationID = Int(try scalar(source, "PRAGMA application_id;") ?? "0") ?? 0
        try attachEncrypted(source, path: temporary, key: key)
        try execute(source, "SELECT sqlcipher_export('encrypted');")
        try execute(source, "PRAGMA encrypted.user_version = \(version);")
        try execute(source, "PRAGMA encrypted.application_id = \(applicationID);")
        try execute(source, "DETACH DATABASE encrypted;")
    }

    private static func verifyEncrypted(path: String, key: Data) throws {
        let database = try open(path, flags: SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX)
        defer { sqlite3_close(database) }
        try configure(database, key: key)
        guard try scalar(database, "PRAGMA integrity_check;") == "ok" else {
            throw DatabaseError(message: "Encrypted database integrity check failed")
        }
    }

    private static func open(_ path: String, flags: Int32) throws -> OpaquePointer {
        var database: OpaquePointer?
        let status = sqlite3_open_v2(path, &database, flags, nil)
        guard status == SQLITE_OK, let database else {
            if let database { sqlite3_close(database) }
            throw DatabaseError(message: "Unable to open database (\(status))")
        }
        return database
    }

    private static func attachEncrypted(_ database: OpaquePointer, path: String, key: Data) throws {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, "ATTACH DATABASE ? AS encrypted KEY ?;", -1, &statement, nil) == SQLITE_OK,
              let statement else { throw DatabaseError(message: "Unable to prepare encrypted database attachment") }
        defer { sqlite3_finalize(statement) }
        let rawKey = "x'\(hex(key))'"
        let pathStatus = path.withCString { sqlite3_bind_text(statement, 1, $0, -1, sqliteTransient) }
        let keyStatus = rawKey.withCString { sqlite3_bind_text(statement, 2, $0, -1, sqliteTransient) }
        guard pathStatus == SQLITE_OK, keyStatus == SQLITE_OK, sqlite3_step(statement) == SQLITE_DONE else {
            throw DatabaseError(message: "Unable to attach encrypted database")
        }
    }

    private static func execute(_ database: OpaquePointer, _ sql: String) throws {
        let status = sqlite3_exec(database, sql, nil, nil, nil)
        guard status == SQLITE_OK else {
            // Do not include SQL text: key pragmas contain key material.
            throw DatabaseError(message: "Encrypted database operation failed (\(status))")
        }
    }

    private static func scalar(_ database: OpaquePointer, _ sql: String) throws -> String? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else {
            throw DatabaseError(message: "Encrypted database query preparation failed")
        }
        defer { sqlite3_finalize(statement) }
        let status = sqlite3_step(statement)
        if status == SQLITE_DONE { return nil }
        guard status == SQLITE_ROW else { throw DatabaseError(message: "Encrypted database query failed (\(status))") }
        guard let value = sqlite3_column_text(statement, 0) else { return nil }
        return String(cString: value)
    }

    private static func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }
}
