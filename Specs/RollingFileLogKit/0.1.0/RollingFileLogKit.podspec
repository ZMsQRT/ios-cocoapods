Pod::Spec.new do |spec|
  spec.name = 'RollingFileLogKit'
  spec.version = '0.1.0'
  spec.summary = 'Daily file logs and unified logging with configurable retention.'
  spec.homepage = 'https://github.com/ZMsQRT/ios-cocoapods/tree/main/Packages/RollingFileLogKit'
  spec.source = { :git => 'https://github.com/ZMsQRT/ios-cocoapods.git', :tag => "v#{spec.version}" }
  spec.license = { :type => 'MIT', :file => 'Packages/RollingFileLogKit/LICENSE' }
  spec.author = 'RollingFileLogKit contributors'
  spec.ios.deployment_target = '18.0'
  spec.swift_version = '5.0'
  spec.source_files = 'Packages/RollingFileLogKit/Sources/RollingFileLogKit/**/*.swift'
  spec.frameworks = 'Foundation'
end
