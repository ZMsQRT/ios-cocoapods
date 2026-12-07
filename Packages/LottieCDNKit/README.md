# LottieCDNKit

An iOS 18+ Lottie loader and SwiftUI playback view. The loader coalesces concurrent aliases that resolve to the same URL and uses Lottie's bounded animation cache for decoded remote assets.

```ruby
pod 'LottieCDNKit', '0.1.0'
```

Create and share a `RemoteLottieLoader` with your remote and local URL resolvers. Pass the loader to `AsyncLottieView` along with the path, playback options, and completion callback. The view cancels its wait when its path changes or it disappears. A missing or invalid animation calls the completion callback while the view is active.
