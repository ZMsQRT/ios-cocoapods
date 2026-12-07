import Foundation

public struct RollingLogConfiguration: Sendable {
    public let directoryName: String
    public let filePrefix: String
    public let subsystem: String
    public let maxFileSize: Int
    public let retentionDays: Int
    public let flavorArgumentKey: String
    public let flavorEnvironmentKey: String

    public init(
        directoryName: String = "Logs",
        filePrefix: String = "app",
        subsystem: String = Bundle.main.bundleIdentifier ?? "com.rollingfilelog",
        maxFileSize: Int = 2 * 1024 * 1024,
        retentionDays: Int = 7,
        flavorArgumentKey: String = "-LogFlavor",
        flavorEnvironmentKey: String = "LOG_FLAVOR"
    ) {
        self.directoryName = directoryName
        self.filePrefix = filePrefix
        self.subsystem = subsystem
        self.maxFileSize = maxFileSize
        self.retentionDays = retentionDays
        self.flavorArgumentKey = flavorArgumentKey
        self.flavorEnvironmentKey = flavorEnvironmentKey
    }
}

public enum FlavorType: String, CaseIterable, Sendable {
    case develop
    case production

    public var displayName: String { rawValue }
}

public enum FlavorResolver {
    public static func resolve(
        configuration: RollingLogConfiguration,
        launchArguments: [String] = ProcessInfo.processInfo.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        legacyEnvironmentValue: String? = nil,
        isDebug: Bool
    ) -> FlavorType {
        let argumentValue = launchArguments.firstIndex(of: configuration.flavorArgumentKey)
            .flatMap { launchArguments.dropFirst($0 + 1).first }
        return resolve(
            argumentValue: argumentValue,
            environmentValue: environment[configuration.flavorEnvironmentKey],
            legacyEnvironmentValue: legacyEnvironmentValue,
            isDebug: isDebug
        )
    }

    public static func resolve(
        argumentValue: String?,
        environmentValue: String?,
        legacyEnvironmentValue: String? = nil,
        isDebug: Bool
    ) -> FlavorType {
        for value in [argumentValue, environmentValue, legacyEnvironmentValue].compactMap({ $0 }) {
            let name = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if let flavor = FlavorType(rawValue: name) { return flavor }
        }
        return isDebug ? .develop : .production
    }
}
