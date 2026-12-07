# RollingFileLogKit

An iOS 18+ logger that writes daily logs in Application Support, discards files above the configured size, and purges expired files on request. Development mode also writes to the console and the unified log.

```ruby
pod 'RollingFileLogKit', '0.1.0'
```

```swift
import RollingFileLogKit

let configuration = RollingLogConfiguration()
let flavor = FlavorResolver.resolve(configuration: configuration, isDebug: false)
let fileLog = RollingFileLog(configuration: configuration)
let logger = AppLogger(configuration: configuration, flavor: flavor, fileLog: fileLog)
fileLog.purgeExpired()
logger.info(tag: "Application", "Ready")
```
