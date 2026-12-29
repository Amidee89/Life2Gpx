//
//  GPXManager.swift
//  Life2Gpx
//
//  Created by Marco Carandente on 18.2.2024.
//
import Foundation
import CoreGPX
import os

class GPXManager {
    static let shared = GPXManager()

    private let comparisonConfidenceLevel = 4
    private let ioQueue = DispatchQueue(label: "com.DeltaCygniLabs.Life2Gpx.gpxmanager", qos: .userInitiated)
    private let ioQueueKey = DispatchSpecificKey<Bool>()
    /// Serialized on `ioQueue`: caches `<gpx><extensions>` per day (`yyyy-MM-dd`) so root-level
    /// metadata like `<TimelineGroups>` is preserved across all saves (GPS appends, edits, merges).
    private var rootExtensionsCache: [String: GPXExtensions] = [:]

    private static let fileDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private init() {
        ioQueue.setSpecific(key: ioQueueKey, value: true)
    }

    private func dateString(for date: Date) -> String {
        let formatter = Self.fileDateFormatter
        formatter.timeZone = Calendar.autoupdatingCurrent.timeZone
        return formatter.string(from: date)
    }

    private func dateFromFileName(_ dateString: String) -> Date? {
        let formatter = Self.fileDateFormatter
        formatter.timeZone = Calendar.autoupdatingCurrent.timeZone
        return formatter.date(from: dateString)
    }

    private func runOnIOQueueSync<T>(_ block: () -> T) -> T {
        if DispatchQueue.getSpecific(key: ioQueueKey) == true {
            return block()
        }
        return ioQueue.sync(execute: block)
    }

    private func sortWaypointsChronologically(_ waypoints: inout [GPXWaypoint]) {
        waypoints.sort { ($0.time ?? Date.distantPast) < ($1.time ?? Date.distantPast) }
    }

    private func sortTracksChronologically(_ tracks: inout [GPXTrack]) {
        tracks.sort { trackStartDate($0) < trackStartDate($1) }
    }

    private func applyAutoMergeVisitsIfEnabled(
        waypoints: inout [GPXWaypoint],
        tracks: [GPXTrack],
        dateStr: String,
        enabled: Bool,
        restrictToDeletedRanges: [(start: Date, end: Date)]? = nil,
        restrictToTargetWaypoint: GPXWaypoint? = nil
    ) {
        guard enabled, waypoints.count >= 2 else { return }
        let settings = SettingsManager.shared
        let mergeResult = AutomaticVisitMerger.mergeConsecutiveSamePlaceVisits(
            waypoints: &waypoints,
            tracks: tracks,
            positionMode: settings.autoMergeVisitPositionMode,
            addSteps: settings.mergeVisitAddSteps,
            places: PlaceManager.shared.getAllPlaces(),
            restrictToDeletedRanges: restrictToDeletedRanges,
            restrictToTargetWaypoint: restrictToTargetWaypoint
        )
        if mergeResult.didMerge {
            LogManager.shared.logData(
                context: "GPXManager",
                content: "Auto-merged \(mergeResult.mergedPairsCount) consecutive same-place visit(s) on \(dateStr) using '\(settings.autoMergeVisitPositionMode.rawValue)' position.",
                verbosity: 3
            )
        }
    }

    private func applyAutoMergeTracksAfterDelete(
        tracks: inout [GPXTrack],
        waypoints: [GPXWaypoint],
        deletedRanges: [(start: Date, end: Date)],
        dateStr: String
    ) {
        guard !deletedRanges.isEmpty, tracks.count >= 2 else { return }
        let settings = SettingsManager.shared
        let mergeSameType = settings.autoMergeContiguousTracksOnTypeChange
        let absorbUnknown = settings.automaticallyMergeUnknownToKnownTypeTracks
        guard mergeSameType || absorbUnknown else { return }

        let mergeResult = AutomaticTrackMerger.mergeContiguousTracksAcrossDeletedRanges(
            tracks: &tracks,
            waypoints: waypoints,
            deletedRanges: deletedRanges,
            mergeSameKnownType: mergeSameType,
            absorbAdjacentSmallUnknowns: absorbUnknown,
            maximumUnknownPoints: settings.automaticMergeUnknownTrackMaxPoints,
            minimumKnownPoints: settings.automaticMergeKnownTrackMinimumPoints
        )
        if mergeResult.didMerge {
            LogManager.shared.logData(
                context: "GPXManager",
                content: "Post-delete auto-merge on \(dateStr): merged \(mergeResult.sameTypeTracksMerged) contiguous same-type track(s) and absorbed \(mergeResult.unknownTracksAbsorbed) adjacent unknown track(s).",
                verbosity: 3
            )
        }
    }

    private func trackStartDate(_ track: GPXTrack) -> Date {
        GPXUtils.trackTimeRange(track)?.start ?? Date.distantPast
    }

    /// Executes an atomic load -> mutate -> optional save transaction on the serial I/O queue.
    func performTransaction(
        forDate date: Date,
        createBackup: Bool = true,
        mutate: @escaping (inout [GPXWaypoint], inout [GPXTrack]) -> Bool,
        completion: ((Bool) -> Void)? = nil
    ) {
        ioQueue.async { [weak self] in
            guard let self = self else {
                completion?(false)
                return
            }
            var (waypoints, tracks) = self._loadFileSync(forDate: date)
            let shouldSave = mutate(&waypoints, &tracks)
            let success: Bool
            if shouldSave {
                success = self._saveLocationDataSync(waypoints, tracks: tracks, forDate: date, createBackup: createBackup)
            } else {
                success = true
            }
            if let completion = completion {
                DispatchQueue.main.async {
                    completion(success)
                }
            }
        }
    }

    @discardableResult
    func saveLocationData(_ waypoints: [GPXWaypoint], tracks: [GPXTrack], forDate date: Date, createBackup: Bool = true) -> Bool {
        return runOnIOQueueSync {
            _saveLocationDataSync(waypoints, tracks: tracks, forDate: date, createBackup: createBackup)
        }
    }

    private func _saveLocationDataSync(
        _ waypoints: [GPXWaypoint],
        tracks: [GPXTrack],
        forDate date: Date,
        createBackup: Bool,
        rootGroupsOverride: [GPXGroupDefinition]? = nil
    ) -> Bool {
        let dateStr = dateString(for: date)
        let fileName = "\(dateStr).gpx"
        let fileURL = self.fileURL(forDate: date)

        LogManager.shared.logData(context: "GPXManager", content: "Saving GPX data to \(fileName). Waypoints: \(waypoints.count), Tracks: \(tracks.count)", verbosity: 4)

        let settings = SettingsManager.shared.gpxExportSettings
        let (filteredWaypoints, filteredTracks) = GPXUtils.exportFilteredCopy(waypoints: waypoints, tracks: tracks, settings: settings)

        let gpx = GPXRoot(creator: "Life2Gpx App")
        filteredWaypoints.forEach { gpx.add(waypoint: $0) }
        filteredTracks.forEach { gpx.add(track: $0) }

        let referencedIds = GPXUtils.referencedGroupIds(in: filteredWaypoints, tracks: filteredTracks)
        let existingRootExt = rootExtensionsCache[dateStr]
        let finalRootExt: GPXExtensions?
        if let rootGroupsOverride {
            finalRootExt = GPXUtils.updatingRootExtensions(
                existingRootExt,
                groups: rootGroupsOverride,
                referencedGroupIds: referencedIds
            )
        } else if let existingRootExt {
            let existingGroups = Array(GPXUtils.parseRootGroups(from: existingRootExt).values)
            finalRootExt = GPXUtils.updatingRootExtensions(
                existingRootExt,
                groups: existingGroups,
                referencedGroupIds: referencedIds
            )
        } else {
            finalRootExt = nil
        }
        gpx.extensions = finalRootExt
        if let finalRootExt {
            rootExtensionsCache[dateStr] = GPXUtils.deepCopyRootExtensions(finalRootExt)
        } else {
            rootExtensionsCache.removeValue(forKey: dateStr)
        }

        do {
            let fileManager = FileManager.default
            let parentDir = fileURL.deletingLastPathComponent()
            if !fileManager.fileExists(atPath: parentDir.path) {
                try fileManager.createDirectory(at: parentDir, withIntermediateDirectories: true)
            }
            
            // Backup the existing file before overwriting it with user/batch edits
            if createBackup && fileManager.fileExists(atPath: fileURL.path) {
                LocalBackupManager.shared.backupFileBeforeEdit(originalFileURL: fileURL, date: date)
            }
            
            let gpxString = gpx.gpx()
            try gpxString.write(to: fileURL, atomically: true, encoding: .utf8)
            LogManager.shared.logData(context: "GPXManager", content: "GPX data saved successfully to \(fileName).", verbosity: 3)
            if Calendar.autoupdatingCurrent.isDateInToday(date) {
                WidgetSnapshotManager.shared.publishFromGPX(
                    waypoints: filteredWaypoints,
                    tracks: filteredTracks,
                    forDate: date,
                    forceReload: createBackup
                )
            }
            return true
        } catch {
            print("Error writing GPX file: \(error)")
            LogManager.shared.logData(context: "GPXManager", content: "Error writing GPX file \(fileName): \(error.localizedDescription)", verbosity: 1)
            return false
        }
    }
    
    func loadFile(forDate date: Date, completion: @escaping ([GPXWaypoint], [GPXTrack]) -> Void) {
        ioQueue.async { [weak self] in
            guard let self = self else {
                DispatchQueue.main.async { completion([], []) }
                return
            }
            let (waypoints, tracks) = self._loadFileSync(forDate: date)
            DispatchQueue.main.async {
                completion(waypoints, tracks)
            }
        }
    }

    /// Loads and parses GPX on the serial I/O queue, invoking completion on the I/O queue (for background pipelines).
    func loadFileOffMain(forDate date: Date, completion: @escaping ([GPXWaypoint], [GPXTrack]) -> Void) {
        ioQueue.async { [weak self] in
            guard let self = self else {
                completion([], [])
                return
            }
            let (waypoints, tracks) = self._loadFileSync(forDate: date)
            completion(waypoints, tracks)
        }
    }

    /// Loads waypoints, tracks, and root-level `<TimelineGroups>` definitions off the main thread.
    func loadFileWithGroupsOffMain(
        forDate date: Date,
        completion: @escaping ([GPXWaypoint], [GPXTrack], [String: GPXGroupDefinition]) -> Void
    ) {
        ioQueue.async { [weak self] in
            guard let self = self else {
                completion([], [], [:])
                return
            }
            let (waypoints, tracks, rootGroups) = self._loadFileWithGroupsSync(forDate: date)
            completion(waypoints, tracks, rootGroups)
        }
    }

    private func _loadFileSync(forDate date: Date) -> ([GPXWaypoint], [GPXTrack]) {
        let (waypoints, tracks, _) = _loadFileWithGroupsSync(forDate: date)
        return (waypoints, tracks)
    }

    private func _loadFileWithGroupsSync(forDate date: Date) -> ([GPXWaypoint], [GPXTrack], [String: GPXGroupDefinition]) {
        let dateStr = dateString(for: date)
        let fileName = "\(dateStr).gpx"
        let fileURL = self.resolvedFileURL(forDate: date)
        LogManager.shared.logData(context: "GPXManager", content: "Loading GPX file: \(fileName)", verbosity: 4)

        let signpostID = diagnosticsSignposter.makeSignpostID()
        let state = diagnosticsSignposter.beginInterval("GPX parse", id: signpostID, "\(fileName)")

        let startTime = Date()
        guard let gpx = GPXParser(withURL: fileURL)?.parsedData() else {
            diagnosticsSignposter.endInterval("GPX parse", state)
            let executionTime = Date().timeIntervalSince(startTime)
            ResourceTracker.shared.logResourceEvent(context: "GPXLoad", executionTime: executionTime)
            rootExtensionsCache.removeValue(forKey: dateStr)
            LogManager.shared.logData(context: "GPXManager", content: "Failed to load or parse GPX file: \(fileName). Returning empty data.", verbosity: 2)
            return ([], [], [:])
        }
        diagnosticsSignposter.endInterval("GPX parse", state)
        let executionTime = Date().timeIntervalSince(startTime)
        ResourceTracker.shared.logResourceEvent(context: "GPXLoad", executionTime: executionTime)

        if let rootExt = gpx.extensions, !rootExt.children.isEmpty {
            rootExtensionsCache[dateStr] = GPXUtils.deepCopyRootExtensions(rootExt)
        } else {
            rootExtensionsCache.removeValue(forKey: dateStr)
        }
        let rootGroups = GPXUtils.parseRootGroups(from: gpx.extensions)

        let cleanedTracks = GPXUtils.pruneEmptySegmentsAndTracks(gpx.tracks)
        let droppedEmptyTracks = gpx.tracks.count - cleanedTracks.count
        if droppedEmptyTracks > 0 {
            LogManager.shared.logData(context: "GPXManager", content: "Skipped \(droppedEmptyTracks) empty 0-point track(s) while loading \(fileName).", verbosity: 3)
        }
        LogManager.shared.logData(context: "GPXManager", content: "Successfully loaded and parsed GPX file: \(fileName). Waypoints: \(gpx.waypoints.count), Tracks: \(cleanedTracks.count), RootGroups: \(rootGroups.count)", verbosity: 3)
        return (gpx.waypoints, cleanedTracks, rootGroups)
    }

    /// Atomically replaces a day's GPX file on the serial I/O queue (used by Backup Browser recovery)
    /// so recovery never races with background location writes and refreshes caches & widgets cleanly.
    func replaceDayFileAtomically(
        forDate date: Date,
        withRawGPXData data: Data,
        createSafetyBackup: Bool = true,
        completion: ((Result<URL, Error>) -> Void)? = nil
    ) {
        ioQueue.async { [weak self] in
            guard let self = self else {
                DispatchQueue.main.async {
                    completion?(.failure(NSError(domain: "GPXManager", code: -1, userInfo: [NSLocalizedDescriptionKey: "GPXManager unavailable."])))
                }
                return
            }

            let fileManager = FileManager.default
            let targetURL = self.fileURL(forDate: date)
            let existingURL = self.resolvedFileURL(forDate: date)
            let dateStr = self.dateString(for: date)

            do {
                let parentDir = targetURL.deletingLastPathComponent()
                if !fileManager.fileExists(atPath: parentDir.path) {
                    try fileManager.createDirectory(at: parentDir, withIntermediateDirectories: true)
                }

                if createSafetyBackup && fileManager.fileExists(atPath: existingURL.path) {
                    LocalBackupManager.shared.backupFileBeforeEdit(
                        originalFileURL: existingURL,
                        date: date,
                        backupType: "Gpx",
                        force: true
                    )
                }

                try data.write(to: targetURL, options: .atomic)
                // If an older unmigrated root file existed alongside, remove it so the recovered canonical file wins.
                if existingURL.path != targetURL.path && fileManager.fileExists(atPath: existingURL.path) {
                    try? fileManager.removeItem(at: existingURL)
                }

                self.rootExtensionsCache.removeValue(forKey: dateStr)
                let (waypoints, tracks, _) = self._loadFileWithGroupsSync(forDate: date)
                if Calendar.autoupdatingCurrent.isDateInToday(date) {
                    WidgetSnapshotManager.shared.publishFromGPX(
                        waypoints: waypoints,
                        tracks: tracks,
                        forDate: date,
                        forceReload: true
                    )
                }

                LogManager.shared.logData(context: "GPXManager", content: "Recovered GPX file atomically for \(dateStr).", verbosity: 2)
                DispatchQueue.main.async {
                    completion?(.success(targetURL))
                }
            } catch {
                LogManager.shared.logData(context: "GPXManager", content: "Failed to recover GPX file for \(dateStr): \(error.localizedDescription)", verbosity: 1)
                DispatchQueue.main.async {
                    completion?(.failure(error))
                }
            }
        }
    }

    /// Canonical path for new writes: Gpx/year/yyyy-MM-dd.gpx
    private func fileURL(forDate date: Date) -> URL {
        let fileManager = FileManager.default
        let documentsURL = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first!
        let dateStr = dateString(for: date)
        let fileName = "\(dateStr).gpx"
        let year = String(Calendar.autoupdatingCurrent.component(.year, from: date))
        return documentsURL.appendingPathComponent("Gpx/\(year)/\(fileName)")
    }
    
    /// Resolves actual file location: checks new path first, falls back to root for unmigrated files
    func resolvedFileURL(forDate date: Date) -> URL {
        let newPath = fileURL(forDate: date)
        if FileManager.default.fileExists(atPath: newPath.path) {
            return newPath
        }
        let fileManager = FileManager.default
        let documentsURL = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first!
        let fileName = "\(dateString(for: date)).gpx"
        let legacyPath = documentsURL.appendingPathComponent(fileName)
        if fileManager.fileExists(atPath: legacyPath.path) {
            return legacyPath
        }
        return newPath
    }
    
    func fileExists(forDate date: Date) -> Bool {
        let resolved = self.resolvedFileURL(forDate: date)
        let exists = FileManager.default.fileExists(atPath: resolved.path)
        LogManager.shared.logData(context: "GPXManager", content: "Checking existence for file: \(dateString(for: date)).gpx. Exists: \(exists)", verbosity: 5)
        return exists
    }
    func getDateRange(completion: @escaping (Date?, Date?) -> Void) {
        getAvailableDates { _, earliest, latest in
            completion(earliest, latest)
        }
    }

    /// Scans `Gpx/<YYYY>/*.gpx` and root legacy `*.gpx` off the main thread, returning the set of
    /// available `"yyyy-MM-dd"` day keys plus earliest and latest recorded dates.
    func getAvailableDates(completion: @escaping (Set<String>, Date?, Date?) -> Void) {
        ioQueue.async { [weak self] in
            guard let self = self else {
                DispatchQueue.main.async { completion([], nil, nil) }
                return
            }
            LogManager.shared.logData(context: "GPXManager", content: "Scanning available GPX dates.", verbosity: 4)
            let fileManager = FileManager.default
            let documentsURL = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first!
            let gpxBaseURL = documentsURL.appendingPathComponent("Gpx")

            var allDates: [Date] = []
            var availableKeys = Set<String>()

            func recordFile(_ file: URL) {
                guard file.pathExtension.lowercased() == "gpx" else { return }
                let key = file.deletingPathExtension().lastPathComponent
                if let date = self.dateFromFileName(key) {
                    availableKeys.insert(key)
                    allDates.append(date)
                }
            }

            if let yearFolders = try? fileManager.contentsOfDirectory(at: gpxBaseURL, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) {
                for yearFolder in yearFolders {
                    var isDir: ObjCBool = false
                    fileManager.fileExists(atPath: yearFolder.path, isDirectory: &isDir)
                    guard isDir.boolValue else { continue }
                    // Skip non-year folders like "Duplicates"
                    let folderName = yearFolder.lastPathComponent
                    guard folderName.count == 4, Int(folderName) != nil else { continue }

                    if let files = try? fileManager.contentsOfDirectory(at: yearFolder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) {
                        for file in files {
                            recordFile(file)
                        }
                    }
                }
            }

            // Also check root for legacy files that haven't been organized yet
            if let rootFiles = try? fileManager.contentsOfDirectory(at: documentsURL, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) {
                for file in rootFiles {
                    recordFile(file)
                }
            }

            LogManager.shared.logData(context: "GPXManager", content: "Found \(availableKeys.count) available GPX days.", verbosity: 4)
            let sortedDates = allDates.sorted()
            let earliestDate = sortedDates.first
            let latestDate = sortedDates.last

            DispatchQueue.main.async {
                completion(availableKeys, earliestDate, latestDate)
            }
        }
    }

    func addWaypoint(
        _ waypoint: GPXWaypoint,
        forDate date: Date,
        autoMergeSamePlaceVisits: Bool = SettingsManager.shared.autoMergeConsecutiveSamePlaceVisits,
        completion: ((Bool) -> Void)? = nil
    ) {
        let dateStr = dateString(for: date)
        performTransaction(forDate: date, createBackup: true, mutate: { fileWaypoints, fileTracks in
            fileWaypoints.append(waypoint)
            self.sortWaypointsChronologically(&fileWaypoints)
            self.applyAutoMergeVisitsIfEnabled(
                waypoints: &fileWaypoints,
                tracks: fileTracks,
                dateStr: dateStr,
                enabled: autoMergeSamePlaceVisits,
                restrictToTargetWaypoint: waypoint
            )
            return true
        }, completion: completion)
    }

    func addTrack(
        _ track: GPXTrack,
        forDate date: Date,
        completion: ((Bool) -> Void)? = nil
    ) {
        let cleaned = GPXUtils.pruneEmptySegmentsAndTracks([track])
        guard let validTrack = cleaned.first else {
            DispatchQueue.main.async { completion?(false) }
            return
        }
        performTransaction(forDate: date, createBackup: true, mutate: { _, fileTracks in
            fileTracks.append(validTrack)
            self.sortTracksChronologically(&fileTracks)
            return true
        }, completion: completion)
    }

    func updateWaypoint(
        originalWaypoint: GPXWaypoint,
        updatedWaypoint: GPXWaypoint,
        forDate date: Date,
        autoMergeSamePlaceVisits: Bool = SettingsManager.shared.autoMergeConsecutiveSamePlaceVisits,
        completion: ((Bool, String?) -> Void)? = nil
    ) {
        ioQueue.async { [weak self] in
            guard let self = self else {
                DispatchQueue.main.async { completion?(false, "Internal system error.") }
                return
            }
            let (waypoints, tracks) = self._loadFileSync(forDate: date)
            let dateStr = self.dateString(for: date)
            LogManager.shared.logData(context: "GPXManager", content: "Attempting to update waypoint for date: \(dateStr)", verbosity: 4)

            var fileWaypoints = waypoints
            if let index = fileWaypoints.firstIndex(where: { currentFileWaypoint in
                return GPXUtils.arePointsTheSame(currentFileWaypoint, originalWaypoint, confidenceLevel: self.comparisonConfidenceLevel)
            }) {
                fileWaypoints[index] = updatedWaypoint
                self.sortWaypointsChronologically(&fileWaypoints)
                self.applyAutoMergeVisitsIfEnabled(
                    waypoints: &fileWaypoints,
                    tracks: tracks,
                    dateStr: dateStr,
                    enabled: autoMergeSamePlaceVisits,
                    restrictToTargetWaypoint: updatedWaypoint
                )
                LogManager.shared.logData(context: "GPXManager", content: "Found waypoint at index \(index). Updating.", verbosity: 3)
                let success = self._saveLocationDataSync(fileWaypoints, tracks: tracks, forDate: date, createBackup: true)
                DispatchQueue.main.async {
                    if success {
                        completion?(true, nil)
                    } else {
                        completion?(false, "Failed to write GPX file for date \(dateStr). Check available storage space and permissions.")
                    }
                }
            } else {
                print("Waypoint not found")
                LogManager.shared.logData(context: "GPXManager", content: "Waypoint not found for update.", verbosity: 2)
                DispatchQueue.main.async {
                    completion?(false, "The visit could not be matched in the GPX file for \(dateStr). The file may have been modified or deleted.")
                }
            }
        }
    }

    func deleteWaypoint(originalWaypoint: GPXWaypoint, forDate date: Date, completion: ((Bool) -> Void)? = nil) {
        ioQueue.async { [weak self] in
            guard let self = self else {
                DispatchQueue.main.async { completion?(false) }
                return
            }
            let (waypoints, tracks) = self._loadFileSync(forDate: date)
            let dateStr = self.dateString(for: date)
            LogManager.shared.logData(context: "GPXManager", content: "Attempting to delete waypoint for date: \(dateStr)", verbosity: 4)

            var fileWaypoints = waypoints
            var fileTracks = tracks
            if let index = fileWaypoints.firstIndex(where: { currentFileWaypoint in
                return GPXUtils.arePointsTheSame(currentFileWaypoint, originalWaypoint, confidenceLevel: self.comparisonConfidenceLevel)
            }) {
                let removedTime = fileWaypoints[index].time ?? originalWaypoint.time
                fileWaypoints.remove(at: index)
                if let deletedTime = removedTime {
                    let deletedRanges = [(start: deletedTime, end: deletedTime)]
                    self.applyAutoMergeVisitsIfEnabled(
                        waypoints: &fileWaypoints,
                        tracks: fileTracks,
                        dateStr: dateStr,
                        enabled: SettingsManager.shared.autoMergeConsecutiveSamePlaceVisits,
                        restrictToDeletedRanges: deletedRanges
                    )
                    self.applyAutoMergeTracksAfterDelete(
                        tracks: &fileTracks,
                        waypoints: fileWaypoints,
                        deletedRanges: deletedRanges,
                        dateStr: dateStr
                    )
                }
                LogManager.shared.logData(context: "GPXManager", content: "Found waypoint at index \(index). Deleting.", verbosity: 3)
                let success = self._saveLocationDataSync(fileWaypoints, tracks: fileTracks, forDate: date, createBackup: true)
                DispatchQueue.main.async {
                    if success {
                        NotificationManager.shared.updateOrCancelUnknownTrackNotification(forDate: date)
                    }
                    completion?(success)
                }
            } else {
                print("Waypoint not found for deletion")
                LogManager.shared.logData(context: "GPXManager", content: "Waypoint not found for deletion.", verbosity: 2)
                DispatchQueue.main.async { completion?(false) }
            }
        }
    }

    func deleteTrack(originalTrack: GPXTrack, forDate date: Date, completion: ((Bool) -> Void)? = nil) {
        ioQueue.async { [weak self] in
            guard let self = self else {
                DispatchQueue.main.async { completion?(false) }
                return
            }
            let (waypoints, tracks) = self._loadFileSync(forDate: date)
            let dateStr = self.dateString(for: date)
            LogManager.shared.logData(context: "GPXManager", content: "Attempting to delete track for date: \(dateStr)", verbosity: 4)

            var fileWaypoints = waypoints
            var fileTracks = tracks
            if let index = fileTracks.firstIndex(where: { currentFileTrack in
                return GPXUtils.areTracksTheSame(currentFileTrack, originalTrack, confidenceLevel: self.comparisonConfidenceLevel)
            }) {
                let removedRange = GPXUtils.trackTimeRange(fileTracks[index]) ?? GPXUtils.trackTimeRange(originalTrack)
                fileTracks.remove(at: index)
                if let deletedRange = removedRange {
                    let deletedRanges = [deletedRange]
                    self.applyAutoMergeVisitsIfEnabled(
                        waypoints: &fileWaypoints,
                        tracks: fileTracks,
                        dateStr: dateStr,
                        enabled: SettingsManager.shared.autoMergeConsecutiveSamePlaceVisits,
                        restrictToDeletedRanges: deletedRanges
                    )
                    self.applyAutoMergeTracksAfterDelete(
                        tracks: &fileTracks,
                        waypoints: fileWaypoints,
                        deletedRanges: deletedRanges,
                        dateStr: dateStr
                    )
                }
                LogManager.shared.logData(context: "GPXManager", content: "Found track at index \(index). Deleting.", verbosity: 3)
                let success = self._saveLocationDataSync(fileWaypoints, tracks: fileTracks, forDate: date, createBackup: true)
                DispatchQueue.main.async {
                    if success {
                        NotificationManager.shared.updateOrCancelUnknownTrackNotification(forDate: date)
                    }
                    completion?(success)
                }
            } else {
                print("Track not found for deletion")
                LogManager.shared.logData(context: "GPXManager", content: "Track not found for deletion.", verbosity: 2)
                DispatchQueue.main.async { completion?(false) }
            }
        }
    }

    func updateTrack(
        originalTrack: GPXTrack,
        updatedTrack: GPXTrack,
        forDate date: Date,
        autoMergeContiguousSameType: Bool = false,
        recheckAdjacentUnknownMerge: Bool = false,
        completion: ((Bool, String?) -> Void)? = nil
    ) {
        ioQueue.async { [weak self] in
            guard let self = self else {
                DispatchQueue.main.async { completion?(false, "Internal system error.") }
                return
            }
            let (waypoints, tracks) = self._loadFileSync(forDate: date)
            let dateStr = self.dateString(for: date)
            LogManager.shared.logData(context: "GPXManager", content: "Attempting to update track for date: \(dateStr)", verbosity: 4)

            var fileTracks = tracks
            if let index = fileTracks.firstIndex(where: { currentFileTrack in
                return GPXUtils.areTracksTheSame(currentFileTrack, originalTrack, confidenceLevel: self.comparisonConfidenceLevel)
            }) {
                fileTracks[index] = updatedTrack
                self.sortTracksChronologically(&fileTracks)

                if (autoMergeContiguousSameType || recheckAdjacentUnknownMerge),
                   let updatedIndex = fileTracks.firstIndex(where: { $0 === updatedTrack }) {
                    let settings = SettingsManager.shared
                    let mergeResult = AutomaticTrackMerger.mergeContiguousTracksAround(
                        index: updatedIndex,
                        tracks: &fileTracks,
                        waypoints: waypoints,
                        mergeSameKnownType: autoMergeContiguousSameType,
                        absorbAdjacentSmallUnknowns: recheckAdjacentUnknownMerge,
                        maximumUnknownPoints: settings.automaticMergeUnknownTrackMaxPoints,
                        minimumKnownPoints: settings.automaticMergeKnownTrackMinimumPoints
                    )
                    if mergeResult.didMerge {
                        LogManager.shared.logData(
                            context: "GPXManager",
                            content: "Post-edit auto-merge on \(dateStr): merged \(mergeResult.sameTypeTracksMerged) contiguous same-type track(s) and absorbed \(mergeResult.unknownTracksAbsorbed) adjacent unknown track(s).",
                            verbosity: 3
                        )
                    }
                }

                LogManager.shared.logData(context: "GPXManager", content: "Found track at index \(index). Updating.", verbosity: 3)
                let success = self._saveLocationDataSync(waypoints, tracks: fileTracks, forDate: date, createBackup: true)
                DispatchQueue.main.async {
                    if success {
                        completion?(true, nil)
                    } else {
                        completion?(false, "Failed to write GPX file for date \(dateStr). Check available storage space and permissions.")
                    }
                }
            } else {
                print("Track not found for update")
                LogManager.shared.logData(context: "GPXManager", content: "Track not found for update.", verbosity: 2)
                DispatchQueue.main.async {
                    completion?(false, "The track could not be matched in the GPX file for \(dateStr). The file may have been modified or deleted.")
                }
            }
        }
    }

    /// Delete multiple waypoints and tracks in a single file load/save cycle.
    func deleteItems(waypointsToDelete: [GPXWaypoint], tracksToDelete: [GPXTrack], forDate date: Date, completion: ((Bool) -> Void)? = nil) {
        ioQueue.async { [weak self] in
            guard let self = self else {
                DispatchQueue.main.async { completion?(false) }
                return
            }
            let (waypoints, tracks) = self._loadFileSync(forDate: date)
            let dateStr = self.dateString(for: date)
            LogManager.shared.logData(context: "GPXManager", content: "Bulk deleting \(waypointsToDelete.count) waypoints and \(tracksToDelete.count) tracks for date: \(dateStr)", verbosity: 3)

            var fileWaypoints = waypoints
            var deletedWaypointsCount = 0
            var deletedRanges: [(start: Date, end: Date)] = []
            for wpToDelete in waypointsToDelete {
                if let index = fileWaypoints.firstIndex(where: { GPXUtils.arePointsTheSame($0, wpToDelete, confidenceLevel: self.comparisonConfidenceLevel) }) {
                    if let t = fileWaypoints[index].time ?? wpToDelete.time {
                        deletedRanges.append((start: t, end: t))
                    }
                    fileWaypoints.remove(at: index)
                    deletedWaypointsCount += 1
                }
            }

            var fileTracks = tracks
            var deletedTracksCount = 0
            for trackToDelete in tracksToDelete {
                if let index = fileTracks.firstIndex(where: { GPXUtils.areTracksTheSame($0, trackToDelete, confidenceLevel: self.comparisonConfidenceLevel) }) {
                    if let range = GPXUtils.trackTimeRange(fileTracks[index]) ?? GPXUtils.trackTimeRange(trackToDelete) {
                        deletedRanges.append(range)
                    }
                    fileTracks.remove(at: index)
                    deletedTracksCount += 1
                }
            }

            if deletedWaypointsCount != waypointsToDelete.count || deletedTracksCount != tracksToDelete.count {
                LogManager.shared.logData(context: "GPXManager", content: "Bulk delete aborted: Mismatch in deleted items. Expected \(waypointsToDelete.count) waypoints and \(tracksToDelete.count) tracks, found \(deletedWaypointsCount) and \(deletedTracksCount).", verbosity: 2)
                DispatchQueue.main.async { completion?(false) }
                return
            }

            if !deletedRanges.isEmpty {
                self.applyAutoMergeVisitsIfEnabled(
                    waypoints: &fileWaypoints,
                    tracks: fileTracks,
                    dateStr: dateStr,
                    enabled: SettingsManager.shared.autoMergeConsecutiveSamePlaceVisits,
                    restrictToDeletedRanges: deletedRanges
                )
                self.applyAutoMergeTracksAfterDelete(
                    tracks: &fileTracks,
                    waypoints: fileWaypoints,
                    deletedRanges: deletedRanges,
                    dateStr: dateStr
                )
            }

            let success = self._saveLocationDataSync(fileWaypoints, tracks: fileTracks, forDate: date, createBackup: true)
            LogManager.shared.logData(context: "GPXManager", content: "Bulk delete completed. Remaining waypoints: \(fileWaypoints.count), tracks: \(fileTracks.count)", verbosity: 3)
            DispatchQueue.main.async {
                if success {
                    NotificationManager.shared.updateOrCancelUnknownTrackNotification(forDate: date)
                }
                completion?(success)
            }
        }
    }

    /// Atomic merge: delete originals and insert merged item in a single file load/save.
    func replaceItems(deleteWaypoints: [GPXWaypoint], deleteTracks: [GPXTrack], addWaypoint: GPXWaypoint?, addTrack: GPXTrack?, forDate date: Date, completion: ((Bool) -> Void)? = nil) {
        ioQueue.async { [weak self] in
            guard let self = self else {
                DispatchQueue.main.async { completion?(false) }
                return
            }
            let (waypoints, tracks) = self._loadFileSync(forDate: date)
            let dateStr = self.dateString(for: date)
            LogManager.shared.logData(context: "GPXManager", content: "Replace items for date: \(dateStr). Deleting \(deleteWaypoints.count) waypoints and \(deleteTracks.count) tracks.", verbosity: 3)

            var fileWaypoints = waypoints
            var deletedWaypointsCount = 0
            for wpToDelete in deleteWaypoints {
                if let index = fileWaypoints.firstIndex(where: { GPXUtils.arePointsTheSame($0, wpToDelete, confidenceLevel: self.comparisonConfidenceLevel) }) {
                    fileWaypoints.remove(at: index)
                    deletedWaypointsCount += 1
                }
            }

            var fileTracks = tracks
            var deletedTracksCount = 0
            for trackToDelete in deleteTracks {
                if let index = fileTracks.firstIndex(where: { GPXUtils.areTracksTheSame($0, trackToDelete, confidenceLevel: self.comparisonConfidenceLevel) }) {
                    fileTracks.remove(at: index)
                    deletedTracksCount += 1
                }
            }

            if deletedWaypointsCount != deleteWaypoints.count || deletedTracksCount != deleteTracks.count {
                LogManager.shared.logData(context: "GPXManager", content: "Replace aborted: Mismatch in deleted items. Expected \(deleteWaypoints.count) waypoints and \(deleteTracks.count) tracks, found \(deletedWaypointsCount) and \(deletedTracksCount).", verbosity: 2)
                DispatchQueue.main.async { completion?(false) }
                return
            }

            if let newWaypoint = addWaypoint {
                fileWaypoints.append(newWaypoint)
                self.sortWaypointsChronologically(&fileWaypoints)
                self.applyAutoMergeVisitsIfEnabled(
                    waypoints: &fileWaypoints,
                    tracks: fileTracks,
                    dateStr: dateStr,
                    enabled: SettingsManager.shared.autoMergeConsecutiveSamePlaceVisits,
                    restrictToTargetWaypoint: newWaypoint
                )
                LogManager.shared.logData(context: "GPXManager", content: "Added merged waypoint at time \(newWaypoint.time?.description ?? "N/A")", verbosity: 3)
            }

            if let newTrack = addTrack {
                fileTracks.append(newTrack)
                self.sortTracksChronologically(&fileTracks)
                LogManager.shared.logData(context: "GPXManager", content: "Added merged track with \(newTrack.segments.flatMap { $0.points }.count) points", verbosity: 3)
            }

            let success = self._saveLocationDataSync(fileWaypoints, tracks: fileTracks, forDate: date, createBackup: true)
            LogManager.shared.logData(context: "GPXManager", content: "Replace items completed. Waypoints: \(fileWaypoints.count), Tracks: \(fileTracks.count)", verbosity: 3)
            DispatchQueue.main.async { completion?(success) }
        }
    }

    /// Replace items with multiple items (useful for splitting or rule-engine classification)
    func replaceItemWithMultiple(
        deleteWaypoints: [GPXWaypoint],
        deleteTracks: [GPXTrack],
        addWaypoints: [GPXWaypoint],
        addTracks: [GPXTrack],
        forDate date: Date,
        createBackup: Bool = true,
        skipIfTargetTrackProtected: Bool = false,
        completion: ((Bool) -> Void)? = nil
    ) {
        ioQueue.async { [weak self] in
            guard let self = self else {
                DispatchQueue.main.async { completion?(false) }
                return
            }
            let (waypoints, tracks) = self._loadFileSync(forDate: date)
            let dateStr = self.dateString(for: date)
            LogManager.shared.logData(context: "GPXManager", content: "Replace items with multiple for date: \(dateStr). Deleting \(deleteWaypoints.count) waypoints and \(deleteTracks.count) tracks. Adding \(addWaypoints.count) waypoints and \(addTracks.count) tracks.", verbosity: 3)

            var fileWaypoints = waypoints
            var deletedWaypointsCount = 0
            for wpToDelete in deleteWaypoints {
                if let index = fileWaypoints.firstIndex(where: { GPXUtils.arePointsTheSame($0, wpToDelete, confidenceLevel: self.comparisonConfidenceLevel) }) {
                    fileWaypoints.remove(at: index)
                    deletedWaypointsCount += 1
                }
            }

            var fileTracks = tracks
            var deletedTracksCount = 0
            for trackToDelete in deleteTracks {
                if let index = fileTracks.firstIndex(where: { GPXUtils.areTracksTheSame($0, trackToDelete, confidenceLevel: self.comparisonConfidenceLevel) }) {
                    if skipIfTargetTrackProtected {
                        let settings = SettingsManager.shared
                        let matchedTrack = fileTracks[index]
                        if settings.ignoreActivityEngineForUserConfirmedTracks && GPXUtils.isUserConfirmedTrack(matchedTrack) {
                            LogManager.shared.logData(context: "GPXManager", content: "Skipping activity engine overwrite on \(dateStr): target track is user-confirmed.", verbosity: 3)
                            DispatchQueue.main.async { completion?(false) }
                            return
                        }
                        if settings.preventActivityEngineChangingCurrentTrack
                            && AutomaticTrackMerger.isTrackCurrentlyActive(matchedTrack, in: fileTracks, waypoints: fileWaypoints, fileDate: date) {
                            LogManager.shared.logData(context: "GPXManager", content: "Skipping activity engine overwrite on \(dateStr): target track is currently active.", verbosity: 3)
                            DispatchQueue.main.async { completion?(false) }
                            return
                        }
                    }
                    fileTracks.remove(at: index)
                    deletedTracksCount += 1
                }
            }

            if deletedWaypointsCount != deleteWaypoints.count || deletedTracksCount != deleteTracks.count {
                LogManager.shared.logData(context: "GPXManager", content: "Replace multiple aborted: Mismatch in deleted items. Expected \(deleteWaypoints.count) waypoints and \(deleteTracks.count) tracks, found \(deletedWaypointsCount) and \(deletedTracksCount).", verbosity: 2)
                DispatchQueue.main.async { completion?(false) }
                return
            }

            if !addWaypoints.isEmpty {
                fileWaypoints.append(contentsOf: addWaypoints)
                self.sortWaypointsChronologically(&fileWaypoints)
            }
            let nonEmptyAddedTracks = GPXUtils.pruneEmptySegmentsAndTracks(addTracks)
            if !nonEmptyAddedTracks.isEmpty {
                fileTracks.append(contentsOf: nonEmptyAddedTracks)
                self.sortTracksChronologically(&fileTracks)
            }

            let success = self._saveLocationDataSync(fileWaypoints, tracks: fileTracks, forDate: date, createBackup: createBackup)
            LogManager.shared.logData(context: "GPXManager", content: "Replace items with multiple completed. Waypoints: \(fileWaypoints.count), Tracks: \(fileTracks.count)", verbosity: 3)
            DispatchQueue.main.async { completion?(success) }
        }
    }

    // MARK: - Persistent GPX Groups

    /// Assigns `<GroupId>` on the specified waypoints and tracks and stores group metadata (`Name`, `Icon`)
    /// at the GPX root level (`<gpx><extensions><TimelineGroups>`).
    func updateGroupMembership(
        groupId: String?,
        groupName: String?,
        groupIcon: String? = nil,
        waypoints targetWaypoints: [GPXWaypoint],
        tracks targetTracks: [GPXTrack],
        forDate date: Date,
        completion: ((Bool) -> Void)? = nil
    ) {
        ioQueue.async { [weak self] in
            guard let self = self else {
                DispatchQueue.main.async { completion?(false) }
                return
            }
            let (fileWaypoints, fileTracks, existingGroups) = self._loadFileWithGroupsSync(forDate: date)
            var matchedCount = 0

            let trimmedId = groupId?.trimmingCharacters(in: .whitespacesAndNewlines)
            let effectiveId = (trimmedId?.isEmpty == false) ? trimmedId : nil

            for targetWp in targetWaypoints {
                if let idx = fileWaypoints.firstIndex(where: { GPXUtils.arePointsTheSame($0, targetWp, confidenceLevel: self.comparisonConfidenceLevel) }) {
                    // Store only GroupId on the item; Name & Icon live in root <TimelineGroups>
                    GPXUtils.setGroup(id: effectiveId, name: nil, for: fileWaypoints[idx])
                    matchedCount += 1
                }
            }

            for targetTrack in targetTracks {
                if let idx = fileTracks.firstIndex(where: { GPXUtils.areTracksTheSame($0, targetTrack, confidenceLevel: self.comparisonConfidenceLevel) }) {
                    GPXUtils.setGroup(id: effectiveId, name: nil, for: fileTracks[idx])
                    matchedCount += 1
                }
            }

            guard matchedCount > 0 else {
                LogManager.shared.logData(context: "GPXManager", content: "updateGroupMembership matched 0 items; skipping write.", verbosity: 2)
                DispatchQueue.main.async { completion?(false) }
                return
            }

            var updatedGroups = existingGroups
            self.cleanupOrphanGroups(in: fileWaypoints, tracks: fileTracks, groups: &updatedGroups)

            if let effectiveId {
                let trimmedName = groupName?.trimmingCharacters(in: .whitespacesAndNewlines)
                let trimmedIcon = groupIcon?.trimmingCharacters(in: .whitespacesAndNewlines)
                updatedGroups[effectiveId] = GPXGroupDefinition(
                    id: effectiveId,
                    name: (trimmedName?.isEmpty == false) ? trimmedName : nil,
                    icon: (trimmedIcon?.isEmpty == false) ? trimmedIcon : nil
                )
            }

            let success = self._saveLocationDataSync(
                fileWaypoints,
                tracks: fileTracks,
                forDate: date,
                createBackup: true,
                rootGroupsOverride: Array(updatedGroups.values)
            )
            DispatchQueue.main.async { completion?(success) }
        }
    }

    /// Removes ONLY the specified waypoints and tracks from whatever saved group(s) they belong to.
    /// If any affected group drops to fewer than 2 remaining members, automatically ungroups the lone survivor
    /// and removes the group definition from `<gpx><extensions><TimelineGroups>`.
    func removeItemsFromGroup(
        waypoints targetWaypoints: [GPXWaypoint],
        tracks targetTracks: [GPXTrack],
        forDate date: Date,
        completion: ((Bool) -> Void)? = nil
    ) {
        updateGroupMembership(
            groupId: nil,
            groupName: nil,
            groupIcon: nil,
            waypoints: targetWaypoints,
            tracks: targetTracks,
            forDate: date,
            completion: completion
        )
    }

    /// Updates the name and icon of a saved group in `<gpx><extensions><TimelineGroups>`
    /// (and strips any legacy per-item `<GroupName>` tags so root metadata is the single source of truth).
    func updateSavedGroupMetadata(
        groupId: String,
        newName: String?,
        newIcon: String?,
        forDate date: Date,
        completion: ((Bool) -> Void)? = nil
    ) {
        let trimmedTarget = groupId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTarget.isEmpty else {
            DispatchQueue.main.async { completion?(false) }
            return
        }
        ioQueue.async { [weak self] in
            guard let self = self else {
                DispatchQueue.main.async { completion?(false) }
                return
            }
            let (fileWaypoints, fileTracks, existingGroups) = self._loadFileWithGroupsSync(forDate: date)
            var foundAny = false

            for wp in fileWaypoints where GPXUtils.groupInfo(for: wp)?.id == trimmedTarget {
                GPXUtils.setGroup(id: trimmedTarget, name: nil, for: wp)
                foundAny = true
            }
            for track in fileTracks where GPXUtils.groupInfo(for: track)?.id == trimmedTarget {
                GPXUtils.setGroup(id: trimmedTarget, name: nil, for: track)
                foundAny = true
            }

            guard foundAny else {
                DispatchQueue.main.async { completion?(false) }
                return
            }

            var updatedGroups = existingGroups
            let trimmedName = newName?.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedIcon = newIcon?.trimmingCharacters(in: .whitespacesAndNewlines)
            updatedGroups[trimmedTarget] = GPXGroupDefinition(
                id: trimmedTarget,
                name: (trimmedName?.isEmpty == false) ? trimmedName : nil,
                icon: (trimmedIcon?.isEmpty == false) ? trimmedIcon : nil
            )

            let success = self._saveLocationDataSync(
                fileWaypoints,
                tracks: fileTracks,
                forDate: date,
                createBackup: true,
                rootGroupsOverride: Array(updatedGroups.values)
            )
            DispatchQueue.main.async { completion?(success) }
        }
    }

    /// Backwards-compatible convenience wrapper to rename a saved group while preserving its icon.
    func renameSavedGroup(
        groupId: String,
        newName: String?,
        forDate date: Date,
        completion: ((Bool) -> Void)? = nil
    ) {
        ioQueue.async { [weak self] in
            guard let self = self else {
                DispatchQueue.main.async { completion?(false) }
                return
            }
            let (_, _, existingGroups) = self._loadFileWithGroupsSync(forDate: date)
            let currentIcon = existingGroups[groupId.trimmingCharacters(in: .whitespacesAndNewlines)]?.icon
            self.updateSavedGroupMetadata(
                groupId: groupId,
                newName: newName,
                newIcon: currentIcon,
                forDate: date,
                completion: completion
            )
        }
    }

    /// Clears `<GroupId>` and `<GroupName>` from every item in `groupId` and removes its root `<Group>` definition.
    func ungroupSavedGroup(
        groupId: String,
        forDate date: Date,
        completion: ((Bool) -> Void)? = nil
    ) {
        let trimmedTarget = groupId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTarget.isEmpty else {
            DispatchQueue.main.async { completion?(false) }
            return
        }
        ioQueue.async { [weak self] in
            guard let self = self else {
                DispatchQueue.main.async { completion?(false) }
                return
            }
            let (fileWaypoints, fileTracks, existingGroups) = self._loadFileWithGroupsSync(forDate: date)
            var changed = false
            for wp in fileWaypoints where GPXUtils.groupInfo(for: wp)?.id == trimmedTarget {
                GPXUtils.setGroup(id: nil, name: nil, for: wp)
                changed = true
            }
            for track in fileTracks where GPXUtils.groupInfo(for: track)?.id == trimmedTarget {
                GPXUtils.setGroup(id: nil, name: nil, for: track)
                changed = true
            }
            guard changed else {
                DispatchQueue.main.async { completion?(false) }
                return
            }

            var updatedGroups = existingGroups
            updatedGroups.removeValue(forKey: trimmedTarget)

            let success = self._saveLocationDataSync(
                fileWaypoints,
                tracks: fileTracks,
                forDate: date,
                createBackup: true,
                rootGroupsOverride: Array(updatedGroups.values)
            )
            DispatchQueue.main.async { completion?(success) }
        }
    }

    private func cleanupOrphanGroups(
        in waypoints: [GPXWaypoint],
        tracks: [GPXTrack],
        groups: inout [String: GPXGroupDefinition]
    ) {
        var counts: [String: Int] = [:]
        for wp in waypoints {
            if let id = GPXUtils.groupInfo(for: wp)?.id {
                counts[id, default: 0] += 1
            }
        }
        for track in tracks {
            if let id = GPXUtils.groupInfo(for: track)?.id {
                counts[id, default: 0] += 1
            }
        }
        let orphanIds = Set(counts.filter { $0.value < 2 }.keys)
        guard !orphanIds.isEmpty else { return }

        for wp in waypoints {
            if let id = GPXUtils.groupInfo(for: wp)?.id, orphanIds.contains(id) {
                GPXUtils.setGroup(id: nil, name: nil, for: wp)
            }
        }
        for track in tracks {
            if let id = GPXUtils.groupInfo(for: track)?.id, orphanIds.contains(id) {
                GPXUtils.setGroup(id: nil, name: nil, for: track)
            }
        }
        for id in orphanIds {
            groups.removeValue(forKey: id)
        }
    }
}
