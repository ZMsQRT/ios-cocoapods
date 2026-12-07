import Foundation
import Network
import Combine

#if canImport(CoreTelephony) && !os(macOS)
import CoreTelephony
#endif

/// 网络类型，取值与 Android 侧 `NetworkUtils.getNetworkType().name` 完全对齐。
///
/// Android 用的是 `com.blankj:utilcode` 的 `NetworkUtils`，它的枚举 `name`
/// 形如 `NETWORK_WIFI`、`NETWORK_4G`，服务端按这个字符串做埋点统计，
/// 所以 iOS 这边不能自作主张改成 `wifi` / `cellular`。
public enum NetworkType: String, Sendable, CaseIterable {
    case none = "NETWORK_NO"
    case wifi = "NETWORK_WIFI"
    case mobile2G = "NETWORK_2G"
    case mobile3G = "NETWORK_3G"
    case mobile4G = "NETWORK_4G"
    case mobile5G = "NETWORK_5G"
    case ethernet = "NETWORK_ETHERNET"
    case unknown = "NETWORK_UNKNOWN"

    /// 仅根据枚举值判断：无网络和未知类型均返回 false。
    /// 这不是网络可达性探测，不能证明服务器或互联网一定可以访问。
    public var isConnected: Bool { self != .none && self != .unknown }
}

/// 请求头支持表达的底层接口类型。
/// 系统可能同时提供多个接口，实际选择依据路径快照中的优先顺序；
/// 该结果只是路径估计，并不保证等于某一次请求最终使用的接口。
public enum NetworkInterface: Sendable {
    case wifi, cellular, ethernet
}

/// 一次系统路径回调转换出的不可变快照，可安全地传递到监听器的串行队列。
public struct NetworkPathSnapshot: Sendable {
    /// 路径是否处于 satisfied 状态；不代表特定服务一定可达。
    public let isSatisfied: Bool
    /// 路径可能使用的受支持接口，保持系统提供的优先顺序。
    public let interfaces: [NetworkInterface]

    public init(isSatisfied: Bool, interfaces: [NetworkInterface]) {
        self.isSatisfied = isSatisfied
        self.interfaces = interfaces
    }
}

/// 路径监听抽象。生产环境使用 NWPathMonitor，测试可注入可控的监听器，
/// 从而覆盖首次回调、重启和迟到事件，无需实际切换用户设备的网络。
public protocol NetworkPathObserving: AnyObject, Sendable {
    func start(queue: DispatchQueue, onUpdate: @escaping @Sendable (NetworkPathSnapshot) -> Void)
    func cancel()
}

/// 每个实例持有一个 NWPathMonitor；取消后由上层新建实例以重新监听。
/// 生命周期由 NetworkMonitor 的串行队列管理。
private final class SystemNetworkPathObserver: NetworkPathObserving, @unchecked Sendable {
    private let monitor = NWPathMonitor()

    func start(queue: DispatchQueue, onUpdate: @escaping @Sendable (NetworkPathSnapshot) -> Void) {
        monitor.pathUpdateHandler = { path in
            // availableInterfaces 按系统优先顺序排列；只保留路径可能使用且请求头
            // 能表达的接口。VPN 等其他接口不会单独映射成 Wi-Fi 或蜂窝类型。
            let interfaces: [NetworkInterface] = path.availableInterfaces.compactMap { interface in
                guard path.usesInterfaceType(interface.type) else { return nil }
                switch interface.type {
                case .wifi: return .wifi
                case .cellular: return .cellular
                case .wiredEthernet: return .ethernet
                default: return nil
                }
            }
            onUpdate(NetworkPathSnapshot(isSatisfied: path.status == .satisfied, interfaces: interfaces))
        }
        monitor.start(queue: queue)
    }

    func cancel() { monitor.cancel() }
}

/// 基于 `NWPathMonitor` 的网络类型监听。
///
/// iOS 的 NWPathMonitor 异步交付路径，因此这里保存最近一次快照，供请求头同步读取。
/// 启动预热和请求发送前可通过 waitForInitialPath() 有限等待首次回调；等待超时
/// 仍允许使用 unknown，不把网络类型获取当作请求成功的前提。
/// 该监视器用于网络类型上报，不负责应用全局的网络可用状态。
public final class NetworkMonitor: @unchecked Sendable {
    public static let shared = NetworkMonitor()

    /// 路径从不可用恢复为可用时发出通知；首次路径为可用时不视作恢复。
    /// 通知在监听器队列发出，更新界面的订阅方需要自行切换到主执行器。
    /// 这仅表示系统路径满足要求，不保证具体服务器或互联网一定可达。
    public let recoveryEvents = PassthroughSubject<Void, Never>()

    /// 串行管理监听器实例、代次和回调，避免并发 start/stop 交错。
    private let queue = DispatchQueue(label: "com.networktypemonitor.queue", qos: .utility)
    /// 保护需要跨线程读取的快照及等待状态；读取请求头时无需切换到监听队列。
    private let lock = NSLock()
    /// 可注入监听器和蜂窝制式解析器，便于使用可控数据验证生命周期。
    private let makeObserver: @Sendable () -> any NetworkPathObserving
    private let resolveCellularType: @Sendable () -> NetworkType
    /// 以下两个字段仅在 queue 上访问。每轮监听分配新代次，用于识别过期回调。
    private var observer: (any NetworkPathObserving)?
    private var generation = UUID()
    /// 以下三个字段由 lock 保护，供任意线程安全地读取或等待首次结果。
    private var snapshot: NetworkType = .unknown
    private var isRunning = false
    /// 独立于 snapshot：首次路径确实可能解析为 unknown，不能用枚举值判断是否收到回调。
    private var hasReceivedPath = false
    /// 仅在 queue 上访问，nil 表示本轮监听尚未收到系统路径。
    private var pathSatisfied: Bool?

    public init(makeObserver: (@Sendable () -> any NetworkPathObserving)? = nil,
                resolveCellularType: (@Sendable () -> NetworkType)? = nil) {
        self.makeObserver = makeObserver ?? { SystemNetworkPathObserver() }
        self.resolveCellularType = resolveCellularType ?? { NetworkMonitor.cellularType() }
    }

    /// 启动监听。运行中重复调用是幂等的；停止后会创建新的底层监听实例。
    /// 本方法通过 queue.sync 串行化，因此调用方不能从该监听队列内部同步调用它。
    public func start() {
        queue.sync {
            guard observer == nil else { return }
            // 每次启动都绑定新的代次，旧实例已经排队的回调不能写入新快照。
            let id = UUID()
            generation = id
            pathSatisfied = nil
            let newObserver = makeObserver()
            observer = newObserver
            lock.withLock {
                isRunning = true
                hasReceivedPath = false
                snapshot = .unknown
            }
            newObserver.start(queue: queue) { [weak self] path in
                guard let self else { return }
                // 无论来源在哪个线程触发回调，状态更新都重新排入同一串行队列。
                self.queue.async { [weak self] in self?.update(with: path, generation: id) }
            }
        }
    }

    /// 停止监听并清空当前快照；重复停止不会重复取消。
    /// 先更新代次和状态，再取消旧实例，保证之后到达的旧回调会被忽略。
    /// 与 start() 一样，不应从监听队列内部同步调用。
    public func stop() {
        queue.sync {
            guard let oldObserver = observer else { return }
            observer = nil
            generation = UUID()
            lock.withLock {
                isRunning = false
                hasReceivedPath = false
                snapshot = .unknown
            }
            oldObserver.cancel()
        }
    }

    /// 当前网络类型的同步快照；尚未收到首次回调或监听已停止时为 unknown。
    /// 如果系统路径已变化但回调尚未处理，读取结果仍可能短暂落后于实际状态。
    public var current: NetworkType {
        lock.withLock { snapshot }
    }

    /// 确保监听已启动，并在首次回调到达前进行有限等待。
    ///
    /// 默认等待上限为 500 毫秒，每 10 毫秒检查一次状态；已有首次结果时立即返回。
    /// 监听停止、任务取消或超时也会结束等待。未收到结果时快照仍为 unknown，
    /// 调用方可以继续请求；此等待不会验证目标服务器是否可达。
    public func waitForInitialPath(timeout: Duration = .milliseconds(500)) async {
        start()
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while !Task.isCancelled {
            let state = lock.withLock { (isRunning, hasReceivedPath) }
            guard state.0, !state.1, ContinuousClock.now < deadline else { return }
            do { try await Task.sleep(for: .milliseconds(10)) }
            catch { return }
        }
    }

    // MARK: - 内部实现

    private func update(with path: NetworkPathSnapshot, generation id: UUID) {
        // 此方法只在 queue 上调用；停止或重启后，旧代次的回调直接丢弃。
        guard observer != nil, generation == id else { return }
        // 用底层路径状态判断恢复，而非用网络类型；可用路径也可能映射成 unknown。
        let recovered = pathSatisfied == false && path.isSatisfied
        pathSatisfied = path.isSatisfied
        let type: NetworkType
        if !path.isSatisfied {
            type = .none
        } else {
            // 按系统优先顺序选择第一个受支持接口；空列表表示类型无法识别。
            switch path.interfaces.first {
            case .wifi: type = .wifi
            case .cellular: type = resolveCellularType()
            case .ethernet: type = .ethernet
            case nil: type = .unknown
            }
        }
        // 类型和首次回调标记在同一临界区更新，等待方不会看到不一致的状态。
        lock.withLock {
            snapshot = type
            hasReceivedPath = true
        }
        // 先更新快照再发送事件，使订阅方收到通知时能读到对应的新状态。
        if recovered { recoveryEvents.send(()) }
    }

    /// 蜂窝网络细分到 2G/3G/4G/5G；NWPath 不提供制式，需读取 CoreTelephony。
    /// 当前实现使用返回字典中的第一个制式；双卡设备未按数据卡单独选择。
    /// 未取得或无法识别制式时沿用 4G 兜底，不能把该兜底视为已确认的实际制式。
    private static func cellularType() -> NetworkType {
        #if canImport(CoreTelephony) && !os(macOS)
        let info = CTTelephonyNetworkInfo()
        guard let radio = info.serviceCurrentRadioAccessTechnology?.values.first else {
            // 模拟器 / 双卡未注册时拿不到制式，按 4G 兜底（Android 侧同场景返回 UNKNOWN，
            // 但这里已知是蜂窝，给出 4G 比 UNKNOWN 对埋点更有用）。
            return .mobile4G
        }
        switch radio {
        case CTRadioAccessTechnologyGPRS,
             CTRadioAccessTechnologyEdge,
             CTRadioAccessTechnologyCDMA1x:
            return .mobile2G
        case CTRadioAccessTechnologyWCDMA,
             CTRadioAccessTechnologyHSDPA,
             CTRadioAccessTechnologyHSUPA,
             CTRadioAccessTechnologyCDMAEVDORev0,
             CTRadioAccessTechnologyCDMAEVDORevA,
             CTRadioAccessTechnologyCDMAEVDORevB,
             CTRadioAccessTechnologyeHRPD:
            return .mobile3G
        case CTRadioAccessTechnologyLTE:
            return .mobile4G
        default:
            // iOS 14.1+ 的 5G 制式常量（NR / NRNSA），用字符串比较避免可用性判断。
            if radio.contains("NR") { return .mobile5G }
            return .mobile4G
        }
        #else
        return .mobile4G
        #endif
    }
}
