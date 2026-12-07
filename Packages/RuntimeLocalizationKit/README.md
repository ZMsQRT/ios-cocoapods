# RuntimeLocalizationKit

An iOS 18+ localization engine with runtime language switching and optional AES-256-GCM translation archives. The engine reads the application's `.lproj` tables, uses a configured JSON fallback, and overlays remote strings. `RuntimeLanguageStore` publishes language changes for SwiftUI.

```ruby
pod 'RuntimeLocalizationKit', '0.1.0'
```

Create a `LocalizationConfiguration` with the supported languages, fallback, preferences key, and change notification. For the remote overlay, supply the archive URL, decryption key, and any keys that should wait for remote copy. Native strings can use `RuntimeLocalizationEngine.nativeString` with an explicit fallback value.
