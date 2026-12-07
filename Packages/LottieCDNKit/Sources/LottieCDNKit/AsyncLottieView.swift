import Lottie
import SwiftUI
import UIKit

@MainActor
public struct AsyncLottieView: View {
    private let loader: RemoteLottieLoader
    private let path: String
    private let loop: Bool
    private let contentMode: ContentMode
    private let onCompletion: (() -> Void)?
    private let isPlaying: Bool
    @State private var animation: LottieAnimation?

    public init(
        loader: RemoteLottieLoader,
        path: String,
        loop: Bool,
        contentMode: ContentMode,
        onCompletion: (() -> Void)? = nil,
        isPlaying: Bool = true
    ) {
        self.loader = loader
        self.path = path
        self.loop = loop
        self.contentMode = contentMode
        self.onCompletion = onCompletion
        self.isPlaying = isPlaying
    }

    public var body: some View {
        Group {
            if let animation {
                LottieView(animation: animation)
                    .resizable()
                    .configure { view in
                        let mode: UIView.ContentMode = contentMode == .fill ? .scaleAspectFill : .scaleAspectFit
                        if view.contentMode != mode { view.contentMode = mode }
                    }
                    // Lottie offsets the first loop to the paused frame unless a start is set.
                    .playbackMode(isPlaying
                        ? .playing(.fromProgress(loop ? 0 : nil, toProgress: 1, loopMode: loop ? .loop : .playOnce))
                        : .paused(at: .currentFrame))
                    .animationDidFinish { completed in
                        if completed { onCompletion?() }
                    }
            } else {
                Color.clear
            }
        }
        .task(id: path) {
            animation = nil
            let loaded = await loader.load(path: path)
            guard !Task.isCancelled else { return }
            animation = loaded
            if loaded == nil { onCompletion?() }
        }
    }
}
