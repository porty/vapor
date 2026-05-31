import Foundation
import CryptoKit

// MARK: - Process helper

@discardableResult
func runProcess(_ launchPath: String, _ args: [String],
                cwd: URL? = nil, env: [String: String]? = nil) throws -> (status: Int32, output: String) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: launchPath)
    p.arguments = args
    if let cwd { p.currentDirectoryURL = cwd }
    if let env { p.environment = ProcessInfo.processInfo.environment.merging(env) { _, new in new } }
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = pipe
    try p.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return (p.terminationStatus, String(data: data, encoding: .utf8) ?? "")
}

// MARK: - Hashing

public func sha256Hex(ofFileAt url: URL) throws -> String {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    var hasher = SHA256()
    while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
        hasher.update(data: chunk)
    }
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
}

// MARK: - Installer

public struct Installer: Sendable {
    public let api: APIClient
    public let store: InstallStore
    public let compat: CompatibilityPrefs?

    public init(api: APIClient, store: InstallStore, compat: CompatibilityPrefs? = nil) {
        self.api = api; self.store = store; self.compat = compat
    }

    /// Full loop: download (resumable) → verify sha256 → extract → fixups → record → run setup once.
    public func install(_ entry: CatalogEntry, progress: @escaping (Double) -> Void) async throws -> InstallRecord {
        try store.ensureLayout()
        let part = store.partURL(for: entry.id)

        try await download(from: api.artifactURL(id: entry.id), to: part,
                           expectedSize: entry.artifact.sizeBytes, progress: progress)

        let got = try sha256Hex(ofFileAt: part)
        guard got.caseInsensitiveCompare(entry.artifact.sha256) == .orderedSame else {
            try? FileManager.default.removeItem(at: part)
            throw GDError.checksumMismatch(expected: entry.artifact.sha256, got: got)
        }

        let installPath = store.installPath(for: entry)
        try extract(part: part, format: entry.artifact.format, install: entry.install, to: installPath)

        clearQuarantine(installPath)
        setExecutable(installPath, entry.launch.executable)
        if let s = entry.setup { setExecutable(installPath, s.executable) }
        try? FileManager.default.removeItem(at: part)

        var record = InstallRecord(from: entry, installPath: installPath.path)
        try store.save(record)

        if let setup = entry.setup {
            try runSetupOnce(&record, setup: setup)
        }
        return record
    }

    /// Run an entry's setup program once, recording completion. Safe to call repeatedly;
    /// the UI's "Run setup again" path passes force=true.
    public func runSetupOnce(_ record: inout InstallRecord, setup: Program, force: Bool = false) throws {
        if record.setupCompletedAt != nil && !force { return }
        let launcher = Launcher(compat: compat)
        let p = try launcher.launch(record: record, program: setup)
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            throw GDError.extraction("setup exited with status \(p.terminationStatus)")
        }
        record.setupCompletedAt = Date()
        try store.save(record)
    }

    // MARK: download (resumable via Range)

    private func download(from url: URL, to part: URL, expectedSize: Int64,
                          progress: @escaping (Double) -> Void) async throws {
        let fm = FileManager.default
        var existing: Int64 = 0
        if let n = try? fm.attributesOfItem(atPath: part.path)[.size] as? Int64 { existing = n }

        var req = URLRequest(url: url)
        if existing > 0 { req.setValue("bytes=\(existing)-", forHTTPHeaderField: "Range") }

        let (bytes, resp) = try await URLSession.shared.bytes(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw GDError.http("artifact download failed")
        }
        let resuming = http.statusCode == 206 && existing > 0
        if !resuming {
            existing = 0
            fm.createFile(atPath: part.path, contents: nil)
        }
        let handle = try FileHandle(forWritingTo: part)
        if resuming { try handle.seekToEnd() }
        defer { try? handle.close() }

        let total = expectedSize > 0 ? expectedSize : existing + max(http.expectedContentLength, 0)
        var written = existing
        var buffer = Data()
        buffer.reserveCapacity(1 << 16)

        for try await byte in bytes {
            buffer.append(byte)
            if buffer.count >= (1 << 16) {
                try handle.write(contentsOf: buffer)
                written += Int64(buffer.count)
                buffer.removeAll(keepingCapacity: true)
                if total > 0 { progress(min(1.0, Double(written) / Double(total))) }
            }
        }
        if !buffer.isEmpty {
            try handle.write(contentsOf: buffer)
            written += Int64(buffer.count)
        }
        progress(1.0)
    }

    // MARK: extract

    private func extract(part: URL, format: String, install: Install, to installPath: URL) throws {
        let fm = FileManager.default
        let parent = installPath.deletingLastPathComponent()
        let tmp = parent.appendingPathComponent(".extract-\(UUID().uuidString)", isDirectory: true)
        try? fm.removeItem(at: tmp)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        let result: (status: Int32, output: String)
        switch format {
        case "zip":
            result = try runProcess("/usr/bin/ditto", ["-x", "-k", part.path, tmp.path])
        case "tar.gz":
            result = try runProcess("/usr/bin/tar", ["-xzf", part.path, "-C", tmp.path])
        case "tar.zst":
            result = try runProcess("/usr/bin/tar", ["--zstd", "-xf", part.path, "-C", tmp.path])
        default:
            throw GDError.extraction("unsupported format \(format)")
        }
        guard result.status == 0 else {
            throw GDError.extraction(result.output.isEmpty ? "tool exited \(result.status)" : result.output)
        }

        // Determine the directory to promote, honoring stripTopLevelDir.
        var source = tmp
        if install.stripTopLevelDir == true {
            let items = (try? fm.contentsOfDirectory(at: tmp, includingPropertiesForKeys: [.isDirectoryKey]))?
                .filter { !$0.lastPathComponent.hasPrefix(".") } ?? []
            if items.count == 1,
               (try? items[0].resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                source = items[0]
            }
        }

        try? fm.removeItem(at: installPath)
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        try fm.moveItem(at: source, to: installPath)
    }

    // MARK: macOS / exec fixups

    private func clearQuarantine(_ path: URL) {
        // Best-effort: remove Gatekeeper quarantine xattr recursively.
        _ = try? runProcess("/usr/bin/xattr", ["-dr", "com.apple.quarantine", path.path])
    }

    private func setExecutable(_ installPath: URL, _ relExecutable: String) {
        let exe = installPath.appendingPathComponent(relExecutable)
        guard FileManager.default.fileExists(atPath: exe.path) else { return }
        _ = try? runProcess("/bin/chmod", ["+x", exe.path])
    }
}
