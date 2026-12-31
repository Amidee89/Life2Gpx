import SwiftUI
import MapKit
import CoreGPX

struct DataCleanupView: View {
    @EnvironmentObject var locationManager: LocationManager

    @State private var isLoadingAvailableDays = true
    @State private var availableDayKeys: Set<String> = []
    @State private var earliestDate: Date = Date()
    @State private var latestDate: Date = Date()

    @State private var selectedStartDate: Date = Date()
    @State private var selectedEndDate: Date = Date()

    @State private var isScanning = false
    @State private var scanProgressCurrent = 0
    @State private var scanProgressTotal = 0
    @State private var scanCurrentDayKey = ""
    @State private var scanTask: Task<Void, Never>?

    @State private var scanSummary: DataCleanupScanSummary?
    @State private var selectedCategoryFilter: DataCleanupIssueCategory? = nil
    @State private var fixingIssueIDs: Set<String> = []
    @State private var isBatchFixing = false
    @State private var showFixAllConfirmation = false
    @State private var statusMessage: String?
    @State private var inspectedIssue: DataCleanupIssue?

    private var requiresRangeSelectionPrompt: Bool {
        availableDayKeys.count > DataCleanupService.rangePromptDayThreshold
    }

    private var filteredIssues: [DataCleanupIssue] {
        guard let summary = scanSummary else { return [] }
        return summary.issues.filter { issue in
            if let filter = selectedCategoryFilter, issue.category != filter {
                return false
            }
            return true
        }
    }

    private var groupedDayKeys: [String] {
        Array(Set(filteredIssues.map(\.dayKey))).sorted(by: >)
    }

    private var autoFixableFilteredIssues: [DataCleanupIssue] {
        filteredIssues.filter { !$0.isResolved && $0.fixAction.isAutoFixable }
    }

    var body: some View {
        List {
            if isLoadingAvailableDays {
                Section {
                    HStack {
                        Spacer()
                        ProgressView("Checking available GPX history…")
                        Spacer()
                    }
                    .padding(.vertical, 12)
                }
            } else if availableDayKeys.isEmpty {
                Section {
                    VStack(spacing: 8) {
                        Image(systemName: "tray")
                            .font(.largeTitle)
                            .foregroundColor(.secondary)
                        Text("No GPX days available to analyze.")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 20)
                }
            } else {
                // Step 1: Date Range Selection Section
                Section(header: Text("Analysis Range")) {
                    if requiresRangeSelectionPrompt {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "calendar.badge.exclamationmark")
                                .foregroundColor(.orange)
                                .font(.title3)
                            Text("You have \(availableDayKeys.count) recorded days. Choose the date range you want to analyze to keep scanning fast.")
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.vertical, 2)
                    } else {
                        Text("\(availableDayKeys.count) recorded day\(availableDayKeys.count == 1 ? "" : "s") available.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            let isAllSelected = Calendar.autoupdatingCurrent.isDate(selectedStartDate, inSameDayAs: earliestDate)
                                && Calendar.autoupdatingCurrent.isDate(selectedEndDate, inSameDayAs: latestDate)
                            presetChip("All (\(availableDayKeys.count)d)", isSelected: isAllSelected) {
                                selectedStartDate = earliestDate
                                selectedEndDate = latestDate
                            }
                            presetChip("30d") { applyPreset(days: 30) }
                            presetChip("90d") { applyPreset(days: 90) }
                            presetChip("This Year") { applyThisYearPreset() }
                            presetChip("Last Year") { applyLastYearPreset() }
                        }
                        .padding(.vertical, 2)
                    }

                    DatePicker("From", selection: $selectedStartDate, in: earliestDate...latestDate, displayedComponents: .date)
                        .onChange(of: selectedStartDate) { _, newStart in
                            if newStart > selectedEndDate {
                                selectedEndDate = newStart
                            }
                        }

                    DatePicker("To", selection: $selectedEndDate, in: selectedStartDate...latestDate, displayedComponents: .date)

                    if isScanning {
                        VStack(alignment: .leading, spacing: 8) {
                            ProgressView(
                                value: Double(scanProgressCurrent),
                                total: Double(max(1, scanProgressTotal))
                            )
                            HStack {
                                Text("Analyzing \(scanCurrentDayKey) (\(scanProgressCurrent)/\(scanProgressTotal))")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .monospacedDigit()
                                Spacer()
                                Button("Cancel", role: .destructive) {
                                    scanTask?.cancel()
                                    isScanning = false
                                }
                                .font(.caption.weight(.semibold))
                                .buttonStyle(.borderless)
                            }
                        }
                        .padding(.vertical, 4)
                    } else {
                        Button(action: startScan) {
                            HStack {
                                Spacer()
                                Label(scanSummary == nil ? "Analyze Selected Range" : "Re-Analyze Selected Range", systemImage: "magnifyingglass.circle.fill")
                                    .fontWeight(.semibold)
                                Spacer()
                            }
                        }
                    }
                }

                // Checks legend
                if scanSummary == nil && !isScanning {
                    Section(header: Text("What Data Cleanup Checks")) {
                        ForEach(DataCleanupIssueCategory.allCases) { category in
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: category.systemImage)
                                    .foregroundColor(color(for: category))
                                    .frame(width: 22)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(category.rawValue)
                                        .font(.subheadline.weight(.medium))
                                    Text(category.description)
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                            }
                        }
                    }
                }

                // Results dashboard
                if let summary = scanSummary {
                    Section(header: Text("Scan Summary (\(summary.daysScanned) days)")) {
                        if summary.issues.isEmpty {
                            HStack(spacing: 10) {
                                Image(systemName: "checkmark.seal.fill")
                                    .foregroundColor(.green)
                                    .font(.title2)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("No Issues Found")
                                        .font(.headline)
                                    Text("All \(summary.daysScanned) analyzed days look clean across all 5 checks.")
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                            }
                            .padding(.vertical, 4)
                        } else {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    filterChip(
                                        title: "All (\(summary.unresolvedCount))",
                                        isSelected: selectedCategoryFilter == nil,
                                        tint: .accentColor
                                    ) {
                                        selectedCategoryFilter = nil
                                    }

                                    ForEach(DataCleanupIssueCategory.allCases) { cat in
                                        let count = summary.count(for: cat)
                                        filterChip(
                                            title: "\(cat.rawValue) (\(count))",
                                            isSelected: selectedCategoryFilter == cat,
                                            tint: color(for: cat)
                                        ) {
                                            selectedCategoryFilter = (selectedCategoryFilter == cat) ? nil : cat
                                        }
                                    }
                                }
                                .padding(.vertical, 4)
                            }

                            Text("Tap any issue to inspect and edit that day in the full timeline view.")
                                .font(.caption)
                                .foregroundColor(.secondary)

                            if !autoFixableFilteredIssues.isEmpty {
                                Button(action: {
                                    showFixAllConfirmation = true
                                }) {
                                    HStack {
                                        if isBatchFixing {
                                            ProgressView()
                                                .controlSize(.small)
                                            Text("Applying fixes…")
                                        } else {
                                            Image(systemName: "wand.and.stars")
                                            Text("Fix All Auto-Fixable (\(autoFixableFilteredIssues.count))")
                                                .fontWeight(.semibold)
                                        }
                                    }
                                }
                                .disabled(isBatchFixing)
                            }

                            if let statusMessage {
                                Text(statusMessage)
                                    .font(.caption)
                                    .foregroundColor(.green)
                            }
                        }
                    }

                    // Day-grouped issues
                    ForEach(groupedDayKeys, id: \.self) { dayKey in
                        let dayIssues = filteredIssues.filter { $0.dayKey == dayKey }
                        Section(header: Text("\(dayKey) (\(dayIssues.count))")) {
                            ForEach(dayIssues) { issue in
                                issueRow(issue)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Data Cleanup")
        .onAppear {
            loadAvailableDates()
        }
        .onDisappear {
            scanTask?.cancel()
        }
        .onReceive(NotificationCenter.default.publisher(for: .placesDidChange)) { notification in
            let changedIds = notification.userInfo?["placeIds"] as? [String]
            handlePlacesDidChange(changedPlaceIds: changedIds)
        }
        .duoSheet(item: $inspectedIssue, style: .fullDuoSplit) { issue in
            DataCleanupDayInspectCard(
                issue: issue,
                onDismissInspect: {
                    var daysToRefresh: [String: Date] = [issue.dayKey: issue.date]
                    if let placeId = issue.affectedPlaceId, let summary = scanSummary {
                        for item in summary.issues where item.affectedPlaceId == placeId {
                            daysToRefresh[item.dayKey] = item.date
                        }
                    }
                    let list = daysToRefresh.map { (date: $0.value, dayKey: $0.key) }
                    reanalyzeDays(list, statusPrefix: "Re-evaluated \(list.count) day\(list.count == 1 ? "" : "s")")
                }
            )
            .environmentObject(locationManager)
        }
        .alert("Apply \(autoFixableFilteredIssues.count) Automatic Fixes?", isPresented: $showFixAllConfirmation) {
            Button("Apply Fixes", role: .destructive) {
                fixAllVisibleIssues()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("A local backup of each modified GPX file will be saved automatically before any changes are written.")
        }
    }

    // MARK: - Subviews

    private func issueRow(_ issue: DataCleanupIssue) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: issue.isResolved ? "checkmark.circle.fill" : issue.category.systemImage)
                    .foregroundColor(issue.isResolved ? .green : color(for: issue.category))
                    .font(.body)
                    .padding(.top, 1)

                VStack(alignment: .leading, spacing: 3) {
                    Text(issue.title)
                        .font(.subheadline.weight(.semibold))
                        .strikethrough(issue.isResolved)
                        .foregroundColor(issue.isResolved ? .secondary : .primary)

                    Text(issue.detail)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 4)

                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundColor(.secondary.opacity(0.6))
                    .padding(.top, 4)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture {
                inspectedIssue = issue
            }

            if !issue.isResolved && (issue.fixAction.isAutoFixable || issue.enlargeRadiusProposal != nil) {
                VStack(alignment: .trailing, spacing: 6) {
                    if let proposal = issue.enlargeRadiusProposal {
                        HStack {
                            Spacer()
                            Button(action: {
                                enlargeRadiusAndReevaluate(issue: issue, proposal: proposal)
                            }) {
                                if fixingIssueIDs.contains(issue.id) {
                                    ProgressView()
                                        .controlSize(.small)
                                } else {
                                    Label(
                                        "Enlarge radius +\(proposal.deltaMeters)m (\(Int(proposal.currentRadius))m → \(Int(proposal.proposedRadius))m)",
                                        systemImage: "arrow.up.left.and.arrow.down.right"
                                    )
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(Color.blue.opacity(0.14))
                                    .foregroundColor(.blue)
                                    .clipShape(Capsule())
                                }
                            }
                            .buttonStyle(.borderless)
                            .disabled(fixingIssueIDs.contains(issue.id) || isBatchFixing)
                        }
                    }

                    if issue.fixAction.isAutoFixable {
                        HStack {
                            Spacer()
                            Button(action: {
                                fixSingleIssue(issue)
                            }) {
                                if fixingIssueIDs.contains(issue.id) {
                                    ProgressView()
                                        .controlSize(.small)
                                } else {
                                    Text(issue.fixAction.buttonTitle)
                                        .font(.caption.weight(.semibold))
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(color(for: issue.category).opacity(0.15))
                                        .foregroundColor(color(for: issue.category))
                                        .clipShape(Capsule())
                                }
                            }
                            .buttonStyle(.borderless)
                            .disabled(fixingIssueIDs.contains(issue.id) || isBatchFixing)
                        }
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func presetChip(_ title: String, isSelected: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(isSelected ? .semibold : .medium))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(isSelected ? Color.accentColor : Color(.tertiarySystemFill))
                .foregroundColor(isSelected ? .white : .primary)
                .clipShape(Capsule())
        }
        .buttonStyle(.borderless)
    }

    private func filterChip(title: String, isSelected: Bool, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(isSelected ? tint : tint.opacity(0.12))
                .foregroundColor(isSelected ? .white : tint)
                .clipShape(Capsule())
        }
        .buttonStyle(.borderless)
    }

    private func color(for category: DataCleanupIssueCategory) -> Color {
        switch category {
        case .overlappingItems: return .red
        case .missingTimeRange: return .indigo
        case .trackTypeFlipFlop: return .orange
        case .extremeFragmentation: return .pink
        case .nonsensicalSpeedType: return .purple
        case .placeOutsideRadius: return .teal
        }
    }

    // MARK: - Actions

    private func loadAvailableDates() {
        isLoadingAvailableDays = true
        GPXManager.shared.getAvailableDates { keys, earliest, latest in
            self.availableDayKeys = keys
            let cal = Calendar.autoupdatingCurrent
            let normEarliest = cal.startOfDay(for: earliest ?? Date())
            let normLatest = cal.startOfDay(for: latest ?? Date())
            self.earliestDate = normEarliest
            self.latestDate = max(normEarliest, normLatest)

            if keys.count > DataCleanupService.rangePromptDayThreshold {
                let ninetyDaysAgo = cal.date(byAdding: .day, value: -89, to: normLatest) ?? normEarliest
                self.selectedStartDate = max(normEarliest, ninetyDaysAgo)
                self.selectedEndDate = normLatest
            } else {
                self.selectedStartDate = normEarliest
                self.selectedEndDate = normLatest
            }
            self.isLoadingAvailableDays = false
        }
    }

    private func applyPreset(days: Int) {
        let cal = Calendar.autoupdatingCurrent
        let start = cal.date(byAdding: .day, value: -(days - 1), to: latestDate) ?? earliestDate
        selectedStartDate = max(earliestDate, start)
        selectedEndDate = latestDate
    }

    private func applyThisYearPreset() {
        let cal = Calendar.autoupdatingCurrent
        let year = cal.component(.year, from: latestDate)
        if let jan1 = cal.date(from: DateComponents(year: year, month: 1, day: 1)) {
            selectedStartDate = max(earliestDate, jan1)
            selectedEndDate = latestDate
        }
    }

    private func applyLastYearPreset() {
        let cal = Calendar.autoupdatingCurrent
        let year = cal.component(.year, from: Date()) - 1
        if let jan1 = cal.date(from: DateComponents(year: year, month: 1, day: 1)),
           let dec31 = cal.date(from: DateComponents(year: year, month: 12, day: 31)) {
            selectedStartDate = max(earliestDate, min(jan1, latestDate))
            selectedEndDate = max(selectedStartDate, min(dec31, latestDate))
        }
    }

    private func startScan() {
        scanTask?.cancel()
        isScanning = true
        statusMessage = nil
        scanSummary = nil
        scanProgressCurrent = 0
        scanProgressTotal = 0
        scanCurrentDayKey = ""

        let start = selectedStartDate
        let end = selectedEndDate
        let keys = availableDayKeys

        scanTask = Task {
            let result = await DataCleanupService.shared.scanDateRange(
                from: start,
                to: end,
                availableDayKeys: keys,
                onProgress: { scanned, total, dayKey in
                    Task { @MainActor in
                        self.scanProgressCurrent = scanned
                        self.scanProgressTotal = total
                        self.scanCurrentDayKey = dayKey
                    }
                }
            )
            await MainActor.run {
                self.isScanning = false
                self.scanSummary = result
            }
        }
    }

    private func enlargeRadiusAndReevaluate(issue: DataCleanupIssue, proposal: EnlargeRadiusProposal) {
        fixingIssueIDs.insert(issue.id)

        // Collect all unique scanned days that had an issue referencing the same placeId
        var affectedDaysByKey: [String: Date] = [issue.dayKey: issue.date]
        if let summary = scanSummary {
            for item in summary.issues where item.affectedPlaceId == proposal.placeId {
                affectedDaysByKey[item.dayKey] = item.date
            }
        }
        let daysToReevaluate = affectedDaysByKey.map { (date: $0.value, dayKey: $0.key) }

        let beforePlaceIssuesCount = scanSummary?.issues.filter {
            !$0.isResolved && $0.affectedPlaceId == proposal.placeId
        }.count ?? 1

        Task {
            let updatedPlace = DataCleanupService.shared.enlargePlaceRadius(
                placeId: proposal.placeId,
                to: proposal.proposedRadius
            )
            let freshByDay = await DataCleanupService.shared.reanalyzeDays(daysToReevaluate)

            await MainActor.run {
                fixingIssueIDs.remove(issue.id)
                if let summary = scanSummary {
                    let affectedKeys = Set(freshByDay.keys)
                    var merged = summary.issues.filter { !affectedKeys.contains($0.dayKey) }
                    for (_, dayIssues) in freshByDay {
                        merged.append(contentsOf: dayIssues)
                    }
                    scanSummary = DataCleanupScanSummary(daysScanned: summary.daysScanned, issues: merged)

                    let afterPlaceIssuesCount = merged.filter {
                        !$0.isResolved && $0.affectedPlaceId == proposal.placeId
                    }.count
                    let resolvedCount = max(0, beforePlaceIssuesCount - afterPlaceIssuesCount)
                    if updatedPlace != nil {
                        statusMessage = "Enlarged \"\(proposal.placeName)\" by +\(proposal.deltaMeters)m (to \(Int(proposal.proposedRadius))m) and re-evaluated \(daysToReevaluate.count) day\(daysToReevaluate.count == 1 ? "" : "s") — \(resolvedCount) issue\(resolvedCount == 1 ? "" : "s") resolved."
                    } else {
                        statusMessage = "Place \"\(proposal.placeName)\" now uses a polygon perimeter (or was removed) — re-evaluated \(daysToReevaluate.count) day\(daysToReevaluate.count == 1 ? "" : "s")."
                    }
                }
                if updatedPlace != nil {
                    NotificationCenter.default.post(name: .gpxDataDidChange, object: nil)
                }
            }
        }
    }

    private func handlePlacesDidChange(changedPlaceIds: [String]?) {
        guard let summary = scanSummary else { return }

        var affectedDaysByKey: [String: Date] = [:]
        if let changedIds = changedPlaceIds, !changedIds.isEmpty {
            let changedSet = Set(changedIds)
            for item in summary.issues {
                if let pid = item.affectedPlaceId, changedSet.contains(pid) {
                    affectedDaysByKey[item.dayKey] = item.date
                } else if item.category == .placeOutsideRadius && item.affectedPlaceId == nil {
                    // Re-check orphan/unmatched outside-radius issues too
                    affectedDaysByKey[item.dayKey] = item.date
                }
            }
        } else {
            for item in summary.issues where item.category == .placeOutsideRadius {
                affectedDaysByKey[item.dayKey] = item.date
            }
        }

        if let openIssue = inspectedIssue {
            affectedDaysByKey[openIssue.dayKey] = openIssue.date
        }

        guard !affectedDaysByKey.isEmpty else { return }
        let daysList = affectedDaysByKey.map { (date: $0.value, dayKey: $0.key) }
        reanalyzeDays(daysList, statusPrefix: "Place updated — re-evaluated \(daysList.count) day\(daysList.count == 1 ? "" : "s")")
    }

    private func reanalyzeDays(_ days: [(date: Date, dayKey: String)], statusPrefix: String) {
        Task {
            let freshByDay = await DataCleanupService.shared.reanalyzeDays(days)
            await MainActor.run {
                if let summary = scanSummary {
                    let affectedKeys = Set(freshByDay.keys)
                    var merged = summary.issues.filter { !affectedKeys.contains($0.dayKey) }
                    for (_, dayIssues) in freshByDay {
                        merged.append(contentsOf: dayIssues)
                    }
                    scanSummary = DataCleanupScanSummary(daysScanned: summary.daysScanned, issues: merged)
                    let remaining = freshByDay.values.reduce(0) { $0 + $1.count }
                    statusMessage = "\(statusPrefix): \(remaining) issue\(remaining == 1 ? "" : "s") remaining on that day."
                }
                NotificationCenter.default.post(name: .gpxDataDidChange, object: nil)
            }
        }
    }

    private func fixSingleIssue(_ issue: DataCleanupIssue) {
        fixingIssueIDs.insert(issue.id)
        Task {
            let ok = await DataCleanupService.shared.applyFix(for: issue)
            if ok {
                let freshByDay = await DataCleanupService.shared.reanalyzeDays([(date: issue.date, dayKey: issue.dayKey)])
                await MainActor.run {
                    fixingIssueIDs.remove(issue.id)
                    if let summary = scanSummary {
                        var merged = summary.issues.filter { $0.dayKey != issue.dayKey }
                        merged.append(contentsOf: freshByDay[issue.dayKey] ?? [])
                        scanSummary = DataCleanupScanSummary(daysScanned: summary.daysScanned, issues: merged)
                    }
                    statusMessage = "Fixed issue on \(issue.dayKey) (backup saved)."
                    NotificationCenter.default.post(name: .gpxDataDidChange, object: nil)
                }
            } else {
                await MainActor.run {
                    _ = fixingIssueIDs.remove(issue.id)
                }
            }
        }
    }

    private func fixAllVisibleIssues() {
        let targets = autoFixableFilteredIssues
        guard !targets.isEmpty else { return }
        isBatchFixing = true
        statusMessage = nil

        Task {
            var resolvedIDs = Set<String>()
            var touchedDays: [String: Date] = [:]
            for issue in targets {
                let ok = await DataCleanupService.shared.applyFix(for: issue)
                if ok {
                    resolvedIDs.insert(issue.id)
                    touchedDays[issue.dayKey] = issue.date
                }
            }
            let daysList = touchedDays.map { (date: $0.value, dayKey: $0.key) }
            let freshByDay = await DataCleanupService.shared.reanalyzeDays(daysList)

            await MainActor.run {
                isBatchFixing = false
                if let summary = scanSummary {
                    let affectedKeys = Set(freshByDay.keys)
                    var merged = summary.issues.filter { !affectedKeys.contains($0.dayKey) }
                    for (_, dayIssues) in freshByDay {
                        merged.append(contentsOf: dayIssues)
                    }
                    scanSummary = DataCleanupScanSummary(daysScanned: summary.daysScanned, issues: merged)
                }
                statusMessage = "Applied \(resolvedIDs.count) of \(targets.count) fixes across \(touchedDays.count) day\(touchedDays.count == 1 ? "" : "s") (local backups saved)."
                if !resolvedIDs.isEmpty {
                    NotificationCenter.default.post(name: .gpxDataDidChange, object: nil)
                }
            }
        }
    }
}

// MARK: - Day Inspect Card (Normal Map + Timeline View in Context)

struct DataCleanupDayInspectCard: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.duoLayoutMetrics) private var duoMetrics
    @Environment(\.duoDismiss) private var duoDismiss
    @EnvironmentObject var locationManager: LocationManager

    let issue: DataCleanupIssue
    let onDismissInspect: () -> Void

    @State private var dayDate: Date
    @State private var timelineObjects: [TimelineObject] = []
    @State private var selectedTimelineObjectID: UUID? = nil
    @State private var highlightedProblemObjectID: UUID? = nil
    @State private var hasAppliedInitialFocus: Bool = false
    @State private var selectedGroupIDs: Set<UUID> = []
    @State private var scrollPositions: [String: String] = [:]
    @State private var cameraPosition: MapCameraPosition = .automatic

    // Full Edit Mode support inside the card
    @State private var isEditMode: Bool = false
    @State private var selectedEditItems: Set<UUID> = []
    @State private var showDeleteConfirmation = false
    @State private var showMergeTypePicker = false
    @State private var showMergeVisitLocationPicker = false
    @State private var mergeItemsContiguous = true
    @State private var pendingActionSnapshotItems: [TimelineObject] = []
    @State private var pendingSplitItem: TimelineObject?
    @State private var mergedTrackTimelineObject: TimelineObject?
    @State private var mergedVisitTimelineObject: TimelineObject?
    @State private var draftNewVisitObject: TimelineObject?
    @State private var draftNewTrackObject: TimelineObject?
    @State private var showError = false
    @State private var errorMessage = ""

    init(issue: DataCleanupIssue, onDismissInspect: @escaping () -> Void) {
        self.issue = issue
        self.onDismissInspect = onDismissInspect
        _dayDate = State(initialValue: Calendar.autoupdatingCurrent.startOfDay(for: issue.date))
    }

    private func dismissView() {
        if let duoDismiss {
            duoDismiss()
        } else {
            dismiss()
        }
    }

    var body: some View {
        ZStack {
            if duoMetrics.isSideBySide {
                DuoMapSplitView(mapIgnoresTopSafeArea: true) {
                    ZStack(alignment: .bottomLeading) {
                        MapView(
                            timelineObjects: $timelineObjects,
                            selectedTimelineObjectID: $selectedTimelineObjectID,
                            selectedGroupIDs: $selectedGroupIDs,
                            cameraPosition: $cameraPosition,
                            selectedDate: $dayDate,
                            safeAreaTop: duoMetrics.safeAreaInsets.top
                        )

                        Button(action: centerAll) {
                            Image(systemName: "location.viewfinder")
                                .font(.system(size: 16, weight: .semibold))
                                .padding(10)
                                .background(Color.blue)
                                .foregroundColor(.white)
                                .clipShape(Circle())
                                .shadow(radius: 3)
                        }
                        .padding(.leading, 16)
                        .padding(.bottom, 16)
                    }
                } content: {
                    NavigationStack {
                        VStack(spacing: 0) {
                            issueHighlightBanner
                            Divider()
                            inspectTimelineView
                            if isEditMode {
                                editModeBottomBar
                            }
                        }
                        .navigationTitle(issue.dayKey)
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            inspectToolbarContent
                        }
                    }
                }
            } else {
                NavigationStack {
                    GeometryReader { geo in
                        let mapHeight = max(180, min(280, geo.size.height * 0.38))

                        VStack(spacing: 0) {
                            issueHighlightBanner

                            // Real MapView
                            ZStack(alignment: .bottomLeading) {
                                MapView(
                                    timelineObjects: $timelineObjects,
                                    selectedTimelineObjectID: $selectedTimelineObjectID,
                                    selectedGroupIDs: $selectedGroupIDs,
                                    cameraPosition: $cameraPosition,
                                    selectedDate: $dayDate,
                                    safeAreaTop: 0
                                )
                                .frame(height: mapHeight)
                                .clipped()

                                Button(action: centerAll) {
                                    Image(systemName: "location.viewfinder")
                                        .font(.system(size: 16, weight: .semibold))
                                        .padding(10)
                                        .background(Color.blue)
                                        .foregroundColor(.white)
                                        .clipShape(Circle())
                                        .shadow(radius: 3)
                                }
                                .padding(12)
                            }

                            Divider()

                            inspectTimelineView

                            if isEditMode {
                                editModeBottomBar
                            }
                        }
                    }
                    .navigationTitle(issue.dayKey)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        inspectToolbarContent
                    }
                }
            }
        }
        .onAppear {
            reloadDay(force: true)
        }
        .onChange(of: selectedEditItems) { _, newSelection in
            guard isEditMode else { return }
            syncEditSelectionToMap(newSelection)
        }
        .onReceive(NotificationCenter.default.publisher(for: .placesDidChange)) { _ in
            reloadDay(force: true)
        }
        .onDisappear {
            onDismissInspect()
        }
        .alert("Delete \(selectedEditItems.count) item\(selectedEditItems.count == 1 ? "" : "s")?", isPresented: $showDeleteConfirmation) {
            Button("Delete", role: .destructive) {
                performDelete()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("A backup will be created before deleting.")
        }
        .errorBanner(isPresented: $showError, message: errorMessage)
        .duoSheet(isPresented: $showMergeTypePicker, style: .rightPane, detent: .medium) {
            MergeTypePickerView(isContiguous: mergeItemsContiguous) { mergeType in
                showMergeTypePicker = false
                let items = pendingActionSnapshotItems
                switch mergeType {
                case .track:
                    let merged = MergeHelpers.buildMergedTrackTimelineObject(from: items)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        mergedTrackTimelineObject = merged
                    }
                case .visit:
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        showMergeVisitLocationPicker = true
                    }
                }
            }
            .presentationDetents([.medium])
        }
        .duoSheet(item: $mergedTrackTimelineObject, style: .fullDuoSplit) { merged in
            EditTrackView(
                timelineObject: merged,
                fileDate: dayDate,
                onSaveChanges: {},
                customSaveAction: { updatedTrack in
                    let (wps, trks) = MergeHelpers.collectItemsForDeletion(from: pendingActionSnapshotItems)
                    GPXManager.shared.replaceItems(
                        deleteWaypoints: wps,
                        deleteTracks: trks,
                        addWaypoint: nil,
                        addTrack: updatedTrack,
                        forDate: dayDate
                    ) { success in
                        DispatchQueue.main.async {
                            if success {
                                mergedTrackTimelineObject = nil
                                exitEditMode()
                                reloadDay(force: true)
                            } else {
                                errorMessage = "Merge failed. Please try again."
                                showError = true
                            }
                        }
                    }
                }
            )
        }
        .duoSheet(isPresented: $showMergeVisitLocationPicker, style: .fullDuoSplit) {
            MergeLocationPickerView(items: pendingActionSnapshotItems) { selectedPoint in
                showMergeVisitLocationPicker = false
                let merged = MergeHelpers.buildMergedVisitTimelineObject(at: selectedPoint, from: pendingActionSnapshotItems)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    mergedVisitTimelineObject = merged
                }
            }
        }
        .duoSheet(item: $mergedVisitTimelineObject, style: .fullDuoSplit) { merged in
            EditVisitView(
                timelineObject: merged,
                fileDate: dayDate,
                onSave: { _, _ in },
                customSaveAction: { updatedWP, _, _ in
                    let (wps, trks) = MergeHelpers.collectItemsForDeletion(from: pendingActionSnapshotItems)
                    GPXManager.shared.replaceItems(
                        deleteWaypoints: wps,
                        deleteTracks: trks,
                        addWaypoint: updatedWP,
                        addTrack: nil,
                        forDate: dayDate
                    ) { success in
                        DispatchQueue.main.async {
                            if success {
                                mergedVisitTimelineObject = nil
                                exitEditMode()
                                reloadDay(force: true)
                            } else {
                                errorMessage = "Merge failed. Please try again."
                                showError = true
                            }
                        }
                    }
                }
            )
        }
        .duoSheet(
            item: $pendingSplitItem,
            styleProvider: { $0.type == .track ? .fullDuoSplit : .rightPane }
        ) { selected in
            SplitItemView(timelineObject: selected, fileDate: dayDate) {
                pendingSplitItem = nil
                exitEditMode()
                reloadDay(force: true)
            }
        }
        .duoSheet(item: $draftNewVisitObject, style: .fullDuoSplit) { draft in
            EditVisitView(
                timelineObject: draft,
                fileDate: dayDate,
                navigationTitleText: "Add Visit",
                onSave: { _, _ in },
                customSaveAction: { newWP, _, _ in
                    GPXManager.shared.addWaypoint(newWP, forDate: dayDate) { success in
                        DispatchQueue.main.async {
                            if success {
                                draftNewVisitObject = nil
                                exitEditMode()
                                reloadDay(force: true)
                            } else {
                                errorMessage = "Failed to add visit."
                                showError = true
                            }
                        }
                    }
                }
            )
        }
        .duoSheet(item: $draftNewTrackObject, style: .fullDuoSplit) { draft in
            EditTrackView(
                timelineObject: draft,
                fileDate: dayDate,
                navigationTitleText: "Add Track",
                onSaveChanges: {},
                customSaveAction: { newTrack in
                    GPXManager.shared.addTrack(newTrack, forDate: dayDate) { success in
                        DispatchQueue.main.async {
                            if success {
                                draftNewTrackObject = nil
                                exitEditMode()
                                reloadDay(force: true)
                            } else {
                                errorMessage = "Failed to add track."
                                showError = true
                            }
                        }
                    }
                }
            )
        }
    }

    private var issueHighlightBanner: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: issue.category.systemImage)
                .foregroundColor(issueBannerColor)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(issue.title)
                    .font(.caption.weight(.semibold))
                Text(issue.detail)
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(issueBannerColor.opacity(0.1))
    }

    private var inspectTimelineView: some View {
        TimelineView(
            timelineObjects: $timelineObjects,
            selectedTimelineObjectID: $selectedTimelineObjectID,
            scrollPositions: $scrollPositions,
            minDate: dayDate,
            maxDate: dayDate,
            groupingMinutes: 0,
            onRefresh: {
                reloadDay(force: true)
            },
            onSelectItem: { item in
                selectAndCenter(item)
            },
            onSelectGroup: { items in
                selectAndCenterGroup(items)
            },
            selectedDate: $dayDate,
            onEditVisit: { _, _, _ in
                reloadDay(force: true)
            },
            onRecenter: centerAll,
            isEditMode: isEditMode,
            selectedEditItems: $selectedEditItems,
            highlightedObjectID: highlightedProblemObjectID
        )
    }

    @ToolbarContentBuilder
    private var inspectToolbarContent: some ToolbarContent {
        ToolbarItem(placement: .navigationBarLeading) {
            Button(action: {
                withAnimation {
                    isEditMode.toggle()
                    if !isEditMode {
                        selectedEditItems.removeAll()
                        syncEditSelectionToMap([])
                    } else {
                        selectedEditItems.removeAll()
                        selectedTimelineObjectID = nil
                        selectedGroupIDs = []
                        for idx in timelineObjects.indices {
                            timelineObjects[idx].selected = false
                        }
                    }
                }
            }) {
                Image(systemName: "square.and.pencil")
                    .foregroundColor(isEditMode ? .orange : .blue)
            }
            .accessibilityLabel("Toggle Edit Mode")
        }

        ToolbarItem(placement: .navigationBarTrailing) {
            Button("Done") {
                dismissView()
            }
            .fontWeight(.semibold)
        }
    }

    private var issueBannerColor: Color {
        switch issue.category {
        case .overlappingItems: return .red
        case .missingTimeRange: return .indigo
        case .trackTypeFlipFlop: return .orange
        case .extremeFragmentation: return .pink
        case .nonsensicalSpeedType: return .purple
        case .placeOutsideRadius: return .teal
        }
    }

    @ViewBuilder
    private var editModeBottomBar: some View {
        HStack(spacing: 10) {
            if selectedEditItems.isEmpty {
                Button(action: {
                    let fallback = locationManager.currentRawLocation?.coordinate
                    draftNewVisitObject = TimelineDraftBuilder.makeDraftVisit(
                        forDate: dayDate,
                        timelineObjects: timelineObjects,
                        fallbackLocation: fallback
                    )
                }) {
                    Label("Add Visit", systemImage: "mappin.and.ellipse")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(Color.blue)
                        .foregroundColor(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                }

                Button(action: {
                    let fallback = locationManager.currentRawLocation?.coordinate
                    draftNewTrackObject = TimelineDraftBuilder.makeDraftTrack(
                        forDate: dayDate,
                        timelineObjects: timelineObjects,
                        fallbackLocation: fallback
                    )
                }) {
                    Label("Add Track", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(Color.indigo)
                        .foregroundColor(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                }
            } else {
                let selectedItems = timelineObjects.filter { selectedEditItems.contains($0.id) }
                if selectedItems.count == 1, let item = selectedItems.first {
                    if item.type == .track {
                        Button("Convert") {
                            pendingActionSnapshotItems = [item]
                            showMergeVisitLocationPicker = true
                        }
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(Color.blue)
                        .foregroundColor(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                    }

                    Button("Split") {
                        pendingSplitItem = item
                    }
                    .font(.caption.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(Color.blue)
                    .foregroundColor(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                } else {
                    Button("Merge") {
                        pendingActionSnapshotItems = selectedItems
                        mergeItemsContiguous = MergeHelpers.areItemsContiguous(selectedIDs: selectedEditItems, allItems: timelineObjects)
                        showMergeTypePicker = true
                    }
                    .font(.caption.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(Color.blue)
                    .foregroundColor(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                }

                Button("Delete") {
                    pendingActionSnapshotItems = selectedItems
                    showDeleteConfirmation = true
                }
                .font(.caption.weight(.semibold))
                .frame(maxWidth: 80)
                .padding(.vertical, 9)
                .background(Color.red)
                .foregroundColor(.white)
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color(.systemBackground).shadow(color: .black.opacity(0.08), radius: 3, y: -1))
    }

    private func exitEditMode() {
        isEditMode = false
        selectedEditItems.removeAll()
        selectedGroupIDs = []
        for idx in timelineObjects.indices {
            timelineObjects[idx].selected = false
        }
    }

    private func syncEditSelectionToMap(_ selection: Set<UUID>) {
        selectedTimelineObjectID = nil
        selectedGroupIDs = selection
        for idx in timelineObjects.indices {
            timelineObjects[idx].selected = selection.contains(timelineObjects[idx].id)
        }

        if selection.isEmpty {
            centerAll()
            return
        }

        let selectedCoords = CoordinateConverter.forMapDisplay(
            timelineObjects
                .filter { selection.contains($0.id) }
                .flatMap { $0.identifiableCoordinates.flatMap(\.coordinates) }
        )
        if !selectedCoords.isEmpty {
            recenter(on: selectedCoords)
        }
    }

    private func reloadDay(force: Bool) {
        if force {
            TimelineDataStore.shared.invalidate(for: dayDate)
        }
        TimelineDataStore.shared.loadTimeline(for: dayDate, forceRefresh: force) { loaded in
            self.timelineObjects = loaded
            if let problemItem = matchProblematicItem(in: loaded) {
                self.highlightedProblemObjectID = problemItem.id
                if !self.hasAppliedInitialFocus {
                    self.hasAppliedInitialFocus = true
                    self.selectAndCenter(problemItem)
                } else if self.selectedTimelineObjectID == nil {
                    self.centerAll()
                }
            } else {
                self.highlightedProblemObjectID = nil
                self.centerAll()
            }
        }
    }

    private func matchProblematicItem(in objects: [TimelineObject]) -> TimelineObject? {
        guard let targetTime = issue.targetTimestamp, !objects.isEmpty else {
            return nil
        }

        let preferredPool: [TimelineObject]
        if let targetIsTrack = issue.targetIsTrack {
            let filtered = objects.filter { ($0.type == .track) == targetIsTrack }
            preferredPool = filtered.isEmpty ? objects : filtered
        } else {
            preferredPool = objects
        }

        // 1. Exact startDate match within 2 seconds
        if let exact = preferredPool.first(where: { obj in
            guard let start = obj.startDate else { return false }
            return abs(start.timeIntervalSince(targetTime)) <= 2.0
        }) {
            return exact
        }

        // 2. Track containing the targetTimestamp
        if let containing = preferredPool.first(where: { obj in
            guard obj.type == .track, let start = obj.startDate, let end = obj.endDate else { return false }
            return targetTime >= start.addingTimeInterval(-2.0) && targetTime <= end.addingTimeInterval(2.0)
        }) {
            return containing
        }

        // 3. Closest item by startDate
        return preferredPool.min { lhs, rhs in
            let lDiff = abs((lhs.startDate ?? .distantPast).timeIntervalSince(targetTime))
            let rDiff = abs((rhs.startDate ?? .distantPast).timeIntervalSince(targetTime))
            return lDiff < rDiff
        }
    }

    private func centerAll() {
        let coords = CoordinateConverter.forMapDisplay(
            timelineObjects.flatMap { $0.identifiableCoordinates.flatMap(\.coordinates) }
        )
        recenter(on: coords)
        selectedTimelineObjectID = nil
        selectedGroupIDs = []
    }

    private func selectAndCenter(_ item: TimelineObject) {
        for idx in timelineObjects.indices {
            timelineObjects[idx].selected = (timelineObjects[idx].id == item.id)
        }
        selectedTimelineObjectID = item.id
        selectedGroupIDs = []
        let coords = CoordinateConverter.forMapDisplay(item.identifiableCoordinates.flatMap(\.coordinates))
        recenter(on: coords)
    }

    private func selectAndCenterGroup(_ items: [TimelineObject]) {
        let ids = Set(items.map(\.id))
        for idx in timelineObjects.indices {
            timelineObjects[idx].selected = ids.contains(timelineObjects[idx].id)
        }
        selectedTimelineObjectID = nil
        selectedGroupIDs = ids
        let coords = CoordinateConverter.forMapDisplay(items.flatMap { $0.identifiableCoordinates.flatMap(\.coordinates) })
        recenter(on: coords)
    }

    private func recenter(on displayCoords: [CLLocationCoordinate2D]) {
        guard !displayCoords.isEmpty else { return }
        withAnimation(.easeInOut(duration: 0.35)) {
            if MapGeometryUtils.isHugeGlobalRange(for: displayCoords),
               let rect = MapGeometryUtils.boundingMapRect(for: displayCoords, paddingFactor: 1.25) {
                cameraPosition = .rect(rect)
            } else if let region = MapGeometryUtils.boundingRegion(for: displayCoords, paddingFactor: 1.3) {
                cameraPosition = .region(region)
            }
        }
    }

    private func performDelete() {
        let items = pendingActionSnapshotItems
        guard !items.isEmpty else { return }
        let (wps, trks) = MergeHelpers.collectItemsForDeletion(from: items)
        pendingActionSnapshotItems = []
        GPXManager.shared.deleteItems(waypointsToDelete: wps, tracksToDelete: trks, forDate: dayDate) { success in
            DispatchQueue.main.async {
                if success {
                    exitEditMode()
                    reloadDay(force: true)
                } else {
                    errorMessage = "Failed to delete selected items."
                    showError = true
                }
            }
        }
    }
}
