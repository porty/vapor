import Foundation
import AppKit
import GDKit

/// A ~1s sample of an in-flight download, derived by AppModel's timer from the engine's
/// byte counter. `bytesPerSec` is a smoothed (EMA) rate that decays during stalls.
struct DownloadProgress: Equatable {
    var written: Int64 = 0
    var total: Int64 = 0
    var bytesPerSec: Double = 0
    var elapsed: TimeInterval = 0

    var fraction: Double { total > 0 ? min(1, Double(written) / Double(total)) : 0 }

    var rateText: String {
        guard bytesPerSec > 0 else { return "—" }
        return ByteCountFormatter.string(fromByteCount: Int64(bytesPerSec), countStyle: .binary) + "/s"
    }
    var elapsedText: String { "\(Int(elapsed))s" }
}

/// Per-game UI status. Deliberately coarse and low-churn — the per-second download
/// figures live in `DownloadProgressStore`, not here, so a progress tick doesn't
/// republish AppModel and re-render the whole NavigationSplitView (which trips
/// AttributeGraph cycle detection).
enum GameStatus: Equatable {
    case idle
    case queued
    case downloading
    case finishing
    case running
}

/// High-frequency download samples, kept on their own ObservableObject so that the
/// ~1s updates re-render only the small progress view that observes this store, not
/// the rows / detail / toolbar that observe AppModel.
@MainActor final class DownloadProgressStore: ObservableObject {
    @Published var byID: [String: DownloadProgress] = [:]
}

/// A row in the library: catalog entry, installed record, or both.
struct DisplayGame: Identifiable {
    let id: String
    var entry: CatalogEntry?
    var record: InstallRecord?

    var title: String { entry?.title ?? record?.title ?? id }
    var version: String { entry?.version ?? record?.version ?? "" }
    var os: String { entry?.os ?? record?.os ?? "" }
    var arch: String { entry?.arch ?? record?.arch ?? "" }
    var summary: String? { entry?.summary }
    var details: String? { entry?.description }
    var isInstalled: Bool { record != nil }
    var isNative: Bool { os == Platform.os }
    var hasSetup: Bool { record?.setup != nil || entry?.setup != nil }
    var hasUpdate: Bool {
        guard let e = entry, let r = record else { return false }
        return e.version != r.version
    }
}

@MainActor
final class AppModel: ObservableObject {
    @Published var config: AppConfig
    @Published var selectedServerID: String?
    @Published var catalogEntries: [CatalogEntry] = []
    @Published var installs: [String: InstallRecord] = [:]
    @Published var status: [String: GameStatus] = [:]
    @Published var isRefreshing = false
    @Published var errorMessage: String?
    @Published var showSettings = false
    @Published var skippedFirstRun = false
    /// Cached so the per-render `foreignWarning` check never shells out to `which`.
    @Published private(set) var compatRunnable = false

    /// Separate object for high-frequency progress; not @Published on AppModel.
    let downloads = DownloadProgressStore()

    private var installQueue: [CatalogEntry] = []
    private var isInstalling = false
    private var runningProcesses: [String: Process] = [:]
    private var samplers: [String: Task<Void, Never>] = [:]

    init() {
        config = ConfigStore.load()
        selectedServerID = config.servers.first?.id
        reloadInstalls()
        refreshCompatRunnable()
    }

    /// Recompute whether foreign-OS games are runnable (compat tool resolvable). Called
    /// when config changes, never during rendering. The probe shells out to `which`, so
    /// run it off the main thread and publish the result back.
    func refreshCompatRunnable() {
        let launcher = self.launcher   // capture the Sendable struct, not self
        Task.detached {
            let runnable = launcher.canRunForeign()
            await MainActor.run { self.compatRunnable = runnable }
        }
    }

    // MARK: derived

    var needsFirstRun: Bool { config.servers.isEmpty && !skippedFirstRun }

    var selectedServer: ServerConfig? {
        config.servers.first { $0.id == selectedServerID } ?? config.servers.first
    }

    var api: APIClient? {
        guard let s = selectedServer else { return nil }
        return APIClient(baseURLString: s.baseUrl)
    }

    var store: InstallStore { InstallStore(root: Paths.installRoot(config.installRoot)) }

    private var installer: Installer? {
        guard let api else { return nil }
        return Installer(api: api, store: store, compat: config.compatibility)
    }

    var launcher: Launcher { Launcher(compat: config.compatibility) }

    /// Union of catalog (filtered by prefs) and installed records.
    var displayGames: [DisplayGame] {
        var byID: [String: DisplayGame] = [:]
        for e in catalogEntries where includeInCatalog(e) {
            byID[e.id] = DisplayGame(id: e.id, entry: e, record: installs[e.id])
        }
        for (id, rec) in installs {
            if byID[id] == nil {
                byID[id] = DisplayGame(id: id, entry: nil, record: rec)
            }
        }
        return byID.values.sorted { $0.title.lowercased() < $1.title.lowercased() }
    }

    /// Single-game lookup that avoids rebuilding + sorting the whole `displayGames` list
    /// (the per-row / detail views call this every render).
    func displayGame(_ id: String) -> DisplayGame? {
        if let e = catalogEntries.first(where: { $0.id == id }), includeInCatalog(e) {
            return DisplayGame(id: id, entry: e, record: installs[id])
        }
        if let rec = installs[id] {
            return DisplayGame(id: id, entry: nil, record: rec)
        }
        return nil
    }

    private func includeInCatalog(_ e: CatalogEntry) -> Bool {
        if e.isNative { return true }
        if config.catalog.nativeOnly { return false }
        return config.catalog.showForeignOsGames
    }

    func status(of id: String) -> GameStatus { status[id] ?? .idle }

    /// Foreign-OS game with no usable compatibility layer → show "needs Wine/Whiskey".
    /// Uses the cached `compatRunnable` so this never spawns a subprocess during render.
    func foreignWarning(for game: DisplayGame) -> Bool {
        !game.isNative && !compatRunnable
    }

    func mediaURL(for entry: CatalogEntry) -> URL? {
        guard let api, let cover = entry.coverImage else { return nil }
        return api.mediaURL(path: cover)
    }

    // MARK: config

    func saveConfig() {
        do { try ConfigStore.save(config) }
        catch { errorMessage = "Failed to save config: \(error.localizedDescription)" }
        if selectedServerID == nil { selectedServerID = config.servers.first?.id }
        refreshCompatRunnable()
    }

    func addServer(name: String, url: String) {
        let trimmed = url.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        let server = ServerConfig(name: name.isEmpty ? trimmed : name, baseUrl: trimmed)
        config.servers.removeAll { $0.baseUrl == trimmed }
        config.servers.append(server)
        selectedServerID = server.id
        saveConfig()
        Task { await refreshCatalog() }
    }

    func removeServer(_ id: String) {
        config.servers.removeAll { $0.id == id }
        if selectedServerID == id { selectedServerID = config.servers.first?.id }
        saveConfig()
        Task { await refreshCatalog() }
    }

    // MARK: catalog

    func refreshCatalog() async {
        guard let api else { catalogEntries = []; return }
        isRefreshing = true
        defer { isRefreshing = false }
        do {
            catalogEntries = try await api.catalog()
            errorMessage = nil
        } catch {
            // Offline-first: keep showing installed games; surface a soft error.
            catalogEntries = []
            errorMessage = "Catalog unavailable: \(error.localizedDescription)"
        }
    }

    func reloadInstalls() {
        installs = Dictionary(uniqueKeysWithValues: store.allRecords().map { ($0.id, $0) })
    }

    // MARK: install (one-at-a-time)

    func requestInstall(_ entry: CatalogEntry) {
        guard installer != nil else { return }
        guard status(of: entry.id) == .idle else { return }
        installQueue.append(entry)
        status[entry.id] = .queued
        processQueue()
    }

    private func processQueue() {
        guard !isInstalling, !installQueue.isEmpty, let installer else { return }
        let entry = installQueue.removeFirst()
        isInstalling = true
        status[entry.id] = .downloading
        downloads.byID[entry.id] = DownloadProgress()

        // The engine updates this counter as bytes land; a wall-clock timer samples it.
        let meter = ProgressMeter()
        let sampler = startSampling(id: entry.id, meter: meter)
        samplers[entry.id] = sampler

        Task {
            do {
                let record = try await installer.install(entry, meter: meter)
                self.installs[record.id] = record
            } catch {
                self.errorMessage = "Install failed for \(entry.title): \(error.localizedDescription)"
            }
            sampler.cancel()
            self.samplers[entry.id] = nil
            self.downloads.byID[entry.id] = nil
            self.status[entry.id] = .idle
            self.isInstalling = false
            self.processQueue()
        }
    }

    /// Fixed ~1s sampler driving the download indicator. Reads the engine's byte counter,
    /// computes a smoothed rate + elapsed duration, and writes it to the `downloads` store
    /// (NOT to `status`), so a tick re-renders only the leaf progress view, not the whole
    /// split view. Runs on the main actor (the sleep suspends rather than blocks). Once all
    /// bytes are downloaded it flips the coarse status to `.finishing` and exits; the
    /// install Task cancels it on completion/failure.
    private func startSampling(id: String, meter: ProgressMeter) -> Task<Void, Never> {
        Task { @MainActor in
            let start = Date.now
            var lastTime = start
            var lastWritten = meter.snapshot().written
            var rate = 0.0

            // Immediate sample so the bar reflects bytes/total right away (no blank tick).
            downloads.byID[id] = DownloadProgress(written: lastWritten, total: meter.snapshot().total)

            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                if Task.isCancelled { return }

                let (written, total) = meter.snapshot()
                if total > 0 && written >= total {
                    downloads.byID[id] = nil
                    status[id] = .finishing
                    return
                }
                let now = Date.now
                let dt = now.timeIntervalSince(lastTime)
                if dt > 0 {
                    let instant = Double(written - lastWritten) / dt
                    rate = rate == 0 ? instant : rate * 0.6 + instant * 0.4   // EMA smoothing
                }
                lastTime = now
                lastWritten = written
                downloads.byID[id] = DownloadProgress(
                    written: written, total: total,
                    bytesPerSec: max(0, rate), elapsed: now.timeIntervalSince(start))
            }
        }
    }

    func uninstall(_ id: String) {
        do { try store.remove(id) } catch { errorMessage = error.localizedDescription }
        installs[id] = nil
        downloads.byID[id] = nil
        status[id] = .idle
    }

    // MARK: launch

    func play(_ record: InstallRecord) {
        guard status(of: record.id) != .running else { return }
        do {
            let proc = try launcher.launch(record: record, program: record.launch)
            runningProcesses[record.id] = proc
            status[record.id] = .running
            proc.terminationHandler = { [weak self] _ in
                Task { @MainActor in
                    self?.runningProcesses[record.id] = nil
                    self?.status[record.id] = .idle
                }
            }
        } catch {
            errorMessage = "Launch failed: \(error.localizedDescription)"
        }
    }

    func runSetupAgain(_ record: InstallRecord) {
        guard let installer, let setup = record.setup else { return }
        // runSetupOnce blocks on the setup process; run it off the main actor.
        Task.detached {
            var rec = record
            do {
                try installer.runSetupOnce(&rec, setup: setup, force: true)
                let updated = rec
                await MainActor.run { self.installs[updated.id] = updated }
            } catch {
                await MainActor.run { self.errorMessage = "Setup failed: \(error.localizedDescription)" }
            }
        }
    }
}
