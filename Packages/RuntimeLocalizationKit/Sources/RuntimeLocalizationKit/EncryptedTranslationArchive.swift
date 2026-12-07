import CryptoKit
import Foundation

public enum EncryptedTranslationArchive {
    private struct Envelope: Decodable {
        let version: Int
        let algorithm: String
        let payload: Data
    }

    private struct Archive: Decodable {
        let version: Int
        let fallbackLocale: String
        let translations: [String: [String: String]]
    }

    public static func decrypt(
        _ data: Data, keyBase64: String, fallbackLanguage: String
    ) -> [String: [String: String]]? {
        let decoder = JSONDecoder()
        guard let envelope = try? decoder.decode(Envelope.self, from: data),
              envelope.version == 1, envelope.algorithm == "AES-256-GCM",
              let keyData = Data(base64Encoded: keyBase64), keyData.count == 32,
              let sealedBox = try? AES.GCM.SealedBox(combined: envelope.payload),
              let plaintext = try? AES.GCM.open(sealedBox, using: SymmetricKey(data: keyData)),
              let archive = try? decoder.decode(Archive.self, from: plaintext),
              archive.version == 1,
              archive.fallbackLocale == fallbackLanguage else { return nil }
        return archive.translations
    }
}
