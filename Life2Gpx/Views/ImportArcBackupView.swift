import SwiftUI
import UniformTypeIdentifiers

struct ImportArcBackupView: View {
    @State private var scanResult: ArcBackupScanResult?
    @State private var isScanning = true
    @State private var scanError: String?
    @State private var selectedExternalURL: URL?
    @State private var showFolderPicker = false

    // Scope & Conservative Protection Options
    @State private var importPlaces = true
    @State private var importTimeline = true
    @State private var existingDayPolicy: ArcExistingDayPolicy = .skipExisting
    @State private var moveToDoneAfterImport = true

    // Timeline Processing Options
    @State private var applyLife2GpxRules = true
    @State private var downsampleIntervalSeconds: Int = {
        let current = SettingsManager.shared.minimumUpdateInterval
        let choices = [10, 20, 30, 60]
        return choices.min(by: { abs($0 - current) < abs($1 - current) }) ?? 20
    }()
    @State private var useDateRangeFilter = false
    @State private var startDate: Date = Calendar.current.date(byAdding: .year, value: -10, to: Date()) ?? Date()
    @State private var endDate: Date = Date()

    // Place Duplicate Options (matches ImportPlacesView defaults)
    @State private var showPlaceOptions = false
    @State private var ignoreDuplicates = false
    @State private var addIdToExisting = true
    @State private var radiusHandling: ImportPlacesView.RadiusHandlingOption = .smaller
    @State private var overwriteExistingMetadata = false
    @State private var mergeMetadata = true
    @State private var duplicateDistanceThreshold: Double = 20

    // Run / Confirmation State
    @State private var showReplaceConfirmation = false
    @State private var activeRunRequest: ArcImportRunRequest?

    private let intervalOptions = [10, 20, 30, 60]

    private static let shortDateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateStyle = .medium
        df.timeStyle = .none
        return df
    }()

    var body: some View {
        List {
            sourceSection

            if isScanning {
                Section {
                    HStack {
                        Spacer()
                        ProgressView("Scanning Arc backup folder...")
                        Spacer()
                    }
                    .padding(.vertical, 8)
                }
            } else if let scanError {
                Section {
                    Label(scanError, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                }
            } else if let scan = scanResult, !scan.isEmpty {
                backupSummarySection(scan)
                scopeSection(scan)
                dataProtectionSection(scan)
                if importTimeline && scan.hasTimeline {
                    timelineOptionsSection
                }
                if importPlaces && scan.hasPlaces {
                    placeOptionsSection
                }
                actionSection(scan)
            } else {
                emptyStateSection
            }
        }
        .navigationTitle("Import Arc Backup")
        .fileImporter(
            isPresented: $showFolderPicker,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let picked = urls.first {
                    selectedExternalURL = picked
                    Task { await runScan(url: picked, isExternal: true) }
                }
            case .failure(let error):
                scanError = error.localizedDescription
            }
        }
        .alert("Replace Existing GPX Days?", isPresented: $showReplaceConfirmation) {
            Button("Cancel", role: .cancel) {}
            Button("Backup & Replace", role: .destructive) {
                launchImport(isDryRun: false)
            }
        } message: {
            if let scan = scanResult {
                Text("Up to \(scan.overlappingDayCount) existing Life2Gpx day(s) fall within this backup's date range. A local backup will be saved before replacing each file, or switch to \"Skip Existing (Safest)\" to leave existing days untouched.")
            }
        }
        .duoSheet(item: $activeRunRequest, style: .rightPane, allowsBackdropDismiss: false, onDismiss: {
            let targetURL = selectedExternalURL ?? ArcBackupScanner.defaultAppImportRoot()
            let isExt = selectedExternalURL != nil
            Task { await runScan(url: targetURL, isExternal: isExt) }
        }) { request in
            NavigationStack {
                ArcImportProgressView(scan: request.scan, options: request.options)
            }
        }
        .onAppear {
            if scanResult == nil {
                Task { await runScan(url: ArcBackupScanner.defaultAppImportRoot(), isExternal: false) }
            }
        }
    }

    // MARK: - Sections

    private var sourceSection: some View {
        Section {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(selectedExternalURL == nil ? "App Import Folder" : "Selected External Folder")
                        .font(.subheadline.weight(.medium))
                    Text(selectedExternalURL?.lastPathComponent ?? "Documents/Import/Arc")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Button("Choose Folder…") {
                    showFolderPicker = true
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            if selectedExternalURL != nil {
                Button("Use App Import/Arc Folder Instead") {
                    selectedExternalURL = nil
                    Task { await runScan(url: ArcBackupScanner.defaultAppImportRoot(), isExternal: false) }
                }
                .font(.caption)
            }
        } header: {
            Text("Backup Source")
        } footer: {
            Text("Drop your Arc Backups folder (containing Place, TimelineItem, and LocomotionSample) into Files → On My iPhone → Life2Gpx → Import → Arc, or choose it directly from iCloud Drive.")
        }
    }

    private var emptyStateSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Label("No Arc backup found", systemImage: "folder.badge.questionmark")
                    .font(.headline)
                    .foregroundStyle(.secondary)
                Text("Expected subfolders named Place, TimelineItem, and/or LocomotionSample inside Import/Arc (or inside a Backups subfolder). Tap \"Choose Folder…\" above to pick your Arc Backups folder directly.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 6)
        }
    }

    private func backupSummarySection(_ scan: ArcBackupScanResult) -> some View {
        Section("Detected Backup") {
            if scan.placeFileCount > 0 {
                LabeledContent("Places", value: "\(scan.placeFileCount.formatted()) files")
            }
            if scan.timelineItemFileCount > 0 {
                LabeledContent("Timeline Items", value: "\(scan.timelineItemFileCount.formatted()) files")
            }
            if scan.uniqueWeekCount > 0 {
                let conflictNote = scan.rawSampleFileCount > scan.uniqueWeekCount
                    ? " (\(scan.rawSampleFileCount.formatted()) files, conflicts auto-deduped)"
                    : ""
                LabeledContent("Sample Weeks", value: "\(scan.uniqueWeekCount) weeks\(conflictNote)")
            }
            if let earliest = scan.earliestDate, let latest = scan.latestDate {
                LabeledContent(
                    "Date Span",
                    value: "\(Self.shortDateFormatter.string(from: earliest)) – \(Self.shortDateFormatter.string(from: latest))"
                )
            }
            if scan.existingGpxDayCount > 0 {
                HStack(spacing: 8) {
                    Image(systemName: scan.overlappingDayCount > 0 ? "shield.lefthalf.filled" : "checkmark.shield.fill")
                        .foregroundStyle(scan.overlappingDayCount > 0 ? .orange : .green)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(scan.overlappingDayCount > 0
                             ? "\(scan.overlappingDayCount) existing Life2Gpx day(s) overlap this range"
                             : "No overlap with your \(scan.existingGpxDayCount) existing Life2Gpx day(s)")
                            .font(.subheadline)
                        if scan.overlappingDayCount > 0 {
                            Text("Protected according to your Existing Days policy below.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    private func scopeSection(_ scan: ArcBackupScanResult) -> some View {
        Section("What to Import") {
            Toggle(isOn: $importPlaces) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Places")
                    Text(scan.hasPlaces
                         ? "Merge Arc places while keeping existing IDs, custom icons & polygons"
                         : "No Place folder detected")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .disabled(!scan.hasPlaces)

            Toggle(isOn: $importTimeline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Timeline (Visits & Tracks)")
                    Text(scan.hasTimeline
                         ? "Reconstruct daily GPX files week-by-week with low memory usage"
                         : "No TimelineItem or LocomotionSample folder detected")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .disabled(!scan.hasTimeline)
        }
    }

    private func dataProtectionSection(_ scan: ArcBackupScanResult) -> some View {
        Section {
            if importTimeline && scan.hasTimeline {
                Picker("Existing Days", selection: $existingDayPolicy) {
                    ForEach(ArcExistingDayPolicy.allCases) { policy in
                        Text(policy.rawValue).tag(policy)
                    }
                }
            }

            if scan.isExternalFolder {
                HStack {
                    Text("Move to Import/Done After Import")
                    Spacer()
                    Text("External (Read-Only)")
                        .foregroundStyle(.secondary)
                }
            } else {
                Toggle("Move to Import/Done After Import", isOn: $moveToDoneAfterImport)
            }
        } header: {
            Text("Existing Data Protection")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if importTimeline && scan.hasTimeline {
                    Text(existingDayPolicy.summaryDescription)
                }
                if scan.isExternalFolder {
                    Text("External folders are read-only and never modified or moved.")
                } else if moveToDoneAfterImport {
                    Text(importTimeline && useDateRangeFilter
                         ? "Timeline folders stay in Import/Arc while Date Range filtering is active so you can import remaining dates later."
                         : "After a full import completes without canceling, imported folders in Import/Arc are moved into Import/Done.")
                } else {
                    Text("Backup files in Import/Arc will remain untouched after import.")
                }
            }
        }
    }

    private var timelineOptionsSection: some View {
        Section {
            Toggle("Use Life2Gpx Rules & Cleanup", isOn: $applyLife2GpxRules)

            Picker("Track Point Interval", selection: $downsampleIntervalSeconds) {
                ForEach(intervalOptions, id: \.self) { seconds in
                    Text("\(seconds)s").tag(seconds)
                }
            }

            Toggle("Limit to Date Range", isOn: $useDateRangeFilter)
            if useDateRangeFilter {
                DatePicker("From", selection: $startDate, displayedComponents: .date)
                DatePicker("To", selection: $endDate, in: startDate..., displayedComponents: .date)
            }
        } header: {
            Text("Timeline Options")
        } footer: {
            Text("Rules & Cleanup applies your Life2Gpx offline activity rules, merges micro-round-trips, deduplicates inflated step counts, preserves evening returns home, and repairs corrupt Arc flip-flop days directly from raw GPS samples.")
        }
    }

    private var placeOptionsSection: some View {
        Section("Places Deduplication") {
            DisclosureGroup("Place Merge Options", isExpanded: $showPlaceOptions) {
                Toggle("Ignore Duplicates", isOn: $ignoreDuplicates)
                if !ignoreDuplicates {
                    Toggle("Add Arc ID to Existing Places", isOn: $addIdToExisting)
                    Picker("Radius Handling", selection: $radiusHandling) {
                        ForEach(ImportPlacesView.RadiusHandlingOption.allCases, id: \.self) { opt in
                            Text(opt.rawValue).tag(opt)
                        }
                    }
                    Toggle("Overwrite Existing Metadata", isOn: $overwriteExistingMetadata)
                    if !overwriteExistingMetadata {
                        Toggle("Merge Missing Metadata", isOn: $mergeMetadata)
                    }
                    HStack {
                        Text("Duplicate Distance")
                        Spacer()
                        TextField("meters", value: $duplicateDistanceThreshold, format: .number)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 60)
                        Text("m")
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func actionSection(_ scan: ArcBackupScanResult) -> some View {
        let canRun = (importPlaces && scan.hasPlaces) || (importTimeline && scan.hasTimeline)
        return Section {
            Button {
                launchImport(isDryRun: true)
            } label: {
                Label("Dry Run Preview (No Changes Written)", systemImage: "eye")
                    .frame(maxWidth: .infinity, alignment: .center)
            }
            .disabled(!canRun)

            Button {
                if importTimeline && existingDayPolicy == .replaceWithBackup && scan.overlappingDayCount > 0 {
                    showReplaceConfirmation = true
                } else {
                    launchImport(isDryRun: false)
                }
            } label: {
                Label("Start Arc Import", systemImage: "square.and.arrow.down")
                    .font(.headline)
                    .frame(maxWidth: .infinity, alignment: .center)
            }
            .buttonStyle(.borderedProminent)
            .listRowBackground(Color.clear)
            .disabled(!canRun)
        } footer: {
            Text("Tip: Run a Dry Run Preview first (or limit to a 1-week range) to inspect how your visits, tracks, and any corrupt Arc days will be reconstructed before writing anything to disk.")
        }
    }

    // MARK: - Helpers

    private func runScan(url: URL, isExternal: Bool) async {
        isScanning = true
        scanError = nil
        let result = await Task.detached(priority: .userInitiated) {
            ArcBackupScanner.scan(rootURL: url, isExternalFolder: isExternal)
        }.value

        scanResult = result
        importPlaces = result.hasPlaces
        importTimeline = result.hasTimeline
        if let earliest = result.earliestDate { startDate = earliest }
        if let latest = result.latestDate { endDate = latest }
        if result.isExternalFolder { moveToDoneAfterImport = false }
        isScanning = false
    }

    private func buildOptions(isDryRun: Bool) -> ArcImportOptions {
        ArcImportOptions(
            importPlaces: importPlaces && (scanResult?.hasPlaces ?? false),
            importTimeline: importTimeline && (scanResult?.hasTimeline ?? false),
            existingDayPolicy: existingDayPolicy,
            useDateRangeFilter: useDateRangeFilter,
            startDate: startDate,
            endDate: max(startDate, endDate),
            applyLife2GpxRules: applyLife2GpxRules,
            downsampleIntervalSeconds: downsampleIntervalSeconds,
            placeImportOptions: ImportOptions(
                ignoreDuplicates: ignoreDuplicates,
                addIdToExisting: addIdToExisting,
                radiusHandling: radiusHandling,
                overwriteExistingMetadata: overwriteExistingMetadata,
                mergeMetadata: mergeMetadata,
                duplicateDistanceThreshold: max(0, duplicateDistanceThreshold)
            ),
            keepSourceFilesAfterImport: (scanResult?.isExternalFolder == true) ? true : !moveToDoneAfterImport,
            isDryRun: isDryRun
        )
    }

    private func launchImport(isDryRun: Bool) {
        guard let scan = scanResult else { return }
        activeRunRequest = ArcImportRunRequest(scan: scan, options: buildOptions(isDryRun: isDryRun))
    }
}

private struct ArcImportRunRequest: Identifiable {
    let id = UUID()
    let scan: ArcBackupScanResult
    let options: ArcImportOptions
}

// MARK: - Live Progress & Dry Run Report Sheet

struct ArcImportProgressView: View {
    let scan: ArcBackupScanResult
    let options: ArcImportOptions

    @Environment(\.dismiss) private var dismiss
    @Environment(\.duoDismiss) private var duoDismiss
    @State private var cancelFlag = ImportCancelFlag()
    @State private var progress = ArcImportProgress(
        phaseTitle: "Preparing...",
        detail: "",
        fractionCompleted: 0.0
    )
    @State private var report: ArcImportReport?

    var body: some View {
        List {
            if let report {
                completionSummarySection(report)
                if !report.corruptDaysRepaired.isEmpty {
                    corruptDaysSection(report.corruptDaysRepaired)
                }
                if !report.dayPreviews.isEmpty {
                    dayPreviewsSection(report.dayPreviews)
                }
                if !report.errors.isEmpty {
                    errorsSection(report.errors)
                }
                if !report.timingReport.isEmpty {
                    TimingReportView(
                        timingReport: report.timingReport,
                        startTime: report.startedAt,
                        endTime: report.endedAt
                    )
                }
            } else {
                liveProgressSection
            }
        }
        .navigationTitle(options.isDryRun ? "Arc Dry Run" : "Importing Arc Backup")
        .navigationBarTitleDisplayMode(.inline)
        .interactiveDismissDisabled(report == nil)
        .toolbar {
            if report != nil {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        if let duoDismiss {
                            duoDismiss()
                        } else {
                            dismiss()
                        }
                    }
                }
            }
        }
        .task {
            await executeImport()
        }
    }

    private var liveProgressSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(progress.phaseTitle)
                        .font(.headline)
                    Spacer()
                    Text("\(Int((progress.fractionCompleted * 100).rounded()))%")
                        .font(.subheadline.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                if !progress.detail.isEmpty {
                    Text(progress.detail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                ProgressView(value: min(1.0, max(0.0, progress.fractionCompleted)))
                    .progressViewStyle(.linear)
                    .animation(.linear(duration: 0.15), value: progress.fractionCompleted)

                VStack(alignment: .leading, spacing: 4) {
                    if options.importPlaces {
                        Text("Places: +\(progress.placesAdded) added, \(progress.placesMerged) merged, \(progress.placesDuplicates) matched")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if options.importTimeline {
                        Text("Days: \(progress.daysCreated) new • \(progress.daysSkippedExisting) skipped • \(progress.daysMerged) merged • \(progress.daysReplaced) replaced")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("Timeline: \(progress.totalVisitsImported) visits, \(progress.totalTracksImported) tracks • \(progress.corruptDaysRepaired) corrupt days repaired")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.vertical, 6)

            Button("Cancel", role: .destructive) {
                cancelFlag.cancel()
                progress.phaseTitle = "Canceling cleanly..."
            }
            .frame(maxWidth: .infinity, alignment: .center)
        }
    }

    private func completionSummarySection(_ report: ArcImportReport) -> some View {
        Section {
            HStack(spacing: 10) {
                Image(systemName: report.wasCanceled
                      ? "xmark.circle.fill"
                      : (report.isDryRun ? "eye.circle.fill" : "checkmark.circle.fill"))
                    .font(.title2)
                    .foregroundStyle(report.wasCanceled ? .orange : (report.isDryRun ? .blue : .green))
                VStack(alignment: .leading, spacing: 2) {
                    Text(report.wasCanceled
                         ? "Import Canceled"
                         : (report.isDryRun ? "Dry Run Complete (No Files Changed)" : "Import Complete"))
                        .font(.headline)
                    if report.isDryRun {
                        Text("Nothing was written to places.json or Gpx/.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.vertical, 4)

            if options.importPlaces {
                LabeledContent("Places Added", value: "\(report.placesAdded)")
                LabeledContent("Places Updated/Merged", value: "\(report.placesMerged)")
                LabeledContent("Existing Places Matched", value: "\(report.placesDuplicates)")
            }

            if options.importTimeline {
                LabeledContent(report.isDryRun ? "Days to Create" : "Days Created", value: "\(report.daysCreated)")
                if report.daysSkippedExisting > 0 {
                    LabeledContent("Existing Days Skipped (Protected)", value: "\(report.daysSkippedExisting)")
                }
                if report.daysMerged > 0 {
                    LabeledContent(report.isDryRun ? "Days to Merge" : "Days Merged", value: "\(report.daysMerged)")
                }
                if report.daysReplaced > 0 {
                    LabeledContent(report.isDryRun ? "Days to Replace" : "Days Replaced (Backed Up)", value: "\(report.daysReplaced)")
                }
                LabeledContent("Visits", value: "\(report.totalVisitsImported)")
                LabeledContent("Tracks", value: "\(report.totalTracksImported)")
                if report.roundTripsAbsorbed > 0 {
                    LabeledContent("Micro Round-Trips Cleaned", value: "\(report.roundTripsAbsorbed)")
                }
                if !report.corruptDaysRepaired.isEmpty {
                    LabeledContent("Corrupt Arc Days Repaired", value: "\(report.corruptDaysRepaired.count)")
                }
                if report.unknownTracksCount > 0 {
                    LabeledContent("Unknown Tracks Remaining", value: "\(report.unknownTracksCount)")
                }
            }
        } header: {
            Text("Summary")
        }
    }

    private func corruptDaysSection(_ dates: [String]) -> some View {
        Section {
            DisclosureGroup("Reconstructed \(dates.count) corrupt flip-flop day(s) from raw GPS") {
                Text(dates.joined(separator: ", "))
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
    }

    private func dayPreviewsSection(_ previews: [ArcDryRunDayPreview]) -> some View {
        Section("Sample Reconstructed Days (\(previews.count))") {
            ForEach(previews) { day in
                DisclosureGroup {
                    if day.items.isEmpty {
                        Text("Existing day left untouched.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(day.items) { item in
                            HStack(spacing: 8) {
                                Text(item.localTimeString)
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .frame(width: 58, alignment: .leading)
                                Image(systemName: item.isVisit ? "mappin.circle.fill" : "point.topleft.down.curvedto.point.bottomright.up")
                                    .font(.caption)
                                    .foregroundStyle(item.isVisit ? .blue : .green)
                                Text(item.label)
                                    .font(.caption)
                                    .lineLimit(1)
                                Spacer()
                                if !item.isVisit {
                                    Text("\(item.pointCount) pts")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                if item.steps > 0 {
                                    Text("\(item.steps) stp")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(day.dateString)
                                .font(.subheadline.monospacedDigit().weight(.medium))
                            Spacer()
                            Text(day.action)
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.secondary.opacity(0.15))
                                .clipShape(Capsule())
                        }
                        HStack(spacing: 6) {
                            Text("\(day.visitCount)w / \(day.trackCount)t")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            if day.wasCorruptRepaired {
                                Text("• Repaired from \(day.rawArcItemCount) corrupt items")
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                            } else if day.roundTripsAbsorbed > 0 {
                                Text("• \(day.roundTripsAbsorbed) round-trip cleaned")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
    }

    private func errorsSection(_ errors: [ImportFileError]) -> some View {
        Section("Warnings & Errors (\(errors.count))") {
            ForEach(errors.prefix(50)) { err in
                VStack(alignment: .leading, spacing: 4) {
                    Text(err.filename)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                    Text(err.error)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                }
            }
        }
    }

    private func executeImport() async {
        let currentScan = scan
        let currentOptions = options
        let flag = cancelFlag

        let finishedReport = await Task.detached(priority: .utility) {
            await ArcBackupImporter.runImport(
                scan: currentScan,
                options: currentOptions,
                cancelFlag: flag,
                onProgress: { updated in
                    DispatchQueue.main.async {
                        self.progress = updated
                    }
                }
            )
        }.value

        self.report = finishedReport
        if !finishedReport.isDryRun && (finishedReport.daysCreated + finishedReport.daysMerged + finishedReport.daysReplaced > 0 || finishedReport.placesAdded + finishedReport.placesMerged > 0) {
            NotificationCenter.default.post(name: .gpxDataDidChange, object: nil)
        }
    }
}

#Preview {
    NavigationStack {
        ImportArcBackupView()
    }
}
