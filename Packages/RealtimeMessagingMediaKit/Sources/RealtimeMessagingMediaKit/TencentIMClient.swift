import Foundation
import ImSDK_Plus

/// Errors independent of Tencent's Objective-C types and diagnostic strings.
public enum TencentIMError: LocalizedError, Sendable, Equatable {
    public enum Operation: String, Sendable, Equatable {
        case login, logout, sendText, joinGroup, leaveGroup, history
    }

    case invalidAppID
    case invalidUserID
    case invalidUserSignature
    case invalidGroupID
    case invalidText
    case invalidHistoryLimit
    case initializationFailed
    case sdkInUse
    case closed
    case authenticationInProgress
    case notAuthenticated
    case signOutRequired
    case sessionChanged
    case credentialsExpired
    case kickedOffline
    case missingMessageID
    case sdk(operation: Operation, code: Int32)

    public var errorDescription: String? {
        switch self {
        case .invalidAppID: "The Tencent IM app ID must be a positive 32-bit integer."
        case .invalidUserID: "A Tencent IM user ID is required."
        case .invalidUserSignature: "A valid Tencent IM user signature is required."
        case .invalidGroupID: "A Tencent IM group ID is required."
        case .invalidText: "Message text must contain between 1 and 12,288 UTF-8 bytes."
        case .invalidHistoryLimit: "The history limit must be a positive 32-bit integer."
        case .initializationFailed: "Tencent IM could not be initialized."
        case .sdkInUse: "The process-wide Tencent IM SDK already has an owner."
        case .closed: "This Tencent IM client has been closed."
        case .authenticationInProgress: "Tencent IM is completing a login or logout."
        case .notAuthenticated: "Sign in to Tencent IM before using this operation."
        case .signOutRequired: "Sign out of Tencent IM before switching accounts."
        case .sessionChanged: "The Tencent IM session changed before the operation completed."
        case .credentialsExpired: "The Tencent IM user signature expired."
        case .kickedOffline: "The Tencent IM session was signed out by the server."
        case .missingMessageID: "Tencent IM did not return a message ID."
        case let .sdk(operation, code): "Tencent IM \(operation.rawValue) failed (\(code))."
        }
    }

    fileprivate static func fromSDK(_ code: Int32, operation: Operation) -> Self {
        switch code {
        case 6014: .notAuthenticated
        case 6206, 70001, 70052: .credentialsExpired
        case 6208: .kickedOffline
        case 70002, 70003, 70005, 70009, 70013, 70014, 70016: .invalidUserSignature
        case 7501, 7502: .authenticationInProgress
        default: .sdk(operation: operation, code: code)
        }
    }
}

/// Owns the process-wide Tencent IM SDK. Use one client per process and call
/// `close()` before creating another. Other SDK integrations must not share it.
@MainActor
public final class TencentIMClient {
    public enum Conversation: Hashable, Sendable {
        case user(String)
        case group(String)

        fileprivate func validate() throws {
            switch self {
            case .user(let id) where id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty:
                throw TencentIMError.invalidUserID
            case .group(let id) where id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty:
                throw TencentIMError.invalidGroupID
            default: break
            }
        }
    }

    public struct Message: Identifiable, Equatable, Sendable {
        public let id: String
        public let conversation: Conversation
        public let senderUserID: String?
        public let text: String
        public let sentAt: Date?
        public let isOutgoing: Bool

        fileprivate init?(_ message: V2TIMMessage) {
            guard let id = message.msgID, !id.isEmpty, let text = message.textElem?.text else { return nil }
            if let groupID = message.groupID, !groupID.isEmpty {
                conversation = .group(groupID)
            } else if let userID = message.userID, !userID.isEmpty {
                conversation = .user(userID)
            } else {
                return nil
            }
            self.id = id
            senderUserID = message.sender
            self.text = text
            sentAt = message.timestamp
            isOutgoing = message.isSelf
        }
    }

    public private(set) var currentUserID: String?

    /// Called on the main actor when a live session is invalidated by the SDK.
    public var onSessionEnded: (@MainActor (TencentIMError) -> Void)?

    private static var activeSDK: SDKLease?
    private let leaseID: UUID
    private let sdk: SDKLease
    private var authenticating = false
    private var pending: [UUID: (TencentIMError) -> Void] = [:]
    private var subscribers: [UUID: AsyncStream<Message>.Continuation] = [:]
    private var loginMessages: [Message] = []

    public init(appID: Int) throws {
        guard let sdkAppID = Int32(exactly: appID), sdkAppID > 0 else { throw TencentIMError.invalidAppID }
        guard Self.activeSDK == nil else { throw TencentIMError.sdkInUse }
        guard let manager = V2TIMManager.sharedInstance() else { throw TencentIMError.initializationFailed }
        let status = manager.getLoginStatus()
        guard status != .STATUS_LOGINED, status != .STATUS_LOGINING else { throw TencentIMError.sdkInUse }
        let config = V2TIMSDKConfig()
        config.logLevel = .LOG_NONE
        guard manager.initSDK(sdkAppID, config: config) else { throw TencentIMError.initializationFailed }
        let sdk = SDKLease(manager: manager)
        self.sdk = sdk
        leaseID = sdk.id
        Self.activeSDK = sdk
    }

    deinit {
        for continuation in subscribers.values { continuation.finish() }
        let id = leaseID
        Task { @MainActor in Self.releaseSDK(id) }
    }

    /// The signature must be supplied by your server. The client does not retain it.
    public func login(userID: String, userSig: String) async throws {
        try Task.checkCancellation()
        try requireOpen()
        try Conversation.user(userID).validate()
        guard !userSig.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw TencentIMError.invalidUserSignature
        }
        guard !authenticating else { throw TencentIMError.authenticationInProgress }
        if let currentUserID {
            guard currentUserID == userID else { throw TencentIMError.signOutRequired }
            return
        }

        authenticating = true
        defer { authenticating = false }
        let listenerID = attachListener()
        do {
            try await perform(.login) { success, failure in
                sdk.manager.login(userID: userID, userSig: userSig, succ: success, fail: failure)
            }
            try requireOpen()
            guard sdk.listener?.id == listenerID else { throw TencentIMError.sessionChanged }
            currentUserID = userID
            for message in loginMessages { publish(message) }
            loginMessages.removeAll()
        } catch {
            sdk.detachListener()
            loginMessages.removeAll()
            throw error
        }
    }

    public func logout() async throws {
        try Task.checkCancellation()
        try requireOpen()
        guard !authenticating else { throw TencentIMError.authenticationInProgress }
        guard let userID = currentUserID else { return }

        authenticating = true
        defer { authenticating = false }
        currentUserID = nil
        sdk.detachListener()
        finishSubscribers()
        cancelPending(with: .sessionChanged)
        do {
            try await perform(.logout) { success, failure in
                sdk.manager.logout(succ: success, fail: failure)
            }
        } catch TencentIMError.notAuthenticated {
            return
        } catch {
            if Self.activeSDK?.id == leaseID, sdk.manager.getLoginUser() == userID {
                currentUserID = userID
                attachListener()
            }
            throw error
        }
    }

    /// Subscribe before login to receive events from the beginning of the session.
    /// Streams end at logout, session invalidation, or close. Each subscriber
    /// has its own buffer and a slow subscriber can miss older messages.
    public func messages(bufferingNewest limit: Int = 256) -> AsyncStream<Message> {
        let subscription = AsyncStream<Message>.makeStream(bufferingPolicy: .bufferingNewest(max(1, limit)))
        guard Self.activeSDK?.id == leaseID else {
            subscription.continuation.finish()
            return subscription.stream
        }
        let id = UUID()
        subscribers[id] = subscription.continuation
        subscription.continuation.onTermination = { [weak self] _ in
            Task { @MainActor in self?.subscribers.removeValue(forKey: id) }
        }
        return subscription.stream
    }

    /// Sends text to a direct or group conversation and returns the SDK message ID.
    public func sendText(_ text: String, to conversation: Conversation) async throws -> String {
        let sessionID = try requireSession()
        try conversation.validate()
        guard !text.isEmpty, text.utf8.count <= 12 * 1024 else { throw TencentIMError.invalidText }

        var messageID: String?
        try await perform(.sendText) { success, failure in
            switch conversation {
            case .user(let userID):
                messageID = sdk.manager.sendC2CTextMessage(text: text, to: userID, succ: success, fail: failure)
            case .group(let groupID):
                messageID = sdk.manager.sendGroupTextMessage(text: text, to: groupID,
                    priority: .PRIORITY_NORMAL, succ: success, fail: failure)
            }
        }
        try requireSession(sessionID)
        guard let messageID, !messageID.isEmpty else { throw TencentIMError.missingMessageID }
        return messageID
    }

    /// Requests membership. The group's Tencent IM policy may require approval.
    public func joinGroup(_ groupID: String) async throws {
        let sessionID = try requireSession()
        try Conversation.group(groupID).validate()
        try await perform(.joinGroup) { success, failure in
            sdk.manager.joinGroup(groupID: groupID, msg: nil, succ: success, fail: failure)
        }
        try requireSession(sessionID)
    }

    public func leaveGroup(_ groupID: String) async throws {
        let sessionID = try requireSession()
        try Conversation.group(groupID).validate()
        try await perform(.leaveGroup) { success, failure in
            sdk.manager.quitGroup(groupID: groupID, succ: success, fail: failure)
        }
        try requireSession(sessionID)
    }

    /// Returns a recent SDK page of text messages in chronological order.
    /// Non-text entries can reduce the count. AVChatRoom history is unavailable.
    public func recentMessages(in conversation: Conversation, limit: Int = 20) async throws -> [Message] {
        let sessionID = try requireSession()
        try conversation.validate()
        guard let count = Int32(exactly: limit), count > 0 else { throw TencentIMError.invalidHistoryLimit }

        let messages: [Message] = try await performResult(.history) { success, failure in
            let received: @Sendable ([V2TIMMessage]?) -> Void = { messages in
                success((messages ?? []).compactMap(Message.init))
            }
            switch conversation {
            case .user(let userID):
                sdk.manager.getC2CHistoryMessageList(userID: userID, count: count, lastMsg: nil, succ: received, fail: failure)
            case .group(let groupID):
                sdk.manager.getGroupHistoryMessageList(groupID: groupID, count: count, lastMsg: nil, succ: received, fail: failure)
            }
        }
        try requireSession(sessionID)
        return messages.sorted { ($0.sentAt ?? .distantPast) < ($1.sentAt ?? .distantPast) }
    }

    /// Stops callbacks, finishes streams, fails pending operations, and releases the SDK.
    public func close() {
        guard Self.activeSDK?.id == leaseID else { return }
        currentUserID = nil
        loginMessages.removeAll()
        onSessionEnded = nil
        finishSubscribers()
        cancelPending(with: .closed)
        Self.releaseSDK(leaseID)
    }

    private static func releaseSDK(_ id: UUID) {
        guard let activeSDK, activeSDK.id == id else { return }
        activeSDK.detachListener()
        activeSDK.manager.unInitSDK()
        Self.activeSDK = nil
    }

    private func requireOpen() throws {
        guard Self.activeSDK?.id == leaseID else { throw TencentIMError.closed }
    }

    @discardableResult
    private func requireSession(_ expectedID: UUID? = nil) throws -> UUID {
        try requireOpen()
        if let expectedID, sdk.listener?.id != expectedID { throw TencentIMError.sessionChanged }
        guard !authenticating else { throw TencentIMError.authenticationInProgress }
        guard currentUserID != nil, let listenerID = sdk.listener?.id else { throw TencentIMError.notAuthenticated }
        return listenerID
    }

    @discardableResult
    private func attachListener() -> UUID {
        sdk.detachListener()
        let listener = SDKListener(onMessage: { [weak self] id, message in
            Task { @MainActor in self?.receive(message, from: id) }
        }, onSessionEnded: { [weak self] id, error in
            Task { @MainActor in self?.endSession(error, from: id) }
        })
        sdk.listener = listener
        sdk.manager.addIMSDKListener(listener: listener)
        sdk.manager.addAdvancedMsgListener(listener: listener)
        return listener.id
    }

    private func receive(_ message: Message, from listenerID: UUID) {
        guard sdk.listener?.id == listenerID else { return }
        if currentUserID != nil {
            publish(message)
        } else if authenticating {
            loginMessages.append(message)
        }
    }

    private func publish(_ message: Message) {
        for continuation in subscribers.values { continuation.yield(message) }
    }

    private func endSession(_ error: TencentIMError, from listenerID: UUID) {
        guard sdk.listener?.id == listenerID else { return }
        let wasSignedIn = currentUserID != nil
        currentUserID = nil
        loginMessages.removeAll()
        sdk.detachListener()
        finishSubscribers()
        cancelPending(with: error)
        if wasSignedIn { onSessionEnded?(error) }
    }

    private func cancelPending(with error: TencentIMError) {
        let requests = pending.values
        pending.removeAll()
        for fail in requests { fail(error) }
    }

    private func finishSubscribers() {
        let streams = subscribers.values
        subscribers.removeAll()
        for continuation in streams { continuation.finish() }
    }

    private typealias Success = @Sendable () -> Void
    private typealias Failure = @Sendable (Int32, String?) -> Void

    private func perform(_ operation: TencentIMError.Operation,
                         start: (_ success: @escaping Success, _ failure: @escaping Failure) -> Void) async throws {
        let _: Void = try await performResult(operation) { success, failure in start({ success(()) }, failure) }
    }

    // Tencent does not expose cancellation handles for these operations. Once
    // submitted, wait for the SDK result or an explicit session/client shutdown.
    private func performResult<Value: Sendable>(_ operation: TencentIMError.Operation,
        start: (_ success: @escaping @Sendable (Value) -> Void, _ failure: @escaping Failure) -> Void
    ) async throws -> Value {
        try Task.checkCancellation()
        try requireOpen()
        return try await withCheckedThrowingContinuation { continuation in
            let id = UUID()
            pending[id] = { continuation.resume(throwing: $0) }
            start({ [weak self] value in
                Task { @MainActor in
                    guard self?.pending.removeValue(forKey: id) != nil else { return }
                    continuation.resume(returning: value)
                }
            }, { [weak self] code, _ in
                let error = TencentIMError.fromSDK(code, operation: operation)
                Task { @MainActor in
                    guard let self, let fail = self.pending.removeValue(forKey: id) else { return }
                    fail(error)
                    if self.currentUserID != nil, let listenerID = self.sdk.listener?.id,
                       [.notAuthenticated, .credentialsExpired, .kickedOffline].contains(error) {
                        self.endSession(error, from: listenerID)
                    }
                }
            })
        }
    }

    @MainActor
    private final class SDKLease {
        let id = UUID()
        let manager: V2TIMManager
        var listener: SDKListener?

        init(manager: V2TIMManager) { self.manager = manager }

        func detachListener() {
            guard let listener else { return }
            self.listener = nil
            manager.removeAdvancedMsgListener(listener: listener)
            manager.removeIMSDKListener(listener: listener)
        }
    }

    private final class SDKListener: NSObject, V2TIMSDKListener, V2TIMAdvancedMsgListener {
        let id = UUID()
        let onMessage: @Sendable (UUID, Message) -> Void
        let onSessionEnded: @Sendable (UUID, TencentIMError) -> Void

        init(onMessage: @escaping @Sendable (UUID, Message) -> Void,
             onSessionEnded: @escaping @Sendable (UUID, TencentIMError) -> Void) {
            self.onMessage = onMessage
            self.onSessionEnded = onSessionEnded
        }

        func onRecvNewMessage(msg: V2TIMMessage) {
            if let message = Message(msg) { onMessage(id, message) }
        }

        func onKickedOffline() { onSessionEnded(id, .kickedOffline) }
        func onUserSigExpired() { onSessionEnded(id, .credentialsExpired) }
    }
}
