import Foundation
import os

public enum LogLevel: Int, Comparable, Sendable {
    case debug = 0
    case info = 1
    case warning = 2
    case error = 3

    public var label: String {
        switch self {
        case .debug: "D"
        case .info: "I"
        case .warning: "W"
        case .error: "E"
        }
    }

    public static func < (lhs: LogLevel, rhs: LogLevel) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

public struct AppLogger: Sendable {
    public let minimumLevel: LogLevel
    public let isConsoleEnabled: Bool
    private let subsystem: String
    private let fileLog: RollingFileLog

    public init(configuration: RollingLogConfiguration = .init(), flavor: FlavorType, fileLog: RollingFileLog? = nil) {
        minimumLevel = flavor == .develop ? .debug : .info
        isConsoleEnabled = flavor == .develop
        subsystem = configuration.subsystem
        self.fileLog = fileLog ?? RollingFileLog(configuration: configuration)
    }

    public func debug(tag: String, _ message: @autoclosure () -> String, file: String = #fileID, line: Int = #line) {
        write(.debug, tag: tag, message(), file: file, line: line)
    }

    public func info(tag: String, _ message: @autoclosure () -> String, file: String = #fileID, line: Int = #line) {
        write(.info, tag: tag, message(), file: file, line: line)
    }

    public func warning(tag: String, _ message: @autoclosure () -> String, file: String = #fileID, line: Int = #line) {
        write(.warning, tag: tag, message(), file: file, line: line)
    }

    public func error(tag: String, _ message: @autoclosure () -> String, error: Error? = nil, file: String = #fileID, line: Int = #line) {
        var text = message()
        if let error { text += " | error: \(error.localizedDescription)" }
        write(.error, tag: tag, text, file: file, line: line)
    }

    private func write(_ level: LogLevel, tag: String, _ message: String, file: String, line: Int) {
        guard level >= minimumLevel else { return }
        let timestamp = ISO8601DateFormatter()
        timestamp.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let location = "\((file as NSString).lastPathComponent):\(line)"
        let output = "[\(timestamp.string(from: Date()))] [\(level.label)] [\(tag)] \(message) (\(location))"
        if isConsoleEnabled {
            print(output)
            let logger = Logger(subsystem: subsystem, category: tag)
            switch level {
            case .debug: logger.debug("\(message, privacy: .public)")
            case .info: logger.info("\(message, privacy: .public)")
            case .warning: logger.warning("\(message, privacy: .public)")
            case .error: logger.error("\(message, privacy: .public)")
            }
        }
        fileLog.write(output)
    }
}
