import Foundation

public struct OAuthFirebaseConfiguration: Sendable {
    public let apiKey: String
    public let projectID: String
    public let googleClientID: String?
    public let googleServerClientID: String?

    public init(apiKey: String, projectID: String, googleClientID: String? = nil, googleServerClientID: String? = nil) {
        self.apiKey = apiKey
        self.projectID = projectID
        self.googleClientID = googleClientID
        self.googleServerClientID = googleServerClientID
    }
}

public struct GoogleUserCredential: Sendable {
    public let userID: String
    public let idToken: String
    public let displayName: String?
    public let phoneNumber: String?
    public let photoURL: String?
    public let email: String?

    public init(userID: String, idToken: String, displayName: String? = nil, phoneNumber: String? = nil,
                photoURL: String? = nil, email: String? = nil) {
        self.userID = userID
        self.idToken = idToken
        self.displayName = displayName
        self.phoneNumber = phoneNumber
        self.photoURL = photoURL
        self.email = email
    }
}

public enum GoogleSignInError: LocalizedError, Equatable {
    case cancelled
    case sdkUnavailable(String)
    case invalidResponse(String)
    case invalidConfiguration

    public var errorDescription: String? {
        switch self {
        case .cancelled: "Google sign-in was cancelled."
        case .sdkUnavailable(let component): "\(component) is unavailable."
        case .invalidResponse(let message): message
        case .invalidConfiguration: "Firebase sign-in is not configured."
        }
    }
}
