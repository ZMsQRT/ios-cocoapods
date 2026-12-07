import CryptoKit
import Foundation
import Security

/// Encrypts selected defaults values with a random key stored in the Keychain.
/// The defaults key is authenticated along with the value, so ciphertext cannot
/// be copied to a different setting without detection. Legacy values are read
/// and migrated lazily; a failed migration never removes the original value.
public final class EncryptedDefaults: @unchecked Sendable {
    private let magic = Data("MVD1".utf8)
    private let scopedMagic = Data("MVD2".utf8)
    /// 同一键的迁移和写入必须串行；不同键使用分片锁，避免大缓存阻塞小配置读取。
    private let valueLocks = (0..<64).map { _ in NSRecursiveLock() }
    /// Keychain 只在首次成功取钥时访问；数据运算不占用此锁。
    private let keyCache = MasterKeyCache()
    /// 唯一可变状态由递归锁保护；Keychain 的重复创建回退会重入读取。
    private final class MasterKeyCache: @unchecked Sendable {
        private let lock = NSRecursiveLock()
        private var cached: SymmetricKey?

        func get(_ load: () throws -> SymmetricKey) throws -> SymmetricKey {
            try lock.withLock {
                if let cached { return cached }
                let key = try load()
                cached = key
                return key
            }
        }
    }
    public struct Configuration: Sendable {
        public let service: String
        public let account: String
        public let keyCreatedMarker: String
        public let databaseSalt: Data
        public init(service: String, account: String, keyCreatedMarker: String, databaseSalt: Data) {
            self.service = service; self.account = account
            self.keyCreatedMarker = keyCreatedMarker; self.databaseSalt = databaseSalt
        }
    }
    private let configuration: Configuration
    public init(configuration: Configuration) { self.configuration = configuration }

    public enum StorageError: Error {
        case keychain(OSStatus)
        case missingKey
        case invalidKey
        case invalidCiphertext
    }

    private func valueLock(for name: String) -> NSRecursiveLock {
        let hash = name.utf8.reduce(UInt64(14695981039346656037)) { ($0 ^ UInt64($1)) &* 1099511628211 }
        return valueLocks[Int(hash % UInt64(valueLocks.count))]
    }

    /// Reads encrypted bytes or migrates legacy Data/String in place.
    /// Corrupted ciphertext and unavailable Keychain items are reported as
    /// errors, never interpreted as empty data or treated as legacy plaintext.
    public func data(forKey name: String, in defaults: UserDefaults, scope: String = "") throws -> Data? {
        let lock = valueLock(for: name)
        lock.lock()
        defer { lock.unlock() }
        guard let value = defaults.object(forKey: name) else { return nil }
        let data: Data
        if let stored = value as? Data { data = stored }
        else if let stored = value as? String { data = Data(stored.utf8) }
        else { throw StorageError.invalidCiphertext }
        if isEncrypted(data) {
            let key = try masterKey(create: false)
            let box = try AES.GCM.SealedBox(combined: Data(data.dropFirst(magic.count)))
            let storedScope = data.starts(with: scopedMagic) ? scope : ""
            let opened = try AES.GCM.open(box, using: key, authenticating: authenticationData(name, scope: storedScope))
            if !scope.isEmpty, data.starts(with: magic),
               let encrypted = try? encrypt(opened, name: name, scope: scope) {
                defaults.set(encrypted, forKey: name)
            }
            return opened
        }
        // Keep the old value intact if Keychain is temporarily unavailable.
        // Returning it preserves existing behavior and retries migration later.
        if let encrypted = try? encrypt(data, name: name, scope: scope) { defaults.set(encrypted, forKey: name) }
        return data
    }

    public func string(forKey name: String, in defaults: UserDefaults, scope: String = "") throws -> String? {
        guard let value = try data(forKey: name, in: defaults, scope: scope) else { return nil }
        guard let text = String(data: value, encoding: .utf8) else { throw StorageError.invalidCiphertext }
        return text
    }

    /// Does not replace an existing value unless encryption has succeeded.
    public func set(_ data: Data, forKey name: String, in defaults: UserDefaults, scope: String = "") throws {
        let lock = valueLock(for: name)
        lock.lock()
        defer { lock.unlock() }
        // Do not overwrite unreadable existing ciphertext after key loss or corruption.
        if let previous = defaults.data(forKey: name), isEncrypted(previous) {
            let key = try masterKey(create: false)
            let box = try AES.GCM.SealedBox(combined: Data(previous.dropFirst(magic.count)))
            let storedScope = previous.starts(with: scopedMagic) ? scope : ""
            _ = try AES.GCM.open(box, using: key, authenticating: authenticationData(name, scope: storedScope))
        }
        defaults.set(try encrypt(data, name: name, scope: scope), forKey: name)
    }

    public func set(_ value: String, forKey name: String, in defaults: UserDefaults, scope: String = "") throws {
        try set(Data(value.utf8), forKey: name, in: defaults, scope: scope)
    }

    /// Used by disk caches whose storage is managed by an SDK instead of defaults.
    public func sealCacheData(_ data: Data, name: String) throws -> Data {
        let key = try masterKey(create: true)
        let sealed = try AES.GCM.seal(data, using: key, authenticating: Data(name.utf8))
        guard let combined = sealed.combined else { throw StorageError.invalidCiphertext }
        return magic + combined
    }

    public func openCacheData(_ data: Data, name: String) throws -> Data {
        if data.starts(with: scopedMagic) { throw StorageError.invalidCiphertext }
        guard data.starts(with: magic) else { return data }
        let box = try AES.GCM.SealedBox(combined: Data(data.dropFirst(magic.count)))
        let key = try masterKey(create: false)
        return try AES.GCM.open(box, using: key, authenticating: Data(name.utf8))
    }

    public func isEncrypted(_ data: Data) -> Bool { data.starts(with: magic) || data.starts(with: scopedMagic) }

    /// 独立派生数据库密钥；路径只使用数据库文件名，避免容器路径变化导致无法恢复。
    public func databaseKey(name: String, create: Bool) throws -> Data {
        let key = try masterKey(create: create)
        let derived = HKDF<SHA256>.deriveKey(inputKeyMaterial: key,
                                             salt: configuration.databaseSalt,
                                             info: Data(name.utf8), outputByteCount: 32)
        return derived.withUnsafeBytes { Data($0) }
    }

    private func authenticationData(_ name: String, scope: String) -> Data {
        Data((scope.isEmpty ? name : scope + "\0" + name).utf8)
    }

    private func encrypt(_ data: Data, name: String, scope: String = "") throws -> Data {
        let sealed = try AES.GCM.seal(data, using: masterKey(create: true), authenticating: authenticationData(name, scope: scope))
        guard let combined = sealed.combined else { throw StorageError.invalidCiphertext }
        return (scope.isEmpty ? magic : scopedMagic) + combined
    }

    private func masterKey(create: Bool) throws -> SymmetricKey {
        try keyCache.get { try loadMasterKey(create: create) }
    }

    /// 调用者持有密钥缓存锁；失败不缓存，Keychain 恢复后允许重试。
    private func loadMasterKey(create: Bool) throws -> SymmetricKey {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: configuration.service,
                                    kSecAttrAccount as String: configuration.account]
        var read = query
        read[kSecReturnData as String] = true
        read[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(read as CFDictionary, &result)
        if status == errSecSuccess {
            guard let bytes = result as? Data, bytes.count == 32 else { throw StorageError.invalidKey }
            if !UserDefaults.standard.bool(forKey: configuration.keyCreatedMarker) {
                UserDefaults.standard.set(true, forKey: configuration.keyCreatedMarker)
            }
            return SymmetricKey(data: bytes)
        }
        guard status == errSecItemNotFound else { throw StorageError.keychain(status) }
        guard create, !UserDefaults.standard.bool(forKey: configuration.keyCreatedMarker) else { throw StorageError.missingKey }
        var bytes = Data(count: 32)
        let randomStatus = bytes.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 32, $0.baseAddress!) }
        guard randomStatus == errSecSuccess else { throw StorageError.keychain(randomStatus) }
        var item = query
        item[kSecValueData as String] = bytes
        // Supports background tasks after the first unlock; encrypted backups can
        // preserve the key, unlike the ThisDeviceOnly accessibility class.
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let addStatus = SecItemAdd(item as CFDictionary, nil)
        if addStatus == errSecDuplicateItem { return try masterKey(create: false) }
        guard addStatus == errSecSuccess else { throw StorageError.keychain(addStatus) }
        UserDefaults.standard.set(true, forKey: configuration.keyCreatedMarker)
        return SymmetricKey(data: bytes)
    }
}
