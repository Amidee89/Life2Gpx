import Foundation

// MARK: - Settings JSON Backup Models

struct SettingsBackupBundle: Codable, Equatable {
    static let currentSchemaVersion = 2

    var schemaVersion: Int
    var exportedAt: Date
    var appVersion: String
    var note: String?
    var settings: AppSettingsSnapshot
    var gpxExportSettings: GPXExportSettings
    var trackTypes: [TrackType]?
    var activityRules: [ActivityRule]?
    var splitRules: [SplitRule]?
    var workoutSplitRule: SplitRule?
    var categoryIconOverrides: [String: CategoryIconOverride]?
    var apiKeys: [String: String]?
}

struct AppSettingsSnapshot: Codable, Equatable {
    // App Behaviour & Map
    var loadCurrentDayOnRestoreAfterValue: Int
    var loadCurrentDayOnRestoreAfterUnit: String
    var defaultNewPlaceRadius: Int
    var suggestIncreasePlaceRadius: Bool
    var mergeVisitAddSteps: Bool
    var autoReverseLookupUnknownVisits: Bool
    var proposeAddMidnightPlace: Bool
    var mapCoordinateSystemMode: String
    var showCurrentPositionMode: String
    var visuallyConnectTracksMode: String

    // Timeline
    var timelinePictureDisplayMode: String
    var timelineLocalTimeMode: String
    var timelineShowNumberOfPoints: Bool
    var showTimelineOverlapWarnings: Bool
    var activitySummaryVisibility: String
    var activitySummaryDistanceThreshold: Int
    var photoCacheMemoryMB: Int
    var photoCacheCountLimit: Int

    // Places & Search
    var placeProviderOrder: [String]
    var suggestApplyToOtherPlaces: Bool
    var overwriteExistingAddressOnNewPlaceCreation: Bool
    var updatePlaceInformationMode: String
    var matchUnknownPlacesMode: String
    var findClosePlacesLimit: Int
    var placeSearchDefaultRadius: Int
    var placeSearchKeywordRadius: Int
    var placeSearchPageLimit: Int

    // Location Tracking
    var disableTracking: Bool
    var minimumUpdateInterval: Int
    var stationaryDetectionTimer: Int
    var stationaryStepsUpdateInterval: Int
    var stationaryLocationAccuracy: Int
    var movingLocationAccuracy: Int
    var useLastStationaryAsFirstTrackPoint: Bool
    var useActivityToEstimateStationaryStart: Bool
    var lastStationaryTimeThreshold: Int
    var lastStationaryDistanceThreshold: Int

    // Automatic Cleanups & Engine Protection
    var filterSmallRoundTrips: Bool
    var filterBeforeFirstWaypoint: Bool
    var roundTripMaxPoints: Int
    var roundTripUnknownRadius: Int
    var automaticallyMergeUnknownToKnownTypeTracks: Bool
    var automaticMergeUnknownTrackMaxPoints: Int
    var automaticMergeKnownTrackMinimumPoints: Int
    var autoMergeContiguousTracksOnTypeChange: Bool
    var recheckAutoMergeAfterUnknownAssignment: Bool
    var autoMergeConsecutiveSamePlaceVisits: Bool
    var autoMergeVisitPositionMode: String
    var ignoreActivityEngineForUserConfirmedTracks: Bool
    var preventActivityEngineChangingCurrentTrack: Bool

    // GPX Organization
    var askToOrganizeGpxFiles: Bool
    var gpxOverwriteExisting: Bool
    var gpxConflictResolution: String

    // Notifications
    var sendNotificationOnUnknownPlace: Bool
    var unknownPlaceNotificationValue: Int
    var unknownPlaceNotificationUnit: String
    var notifyOfSavedUnknownTrackTypes: Bool
    var enableDeadMansSwitch: Bool
    var dailyActivityRecapEnabled: Bool
    var dailyActivityRecapHour: Int
    var dailyActivityRecapMinute: Int
    var dailyUnknownItemsRecapEnabled: Bool
    var dailyUnknownItemsRecapHour: Int
    var dailyUnknownItemsRecapMinute: Int

    // Backups
    var iCloudBackupEnabled: Bool
    var iCloudBackupMode: String
    var iCloudBackupDailyHour: Int
    var iCloudBackupDailyMinute: Int
    var iCloudBackupIntervalValue: Int
    var iCloudBackupIntervalUnit: String
    var localBackupSaveCopyOnEdits: Bool
    var localBackupRetentionDays: Int
    var localBackupRetentionVersions: Int
    var localBackupAlwaysRetainOriginal: Bool
    var settingsJsonBackupEnabled: Bool?

    // Logging
    var debugLogVerbosity: Int
    var logRetentionDays: Int
    var logSizeLimitMB: Int
    var trackResourceUsage: Bool
    var logAllReceivedPositions: Bool
    var logMotionData: Bool
    var logFitnessData: Bool
}

struct SettingsImportSelection: Equatable {
    var appSettings: Bool = true
    var gpxExportSettings: Bool = true
    var trackTypes: Bool = true
    var activityRules: Bool = true
    var categoryIconOverrides: Bool = true
    var apiKeys: Bool = true

    static let all = SettingsImportSelection()

    var hasAnySelected: Bool {
        appSettings || gpxExportSettings || trackTypes || activityRules || categoryIconOverrides || apiKeys
    }
}

struct SettingsImportResult: Equatable {
    let appliedSections: [String]
}

struct SettingsBackupFileEntry: Identifiable, Hashable {
    let id: String
    let url: URL
    let displayTitle: String
    let subtitle: String
    let modificationDate: Date
}

// MARK: - SettingsBackupManager

final class SettingsBackupManager {
    static let shared = SettingsBackupManager()

    private let fileManager = FileManager.default
    private let ioQueue = DispatchQueue(label: "com.DeltaCygniLabs.Life2Gpx.settingsbackup", qos: .utility)
    private let ioQueueKey = DispatchSpecificKey<Bool>()

    private var isObserving = false
    private var pendingDebounceWorkItem: DispatchWorkItem?
    private var lastPersistedFingerprint: Data?
    private var isApplyingImport = false

    private init() {
        ioQueue.setSpecific(key: ioQueueKey, value: true)
    }

    private func runOnIOQueueSync<T>(_ block: () throws -> T) rethrows -> T {
        if DispatchQueue.getSpecific(key: ioQueueKey) == true {
            return try block()
        }
        return try ioQueue.sync(execute: block)
    }

    /// Canonical portable settings JSON stored inside `Documents/Preferences/settings.json`
    /// (automatically synced by iCloud Backup and version-backed-up by `LocalBackupManager` under `Backups/Settings/`).
    var canonicalSettingsFileURL: URL {
        let docs = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first!
        return docs.appendingPathComponent("Preferences/settings.json")
    }

    var settingsBackupDirectoryURL: URL {
        let docs = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first!
        return docs.appendingPathComponent("Backups/Settings", isDirectory: true)
    }

    /// Starts observing `UserDefaults.didChangeNotification` so any genuine settings edit
    /// creates a versioned local backup and updates `Preferences/settings.json` when backups are enabled.
    func startObservingChanges() {
        ioQueue.async { [weak self] in
            guard let self, !self.isObserving else { return }
            self.isObserving = true
            self.seedInitialFingerprintLocked()
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(self.handleUserDefaultsDidChange),
                name: UserDefaults.didChangeNotification,
                object: nil
            )
            // Ensure an initial canonical settings.json exists when backups are enabled.
            self._syncSettingsSnapshotIfNeededLocked(forceBackupIfMissing: false)
        }
    }

    @objc private func handleUserDefaultsDidChange() {
        scheduleAutoBackupIfNeeded()
    }

    /// Call whenever Keychain API keys, track types, activity rules, or category icon overrides change.
    func scheduleAutoBackupIfNeeded() {
        ioQueue.async { [weak self] in
            guard let self, !self.isApplyingImport else { return }
            guard SettingsManager.shared.localBackupSaveCopyOnEdits || SettingsManager.shared.iCloudBackupEnabled else {
                return
            }

            self.pendingDebounceWorkItem?.cancel()
            let work = DispatchWorkItem { [weak self] in
                self?._syncSettingsSnapshotIfNeededLocked(forceBackupIfMissing: false)
            }
            self.pendingDebounceWorkItem = work
            self.ioQueue.asyncAfter(deadline: .now() + 0.75, execute: work)
        }
    }

    /// Synchronously ensures `Preferences/settings.json` is up-to-date (creating a versioned backup
    /// in `Backups/Settings/<yyyy-MM-dd>/` if `localBackupSaveCopyOnEdits` is on and content changed).
    func syncSettingsSnapshotIfNeeded() {
        ioQueue.async { [weak self] in
            self?._syncSettingsSnapshotIfNeededLocked(forceBackupIfMissing: false)
        }
    }

    /// Synchronous version safe to call from `iCloudBackupManager` right before syncing `Preferences` & `Backups`.
    func syncSettingsSnapshotNow() {
        runOnIOQueueSync {
            _syncSettingsSnapshotIfNeededLocked(forceBackupIfMissing: false)
        }
    }

    private func seedInitialFingerprintLocked() {
        guard lastPersistedFingerprint == nil,
              fileManager.fileExists(atPath: canonicalSettingsFileURL.path),
              let data = try? Data(contentsOf: canonicalSettingsFileURL),
              let decoded = try? decodeBundle(from: data) else {
            return
        }
        lastPersistedFingerprint = try? contentFingerprint(for: decoded)
    }

    private func _syncSettingsSnapshotIfNeededLocked(forceBackupIfMissing: Bool) {
        let localBackupOn = SettingsManager.shared.localBackupSaveCopyOnEdits
        let iCloudBackupOn = SettingsManager.shared.iCloudBackupEnabled
        guard localBackupOn || iCloudBackupOn else { return }

        seedInitialFingerprintLocked()

        let currentBundle = buildCurrentBundle(includeAPIKeys: true)
        guard let currentFingerprint = try? contentFingerprint(for: currentBundle) else { return }

        let fileExists = fileManager.fileExists(atPath: canonicalSettingsFileURL.path)
        if fileExists, let last = lastPersistedFingerprint, last == currentFingerprint {
            // Only runtime keys (like GPS timestamps) changed — skip redundant backup/write!
            return
        }

        do {
            // Just like GPX and Places: snapshot the previous settings.json before overwriting when local backups are ON.
            if localBackupOn && fileExists {
                LocalBackupManager.shared.backupFileBeforeEdit(
                    originalFileURL: canonicalSettingsFileURL,
                    date: Date(),
                    backupType: "Settings"
                )
            }

            try _writeBundleSync(currentBundle, to: canonicalSettingsFileURL)

            // If this was the very first settings.json created and no backup exists yet, also seed an original backup copy.
            if localBackupOn && !fileExists && (forceBackupIfMissing || SettingsManager.shared.localBackupAlwaysRetainOriginal) {
                LocalBackupManager.shared.backupFileBeforeEdit(
                    originalFileURL: canonicalSettingsFileURL,
                    date: Date(),
                    backupType: "Settings"
                )
            }

            lastPersistedFingerprint = currentFingerprint
        } catch {
            LogManager.shared.logData(
                context: "SettingsBackupManager",
                content: "Failed to persist settings JSON backup: \(error.localizedDescription)",
                verbosity: 1
            )
        }
    }

    private func contentFingerprint(for bundle: SettingsBackupBundle) throws -> Data {
        var normalized = bundle
        normalized.exportedAt = Date(timeIntervalSince1970: 0)
        return try encodeBundle(normalized)
    }

    func buildCurrentBundle(
        settings: SettingsManager = .shared,
        includeAPIKeys: Bool = true
    ) -> SettingsBackupBundle {
        let cal = Calendar.autoupdatingCurrent
        let activityRecapComps = cal.dateComponents([.hour, .minute], from: settings.dailyActivityRecapTime)
        let unknownRecapComps = cal.dateComponents([.hour, .minute], from: settings.dailyUnknownItemsRecapTime)
        let iCloudDailyComps = cal.dateComponents([.hour, .minute], from: settings.iCloudBackupDailyTime)

        let conflictRaw: String = (settings.gpxConflictResolution == .replaceExisting) ? "replaceExisting" : "keepExisting"

        let snapshot = AppSettingsSnapshot(
            loadCurrentDayOnRestoreAfterValue: settings.loadCurrentDayOnRestoreAfterValue,
            loadCurrentDayOnRestoreAfterUnit: settings.loadCurrentDayOnRestoreAfterUnit,
            defaultNewPlaceRadius: settings.defaultNewPlaceRadius,
            suggestIncreasePlaceRadius: settings.suggestIncreasePlaceRadius,
            mergeVisitAddSteps: settings.mergeVisitAddSteps,
            autoReverseLookupUnknownVisits: settings.autoReverseLookupUnknownVisits,
            proposeAddMidnightPlace: settings.proposeAddMidnightPlace,
            mapCoordinateSystemMode: settings.mapCoordinateSystemMode.rawValue,
            showCurrentPositionMode: settings.showCurrentPositionMode.rawValue,
            visuallyConnectTracksMode: settings.visuallyConnectTracksMode.rawValue,
            timelinePictureDisplayMode: settings.timelinePictureDisplayMode.rawValue,
            timelineLocalTimeMode: settings.timelineLocalTimeMode.rawValue,
            timelineShowNumberOfPoints: settings.timelineShowNumberOfPoints,
            showTimelineOverlapWarnings: settings.showTimelineOverlapWarnings,
            activitySummaryVisibility: settings.activitySummaryVisibility.rawValue,
            activitySummaryDistanceThreshold: settings.activitySummaryDistanceThreshold,
            photoCacheMemoryMB: settings.photoCacheMemoryMB,
            photoCacheCountLimit: settings.photoCacheCountLimit,
            placeProviderOrder: settings.placeProviderOrder.map(\.rawValue),
            suggestApplyToOtherPlaces: settings.suggestApplyToOtherPlaces,
            overwriteExistingAddressOnNewPlaceCreation: settings.overwriteExistingAddressOnNewPlaceCreation,
            updatePlaceInformationMode: settings.updatePlaceInformationMode.rawValue,
            matchUnknownPlacesMode: settings.matchUnknownPlacesMode.rawValue,
            findClosePlacesLimit: settings.findClosePlacesLimit,
            placeSearchDefaultRadius: settings.placeSearchDefaultRadius,
            placeSearchKeywordRadius: settings.placeSearchKeywordRadius,
            placeSearchPageLimit: settings.placeSearchPageLimit,
            disableTracking: settings.disableTracking,
            minimumUpdateInterval: settings.minimumUpdateInterval,
            stationaryDetectionTimer: settings.stationaryDetectionTimer,
            stationaryStepsUpdateInterval: settings.stationaryStepsUpdateInterval,
            stationaryLocationAccuracy: settings.stationaryLocationAccuracy,
            movingLocationAccuracy: settings.movingLocationAccuracy,
            useLastStationaryAsFirstTrackPoint: settings.useLastStationaryAsFirstTrackPoint,
            useActivityToEstimateStationaryStart: settings.useActivityToEstimateStationaryStart,
            lastStationaryTimeThreshold: settings.lastStationaryTimeThreshold,
            lastStationaryDistanceThreshold: settings.lastStationaryDistanceThreshold,
            filterSmallRoundTrips: settings.filterSmallRoundTrips,
            filterBeforeFirstWaypoint: settings.filterBeforeFirstWaypoint,
            roundTripMaxPoints: settings.roundTripMaxPoints,
            roundTripUnknownRadius: settings.roundTripUnknownRadius,
            automaticallyMergeUnknownToKnownTypeTracks: settings.automaticallyMergeUnknownToKnownTypeTracks,
            automaticMergeUnknownTrackMaxPoints: settings.automaticMergeUnknownTrackMaxPoints,
            automaticMergeKnownTrackMinimumPoints: settings.automaticMergeKnownTrackMinimumPoints,
            autoMergeContiguousTracksOnTypeChange: settings.autoMergeContiguousTracksOnTypeChange,
            recheckAutoMergeAfterUnknownAssignment: settings.recheckAutoMergeAfterUnknownAssignment,
            autoMergeConsecutiveSamePlaceVisits: settings.autoMergeConsecutiveSamePlaceVisits,
            autoMergeVisitPositionMode: settings.autoMergeVisitPositionMode.rawValue,
            ignoreActivityEngineForUserConfirmedTracks: settings.ignoreActivityEngineForUserConfirmedTracks,
            preventActivityEngineChangingCurrentTrack: settings.preventActivityEngineChangingCurrentTrack,
            askToOrganizeGpxFiles: settings.askToOrganizeGpxFiles,
            gpxOverwriteExisting: settings.gpxOverwriteExisting,
            gpxConflictResolution: conflictRaw,
            sendNotificationOnUnknownPlace: settings.sendNotificationOnUnknownPlace,
            unknownPlaceNotificationValue: settings.unknownPlaceNotificationValue,
            unknownPlaceNotificationUnit: settings.unknownPlaceNotificationUnit,
            notifyOfSavedUnknownTrackTypes: settings.notifyOfSavedUnknownTrackTypes,
            enableDeadMansSwitch: settings.enableDeadMansSwitch,
            dailyActivityRecapEnabled: settings.dailyActivityRecapEnabled,
            dailyActivityRecapHour: activityRecapComps.hour ?? 21,
            dailyActivityRecapMinute: activityRecapComps.minute ?? 30,
            dailyUnknownItemsRecapEnabled: settings.dailyUnknownItemsRecapEnabled,
            dailyUnknownItemsRecapHour: unknownRecapComps.hour ?? 21,
            dailyUnknownItemsRecapMinute: unknownRecapComps.minute ?? 30,
            iCloudBackupEnabled: settings.iCloudBackupEnabled,
            iCloudBackupMode: settings.iCloudBackupMode,
            iCloudBackupDailyHour: iCloudDailyComps.hour ?? 2,
            iCloudBackupDailyMinute: iCloudDailyComps.minute ?? 0,
            iCloudBackupIntervalValue: settings.iCloudBackupIntervalValue,
            iCloudBackupIntervalUnit: settings.iCloudBackupIntervalUnit,
            localBackupSaveCopyOnEdits: settings.localBackupSaveCopyOnEdits,
            localBackupRetentionDays: settings.localBackupRetentionDays,
            localBackupRetentionVersions: settings.localBackupRetentionVersions,
            localBackupAlwaysRetainOriginal: settings.localBackupAlwaysRetainOriginal,
            settingsJsonBackupEnabled: nil,
            debugLogVerbosity: settings.debugLogVerbosity,
            logRetentionDays: settings.logRetentionDays,
            logSizeLimitMB: settings.logSizeLimitMB,
            trackResourceUsage: settings.trackResourceUsage,
            logAllReceivedPositions: settings.logAllReceivedPositions,
            logMotionData: settings.logMotionData,
            logFitnessData: settings.logFitnessData
        )

        var exportedKeys: [String: String]? = nil
        if includeAPIKeys {
            var dict: [String: String] = [:]
            for provider in PlaceProvider.allCases {
                let key = settings.apiKey(for: provider).trimmingCharacters(in: .whitespacesAndNewlines)
                if !key.isEmpty {
                    dict[provider.rawValue] = key
                }
            }
            if !dict.isEmpty {
                exportedKeys = dict
            }
        }

        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"

        return SettingsBackupBundle(
            schemaVersion: SettingsBackupBundle.currentSchemaVersion,
            exportedAt: Date(),
            appVersion: "\(version) (\(build))",
            note: includeAPIKeys
                ? "Life2Gpx portable settings backup (includes API keys)."
                : "Life2Gpx shared settings export (API keys excluded).",
            settings: snapshot,
            gpxExportSettings: settings.gpxExportSettings,
            trackTypes: PreferencesManager.shared.trackTypes,
            activityRules: ActivityRulesManager.shared.rules,
            splitRules: ActivityRulesManager.shared.splitRules,
            workoutSplitRule: ActivityRulesManager.shared.workoutSplitRule,
            categoryIconOverrides: CategorySymbolMapper.shared.exportUserOverrides(),
            apiKeys: exportedKeys
        )
    }

    func encodeBundle(_ bundle: SettingsBackupBundle) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(bundle)
    }

    func decodeBundle(from data: Data) throws -> SettingsBackupBundle {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(SettingsBackupBundle.self, from: data)
    }

    private func _writeBundleSync(_ bundle: SettingsBackupBundle, to targetURL: URL) throws {
        let data = try encodeBundle(bundle)
        let dir = targetURL.deletingLastPathComponent()
        if !fileManager.fileExists(atPath: dir.path) {
            try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try data.write(to: targetURL, options: .atomic)
        LogManager.shared.logData(
            context: "SettingsBackupManager",
            content: "Saved settings JSON to \(targetURL.lastPathComponent) (\(data.count) bytes).",
            verbosity: 3
        )
    }

    @discardableResult
    func saveBackupFile(to customURL: URL? = nil, includeAPIKeys: Bool = true) throws -> URL {
        let targetURL = customURL ?? canonicalSettingsFileURL
        let bundle = buildCurrentBundle(includeAPIKeys: includeAPIKeys)
        try runOnIOQueueSync {
            try _writeBundleSync(bundle, to: targetURL)
            if customURL == nil {
                lastPersistedFingerprint = try? contentFingerprint(for: bundle)
            }
        }
        return targetURL
    }

    func writeShareableTempFile(includeAPIKeys: Bool = false) throws -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        let suffix = includeAPIKeys ? "-with-keys" : ""
        let fileName = "Life2Gpx-Settings-\(formatter.string(from: Date()))\(suffix).json"
        let tempURL = fileManager.temporaryDirectory.appendingPathComponent(fileName)
        return try saveBackupFile(to: tempURL, includeAPIKeys: includeAPIKeys)
    }

    func availableLocalBackupEntries() -> [SettingsBackupFileEntry] {
        var entries: [SettingsBackupFileEntry] = []
        let docs = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first!

        func inspect(_ url: URL, sourceLabel: String) {
            guard url.pathExtension.lowercased() == "json",
                  let data = try? Data(contentsOf: url),
                  (try? decodeBundle(from: data)) != nil else { return }
            let mod = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            entries.append(SettingsBackupFileEntry(
                id: url.path,
                url: url,
                displayTitle: url.lastPathComponent,
                subtitle: sourceLabel,
                modificationDate: mod
            ))
        }

        // 1. Canonical Preferences/settings.json
        if fileManager.fileExists(atPath: canonicalSettingsFileURL.path) {
            inspect(canonicalSettingsFileURL, sourceLabel: "Preferences (Current)")
        }

        // 2. Backups/Settings (recursively across date subfolders + any flat legacy backups)
        if let enumerator = fileManager.enumerator(
            at: settingsBackupDirectoryURL,
            includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) {
            for case let fileURL as URL in enumerator {
                let isReg = (try? fileURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? false
                if isReg {
                    let parent = fileURL.deletingLastPathComponent().lastPathComponent
                    let label = (parent == "Settings") ? "Backups/Settings" : "Backup (\(parent))"
                    inspect(fileURL, sourceLabel: label)
                }
            }
        }

        // 3. Import folder
        let importDir = docs.appendingPathComponent("Import", isDirectory: true)
        if let urls = try? fileManager.contentsOfDirectory(
            at: importDir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) {
            for url in urls {
                inspect(url, sourceLabel: "Import folder")
            }
        }

        return entries.sorted { $0.modificationDate > $1.modificationDate }
    }

    @discardableResult
    func applyBundle(
        _ bundle: SettingsBackupBundle,
        selection: SettingsImportSelection = .all,
        settings: SettingsManager = .shared
    ) -> SettingsImportResult {
        isApplyingImport = true
        defer {
            isApplyingImport = false
            scheduleAutoBackupIfNeeded()
        }

        var applied: [String] = []

        if selection.appSettings {
            let s = bundle.settings
            let cal = Calendar.autoupdatingCurrent

            settings.loadCurrentDayOnRestoreAfterValue = s.loadCurrentDayOnRestoreAfterValue
            settings.loadCurrentDayOnRestoreAfterUnit = s.loadCurrentDayOnRestoreAfterUnit
            settings.defaultNewPlaceRadius = s.defaultNewPlaceRadius
            settings.suggestIncreasePlaceRadius = s.suggestIncreasePlaceRadius
            settings.mergeVisitAddSteps = s.mergeVisitAddSteps
            settings.autoReverseLookupUnknownVisits = s.autoReverseLookupUnknownVisits
            settings.proposeAddMidnightPlace = s.proposeAddMidnightPlace
            if let mode = MapCoordinateSystemMode(rawValue: s.mapCoordinateSystemMode) {
                settings.mapCoordinateSystemMode = mode
            }
            if let mode = ShowCurrentPositionMode(rawValue: s.showCurrentPositionMode) {
                settings.showCurrentPositionMode = mode
            }
            if let mode = VisuallyConnectTracksMode(rawValue: s.visuallyConnectTracksMode) {
                settings.visuallyConnectTracksMode = mode
            }

            if let mode = TimelinePictureDisplayMode(rawValue: s.timelinePictureDisplayMode) {
                settings.timelinePictureDisplayMode = mode
            }
            if let mode = TimelineLocalTimeMode(rawValue: s.timelineLocalTimeMode) {
                settings.timelineLocalTimeMode = mode
            }
            settings.timelineShowNumberOfPoints = s.timelineShowNumberOfPoints
            settings.showTimelineOverlapWarnings = s.showTimelineOverlapWarnings
            if let vis = ActivitySummaryVisibility(rawValue: s.activitySummaryVisibility) {
                settings.activitySummaryVisibility = vis
            }
            settings.activitySummaryDistanceThreshold = s.activitySummaryDistanceThreshold
            settings.photoCacheMemoryMB = s.photoCacheMemoryMB
            settings.photoCacheCountLimit = s.photoCacheCountLimit

            let decodedProviders = s.placeProviderOrder.compactMap { PlaceProvider(rawValue: $0) }
            if !decodedProviders.isEmpty {
                settings.placeProviderOrder = decodedProviders
            }
            settings.suggestApplyToOtherPlaces = s.suggestApplyToOtherPlaces
            settings.overwriteExistingAddressOnNewPlaceCreation = s.overwriteExistingAddressOnNewPlaceCreation
            if let mode = UpdatePlaceInformationMode(rawValue: s.updatePlaceInformationMode) {
                settings.updatePlaceInformationMode = mode
            }
            if let mode = MatchUnknownPlacesMode(rawValue: s.matchUnknownPlacesMode) {
                settings.matchUnknownPlacesMode = mode
            }
            settings.findClosePlacesLimit = s.findClosePlacesLimit
            settings.placeSearchDefaultRadius = s.placeSearchDefaultRadius
            settings.placeSearchKeywordRadius = s.placeSearchKeywordRadius
            settings.placeSearchPageLimit = s.placeSearchPageLimit

            settings.disableTracking = s.disableTracking
            settings.minimumUpdateInterval = s.minimumUpdateInterval
            settings.stationaryDetectionTimer = s.stationaryDetectionTimer
            settings.stationaryStepsUpdateInterval = s.stationaryStepsUpdateInterval
            settings.stationaryLocationAccuracy = s.stationaryLocationAccuracy
            settings.movingLocationAccuracy = s.movingLocationAccuracy
            settings.useLastStationaryAsFirstTrackPoint = s.useLastStationaryAsFirstTrackPoint
            settings.useActivityToEstimateStationaryStart = s.useActivityToEstimateStationaryStart
            settings.lastStationaryTimeThreshold = s.lastStationaryTimeThreshold
            settings.lastStationaryDistanceThreshold = s.lastStationaryDistanceThreshold

            settings.filterSmallRoundTrips = s.filterSmallRoundTrips
            settings.filterBeforeFirstWaypoint = s.filterBeforeFirstWaypoint
            settings.roundTripMaxPoints = s.roundTripMaxPoints
            settings.roundTripUnknownRadius = s.roundTripUnknownRadius
            settings.automaticallyMergeUnknownToKnownTypeTracks = s.automaticallyMergeUnknownToKnownTypeTracks
            settings.automaticMergeUnknownTrackMaxPoints = s.automaticMergeUnknownTrackMaxPoints
            settings.automaticMergeKnownTrackMinimumPoints = s.automaticMergeKnownTrackMinimumPoints
            settings.autoMergeContiguousTracksOnTypeChange = s.autoMergeContiguousTracksOnTypeChange
            settings.recheckAutoMergeAfterUnknownAssignment = s.recheckAutoMergeAfterUnknownAssignment
            settings.autoMergeConsecutiveSamePlaceVisits = s.autoMergeConsecutiveSamePlaceVisits
            if let posMode = AutoMergeVisitPositionMode(rawValue: s.autoMergeVisitPositionMode) {
                settings.autoMergeVisitPositionMode = posMode
            }
            settings.ignoreActivityEngineForUserConfirmedTracks = s.ignoreActivityEngineForUserConfirmedTracks
            settings.preventActivityEngineChangingCurrentTrack = s.preventActivityEngineChangingCurrentTrack

            settings.askToOrganizeGpxFiles = s.askToOrganizeGpxFiles
            settings.gpxOverwriteExisting = s.gpxOverwriteExisting
            settings.gpxConflictResolution = (s.gpxConflictResolution == "replaceExisting") ? .replaceExisting : .keepExisting

            settings.sendNotificationOnUnknownPlace = s.sendNotificationOnUnknownPlace
            settings.unknownPlaceNotificationValue = s.unknownPlaceNotificationValue
            settings.unknownPlaceNotificationUnit = s.unknownPlaceNotificationUnit
            settings.notifyOfSavedUnknownTrackTypes = s.notifyOfSavedUnknownTrackTypes
            settings.enableDeadMansSwitch = s.enableDeadMansSwitch
            settings.dailyActivityRecapEnabled = s.dailyActivityRecapEnabled
            if let date = cal.date(from: DateComponents(hour: s.dailyActivityRecapHour, minute: s.dailyActivityRecapMinute)) {
                settings.dailyActivityRecapTime = date
            }
            settings.dailyUnknownItemsRecapEnabled = s.dailyUnknownItemsRecapEnabled
            if let date = cal.date(from: DateComponents(hour: s.dailyUnknownItemsRecapHour, minute: s.dailyUnknownItemsRecapMinute)) {
                settings.dailyUnknownItemsRecapTime = date
            }

            settings.iCloudBackupEnabled = s.iCloudBackupEnabled
            settings.iCloudBackupMode = s.iCloudBackupMode
            if let date = cal.date(from: DateComponents(hour: s.iCloudBackupDailyHour, minute: s.iCloudBackupDailyMinute)) {
                settings.iCloudBackupDailyTime = date
            }
            settings.iCloudBackupIntervalValue = s.iCloudBackupIntervalValue
            settings.iCloudBackupIntervalUnit = s.iCloudBackupIntervalUnit
            settings.localBackupSaveCopyOnEdits = s.localBackupSaveCopyOnEdits
            settings.localBackupRetentionDays = s.localBackupRetentionDays
            settings.localBackupRetentionVersions = s.localBackupRetentionVersions
            settings.localBackupAlwaysRetainOriginal = s.localBackupAlwaysRetainOriginal

            settings.debugLogVerbosity = s.debugLogVerbosity
            settings.logRetentionDays = s.logRetentionDays
            settings.logSizeLimitMB = s.logSizeLimitMB
            settings.trackResourceUsage = s.trackResourceUsage
            settings.logAllReceivedPositions = s.logAllReceivedPositions
            settings.logMotionData = s.logMotionData
            settings.logFitnessData = s.logFitnessData

            applied.append("App settings")
        }

        if selection.gpxExportSettings {
            settings.gpxExportSettings = bundle.gpxExportSettings
            applied.append("GPX export fields")
        }

        if selection.trackTypes, let importedTypes = bundle.trackTypes, !importedTypes.isEmpty {
            PreferencesManager.shared.trackTypes = importedTypes
            applied.append("Track types (\(importedTypes.count))")
        }

        if selection.activityRules {
            if let rules = bundle.activityRules {
                ActivityRulesManager.shared.rules = rules
            }
            if let splitRules = bundle.splitRules {
                ActivityRulesManager.shared.splitRules = splitRules
            }
            if let workoutSplit = bundle.workoutSplitRule {
                ActivityRulesManager.shared.workoutSplitRule = workoutSplit
            }
            applied.append("Activity & split rules")
        }

        if selection.categoryIconOverrides, let overrides = bundle.categoryIconOverrides {
            CategorySymbolMapper.shared.applyUserOverrides(overrides)
            applied.append("Category icon overrides (\(overrides.count))")
        }

        if selection.apiKeys, let keys = bundle.apiKeys, !keys.isEmpty {
            var restoredCount = 0
            for (rawProvider, value) in keys {
                guard let provider = PlaceProvider(rawValue: rawProvider),
                      !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                settings.setApiKey(value, for: provider)
                restoredCount += 1
            }
            if restoredCount > 0 {
                applied.append("API keys (\(restoredCount))")
            }
        }

        NotificationManager.shared.scheduleOrUpdateDailyRecapNotifications()
        NotificationCenter.default.post(name: .gpxDataDidChange, object: nil)
        LogManager.shared.logData(
            context: "SettingsBackupManager",
            content: "Imported settings sections: \(applied.joined(separator: ", "))",
            verbosity: 2
        )
        return SettingsImportResult(appliedSections: applied)
    }
}
