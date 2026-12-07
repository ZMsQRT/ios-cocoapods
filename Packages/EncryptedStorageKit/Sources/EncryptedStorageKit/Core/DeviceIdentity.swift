import Foundation
import Security

/// 无法安全取得设备标识时，不生成临时值，也不向服务端发送空标识。
public enum DeviceIdentityError: LocalizedError, Equatable {
    /// Security API 返回的操作名称和状态码，供日志与问题排查使用。
    case keychain(operation: String, status: OSStatus)
    /// 项目存在，但内容不是有效的非空 UTF-8 字符串。
    case invalidKeychainData

    /// 面向调用方的通用错误信息；不在提示中暴露设备 ID 或系统状态码。
    public var errorDescription: String? {
        "Device identification is unavailable. Please try again."
    }
}

/// Security API 的可替换边界；测试不需要读取或修改设备的真实 Keychain。
///
/// `read` 仅在项目确实不存在时返回 nil，其余错误必须抛出；否则上层无法
/// 区分首次安装与 Keychain 暂不可用，可能错误地生成并持久化新设备 ID。
public protocol DeviceIdentityKeychain {
    /// 返回已保存的值；只有明确不存在时返回 nil，读取失败和无效内容均抛错。
    func read(account: String) throws -> String?
    /// 原子创建项目；如果其他调用方先创建，返回已经存在的值而不是覆盖它。
    func insertIfAbsent(_ value: String, account: String, deviceOnly: Bool) throws -> String
    /// 创建或更新兼容旧版本的项目，写入未完成时必须抛错。
    func write(_ value: String, account: String) throws
    /// 删除指定项目；项目已经不存在视为成功，便于重试部分完成的重置。
    func delete(account: String) throws
}

/// 将设备标识存入系统 Keychain；service 与 account 共同限定每个项目。
public struct DeviceIdentitySecurityStore: DeviceIdentityKeychain {
    private let service: String

    /// service 由宿主提供，确保 Keychain 范围在升级时保持一致。
    public init(service: String) { self.service = service }

    /// 所有操作共用同一组查询条件，确保读取、更新和删除指向同一个项目。
    private func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    public func read(account: String) throws -> String? {
        var query = query(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        // 只有明确不存在才允许上层考虑生成标识；锁屏等导致的其他读取错误必须抛出。
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else {
            throw DeviceIdentityError.keychain(operation: "read", status: status)
        }
        // 项目存在但内容损坏时也不能视为首次安装，否则可能覆盖原设备身份。
        guard let data = item as? Data, let value = String(data: data, encoding: .utf8),
              !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DeviceIdentityError.invalidKeychainData
        }
        return value
    }

    public func insertIfAbsent(_ value: String, account: String, deviceOnly: Bool) throws -> String {
        var attributes = query(account)
        attributes[kSecValueData as String] = Data(value.utf8)
        // 两种项目都在设备重启后的首次解锁之后可用；设备专属项不随备份迁移到其他设备。
        // 旧项保留可迁移的保护级别，以兼容历史版本对该项的读取。
        attributes[kSecAttrAccessible as String] = deviceOnly
            ? kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly : kSecAttrAccessibleAfterFirstUnlock
        let status = SecItemAdd(attributes as CFDictionary, nil)
        if status == errSecSuccess { return value }
        // 多个调用方竞争首次创建时，以已经成功写入 Keychain 的值为准。
        if status == errSecDuplicateItem, let existing = try read(account: account) { return existing }
        throw DeviceIdentityError.keychain(operation: "add", status: status)
    }

    public func write(_ value: String, account: String) throws {
        // 不改变已有项目的保护级别；只更新数据，避免升级时丢失旧标识。
        let changes: [String: Any] = [kSecValueData as String: Data(value.utf8)]
        let status = SecItemUpdate(query(account) as CFDictionary, changes as CFDictionary)
        if status == errSecSuccess { return }
        if status == errSecItemNotFound {
            // 更新与创建之间可能有其他调用方先插入；如果其值不同，继续更新旧项，
            // 使它与已经选定的设备专属标识一致，而不是把竞争值当作新的权威值。
            let existing = try insertIfAbsent(value, account: account, deviceOnly: false)
            if existing != value {
                let retry = SecItemUpdate(query(account) as CFDictionary, changes as CFDictionary)
                guard retry == errSecSuccess else {
                    throw DeviceIdentityError.keychain(operation: "update", status: retry)
                }
            }
            return
        }
        throw DeviceIdentityError.keychain(operation: "update", status: status)
    }

    public func delete(account: String) throws {
        let status = SecItemDelete(query(account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw DeviceIdentityError.keychain(operation: "delete", status: status)
        }
    }
}

/// 协调旧 UserDefaults、旧 Keychain 和新版设备专属 Keychain 项。
///
/// 首次升级时沿用正在使用的 UserDefaults 值；如果该值不存在，恢复旧 Keychain。
/// 新版同时写入 `ThisDeviceOnly` 项和可备份的绑定值：备份恢复到另一设备时，
/// 绑定值仍在但设备专属项不存在，从而为新设备生成独立标识。旧版备份没有绑定值，
/// 无法区分首次升级与跨设备恢复，因此保守沿用原标识以避免丢失已有游客身份。
/// 如果本机的设备专属项被清除，而绑定值仍在，也无法与跨设备恢复区分，
/// 因而会走生成新标识的分支。
///
/// 选择规则：
/// 1. 存在设备专属项：以该项为准，包括本机重装或恢复了其他设备备份的情况。
/// 2. 专属项不存在但绑定存在：生成新标识，避免沿用备份中的其他设备标识。
/// 3. 两者均不存在：依次尝试旧 UserDefaults、旧 Keychain，最后生成 UUID。
public final class DeviceIdentityResolver: @unchecked Sendable {
    public struct Configuration: Sendable {
        public let defaultsKey: String
        public let bindingKey: String
        public let legacyAccount: String
        public let localAccount: String
        public init(defaultsKey: String, bindingKey: String, legacyAccount: String, localAccount: String) {
            self.defaultsKey = defaultsKey; self.bindingKey = bindingKey
            self.legacyAccount = legacyAccount; self.localAccount = localAccount
        }
    }
    private let configuration: Configuration

    private let defaults: UserDefaults
    private let keychain: any DeviceIdentityKeychain
    /// 注入生成函数便于测试首次创建与迁移，生产环境默认使用 UUID。
    private let makeID: () -> String
    /// 保护此 resolver 实例的完整解析与重置流程；跨实例竞争由 Keychain 原子创建处理。
    private let lock = NSLock()
    /// 成功完成迁移和持久化后才缓存；失败不缓存，留待 Keychain 恢复可用时重试。
    private var cachedID: String?

    public init(defaults: UserDefaults, keychain: any DeviceIdentityKeychain,
         configuration: Configuration, makeID: @escaping () -> String = { UUID().uuidString }) {
        self.defaults = defaults
        self.keychain = keychain
        self.configuration = configuration
        self.makeID = makeID
    }

    /// 按设备专属项、备份绑定标记、旧存储的顺序确定当前设备标识。
    ///
    /// 此实例内的读取、迁移、创建和重置串行执行，避免并发请求得到不同 UUID。
    /// Keychain 的原子创建负责协调不同实例竞争首次写入的情况。
    /// 在 Keychain 和 UserDefaults 同步完成前不会返回新值；任何步骤失败都
    /// 不缓存结果。部分 Keychain 写入可能已经成功，下一次调用会继续恢复或重试。
    public func resolve() throws -> String {
        try lock.withLock {
            if let cachedID { return cachedID }
            let local = try keychain.read(account: configuration.localAccount)
            let binding = nonempty(defaults.string(forKey: configuration.bindingKey))
            let legacyDefault = nonempty(defaults.string(forKey: configuration.defaultsKey))
            let legacyKeychain = try keychain.read(account: configuration.legacyAccount)

            let candidate: String
            if let local {
                // 设备专属项是新版的权威值；即使恢复了其他设备的 defaults 也不覆盖它。
                candidate = local
            } else if binding != nil {
                // 绑定存在但设备专属项缺失：不要采用备份迁移来的旧标识。
                candidate = makeID()
            } else {
                // 兼容旧安装：已有 defaults 是当前登录实际使用的值，优先保留。
                candidate = legacyDefault ?? legacyKeychain ?? makeID()
            }
            guard nonempty(candidate) != nil else { throw DeviceIdentityError.invalidKeychainData }

            let resolved: String
            if let local {
                resolved = local
            } else {
                // 即使其他进程先于当前进程写入，也采用 Keychain 中最终存在的值。
                resolved = try keychain.insertIfAbsent(candidate, account: configuration.localAccount, deviceOnly: true)
            }
            if legacyKeychain != resolved {
                // 同步旧项，避免旧版本或历史路径与新版设备专属项产生分歧。
                try keychain.write(resolved, account: configuration.legacyAccount)
            }
            // 只有 Keychain 操作都成功后才更新 defaults 和绑定；若前面的写入部分
            // 成功但后续失败，defaults 不变，下次会以已写入的设备专属项继续迁移。
            defaults.set(resolved, forKey: configuration.defaultsKey)
            defaults.set(resolved, forKey: configuration.bindingKey)
            cachedID = resolved
            return resolved
        }
    }

    /// 显式重置当前设备标识；下一次成功解析时可能生成新的标识。
    ///
    /// 先删除旧项，再删除设备专属项，最后清除 defaults。删除不是事务：如果
    /// 中途失败，先前的删除可能已经生效，但 defaults 会保留，错误也会向上抛出。
    /// 每次重置开始时先清除内存缓存，避免失败后继续返回可能已经删除的值；
    /// 删除不存在的项目视为成功，因此调用方可以再次尝试重置。
    public func reset() throws {
        try lock.withLock {
            cachedID = nil
            try keychain.delete(account: configuration.legacyAccount)
            try keychain.delete(account: configuration.localAccount)
            defaults.removeObject(forKey: configuration.defaultsKey)
            defaults.removeObject(forKey: configuration.bindingKey)
        }
    }

    /// 用裁剪结果判断是否为空，但保留原始非空字符串，避免迁移时改变已有标识。
    private func nonempty(_ value: String?) -> String? {
        guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return value
    }
}
