Pod::Spec.new do |spec|
  spec.name = 'RuntimeLocalizationKit'
  spec.version = '0.1.0'
  spec.summary = 'Runtime language switching and encrypted translation overlays.'
  spec.homepage = 'https://github.com/ZMsQRT/ios-cocoapods/tree/main/Packages/RuntimeLocalizationKit'
  spec.source = { :git => 'https://github.com/ZMsQRT/ios-cocoapods.git', :tag => "v#{spec.version}" }
  spec.license = { :type => 'MIT', :file => 'Packages/RuntimeLocalizationKit/LICENSE' }
  spec.author = 'RuntimeLocalizationKit contributors'
  spec.ios.deployment_target = '18.0'
  spec.swift_version = '5.0'
  spec.source_files = 'Packages/RuntimeLocalizationKit/Sources/RuntimeLocalizationKit/**/*.swift'
  spec.frameworks = 'Foundation', 'CryptoKit', 'Combine', 'CoreGraphics'
end
