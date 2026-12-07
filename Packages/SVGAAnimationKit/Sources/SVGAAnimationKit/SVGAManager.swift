import Foundation

// MARK: - SVGA 动画缓存

/// 管理 SVGA 原始数据和解码结果的内存缓存。
///
/// 对同一个 URL，预加载和播放共用一次加载任务；只有 HTTP 状态和动画解析
/// 均通过后，原始数据与解码结果才会作为一个整体进入缓存。缓存和任务表由
/// MainActor 串行维护，文件读取、网络等待及解压解析放在后台，避免阻塞界面。
@MainActor
public final class SVGAManager {
    public static let shared = SVGAManager()

    /// `data` 和 `movie` 同时插入、同时淘汰，避免一份资源只剩下未计费的解码结果。
    private struct Entry {
        let data: Data
        let movie: SVGAMovie
        /// 内存开销的估算值，包括原始数据、图片像素和动画结构，不是进程实际占用。
        let cost: Int
    }

    /// `id` 区分同一 key 的先后两次加载；`generation` 区分关闭前后的管理器状态。
    /// 多个调用方等待同一个 task，因此单个调用方取消不会中断其他调用方的加载。
    private struct Loading {
        let id: UUID
        let generation: UUID
        let task: Task<Entry?, Never>
    }

    private enum Source: Sendable {
        case remote(URL)
        case file(URL)
    }

    private var entries: [String: Entry] = [:]
    private var inFlight: [String: Loading] = [:]
    /// 按写入顺序淘汰；读取缓存不会改变顺序。
    private var order: [String] = []
    private let byteLimit: Int
    private let session: URLSession
    private let urlResolver: @Sendable (String) -> URL?
    private let logHandler: SVGALogHandler?
    private var totalBytes = 0
    private var generation = UUID()
    /// 限制单份输入资源；远程响应在下载完成后检查，本地文件先检查大小再读取。
    private nonisolated static let resourceLimit = 64 * 1024 * 1024

    /// `session` 和 `byteLimit` 可注入，便于隔离网络请求及验证缓存边界。
    public init(session: URLSession = .shared, byteLimit: Int = 32 * 1024 * 1024,
                urlResolver: @escaping @Sendable (String) -> URL? = { URL(string: $0) },
                logHandler: SVGALogHandler? = nil) {
        self.urlResolver = urlResolver
        self.logHandler = logHandler
        self.session = session
        self.byteLimit = max(0, byteLimit)
    }

    public func initialize() {
        logHandler?("SVGAManager initialized")
    }

    /// 清理缓存并取消共享任务。同步解析可能无法立刻中断，因此同时切换代次，
    /// 确保关闭前的结果即使随后返回，也不会重新写入缓存或交给等待中的调用方。
    public func close() {
        generation = UUID()
        inFlight.values.forEach { $0.task.cancel() }
        inFlight.removeAll()
        entries.removeAll()
        order.removeAll()
        totalBytes = 0
    }

    /// 仅查询已验证的内存条目；未命中时不会触发加载。
    public func data(for url: String) -> Data? { entries[url]?.data }
    public func movie(for url: String) -> SVGAMovie? { entries[url]?.movie }

    /// 远程入口只接受带主机名的 HTTP(S) URL，缓存 key 保持调用方传入的字符串。
    public func movie(url: String) async -> SVGAMovie? {
        guard let remote = urlResolver(url),
              let scheme = remote.scheme?.lowercased(), ["http", "https"].contains(scheme),
              remote.host != nil else { return nil }
        return await load(key: url, source: .remote(remote))
    }

    /// 礼物资源已下载到沙盒时使用；本地资源以文件 URL 的绝对字符串作为 key。
    public func movie(fileURL: URL) async -> SVGAMovie? {
        guard fileURL.isFileURL else { return nil }
        return await load(key: fileURL.absoluteString, source: .file(fileURL))
    }

    /// 预加载与正式播放复用相同的校验、去重和缓存流程。
    /// 先捕获代次，避免调度尚未开始时调用了 `close()`，之后又意外启动旧预加载。
    public func preload(url: String) {
        let expectedGeneration = generation
        Task { [weak self] in
            guard let self, self.generation == expectedGeneration else { return }
            _ = await self.movie(url: url)
        }
    }

    /// 命中缓存直接返回；否则按 key 复用正在执行的后台工作。
    /// 不缓存失败结果，使之后的调用能够重新下载或读取资源。
    private func load(key: String, source: Source) async -> SVGAMovie? {
        if let entry = entries[key] { return entry.movie }
        let loading: Loading
        if let existing = inFlight[key] {
            loading = existing
        } else {
            let session = session
            let logHandler = logHandler
            let task = Task.detached(priority: .userInitiated) { () -> Entry? in
                do {
                    let data: Data
                    switch source {
                    case .remote(let url):
                        // 损坏的 200 响应也可能进入系统 URLCache；重试必须重新请求，
                        // 由本管理器仅缓存已成功解析的内容。
                        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
                        let (downloaded, response) = try await session.data(for: request)
                        guard let http = response as? HTTPURLResponse,
                              (200..<300).contains(http.statusCode) else { return nil }
                        data = downloaded
                    case .file(let url):
                        let values = try url.resourceValues(forKeys: [.fileSizeKey])
                        guard let size = values.fileSize, size <= Self.resourceLimit else { return nil }
                        data = try Data(contentsOf: url, options: .mappedIfSafe)
                    }
                    // 解码是同步工作：在开始和结束处分别检查取消状态，避免提交迟到结果。
                    guard !Task.isCancelled, data.count <= Self.resourceLimit else { return nil }
                    let movie = try SVGAParser.decode(data)
                    guard !Task.isCancelled else { return nil }
                    return Entry(data: data, movie: movie, cost: Self.cost(data: data, movie: movie))
                } catch {
                    if !Task.isCancelled {
                        logHandler?("SVGA load or decode failed \(key): \(error)")
                    }
                    return nil
                }
            }
            loading = Loading(id: UUID(), generation: generation, task: task)
            inFlight[key] = loading
        }
        let entry = await loading.task.value
        // await 期间可能发生 close 或新的同 key 加载。先检查代次，再核对任务 ID；
        // 多个等待者中只有第一个仍匹配任务表的调用方负责删除任务并写入缓存。
        guard loading.generation == generation else { return nil }
        if inFlight[key]?.id == loading.id {
            inFlight.removeValue(forKey: key)
            if let entry { store(entry, for: key) }
        }
        return Task.isCancelled ? nil : entry?.movie
    }

    /// 先移除同 key 的旧计费，再按写入顺序淘汰，保证账目和实际条目一致。
    private func store(_ entry: Entry, for key: String) {
        if let old = entries.removeValue(forKey: key) { totalBytes -= old.cost }
        order.removeAll { $0 == key }
        // 单个资源超限时仍允许本次播放，但不能留下不受缓存上限约束的解码结果。
        guard entry.cost <= byteLimit else { return }
        // 用减法比较，避免 `totalBytes + entry.cost` 在极端情况下发生整数溢出。
        while totalBytes > byteLimit - entry.cost, let oldest = order.first {
            order.removeFirst()
            if let removed = entries.removeValue(forKey: oldest) { totalBytes -= removed.cost }
        }
        entries[key] = entry
        order.append(key)
        totalBytes += entry.cost
    }

    /// 估算缓存成本：原始文件、可取得 CGImage 的像素、音频和动画结构。
    /// 这里不是精确的堆内存测量；整数运算溢出时使用 Int.max，使资源无法进入缓存。
    private nonisolated static func cost(data: Data, movie: SVGAMovie) -> Int {
        var total = data.count
        func add(_ amount: Int) {
            let (sum, overflow) = total.addingReportingOverflow(amount)
            total = overflow ? Int.max : sum
        }
        func addItems(_ count: Int, stride: Int) {
            let (bytes, overflow) = count.multipliedReportingOverflow(by: stride)
            add(overflow ? Int.max : bytes)
        }
        for image in movie.images.values {
            if let cgImage = image.cgImage {
                let (bytes, overflow) = cgImage.bytesPerRow.multipliedReportingOverflow(by: cgImage.height)
                add(overflow ? Int.max : bytes)
            }
        }
        for audio in movie.audios.values { add(audio.count) }
        // 结构体、形状和路径也会留在内存，不能只计算图片与原始文件。
        for sprite in movie.sprites {
            add(sprite.imageKey.utf8.count)
            addItems(sprite.frames.count, stride: MemoryLayout<SVGAFrame>.stride)
            for frame in sprite.frames {
                add(frame.clipPath.utf8.count)
                addItems(frame.shapes.count, stride: MemoryLayout<SVGAShape>.stride)
                for shape in frame.shapes {
                    if case .path(let path) = shape.kind { add(path.utf8.count) }
                    addItems(shape.style.lineDash.count, stride: MemoryLayout<Double>.stride)
                }
            }
        }
        return total
    }
}
