Pod::Spec.new do |spec|
  spec.name = 'NetworkTypeMonitor'
  spec.version = '0.1.0'
  spec.summary = 'Network path and connection type monitoring for iOS.'
  spec.homepage = 'https://github.com/ZMsQRT/ios-cocoapods/tree/main/Packages/NetworkTypeMonitor'
  spec.source = { :git => 'https://github.com/ZMsQRT/ios-cocoapods.git', :tag => "v#{spec.version}" }
  spec.license = { :type => 'MIT', :file => 'Packages/NetworkTypeMonitor/LICENSE' }
  spec.author = 'NetworkTypeMonitor contributors'
  spec.ios.deployment_target = '18.0'
  spec.swift_version = '5.0'
  spec.source_files = 'Packages/NetworkTypeMonitor/Sources/NetworkTypeMonitor/**/*.swift'
  spec.frameworks = 'Network', 'Combine', 'CoreTelephony'
end
