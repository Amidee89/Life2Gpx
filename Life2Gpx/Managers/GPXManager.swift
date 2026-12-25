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

    private func trackStartDate(_ track: GPXTrack) -> Date {
        for segment in track.segments {
            for point in segment.points {
                if let time = point.time {
                    return time
                }
            }
        }
        return Date.distantPast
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

    private func _saveLocationDataSync(_ waypoints: [GPXWaypoint], tracks: [GPXTrack], forDate date: Date, createBackup: Bool) -> Bool {
        let dateStr = dateString(for: date)
        let fileName = "\(dateStr).gpx"
        let fileURL = self.fileURL(forDate: date)

        LogManager.shared.logData(context: "GPXManager", content: "Saving GPX data to \(fileName). Waypoints: \(waypoints.count), Tracks: \(tracks.count)", verbosity: 4)

        let settings = SettingsManager.shared.gpxExportSettings
        let (filteredWaypoints, filteredTracks) = GPXUtils.exportFilteredCopy(waypoints: waypoints, tracks: tracks, settings: settings)

        let gpx = GPXRoot(creator: "Life2Gpx App")
        filteredWaypoints.forEach { gpx.add(waypoint: $0) }
        filteredTracks.forEach { gpx.add(track: $0) }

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

    private func _loadFileSync(forDate date: Date) -> ([GPXWaypoint], [GPXTrack]) {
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
            LogManager.shared.logData(context: "GPXManager", content: "Failed to load or parse GPX file: \(fileName). Returning empty data.", verbosity: 2)
            return ([], [])
        }
        diagnosticsSignposter.endInterval("GPX parse", state)
        let executionTime = Date().timeIntervalSince(startTime)
        ResourceTracker.shared.logResourceEvent(context: "GPXLoad", executionTime: executionTime)
        LogManager.shared.logData(context: "GPXManager", content: "Successfully loaded and parsed GPX file: \(fileName). Waypoints: \(gpx.waypoints.count), Tracks: \(gpx.tracks.count)", verbosity: 3)
        return (gpx.waypoints, gpx.tracks)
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
        ioQueue.async { [weak self] in
            guard let self = self else {
                DispatchQueue.main.async { completion(nil, nil) }
                return
            }
            LogManager.shared.logData(context: "GPXManager", content: "Getting date range from Gpx directory.", verbosity: 4)
            let fileManager = FileManager.default
            let documentsURL = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first!
            let gpxBaseURL = documentsURL.appendingPathComponent("Gpx")
            
            var allDates: [Date] = []
            
            if let yearFolders = try? fileManager.contentsOfDirectory(at: gpxBaseURL, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) {
                for yearFolder in yearFolders {
                    var isDir: ObjCBool = false
                    fileManager.fileExists(atPath: yearFolder.path, isDirectory: &isDir)
                    guard isDir.boolValue else { continue }
                    
                    if let files = try? fileManager.contentsOfDirectory(at: yearFolder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) {
                        for file in files where file.pathExtension.lowercased() == "gpx" {
                            let dateString = file.deletingPathExtension().lastPathComponent
                            if let date = self.dateFromFileName(dateString) {
                                allDates.append(date)
                            }
                        }
                    }
                }
            }
            
            // Also check root for legacy files that haven't been organized yet
            if let rootFiles = try? fileManager.contentsOfDirectory(at: documentsURL, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) {
                for file in rootFiles where file.pathExtension.lowercased() == "gpx" {
                    let dateString = file.deletingPathExtension().lastPathComponent
                    if let date = self.dateFromFileName(dateString) {
                        allDates.append(date)
                    }
                }
            }

            LogManager.shared.logData(context: "GPXManager", content: "Found \(allDates.count) potential date files.", verbosity: 4)
            let sortedDates = allDates.sorted()
            let earliestDate = sortedDates.first
            let latestDate = sortedDates.last

            DispatchQueue.main.async {
                completion(earliestDate, latestDate)
            }
        }
    }

    func updateWaypoint(originalWaypoint: GPXWaypoint, updatedWaypoint: GPXWaypoint, forDate date: Date, completion: ((Bool, String?) -> Void)? = nil) {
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
            if let index = fileWaypoints.firstIndex(where: { currentFileWaypoint in
                return GPXUtils.arePointsTheSame(currentFileWaypoint, originalWaypoint, confidenceLevel: self.comparisonConfidenceLevel)
            }) {
                fileWaypoints.remove(at: index)
                LogManager.shared.logData(context: "GPXManager", content: "Found waypoint at index \(index). Deleting.", verbosity: 3)
                let success = self._saveLocationDataSync(fileWaypoints, tracks: tracks, forDate: date, createBackup: true)
                DispatchQueue.main.async { completion?(success) }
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

            var fileTracks = tracks
            if let index = fileTracks.firstIndex(where: { currentFileTrack in
                return GPXUtils.areTracksTheSame(currentFileTrack, originalTrack, confidenceLevel: self.comparisonConfidenceLevel)
            }) {
                fileTracks.remove(at: index)
                LogManager.shared.logData(context: "GPXManager", content: "Found track at index \(index). Deleting.", verbosity: 3)
                let success = self._saveLocationDataSync(waypoints, tracks: fileTracks, forDate: date, createBackup: true)
                DispatchQueue.main.async { completion?(success) }
            } else {
                print("Track not found for deletion")
                LogManager.shared.logData(context: "GPXManager", content: "Track not found for deletion.", verbosity: 2)
                DispatchQueue.main.async { completion?(false) }
            }
        }
    }

    func updateTrack(originalTrack: GPXTrack, updatedTrack: GPXTrack, forDate date: Date, completion: ((Bool, String?) -> Void)? = nil) {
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
            for wpToDelete in waypointsToDelete {
                if let index = fileWaypoints.firstIndex(where: { GPXUtils.arePointsTheSame($0, wpToDelete, confidenceLevel: self.comparisonConfidenceLevel) }) {
                    fileWaypoints.remove(at: index)
                    deletedWaypointsCount += 1
                }
            }

            var fileTracks = tracks
            var deletedTracksCount = 0
            for trackToDelete in tracksToDelete {
                if let index = fileTracks.firstIndex(where: { GPXUtils.areTracksTheSame($0, trackToDelete, confidenceLevel: self.comparisonConfidenceLevel) }) {
                    fileTracks.remove(at: index)
                    deletedTracksCount += 1
                }
            }

            if deletedWaypointsCount != waypointsToDelete.count || deletedTracksCount != tracksToDelete.count {
                LogManager.shared.logData(context: "GPXManager", content: "Bulk delete aborted: Mismatch in deleted items. Expected \(waypointsToDelete.count) waypoints and \(tracksToDelete.count) tracks, found \(deletedWaypointsCount) and \(deletedTracksCount).", verbosity: 2)
                DispatchQueue.main.async { completion?(false) }
                return
            }

            let success = self._saveLocationDataSync(fileWaypoints, tracks: fileTracks, forDate: date, createBackup: true)
            LogManager.shared.logData(context: "GPXManager", content: "Bulk delete completed. Remaining waypoints: \(fileWaypoints.count), tracks: \(fileTracks.count)", verbosity: 3)
            DispatchQueue.main.async { completion?(success) }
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
    func replaceItemWithMultiple(deleteWaypoints: [GPXWaypoint], deleteTracks: [GPXTrack], addWaypoints: [GPXWaypoint], addTracks: [GPXTrack], forDate date: Date, createBackup: Bool = true, completion: ((Bool) -> Void)? = nil) {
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
            if !addTracks.isEmpty {
                fileTracks.append(contentsOf: addTracks)
                self.sortTracksChronologically(&fileTracks)
            }

            let success = self._saveLocationDataSync(fileWaypoints, tracks: fileTracks, forDate: date, createBackup: createBackup)
            LogManager.shared.logData(context: "GPXManager", content: "Replace items with multiple completed. Waypoints: \(fileWaypoints.count), Tracks: \(fileTracks.count)", verbosity: 3)
            DispatchQueue.main.async { completion?(success) }
        }
    }
}
