import Foundation

public final class RollingFileLog: Sendable {
    private static let queue = DispatchQueue(label: "com.rollingfilelog.files", qos: .utility)
    // The same queue serializes access to the formatter and each log file.
    private static let filenameDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter
    }()
    private let configuration: RollingLogConfiguration
    public let logDirectory: URL

    public init(configuration: RollingLogConfiguration = .init()) {
        self.configuration = configuration
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        logDirectory = base.appendingPathComponent(configuration.directoryName, isDirectory: true)
    }

    public func write(_ line: String, date: Date = Date()) {
        Self.queue.async { [self] in
            let fileManager = FileManager.default
            try? fileManager.createDirectory(at: logDirectory, withIntermediateDirectories: true)
            let url = logURL(for: date)
            let data = Data((line + "\n").utf8)
            if let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
            } else {
                try? data.write(to: url, options: .atomic)
            }
            let size = (try? fileManager.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
            if size > configuration.maxFileSize {
                try? fileManager.removeItem(at: url)
            }
        }
    }

    public func purgeExpired(now: Date = Date()) {
        Self.queue.async { [self] in
            let fileManager = FileManager.default
            let keys: Set<URLResourceKey> = [.contentModificationDateKey]
            guard let files = try? fileManager.contentsOfDirectory(at: logDirectory, includingPropertiesForKeys: Array(keys)) else { return }
            let deadline = now.addingTimeInterval(-TimeInterval(configuration.retentionDays) * 24 * 3_600)
            for file in files {
                let modified = (try? file.resourceValues(forKeys: keys).contentModificationDate) ?? now
                if modified < deadline { try? fileManager.removeItem(at: file) }
            }
        }
    }

    public func recentLines(limit: Int = 400) -> [String] {
        guard limit > 0 else { return [] }
        return Self.queue.sync {
            let url = logURL(for: Date())
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
            return text.split(separator: "\n", omittingEmptySubsequences: true).suffix(limit).map(String.init)
        }
    }

    private func logURL(for date: Date) -> URL {
        let day = Self.filenameDateFormatter.string(from: date)
        return logDirectory.appendingPathComponent("\(configuration.filePrefix)-\(day).log")
    }
}
