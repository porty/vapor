import Foundation

// MARK: - Persistent client configuration (SPEC §11)

public struct ServerConfig: Codable, Hashable, Identifiable, Sendable {
    public var name: String
    public var baseUrl: String
    public var adminToken: String?

    public var id: String { baseUrl }
    public init(name: String, baseUrl: String, adminToken: String? = nil) {
        self.name = name; self.baseUrl = baseUrl; self.adminToken = adminToken
    }
}

public struct CatalogPrefs: Codable, Hashable, Sendable {
    public var showForeignOsGames: Bool = true
    public var nativeOnly: Bool = false
    public init() {}
}

public struct CompatibilityPrefs: Codable, Hashable, Sendable {
    public var enabled: Bool = true
    public var tool: String = "whiskey"     // "wine" | "whiskey" | custom
    public var toolPath: String? = nil       // nil = resolve on PATH
    public var prefixDir: String? = nil       // nil = <data-dir>/prefix
    public init() {}
}

public struct AppConfig: Codable, Sendable {
    public var servers: [ServerConfig] = []
    public var installRoot: String? = nil    // nil = OS default
    public var catalog: CatalogPrefs = .init()
    public var compatibility: CompatibilityPrefs = .init()
    public init() {}
}

// MARK: - Paths & persistence

public enum Paths {
    /// ~/Library/Application Support/GameDistribution
    public static var appSupport: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("GameDistribution", isDirectory: true)
    }

    public static var configFile: URL { appSupport.appendingPathComponent("config.json") }

    /// Install root: explicit override, else the app-support dir.
    public static func installRoot(_ override: String?) -> URL {
        if let override, !override.isEmpty { return URL(fileURLWithPath: override, isDirectory: true) }
        return appSupport
    }

    /// Default Wine/compat prefix when not overridden.
    public static func defaultPrefixDir(installRoot: URL) -> URL {
        installRoot.appendingPathComponent("prefix", isDirectory: true)
    }
}

public enum ConfigStore {
    public static func load() -> AppConfig {
        guard let data = try? Data(contentsOf: Paths.configFile),
              let cfg = try? JSONDecoder().decode(AppConfig.self, from: data)
        else { return AppConfig() }
        return cfg
    }

    public static func save(_ config: AppConfig) throws {
        try FileManager.default.createDirectory(at: Paths.appSupport, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(config).write(to: Paths.configFile, options: .atomic)
    }
}
