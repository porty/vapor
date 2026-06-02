import SwiftUI
import GDKit

struct ContentView: View {
    @EnvironmentObject var model: AppModel
    @State private var selection: String?

    var body: some View {
        NavigationSplitView {
            sidebar
                .frame(minWidth: 240)
        } detail: {
            if let id = selection {
                // Driven by id (resolved live inside the view), so selecting a different
                // row re-renders it. No .id() here: tying the detail column's identity to
                // the split view's own selection state triggers AttributeGraph cycles.
                GameDetailView(id: id)
            } else {
                ContentUnavailableViewCompat(
                    title: model.displayGames.isEmpty ? "No games" : "Select a game",
                    systemImage: "gamecontroller",
                    message: model.displayGames.isEmpty
                        ? "Add a server in Settings, or install something."
                        : "Choose a game from the list.")
            }
        }
        .toolbar { toolbarContent }
        .task { await model.refreshCatalog() }
        .sheet(isPresented: $model.showSettings) { SettingsView() }
        .sheet(isPresented: Binding(get: { model.needsFirstRun },
                                    set: { if !$0 { model.skippedFirstRun = true } })) {
            FirstRunView()
        }
        .alert("Error", isPresented: Binding(get: { model.errorMessage != nil },
                                             set: { if !$0 { model.errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(model.errorMessage ?? "") }
    }

    private var sidebar: some View {
        List(model.displayGames, selection: $selection) { game in
            GameRowView(id: game.id).tag(game.id)
        }
        .overlay {
            if model.displayGames.isEmpty && !model.isRefreshing {
                Text("Library empty").foregroundStyle(.secondary)
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        if model.config.servers.count > 1 {
            ToolbarItem(placement: .navigation) {
                Picker("Server", selection: $model.selectedServerID) {
                    ForEach(model.config.servers) { s in Text(s.name).tag(Optional(s.id)) }
                }
                .onChange(of: model.selectedServerID) { _, _ in Task { await model.refreshCatalog() } }
            }
        }
        ToolbarItem {
            Button { Task { await model.refreshCatalog() } } label: {
                if model.isRefreshing { ProgressView().controlSize(.small) }
                else { Image(systemName: "arrow.clockwise") }
            }
            .help("Refresh catalog")
            .disabled(model.api == nil)
        }
        ToolbarItem {
            Button { model.showSettings = true } label: { Image(systemName: "gearshape") }
                .help("Settings")
        }
    }
}

struct GameRowView: View {
    @EnvironmentObject var model: AppModel
    let id: String

    // Resolve live each render so the install icon tracks install/uninstall, rather
    // than freezing on the snapshot the row was first built with.
    var body: some View {
        if let game = model.displayGames.first(where: { $0.id == id }) {
            HStack(spacing: 8) {
                Image(systemName: game.isInstalled ? "checkmark.circle.fill" : "circle.dashed")
                    .foregroundStyle(game.isInstalled ? .green : .secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(game.title).font(.body)
                    HStack(spacing: 6) {
                        Text("\(game.os)/\(game.arch)")
                        Text("v\(game.version)")
                        if game.hasUpdate { Text("update").foregroundStyle(.orange) }
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                statusAccessory(game)
            }
            .padding(.vertical, 2)
        }
    }

    @ViewBuilder private func statusAccessory(_ game: DisplayGame) -> some View {
        switch model.status(of: game.id) {
        case .downloading: DownloadProgressView(id: game.id, detailed: false)
        case .queued: Image(systemName: "clock")
        case .finishing: ProgressView().controlSize(.small)
        case .running: Image(systemName: "play.circle.fill").foregroundStyle(.blue)
        case .idle:
            if model.foreignWarning(for: game) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
        }
    }
}

/// Leaf view for live download figures. Observes only `DownloadProgressStore`, so the
/// ~1s updates re-render just this view — not the rows / detail / toolbar — which avoids
/// the per-tick whole-tree re-render that provoked AttributeGraph cycles.
struct DownloadProgressView: View {
    @EnvironmentObject var downloads: DownloadProgressStore
    let id: String
    var detailed: Bool

    var body: some View {
        let p = downloads.byID[id] ?? DownloadProgress()
        if detailed {
            ProgressView(value: p.fraction).frame(width: 160)
            Text("\(Int(p.fraction * 100))% · \(p.rateText) · \(p.elapsedText)")
                .monospacedDigit().foregroundStyle(.secondary)
        } else {
            ProgressView(value: p.fraction).frame(width: 50)
        }
    }
}

/// Minimal stand-in for ContentUnavailableView (available 14+) so we build on macOS 13.
struct ContentUnavailableViewCompat: View {
    let title: String
    let systemImage: String
    let message: String
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: systemImage).font(.system(size: 40)).foregroundStyle(.secondary)
            Text(title).font(.title3)
            Text(message).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
