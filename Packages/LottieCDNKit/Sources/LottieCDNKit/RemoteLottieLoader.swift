import Foundation
import Lottie

/// Shares in-flight loads by resolved URL or canonical local path.
@MainActor
public final class RemoteLottieLoader {
    private let remoteURLResolver: @Sendable (String) -> URL?
    private let localURLResolver: @Sendable (String) -> URL?
    private let canonicalPathResolver: @Sendable (String) -> String
    private let animationCache: any AnimationCacheProvider
    private let download: @Sendable (URL) async throws -> (Data, URLResponse)
    private var inFlight: [String: Task<LottieAnimation?, Never>] = [:]

    public init(
        remoteURLResolver: @escaping @Sendable (String) -> URL?,
        localURLResolver: @escaping @Sendable (String) -> URL?,
        canonicalPathResolver: @escaping @Sendable (String) -> String = { $0 },
        animationCache: any AnimationCacheProvider = DefaultAnimationCache.sharedCache,
        download: @escaping @Sendable (URL) async throws -> (Data, URLResponse) = {
            try await URLSession.shared.data(from: $0)
        }
    ) {
        self.remoteURLResolver = remoteURLResolver
        self.localURLResolver = localURLResolver
        self.canonicalPathResolver = canonicalPathResolver
        self.animationCache = animationCache
        self.download = download
    }

    public func load(path: String) async -> LottieAnimation? {
        let canonicalPath = canonicalPathResolver(path)
        let remoteURL = remoteURLResolver(canonicalPath)
        let loadKey = remoteURL?.absoluteString ?? canonicalPath
        if let task = inFlight[loadKey] { return await task.value }

        // File resolution and animation decoding can run independently of the UI actor.
        let task = Task.detached(priority: .userInitiated) { [animationCache, download, localURLResolver] in
            guard let remoteURL else {
                guard let url = localURLResolver(canonicalPath) else { return nil as LottieAnimation? }
                return LottieAnimation.filepath(url.path)
            }
            let cacheKey = remoteURL.absoluteString
            if let cached = animationCache.animation(forKey: cacheKey) { return cached }
            do {
                let (data, response) = try await download(remoteURL)
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
                let animation = try LottieAnimation.from(data: data)
                animationCache.setAnimation(animation, forKey: cacheKey)
                return animation
            } catch {
                return nil
            }
        }
        inFlight[loadKey] = task
        let animation = await task.value
        inFlight[loadKey] = nil
        return animation
    }

    #if DEBUG
    public nonisolated static let testAnimationData = Data(#"{"v":"5.6.10","fr":30,"ip":0,"op":30,"w":10,"h":10,"layers":[]}"#.utf8)
    #endif
}
