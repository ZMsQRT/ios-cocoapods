Pod::Spec.new do |spec|
  spec.name = 'AuthBridgeKit'
  spec.version = '0.1.0'
  spec.summary = 'Apple and Google OAuth authorization with Firebase credential exchange.'
  spec.homepage = 'https://github.com/ZMsQRT/ios-cocoapods/tree/main/Packages/AuthBridgeKit'
  spec.source = { :git => 'https://github.com/ZMsQRT/ios-cocoapods.git', :tag => "v#{spec.version}" }
  spec.license = { :type => 'MIT', :file => 'Packages/AuthBridgeKit/LICENSE' }
  spec.author = 'AuthBridgeKit contributors'
  spec.ios.deployment_target = '18.0'
  spec.swift_version = '5.0'
  spec.source_files = 'Packages/AuthBridgeKit/Sources/AuthBridgeKit/**/*.swift'
  spec.frameworks = 'Foundation', 'UIKit', 'AuthenticationServices', 'CryptoKit', 'Security'
  spec.dependency 'GoogleSignIn', '= 10.0.0'
end
