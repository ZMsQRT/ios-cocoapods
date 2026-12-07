Pod::Spec.new do |spec|
  spec.name = 'S3SigV4Uploader'
  spec.version = '0.1.0'
  spec.summary = 'Signature V4 signing and S3-compatible uploads for iOS.'
  spec.homepage = 'https://github.com/ZMsQRT/ios-cocoapods/tree/main/Packages/S3SigV4Uploader'
  spec.source = { :git => 'https://github.com/ZMsQRT/ios-cocoapods.git', :tag => "v#{spec.version}" }
  spec.license = { :type => 'MIT', :file => 'Packages/S3SigV4Uploader/LICENSE' }
  spec.author = 'S3SigV4Uploader contributors'
  spec.ios.deployment_target = '18.0'
  spec.swift_version = '5.0'
  spec.source_files = 'Packages/S3SigV4Uploader/Sources/S3SigV4Uploader/**/*.swift'
  spec.frameworks = 'Foundation', 'CryptoKit'
end
