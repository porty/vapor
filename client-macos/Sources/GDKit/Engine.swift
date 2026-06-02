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

// MARK: - Progress metering

/// Thread-safe byte counter shared between the download (writer, on a background task)
/// and a UI sampler (reader, on a timer). The download updates counts cheaply per chunk;
/// the sampler reads snapshots on a fixed cadence to derive rate/duration, so the display
/// keeps ticking — and the rate decays toward zero — even while bytes stall.
public final class ProgressMeter: @unchecked Sendable {
    private let lock = NSLock()
    private var _written: Int64 = 0
    private var _total: Int64 = 0

    public init() {}

    public func set(written: Int64, total: Int64) {
        lock.lock(); _written = written; _total = total; lock.unlock()
    }

    /// Latest `(bytesWritten, totalBytes)`. `total` is 0 until the response is known.
    public func snapshot() -> (written: Int64, total: Int64) {
        lock.lock(); defer { lock.unlock() }
        return (_written, _total)
    }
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
    public func install(_ entry: CatalogEntry, meter: ProgressMeter? = nil) async throws -> InstallRecord {
        try store.ensureLayout()
        let part = store.partURL(for: entry.id)

        // The download hashes bytes as they are written, so verification needs no
        // second read-back pass over the completed file.
        let got = try await download(from: api.artifactURL(id: entry.id), to: part,
                                     expectedSize: entry.artifact.sizeBytes, meter: meter)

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

    /// Streams the artifact to `part` and returns its SHA-256 hex digest, computed
    /// incrementally as bytes are written so the caller needs no second read pass.
    /// Resumable: if a partial `.part` exists we request `Range:` and seed the hasher
    /// with the bytes already on disk before appending. Consumes `Data` chunks (via a
    /// `URLSessionDataDelegate`) rather than `URLSession.bytes`' one-byte-at-a-time
    /// iteration, which is the dominant cost on large artifacts.
    private func download(from url: URL, to part: URL, expectedSize: Int64,
                          meter: ProgressMeter?) async throws -> String {
        let fm = FileManager.default
        var existing: Int64 = 0
        if let n = try? fm.attributesOfItem(atPath: part.path)[.size] as? Int64 { existing = n }

        var req = URLRequest(url: url)
        if existing > 0 { req.setValue("bytes=\(existing)-", forHTTPHeaderField: "Range") }

        let streamer = DownloadStreamer()
        let session = URLSession(configuration: .default, delegate: streamer, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.dataTask(with: req)
        streamer.attach(task)
        task.resume()

        let http = try await streamer.response()
        guard (200...299).contains(http.statusCode) else {
            throw GDError.http("artifact download failed")
        }

        var hasher = SHA256()
        let resuming = http.statusCode == 206 && existing > 0
        if resuming {
            // Fold the already-downloaded prefix into the hash before appending more.
            let rh = try FileHandle(forReadingFrom: part)
            defer { try? rh.close() }
            while let chunk = try rh.read(upToCount: 1 << 20), !chunk.isEmpty {
                hasher.update(data: chunk)
            }
        } else {
            existing = 0
            fm.createFile(atPath: part.path, contents: nil)
        }

        let handle = try FileHandle(forWritingTo: part)
        if resuming { try handle.seekToEnd() }
        defer { try? handle.close() }

        let total = expectedSize > 0 ? expectedSize : existing + max(http.expectedContentLength, 0)
        var written = existing
        meter?.set(written: written, total: total)   // seed (resume offset, if any)

        for try await chunk in streamer.chunks {
            hasher.update(data: chunk)
            try handle.write(contentsOf: chunk)
            written += Int64(chunk.count)
            streamer.consumed(chunk.count)   // release backpressure as bytes hit disk
            meter?.set(written: written, total: total)
        }
        meter?.set(written: max(written, total), total: total)
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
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

// MARK: - Chunked download bridge

/// Bridges `URLSessionDataDelegate` callbacks to async values: `response()` resolves
/// once headers arrive, and `chunks` yields the body as `Data` blocks in order.
/// Using delegate callbacks (rather than `URLSession.bytes`) lets us consume the body
/// in network-sized chunks instead of iterating one `UInt8` per `await`.
///
/// Backpressure: the stream itself is unbounded (dropping download bytes is not an
/// option), so instead we track how many received-but-not-yet-written bytes are queued
/// and `suspend()` the data task past `highWater`, resuming it once the consumer drains
/// below `lowWater`. This bounds memory on a fast network + slow disk.
private final class DownloadStreamer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    let chunks: AsyncThrowingStream<Data, Error>
    private let chunkContinuation: AsyncThrowingStream<Data, Error>.Continuation

    private let lock = NSLock()
    private var pendingResponse: Result<HTTPURLResponse, Error>?
    private var responseContinuation: CheckedContinuation<HTTPURLResponse, Error>?

    private weak var task: URLSessionDataTask?
    private var queuedBytes = 0
    private var suspended = false
    private let highWater = 8 << 20
    private let lowWater = 2 << 20

    override init() {
        var cont: AsyncThrowingStream<Data, Error>.Continuation!
        chunks = AsyncThrowingStream { cont = $0 }   // unbounded: never drop body bytes
        chunkContinuation = cont
        super.init()
    }

    /// The data task whose flow we throttle. Set before `resume()`.
    func attach(_ task: URLSessionDataTask) { self.task = task }

    /// Called by the consumer after a chunk is written to disk, so a suspended task can
    /// resume once the backlog has drained.
    func consumed(_ byteCount: Int) {
        lock.lock(); defer { lock.unlock() }
        queuedBytes -= byteCount
        if suspended && queuedBytes <= lowWater {
            suspended = false
            task?.resume()
        }
    }

    /// The HTTP response headers, awaited before the body is read.
    func response() async throws -> HTTPURLResponse {
        try await withCheckedThrowingContinuation { cont in
            lock.lock(); defer { lock.unlock() }
            if let pending = pendingResponse {
                cont.resume(with: pending)
            } else {
                responseContinuation = cont
            }
        }
    }

    private func resolveResponse(_ result: Result<HTTPURLResponse, Error>) {
        lock.lock(); defer { lock.unlock() }
        guard pendingResponse == nil else { return }
        pendingResponse = result
        responseContinuation?.resume(with: result)
        responseContinuation = nil
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        if let http = response as? HTTPURLResponse {
            resolveResponse(.success(http))
        } else {
            resolveResponse(.failure(GDError.http("non-HTTP response")))
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        chunkContinuation.yield(data)
        lock.lock(); defer { lock.unlock() }
        queuedBytes += data.count
        if !suspended && queuedBytes >= highWater {
            suspended = true
            dataTask.suspend()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            // Surface a pre-body failure to anyone still awaiting the response.
            resolveResponse(.failure(error))
            chunkContinuation.finish(throwing: error)
        } else {
            chunkContinuation.finish()
        }
    }
}
