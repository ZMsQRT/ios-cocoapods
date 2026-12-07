Pod::Spec.new do |spec|
  spec.name = 'SignedConfigAPIClient'
  spec.version = '0.1.0'
  spec.summary = 'Signed configuration API requests and response decryption.'
  spec.homepage = 'https://github.com/ZMsQRT/ios-cocoapods/tree/main/Packages/SignedConfigAPIClient'
  spec.source = { :git => 'https://github.com/ZMsQRT/ios-cocoapods.git', :tag => "v#{spec.version}" }
  spec.license = { :type => 'MIT', :file => 'Packages/SignedConfigAPIClient/LICENSE' }
  spec.author = 'SignedConfigAPIClient contributors'
  spec.ios.deployment_target = '18.0'
  spec.swift_version = '5.0'
  spec.source_files = 'Packages/SignedConfigAPIClient/Sources/SignedConfigAPIClient/**/*.swift'
  spec.frameworks = 'Foundation', 'CryptoKit'
end
