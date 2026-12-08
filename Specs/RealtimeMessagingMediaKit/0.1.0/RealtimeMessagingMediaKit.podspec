Pod::Spec.new do |spec|
  spec.name = 'RealtimeMessagingMediaKit'
  spec.version = '0.1.0'
  spec.summary = 'Tencent IM messaging and ZEGO room media for iOS.'
  spec.description = 'Swift clients for direct and group text messaging, live room playback, and real-time audio and video publishing.'
  spec.homepage = 'https://github.com/ZMsQRT/ios-cocoapods/tree/main/Packages/RealtimeMessagingMediaKit'
  spec.source = { :git => 'https://github.com/ZMsQRT/ios-cocoapods.git', :tag => 'v0.1.1' }
  spec.license = { :type => 'MIT', :file => 'Packages/RealtimeMessagingMediaKit/LICENSE' }
  spec.author = 'RealtimeInteractionKit contributors'
  spec.ios.deployment_target = '18.0'
  spec.swift_version = '5.0'
  spec.source_files = 'Packages/RealtimeMessagingMediaKit/Sources/RealtimeMessagingMediaKit/**/*.swift'
  spec.dependency 'TXIMSDK_Plus_iOS_XCFramework', '= 9.1.7822'
  spec.dependency 'ZegoExpressEngine', '= 3.23.1'
end
