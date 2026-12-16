import Foundation

/// Bundle version and display metadata for Perglasses, with deterministic fallback outside an app bundle.
public struct AppVersionInfo: Equatable, Sendable {
    public static let fallbackName = "Perglasses"
    public static let fallbackShortVersion = "0.5.5"
    public static let fallbackBuild = "11"

    public let name: String
    public let shortVersion: String
    public let build: String

    public init(bundle: Bundle = .main) {
        let info = bundle.infoDictionary
        self.init(
            name: Self.nonEmpty(info?["CFBundleDisplayName"] as? String)
                ?? Self.nonEmpty(info?["CFBundleName"] as? String)
                ?? Self.fallbackName,
            shortVersion: Self.nonEmpty(info?["CFBundleShortVersionString"] as? String)
                ?? Self.fallbackShortVersion,
            build: Self.nonEmpty(info?["CFBundleVersion"] as? String)
                ?? Self.fallbackBuild
        )
    }

    public init(name: String = Self.fallbackName, shortVersion: String, build: String) {
        self.name = name
        self.shortVersion = shortVersion
        self.build = build
    }

    /// Human-readable version line, e.g. `"Version 0.5.5 (11)"`.
    public var displayVersion: String {
        "Version \(shortVersion) (\(build))"
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else { return nil }
        return trimmed
    }
}
