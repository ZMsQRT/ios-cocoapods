Pod::Spec.new do |spec|
  spec.name = 'EncryptedStorageKit'
  spec.version = '0.1.0'
  spec.summary = 'Configurable encrypted defaults, device identity and SQLCipher storage.'
  spec.homepage = 'https://github.com/ZMsQRT/ios-cocoapods/tree/main/Packages/EncryptedStorageKit'
  spec.source = { :git => 'https://github.com/ZMsQRT/ios-cocoapods.git', :tag => "v#{spec.version}" }
  spec.license = { :type => 'MIT', :file => 'Packages/EncryptedStorageKit/LICENSE' }
  spec.author = 'EncryptedStorageKit contributors'
  spec.ios.deployment_target = '18.0'
  spec.swift_version = '5.0'
  spec.default_subspecs = 'Core', 'SQLCipher'
  spec.subspec 'Core' do |ss|
    ss.source_files = 'Packages/EncryptedStorageKit/Sources/EncryptedStorageKit/Core/**/*.swift'
    ss.frameworks = 'Foundation', 'Security', 'CryptoKit'
  end
  spec.subspec 'SQLCipher' do |ss|
    ss.source_files = 'Packages/EncryptedStorageKit/Sources/EncryptedStorageKit/SQLCipher/**/*.swift'
    ss.dependency 'EncryptedStorageKit/Core'
    ss.dependency 'SQLCipher', '= 4.8.0'
    ss.pod_target_xcconfig = {
      'GCC_PREPROCESSOR_DEFINITIONS' => '$(inherited) SQLITE_HAS_CODEC=1',
      'OTHER_LDFLAGS' => '$(inherited) -Wl,-u,_sqlcipher_version'
    }
  end
end
