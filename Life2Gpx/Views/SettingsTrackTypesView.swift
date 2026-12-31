import SwiftUI
import SymbolPicker

struct SettingsTrackTypesView: View {
    @ObservedObject var preferencesManager = PreferencesManager.shared
    @State private var showingAddType = false
    @State private var newTypeId = ""
    @State private var newTypeName = ""
    @State private var newTypeColor = Color.blue
    @State private var newTypeIcon = "figure.walk"
    @State private var addTypeErrorMessage: String? = nil
    
    var body: some View {
        List {
            ForEach(TrackTypeCategory.allCases) { category in
                if category == .otherWorkouts {
                    Section(header: Text("Other Activities")) {
                        NavigationLink(destination: OtherActivitiesView()) {
                            HStack {
                                Image(systemName: "figure.strengthtraining.functional")
                                    .frame(width: 30)
                                VStack(alignment: .leading) {
                                    Text("Other Activities")
                                        .font(.body)
                                    Text("Activities confined in a place")
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                                Spacer()
                                Text("\(preferencesManager.trackTypes.filter { $0.category == .otherWorkouts }.count)")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                } else {
                    let matchingTypes = preferencesManager.trackTypes.filter { $0.category == category }
                    if !matchingTypes.isEmpty {
                        Section(header: Text(category.rawValue)) {
                            ForEach(matchingTypes) { trackType in
                                NavigationLink(destination: EditTrackTypeView(trackType: binding(for: trackType))) {
                                    HStack {
                                        PlaceIconView(icon: trackType.icon, fallbackColor: trackType.color)
                                            .frame(width: 30)
                                        Text(trackType.name)
                                        Spacer()
                                        if trackType.isDefault {
                                            Text("Default")
                                                .font(.caption)
                                                .foregroundColor(.secondary)
                                        }
                                    }
                                }
                            }
                            .onDelete(perform: category == .custom ? { offsets in
                                deleteCustomTrackTypes(at: offsets, from: matchingTypes)
                            } : nil)
                        }
                    }
                }
            }
        }
        .navigationTitle("Track Types")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button(action: {
                    addTypeErrorMessage = nil
                    showingAddType = true
                }) {
                    Image(systemName: "plus")
                }
            }
        }
        .duoSheet(isPresented: $showingAddType, style: .rightPane) {
            NavigationStack {
                Form {
                    Section("New Track Type") {
                        TextField("ID (e.g. custom_walk)", text: $newTypeId)
                            .autocapitalization(.none)
                        TextField("Name", text: $newTypeName)
                        ColorPicker("Color", selection: $newTypeColor)
                        HStack {
                            Text("Icon")
                            Spacer()
                            PlaceIconView(icon: newTypeIcon, fallbackColor: newTypeColor)
                            NavigationLink("Change") {
                                IconPickerView(selectedIcon: $newTypeIcon)
                            }
                        }
                    }
                    if let error = addTypeErrorMessage {
                        Section {
                            Text(error)
                                .foregroundColor(.red)
                                .font(.caption)
                        }
                    }
                }
                .navigationTitle("Add Track Type")
                .navigationBarItems(
                    leading: Button("Cancel") {
                        resetNewTypeFields()
                        showingAddType = false
                    },
                    trailing: Button("Save") {
                        let trimmedName = newTypeName.trim()
                        let trimmedId = newTypeId.trim()
                        let resolvedId = trimmedId.isEmpty ? UUID().uuidString : trimmedId
                        if preferencesManager.trackTypes.contains(where: { $0.id.caseInsensitiveCompare(resolvedId) == .orderedSame }) {
                            addTypeErrorMessage = "A track type with ID '\(resolvedId)' already exists."
                            return
                        }
                        let newType = TrackType(
                            id: resolvedId,
                            name: trimmedName.isEmpty ? "New Type" : trimmedName,
                            colorHex: newTypeColor.toHex() ?? "#000000",
                            icon: newTypeIcon.isEmpty ? "questionmark" : newTypeIcon,
                            isDefault: false
                        )
                        preferencesManager.trackTypes.append(newType)
                        resetNewTypeFields()
                        showingAddType = false
                    }
                    .disabled(newTypeName.trim().isEmpty)
                )
            }
        }
    }

    private func resetNewTypeFields() {
        newTypeId = ""
        newTypeName = ""
        newTypeColor = .blue
        newTypeIcon = "figure.walk"
        addTypeErrorMessage = nil
    }

    private func binding(for fallback: TrackType) -> Binding<TrackType> {
        let targetId = fallback.id
        return Binding<TrackType>(
            get: {
                preferencesManager.trackTypes.first(where: { $0.id == targetId }) ?? fallback
            },
            set: { updated in
                if let idx = preferencesManager.trackTypes.firstIndex(where: { $0.id == targetId }) {
                    preferencesManager.trackTypes[idx] = updated
                }
            }
        )
    }
    
    private func deleteCustomTrackTypes(at offsets: IndexSet, from matchingTypes: [TrackType]) {
        let idsToDelete = Set(
            offsets.compactMap { idx -> String? in
                guard matchingTypes.indices.contains(idx), !matchingTypes[idx].isDefault else { return nil }
                return matchingTypes[idx].id
            }
        )
        guard !idsToDelete.isEmpty else { return }
        preferencesManager.trackTypes.removeAll { idsToDelete.contains($0.id) && !$0.isDefault }
    }
}

/// Alias for backward compatibility
typealias TrackTypesSettingsView = SettingsTrackTypesView

struct EditTrackTypeView: View {
    @Binding var trackType: TrackType
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var preferencesManager = PreferencesManager.shared
    @State private var color: Color
    @State private var showingDeleteConfirmation = false
    
    init(trackType: Binding<TrackType>) {
        self._trackType = trackType
        self._color = State(initialValue: trackType.wrappedValue.color)
    }
    
    var body: some View {
        Form {
            Section("Edit Track Type") {
                TextField("Name", text: $trackType.name)
                ColorPicker("Color", selection: $color)
                    .onChange(of: color) { _, newColor in
                        if let hex = newColor.toHex() {
                            trackType.colorHex = hex
                        }
                    }
                HStack {
                    Text("Icon")
                    Spacer()
                    PlaceIconView(icon: trackType.icon, fallbackColor: color)
                    NavigationLink("Change") {
                        IconPickerView(selectedIcon: $trackType.icon)
                    }
                }
            }
            if trackType.isDefault {
                Section {
                    Text("This is a default track type. You can edit its appearance, but you cannot delete it or change its ID.")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
            } else {
                Section {
                    Button(role: .destructive) {
                        showingDeleteConfirmation = true
                    } label: {
                        HStack {
                            Spacer()
                            Text("Delete Activity")
                                .foregroundColor(.red)
                            Spacer()
                        }
                    }
                }
            }
        }
        .navigationTitle(trackType.name)
        .confirmationDialog("Are you sure you want to delete this custom activity?", isPresented: $showingDeleteConfirmation, titleVisibility: .visible) {
            Button("Delete Activity", role: .destructive) {
                let idToDelete = trackType.id
                dismiss()
                DispatchQueue.main.async {
                    preferencesManager.trackTypes.removeAll { $0.id == idToDelete && !$0.isDefault }
                }
            }
            Button("Cancel", role: .cancel) {}
        }
    }
}

#Preview {
    NavigationStack {
        SettingsTrackTypesView()
    }
}

struct TrackTypePickerView: View {
    @Binding var selectedId: String
    @ObservedObject var prefs = PreferencesManager.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            ForEach(TrackTypeCategory.allCases) { category in
                let matchingTypes = prefs.trackTypes.filter { $0.category == category }
                if !matchingTypes.isEmpty {
                    Section(header: Text(category.displayName)) {
                        ForEach(matchingTypes) { type in
                            Button {
                                selectedId = type.id
                                dismiss()
                            } label: {
                                HStack {
                                    PlaceIconView(icon: type.icon, fallbackColor: type.color)
                                        .frame(width: 24)
                                    Text(type.name)
                                        .foregroundColor(.primary)
                                    Spacer()
                                    if type.id.lowercased() == selectedId.lowercased() {
                                        Image(systemName: "checkmark")
                                            .foregroundColor(.accentColor)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Track Type")
        .navigationBarTitleDisplayMode(.inline)
    }
}

