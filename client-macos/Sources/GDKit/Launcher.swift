import Foundation

/// Launches installed games. Native macOS builds run directly (or via `open` for .app
/// bundles); foreign-OS builds are wrapped through a configured compatibility layer.
public struct Launcher: Sendable {
    public let compat: CompatibilityPrefs?

    public init(compat: CompatibilityPrefs? = nil) { self.compat = compat }

    /// True when a foreign-OS game could be launched (compat enabled and the tool resolvable).
    public func canRunForeign() -> Bool {
        guard let compat, compat.enabled else { return false }
        if let path = compat.toolPath { return FileManager.default.isExecutableFile(atPath: path) }
        return Launcher.which(compat.tool) != nil
    }

    /// Builds and starts the process for a program (launch or setup). Returns the running
    /// Process without waiting. If `outputFile` is set, stdout+stderr are redirected there.
    public func launch(record: InstallRecord, program: Program, outputFile: URL? = nil) throws -> Process {
        let installPath = URL(fileURLWithPath: record.installPath)
        let exePath = installPath.appendingPathComponent(program.executable).path
        let workingDir = installPath.appendingPathComponent(program.workingDir ?? ".")
        var env = program.env ?? [:]
        let foreign = record.os != Platform.os

        let p = Process()

        if let bundle = program.macAppBundle, !bundle.isEmpty, !foreign {
            // Launch the .app bundle.
            p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            p.arguments = [installPath.appendingPathComponent(bundle).path]
        } else if foreign, let compat, compat.enabled {
            // Wrap through the compatibility layer (e.g. wine <exe> <args>).
            if let toolPath = compat.toolPath {
                p.executableURL = URL(fileURLWithPath: toolPath)
                p.arguments = [exePath] + (program.args ?? [])
            } else {
                // Resolve the tool name on PATH via /usr/bin/env.
                p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
                p.arguments = [compat.tool, exePath] + (program.args ?? [])
            }
            let prefix = compat.prefixDir ?? Paths.defaultPrefixDir(installRoot: installPath.deletingLastPathComponent().deletingLastPathComponent()).path
            env["WINEPREFIX"] = prefix
        } else {
            p.executableURL = URL(fileURLWithPath: exePath)
            p.arguments = program.args ?? []
        }

        p.currentDirectoryURL = workingDir
        p.environment = ProcessInfo.processInfo.environment.merging(env) { _, new in new }

        if let outputFile {
            FileManager.default.createFile(atPath: outputFile.path, contents: nil)
            let fh = try FileHandle(forWritingTo: outputFile)
            p.standardOutput = fh
            p.standardError = fh
        }

        try p.run()
        return p
    }

    private static func which(_ tool: String) -> String? {
        guard let (status, out) = try? runProcess("/usr/bin/which", [tool]), status == 0 else { return nil }
        let path = out.trimmingCharacters(in: .whitespacesAndNewlines)
        return path.isEmpty ? nil : path
    }
}
