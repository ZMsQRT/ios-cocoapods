import CryptoKit
import Foundation
import Security

/// 将 Apple 用户与已提交的业务会话绑定，避免旧授权检查退出切换后的账号。
/// 只保存 token 的摘要；历史安装没有该记录时跳过检查，直到用户下次 Apple 登录。
@MainActor
public struct AppleSessionStore {
    private struct Record: Codable {
        let appleUserID: String
        let appUserID: String
        let tokenDigest: String
    }

    private let service: String

    private let logWarning: (@Sendable (String) -> Void)?

    public init(keychainService: String, logWarning: (@Sendable (String) -> Void)? = nil) {
        service = keychainService
        self.logWarning = logWarning
    }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: "current"]
    }

    private static func digest(_ token: String) -> String {
        SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    public func save(appleUserID: String, appUserID: String, token: String) {
        guard !appleUserID.isEmpty, !appUserID.isEmpty, !token.isEmpty,
              let data = try? JSONEncoder().encode(Record(appleUserID: appleUserID, appUserID: appUserID,
                                                         tokenDigest: Self.digest(token))) else { return }
        let changes = [kSecValueData as String: data]
        var status = SecItemUpdate(query as CFDictionary, changes as CFDictionary)
        if status == errSecItemNotFound {
            var attributes = query
            attributes[kSecValueData as String] = data
            attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(attributes as CFDictionary, nil)
            if status == errSecDuplicateItem { status = SecItemUpdate(query as CFDictionary, changes as CFDictionary) }
        }
        if status != errSecSuccess {
            logWarning?("Apple session Keychain write failed (status \(status))")
        }
    }

    public func appleUserID(appUserID: String, token: String) -> String? {
        var lookup = query
        lookup[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(lookup as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data,
              let record = try? JSONDecoder().decode(Record.self, from: data),
              record.appUserID == appUserID, record.tokenDigest == Self.digest(token) else { return nil }
        return record.appleUserID
    }

    public func remove() {
        let status = SecItemDelete(query as CFDictionary)
        if status != errSecSuccess && status != errSecItemNotFound {
            logWarning?("Apple session Keychain delete failed (status \(status))")
        }
    }

    public func removeIfMatching(appUserID: String?, token: String) {
        guard let appUserID, appleUserID(appUserID: appUserID, token: token) != nil else { return }
        remove()
    }
}
