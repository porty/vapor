import SwiftUI
import GDKit

struct GameDetailView: View {
    @EnvironmentObject var model: AppModel
    let id: String

    /// Resolve the live game from the model on every render, so install / uninstall /
    /// status changes are reflected while this view stays selected. A captured snapshot
    /// would go stale — e.g. still offering "Install" after the download finished.
    private var live: DisplayGame? { model.displayGames.first { $0.id == id } }
    private var game: DisplayGame { live ?? DisplayGame(id: id, entry: nil, record: nil) }

    var body: some View {
        if live == nil {
            ContentUnavailableViewCompat(title: "Unavailable", systemImage: "gamecontroller",
                                         message: "This game is no longer in your library.")
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header
                    if model.foreignWarning(for: game) { foreignBanner }
                    actionBar
                    if let summary = game.summary, !summary.isEmpty {
                        Text(summary).font(.headline)
                    }
                    if let details = game.details, !details.isEmpty {
                        Text(details).foregroundStyle(.secondary)
                    }
                    metadata
                    Spacer(minLength: 0)
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .navigationTitle(game.title)
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 16) {
            cover
            VStack(alignment: .leading, spacing: 6) {
                Text(game.title).font(.largeTitle.bold())
                Text("Version \(game.version) · \(game.os)/\(game.arch)")
                    .foregroundStyle(.secondary)
                if game.isInstalled { Label("Installed", systemImage: "checkmark.seal").foregroundStyle(.green) }
            }
        }
    }

    @ViewBuilder private var cover: some View {
        if let entry = game.entry, let url = model.mediaURL(for: entry) {
            AsyncImage(url: url) { phase in
                switch phase {
                case .success(let img): img.resizable().aspectRatio(contentMode: .fit)
                default: coverPlaceholder
                }
            }
            .frame(width: 120, height: 120)
            .background(Color.secondary.opacity(0.1))
            .clipShape(RoundedRectangle(cornerRadius: 8))
        } else {
            coverPlaceholder.frame(width: 120, height: 120)
                .background(Color.secondary.opacity(0.1))
                .clipShape(RoundedRectangle(cornerRadius: 8))
        }
    }

    private var coverPlaceholder: some View {
        Image(systemName: "gamecontroller").font(.system(size: 36)).foregroundStyle(.secondary)
    }

    private var foreignBanner: some View {
        Label("This is a \(game.os) game. Install Wine/Whiskey and enable the compatibility layer in Settings to run it.",
              systemImage: "exclamationmark.triangle.fill")
            .padding(10)
            .background(Color.orange.opacity(0.15))
            .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    @ViewBuilder private var actionBar: some View {
        HStack(spacing: 12) {
            switch model.status(of: game.id) {
            case .downloading(let p):
                ProgressView(value: p.fraction).frame(width: 160)
                Text("\(Int(p.fraction * 100))% · \(p.rateText) · \(p.elapsedText)")
                    .monospacedDigit().foregroundStyle(.secondary)
            case .queued:
                Label("Queued", systemImage: "clock").foregroundStyle(.secondary)
            case .finishing:
                ProgressView().controlSize(.small); Text("Finishing…").foregroundStyle(.secondary)
            case .running:
                Label("Running", systemImage: "play.circle.fill").foregroundStyle(.blue)
            case .idle:
                idleActions
            }
        }
    }

    @ViewBuilder private var idleActions: some View {
        if let record = game.record {
            Button { model.play(record) } label: { Label("Play", systemImage: "play.fill") }
                .buttonStyle(.borderedProminent)
                .disabled(model.foreignWarning(for: game))

            if game.hasUpdate, let entry = game.entry {
                Button { model.requestInstall(entry) } label: { Label("Update", systemImage: "arrow.down.circle") }
            }
            if record.setup != nil {
                Button { model.runSetupAgain(record) } label: { Label("Run Setup Again", systemImage: "wrench.and.screwdriver") }
            }
            Button(role: .destructive) { model.uninstall(record.id) } label: {
                Label("Uninstall", systemImage: "trash")
            }
        } else if let entry = game.entry {
            Button { model.requestInstall(entry) } label: { Label("Install", systemImage: "arrow.down.circle.fill") }
                .buttonStyle(.borderedProminent)
                .disabled(model.api == nil)
        }
    }

    private var metadata: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let cats = game.entry?.categories, !cats.isEmpty {
                Text("Categories: \(cats.joined(separator: ", "))")
            }
            if let record = game.record {
                Text("Installed at: \(record.installPath)")
                    .textSelection(.enabled)
                if record.setupCompletedAt != nil { Text("Setup: completed") }
            }
        }
        .font(.caption).foregroundStyle(.secondary)
    }
}
