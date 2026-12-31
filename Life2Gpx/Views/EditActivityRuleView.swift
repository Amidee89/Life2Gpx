import SwiftUI

struct EditActivityRuleView: View {
    @Binding var rule: ActivityRule
    var isNew: Bool
    var onSave: (ActivityRule) -> Void
    
    @State private var localRule: ActivityRule
    @State private var showingAddCondition = false
    @State private var draftCondition = RuleCondition(logicalOperator: .and, conditionType: .speed, comparisonOperator: .lessThan, value1: "")
    @State private var validationError: String?
    @ObservedObject var prefs = PreferencesManager.shared
    @Environment(\.presentationMode) var presentationMode
    
    init(rule: Binding<ActivityRule>, isNew: Bool, onSave: @escaping (ActivityRule) -> Void) {
        self._rule = rule
        self.isNew = isNew
        self.onSave = onSave
        self._localRule = State(initialValue: rule.wrappedValue)
    }
    
    private func placeDisplayName(for placeId: String) -> String {
        guard !placeId.isEmpty else { return "Unselected" }
        if let place = PlaceManager.shared.getAllPlaces().first(where: { $0.placeId == placeId }) {
            return place.name
        }
        return placeId
    }

    private func unitSuffix(for type: RuleConditionType) -> String {
        switch type {
        case .speed: return " km/h"
        case .totalDistance, .elevation, .totalElevation: return " m"
        case .overWaterPercent: return "%"
        case .pointsCount: return " pts"
        case .totalSteps: return " steps"
        default: return ""
        }
    }

    private func conditionSummary(_ condition: RuleCondition) -> String {
        switch condition.conditionType {
        case .startingPlace, .endingPlace:
            return "Place: \(placeDisplayName(for: condition.value1))"
        case .iosActivityType:
            return "\(condition.value2 ?? "0")% \(condition.value1.capitalized)"
        case .distanceFromPlace:
            let op = condition.comparisonOperator?.rawValue ?? ""
            let placeName = placeDisplayName(for: condition.value1)
            if condition.comparisonOperator == .between {
                return "\(condition.value2 ?? "0")% are \(op) \(condition.value3 ?? "0")–\(condition.value4 ?? "0") m from \(placeName)"
            } else {
                return "\(condition.value2 ?? "0")% are \(op) \(condition.value3 ?? "0") m from \(placeName)"
            }
        default:
            let op = condition.comparisonOperator?.rawValue ?? ""
            let unit = unitSuffix(for: condition.conditionType)
            let methodPrefix: String
            if condition.conditionType == .speed || condition.conditionType == .elevation {
                methodPrefix = "\((condition.speedCalculationType ?? .average).rawValue) "
            } else {
                methodPrefix = ""
            }
            if condition.comparisonOperator == .between {
                return "\(methodPrefix)\(op) \(condition.value1)\(unit) and \(condition.value2 ?? "")\(unit)"
            } else {
                return "\(methodPrefix)\(op) \(condition.value1)\(unit)"
            }
        }
    }

    private var ruleValidationMessage: String? {
        if localRule.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "Rule name cannot be empty."
        }
        if localRule.conditions.isEmpty {
            return "Add at least one condition."
        }
        return nil
    }
    
    var body: some View {
        Form {
            Section(header: Text("Rule Info")) {
                TextField("Rule Name", text: $localRule.name)
                
                NavigationLink {
                    TrackTypePickerView(selectedId: $localRule.resultingActivityType)
                } label: {
                    HStack {
                        Text("Resulting Track Type")
                        Spacer()
                        if let currentType = prefs.trackType(for: localRule.resultingActivityType) {
                            PlaceIconView(icon: currentType.icon, fallbackColor: currentType.color)
                                .frame(width: 20)
                            Text(currentType.name)
                                .foregroundColor(.secondary)
                        } else {
                            Text(localRule.resultingActivityType)
                                .foregroundColor(.secondary)
                        }
                    }
                }
            }
            
            Section(header: Text("Conditions")) {
                ForEach($localRule.conditions) { $condition in
                    let isFirst = localRule.conditions.first?.id == condition.id
                    NavigationLink(destination: EditConditionView(condition: $condition, isFirst: isFirst, onSave: nil)) {
                        VStack(alignment: .leading, spacing: 4) {
                            if !isFirst {
                                Text(condition.logicalOperator.rawValue)
                                    .font(.caption)
                                    .bold()
                                    .foregroundColor(.blue)
                            }
                            
                            Text(condition.conditionType.rawValue)
                                .font(.subheadline)
                            
                            Text(conditionSummary(condition))
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                }
                .onDelete { offsets in
                    localRule.conditions.remove(atOffsets: offsets)
                }
                .onMove { source, destination in
                    localRule.conditions.move(fromOffsets: source, toOffset: destination)
                }
                
                Button(action: { showingAddCondition = true }) {
                    Label("Add Condition", systemImage: "plus.circle")
                }
            }

            if let validationError {
                Section {
                    Label(validationError, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundColor(.red)
                }
            }
        }
        .navigationTitle(isNew ? "New Rule" : "Edit Rule")
        .toolbar {
            if !isNew {
                ToolbarItem(placement: .navigationBarTrailing) {
                    EditButton()
                }
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                Button("Save") {
                    if let error = ruleValidationMessage {
                        validationError = error
                        return
                    }
                    validationError = nil
                    localRule.name = localRule.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    onSave(localRule)
                    presentationMode.wrappedValue.dismiss()
                }
            }
        }
        .duoSheet(isPresented: $showingAddCondition, style: .rightPane) {
            NavigationStack {
                EditConditionView(condition: $draftCondition, isFirst: localRule.conditions.isEmpty) { condition in
                    localRule.conditions.append(condition)
                    validationError = nil
                    showingAddCondition = false
                    draftCondition = RuleCondition(logicalOperator: .and, conditionType: .speed, comparisonOperator: .lessThan, value1: "")
                }
                .navigationBarItems(leading: Button("Cancel") {
                    showingAddCondition = false
                    draftCondition = RuleCondition(logicalOperator: .and, conditionType: .speed, comparisonOperator: .lessThan, value1: "")
                })
            }
        }
    }
}

struct EditConditionView: View {
    @Binding var condition: RuleCondition
    var isFirst: Bool
    var onSave: ((RuleCondition) -> Void)?
    @FocusState private var fieldIsFocused: Bool
    @State private var validationError: String?

    private static let coreMotionActivities = ["walking", "running", "cycling", "automotive", "stationary"]

    private var availableActivityOptions: [String] {
        var options = Self.coreMotionActivities
        let current = condition.value1.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !current.isEmpty && !options.contains(current) {
            options.append(current)
        }
        return options
    }

    private func placeDisplayName(for placeId: String) -> String {
        guard !placeId.isEmpty else { return "Select a place" }
        if let place = PlaceManager.shared.getAllPlaces().first(where: { $0.placeId == placeId }) {
            return place.name
        }
        return placeId
    }

    private var valueUnitLabel: String {
        switch condition.conditionType {
        case .speed: return "km/h"
        case .totalDistance, .elevation, .totalElevation: return "meters"
        case .overWaterPercent: return "% (0–100)"
        case .pointsCount: return "points"
        case .totalSteps: return "steps"
        default: return ""
        }
    }

    private func normalizedNumberString(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = trimmed.parsedDecimalDouble() else { return nil }
        if value.rounded() == value && abs(value) < 1e12 {
            return String(Int(value))
        }
        return String(value)
    }

    private func validateAndNormalize() -> String? {
        switch condition.conditionType {
        case .startingPlace, .endingPlace:
            if condition.value1.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return "Please select a place."
            }
        case .iosActivityType:
            let act = condition.value1.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if act.isEmpty {
                return "Please select an iOS activity type."
            }
            guard let pct = (condition.value2 ?? "").parsedDecimalDouble(), pct >= 0, pct <= 100 else {
                return "Percentage must be a number between 0 and 100."
            }
            condition.value1 = act
            condition.value2 = normalizedNumberString(condition.value2)
        case .distanceFromPlace:
            if condition.value1.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return "Please select a place."
            }
            guard let pct = (condition.value2 ?? "").parsedDecimalDouble(), pct >= 0, pct <= 100 else {
                return "Required percentage must be between 0 and 100."
            }
            guard let d1 = (condition.value3 ?? "").parsedDecimalDouble(), d1 >= 0 else {
                return "Distance must be a valid non-negative number."
            }
            if condition.comparisonOperator == .between {
                guard let d2 = (condition.value4 ?? "").parsedDecimalDouble(), d2 >= d1 else {
                    return "Max distance must be a number greater than or equal to min distance."
                }
                condition.value4 = normalizedNumberString(condition.value4)
            }
            condition.value2 = normalizedNumberString(condition.value2)
            condition.value3 = normalizedNumberString(condition.value3)
        default:
            guard let v1 = condition.value1.parsedDecimalDouble() else {
                return "Enter a valid numeric value."
            }
            if condition.conditionType == .overWaterPercent && (v1 < 0 || v1 > 100) {
                return "Percentage must be between 0 and 100."
            }
            if condition.comparisonOperator == .between {
                guard let v2 = (condition.value2 ?? "").parsedDecimalDouble() else {
                    return "Enter a valid numeric max value."
                }
                if condition.conditionType == .overWaterPercent && (v2 < 0 || v2 > 100) {
                    return "Max percentage must be between 0 and 100."
                }
                if v2 < v1 {
                    return "Max value must be greater than or equal to min value."
                }
                condition.value2 = normalizedNumberString(condition.value2)
            }
            condition.value1 = normalizedNumberString(condition.value1) ?? condition.value1
        }
        return nil
    }
    
    var body: some View {
        Form {
            if !isFirst {
                Section(header: Text("Logical Operator")) {
                    Picker("Operator", selection: $condition.logicalOperator) {
                        ForEach(LogicalOperator.allCases) { op in
                            Text(op.rawValue).tag(op)
                        }
                    }
                    .pickerStyle(SegmentedPickerStyle())
                }
            }
            
            Section(header: Text("Condition Type")) {
                Picker("Type", selection: $condition.conditionType) {
                    ForEach(RuleConditionType.allCases) { type in
                        Text(type.rawValue).tag(type)
                    }
                }
                .pickerStyle(.menu)
                .onChange(of: condition.conditionType) { _, newType in
                    validationError = nil
                    condition.comparisonOperator = newType.requiresComparison ? (condition.comparisonOperator ?? .lessThan) : nil
                    condition.speedCalculationType = (newType == .speed || newType == .elevation) ? (condition.speedCalculationType ?? .average) : nil
                    condition.value1 = newType == .iosActivityType ? "walking" : ""
                    condition.value2 = newType == .iosActivityType ? "50" : nil
                    condition.value3 = nil
                    condition.value4 = nil
                }
            }
            
            if condition.conditionType == .speed || condition.conditionType == .elevation {
                Section(header: Text("Calculation Method")) {
                    Picker("Type", selection: Binding(
                        get: { condition.speedCalculationType ?? .average },
                        set: { condition.speedCalculationType = $0 }
                    )) {
                        Text("Average").tag(SpeedCalculationType.average)
                        Text("Median").tag(SpeedCalculationType.median)
                    }
                    .pickerStyle(SegmentedPickerStyle())
                }
            }
            
            if condition.conditionType.requiresComparison {
                Section(header: Text("Comparison")) {
                    Picker("Operator", selection: Binding(
                        get: { condition.comparisonOperator ?? .lessThan },
                        set: { condition.comparisonOperator = $0 }
                    )) {
                        ForEach(ComparisonOperator.allCases) { op in
                            Text(op.rawValue).tag(op)
                        }
                    }
                    .pickerStyle(SegmentedPickerStyle())
                }
            }
            
            Section(header: Text("Values")) {
                if condition.conditionType == .startingPlace || condition.conditionType == .endingPlace {
                    NavigationLink {
                        RulePlacePickerView(selectedPlaceId: $condition.value1)
                    } label: {
                        HStack {
                            Text("Place")
                            Spacer()
                            Text(placeDisplayName(for: condition.value1))
                                .foregroundColor(condition.value1.isEmpty ? .secondary : .primary)
                                .lineLimit(1)
                        }
                    }
                } else if condition.conditionType == .iosActivityType {
                    Picker("iOS Activity", selection: Binding(
                        get: {
                            let cur = condition.value1.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                            return cur.isEmpty ? "walking" : cur
                        },
                        set: { condition.value1 = $0 }
                    )) {
                        ForEach(availableActivityOptions, id: \.self) { option in
                            Text(option.capitalized).tag(option)
                        }
                    }
                    HStack {
                        Text("Min Percentage")
                        Spacer()
                        TextField("0–100", text: Binding(
                            get: { condition.value2 ?? "" },
                            set: { condition.value2 = $0 }
                        ))
                        .keyboardType(.numbersAndPunctuation)
                        .multilineTextAlignment(.trailing)
                        .focused($fieldIsFocused)
                        Text("%")
                            .foregroundColor(.secondary)
                    }
                } else if condition.conditionType == .distanceFromPlace {
                    NavigationLink {
                        RulePlacePickerView(selectedPlaceId: $condition.value1)
                    } label: {
                        HStack {
                            Text("Place")
                            Spacer()
                            Text(placeDisplayName(for: condition.value1))
                                .foregroundColor(condition.value1.isEmpty ? .secondary : .primary)
                                .lineLimit(1)
                        }
                    }
                    HStack {
                        Text(condition.comparisonOperator == .between ? "Min Distance" : "Distance")
                        Spacer()
                        TextField("0", text: Binding(
                            get: { condition.value3 ?? "" },
                            set: { condition.value3 = $0 }
                        ))
                        .keyboardType(.numbersAndPunctuation)
                        .multilineTextAlignment(.trailing)
                        .focused($fieldIsFocused)
                        Text("m")
                            .foregroundColor(.secondary)
                    }
                    
                    if condition.comparisonOperator == .between {
                        HStack {
                            Text("Max Distance")
                            Spacer()
                            TextField("0", text: Binding(
                                get: { condition.value4 ?? "" },
                                set: { condition.value4 = $0 }
                            ))
                            .keyboardType(.numbersAndPunctuation)
                            .multilineTextAlignment(.trailing)
                            .focused($fieldIsFocused)
                            Text("m")
                                .foregroundColor(.secondary)
                        }
                    }
                    
                    HStack {
                        Text("Required Percentage")
                        Spacer()
                        TextField("0–100", text: Binding(
                            get: { condition.value2 ?? "" },
                            set: { condition.value2 = $0 }
                        ))
                        .keyboardType(.numbersAndPunctuation)
                        .multilineTextAlignment(.trailing)
                        .focused($fieldIsFocused)
                        Text("%")
                            .foregroundColor(.secondary)
                    }
                } else {
                    HStack {
                        Text(condition.comparisonOperator == .between ? "Min Value" : "Value")
                        Spacer()
                        TextField("0", text: $condition.value1)
                            .keyboardType(.numbersAndPunctuation)
                            .multilineTextAlignment(.trailing)
                            .focused($fieldIsFocused)
                        if !valueUnitLabel.isEmpty {
                            Text(valueUnitLabel)
                                .foregroundColor(.secondary)
                        }
                    }
                    
                    if condition.comparisonOperator == .between {
                        HStack {
                            Text("Max Value")
                            Spacer()
                            TextField("0", text: Binding(
                                get: { condition.value2 ?? "" },
                                set: { condition.value2 = $0 }
                            ))
                            .keyboardType(.numbersAndPunctuation)
                            .multilineTextAlignment(.trailing)
                            .focused($fieldIsFocused)
                            if !valueUnitLabel.isEmpty {
                                Text(valueUnitLabel)
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                }
            }

            if let validationError {
                Section {
                    Label(validationError, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundColor(.red)
                }
            }
        }
        .navigationTitle(onSave == nil ? "Edit Condition" : "New Condition")
        .onAppear {
            if condition.conditionType.requiresComparison && condition.comparisonOperator == nil {
                condition.comparisonOperator = .lessThan
            }
            if (condition.conditionType == .speed || condition.conditionType == .elevation) && condition.speedCalculationType == nil {
                condition.speedCalculationType = .average
            }
            if condition.conditionType == .iosActivityType && condition.value1.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                condition.value1 = "walking"
            }
        }
        .onDisappear {
            if onSave == nil {
                _ = validateAndNormalize()
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { fieldIsFocused = false }
            }
            if let onSave = onSave {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Add") {
                        if let err = validateAndNormalize() {
                            validationError = err
                        } else {
                            validationError = nil
                            onSave(condition)
                        }
                    }
                }
            }
        }
    }
}

private struct RulePlacePickerView: View {
    @Binding var selectedPlaceId: String
    @Environment(\.dismiss) private var dismiss
    @State private var searchText = ""

    private var filteredPlaces: [Place] {
        let all = PlaceManager.shared.getAllPlaces()
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return all }
        return all.filter {
            $0.name.matchesLiberalSearch(trimmed) ||
            ($0.streetAddress?.matchesLiberalSearch(trimmed) ?? false)
        }
    }

    var body: some View {
        List(filteredPlaces, id: \.placeId) { place in
            Button {
                selectedPlaceId = place.placeId
                dismiss()
            } label: {
                HStack(spacing: 10) {
                    PlaceIconView(icon: place.customIcon)
                        .frame(width: 24, height: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(place.name)
                            .foregroundColor(.primary)
                        if let address = place.streetAddress, !address.isEmpty {
                            Text(address)
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer()
                    if place.placeId == selectedPlaceId {
                        Image(systemName: "checkmark")
                            .foregroundColor(.accentColor)
                    }
                }
            }
            .buttonStyle(.plain)
        }
        .searchable(text: $searchText, prompt: "Search places")
        .navigationTitle("Select Place")
        .navigationBarTitleDisplayMode(.inline)
    }
}
