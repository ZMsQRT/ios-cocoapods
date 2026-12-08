import Foundation
import UIKit
import ZegoExpressEngine

/// A single-room RTC client using the process-wide ZEGO engine.
///
/// Use this client as the sole engine owner in the host process. Do not create
/// or destroy the ZEGO engine directly while a client is using it.
@MainActor
public final class ZegoMediaClient {
    public enum Scenario: Sendable {
        case videoCall
        case voiceCall
        case broadcast

        fileprivate var sdkValue: ZegoScenario {
            switch self {
            case .videoCall: .standardVideoCall
            case .voiceCall: .standardVoiceCall
            case .broadcast: .broadcast
            }
        }
    }

    public enum ContentMode: Sendable {
        case aspectFit
        case aspectFill

        @MainActor fileprivate func canvas(for view: UIView) -> ZegoCanvas {
            let canvas = ZegoCanvas(view: view)
            switch self {
            case .aspectFit: canvas.viewMode = .aspectFit
            case .aspectFill: canvas.viewMode = .aspectFill
            }
            return canvas
        }
    }

    public enum CameraPosition: Sendable {
        case front
        case back
    }

    public struct RemoteStream: Sendable, Equatable {
        public let streamID: String
        public let publisherUserID: String
    }

    public enum PlaybackState: Sendable, Equatable {
        case stopped
        case requesting
        case playing
        case unknown(UInt)
    }

    public enum PublicationState: Sendable, Equatable {
        case stopped
        case requesting
        case publishing
        case unknown(UInt)
    }

    public enum Event: Sendable, Equatable {
        case streamsAdded(roomID: String, streams: [RemoteStream])
        case streamsRemoved(roomID: String, streams: [RemoteStream])
        case roomTokenWillExpire(roomID: String, remainingSeconds: Int)
        case playbackStateChanged(streamID: String, state: PlaybackState, errorCode: Int)
        /// The provider has received video data. An attached view may still be rendering its first frame.
        case firstVideoFrameReceived(streamID: String)
        case publicationStateChanged(streamID: String, state: PublicationState, errorCode: Int)
    }

    public enum MediaError: LocalizedError, Sendable, Equatable {
        case invalidConfiguration
        case invalidRoomID
        case invalidUserID
        case missingRoomToken
        case invalidStreamID
        case engineInUse
        case transitionInProgress
        case anotherRoomIsActive
        case roomLoginFailed(code: Int)
        case roomLoginTimedOut
        case roomNotJoined
        case anotherStreamIsPublishing
        case streamNotPublishing
        case closed

        public var errorDescription: String? {
            switch self {
            case .invalidConfiguration: "A ZEGO app ID and positive login timeout are required."
            case .invalidRoomID: "A ZEGO room ID is required."
            case .invalidUserID: "A ZEGO user ID is required."
            case .missingRoomToken: "A ZEGO room token is required."
            case .invalidStreamID: "A ZEGO stream ID is required."
            case .engineInUse: "Another client owns the ZEGO engine."
            case .transitionInProgress: "A ZEGO room transition is already in progress."
            case .anotherRoomIsActive: "Leave the current ZEGO room before joining another."
            case .roomLoginFailed(let code): "ZEGO room login failed (\(code))."
            case .roomLoginTimedOut: "ZEGO room login timed out."
            case .roomNotJoined: "Join a ZEGO room before using its media."
            case .anotherStreamIsPublishing: "Stop publishing the current ZEGO stream before starting another."
            case .streamNotPublishing: "Start publishing before adjusting capture devices."
            case .closed: "This ZEGO media client is closed."
            }
        }
    }

    private struct RoomRequest {
        let id = UUID()
        let roomID: String
        let userID: String
    }

    private enum Phase {
        case idle
        case joining(RoomRequest)
        case joined(RoomRequest)
        case leaving(Task<Void, Never>)

        var request: RoomRequest? {
            switch self {
            case .joining(let request), .joined(let request): request
            case .idle, .leaving: nil
            }
        }
    }

    private enum EngineLease {
        case owned(UUID)
        case destroying
    }

    private static var engineLease: EngineLease?
    private let ownerID = UUID()
    private let appID: UInt32
    private let scenario: Scenario
    private let loginTimeout: Duration
    private var phase: Phase = .idle
    private var isClosed = false
    private var engine: ZegoExpressEngine?
    private var engineEvents: ZegoMediaEventRelay?
    private var loginContinuation: CheckedContinuation<Void, Error>?
    private var timeoutTask: Task<Void, Never>?
    private var pendingRoomEvents: [Event] = []
    private var remoteStreams: Set<String> = []
    private var publishingStreamID: String?
    private var previewCanvas: ZegoCanvas?

    /// Install before joining to receive existing streams. Events are delivered
    /// on the main actor after the room is ready and before or after join returns.
    public var onEvent: (@MainActor (Event) -> Void)?

    public init(appID: UInt32, scenario: Scenario = .videoCall, loginTimeout: Duration = .seconds(15)) {
        self.appID = appID
        self.scenario = scenario
        self.loginTimeout = loginTimeout
    }

    deinit {
        let ownerID = ownerID
        Task { @MainActor in await ZegoMediaClient.destroyEngine(for: ownerID) }
    }

    public var currentRoomID: String? {
        guard case .joined(let request) = phase else { return nil }
        return request.roomID
    }

    /// With a joined room and the same user ID, this is idempotent. Use
    /// `renewToken(_:)` when the host refreshes the token for that room.
    public func joinRoom(
        roomID: String, userID: String, userName: String? = nil, token: String
    ) async throws {
        try Task.checkCancellation()
        guard !isClosed else { throw MediaError.closed }
        guard appID != 0, loginTimeout > .zero else { throw MediaError.invalidConfiguration }
        guard Self.hasContent(roomID) else { throw MediaError.invalidRoomID }
        guard Self.hasContent(userID) else { throw MediaError.invalidUserID }
        guard Self.hasContent(token) else { throw MediaError.missingRoomToken }
        switch phase {
        case .idle: break
        case .joining, .leaving: throw MediaError.transitionInProgress
        case .joined(let request):
            guard request.roomID == roomID, request.userID == userID else { throw MediaError.anotherRoomIsActive }
            return
        }
        guard Self.engineLease == nil else { throw MediaError.engineInUse }

        // Reserve ownership before creation so a second client cannot get the
        // same vendor singleton with a different configuration.
        Self.engineLease = .owned(ownerID)
        ZegoExpressEngine.setRoomMode(.singleRoom)
        let profile = ZegoEngineProfile()
        profile.appID = appID
        profile.scenario = scenario.sdkValue
        let request = RoomRequest(roomID: roomID, userID: userID)
        let requestID = request.id
        let events = ZegoMediaEventRelay { [weak self] event in
            self?.receive(event, for: requestID)
        }
        engineEvents = events
        let engine = ZegoExpressEngine.createEngine(with: profile, eventHandler: events)
        self.engine = engine
        phase = .joining(request)

        let user = ZegoUser(userID: userID, userName: userName.flatMap { Self.hasContent($0) ? $0 : nil } ?? userID)
        let config = ZegoRoomConfig.default()
        config.token = token
        do {
            try await waitForLogin(request, engine: engine, user: user, config: config)
            try Task.checkCancellation()
            guard case .joining(let active) = phase, active.id == request.id else { throw CancellationError() }
            phase = .joined(active)
            let bufferedEvents = pendingRoomEvents
            pendingRoomEvents.removeAll()
            for event in bufferedEvents { onEvent?(event) }
        } catch {
            // A late result must never clean up a newer room.
            if phase.request?.id == request.id { await leaveRoom() }
            throw error
        }
    }

    /// Stops local and remote media, leaves any room and waits for vendor
    /// cleanup before another client can acquire the engine.
    public func leaveRoom() async {
        switch phase {
        case .idle: return
        case .leaving(let cleanup): await cleanup.value
        case .joining, .joined:
            stopPublishing()
            for streamID in remoteStreams { engine?.stopPlayingStream(streamID) }
            remoteStreams.removeAll()
            pendingRoomEvents.removeAll()
            engineEvents = nil
            engine = nil

            // The SDK also logs out when it destroys the engine. Destroying the
            // engine prevents a late login from reaching the next room.
            let cleanup = Task { @MainActor [weak self, ownerID] in
                await ZegoMediaClient.destroyEngine(for: ownerID)
                self?.phase = .idle
            }
            phase = .leaving(cleanup)
            completePendingLogin(.failure(CancellationError()))
            await cleanup.value
        }
    }

    /// Leaves the room and prevents any future joins on this instance.
    public func close() async {
        isClosed = true
        await leaveRoom()
    }

    public func renewToken(_ token: String) throws {
        guard Self.hasContent(token) else { throw MediaError.missingRoomToken }
        let engine = try joinedEngine()
        guard let roomID = currentRoomID else { throw MediaError.roomNotJoined }
        engine.renewToken(token, roomID: roomID)
    }

    /// Pass nil for audio-only playback. Starting an existing stream with a
    /// different view moves its canvas without stopping playback.
    public func startRemoteStream(
        _ streamID: String, in view: UIView? = nil, contentMode: ContentMode = .aspectFill
    ) throws {
        guard Self.hasContent(streamID) else { throw MediaError.invalidStreamID }
        let engine = try joinedEngine()
        engine.startPlayingStream(streamID, canvas: view.map { contentMode.canvas(for: $0) })
        remoteStreams.insert(streamID)
    }

    public func stopRemoteStream(_ streamID: String) {
        guard remoteStreams.remove(streamID) != nil else { return }
        engine?.stopPlayingStream(streamID)
    }

    /// The host is responsible for requesting microphone or camera permission
    /// for the devices it enables. Pass cameraEnabled false for voice calls.
    public func startPublishing(
        _ streamID: String, microphoneEnabled: Bool = true, cameraEnabled: Bool = true, preview: UIView? = nil
    ) throws {
        guard Self.hasContent(streamID) else { throw MediaError.invalidStreamID }
        let engine = try joinedEngine()
        if let active = publishingStreamID, active != streamID { throw MediaError.anotherStreamIsPublishing }

        if previewCanvas != nil { engine.stopPreview() }
        previewCanvas = preview.map { ContentMode.aspectFill.canvas(for: $0) }
        applyMicrophone(microphoneEnabled, to: engine)
        engine.enableCamera(cameraEnabled)
        if cameraEnabled, let previewCanvas { engine.startPreview(previewCanvas) }
        if publishingStreamID == nil { engine.startPublishingStream(streamID) }
        publishingStreamID = streamID
    }

    public func stopPublishing() {
        guard publishingStreamID != nil, let engine else { return }
        if previewCanvas != nil { engine.stopPreview() }
        engine.stopPublishingStream()
        applyMicrophone(false, to: engine)
        engine.enableCamera(false)
        previewCanvas = nil
        publishingStreamID = nil
    }

    public func setMicrophoneEnabled(_ enabled: Bool) throws {
        let engine = try joinedEngine()
        guard publishingStreamID != nil else { throw MediaError.streamNotPublishing }
        applyMicrophone(enabled, to: engine)
    }

    public func setCameraEnabled(_ enabled: Bool) throws {
        let engine = try joinedEngine()
        guard publishingStreamID != nil else { throw MediaError.streamNotPublishing }
        engine.enableCamera(enabled)
        if let previewCanvas {
            if enabled { engine.startPreview(previewCanvas) }
            else { engine.stopPreview() }
        }
    }

    public func setCameraPosition(_ position: CameraPosition) throws {
        let engine = try joinedEngine()
        switch position {
        case .front: engine.useFrontCamera(true)
        case .back: engine.useFrontCamera(false)
        }
    }

    private func applyMicrophone(_ enabled: Bool, to engine: ZegoExpressEngine) {
        if enabled {
            engine.enableAudioCaptureDevice(true)
            engine.muteMicrophone(false)
        } else {
            engine.muteMicrophone(true)
            engine.enableAudioCaptureDevice(false)
        }
    }

    private func joinedEngine() throws -> ZegoExpressEngine {
        guard !isClosed else { throw MediaError.closed }
        guard case .joined = phase, let engine else { throw MediaError.roomNotJoined }
        return engine
    }

    private func receive(_ event: Event, for requestID: UUID) {
        guard !isClosed, let request = phase.request, request.id == requestID else { return }
        switch event {
        case .streamsAdded(let roomID, _), .streamsRemoved(let roomID, _), .roomTokenWillExpire(let roomID, _):
            guard roomID == request.roomID else { return }
        case .playbackStateChanged(let streamID, _, _), .firstVideoFrameReceived(let streamID):
            guard remoteStreams.contains(streamID) else { return }
        case .publicationStateChanged(let streamID, _, _):
            guard publishingStreamID == streamID else { return }
        }
        if case .joining = phase {
            pendingRoomEvents.append(event)
        } else {
            onEvent?(event)
        }
    }

    private func waitForLogin(
        _ request: RoomRequest, engine: ZegoExpressEngine, user: ZegoUser, config: ZegoRoomConfig
    ) async throws {
        let requestID = request.id
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                guard !Task.isCancelled, phase.request?.id == requestID else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                loginContinuation = continuation
                timeoutTask = Task { @MainActor [weak self, loginTimeout] in
                    do { try await Task.sleep(for: loginTimeout) }
                    catch { return }
                    self?.finishLogin(requestID, result: .failure(MediaError.roomLoginTimedOut))
                }
                engine.loginRoom(request.roomID, user: user, config: config) { [weak self] code, _ in
                    Task { @MainActor [weak self] in
                        let result: Result<Void, Error> = code == 0
                            ? .success(())
                            : .failure(MediaError.roomLoginFailed(code: Int(code)))
                        self?.finishLogin(requestID, result: result)
                    }
                }
            }
        } onCancel: { [weak self] in
            Task { @MainActor [weak self] in
                self?.finishLogin(requestID, result: .failure(CancellationError()))
            }
        }
    }

    private func finishLogin(_ requestID: UUID, result: Result<Void, Error>) {
        guard case .joining(let request) = phase, request.id == requestID,
              loginContinuation != nil else { return }
        completePendingLogin(result)
    }

    private func completePendingLogin(_ result: Result<Void, Error>) {
        let pending = loginContinuation
        loginContinuation = nil
        timeoutTask?.cancel()
        timeoutTask = nil
        pending?.resume(with: result)
    }

    private static func destroyEngine(for ownerID: UUID) async {
        guard case .owned(let activeOwner)? = engineLease, activeOwner == ownerID else { return }
        engineLease = .destroying
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            ZegoExpressEngine.destroy { continuation.resume() }
        }
        engineLease = nil
    }

    private static func hasContent(_ value: String) -> Bool {
        !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

private final class ZegoMediaEventRelay: NSObject, ZegoEventHandler {
    private let forward: @MainActor @Sendable (ZegoMediaClient.Event) -> Void

    init(forward: @escaping @MainActor @Sendable (ZegoMediaClient.Event) -> Void) {
        self.forward = forward
    }

    func onRoomStreamUpdate(
        _ updateType: ZegoUpdateType, streamList: [ZegoStream], extendedData: [AnyHashable: Any]?, roomID: String
    ) {
        let streams = streamList.map {
            ZegoMediaClient.RemoteStream(streamID: $0.streamID, publisherUserID: $0.user.userID)
        }
        switch updateType {
        case .add: send(.streamsAdded(roomID: roomID, streams: streams))
        case .delete: send(.streamsRemoved(roomID: roomID, streams: streams))
        @unknown default: break
        }
    }

    func onRoomTokenWillExpire(_ remainTimeInSecond: Int32, roomID: String) {
        send(.roomTokenWillExpire(roomID: roomID, remainingSeconds: Int(remainTimeInSecond)))
    }

    func onPlayerStateUpdate(
        _ state: ZegoPlayerState, errorCode: Int32, extendedData: [AnyHashable: Any]?, streamID: String
    ) {
        let playback: ZegoMediaClient.PlaybackState = switch state {
        case .noPlay: .stopped
        case .playRequesting: .requesting
        case .playing: .playing
        @unknown default: .unknown(state.rawValue)
        }
        send(.playbackStateChanged(streamID: streamID, state: playback, errorCode: Int(errorCode)))
    }

    func onPlayerRecvVideoFirstFrame(_ streamID: String) {
        send(.firstVideoFrameReceived(streamID: streamID))
    }

    func onPublisherStateUpdate(
        _ state: ZegoPublisherState, errorCode: Int32, extendedData: [AnyHashable: Any]?, streamID: String
    ) {
        let publication: ZegoMediaClient.PublicationState = switch state {
        case .noPublish: .stopped
        case .publishRequesting: .requesting
        case .publishing: .publishing
        @unknown default: .unknown(state.rawValue)
        }
        send(.publicationStateChanged(streamID: streamID, state: publication, errorCode: Int(errorCode)))
    }

    private func send(_ event: ZegoMediaClient.Event) {
        // Snapshot SDK values before crossing threads and preserve enqueue order.
        DispatchQueue.main.async { [forward] in forward(event) }
    }
}
