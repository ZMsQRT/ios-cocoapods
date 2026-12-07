# LVUIComponents

Reusable SwiftUI components and UIKit keyboard helpers for iOS 18 and later.

```ruby
pod 'LVUIComponents', '0.1.0'
```

Import `LVUIComponents` in files that use the library.

- `AnimatedFlipCounter` and `FlipCounterFormat` animate and format numeric values. The default font is the system bold font at 24 points.
- `hoverRefreshable` runs an asynchronous pull-to-refresh action with a fixed indicator. Pass colors, a localized accessibility label, and a stable accessibility identifier as needed. `CupertinoIndicator`, `CupertinoActivityIndicator`, `RefreshPhase`, and `WaterDropShape` are available for custom headers.
- `CustomShapeBorder` offsets the edges of a rounded rectangle. `customShapeClip` and `customShapeBorder` apply it to SwiftUI views.
- `KeyboardHelper`, `KeyboardAwareScrollView`, and `KeyboardDismissTapGesture` handle keyboard dismissal and keep focused inputs visible. UIKit controllers can call `enableTapToDismissKeyboard()` and SwiftUI views can use `hideKeyboardOnTap()` or `hideKeyboardOnScroll()`.
