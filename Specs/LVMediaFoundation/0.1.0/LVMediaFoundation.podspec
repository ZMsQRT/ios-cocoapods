Pod::Spec.new do |spec|
  spec.name = 'LVMediaFoundation'
  spec.version = '0.1.0'
  spec.summary = 'Native audio and video playback and cached file resolution for iOS.'
  spec.homepage = 'https://github.com/ZMsQRT/ios-cocoapods/tree/main/Packages/LVMediaFoundation'
  spec.source = { :git => 'https://github.com/ZMsQRT/ios-cocoapods.git', :tag => "v#{spec.version}" }
  spec.license = { :type => 'MIT', :file => 'Packages/LVMediaFoundation/LICENSE' }
  spec.author = 'LVMediaFoundation contributors'
  spec.ios.deployment_target = '18.0'
  spec.swift_version = '5.0'
  spec.source_files = 'Packages/LVMediaFoundation/Sources/LVMediaFoundation/**/*.swift'
  spec.frameworks = 'AVFoundation', 'CoreImage', 'SwiftUI', 'UIKit'
end
