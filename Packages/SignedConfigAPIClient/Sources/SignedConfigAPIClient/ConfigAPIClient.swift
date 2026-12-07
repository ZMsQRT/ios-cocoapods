import Foundation
import CryptoKit
import CommonCrypto

/// The host supplies this app's API address and keys, rather than reference-project settings.
public struct ConfigAPIConfiguration {
    public let baseURL: URL
    public let appID: String
    public let apiKey: String
    public let headers: [String: String]

    public init(baseURL: URL, appID: String, apiKey: String, headers: [String: String]) {
        self.baseURL = baseURL
        self.appID = appID
        self.apiKey = apiKey
        self.headers = headers
    }
}

public struct ConfigAPIError: LocalizedError {
    public let message: String
    public init(message: String) { self.message = message }
    public var errorDescription: String? { message }

    /// Avoid logging server-provided messages, request URLs, or credentials.
    public static func diagnosticDescription(for error: Error) -> String {
        if let error = error as? URLError { return "Network error (code \(error.errorCode))." }
        guard let error = error as? ConfigAPIError else { return "Unknown error." }
        let message = error.message
        if message.range(of: "^Server returned HTTP [0-9]{3}\\.$", options: .regularExpression) != nil {
            return message
        }
        switch message {
        case "Invalid API configuration: check the HTTPS address and key.", "Unable to construct the API URL.", "Invalid server response.",
             "Unable to parse the server response.", "The server returned no data.", "Incomplete SDK configuration.":
            return message
        default:
            return "API request or configuration error."
        }
    }
}

private enum ConfigNetworkSession {
    static let shared: URLSession = {
        let config = URLSessionConfiguration.default
        config.urlCache = URLCache(memoryCapacity: 16 * 1024 * 1024, diskCapacity: 0, diskPath: nil)
        return URLSession(configuration: config)
    }()
}

/// Uses the reference protocol: MD5 request signatures and JSON or Base64 AES-ECB responses.
public struct ConfigAPIClient {
    public let configuration: ConfigAPIConfiguration
    public var session: URLSession

    public init(configuration: ConfigAPIConfiguration, session: URLSession? = nil) {
        self.configuration = configuration
        self.session = session ?? ConfigNetworkSession.shared
    }

    public func withDeviceID(_ deviceID: String) -> Self {
        let header = "X-Device-Uuid"
        var headers = configuration.headers.filter { $0.key.caseInsensitiveCompare(header) != .orderedSame }
        headers[header] = deviceID
        return Self(
            configuration: .init(baseURL: configuration.baseURL, appID: configuration.appID,
                                 apiKey: configuration.apiKey, headers: headers),
            session: session
        )
    }

    public func makeRequest(path: String, timestamp: String, nonce: String, method: String = "GET", fields: [String: String] = [:]) throws -> URLRequest {
        guard configuration.baseURL.scheme?.lowercased() == "https", configuration.baseURL.host != nil,
              configuration.baseURL.query == nil, configuration.baseURL.fragment == nil,
              configuration.apiKey.utf8.count >= 16 else {
            throw ConfigAPIError(message: "Invalid API configuration: check the HTTPS address and key.")
        }
        let url = configuration.baseURL.appendingPathComponent(path.trimmingCharacters(in: CharacterSet(charactersIn: "/")))
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~!'()*")
        func encode(_ value: String) -> String {
            value.contains("%") ? value : (value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value)
        }
        let formAllowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        func formEncode(_ value: String) -> String { value.addingPercentEncoding(withAllowedCharacters: formAllowed) ?? value }
        let signingFields = fields.merging(["timestamp": timestamp, "nonce": nonce]) { _, new in new }
        let params = signingFields.sorted { $0.key < $1.key }
            .map { "\($0.key)=\(method == "GET" ? encode($0.value) : formEncode($0.value))" }.joined(separator: "&")
        let input = url.absoluteString + params + configuration.apiKey
        let sign = Insecure.MD5.hash(data: Data(input.utf8)).map { String(format: "%02x", $0) }.joined()
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "timestamp", value: timestamp), URLQueryItem(name: "nonce", value: nonce), URLQueryItem(name: "sign", value: sign)]
        guard let signedURL = components.url else { throw ConfigAPIError(message: "Unable to construct the API URL.") }
        var request = URLRequest(url: signedURL)
        request.httpMethod = method
        if method == "POST" {
            request.httpBody = fields.sorted { $0.key < $1.key }.map { "\(formEncode($0.key))=\(formEncode($0.value))" }.joined(separator: "&").data(using: .utf8)
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        }
        for (name, value) in configuration.headers { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue(configuration.appID, forHTTPHeaderField: "X-App-ID")
        request.setValue(configuration.apiKey, forHTTPHeaderField: "X-API-Key")
        return request
    }

    public func get(path: String) async throws -> Data {
        try await send(path: path, method: "GET", fields: [:])
    }

    public func postForm(path: String, fields: [String: String]) async throws -> Data {
        try await send(path: path, method: "POST", fields: fields)
    }

    private func send(path: String, method: String, fields: [String: String]) async throws -> Data {
        let timestamp = String(Int(Date().timeIntervalSince1970))
        let nonce = UUID().uuidString.replacingOccurrences(of: "-", with: "") + timestamp
        let request = try makeRequest(path: path, timestamp: timestamp, nonce: nonce, method: method, fields: fields)
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ConfigAPIError(message: "Invalid server response.") }
        guard (200..<300).contains(http.statusCode) else { throw ConfigAPIError(message: "Server returned HTTP \(http.statusCode).") }
        return decodeResponse(data)
    }

    /// Keep the original response if decryption fails, so JSON decoding reports the error.
    public func decodeResponse(_ data: Data) -> Data {
        guard let text = String(data: data, encoding: .utf8),
              text.range(of: "^[A-Za-z0-9+/]*={0,2}$", options: .regularExpression) != nil,
              let encrypted = Data(base64Encoded: text) else { return data }
        let key = Data(String(configuration.apiKey.prefix(16)).utf8)
        guard key.count == kCCKeySizeAES128 else { return data }
        var output = Data(count: encrypted.count + kCCBlockSizeAES128)
        let capacity = output.count
        var moved = 0
        let status = output.withUnsafeMutableBytes { out in
            encrypted.withUnsafeBytes { input in
                key.withUnsafeBytes { keyBytes in
                    CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionECBMode | kCCOptionPKCS7Padding), keyBytes.baseAddress, key.count, nil, input.baseAddress, encrypted.count, out.baseAddress, capacity, &moved)
                }
            }
        }
        guard status == kCCSuccess else { return data }
        output.removeSubrange(moved..<output.count)
        return output
    }
}
