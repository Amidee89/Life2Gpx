import SwiftUI
import UniformTypeIdentifiers

struct ImportSettingsView: View {
    @State private var localEntries: [SettingsBackupFileEntry] = []
    @State private var selectedSourcePath: String = ""
    @State private var selectedSourceName: String = ""
    @State private var loadedBundle: SettingsBackupBundle?
    @State private var selection = SettingsImportSelection.all
    @State private var showingFileImporter = false
    @State private var showConfirmImport = false
    @State private var statusAlertTitle = ""
    @State private var statusAlertMessage = ""
    @State private var showStatusAlert = false

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }()

    var body: some View {
        Form {
            Section(header: Text("Choose Settings JSON")) {
                Button(action: {
                    showingFileImporter = true
                }) {
                    Label("Select JSON File from Files…", systemImage: "doc.badge.plus")
                }

                if localEntries.isEmpty {
                    Text("No settings backup files found in Preferences, Backups/Settings, or Import.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                } else {
                    ForEach(localEntries) { entry in
                        Button(action: {
                            loadFromURL(entry.url, securityScoped: false)
                        }) {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(entry.displayTitle)
                                        .foregroundColor(.primary)
                                        .lineLimit(1)
                                    Text("\(entry.subtitle) • \(Self.dateFormatter.string(from: entry.modificationDate))")
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                                Spacer()
                                if selectedSourcePath == entry.url.path && loadedBundle != nil {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundColor(.accentColor)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if let bundle = loadedBundle {
                Section(header: Text("Backup Preview")) {
                    LabeledContent("File", value: selectedSourceName)
                    LabeledContent("Exported", value: Self.dateFormatter.string(from: bundle.exportedAt))
                    LabeledContent("App Version", value: bundle.appVersion)
                    if let keyCount = bundle.apiKeys?.count, keyCount > 0 {
                        Text("Includes \(keyCount) place provider API key\(keyCount == 1 ? "" : "s") for full portability.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    } else {
                        Text("No API keys are included in this file; your existing API keys will remain untouched.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }

                Section(header: Text("What to Restore")) {
                    Toggle("App, Map, Timeline & Backup Settings", isOn: $selection.appSettings)
                    Toggle("GPX Export & Visibility Settings", isOn: $selection.gpxExportSettings)

                    if let trackTypes = bundle.trackTypes {
                        Toggle("Track Types (\(trackTypes.count))", isOn: $selection.trackTypes)
                    }
                    if bundle.activityRules != nil || bundle.splitRules != nil || bundle.workoutSplitRule != nil {
                        let ruleCount = bundle.activityRules?.count ?? 0
                        let splitCount = bundle.splitRules?.count ?? 0
                        Toggle("Activity & Split Rules (\(ruleCount) / \(splitCount))", isOn: $selection.activityRules)
                    }
                    if let overrides = bundle.categoryIconOverrides {
                        Toggle("Category Icon Overrides (\(overrides.count))", isOn: $selection.categoryIconOverrides)
                    }
                    if let apiKeys = bundle.apiKeys, !apiKeys.isEmpty {
                        Toggle("Place Provider API Keys (\(apiKeys.count))", isOn: $selection.apiKeys)
                    }
                }

                Section {
                    Button(action: {
                        showConfirmImport = true
                    }) {
                        HStack {
                            Spacer()
                            Label("Restore Selected Settings", systemImage: "arrow.counterclockwise.circle.fill")
                                .fontWeight(.semibold)
                            Spacer()
                        }
                    }
                    .disabled(!selection.hasAnySelected)
                }
            }
        }
        .navigationTitle("Import Settings")
        .onAppear {
            localEntries = SettingsBackupManager.shared.availableLocalBackupEntries()
        }
        .fileImporter(
            isPresented: $showingFileImporter,
            allowedContentTypes: [.json],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first {
                    loadFromURL(url, securityScoped: true)
                }
            case .failure(let error):
                statusAlertTitle = "Could Not Open File"
                statusAlertMessage = error.localizedDescription
                showStatusAlert = true
            }
        }
        .alert("Restore Settings?", isPresented: $showConfirmImport) {
            Button("Restore", role: .destructive) {
                applyLoadedBundle()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The selected settings categories will overwrite your current configuration. Your GPX files and saved places will not be modified.")
        }
        .alert(statusAlertTitle, isPresented: $showStatusAlert) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(statusAlertMessage)
        }
    }

    private func loadFromURL(_ url: URL, securityScoped: Bool) {
        let accessed = securityScoped ? url.startAccessingSecurityScopedResource() : false
        defer {
            if accessed {
                url.stopAccessingSecurityScopedResource()
            }
        }

        do {
            let data = try Data(contentsOf: url)
            let bundle = try SettingsBackupManager.shared.decodeBundle(from: data)
            self.loadedBundle = bundle
            self.selectedSourcePath = url.path
            self.selectedSourceName = url.lastPathComponent
            self.selection = .all
        } catch {
            statusAlertTitle = "Invalid Settings File"
            statusAlertMessage = "Could not read Life2Gpx settings from \"\(url.lastPathComponent)\": \(error.localizedDescription)"
            showStatusAlert = true
        }
    }

    private func applyLoadedBundle() {
        guard let bundle = loadedBundle else { return }
        let result = SettingsBackupManager.shared.applyBundle(bundle, selection: selection)
        statusAlertTitle = "Settings Restored"
        statusAlertMessage = "Restored: \(result.appliedSections.joined(separator: ", "))."
        showStatusAlert = true
    }
}
