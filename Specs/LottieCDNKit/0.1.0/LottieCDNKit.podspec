Pod::Spec.new do |spec|
  spec.name = 'LottieCDNKit'
  spec.version = '0.1.0'
  spec.summary = 'Asynchronous loading and display of remote and local Lottie animations.'
  spec.homepage = 'https://github.com/ZMsQRT/ios-cocoapods/tree/main/Packages/LottieCDNKit'
  spec.source = { :git => 'https://github.com/ZMsQRT/ios-cocoapods.git', :tag => "v#{spec.version}" }
  spec.license = { :type => 'MIT', :file => 'Packages/LottieCDNKit/LICENSE' }
  spec.author = 'LottieCDNKit contributors'
  spec.ios.deployment_target = '18.0'
  spec.swift_version = '5.0'
  spec.source_files = 'Packages/LottieCDNKit/Sources/LottieCDNKit/**/*.swift'
  spec.frameworks = 'Foundation', 'SwiftUI', 'UIKit'
  spec.dependency 'lottie-ios', '= 4.5.2'
end
