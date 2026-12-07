# NetworkTypeMonitor

Monitor network path changes and read a synchronous connection-type snapshot on iOS 18 or later.

Add `pod 'NetworkTypeMonitor', '0.1.0'` to your Podfile. Import `NetworkTypeMonitor`, call `NetworkMonitor.shared.start()`, then read `current` or subscribe to `recoveryEvents`. `waitForInitialPath()` provides a bounded wait for the first path. `NetworkPathObserving` and the monitor initializer support injectable test observers. Network path availability does not guarantee server reachability.
