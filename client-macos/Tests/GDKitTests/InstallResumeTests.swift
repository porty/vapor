import XCTest
@testable import GDKit

/// Exercises the artifact download path end-to-end against a loopback server, with the
/// emphasis on resume: a partial `.part` already on disk must be folded into the SHA-256
/// hash so a 206-resumed download still verifies. Since the install only succeeds when
/// the inline hash matches, a passing install is the assertion that resume + seeding work.
final class InstallResumeTests: XCTestCase {
    private var tmp: URL!

    override func setUpWithError() throws {
        tmp = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("gdkit-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmp)
    }

    // MARK: resume

    func testResumesPartialDownloadAndVerifies() async throws {
        let fixture = try makeArtifact()
        let payload = try Data(contentsOf: fixture.url)

        let server = try RangeHTTPServer(payload: payload)
        let port = try server.start()
        defer { server.stop() }

        let store = InstallStore(root: tmp.appendingPathComponent("root", isDirectory: true))
        try store.ensureLayout()

        // Simulate an interrupted prior download: write a real prefix of the artifact.
        let prefixLen = payload.count / 2
        XCTAssertGreaterThan(prefixLen, 0)
        XCTAssertLessThan(prefixLen, payload.count)
        try payload.prefix(prefixLen).write(to: store.partURL(for: fixture.id))

        let entry = try fixture.entry()
        let installer = Installer(api: client(port: port), store: store)
        let record = try await installer.install(entry) { _ in }

        XCTAssertTrue(server.servedPartial, "server should have answered a Range request with 206")
        XCTAssertEqual(record.id, fixture.id)
        XCTAssertEqual(record.sha256, fixture.sha256)
        try assertExtracted(at: record.installPath)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.partURL(for: fixture.id).path),
                       ".part should be deleted after a successful install")
    }

    /// If the server refuses the Range and returns the full body (200), the client must
    /// discard the stale prefix and re-hash the complete stream from scratch.
    func testServerRefusingRangeReHashesFromScratch() async throws {
        let fixture = try makeArtifact()
        let payload = try Data(contentsOf: fixture.url)

        let server = try RangeHTTPServer(payload: payload)
        server.ignoreRange = true
        let port = try server.start()
        defer { server.stop() }

        let store = InstallStore(root: tmp.appendingPathComponent("root", isDirectory: true))
        try store.ensureLayout()
        // Stale/garbage prefix that must be thrown away, not folded into the hash.
        try Data("stale leftover bytes".utf8).write(to: store.partURL(for: fixture.id))

        let record = try await Installer(api: client(port: port), store: store).install(try fixture.entry()) { _ in }

        XCTAssertFalse(server.servedPartial)
        XCTAssertEqual(record.sha256, fixture.sha256)
        try assertExtracted(at: record.installPath)
    }

    /// Baseline: a clean download (no prior `.part`) verifies via the inline hash.
    func testFreshDownloadVerifiesAndExtracts() async throws {
        let fixture = try makeArtifact()
        let server = try RangeHTTPServer(payload: try Data(contentsOf: fixture.url))
        let port = try server.start()
        defer { server.stop() }

        let store = InstallStore(root: tmp.appendingPathComponent("root", isDirectory: true))
        let record = try await Installer(api: client(port: port), store: store).install(try fixture.entry()) { _ in }

        XCTAssertEqual(record.sha256, fixture.sha256)
        try assertExtracted(at: record.installPath)
    }

    // MARK: helpers

    private func client(port: UInt16) -> APIClient {
        APIClient(baseURL: URL(string: "http://127.0.0.1:\(port)")!)
    }

    private func assertExtracted(at installPath: String) throws {
        let hello = URL(fileURLWithPath: installPath).appendingPathComponent("hello.txt")
        XCTAssertTrue(FileManager.default.fileExists(atPath: hello.path), "extracted payload missing")
        XCTAssertEqual(try String(contentsOf: hello, encoding: .utf8), "hello resume\n")
    }

    /// Build a real `tar.gz` artifact containing a single top-level dir (so the install's
    /// `stripTopLevelDir` collapses it), and return its id + sha256 + a JSON-decoded entry.
    private func makeArtifact() throws -> Artifact {
        let id = "resume-game-1.0.0-macos-amd64"
        let src = tmp.appendingPathComponent("src-\(UUID().uuidString)", isDirectory: true)
        let top = src.appendingPathComponent("GameTop", isDirectory: true)
        try FileManager.default.createDirectory(at: top, withIntermediateDirectories: true)
        try "hello resume\n".write(to: top.appendingPathComponent("hello.txt"), atomically: true, encoding: .utf8)
        try "#!/bin/sh\necho hi\n".write(to: top.appendingPathComponent("run.sh"), atomically: true, encoding: .utf8)

        let archive = tmp.appendingPathComponent("\(id).tar.gz")
        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tar.arguments = ["-czf", archive.path, "-C", src.path, "GameTop"]
        try tar.run()
        tar.waitUntilExit()
        guard tar.terminationStatus == 0 else { throw GDTestError("tar failed (\(tar.terminationStatus))") }

        let sha = try sha256Hex(ofFileAt: archive)
        let size = (try FileManager.default.attributesOfItem(atPath: archive.path)[.size] as? Int64) ?? 0
        return Artifact(id: id, url: archive, sha256: sha, sizeBytes: size)
    }

    /// Test fixture for one artifact; builds the matching `CatalogEntry` via JSON decode
    /// (the entry's memberwise init is internal to GDKit).
    struct Artifact {
        let id: String
        let url: URL
        let sha256: String
        let sizeBytes: Int64

        func entry() throws -> CatalogEntry {
            let json = """
            {
              "id": "\(id)",
              "title": "Resume Game",
              "version": "1.0.0",
              "os": "macos",
              "arch": "amd64",
              "artifact": { "kind": "package", "file": "\(id).tar.gz", "format": "tar.gz",
                            "sizeBytes": \(sizeBytes), "sha256": "\(sha256)" },
              "install": { "strategy": "extract", "stripTopLevelDir": true },
              "launch": { "executable": "run.sh" }
            }
            """
            return try JSONDecoder().decode(CatalogEntry.self, from: Data(json.utf8))
        }
    }
}
