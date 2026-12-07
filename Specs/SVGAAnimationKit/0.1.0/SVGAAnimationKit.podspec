Pod::Spec.new do |spec|
  spec.name = 'SVGAAnimationKit'
  spec.version = '0.1.0'
  spec.summary = 'SVGA 2.x decoding and animated WebP playback for iOS.'
  spec.homepage = 'https://github.com/ZMsQRT/ios-cocoapods/tree/main/Packages/SVGAAnimationKit'
  spec.source = { :git => 'https://github.com/ZMsQRT/ios-cocoapods.git', :tag => "v#{spec.version}" }
  spec.license = { :type => 'MIT', :file => 'Packages/SVGAAnimationKit/LICENSE' }
  spec.author = 'SVGAAnimationKit contributors'
  spec.ios.deployment_target = '18.0'
  spec.swift_version = '5.0'
  spec.source_files = 'Packages/SVGAAnimationKit/Sources/SVGAAnimationKit/**/*.swift'
  spec.frameworks = 'UIKit', 'SwiftUI', 'ImageIO'
  spec.libraries = 'z'
end
