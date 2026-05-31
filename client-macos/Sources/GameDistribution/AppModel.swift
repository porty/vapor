import Foundation
import AppKit
import GDKit

/// Per-game UI status.
enum GameStatus: Equatable {
    case idle
    case queued
    case downloading(Double)
    case finishing
    case running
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

    private var installQueue: [CatalogEntry] = []
    private var isInstalling = false
    private var runningProcesses: [String: Process] = [:]

    init() {
        config = ConfigStore.load()
        selectedServerID = config.servers.first?.id
        reloadInstalls()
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

    private func includeInCatalog(_ e: CatalogEntry) -> Bool {
        if e.isNative { return true }
        if config.catalog.nativeOnly { return false }
        return config.catalog.showForeignOsGames
    }

    func status(of id: String) -> GameStatus { status[id] ?? .idle }

    /// Foreign-OS game with no usable compatibility layer → show "needs Wine/Whiskey".
    func foreignWarning(for game: DisplayGame) -> Bool {
        !game.isNative && !launcher.canRunForeign()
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
        status[entry.id] = .downloading(0)

        Task {
            do {
                let record = try await installer.install(entry) { [weak self] frac in
                    // progress fires off the main actor; hop back to update UI.
                    Task { @MainActor in
                        if case .downloading = self?.status[entry.id] {
                            self?.status[entry.id] = .downloading(frac)
                        }
                    }
                }
                self.installs[record.id] = record
            } catch {
                self.errorMessage = "Install failed for \(entry.title): \(error.localizedDescription)"
            }
            self.status[entry.id] = .idle
            self.isInstalling = false
            self.processQueue()
        }
    }

    func uninstall(_ id: String) {
        do { try store.remove(id) } catch { errorMessage = error.localizedDescription }
        installs[id] = nil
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
