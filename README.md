# iOS CocoaPods

Reusable Swift libraries for iOS 18 and later. Each package includes its own MIT license.

## Installation

Add the Specs repository and the CocoaPods CDN to your Podfile, then select the libraries you need.

```ruby
source 'https://github.com/ZMsQRT/ios-cocoapods.git'
source 'https://cdn.cocoapods.org/'

platform :ios, '18.0'
use_frameworks!

target 'YourApp' do
  pod 'SignedConfigAPIClient', '0.1.0'
  pod 'MQTTWebSocketClient', '0.1.0'
  pod 'RollingFileLogKit', '0.1.0'
  pod 'LottieCDNKit', '0.1.0'
  pod 'RuntimeLocalizationKit', '0.1.0'
  pod 'AuthBridgeKit', '0.1.0'
  pod 'NetworkTypeMonitor', '0.1.0'
  pod 'S3SigV4Uploader', '0.1.0'
  pod 'SVGAAnimationKit', '0.1.0'
  pod 'ScreenProtectionKit', '0.1.0'
  pod 'EncryptedStorageKit', '0.1.0'
  pod 'LVUIComponents', '0.1.0'
  pod 'LVMediaFoundation', '0.1.0'
end
```

Run `pod install`. Use `pod 'EncryptedStorageKit/Core', '0.1.0'` for Keychain storage without SQLCipher.

## Packages

- [SignedConfigAPIClient](Packages/SignedConfigAPIClient)
- [MQTTWebSocketClient](Packages/MQTTWebSocketClient)
- [RollingFileLogKit](Packages/RollingFileLogKit)
- [LottieCDNKit](Packages/LottieCDNKit)
- [RuntimeLocalizationKit](Packages/RuntimeLocalizationKit)
- [AuthBridgeKit](Packages/AuthBridgeKit)
- [NetworkTypeMonitor](Packages/NetworkTypeMonitor)
- [S3SigV4Uploader](Packages/S3SigV4Uploader)
- [SVGAAnimationKit](Packages/SVGAAnimationKit)
- [ScreenProtectionKit](Packages/ScreenProtectionKit)
- [EncryptedStorageKit](Packages/EncryptedStorageKit)
- [LVUIComponents](Packages/LVUIComponents)
- [LVMediaFoundation](Packages/LVMediaFoundation)
