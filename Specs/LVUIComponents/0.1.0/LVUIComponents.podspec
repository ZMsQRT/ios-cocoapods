Pod::Spec.new do |spec|
  spec.name = 'LVUIComponents'
  spec.version = '0.1.0'
  spec.summary = 'Reusable SwiftUI components and UIKit keyboard helpers.'
  spec.homepage = 'https://github.com/ZMsQRT/ios-cocoapods/tree/main/Packages/LVUIComponents'
  spec.source = { :git => 'https://github.com/ZMsQRT/ios-cocoapods.git', :tag => "v#{spec.version}" }
  spec.license = { :type => 'MIT', :file => 'Packages/LVUIComponents/LICENSE' }
  spec.author = 'LVUIComponents contributors'
  spec.ios.deployment_target = '18.0'
  spec.swift_version = '5.0'
  spec.source_files = 'Packages/LVUIComponents/Sources/LVUIComponents/**/*.swift'
  spec.frameworks = 'SwiftUI', 'UIKit'
end
