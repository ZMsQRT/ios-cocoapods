import CoreGraphics
import Foundation
import Observation

public final class RuntimeLocalizationEngine: Observable, @unchecked Sendable {
    let configuration: LocalizationConfiguration
    private let bundle: Bundle
    private let defaults: UserDefaults

    private let lock = NSLock()
    private var tables: [String: [String: String]] = [:]
    private var remoteTables: [String: [String: String]] = [:]
    private let remoteObservation = ObservationRegistrar()
    private var current: String
    @MainActor private var remoteTranslationsTask: Task<Void, Never>?

    public init(configuration: LocalizationConfiguration, bundle: Bundle = .main, defaults: UserDefaults = .standard) {
        self.configuration = configuration
        self.bundle = bundle
        self.defaults = defaults
        let stored = defaults.string(forKey: configuration.storageKey)
        let language = stored ?? Locale.current.language.languageCode?.identifier ?? configuration.fallbackLanguage
        current = Self.normalize(language, configuration: configuration)
    }

    // MARK: - Language

    public var language: String {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    /// Switches the app language. Unknown codes resolve to the configured fallback.
    public func setLanguage(_ code: String) {
        let normalized = normalizedLanguage(code)
        lock.lock()
        let changed = normalized != current
        current = normalized
        lock.unlock()
        guard changed else { return }
        defaults.set(normalized, forKey: configuration.storageKey)
        NotificationCenter.default.post(name: configuration.languageDidChangeNotification, object: normalized)
    }

    /// Regional identifiers resolve to their language code.
    public func normalizedLanguage(_ code: String) -> String {
        Self.normalize(code, configuration: configuration)
    }

    private static func normalize(_ code: String, configuration: LocalizationConfiguration) -> String {
        let head = code
            .replacingOccurrences(of: "_", with: "-")
            .split(separator: "-")
            .first
        let base = head.map { String($0).lowercased() } ?? configuration.fallbackLanguage
        return configuration.supportedLanguages.contains(base) ? base : configuration.fallbackLanguage
    }

    // MARK: - Lookup

    public func hasKey(_ key: String) -> Bool { translation(for: key, language: language) != nil }

    /// 指定语言的全部键（测试与校验脚本用）。
    public func keys(for language: String) -> Set<String> {
        let code = normalizedLanguage(language)
        var keys = Set(table(for: code).keys)
        if let remote = remoteTable(for: code) { keys.formUnion(remote.keys) }
        return keys
    }

    /// 指定语言下某个键的原始模板，未命中返回 nil。
    public func template(for key: String, language: String) -> String? {
        translation(for: key, language: normalizedLanguage(language))
    }

    /// Resolves `key` for the active language, then the configured fallback, then the key itself.
    public func string(for key: String) -> String {
        guard !key.isEmpty else { return "" }
        if configuration.remoteOnlyKeys.contains(key) { return remoteString(for: key) ?? "" }
        let code = language
        if let value = translation(for: key, language: code) { return value }
        if code != configuration.fallbackLanguage, let value = translation(for: key, language: configuration.fallbackLanguage) { return value }
        return key
    }

    /// Resolves text from the bundled resources without consulting the remote overlay.
    public func localString(for key: String) -> String {
        let code = language
        if let value = table(for: code)[key] { return value }
        if code != configuration.fallbackLanguage, let value = table(for: configuration.fallbackLanguage)[key] { return value }
        return key
    }

    /// Resolves CDN-only copy without exposing internal keys while the archive is loading.
    public func remoteString(for key: String) -> String? {
        let code = language
        if let value = remoteTable(for: code)?[key], !value.isEmpty { return value }
        guard code != configuration.fallbackLanguage,
              let value = remoteTable(for: configuration.fallbackLanguage)?[key], !value.isEmpty else { return nil }
        return value
    }

    /// Resolves `key` and substitutes each `%s` placeholder in order.
    public func string(for key: String, args: [Any]) -> String {
        Self.format(string(for: key), args: args)
    }

    /// Replaces `%s` placeholders from left to right.
    public static func format(_ template: String, args: [Any]) -> String {
        guard !args.isEmpty, template.contains("%s") else { return template }
        var result = template
        for arg in args {
            guard let range = result.range(of: "%s") else { break }
            result.replaceSubrange(range, with: Self.describe(arg))
        }
        return result
    }

    private static func describe(_ value: Any) -> String {
        switch value {
        case let text as String: return text
        case let number as Int: return String(number)
        case let number as Int64: return String(number)
        case let number as Double: return Int(exactly: number).map { String($0) } ?? String(number)
        case let number as CGFloat: return Int(exactly: Double(number)).map { String($0) } ?? String(Double(number))
        case let flag as Bool: return flag ? "true" : "false"
        default: return String(describing: value)
        }
    }

    // MARK: - Tables

    @MainActor
    public func loadRemoteTranslationsIfNeeded(session: URLSession = .shared) async {
        guard !Task.isCancelled, lock.withLock({ remoteTables.isEmpty }) else { return }
        // The archive is shared even when the screen that requested it closes first.
        if remoteTranslationsTask == nil {
            remoteTranslationsTask = Task {
                defer { remoteTranslationsTask = nil }
                guard let translations = await Self.downloadTranslations(using: session, configuration: configuration) else { return }
                remoteObservation.withMutation(of: self, keyPath: \.remoteTables) {
                    lock.withLock { remoteTables = translations }
                }
            }
        }
        await remoteTranslationsTask?.value
    }

    @concurrent
    private static func downloadTranslations(
        using session: URLSession,
        configuration: LocalizationConfiguration
    ) async -> [String: [String: String]]? {
        guard let url = configuration.remoteTranslationsURL,
              let key = configuration.remoteDecryptionKeyBase64 else { return nil }
        let request = URLRequest(url: url, timeoutInterval: 15)
        guard let (data, response) = try? await session.data(for: request),
              let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode),
              !Task.isCancelled,
              let translations = EncryptedTranslationArchive.decrypt(
                data, keyBase64: key, fallbackLanguage: configuration.fallbackLanguage
              ), !translations.isEmpty else { return nil }
        return translations
    }

    private func translation(for key: String, language: String) -> String? {
        remoteTable(for: language)?[key] ?? table(for: language)[key]
    }

    private func remoteTable(for code: String) -> [String: String]? {
        remoteObservation.access(self, keyPath: \.remoteTables)
        return lock.withLock { remoteTables[code] }
    }

    private func table(for code: String) -> [String: String] {
        lock.lock()
        if let cached = tables[code] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let loaded = loadTable(code)
        lock.lock()
        tables[code] = loaded
        lock.unlock()
        return loaded
    }

    private func loadTable(_ code: String) -> [String: String] {
        if let native = loadNativeTable(code), !native.isEmpty { return native }
        return configuration.jsonTableLoader?(code) ?? [:]
    }

    private func loadNativeTable(_ code: String) -> [String: String]? {
        guard
            let path = bundle.path(forResource: code, ofType: "lproj"),
            let localeBundle = Bundle(path: path),
            let url = localeBundle.url(forResource: "Localizable", withExtension: "strings"),
            let table = NSDictionary(contentsOf: url) as? [String: String]
        else { return nil }
        return table
    }

    /// Drops cached tables (used after a locale bundle is replaced).
    public func resetCache() {
        lock.lock()
        tables.removeAll()
        lock.unlock()
    }
}

extension RuntimeLocalizationEngine {
    /// The system language selected for the host application.
    public static var nativeLocale: Locale {
        let current = Locale.current
        guard let language = Bundle.main.preferredLocalizations.first,
              language != current.language.languageCode?.identifier else { return current }
        var components = Locale.Components(locale: current)
        components.languageComponents.languageCode = Locale.LanguageCode(language)
        return Locale(components: components)
    }

    public static func nativeString(
        for key: String, defaultValue: String, arguments: [CVarArg] = [], bundle: Bundle = .main
    ) -> String {
        let format = bundle.localizedString(forKey: key, value: defaultValue, table: nil)
        guard !arguments.isEmpty else { return format }
        return String(format: format, arguments: arguments)
    }
}
