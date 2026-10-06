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

    private init() {}

    @discardableResult
    func saveLocationData(_ waypoints: [GPXWaypoint], tracks: [GPXTrack], forDate date: Date, backupBeforeSave: Bool = false) -> Bool {
        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "yyyy-MM-dd"
        let fileName = "\(dateFormatter.string(from: date)).gpx"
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
            
            // Backup the existing file before overwriting it with edits
            if backupBeforeSave && fileManager.fileExists(atPath: fileURL.path) {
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
        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "yyyy-MM-dd"
        let fileName = "\(dateFormatter.string(from: date)).gpx"
        let fileURL = self.resolvedFileURL(forDate: date)
        print(fileURL.path)
        LogManager.shared.logData(context: "GPXManager", content: "Loading GPX file: \(fileName)", verbosity: 4)

        let signpostID = diagnosticsSignposter.makeSignpostID()
        let state = diagnosticsSignposter.beginInterval("GPX parse", id: signpostID, "\(fileName)")

        let startTime = Date()
        guard let gpx = GPXParser(withURL: fileURL)?.parsedData() else {
            diagnosticsSignposter.endInterval("GPX parse", state)
            let executionTime = Date().timeIntervalSince(startTime)
            ResourceTracker.shared.logResourceEvent(context: "GPXLoad", executionTime: executionTime)
            LogManager.shared.logData(context: "GPXManager", content: "Failed to load or parse GPX file: \(fileName). Returning empty data.", verbosity: 2)
            completion([], [])
            return
        }
        diagnosticsSignposter.endInterval("GPX parse", state)
        let executionTime = Date().timeIntervalSince(startTime)
        ResourceTracker.shared.logResourceEvent(context: "GPXLoad", executionTime: executionTime)
        LogManager.shared.logData(context: "GPXManager", content: "Successfully loaded and parsed GPX file: \(fileName). Waypoints: \(gpx.waypoints.count), Tracks: \(gpx.tracks.count)", verbosity: 3)
        completion(gpx.waypoints, gpx.tracks)
    }

    /// Canonical path for new writes: Gpx/year/yyyy-MM-dd.gpx
    private func fileURL(forDate date: Date) -> URL {
        let fileManager = FileManager.default
        let documentsURL = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first!
        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "yyyy-MM-dd"
        let fileName = "\(dateFormatter.string(from: date)).gpx"
        let year = String(Calendar.current.component(.year, from: date))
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
        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "yyyy-MM-dd"
        let fileName = "\(dateFormatter.string(from: date)).gpx"
        let legacyPath = documentsURL.appendingPathComponent(fileName)
        if fileManager.fileExists(atPath: legacyPath.path) {
            return legacyPath
        }
        return newPath
    }
    
    func fileExists(forDate date: Date) -> Bool {
        let resolved = self.resolvedFileURL(forDate: date)
        let exists = FileManager.default.fileExists(atPath: resolved.path)
        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "yyyy-MM-dd"
        LogManager.shared.logData(context: "GPXManager", content: "Checking existence for file: \(dateFormatter.string(from: date)).gpx. Exists: \(exists)", verbosity: 5)
        return exists
    }
    func getDateRange(completion: @escaping (Date?, Date?) -> Void) {
        LogManager.shared.logData(context: "GPXManager", content: "Getting date range from Gpx directory.", verbosity: 4)
        let fileManager = FileManager.default
        let documentsURL = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first!
        let gpxBaseURL = documentsURL.appendingPathComponent("Gpx")
        
        var allDates: [Date] = []
        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "yyyy-MM-dd"
        
        if let yearFolders = try? fileManager.contentsOfDirectory(at: gpxBaseURL, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) {
            for yearFolder in yearFolders {
                var isDir: ObjCBool = false
                fileManager.fileExists(atPath: yearFolder.path, isDirectory: &isDir)
                guard isDir.boolValue else { continue }
                
                if let files = try? fileManager.contentsOfDirectory(at: yearFolder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) {
                    for file in files where file.pathExtension.lowercased() == "gpx" {
                        let dateString = file.deletingPathExtension().lastPathComponent
                        if let date = dateFormatter.date(from: dateString) {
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
                if let date = dateFormatter.date(from: dateString) {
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

    func updateWaypoint(originalWaypoint: GPXWaypoint, updatedWaypoint: GPXWaypoint, forDate date: Date, completion: ((Bool, String?) -> Void)? = nil) {
        loadFile(forDate: date) { [weak self] waypoints, tracks in
            guard let self = self else {
                completion?(false, "Internal system error.")
                return
            }
            let dateFormatter = DateFormatter()
            dateFormatter.dateFormat = "yyyy-MM-dd"
            let dateStr = dateFormatter.string(from: date)
            LogManager.shared.logData(context: "GPXManager", content: "Attempting to update waypoint for date: \(dateStr)", verbosity: 4)

            var fileWaypoints = waypoints
            if let index = fileWaypoints.firstIndex(where: { currentFileWaypoint in
                return GPXUtils.arePointsTheSame(currentFileWaypoint, originalWaypoint, confidenceLevel: self.comparisonConfidenceLevel)
            }) {
                fileWaypoints[index] = updatedWaypoint
                LogManager.shared.logData(context: "GPXManager", content: "Found waypoint at index \(index). Updating.", verbosity: 3)
                let success = self.saveLocationData(fileWaypoints, tracks: tracks, forDate: date, backupBeforeSave: true)
                if success {
                    completion?(true, nil)
                } else {
                    completion?(false, "Failed to write GPX file for date \(dateStr). Check available storage space and permissions.")
                }
            } else {
                print("Waypoint not found")
                LogManager.shared.logData(context: "GPXManager", content: "Waypoint not found for update.", verbosity: 2)
                completion?(false, "The visit could not be matched in the GPX file for \(dateStr). The file may have been modified or deleted.")
            }
        }
    }

    func deleteWaypoint(originalWaypoint: GPXWaypoint, forDate date: Date) {
        loadFile(forDate: date) { [weak self] waypoints, tracks in
            guard let self = self else { return }
            let dateFormatter = DateFormatter()
            dateFormatter.dateFormat = "yyyy-MM-dd"
            LogManager.shared.logData(context: "GPXManager", content: "Attempting to delete waypoint for date: \(dateFormatter.string(from: date))", verbosity: 4)

            var fileWaypoints = waypoints
            if let index = fileWaypoints.firstIndex(where: { currentFileWaypoint in
                return GPXUtils.arePointsTheSame(currentFileWaypoint, originalWaypoint, confidenceLevel: self.comparisonConfidenceLevel)
            }) {
                fileWaypoints.remove(at: index)
                LogManager.shared.logData(context: "GPXManager", content: "Found waypoint at index \(index). Deleting.", verbosity: 3)
                self.saveLocationData(fileWaypoints, tracks: tracks, forDate: date, backupBeforeSave: true)
            } else {
                print("Waypoint not found for deletion")
                LogManager.shared.logData(context: "GPXManager", content: "Waypoint not found for deletion.", verbosity: 2)
            }
        }
    }

    func deleteTrack(originalTrack: GPXTrack, forDate date: Date) {
        loadFile(forDate: date) { [weak self] waypoints, tracks in
            guard let self = self else { return }
            let dateFormatter = DateFormatter()
            dateFormatter.dateFormat = "yyyy-MM-dd"
            LogManager.shared.logData(context: "GPXManager", content: "Attempting to delete track for date: \(dateFormatter.string(from: date))", verbosity: 4)

            var fileTracks = tracks
            if let index = fileTracks.firstIndex(where: { currentFileTrack in
                return GPXUtils.areTracksTheSame(currentFileTrack, originalTrack, confidenceLevel: self.comparisonConfidenceLevel)
            }) {
                fileTracks.remove(at: index)
                LogManager.shared.logData(context: "GPXManager", content: "Found track at index \(index). Deleting.", verbosity: 3)
                self.saveLocationData(waypoints, tracks: fileTracks, forDate: date, backupBeforeSave: true)
            } else {
                print("Track not found for deletion")
                LogManager.shared.logData(context: "GPXManager", content: "Track not found for deletion.", verbosity: 2)
            }
        }
    }

    func updateTrack(originalTrack: GPXTrack, updatedTrack: GPXTrack, forDate date: Date, completion: ((Bool, String?) -> Void)? = nil) {
        loadFile(forDate: date) { [weak self] waypoints, tracks in
            guard let self = self else {
                completion?(false, "Internal system error.")
                return
            }
            let dateFormatter = DateFormatter()
            dateFormatter.dateFormat = "yyyy-MM-dd"
            let dateStr = dateFormatter.string(from: date)
            LogManager.shared.logData(context: "GPXManager", content: "Attempting to update track for date: \(dateStr)", verbosity: 4)

            var fileTracks = tracks
            if let index = fileTracks.firstIndex(where: { currentFileTrack in
                return GPXUtils.areTracksTheSame(currentFileTrack, originalTrack, confidenceLevel: self.comparisonConfidenceLevel)
            }) {
                fileTracks[index] = updatedTrack
                LogManager.shared.logData(context: "GPXManager", content: "Found track at index \(index). Updating.", verbosity: 3)
                let success = self.saveLocationData(waypoints, tracks: fileTracks, forDate: date, backupBeforeSave: true)
                if success {
                    completion?(true, nil)
                } else {
                    completion?(false, "Failed to write GPX file for date \(dateStr). Check available storage space and permissions.")
                }
            } else {
                print("Track not found for update")
                LogManager.shared.logData(context: "GPXManager", content: "Track not found for update.", verbosity: 2)
                completion?(false, "The track could not be matched in the GPX file for \(dateStr). The file may have been modified or deleted.")
            }
        }
    }

    /// Delete multiple waypoints and tracks in a single file load/save cycle.
    func deleteItems(waypointsToDelete: [GPXWaypoint], tracksToDelete: [GPXTrack], forDate date: Date, completion: ((Bool) -> Void)? = nil) {
        loadFile(forDate: date) { [weak self] waypoints, tracks in
            guard let self = self else { return }
            let dateFormatter = DateFormatter()
            dateFormatter.dateFormat = "yyyy-MM-dd"
            LogManager.shared.logData(context: "GPXManager", content: "Bulk deleting \(waypointsToDelete.count) waypoints and \(tracksToDelete.count) tracks for date: \(dateFormatter.string(from: date))", verbosity: 3)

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
                completion?(false)
                return
            }

            self.saveLocationData(fileWaypoints, tracks: fileTracks, forDate: date, backupBeforeSave: true)
            LogManager.shared.logData(context: "GPXManager", content: "Bulk delete completed. Remaining waypoints: \(fileWaypoints.count), tracks: \(fileTracks.count)", verbosity: 3)
            completion?(true)
        }
    }

    /// Atomic merge: delete originals and insert merged item in a single file load/save.
    func replaceItems(deleteWaypoints: [GPXWaypoint], deleteTracks: [GPXTrack], addWaypoint: GPXWaypoint?, addTrack: GPXTrack?, forDate date: Date, completion: ((Bool) -> Void)? = nil) {
        loadFile(forDate: date) { [weak self] waypoints, tracks in
            guard let self = self else { return }
            let dateFormatter = DateFormatter()
            dateFormatter.dateFormat = "yyyy-MM-dd"
            LogManager.shared.logData(context: "GPXManager", content: "Replace items for date: \(dateFormatter.string(from: date)). Deleting \(deleteWaypoints.count) waypoints and \(deleteTracks.count) tracks.", verbosity: 3)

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
                completion?(false)
                return
            }

            if let newWaypoint = addWaypoint {
                fileWaypoints.append(newWaypoint)
                LogManager.shared.logData(context: "GPXManager", content: "Added merged waypoint at time \(newWaypoint.time?.description ?? "N/A")", verbosity: 3)
            }

            if let newTrack = addTrack {
                fileTracks.append(newTrack)
                LogManager.shared.logData(context: "GPXManager", content: "Added merged track with \(newTrack.segments.flatMap { $0.points }.count) points", verbosity: 3)
            }

            self.saveLocationData(fileWaypoints, tracks: fileTracks, forDate: date, backupBeforeSave: true)
            LogManager.shared.logData(context: "GPXManager", content: "Replace items completed. Waypoints: \(fileWaypoints.count), Tracks: \(fileTracks.count)", verbosity: 3)
            completion?(true)
        }
    }

    /// Replace items with multiple items (useful for splitting)
    func replaceItemWithMultiple(deleteWaypoints: [GPXWaypoint], deleteTracks: [GPXTrack], addWaypoints: [GPXWaypoint], addTracks: [GPXTrack], forDate date: Date, backupBeforeSave: Bool = false, completion: ((Bool) -> Void)? = nil) {
        loadFile(forDate: date) { [weak self] waypoints, tracks in
            guard let self = self else { return }
            let dateFormatter = DateFormatter()
            dateFormatter.dateFormat = "yyyy-MM-dd"
            LogManager.shared.logData(context: "GPXManager", content: "Replace items with multiple for date: \(dateFormatter.string(from: date)). Deleting \(deleteWaypoints.count) waypoints and \(deleteTracks.count) tracks. Adding \(addWaypoints.count) waypoints and \(addTracks.count) tracks.", verbosity: 3)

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
                completion?(false)
                return
            }

            fileWaypoints.append(contentsOf: addWaypoints)
            fileTracks.append(contentsOf: addTracks)

            self.saveLocationData(fileWaypoints, tracks: fileTracks, forDate: date, backupBeforeSave: backupBeforeSave)
            LogManager.shared.logData(context: "GPXManager", content: "Replace items with multiple completed. Waypoints: \(fileWaypoints.count), Tracks: \(fileTracks.count)", verbosity: 3)
            completion?(true)
        }
    }
}
