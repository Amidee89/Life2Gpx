//
//  BackupBrowserView.swift
//  Life2Gpx
//
//  Direct day-picker Backup Inspector: lazily loads ONLY the currently selected
//  day's backups (instant open with zero full-archive stat storm), lets users
//  browse days with backups via the header day picker (< [Date] > + UICalendarView),
//  compares Current vs Backup timelines side by side across all fields, extensions,
//  and root <TimelineGroups>, and safely recovers any backup snapshot.
//

import SwiftUI
import UIKit

enum BackupBrowserSourceFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case local = "Local"
    case iCloud = "iCloud"

    var id: String { rawValue }
}

struct BackupBrowserView: View {
    @State private var localDayKeys: Set<String> = []
    @State private var iCloudDayKeys: Set<String> = []
    @State private var isInitialIndexLoading = true
    @State private var sourceFilter: BackupBrowserSourceFilter = .all

    @State private var selectedDate: Date = Date()
    @State private var showCalendarPicker = false

    /// Loaded lazily ONLY for the currently active day!
    @State private var dayEntries: [BackupEntry] = []
    @State private var selectedEntryId: String?
    @State private var lastComparedEntryId: String?

    @State private var currentSummary: BackupTimelineSummary?
    @State private var backupSummary: BackupTimelineSummary?
    @State private var diffReport: BackupDiffReport?
    @State private var isLoadingDay = false
    @State private var loadGeneration = 0

    @State private var showRecoverConfirmation = false
    @State private var showDeleteBackupConfirmation = false
    @State private var isRecovering = false
    @State private var statusBannerText: String?
    @State private var errorMessage = ""
    @State private var showError = false

    // MARK: - Active Day Keys & Navigation

    private var hasAnyICloudBackups: Bool {
        !iCloudDayKeys.isEmpty
    }

    private var availableDayKeys: Set<String> {
        switch sourceFilter {
        case .all: return localDayKeys.union(iCloudDayKeys)
        case .local: return localDayKeys
        case .iCloud: return iCloudDayKeys
        }
    }

    /// Chronological (oldest -> newest) day keys for `<` / `>` stepping.
    private var chronologicalDayKeys: [String] {
        availableDayKeys.sorted()
    }

    private var selectedDayKey: String {
        AvailableDaysCalendarPolicy.dayKey(for: selectedDate)
    }

    private var activeDayKey: String? {
        if availableDayKeys.contains(selectedDayKey) {
            return selectedDayKey
        }
        return chronologicalDayKeys.last
    }

    private var activeDayDate: Date {
        if let key = activeDayKey, let d = BackupBrowserService.dateForDayKey(key) {
            return d
        }
        return selectedDate
    }

    private var activeChronologicalIndex: Int? {
        guard let key = activeDayKey else { return nil }
        return chronologicalDayKeys.firstIndex(of: key)
    }

    private var previousBackupDayDate: Date? {
        guard let idx = activeChronologicalIndex, idx > 0 else { return nil }
        return BackupBrowserService.dateForDayKey(chronologicalDayKeys[idx - 1])
    }

    private var nextBackupDayDate: Date? {
        guard let idx = activeChronologicalIndex, idx + 1 < chronologicalDayKeys.count else { return nil }
        return BackupBrowserService.dateForDayKey(chronologicalDayKeys[idx + 1])
    }

    private var minBackupDate: Date {
        if let first = chronologicalDayKeys.first, let d = BackupBrowserService.dateForDayKey(first) {
            return d
        }
        return selectedDate
    }

    private var maxBackupDate: Date {
        if let last = chronologicalDayKeys.last, let d = BackupBrowserService.dateForDayKey(last) {
            return d
        }
        return selectedDate
    }

    private var filteredDayEntries: [BackupEntry] {
        switch sourceFilter {
        case .all: return dayEntries
        case .local: return dayEntries.filter(\.source.isLocal)
        case .iCloud: return dayEntries.filter(\.source.isICloud)
        }
    }

    private var selectedEntry: BackupEntry? {
        if let id = selectedEntryId,
           let match = filteredDayEntries.first(where: { $0.id == id }) {
            return match
        }
        return filteredDayEntries.first
    }

    // MARK: - Body

    var body: some View {
        VStack(spacing: 0) {
            if isInitialIndexLoading && availableDayKeys.isEmpty {
                Spacer()
                ProgressView("Loading backups…")
                Spacer()
            } else if availableDayKeys.isEmpty {
                emptyStateView
            } else {
                // Header Day Picker (< [Dec 29, 2026] >)
                dayPickerHeaderBar

                if let statusBannerText {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundColor(.green)
                        Text(statusBannerText)
                            .font(.caption.weight(.semibold))
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Color.green.opacity(0.14))
                }

                // Backup version selector chips for this day only
                backupVersionPickerStrip

                Divider()

                // Two-column header (Current | Selected Backup)
                twoColumnHeaderBar

                // Clear diff status banner
                if let diffReport, currentSummary?.isReadable == true, backupSummary?.isReadable == true {
                    diffStatusBanner(diffReport)
                }

                Divider()

                // Side-by-side timeline columns
                if isLoadingDay {
                    Spacer()
                    ProgressView("Comparing timelines…")
                    Spacer()
                } else {
                    ScrollView {
                        HStack(alignment: .top, spacing: 0) {
                            timelineColumn(
                                summary: currentSummary ?? .missing(),
                                annotations: diffReport?.currentAnnotations ?? [:],
                                diffColor: .orange,
                                emptyTitle: "No current file",
                                emptySubtitle: "This day has no local GPX file right now."
                            )
                            .frame(maxWidth: .infinity, alignment: .topLeading)

                            Rectangle()
                                .fill(Color(.separator))
                                .frame(width: 1)

                            timelineColumn(
                                summary: backupSummary ?? .missing(),
                                annotations: diffReport?.backupAnnotations ?? [:],
                                diffColor: .green,
                                emptyTitle: "No backup selected",
                                emptySubtitle: "Select a backup above to preview it."
                            )
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                        }
                        .padding(.bottom, 16)
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if !availableDayKeys.isEmpty {
                recoveryBottomBar
            }
        }
        .navigationTitle("Backup browser")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                if hasAnyICloudBackups {
                    Menu {
                        Picker("Source", selection: $sourceFilter) {
                            ForEach(BackupBrowserSourceFilter.allCases) { filter in
                                Text(filter.rawValue).tag(filter)
                            }
                        }
                    } label: {
                        Image(systemName: sourceFilter == .all ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                    }
                }

                if let entry = selectedEntry, entry.source.isLocal {
                    Button(role: .destructive) {
                        showDeleteBackupConfirmation = true
                    } label: {
                        Image(systemName: "trash")
                            .foregroundColor(.red)
                    }
                    .disabled(isRecovering)
                }
            }
        }
        .sheet(isPresented: $showCalendarPicker) {
            AvailableDaysCalendarSheet(
                selectedDate: $selectedDate,
                minDate: minBackupDate,
                maxDate: maxBackupDate,
                availableDayKeys: availableDayKeys,
                allowTodayWithoutData: false,
                quickJumpTitle: "Latest",
                quickJumpDate: maxBackupDate,
                footerSingularLabel: "day with backups",
                footerPluralLabel: "days with backups"
            )
            .presentationDetents([.fraction(0.66), .large])
            .presentationDragIndicator(.visible)
        }
        .onAppear {
            loadInitialLocalIndexAndCurrentDay()
        }
        .onChange(of: selectedDate) { _, _ in
            statusBannerText = nil
            selectedEntryId = nil
            loadActiveDayEntriesAndCompare()
        }
        .onChange(of: sourceFilter) { _, _ in
            statusBannerText = nil
            if !availableDayKeys.contains(selectedDayKey), let latest = chronologicalDayKeys.last,
               let latestDate = BackupBrowserService.dateForDayKey(latest) {
                selectedDate = latestDate
            } else {
                selectedEntryId = filteredDayEntries.first?.id
                compareActiveEntryOnly()
            }
        }
        .onChange(of: selectedEntryId) { _, newId in
            guard newId != lastComparedEntryId else { return }
            compareActiveEntryOnly()
        }
        .alert("Recover This Backup?", isPresented: $showRecoverConfirmation) {
            Button("Recover", role: .destructive) {
                performRecovery()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            if let key = activeDayKey, let entry = selectedEntry {
                Text("Replace the current timeline for \(key) with backup \"\(entry.chipTitle)\"?\n\nA safety backup of your current file will be saved first so you can undo this recovery.")
            }
        }
        .alert("Delete Local Backup?", isPresented: $showDeleteBackupConfirmation) {
            Button("Delete", role: .destructive) {
                performDeleteSelectedLocalBackup()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            if let entry = selectedEntry {
                Text("Permanently remove local backup file \"\(entry.fileName)\"? Your current GPX file will not be affected.")
            }
        }
        .alert("Backup Action Failed", isPresented: $showError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage)
        }
    }

    // MARK: - Day Picker Header Bar

    private var dayPickerHeaderBar: some View {
        HStack(spacing: 8) {
            Spacer(minLength: 0)

            Button(action: {
                if let prevDate = previousBackupDayDate {
                    selectedDate = prevDate
                }
            }) {
                Image(systemName: "chevron.left")
                    .frame(minWidth: 34, minHeight: 34)
                    .contentShape(Rectangle())
                    .foregroundColor(previousBackupDayDate == nil ? .gray : .blue)
            }
            .disabled(previousBackupDayDate == nil)

            Button(action: {
                showCalendarPicker = true
            }) {
                HStack(spacing: 6) {
                    Image(systemName: "calendar")
                        .font(.caption)
                        .foregroundColor(.blue)
                    Text(activeDayDate, format: .dateTime.day().month(.abbreviated).year())
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.primary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color(.tertiarySystemFill))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain)

            Button(action: {
                if let nextDate = nextBackupDayDate {
                    selectedDate = nextDate
                }
            }) {
                Image(systemName: "chevron.right")
                    .frame(minWidth: 34, minHeight: 34)
                    .contentShape(Rectangle())
                    .foregroundColor(nextBackupDayDate == nil ? .gray : .blue)
            }
            .disabled(nextBackupDayDate == nil)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(Color(.systemBackground))
    }

    // MARK: - Backup Version Strip & Headers

    private var backupVersionPickerStrip: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Backups for this day (\(filteredDayEntries.count))")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.secondary)
                Spacer()
                if let entry = selectedEntry {
                    Text(entry.source.badgeLabel)
                        .font(.caption2.weight(.semibold))
                        .foregroundColor(entry.source.isICloud ? .blue : (entry.isOriginal ? .indigo : .secondary))
                }
            }
            .padding(.horizontal, 12)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(filteredDayEntries) { entry in
                        let isSelected = entry.id == selectedEntry?.id
                        Button {
                            selectedEntryId = entry.id
                            statusBannerText = nil
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: entry.source.systemImage)
                                    .font(.caption)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(entry.chipTitle)
                                        .font(.caption.weight(.semibold))
                                        .lineLimit(1)
                                    Text(entry.chipSubtitle)
                                        .font(.caption2)
                                        .opacity(0.85)
                                        .lineLimit(1)
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(isSelected ? Color.blue : Color(.secondarySystemFill))
                            .foregroundColor(isSelected ? .white : .primary)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12)
            }
        }
        .padding(.vertical, 8)
        .background(Color(.secondarySystemBackground).opacity(0.6))
    }

    private var twoColumnHeaderBar: some View {
        HStack(spacing: 0) {
            columnHeader(
                title: "Current",
                subtitle: compactSummaryStats(currentSummary),
                accent: .orange
            )
            .frame(maxWidth: .infinity)

            Rectangle()
                .fill(Color(.separator))
                .frame(width: 1, height: 42)

            columnHeader(
                title: selectedEntry?.chipTitle ?? "Backup",
                subtitle: compactSummaryStats(backupSummary),
                accent: .green
            )
            .frame(maxWidth: .infinity)
        }
        .background(Color(.systemBackground))
    }

    private func columnHeader(title: String, subtitle: String, accent: Color) -> some View {
        VStack(spacing: 2) {
            HStack(spacing: 5) {
                Circle()
                    .fill(accent)
                    .frame(width: 7, height: 7)
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
            }
            Text(subtitle)
                .font(.caption2)
                .foregroundColor(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
    }

    private func diffStatusBanner(_ report: BackupDiffReport) -> some View {
        Group {
            if report.isIdentical {
                HStack(spacing: 5) {
                    Image(systemName: "equal.circle.fill")
                        .foregroundColor(.green)
                    Text("Identical (all items, groups & extensions match)")
                        .font(.caption2.weight(.medium))
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5)
                .background(Color.green.opacity(0.08))
            } else {
                HStack(spacing: 5) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .foregroundColor(.orange)
                    let reasonSummary = report.summaryReasons.prefix(3).joined(separator: ", ")
                    let countPrefix = report.totalDifferingRowCount > 0
                        ? "\(report.totalDifferingRowCount) \(report.totalDifferingRowCount == 1 ? "difference" : "differences")"
                        : "Metadata differs"
                    Text(reasonSummary.isEmpty ? countPrefix : "\(countPrefix) · \(reasonSummary)")
                        .font(.caption2.weight(.semibold))
                        .foregroundColor(.primary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color.orange.opacity(0.12))
            }
        }
    }

    // MARK: - Side-by-Side Columns

    private func timelineColumn(
        summary: BackupTimelineSummary,
        annotations: [String: BackupRowDiffAnnotation],
        diffColor: Color,
        emptyTitle: String,
        emptySubtitle: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if !summary.exists {
                VStack(spacing: 6) {
                    Image(systemName: "doc.questionmark")
                        .font(.title3)
                        .foregroundColor(.secondary)
                    Text(emptyTitle)
                        .font(.caption.weight(.semibold))
                    Text(emptySubtitle)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 32)
                .padding(.horizontal, 10)
            } else if !summary.isReadable {
                VStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.title3)
                        .foregroundColor(.orange)
                    Text(summary.errorMessage ?? "Unreadable GPX")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 32)
                .padding(.horizontal, 10)
            } else if summary.items.isEmpty {
                Text("Empty day (0 items)")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28)
            } else {
                ForEach(summary.items) { item in
                    let annotation = annotations[item.id]
                    compactTimelineRow(item: item, annotation: annotation, highlightColor: diffColor)
                    Divider()
                        .padding(.leading, 8)
                }
            }
        }
    }

    private func compactTimelineRow(
        item: BackupTimelineRowItem,
        annotation: BackupRowDiffAnnotation?,
        highlightColor: Color
    ) -> some View {
        let isHighlighted = annotation != nil

        return HStack(alignment: .top, spacing: 6) {
            RoundedRectangle(cornerRadius: 2)
                .fill(isHighlighted ? highlightColor : Color.clear)
                .frame(width: 3)
                .padding(.vertical, 3)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(item.timeText)
                        .font(.caption2.weight(.bold))
                        .monospacedDigit()
                    if !item.durationText.isEmpty {
                        Text(item.durationText)
                            .font(.caption2)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 2)
                    if item.isWaypoint {
                        PlaceIconView(icon: item.icon, font: .system(size: 11), fallbackColor: .gray)
                    } else {
                        let tint = item.colorHex.flatMap(Color.init(hex:)) ?? .blue
                        PlaceIconView(icon: item.icon, font: .system(size: 11), fallbackColor: tint)
                    }
                }

                Text(item.title)
                    .font(.caption.weight(.medium))
                    .foregroundColor(.primary)
                    .lineLimit(2)

                if let groupId = item.groupId, !groupId.isEmpty {
                    HStack(spacing: 3) {
                        PlaceIconView(
                            icon: (item.groupIcon?.isEmpty == false) ? item.groupIcon : "rectangle.stack.fill",
                            font: .system(size: 9),
                            fallbackColor: .indigo
                        )
                        Text((item.groupName?.isEmpty == false) ? item.groupName! : "Group \(groupId)")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(.indigo)
                            .lineLimit(1)
                    }
                }

                if item.meters > 0 || item.steps > 0 || !item.isWaypoint {
                    HStack(spacing: 5) {
                        if item.meters > 0 {
                            Text(item.meters < 1000 ? "\(item.meters) m" : String(format: "%.1f km", Double(item.meters) / 1000.0))
                        }
                        if item.steps > 0 {
                            Text("\(item.steps) stp")
                        }
                        if !item.isWaypoint {
                            Text("\(item.pointCount) pts")
                        }
                    }
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                }

                if let annotation, !annotation.badgeText.isEmpty {
                    Text(annotation.badgeText)
                        .font(.system(size: 9, weight: .semibold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(highlightColor.opacity(0.18))
                        .foregroundColor(highlightColor)
                        .clipShape(Capsule())
                        .padding(.top, 1)
                }
            }
            .padding(.vertical, 6)
            .padding(.trailing, 6)
        }
        .padding(.leading, 4)
        .background(isHighlighted ? highlightColor.opacity(0.08) : Color.clear)
    }

    private var recoveryBottomBar: some View {
        VStack(spacing: 6) {
            if let entry = selectedEntry {
                Text("Recovers \"\(entry.chipTitle)\" and saves a safety backup of Current first.")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }

            Button {
                showRecoverConfirmation = true
            } label: {
                HStack(spacing: 6) {
                    if isRecovering {
                        ProgressView()
                            .controlSize(.small)
                            .tint(.white)
                    } else {
                        Image(systemName: "arrow.counterclockwise.circle.fill")
                    }
                    Text(isRecovering ? "Recovering…" : "Recover This Backup")
                        .font(.subheadline.weight(.semibold))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
            }
            .buttonStyle(.borderedProminent)
            .disabled(selectedEntry == nil || isRecovering || (backupSummary?.isReadable == false))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private var emptyStateView: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: 42))
                .foregroundColor(.secondary.opacity(0.7))
            Text("No Backups Found")
                .font(.headline)
            Text("Backups are automatically created in Backups/Gpx whenever you edit a day's timeline (or synced via iCloud Backup).")
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Fast Lazy Loading (Active Day Only)

    private func loadInitialLocalIndexAndCurrentDay() {
        isInitialIndexLoading = true
        let todayKey = AvailableDaysCalendarPolicy.dayKey(for: Date())

        // Phase 1: Instant local folder-name index (zero stat calls!) + load ONLY the initial day
        Task.detached(priority: .userInitiated) {
            let localKeys = BackupBrowserService.scanLocalBackupDayKeys()
            let initialKey: String? = localKeys.contains(todayKey) ? todayKey : localKeys.first

            await MainActor.run {
                self.localDayKeys = Set(localKeys)
                if let initialKey, let d = BackupBrowserService.dateForDayKey(initialKey) {
                    self.selectedDate = d
                }
                self.isInitialIndexLoading = false
                self.loadActiveDayEntriesAndCompare()
            }

            // Phase 2: Lightweight iCloud day-key discovery in background (never blocks initial render!)
            let remoteKeys = BackupBrowserService.scanICloudBackupDayKeys()
            await MainActor.run {
                self.iCloudDayKeys = Set(remoteKeys)
                // If there were no local backups at all, jump to latest iCloud day now
                if self.localDayKeys.isEmpty, let latestRemote = remoteKeys.first,
                   let d = BackupBrowserService.dateForDayKey(latestRemote) {
                    self.selectedDate = d
                    self.loadActiveDayEntriesAndCompare()
                }
            }
        }
    }

    /// Loads backup entries and compares Current vs Backup ONLY for the currently active day.
    private func loadActiveDayEntriesAndCompare() {
        guard let dayKey = activeDayKey,
              let targetDate = BackupBrowserService.dateForDayKey(dayKey) else {
            dayEntries = []
            currentSummary = nil
            backupSummary = nil
            diffReport = nil
            return
        }

        loadGeneration += 1
        let expectedGen = loadGeneration
        isLoadingDay = true
        let preferredEntryId = selectedEntryId

        Task {
            let deviceID = await MainActor.run {
                UIDevice.current.identifierForVendor?.uuidString
            }

            let result: ([BackupEntry], BackupTimelineSummary, BackupTimelineSummary, BackupDiffReport, String?) = await Task.detached(priority: .userInitiated) {
                let entries = BackupBrowserService.loadBackupEntries(
                    forDayKey: dayKey,
                    includeICloud: true,
                    currentDeviceID: deviceID
                )
                let chosen: BackupEntry? = {
                    if let preferredEntryId, let match = entries.first(where: { $0.id == preferredEntryId }) {
                        return match
                    }
                    return entries.first
                }()

                let places = PlaceManager.shared.getAllPlaces()
                let trackTypes = PreferencesManager.shared.trackTypes
                let currentURL = BackupBrowserService.currentLocalFileURL(forDayKey: dayKey, date: targetDate)
                let current = BackupBrowserService.loadTimelineSummary(
                    from: currentURL,
                    forDate: targetDate,
                    places: places,
                    trackTypes: trackTypes
                )
                let backup: BackupTimelineSummary
                if let chosen {
                    backup = BackupBrowserService.loadTimelineSummary(
                        from: chosen.fileURL,
                        forDate: targetDate,
                        places: places,
                        trackTypes: trackTypes
                    )
                } else {
                    backup = .missing()
                }
                let report = BackupBrowserService.compare(current: current, backup: backup)
                return (entries, current, backup, report, chosen?.id)
            }.value

            await MainActor.run {
                guard self.loadGeneration == expectedGen else { return }
                self.dayEntries = result.0
                self.lastComparedEntryId = result.4
                self.selectedEntryId = result.4
                self.currentSummary = result.1
                self.backupSummary = result.2
                self.diffReport = result.3
                self.isLoadingDay = false
            }
        }
    }

    /// When switching between backup chips on the SAME day, only re-parses the newly chosen backup file
    /// (reusing `currentSummary` already in memory!).
    private func compareActiveEntryOnly() {
        guard let dayKey = activeDayKey,
              let targetDate = BackupBrowserService.dateForDayKey(dayKey) else {
            return
        }
        guard let chosen = selectedEntry else {
            backupSummary = .missing()
            if let current = currentSummary {
                diffReport = BackupBrowserService.compare(current: current, backup: .missing())
            }
            return
        }

        loadGeneration += 1
        let expectedGen = loadGeneration
        let cachedCurrent = currentSummary
        isLoadingDay = true

        Task.detached(priority: .userInitiated) {
            let places = PlaceManager.shared.getAllPlaces()
            let trackTypes = PreferencesManager.shared.trackTypes
            let current: BackupTimelineSummary
            if let cachedCurrent {
                current = cachedCurrent
            } else {
                let currentURL = BackupBrowserService.currentLocalFileURL(forDayKey: dayKey, date: targetDate)
                current = BackupBrowserService.loadTimelineSummary(
                    from: currentURL,
                    forDate: targetDate,
                    places: places,
                    trackTypes: trackTypes
                )
            }
            let backup = BackupBrowserService.loadTimelineSummary(
                from: chosen.fileURL,
                forDate: targetDate,
                places: places,
                trackTypes: trackTypes
            )
            let report = BackupBrowserService.compare(current: current, backup: backup)

            await MainActor.run {
                guard self.loadGeneration == expectedGen else { return }
                self.lastComparedEntryId = chosen.id
                self.currentSummary = current
                self.backupSummary = backup
                self.diffReport = report
                self.isLoadingDay = false
            }
        }
    }

    private func performRecovery() {
        guard let entry = selectedEntry else { return }
        let targetDate = activeDayDate
        let targetKey = activeDayKey ?? selectedDayKey
        isRecovering = true
        statusBannerText = nil

        BackupBrowserService.recoverBackup(entry, forDate: targetDate) { result in
            isRecovering = false
            switch result {
            case .success:
                statusBannerText = "Recovered \"\(entry.chipTitle)\" for \(targetKey)."
                localDayKeys.insert(targetKey)
                loadActiveDayEntriesAndCompare()
            case .failure(let error):
                errorMessage = error.localizedDescription
                showError = true
            }
        }
    }

    private func performDeleteSelectedLocalBackup() {
        guard let entry = selectedEntry, let dayKey = activeDayKey else { return }
        do {
            try BackupBrowserService.deleteLocalBackup(entry)
            statusBannerText = "Deleted local backup."
            dayEntries.removeAll { $0.id == entry.id }
            if !dayEntries.contains(where: \.source.isLocal) {
                localDayKeys.remove(dayKey)
            }
            if filteredDayEntries.isEmpty, let fallbackKey = chronologicalDayKeys.last,
               let fallbackDate = BackupBrowserService.dateForDayKey(fallbackKey) {
                selectedDate = fallbackDate
            } else {
                selectedEntryId = filteredDayEntries.first?.id
                compareActiveEntryOnly()
            }
        } catch {
            errorMessage = error.localizedDescription
            showError = true
        }
    }

    private func compactSummaryStats(_ summary: BackupTimelineSummary?) -> String {
        guard let summary else { return "Loading…" }
        guard summary.exists else { return "No file" }
        guard summary.isReadable else { return "Unreadable" }
        return "\(summary.waypointCount)v · \(summary.trackCount)t · \(summary.totalSteps) stp"
    }
}
