# SVGAAnimationKit

A Swift CocoaPod for iOS 18+ that decodes and plays SVGA 2.x animations and animated WebP. Add `pod 'SVGAAnimationKit', '0.1.0'`.

Use `SVGAView` in SwiftUI or `SVGAPlayerView` in UIKit. `SVGAManager` supports a custom URL resolver, session, cache limit, and logging callback. `SVGAParser.decode` parses data synchronously; perform large decodes away from the main thread. The decoder supports a subset of SVGA 2.x; audio playback, matte composition, and SVGA 1.x JSON are not implemented.
