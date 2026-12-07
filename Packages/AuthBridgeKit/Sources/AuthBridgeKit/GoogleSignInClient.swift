import GoogleSignIn
import UIKit

@MainActor
public enum GoogleSignInClient {
    public struct Configuration: Sendable {
        public let clientID: String
        public let serverClientID: String?
        public let firebaseAPIKey: String

        public init(clientID: String?, serverClientID: String?, callbackSchemes: [String],
             firebase: OAuthFirebaseConfiguration?) throws {
            guard let clientID = Self.configuredValue(clientID) ?? Self.configuredValue(firebase?.googleClientID) else {
                throw GoogleSignInError.sdkUnavailable("GoogleSignIn client ID")
            }
            // The SDK throws an Objective-C exception if the callback scheme is missing.
            let callback = clientID.split(separator: ".").reversed().joined(separator: ".")
            guard callbackSchemes.contains(where: { $0.caseInsensitiveCompare(callback) == .orderedSame }) else {
                throw GoogleSignInError.sdkUnavailable("GoogleSignIn callback URL scheme")
            }
            guard let key = Self.configuredValue(firebase?.apiKey),
                  Self.configuredValue(firebase?.projectID) != nil else {
                throw GoogleSignInError.invalidConfiguration
            }
            self.clientID = clientID
            self.serverClientID = Self.configuredValue(serverClientID) ?? Self.configuredValue(firebase?.googleServerClientID)
            self.firebaseAPIKey = key
        }

        private static func configuredValue(_ rawValue: String?) -> String? {
            guard let value = rawValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !value.isEmpty, !value.hasPrefix("$(") else { return nil }
            return value
        }
    }

    public static func authorize(from window: UIWindow?, configuration: Configuration) async throws -> GoogleUserCredential {
        try Task.checkCancellation()
        guard var presenter = window?.rootViewController else {
            throw GoogleSignInError.invalidResponse("Google sign-in needs a presenting view controller.")
        }
        while let presented = presenter.presentedViewController { presenter = presented }
        GIDSignIn.sharedInstance.configuration = GIDConfiguration(
            clientID: configuration.clientID, serverClientID: configuration.serverClientID
        )

        // `GIDGoogleUser` 不是 Sendable；在回调（主队列）里就地取出值字段，
        // 只把 Sendable 的凭据跨过 continuation 边界。
        let credential: GoogleUserCredential = try await withCheckedThrowingContinuation { continuation in
            GIDSignIn.sharedInstance.signIn(withPresenting: presenter) { result, error in
                if let error {
                    if Self.isUserCancellation(error) {
                        continuation.resume(throwing: GoogleSignInError.cancelled)
                    } else {
                        continuation.resume(throwing: error)
                    }
                    return
                }
                guard let user = result?.user,
                      let idToken = user.idToken?.tokenString,
                      !idToken.isEmpty else {
                    continuation.resume(throwing: GoogleSignInError.invalidResponse("Google ID token is missing."))
                    return
                }
                continuation.resume(returning: GoogleUserCredential(
                    userID: user.userID ?? "",
                    idToken: idToken,
                    displayName: user.profile?.name,
                    phoneNumber: nil,
                    photoURL: user.profile?.imageURL(withDimension: 200)?.absoluteString,
                    email: user.profile?.email
                ))
            }
        }

        try Task.checkCancellation()
        return try await firebaseCredential(from: credential, using: .init(apiKey: configuration.firebaseAPIKey))
    }

    public static func firebaseCredential(
        from credential: GoogleUserCredential,
        using client: FirebaseIdentityProviderClient
    ) async throws -> GoogleUserCredential {
        try Task.checkCancellation()
        // The backend verifies Firebase tokens. Google's OAuth token has a
        // different issuer and signing-key set, so it cannot be forwarded as-is.
        let user = try await client.signIn(googleToken: credential.idToken)
        try Task.checkCancellation()
        return GoogleUserCredential(
            userID: user.userID, idToken: user.idToken,
            displayName: user.displayName ?? credential.displayName,
            phoneNumber: user.phoneNumber ?? credential.phoneNumber,
            photoURL: user.photoURL ?? credential.photoURL,
            email: user.email ?? credential.email
        )
    }

    public static func signOut() {
        GIDSignIn.sharedInstance.signOut()
    }

    /// 将 OAuth 回调交给 Google SDK；未处理的 URL 继续交给应用深链处理。
    public static func handle(_ url: URL) -> Bool {
        GIDSignIn.sharedInstance.handle(url)
    }

    public nonisolated static func isUserCancellation(_ error: Error) -> Bool {
        let error = error as NSError
        // GoogleSignIn's public GIDSignIn.h defines kGIDSignInErrorCodeCanceled as -5.
        return error.domain == "com.google.GIDSignIn" && error.code == -5
    }
}
