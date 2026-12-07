import CryptoKit
import Foundation
import Security

/// 只暂存首次授权返回的姓名和邮箱，不保存 identity token；按 Apple 用户隔离。
/// Keychain 不可用时仍允许本次登录，并记录状态码供排查。
public struct ApplePendingProfileStore {
    public struct Profile: Codable, Equatable, Sendable {
        public var displayName: String?
        public var email: String?

        public init(displayName: String?, email: String?) {
            self.displayName = displayName
            self.email = email
        }
    }

    private let service: String
    private let logWarning: (@Sendable (String) -> Void)?
    private let legacyService: String?

    public init(keychainService: String, legacyService: String? = nil, logWarning: (@Sendable (String) -> Void)? = nil) {
        service = keychainService
        self.legacyService = legacyService == keychainService ? nil : legacyService
        self.logWarning = logWarning
    }

    private func query(_ userID: String) -> [String: Any] {
        let digest = SHA256.hash(data: Data(userID.utf8)).map { String(format: "%02x", $0) }.joined()
        return [kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: digest]
    }

    public func merge(userID: String, displayName: String?, email: String?) -> Profile {
        guard !userID.isEmpty else { return Profile(displayName: displayName, email: email) }
        var lookup = query(userID)
        lookup[kSecReturnData as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(lookup as CFDictionary, &item)
        let old = (item as? Data).flatMap { try? JSONDecoder().decode(Profile.self, from: $0) }
        if status != errSecSuccess && status != errSecItemNotFound {
            log(status, operation: "read")
            return Profile(displayName: displayName, email: email)
        }
        // 项目存在但不能解码时不覆盖，以免丢失可恢复的资料。
        if status == errSecSuccess && old == nil {
            logWarning?("Pending profile Keychain data is invalid")
            return Profile(displayName: displayName, email: email)
        }
        let legacyStore = legacyService.map {
            ApplePendingProfileStore(keychainService: $0, logWarning: logWarning)
        }
        let legacy = legacyStore?.merge(userID: userID, displayName: nil, email: nil)
        let profile = Profile(displayName: displayName ?? old?.displayName ?? legacy?.displayName,
                              email: email ?? old?.email ?? legacy?.email)
        let hasLegacyProfile = legacy?.displayName != nil || legacy?.email != nil
        guard (displayName != nil || email != nil || hasLegacyProfile),
              let data = try? JSONEncoder().encode(profile) else { return profile }
        let changes = [kSecValueData as String: data]
        var writeStatus = SecItemUpdate(query(userID) as CFDictionary, changes as CFDictionary)
        if writeStatus == errSecItemNotFound {
            var attributes = query(userID)
            attributes[kSecValueData as String] = data
            attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            writeStatus = SecItemAdd(attributes as CFDictionary, nil)
            if writeStatus == errSecDuplicateItem {
                writeStatus = SecItemUpdate(query(userID) as CFDictionary, changes as CFDictionary)
            }
        }
        if writeStatus != errSecSuccess { log(writeStatus, operation: "write") }
        if writeStatus == errSecSuccess, let legacy {
            legacyStore?.remove(userID: userID, displayName: legacy.displayName, email: legacy.email)
        }
        return profile
    }

    public func remove(userID: String, displayName: String?, email: String?) {
        guard !userID.isEmpty else { return }
        // 只有服务端确认了当前副本才删除，避免较早的请求删掉新授权写入的资料。
        let expected = Profile(displayName: displayName, email: email)
        var lookup = query(userID)
        lookup[kSecReturnData as String] = true
        var item: CFTypeRef?
        let readStatus = SecItemCopyMatching(lookup as CFDictionary, &item)
        if readStatus == errSecItemNotFound { return }
        guard readStatus == errSecSuccess else { log(readStatus, operation: "read"); return }
        guard let data = item as? Data, (try? JSONDecoder().decode(Profile.self, from: data)) == expected else { return }
        let status = SecItemDelete(query(userID) as CFDictionary)
        if status != errSecSuccess && status != errSecItemNotFound { log(status, operation: "delete") }
    }

    private func log(_ status: OSStatus, operation: String) {
        logWarning?("Pending profile Keychain \(operation) failed (status \(status))")
    }
}
