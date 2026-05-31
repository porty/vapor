import Foundation
import GDKit

// Headless harness for the full engine loop:
//   gdsmoke <serverBaseURL> <entryId> [installRoot]
// Downloads, verifies, extracts, records, and launches the game, printing each step.

let args = CommandLine.arguments
guard args.count >= 3, let api = APIClient(baseURLString: args[1]) else {
    FileHandle.standardError.write(Data("usage: gdsmoke <serverBaseURL> <entryId> [installRoot]\n".utf8))
    exit(2)
}
let entryId = args[2]
let root = URL(fileURLWithPath: args.count >= 4 ? args[3]
               : NSTemporaryDirectory() + "gdsmoke-\(UUID().uuidString)", isDirectory: true)

func log(_ s: String) { print("• \(s)") }

do {
    log("server \(args[1]), entry \(entryId)")
    log("install root \(root.path)")

    let entry = try await api.entry(id: entryId)
    log("fetched: \(entry.title) \(entry.version) [\(entry.os)/\(entry.arch)] artifact=\(entry.artifact.format) \(entry.artifact.sizeBytes)B")

    let store = InstallStore(root: root)
    let installer = Installer(api: api, store: store)

    log("installing…")
    let meter = ProgressMeter()
    let poll = Task {
        var lastBucket = -1
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(250))
            let (written, total) = meter.snapshot()
            guard total > 0 else { continue }
            let bucket = Int(Double(written) / Double(total) * 4)   // quarter steps
            if bucket != lastBucket { lastBucket = bucket; log("  download \(bucket * 25)%") }
        }
    }
    let record = try await installer.install(entry, meter: meter)
    poll.cancel()
    log("verified sha256 + extracted to \(record.installPath)")
    if record.setupCompletedAt != nil { log("setup completed") }

    // Launch (capture output to a temp file so we can show it).
    let outFile = root.appendingPathComponent("launch.out")
    let launcher = Launcher()
    log("launching \(record.launch.executable)…")
    let proc = try launcher.launch(record: record, program: record.launch, outputFile: outFile)
    proc.waitUntilExit()
    let out = (try? String(contentsOf: outFile, encoding: .utf8)) ?? ""
    log("exit status \(proc.terminationStatus)")
    if !out.isEmpty { log("output: \(out.trimmingCharacters(in: .whitespacesAndNewlines))") }

    log("OK")
} catch {
    FileHandle.standardError.write(Data("FAILED: \(error.localizedDescription)\n".utf8))
    exit(1)
}
