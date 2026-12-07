Pod::Spec.new do |spec|
  spec.name = 'MQTTWebSocketClient'
  spec.version = '0.1.0'
  spec.summary = 'Reconnectable MQTT WebSocket client with acknowledged subscriptions.'
  spec.homepage = 'https://github.com/ZMsQRT/ios-cocoapods/tree/main/Packages/MQTTWebSocketClient'
  spec.source = { :git => 'https://github.com/ZMsQRT/ios-cocoapods.git', :tag => "v#{spec.version}" }
  spec.license = { :type => 'MIT', :file => 'Packages/MQTTWebSocketClient/LICENSE' }
  spec.author = 'FallInLove contributors'
  spec.ios.deployment_target = '18.0'
  spec.swift_version = '5.0'
  spec.source_files = 'Packages/MQTTWebSocketClient/Sources/MQTTWebSocketClient/**/*.swift'
  spec.frameworks = 'Foundation'
  spec.dependency 'CocoaMQTT/WebSockets', '= 2.4.1'
end
