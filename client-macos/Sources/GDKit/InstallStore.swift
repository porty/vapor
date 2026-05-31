import Foundation

/// Local record of an installed game. Self-sufficient so games can be listed/launched/
/// removed entirely offline (SPEC: first-class offline support).
public struct InstallRecord: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var version: String
    public var os: String
    public var arch: String
    public var sha256: String
    public var installPath: String
    public var installedAt: Date
    public var setupCompletedAt: Date?
    public var launch: Program
    public var setup: Program?
    public var saveData: [String]?

    public init(from entry: CatalogEntry, installPath: String) {
        self.id = entry.id
        self.title = entry.title
        self.version = entry.version
        self.os = entry.os
        self.arch = entry.arch
        self.sha256 = entry.artifact.sha256
        self.installPath = installPath
        self.installedAt = Date()
        self.setupCompletedAt = nil
        self.launch = entry.launch
        self.setup = entry.setup
        self.saveData = entry.install.saveData
    }
}

/// Manages the per-machine install directory layout:
///   <root>/apps/<subdir>     extracted contents
///   <root>/.meta/<id>.json   install records
///   <root>/downloads/<id>.part  in-progress downloads
public struct InstallStore: Sendable {
    public let root: URL

    public init(root: URL) { self.root = root }

    public var appsDir: URL { root.appendingPathComponent("apps", isDirectory: true) }
    public var metaDir: URL { root.appendingPathComponent(".meta", isDirectory: true) }
    public var downloadsDir: URL { root.appendingPathComponent("downloads", isDirectory: true) }

    public func ensureLayout() throws {
        for d in [appsDir, metaDir, downloadsDir] {
            try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        }
    }

    public func installPath(for entry: CatalogEntry) -> URL {
        appsDir.appendingPathComponent(entry.installSubdir, isDirectory: true)
    }

    public func partURL(for id: String) -> URL {
        downloadsDir.appendingPathComponent(id + ".part")
    }

    private func metaFile(_ id: String) -> URL {
        metaDir.appendingPathComponent(id + ".json")
    }

    public func save(_ record: InstallRecord) throws {
        try FileManager.default.createDirectory(at: metaDir, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        try enc.encode(record).write(to: metaFile(record.id), options: .atomic)
    }

    public func record(_ id: String) -> InstallRecord? {
        guard let data = try? Data(contentsOf: metaFile(id)) else { return nil }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return try? dec.decode(InstallRecord.self, from: data)
    }

    public func allRecords() -> [InstallRecord] {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: metaDir, includingPropertiesForKeys: nil) else { return [] }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return files
            .filter { $0.pathExtension == "json" }
            .compactMap { try? dec.decode(InstallRecord.self, from: Data(contentsOf: $0)) }
            .sorted { $0.title.lowercased() < $1.title.lowercased() }
    }

    /// Uninstall: removes the installed contents and the record. (saveData is not yet
    /// preserved — SPEC defers that.)
    public func remove(_ id: String) throws {
        if let rec = record(id) {
            try? FileManager.default.removeItem(at: URL(fileURLWithPath: rec.installPath))
        }
        try? FileManager.default.removeItem(at: metaFile(id))
        try? FileManager.default.removeItem(at: partURL(for: id))
    }
}
