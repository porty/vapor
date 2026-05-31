import Foundation

// MARK: - Catalog DTOs (mirror openapi.yaml CatalogEntry / game.schema.json)

public struct Program: Codable, Hashable, Sendable {
    public var executable: String
    public var args: [String]?
    public var workingDir: String?
    public var env: [String: String]?
    public var macAppBundle: String?
}

public struct Artifact: Codable, Hashable, Sendable {
    public var kind: String
    public var file: String
    public var format: String        // "zip" | "tar.gz" | "tar.zst"
    public var sizeBytes: Int64
    public var sha256: String
}

public struct Install: Codable, Hashable, Sendable {
    public var strategy: String
    public var stripTopLevelDir: Bool?
    public var subdir: String?
    public var saveData: [String]?
}

public struct CatalogEntry: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var gameKey: String?
    public var title: String
    public var version: String
    public var os: String            // "windows" | "macos" | "linux"
    public var arch: String          // "amd64" | "arm64" | "any"
    public var summary: String?
    public var description: String?
    public var categories: [String]?
    public var coverImage: String?   // path for GET /media/{path}
    public var screenshots: [String]?
    public var publishedAt: String?
    public var artifact: Artifact
    public var install: Install
    public var launch: Program
    public var setup: Program?

    /// Folder name used under <installRoot>/apps.
    public var installSubdir: String { install.subdir?.isEmpty == false ? install.subdir! : id }
    /// Whether this build runs natively on the current machine OS.
    public var isNative: Bool { os == Platform.os }
}

public struct Catalog: Codable, Sendable {
    public var entries: [CatalogEntry]
}

// MARK: - Platform

public enum Platform {
    public static let os = "macos"
    public static var arch: String {
        #if arch(arm64)
        return "arm64"
        #else
        return "amd64"
        #endif
    }
}

// MARK: - Errors

public enum GDError: LocalizedError {
    case http(String)
    case checksumMismatch(expected: String, got: String)
    case extraction(String)
    case notInstalled(String)

    public var errorDescription: String? {
        switch self {
        case .http(let m): return "Network error: \(m)"
        case .checksumMismatch(let e, let g): return "Checksum mismatch (expected \(e.prefix(12))…, got \(g.prefix(12))…)"
        case .extraction(let m): return "Extraction failed: \(m)"
        case .notInstalled(let id): return "Not installed: \(id)"
        }
    }
}
