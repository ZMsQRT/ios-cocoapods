import Foundation

/// Exchanges provider credentials for a Firebase ID token and its matching Firebase UID.
public struct FirebaseIdentityProviderClient: Sendable {
    public struct User: Sendable {
        public let idToken: String
        public let userID: String
        public let displayName: String?
        public let email: String?
        public let phoneNumber: String?
        public let photoURL: String?

        public init(idToken: String, userID: String, displayName: String? = nil, email: String? = nil,
                    phoneNumber: String? = nil, photoURL: String? = nil) {
            self.idToken = idToken
            self.userID = userID
            self.displayName = displayName
            self.email = email
            self.phoneNumber = phoneNumber
            self.photoURL = photoURL
        }
    }

    public enum ExchangeError: LocalizedError, Equatable {
        case invalidConfiguration, invalidResponse
        case rejected(String)

        public var errorDescription: String? {
            switch self {
            case .invalidConfiguration: "Firebase sign-in is not configured."
            case .invalidResponse: "Firebase sign-in returned an invalid response."
            case .rejected(let code): "Firebase sign-in failed (\(code))."
            }
        }
    }
    public let apiKey: String
    public var session: URLSession
    public var bundleIdentifier: String?

    public init(apiKey: String, session: URLSession = .shared, bundleIdentifier: String? = Bundle.main.bundleIdentifier) {
        self.apiKey = apiKey
        self.session = session
        self.bundleIdentifier = bundleIdentifier
    }

    public func makeRequest(appleToken: String, nonce: String) throws -> URLRequest {
        guard !nonce.isEmpty else { throw ExchangeError.invalidConfiguration }
        return try makeRequest(token: appleToken, provider: "apple.com", nonce: nonce)
    }

    public func makeRequest(googleToken: String) throws -> URLRequest {
        try makeRequest(token: googleToken, provider: "google.com")
    }

    private func makeRequest(token: String, provider: String, nonce: String? = nil) throws -> URLRequest {
        guard !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ExchangeError.invalidConfiguration }
        var endpoint = URLComponents(string: "https://identitytoolkit.googleapis.com/v1/accounts:signInWithIdp")!
        endpoint.queryItems = [URLQueryItem(name: "key", value: apiKey)]
        var credential = URLComponents()
        credential.queryItems = [
            URLQueryItem(name: "id_token", value: token),
            URLQueryItem(name: "providerId", value: provider)
        ]
        if let nonce { credential.queryItems?.append(URLQueryItem(name: "nonce", value: nonce)) }
        guard let url = endpoint.url, let postBody = credential.percentEncodedQuery else { throw ExchangeError.invalidConfiguration }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let bundleIdentifier {
            request.setValue(bundleIdentifier, forHTTPHeaderField: "X-Ios-Bundle-Identifier")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "requestUri": "http://localhost", "postBody": postBody,
            "returnSecureToken": true, "returnIdpCredential": false
        ])
        return request
    }

    public func signIn(appleToken: String, nonce: String) async throws -> User {
        try await exchange(makeRequest(appleToken: appleToken, nonce: nonce))
    }

    public func signIn(googleToken: String) async throws -> User {
        try await exchange(makeRequest(googleToken: googleToken))
    }

    private func exchange(_ request: URLRequest) async throws -> User {
        try Task.checkCancellation()
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw ExchangeError.invalidResponse }
        return try parseResponse(data, statusCode: http.statusCode)
    }

    public func parseResponse(_ data: Data, statusCode: Int) throws -> User {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw ExchangeError.invalidResponse }
        guard (200..<300).contains(statusCode) else {
            // Provider messages can contain credentials. Keep only a bounded error code.
            if let error = object["error"] as? [String: Any], let message = error["message"] as? String,
               let code = message.split(separator: ":", maxSplits: 1).first.map(String.init),
               code.range(of: "^[A-Z][A-Z0-9_]{0,79}$", options: .regularExpression) != nil {
                throw ExchangeError.rejected(code)
            }
            throw ExchangeError.invalidResponse
        }
        guard object["error"] == nil,
              object["needConfirmation"] as? Bool != true,
              let idToken = object["idToken"] as? String, !idToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let userID = object["localId"] as? String, !userID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ExchangeError.invalidResponse }
        return User(idToken: idToken, userID: userID, displayName: object["displayName"] as? String,
                    email: object["email"] as? String, phoneNumber: object["phoneNumber"] as? String,
                    photoURL: object["photoUrl"] as? String)
    }

    /// Reads unverified claims for debugging only. This never authorizes a user or replaces server verification.
    /// Only known issuer formats and project/client identifiers may appear in the output.
    public static func tokenDiagnostics(_ token: String, expectedProjectID: String) -> String {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[1].utf8.count <= 16_384 else { return "unverified claims unavailable" }
        var payload = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        payload += String(repeating: "=", count: (4 - payload.count % 4) % 4)
        guard let data = Data(base64Encoded: payload),
              let claims = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return "unverified claims unavailable"
        }
        func matches(_ value: String, _ pattern: String) -> Bool {
            guard let range = value.range(of: pattern, options: .regularExpression) else { return false }
            return range.lowerBound == value.startIndex && range.upperBound == value.endIndex
        }
        func identifier(_ value: String) -> String {
            let isProject = matches(value, "^[A-Za-z][A-Za-z0-9-]{3,62}$")
            let isOAuthClient = value.utf8.count <= 180 &&
                matches(value, "^[0-9]+-[A-Za-z0-9-]+[.]apps[.]googleusercontent[.]com$")
            return isProject || isOAuthClient ? value : "<redacted>"
        }
        let issuer = claims["iss"] as? String ?? ""
        let audience = claims["aud"] as? String ?? ""
        let knownIssuer = ["https://accounts.google.com", "accounts.google.com", "https://appleid.apple.com"].contains(issuer) ||
            matches(issuer, "^https://securetoken[.]google[.]com/[A-Za-z0-9-]{1,64}/?$")
        let issuerMatches = !expectedProjectID.isEmpty && issuer == "https://securetoken.google.com/\(expectedProjectID)"
        let audienceMatches = !expectedProjectID.isEmpty && audience == expectedProjectID
        return "unverified iss=\(knownIssuer ? issuer : "<redacted>"); aud=\(identifier(audience)); " +
            "expectedProject=\(identifier(expectedProjectID)); issuerMatchesProject=\(issuerMatches); audienceMatchesProject=\(audienceMatches)"
    }
}

/// Compatibility for the existing Apple web exchange and its request contract.
public typealias FirebaseAppleSignInClient = FirebaseIdentityProviderClient
