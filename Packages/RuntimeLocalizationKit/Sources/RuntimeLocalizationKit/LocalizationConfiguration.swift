import Foundation

public struct LocalizationConfiguration: Sendable {
    public let supportedLanguages: [String]
    public let fallbackLanguage: String
    public let storageKey: String
    public let languageDidChangeNotification: Notification.Name
    public let remoteTranslationsURL: URL?
    public let remoteDecryptionKeyBase64: String?
    public let remoteOnlyKeys: Set<String>
    public let jsonTableLoader: (@Sendable (String) -> [String: String]?)?

    public init(
        supportedLanguages: [String],
        fallbackLanguage: String,
        storageKey: String,
        languageDidChangeNotification: Notification.Name,
        remoteTranslationsURL: URL? = nil,
        remoteDecryptionKeyBase64: String? = nil,
        remoteOnlyKeys: Set<String> = [],
        jsonTableLoader: (@Sendable (String) -> [String: String]?)? = nil
    ) {
        self.supportedLanguages = supportedLanguages
        self.fallbackLanguage = fallbackLanguage
        self.storageKey = storageKey
        self.languageDidChangeNotification = languageDidChangeNotification
        self.remoteTranslationsURL = remoteTranslationsURL
        self.remoteDecryptionKeyBase64 = remoteDecryptionKeyBase64
        self.remoteOnlyKeys = remoteOnlyKeys
        self.jsonTableLoader = jsonTableLoader
    }
}
