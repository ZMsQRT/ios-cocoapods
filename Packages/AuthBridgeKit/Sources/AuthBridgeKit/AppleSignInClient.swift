import AuthenticationServices
import CryptoKit
import Foundation
import UIKit

public struct AppleCredential: Sendable {
    public let userID: String
    public let identityToken: String
    public let displayName: String?
    public let email: String?

    public init(userID: String, identityToken: String, displayName: String? = nil, email: String? = nil) {
        self.userID = userID
        self.identityToken = identityToken
        self.displayName = displayName
        self.email = email
    }
}

public enum AppleAuthorization {
    public static func makeController(nonce: String? = nil) -> ASAuthorizationController {
        let request = ASAuthorizationAppleIDProvider().createRequest()
        request.requestedScopes = [.fullName, .email]
        if let nonce {
            request.nonce = SHA256.hash(data: Data(nonce.utf8)).map { String(format: "%02x", $0) }.joined()
        }
        return ASAuthorizationController(authorizationRequests: [request])
    }

    public static func identityToken(from credential: ASAuthorizationAppleIDCredential) -> String? {
        guard let data = credential.identityToken, let token = String(data: data, encoding: .utf8),
              !token.isEmpty else { return nil }
        return token
    }

    public static func credential(from authorization: ASAuthorizationAppleIDCredential,
                           pendingProfile: ApplePendingProfileStore) -> AppleCredential? {
        let userID = authorization.user
        guard !userID.isEmpty else { return nil }
        let displayName = authorization.fullName.map {
            PersonNameComponentsFormatter.localizedString(from: $0, style: .default)
        }.flatMap { $0.isEmpty ? nil : $0 }
        // Apple may only return these values on the first attempt, even when the token is unusable.
        let profile = pendingProfile.merge(userID: userID, displayName: displayName, email: authorization.email)
        guard let token = identityToken(from: authorization) else { return nil }
        return AppleCredential(userID: userID, identityToken: token,
                                       displayName: profile.displayName, email: profile.email)
    }

    public static func isUserCancellation(_ error: Error) -> Bool {
        (error as? ASAuthorizationError)?.code == .canceled
    }
}

public enum AppleSignInError: LocalizedError, Equatable {
    case cancelled
    case requestInProgress
    case presentationUnavailable
    case invalidCredential

    public var errorDescription: String? {
        switch self {
        case .cancelled: "Apple sign-in was cancelled."
        case .requestInProgress: "An Apple sign-in request is already in progress."
        case .presentationUnavailable: "Apple sign-in could not be presented."
        case .invalidCredential: "Apple did not return a valid identity token."
        }
    }
}

/// Presents Apple authorization and returns the credential for the completed request.
@MainActor
public final class AppleSignInClient: NSObject {
    public static let credentialRevokedNotification = ASAuthorizationAppleIDProvider.credentialRevokedNotification

    private var authorizationController: ASAuthorizationController?
    private var presentationWindow: UIWindow?
    private var continuation: CheckedContinuation<AppleCredential, Error>?
    private var requestID: UUID?
    private let pendingProfile: ApplePendingProfileStore
    private let windowProvider: @MainActor () -> UIWindow?
    private let startAuthorization: @MainActor (ASAuthorizationController) -> Void
    private let cancelAuthorization: @MainActor (ASAuthorizationController) -> Void

    public init(
        pendingProfile: ApplePendingProfileStore,
        windowProvider: @escaping @MainActor () -> UIWindow? = { AppleSignInClient.foregroundKeyWindow() },
        startAuthorization: @escaping @MainActor (ASAuthorizationController) -> Void = { $0.performRequests() },
        cancelAuthorization: @escaping @MainActor (ASAuthorizationController) -> Void = { $0.cancel() }
    ) {
        self.pendingProfile = pendingProfile
        self.windowProvider = windowProvider
        self.startAuthorization = startAuthorization
        self.cancelAuthorization = cancelAuthorization
        super.init()
    }

    public func signIn() async throws -> AppleCredential {
        try Task.checkCancellation()
        guard continuation == nil else { throw AppleSignInError.requestInProgress }
        guard let window = windowProvider() else {
            throw AppleSignInError.presentationUnavailable
        }
        return try await signIn(from: window)
    }

    /// Native and shared screens use one authorization controller and cancellation path.
    public func signIn(from window: UIWindow, nonce: String? = nil) async throws -> AppleCredential {
        try Task.checkCancellation()
        guard continuation == nil else { throw AppleSignInError.requestInProgress }

        let id = UUID()
        let credential: AppleCredential = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                self.continuation = continuation
                requestID = id
                presentationWindow = window

                let controller = AppleAuthorization.makeController(nonce: nonce)
                authorizationController = controller
                controller.delegate = self
                controller.presentationContextProvider = self
                startAuthorization(controller)
            }
        } onCancel: {
            // 取消回调不保证位于主线程；代次避免旧任务取消新请求。
            Task { @MainActor [weak self] in self?.cancelRequest(id) }
        }
        try Task.checkCancellation()
        return credential
    }

    public func acknowledgeProfile(userID: String, displayName: String?, email: String?) {
        pendingProfile.remove(userID: userID, displayName: displayName, email: email)
    }

    public func credentialState(forUserID userID: String) async throws -> ASAuthorizationAppleIDProvider.CredentialState {
        try await ASAuthorizationAppleIDProvider().credentialState(forUserID: userID)
    }

    private func cancelRequest(_ id: UUID) {
        guard requestID == id else { return }
        let controller = authorizationController
        // 先清理并恢复 continuation；即使取消触发同步回调也不会重复恢复。
        finish(.failure(CancellationError()))
        if let controller { cancelAuthorization(controller) }
    }

    private func finish(_ result: Result<AppleCredential, Error>) {
        let continuation = self.continuation
        self.continuation = nil
        requestID = nil
        authorizationController = nil
        presentationWindow = nil
        continuation?.resume(with: result)
    }

    public static func foregroundKeyWindow() -> UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }?
            .windows
            .first(where: \.isKeyWindow)
    }
}

extension AppleSignInClient: ASAuthorizationControllerDelegate {
    public func authorizationController(
        controller: ASAuthorizationController,
        didCompleteWithAuthorization authorization: ASAuthorization
    ) {
        guard authorizationController === controller else { return }
        guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
              let parsed = AppleAuthorization.credential(from: credential, pendingProfile: pendingProfile) else {
            finish(.failure(AppleSignInError.invalidCredential))
            return
        }
        finish(.success(parsed))
    }

    public func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: Error) {
        guard authorizationController === controller else { return }
        if AppleAuthorization.isUserCancellation(error) {
            finish(.failure(AppleSignInError.cancelled))
        } else {
            finish(.failure(error))
        }
    }
}

extension AppleSignInClient: ASAuthorizationControllerPresentationContextProviding {
    public func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
        presentationWindow ?? UIWindow()
    }
}
