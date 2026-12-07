import Foundation

/// Port of `DatabaseClient` (`lib/data/database/database_client.dart`).
/// Owns the per-user SQLite file lifetime: created after login, closed and
/// removed on sign-out / account deletion.
@MainActor
public final class EncryptedDatabaseClient {

    public private(set) var isInitialized = false
    public let database: EncryptedDatabase
    private let defaultAppName: String
    private let databaseURLProvider: @MainActor (String, String) -> URL
    private let openDatabase: @Sendable (EncryptedDatabase, URL, String) throws -> Void
    private var pendingOperation: Task<Void, Never>?
    private var operationGeneration = UUID()

    public init(
        database: EncryptedDatabase, appName: String,
        databaseURLProvider: @escaping @MainActor (String, String) -> URL = { userID, appName in
            let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            return directory.appendingPathComponent("\(appName)_\(userID).sqlite")
        }
    ) {
        self.database = database
        self.defaultAppName = appName
        self.databaseURLProvider = databaseURLProvider
        self.openDatabase = { database, url, userID in
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try database.open(path: url.path, userID: userID)
        }
    }

    public init(database: EncryptedDatabase, appName: String,
         openDatabase: @escaping @Sendable (EncryptedDatabase, URL, String) throws -> Void,
         databaseURLProvider: @escaping @MainActor (String, String) -> URL) {
        self.database = database
        self.defaultAppName = appName
        self.databaseURLProvider = databaseURLProvider
        self.openDatabase = openDatabase
    }

    @discardableResult
    public func initialize(userID: String, appName: String? = nil) throws -> EncryptedDatabase {
        operationGeneration = UUID()
        if database.isOpen, database.currentUserID == userID {
            isInitialized = true
            return database
        }
        let url = databaseURLProvider(userID, appName ?? defaultAppName)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try database.open(path: url.path, userID: userID)
        isInitialized = true
        return database
    }

    /// 在后台串行打开数据库，旧会话的打开和关闭不得覆盖较新的操作。
    @discardableResult
    public func initializeAsync(userID: String, appName: String? = nil) async throws -> EncryptedDatabase {
        let generation = UUID()
        operationGeneration = generation
        isInitialized = false
        let url = databaseURLProvider(userID, appName ?? defaultAppName)
        let database = database
        let openDatabase = openDatabase
        let previous = pendingOperation
        let work = Task.detached(priority: .userInitiated) {
            await previous?.value
            if database.isOpen, database.currentUserID == userID { return }
            try openDatabase(database, url, userID)
        }
        pendingOperation = Task { _ = try? await work.value }
        do { try await work.value }
        catch {
            if operationGeneration == generation { pendingOperation = nil }
            throw error
        }
        guard operationGeneration == generation, !Task.isCancelled else { throw CancellationError() }
        pendingOperation = nil
        isInitialized = true
        return database
    }

    public func closeAsync() async {
        let generation = UUID()
        operationGeneration = generation
        isInitialized = false
        let database = database
        let previous = pendingOperation
        let work = Task.detached(priority: .userInitiated) {
            await previous?.value
            database.close()
        }
        pendingOperation = work
        await work.value
        if operationGeneration == generation { pendingOperation = nil }
    }

    public func close() {
        operationGeneration = UUID()
        database.close()
        isInitialized = false
    }

    public func delete() throws {
        // 数据库连接即使在删除文件失败时也已关闭，客户端状态必须同步重置。
        defer { isInitialized = false }
        try database.delete()
    }

    /// 按正常数据库命名规则从账号 ID 重新生成路径，重试已注销账号的文件清理。
    public func deleteClosedDatabase(userID: String, appName: String? = nil) throws {
        let url = databaseURLProvider(userID, appName ?? defaultAppName)
        try database.deleteClosedDatabase(at: url.path)
    }
}
