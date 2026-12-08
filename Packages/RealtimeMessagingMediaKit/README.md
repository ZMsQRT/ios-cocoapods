# RealtimeMessagingMediaKit

一个面向 iOS 18 及以上的 Swift CocoaPod。腾讯 IM 负责私信、群聊和最近消息，ZEGO 负责房间内的实时音视频。界面、账号与好友校验、呼叫信令由宿主应用管理。

| 客户端 | CocoaPods 依赖 | 版本 |
| --- | --- | --- |
| `TencentIMClient` | `TXIMSDK_Plus_iOS_XCFramework` | `9.1.7822` |
| `ZegoMediaClient` | `ZegoExpressEngine` | `3.23.1` |

## 安装

在宿主项目的 `Podfile` 中使用 framework 集成，并添加 Specs 仓库：

```ruby
source 'https://github.com/ZMsQRT/ios-cocoapods.git'
source 'https://cdn.cocoapods.org/'
platform :ios, '18.0'

target 'YourApp' do
  use_frameworks!
  pod 'RealtimeMessagingMediaKit', '0.1.0'
end
```

运行 `pod install --repo-update` 后打开宿主的 `.xcworkspace`。

## 账号与权限

宿主在自己的后端校验用户和房间权限，并为当前用户签发腾讯 UserSig 和 ZEGO 房间 Token。App ID 来自对应的服务控制台。采集摄像头或麦克风的页面需要相应的 Info.plist 用途说明，并由宿主申请权限。

两个厂商 SDK 都使用进程级单例。在同一进程中，每套 SDK 由一个客户端持有。接入已有应用时，由封装客户端接管 SDK 生命周期。

## 私信

在主 actor 创建客户端和订阅消息。以下变量由宿主调用方提供。

```swift
import RealtimeMessagingMediaKit

let im = try TencentIMClient(appID: tencentAppID)
try await im.login(userID: currentUserID, userSig: userSig)

let conversation = TencentIMClient.Conversation.user(peerUserID)
let history = try await im.recentMessages(in: conversation)
let incomingMessages = Task { @MainActor in
    for await message in im.messages() where message.conversation == conversation {
        appendToConversation(message)
    }
}
_ = try await im.sendText("你好", to: conversation)

// 页面关闭时调用 incomingMessages.cancel()。
// 应用退出 IM 时调用 try await im.logout()。确定无需复用时调用 im.close()。
```

## 直播间和通话媒体

将服务端分配的房间、聊天群和流 ID 分别传给对应客户端。主播或通话参与者可以发布本地流，观众可以直接播放远端流。视频画面由宿主提供的 `UIView` 承载。

```swift
let media = ZegoMediaClient(appID: zegoAppID, scenario: .broadcast)
try await im.joinGroup(chatGroupID)
do {
    try await media.joinRoom(roomID: roomID, userID: currentUserID, token: roomToken)
    try media.startRemoteStream(hostStreamID, in: remoteVideoView)
} catch {
    await media.leaveRoom()
    try? await im.leaveGroup(chatGroupID)
    throw error
}

// 离开直播间时停止播放并退出对应的聊天群。
await media.leaveRoom()
try await im.leaveGroup(chatGroupID)
```

一对一媒体使用 `.videoCall` 或 `.voiceCall` 场景。双方加入同一房间后，通过 `startPublishing` 发布各自的流，通过 `startRemoteStream` 播放对方的流。宿主收到新的房间令牌后，调用 `renewToken`。

在进房前设置 `media.onEvent`，即可订阅流增删、令牌到期提醒、首帧、播放和推流状态。`startRemoteStream` 和 `startPublishing` 提交 SDK 操作，结果通过状态事件通知。宿主释放媒体客户端前调用 `await media.close()`。

## 验证

```sh
pod spec lint Specs/RealtimeMessagingMediaKit/0.1.0/RealtimeMessagingMediaKit.podspec --platforms=ios --sources=https://github.com/ZMsQRT/ios-cocoapods.git,https://cdn.cocoapods.org/ --allow-warnings
```

当前 Xcode 会对固定版本的腾讯 SDK 头文件报告兼容性警告。

本仓库以 MIT 许可发布封装源码。腾讯和 ZEGO 的二进制由 CocoaPods 依赖解析下载，各自适用原厂许可。
