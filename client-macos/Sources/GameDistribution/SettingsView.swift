import SwiftUI
import GDKit

struct FirstRunView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = "home"
    @State private var url = "http://localhost:8080"

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Welcome").font(.title.bold())
            Text("Add a server to browse and install games. You can skip this and use the app offline to manage already-installed games.")
                .foregroundStyle(.secondary)
            Form {
                TextField("Name", text: $name)
                TextField("Server URL", text: $url)
            }
            HStack {
                Button("Skip (offline)") { model.skippedFirstRun = true; dismiss() }
                Spacer()
                Button("Add Server") {
                    model.addServer(name: name, url: url)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(url.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(24)
        .frame(width: 420)
    }
}

struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var newName = ""
    @State private var newURL = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Settings").font(.title2.bold())

            GroupBox("Servers") {
                VStack(alignment: .leading, spacing: 8) {
                    if model.config.servers.isEmpty {
                        Text("No servers configured.").foregroundStyle(.secondary)
                    }
                    ForEach(model.config.servers) { s in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(s.name)
                                Text(s.baseUrl).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button(role: .destructive) { model.removeServer(s.id) } label: {
                                Image(systemName: "trash")
                            }
                        }
                    }
                    Divider()
                    HStack {
                        TextField("Name", text: $newName).frame(width: 100)
                        TextField("URL (http://host:8080)", text: $newURL)
                        Button("Add") {
                            model.addServer(name: newName, url: newURL)
                            newName = ""; newURL = ""
                        }
                        .disabled(newURL.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                .padding(6)
            }

            GroupBox("Catalog") {
                VStack(alignment: .leading) {
                    Toggle("Show games for other operating systems", isOn: bind(\.catalog.showForeignOsGames))
                    Toggle("Native games only", isOn: bind(\.catalog.nativeOnly))
                }
                .padding(6)
            }

            GroupBox("Compatibility layer (for non-macOS games)") {
                VStack(alignment: .leading) {
                    Toggle("Enabled", isOn: bind(\.compatibility.enabled))
                    HStack {
                        Text("Tool")
                        TextField("wine | whiskey", text: bind(\.compatibility.tool))
                    }
                    HStack {
                        Text("Tool path (optional)")
                        TextField("auto-detect on PATH", text: bindOptional(\.compatibility.toolPath))
                    }
                }
                .padding(6)
            }

            HStack {
                Text("Install root: \(Paths.installRoot(model.config.installRoot).path)")
                    .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                Spacer()
                Button("Done") { model.saveConfig(); dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 520)
    }

    // Bindings that persist config on change.
    private func bind(_ keyPath: WritableKeyPath<AppConfig, Bool>) -> Binding<Bool> {
        Binding(get: { model.config[keyPath: keyPath] },
                set: { model.config[keyPath: keyPath] = $0; model.saveConfig() })
    }
    private func bind(_ keyPath: WritableKeyPath<AppConfig, String>) -> Binding<String> {
        Binding(get: { model.config[keyPath: keyPath] },
                set: { model.config[keyPath: keyPath] = $0; model.saveConfig() })
    }
    private func bindOptional(_ keyPath: WritableKeyPath<AppConfig, String?>) -> Binding<String> {
        Binding(get: { model.config[keyPath: keyPath] ?? "" },
                set: { model.config[keyPath: keyPath] = $0.isEmpty ? nil : $0; model.saveConfig() })
    }
}
