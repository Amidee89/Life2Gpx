//
//  BackupBrowserService.swift
//  Life2Gpx
//
//  Discovers local & iCloud GPX backups by day, parses full-fidelity side-by-side
//  timeline comparisons (including all GPX fields, extensions, trackpoints, and
//  root-level <TimelineGroups>), computes exact per-row diff reasons, and performs
//  safe pre-backed-up atomic recovery.
//

import Foundation
import CoreGPX
import CoreLocation

enum BackupSource: String, Hashable, CaseIterable, Identifiable {
    case localOriginal
    case localSnapshot
    case iCloudCurrent
    case iCloudSnapshot

    var id: String { rawValue }

    var isLocal: Bool {
        self == .localOriginal || self == .localSnapshot
    }

    var isICloud: Bool {
        !isLocal
    }

    var badgeLabel: String {
        switch self {
        case .localOriginal: return "Original"
        case .localSnapshot: return "Local"
        case .iCloudCurrent: return "iCloud Latest"
        case .iCloudSnapshot: return "iCloud Backup"
        }
    }

    var systemImage: String {
        switch self {
        case .localOriginal: return "sparkles"
        case .localSnapshot: return "clock.arrow.circlepath"
        case .iCloudCurrent: return "icloud.fill"
        case .iCloudSnapshot: return "icloud"
        }
    }
}

struct BackupEntry: Identifiable, Hashable {
    let id: String
    let dayKey: String
    let fileURL: URL
    let fileName: String
    let source: BackupSource
    let deviceLabel: String?
    let createdAt: Date
    let fileSizeBytes: Int64
    let isOriginal: Bool

    var chipTitle: String {
        if isOriginal {
            return source.isICloud ? "iCloud Original" : "Original"
        }
        if source == .iCloudCurrent {
            return deviceLabel != nil ? "iCloud (\(deviceLabel!))" : "iCloud Latest"
        }
        return Self.shortTimeFormatter.string(from: createdAt)
    }

    var chipSubtitle: String {
        let sizeStr = ByteCountFormatter.string(fromByteCount: fileSizeBytes, countStyle: .file)
        if isOriginal || source.isICloud {
            let dateStr = Self.shortDateTimeFormatter.string(from: createdAt)
            return "\(dateStr) · \(sizeStr)"
        }
        let dateStr = Self.shortDateFormatter.string(from: createdAt)
        return "\(dateStr) · \(sizeStr)"
    }

    private static let shortTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .none
        f.timeStyle = .medium
        return f
    }()

    private static let shortDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .short
        f.timeStyle = .none
        return f
    }()

    private static let shortDateTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .short
        f.timeStyle = .short
        return f
    }()
}

struct BackupDayGroup: Identifiable, Hashable {
    let id: String // "yyyy-MM-dd"
    let date: Date
    let entries: [BackupEntry]
    let hasCurrentLocalFile: Bool

    var hasLocalBackups: Bool {
        entries.contains(where: \.source.isLocal)
    }

    var hasICloudBackups: Bool {
        entries.contains(where: \.source.isICloud)
    }

    var hasOriginal: Bool {
        entries.contains(where: \.isOriginal)
    }
}

struct BackupTimelineRowItem: Identifiable, Equatable {
    let id: String
    let isWaypoint: Bool
    let startDate: Date?
    let endDate: Date?
    let timeText: String
    let durationText: String
    let title: String
    let icon: String?
    let colorHex: String?
    let meters: Int
    let steps: Int
    let pointCount: Int
    let groupId: String?
    let groupName: String?
    let groupIcon: String?
    /// Key used to pair an edited version of the same item between Current and Backup.
    let anchorKey: String
    /// Full canonical fingerprint covering ALL GPX fields, coordinates, trackpoints, extensions, and resolved group metadata.
    let fullFingerprint: String
    /// Component-level fingerprints for pinpointing *what* changed when two anchored items differ.
    let identityFieldsFingerprint: String   // name / trackType / symbol / comment / desc / source / number / fix / links
    let timeFingerprint: String             // exact start/end timestamps
    let geometryFingerprint: String         // coordinates, elevation, segment/point geometry
    let groupFingerprint: String            // GroupId + root group Name + root group Icon
    let extensionsFingerprint: String       // ALL GPX extensions (excluding GroupId/GroupName/Steps which have dedicated buckets)
    let trackpointsExtensionsFingerprint: String // trackpoint extensions (excluding Steps)
}

struct BackupTimelineSummary: Equatable {
    let exists: Bool
    let isReadable: Bool
    let items: [BackupTimelineRowItem]
    let waypointCount: Int
    let trackCount: Int
    let totalPoints: Int
    let totalSteps: Int
    let totalMeters: Int
    let rootGroupsCount: Int
    let rootExtensionsFingerprint: String
    let errorMessage: String?

    static func missing() -> BackupTimelineSummary {
        BackupTimelineSummary(
            exists: false,
            isReadable: true,
            items: [],
            waypointCount: 0,
            trackCount: 0,
            totalPoints: 0,
            totalSteps: 0,
            totalMeters: 0,
            rootGroupsCount: 0,
            rootExtensionsFingerprint: "",
            errorMessage: nil
        )
    }

    static func unreadable(_ message: String) -> BackupTimelineSummary {
        BackupTimelineSummary(
            exists: true,
            isReadable: false,
            items: [],
            waypointCount: 0,
            trackCount: 0,
            totalPoints: 0,
            totalSteps: 0,
            totalMeters: 0,
            rootGroupsCount: 0,
            rootExtensionsFingerprint: "",
            errorMessage: message
        )
    }
}

struct BackupRowDiffAnnotation: Equatable {
    let isAddedOrRemoved: Bool
    let reasons: [String]

    var badgeText: String {
        reasons.prefix(2).joined(separator: " · ")
    }
}

struct BackupDiffReport: Equatable {
    let isIdentical: Bool
    let rootMetadataDiffers: Bool
    let currentAnnotations: [String: BackupRowDiffAnnotation]
    let backupAnnotations: [String: BackupRowDiffAnnotation]
    let summaryReasons: [String]

    var totalDifferingRowCount: Int {
        max(currentAnnotations.count, backupAnnotations.count)
    }
}

enum BackupRecoveryError: Error, LocalizedError {
    case fileMissing
    case unreadableGPX

    var errorDescription: String? {
        switch self {
        case .fileMissing:
            return "The selected backup file is no longer available on disk."
        case .unreadableGPX:
            return "The selected backup could not be parsed as a valid GPX file. Recovery was aborted to protect your current data."
        }
    }
}

enum BackupBrowserService {
    private static let iCloudContainerIdentifier = "iCloud.com.DeltaCygniLabs.Life2Gpx"

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private static let filenameTimestampFormats: [DateFormatter] = {
        let patterns = [
            "yyyy-MM-dd-HH-mm-ss-SSS",
            "yyyy-MM-dd-HH-mm-ss"
        ]
        return patterns.map { pat in
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = pat
            return f
        }
    }()

    static func defaultDocumentsURL() -> URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    static func defaultICloudDocumentsURL() -> URL? {
        FileManager.default.url(forUbiquityContainerIdentifier: iCloudContainerIdentifier)?
            .appendingPathComponent("Documents")
    }

    // MARK: - Fast Lazy Discovery (Index Only vs Single-Day Load)

    /// Ultra-fast local index: reads ONLY `yyyy-MM-dd` directory names inside `Backups/Gpx` (and legacy `Backups/GPX`).
    /// Does NOT stat or read individual backup files, so opening Backup Browser is instantaneous.
    static func scanLocalBackupDayKeys(
        documentsURL: URL = defaultDocumentsURL(),
        calendar: Calendar = .autoupdatingCurrent
    ) -> [String] {
        let fm = FileManager.default
        var keys = Set<String>()
        for folderName in ["Gpx", "GPX"] {
            let root = documentsURL.appendingPathComponent("Backups/\(folderName)")
            guard let dirs = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles) else {
                continue
            }
            for dir in dirs {
                let isDir = (try? dir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                guard isDir else { continue }
                let name = dir.lastPathComponent
                if dateFromDayKey(name, calendar: calendar) != nil {
                    keys.insert(name)
                }
            }
        }
        return keys.sorted(by: >)
    }

    /// Lightweight iCloud day-key discovery: reads only directory/file names (zero per-file `stat()` calls)
    /// so it can run silently in the background without blocking initial UI display.
    static func scanICloudBackupDayKeys(
        iCloudDocumentsURL: URL? = defaultICloudDocumentsURL(),
        calendar: Calendar = .autoupdatingCurrent
    ) -> [String] {
        guard let iCloudDocs = iCloudDocumentsURL else { return [] }
        let fm = FileManager.default
        var keys = Set<String>()

        guard let deviceFolders = try? fm.contentsOfDirectory(at: iCloudDocs, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles) else {
            return []
        }

        for deviceFolder in deviceFolders {
            let isDir = (try? deviceFolder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            guard isDir else { continue }

            for folderName in ["Gpx", "GPX"] {
                let remoteBackupsRoot = deviceFolder.appendingPathComponent("Backups/\(folderName)")
                if let dateDirs = try? fm.contentsOfDirectory(atPath: remoteBackupsRoot.path) {
                    for name in dateDirs where dateFromDayKey(name, calendar: calendar) != nil {
                        keys.insert(name)
                    }
                }
            }

            let remoteGpxRoot = deviceFolder.appendingPathComponent("Gpx")
            if let yearNames = try? fm.contentsOfDirectory(atPath: remoteGpxRoot.path) {
                for yearName in yearNames where yearName.count == 4 && Int(yearName) != nil {
                    let yearURL = remoteGpxRoot.appendingPathComponent(yearName)
                    if let fileNames = try? fm.contentsOfDirectory(atPath: yearURL.path) {
                        for fileName in fileNames where fileName.lowercased().hasSuffix(".gpx") {
                            let stem = String(fileName.dropLast(4))
                            if dateFromDayKey(stem, calendar: calendar) != nil {
                                keys.insert(stem)
                            }
                        }
                    }
                }
            }
        }

        return keys.sorted(by: >)
    }

    /// Loads backup entries ONLY for a single day (`dayKey` = `"yyyy-MM-dd"`), touching only that day's folders.
    static func loadBackupEntries(
        forDayKey dayKey: String,
        includeICloud: Bool = true,
        documentsURL: URL = defaultDocumentsURL(),
        iCloudDocumentsURL: URL? = defaultICloudDocumentsURL(),
        currentDeviceID: String? = nil,
        calendar: Calendar = .autoupdatingCurrent
    ) -> [BackupEntry] {
        guard let dayDate = dateFromDayKey(dayKey, calendar: calendar) else { return [] }
        let fm = FileManager.default
        var entries: [BackupEntry] = []
        var seenPaths = Set<String>()

        func appendEntry(_ entry: BackupEntry) {
            guard !seenPaths.contains(entry.fileURL.path) else { return }
            seenPaths.insert(entry.fileURL.path)
            entries.append(entry)
        }

        // 1. Local backups for this day only
        for folderName in ["Gpx", "GPX"] {
            let dayDir = documentsURL.appendingPathComponent("Backups/\(folderName)/\(dayKey)")
            scanSingleBackupDateFolder(
                at: dayDir,
                dayKey: dayKey,
                isICloud: false,
                deviceLabel: nil,
                calendar: calendar,
                fileManager: fm,
                onEntry: appendEntry
            )
        }

        // 2. iCloud backups for this day only (direct O(1) path lookup per device)
        if includeICloud,
           let iCloudDocs = iCloudDocumentsURL,
           let deviceFolders = try? fm.contentsOfDirectory(at: iCloudDocs, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles) {
            let year = String(calendar.component(.year, from: dayDate))
            for deviceFolder in deviceFolders {
                let isDir = (try? deviceFolder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                guard isDir else { continue }
                let deviceName = deviceFolder.lastPathComponent
                let label: String? = (currentDeviceID != nil && deviceName == currentDeviceID)
                    ? nil
                    : String(deviceName.prefix(6))

                for folderName in ["Gpx", "GPX"] {
                    let remoteDayDir = deviceFolder.appendingPathComponent("Backups/\(folderName)/\(dayKey)")
                    scanSingleBackupDateFolder(
                        at: remoteDayDir,
                        dayKey: dayKey,
                        isICloud: true,
                        deviceLabel: label,
                        calendar: calendar,
                        fileManager: fm,
                        onEntry: appendEntry
                    )
                }

                let remoteGpxFile = deviceFolder.appendingPathComponent("Gpx/\(year)/\(dayKey).gpx")
                if fm.fileExists(atPath: remoteGpxFile.path) {
                    let (createdAt, size) = fileMetadata(for: remoteGpxFile, fileManager: fm)
                    appendEntry(
                        BackupEntry(
                            id: remoteGpxFile.path,
                            dayKey: dayKey,
                            fileURL: remoteGpxFile,
                            fileName: remoteGpxFile.lastPathComponent,
                            source: .iCloudCurrent,
                            deviceLabel: label,
                            createdAt: createdAt,
                            fileSizeBytes: size,
                            isOriginal: false
                        )
                    )
                }
            }
        }

        return entries.sorted { lhs, rhs in
            if lhs.source.isLocal != rhs.source.isLocal {
                return lhs.source.isLocal
            }
            if lhs.isOriginal != rhs.isOriginal {
                return !lhs.isOriginal
            }
            if lhs.createdAt != rhs.createdAt {
                return lhs.createdAt > rhs.createdAt
            }
            return lhs.fileName > rhs.fileName
        }
    }

    static func dateForDayKey(_ dayKey: String, calendar: Calendar = .autoupdatingCurrent) -> Date? {
        dateFromDayKey(dayKey, calendar: calendar)
    }

    // MARK: - Full Scan (Legacy / Testing)

    /// Scans local `Backups/Gpx` (and legacy `Backups/GPX`) plus optional iCloud backup folders,
    /// returning days with at least one backup sorted newest first.
    static func scanBackupDays(
        documentsURL: URL = defaultDocumentsURL(),
        iCloudDocumentsURL: URL? = defaultICloudDocumentsURL(),
        currentDeviceID: String? = nil,
        calendar: Calendar = .autoupdatingCurrent
    ) -> [BackupDayGroup] {
        let fm = FileManager.default
        var entriesByDay: [String: [BackupEntry]] = [:]
        var seenPaths = Set<String>()

        func appendEntry(_ entry: BackupEntry) {
            guard !seenPaths.contains(entry.fileURL.path) else { return }
            seenPaths.insert(entry.fileURL.path)
            entriesByDay[entry.dayKey, default: []].append(entry)
        }

        // 1. Scan Local Backups (Backups/Gpx/<yyyy-MM-dd>/*.gpx and legacy Backups/GPX/)
        for folderName in ["Gpx", "GPX"] {
            let localBackupsRoot = documentsURL.appendingPathComponent("Backups/\(folderName)")
            scanBackupDateFolders(
                at: localBackupsRoot,
                isICloud: false,
                deviceLabel: nil,
                calendar: calendar,
                fileManager: fm,
                onEntry: appendEntry
            )
        }

        // 2. Scan iCloud Drive device folders (if iCloud container is available)
        if let iCloudDocs = iCloudDocumentsURL,
           let deviceFolders = try? fm.contentsOfDirectory(at: iCloudDocs, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) {
            for deviceFolder in deviceFolders {
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: deviceFolder.path, isDirectory: &isDir), isDir.boolValue else { continue }
                let deviceName = deviceFolder.lastPathComponent
                let label: String? = (currentDeviceID != nil && deviceName == currentDeviceID)
                    ? nil
                    : String(deviceName.prefix(6))

                // 2a. iCloud Backups/Gpx/<yyyy-MM-dd>/*.gpx
                for folderName in ["Gpx", "GPX"] {
                    let remoteBackupsRoot = deviceFolder.appendingPathComponent("Backups/\(folderName)")
                    scanBackupDateFolders(
                        at: remoteBackupsRoot,
                        isICloud: true,
                        deviceLabel: label,
                        calendar: calendar,
                        fileManager: fm,
                        onEntry: appendEntry
                    )
                }

                // 2b. iCloud Gpx/<YYYY>/<yyyy-MM-dd>.gpx (latest synced copy per day)
                let remoteGpxRoot = deviceFolder.appendingPathComponent("Gpx")
                if let yearFolders = try? fm.contentsOfDirectory(at: remoteGpxRoot, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) {
                    for yearFolder in yearFolders {
                        var isYearDir: ObjCBool = false
                        guard fm.fileExists(atPath: yearFolder.path, isDirectory: &isYearDir), isYearDir.boolValue else { continue }
                        let yearName = yearFolder.lastPathComponent
                        guard yearName.count == 4, Int(yearName) != nil else { continue }

                        if let files = try? fm.contentsOfDirectory(at: yearFolder, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey, .creationDateKey], options: .skipsHiddenFiles) {
                            for file in files where file.pathExtension.lowercased() == "gpx" {
                                let dayKey = file.deletingPathExtension().lastPathComponent
                                guard dateFromDayKey(dayKey, calendar: calendar) != nil else { continue }
                                let (createdAt, size) = fileMetadata(for: file, fileManager: fm)
                                appendEntry(
                                    BackupEntry(
                                        id: file.path,
                                        dayKey: dayKey,
                                        fileURL: file,
                                        fileName: file.lastPathComponent,
                                        source: .iCloudCurrent,
                                        deviceLabel: label,
                                        createdAt: createdAt,
                                        fileSizeBytes: size,
                                        isOriginal: false
                                    )
                                )
                            }
                        }
                    }
                }
            }
        }

        var groups: [BackupDayGroup] = []
        groups.reserveCapacity(entriesByDay.count)

        for (dayKey, rawEntries) in entriesByDay {
            guard let dayDate = dateFromDayKey(dayKey, calendar: calendar) else { continue }
            let sortedEntries = rawEntries.sorted { lhs, rhs in
                if lhs.source.isLocal != rhs.source.isLocal {
                    return lhs.source.isLocal
                }
                if lhs.isOriginal != rhs.isOriginal {
                    return !lhs.isOriginal
                }
                if lhs.createdAt != rhs.createdAt {
                    return lhs.createdAt > rhs.createdAt
                }
                return lhs.fileName > rhs.fileName
            }

            let hasCurrent = currentLocalFileURL(forDayKey: dayKey, date: dayDate, documentsURL: documentsURL, calendar: calendar) != nil
            groups.append(
                BackupDayGroup(
                    id: dayKey,
                    date: dayDate,
                    entries: sortedEntries,
                    hasCurrentLocalFile: hasCurrent
                )
            )
        }

        groups.sort { $0.date > $1.date }
        return groups
    }

    static func currentLocalFileURL(
        forDayKey dayKey: String,
        date: Date,
        documentsURL: URL = defaultDocumentsURL(),
        calendar: Calendar = .autoupdatingCurrent
    ) -> URL? {
        let fm = FileManager.default
        let year = String(calendar.component(.year, from: date))
        let canonical = documentsURL.appendingPathComponent("Gpx/\(year)/\(dayKey).gpx")
        if fm.fileExists(atPath: canonical.path) {
            return canonical
        }
        let legacy = documentsURL.appendingPathComponent("\(dayKey).gpx")
        if fm.fileExists(atPath: legacy.path) {
            return legacy
        }
        return nil
    }

    // MARK: - Full-Fidelity Timeline Summary & Diffing

    /// Parses a GPX file into a full-fidelity chronological summary (covering every GPX field,
    /// extension, trackpoint, and root-level `<TimelineGroups>` definition) for side-by-side comparison.
    static func loadTimelineSummary(
        from fileURL: URL?,
        forDate date: Date,
        places: [Place] = PlaceManager.shared.getAllPlaces(),
        trackTypes: [TrackType] = PreferencesManager.shared.trackTypes,
        calendar: Calendar = .autoupdatingCurrent
    ) -> BackupTimelineSummary {
        guard let fileURL, FileManager.default.fileExists(atPath: fileURL.path) else {
            return .missing()
        }

        if FileManager.default.isUbiquitousItem(at: fileURL) {
            try? FileManager.default.startDownloadingUbiquitousItem(at: fileURL)
        }

        guard let root = GPXParser(withURL: fileURL)?.parsedData() else {
            return .unreadable("Could not parse GPX file.")
        }

        return buildSummary(
            waypoints: root.waypoints,
            tracks: GPXUtils.pruneEmptySegmentsAndTracks(root.tracks),
            rootExtensions: root.extensions,
            forDate: date,
            places: places,
            trackTypes: trackTypes,
            calendar: calendar
        )
    }

    static func buildSummary(
        waypoints: [GPXWaypoint],
        tracks: [GPXTrack],
        rootExtensions: GPXExtensions? = nil,
        forDate date: Date,
        places: [Place],
        trackTypes: [TrackType],
        calendar: Calendar = .autoupdatingCurrent
    ) -> BackupTimelineSummary {
        var placeById: [String: Place] = [:]
        for place in places {
            placeById[place.placeId] = place
            for prev in place.previousIds ?? [] {
                if let prev, !prev.isEmpty, placeById[prev] == nil {
                    placeById[prev] = place
                }
            }
        }

        var trackTypeById: [String: TrackType] = [:]
        for tt in trackTypes {
            trackTypeById[tt.id.lowercased()] = tt
        }

        let rootGroups = GPXUtils.parseRootGroups(from: rootExtensions)
        let rootExtFP = canonicalRootExtensionsString(rootExtensions)

        struct RawEntry {
            let isWaypoint: Bool
            let startDate: Date?
            var endDate: Date?
            let title: String
            let icon: String?
            let colorHex: String?
            let meters: Int
            let steps: Int
            let pointCount: Int
            let timeZone: TimeZone
            let groupId: String?
            let groupName: String?
            let groupIcon: String?
            let anchorKey: String
            let identityFP: String
            let timeFP: String
            let geometryFP: String
            let groupFP: String
            let extensionsFP: String
            let tpExtensionsFP: String
        }

        var rawEntries: [RawEntry] = []
        rawEntries.reserveCapacity(waypoints.count + tracks.count)

        var totalPoints = 0
        var totalSteps = 0
        var totalMeters = 0

        let excludedGeneralExtKeys: Set<String> = [
            GPXExtensionKey.groupId.rawValue,
            GPXExtensionKey.groupName.rawValue,
            GPXExtensionKey.steps.rawValue
        ]

        for wp in waypoints {
            let steps = Int(wp.extensions?[GPXExtensionKey.steps.rawValue].text ?? "0") ?? 0
            totalSteps += steps
            totalPoints += 1

            let pid = wp.extensions?[GPXExtensionKey.placeId.rawValue].text?.trimmingCharacters(in: .whitespacesAndNewlines)
            let matchedPlace = (pid != nil && pid != "-1") ? placeById[pid!] : nil
            let rawName = (matchedPlace?.name ?? wp.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let title = rawName.isEmpty ? "Unknown Place" : rawName
            let icon = matchedPlace?.customIcon ?? wp.symbol

            let tzOffset = wp.extensions?[GPXExtensionKey.timezoneOffset.rawValue].text.flatMap(Int.init)
            let tz = tzOffset.flatMap(TimeZone.init(secondsFromGMT:)) ?? calendar.timeZone

            let itemGroup = GPXUtils.groupInfo(for: wp)
            let rootDef = itemGroup.flatMap { rootGroups[$0.id] }
            let resolvedGroupName = rootDef?.name ?? itemGroup?.name
            let resolvedGroupIcon = rootDef?.icon
            let groupFP = "\(itemGroup?.id ?? "")|\(resolvedGroupName ?? "")|\(resolvedGroupIcon ?? "")"

            let identityFP = [
                wp.name ?? "",
                wp.symbol ?? "",
                wp.type ?? "",
                wp.comment ?? "",
                wp.desc ?? "",
                wp.source ?? "",
                wp.fix?.rawValue ?? "",
                wp.satellites.map(String.init) ?? ""
            ].joined(separator: "|")

            let timeSec = wp.time.map { String(Int(round($0.timeIntervalSince1970))) } ?? "nil"
            let geomFP = "\(formatCoord(wp.latitude)),\(formatCoord(wp.longitude)),\(formatEle(wp.elevation))"
            let extFP = canonicalFlatExtensionsString(wp.extensions, excluding: excludedGeneralExtKeys)
            let anchorSec = wp.time.map { Int(round($0.timeIntervalSince1970)) } ?? -1
            let anchorKey = "W|\(anchorSec)"

            rawEntries.append(
                RawEntry(
                    isWaypoint: true,
                    startDate: wp.time,
                    endDate: wp.time,
                    title: title,
                    icon: icon,
                    colorHex: nil,
                    meters: 0,
                    steps: steps,
                    pointCount: 1,
                    timeZone: tz,
                    groupId: itemGroup?.id,
                    groupName: resolvedGroupName,
                    groupIcon: resolvedGroupIcon,
                    anchorKey: anchorKey,
                    identityFP: identityFP,
                    timeFP: timeSec,
                    geometryFP: geomFP,
                    groupFP: groupFP,
                    extensionsFP: extFP,
                    tpExtensionsFP: ""
                )
            )
        }

        for track in tracks {
            let allPoints = track.segments.flatMap(\.points)
            guard !allPoints.isEmpty else { continue }

            var metersDouble: Double = 0
            var steps = 0
            var geomParts: [String] = []
            var tpExtParts: [String] = []
            geomParts.reserveCapacity(allPoints.count)

            for (segIdx, seg) in track.segments.enumerated() {
                geomParts.append("S\(segIdx)")
                for idx in seg.points.indices {
                    let pt = seg.points[idx]
                    if idx < seg.points.count - 1 {
                        metersDouble += calculateDistance(from: pt, to: seg.points[idx + 1])
                    }
                    let ptSteps = Int(pt.extensions?[GPXExtensionKey.steps.rawValue].text ?? "0") ?? 0
                    steps += ptSteps
                    let tStr = pt.time.map { String(Int(round($0.timeIntervalSince1970))) } ?? "n"
                    geomParts.append("\(tStr):\(formatCoord(pt.latitude)),\(formatCoord(pt.longitude)),\(formatEle(pt.elevation))")
                    let ptExt = canonicalFlatExtensionsString(pt.extensions, excluding: excludedGeneralExtKeys)
                    if !ptExt.isEmpty {
                        tpExtParts.append("\(segIdx).\(idx):\(ptExt)")
                    }
                }
            }
            let meters = Int(round(metersDouble))
            totalMeters += meters
            totalSteps += steps
            totalPoints += allPoints.count

            let times = allPoints.compactMap(\.time)
            let start = times.min()
            let end = times.max() ?? start

            let rawType = track.type?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let normType = rawType.lowercased()
            let meta = trackTypeById[normType]
            let title: String
            if let meta {
                title = meta.name
            } else if !rawType.isEmpty && normType != "unknown" {
                title = rawType.replacingOccurrences(of: "_", with: " ").capitalized
            } else {
                title = "Unknown"
            }

            let tzOffset = allPoints.first?.extensions?[GPXExtensionKey.timezoneOffset.rawValue].text.flatMap(Int.init)
            let tz = tzOffset.flatMap(TimeZone.init(secondsFromGMT:)) ?? calendar.timeZone

            let itemGroup = GPXUtils.groupInfo(for: track)
            let rootDef = itemGroup.flatMap { rootGroups[$0.id] }
            let resolvedGroupName = rootDef?.name ?? itemGroup?.name
            let resolvedGroupIcon = rootDef?.icon
            let groupFP = "\(itemGroup?.id ?? "")|\(resolvedGroupName ?? "")|\(resolvedGroupIcon ?? "")"

            let identityFP = [
                rawType,
                track.name ?? "",
                track.comment ?? "",
                track.desc ?? "",
                track.source ?? "",
                track.number.map(String.init) ?? ""
            ].joined(separator: "|")

            let startSec = start.map { Int(round($0.timeIntervalSince1970)) } ?? -1
            let endSec = end.map { Int(round($0.timeIntervalSince1970)) } ?? -1
            let timeFP = "\(startSec)-\(endSec)"
            let extFP = canonicalFlatExtensionsString(track.extensions, excluding: excludedGeneralExtKeys)
            let anchorKey = "T|\(startSec)"

            rawEntries.append(
                RawEntry(
                    isWaypoint: false,
                    startDate: start,
                    endDate: end,
                    title: title,
                    icon: meta?.icon ?? "arrow.down",
                    colorHex: meta?.colorHex ?? "#AF52DE",
                    meters: meters,
                    steps: steps,
                    pointCount: allPoints.count,
                    timeZone: tz,
                    groupId: itemGroup?.id,
                    groupName: resolvedGroupName,
                    groupIcon: resolvedGroupIcon,
                    anchorKey: anchorKey,
                    identityFP: identityFP,
                    timeFP: timeFP,
                    geometryFP: geomParts.joined(separator: ";"),
                    groupFP: groupFP,
                    extensionsFP: extFP,
                    tpExtensionsFP: tpExtParts.joined(separator: ";")
                )
            )
        }

        rawEntries.sort { ($0.startDate ?? Date.distantPast) < ($1.startDate ?? Date.distantPast) }

        for i in rawEntries.indices where rawEntries[i].isWaypoint {
            if i + 1 < rawEntries.count, let nextStart = rawEntries[i + 1].startDate {
                rawEntries[i].endDate = nextStart
            } else {
                rawEntries[i].endDate = adjustDateToEndOfDayIfNeeded(date: Date(), comparedToDate: date)
            }
        }

        let rows: [BackupTimelineRowItem] = rawEntries.enumerated().map { idx, entry in
            let timeText = entry.startDate.map { formatDateToHoursMinutes($0, timeZone: entry.timeZone) } ?? "--:--"
            let durationText: String
            if let start = entry.startDate, let end = entry.endDate {
                durationText = calculateDuration(from: start, to: end)
            } else {
                durationText = ""
            }

            let fullFP = [
                entry.isWaypoint ? "W" : "T",
                entry.identityFP,
                entry.timeFP,
                entry.geometryFP,
                String(entry.steps),
                entry.groupFP,
                entry.extensionsFP,
                entry.tpExtensionsFP
            ].joined(separator: "\u{1F}")

            return BackupTimelineRowItem(
                id: "\(idx)-\(entry.anchorKey)-\(entry.pointCount)",
                isWaypoint: entry.isWaypoint,
                startDate: entry.startDate,
                endDate: entry.endDate,
                timeText: timeText,
                durationText: durationText,
                title: entry.title,
                icon: entry.icon,
                colorHex: entry.colorHex,
                meters: entry.meters,
                steps: entry.steps,
                pointCount: entry.pointCount,
                groupId: entry.groupId,
                groupName: entry.groupName,
                groupIcon: entry.groupIcon,
                anchorKey: entry.anchorKey,
                fullFingerprint: fullFP,
                identityFieldsFingerprint: entry.identityFP,
                timeFingerprint: entry.timeFP,
                geometryFingerprint: entry.geometryFP,
                groupFingerprint: entry.groupFP,
                extensionsFingerprint: entry.extensionsFP,
                trackpointsExtensionsFingerprint: entry.tpExtensionsFP
            )
        }

        return BackupTimelineSummary(
            exists: true,
            isReadable: true,
            items: rows,
            waypointCount: waypoints.count,
            trackCount: tracks.count,
            totalPoints: totalPoints,
            totalSteps: totalSteps,
            totalMeters: totalMeters,
            rootGroupsCount: rootGroups.count,
            rootExtensionsFingerprint: rootExtFP,
            errorMessage: nil
        )
    }

    /// Compares Current vs Backup across ALL GPX fields, coordinates, trackpoints, item extensions,
    /// and root `<extensions>` (including `<TimelineGroups>` name & icon), returning exact per-row diff reasons.
    static func compare(
        current: BackupTimelineSummary,
        backup: BackupTimelineSummary
    ) -> BackupDiffReport {
        guard current.exists && backup.exists && current.isReadable && backup.isReadable else {
            let curAnn = Dictionary(uniqueKeysWithValues: current.items.map {
                ($0.id, BackupRowDiffAnnotation(isAddedOrRemoved: true, reasons: ["Only in Current"]))
            })
            let bkpAnn = Dictionary(uniqueKeysWithValues: backup.items.map {
                ($0.id, BackupRowDiffAnnotation(isAddedOrRemoved: true, reasons: ["Only in Backup"]))
            })
            let identical = (!current.exists && !backup.exists)
            return BackupDiffReport(
                isIdentical: identical,
                rootMetadataDiffers: false,
                currentAnnotations: curAnn,
                backupAnnotations: bkpAnn,
                summaryReasons: identical ? [] : ["Missing file"]
            )
        }

        let rootDiffers = current.rootExtensionsFingerprint != backup.rootExtensionsFingerprint

        // Pass 1: exact fullFingerprint matching (100% identical items including all extensions & group metadata)
        var unmatchedCurrent = Set<Int>(current.items.indices)
        var unmatchedBackup = Set<Int>(backup.items.indices)

        var backupIndicesByFullFP: [String: [Int]] = [:]
        for (idx, item) in backup.items.enumerated() {
            backupIndicesByFullFP[item.fullFingerprint, default: []].append(idx)
        }

        for curIdx in current.items.indices {
            let fp = current.items[curIdx].fullFingerprint
            if var list = backupIndicesByFullFP[fp], !list.isEmpty {
                let bkpIdx = list.removeFirst()
                backupIndicesByFullFP[fp] = list
                unmatchedCurrent.remove(curIdx)
                unmatchedBackup.remove(bkpIdx)
            }
        }

        var currentAnnotations: [String: BackupRowDiffAnnotation] = [:]
        var backupAnnotations: [String: BackupRowDiffAnnotation] = [:]
        var allSummaryReasons: [String] = []

        func recordSummaryReason(_ r: String) {
            if !allSummaryReasons.contains(r) {
                allSummaryReasons.append(r)
            }
        }

        // Pass 2: pair modified items by anchorKey (exact start timestamp + type), or within 120s of same type
        var remainingBackup = Array(unmatchedBackup).sorted()
        for curIdx in unmatchedCurrent.sorted() {
            let curItem = current.items[curIdx]
            var matchedBkpPos: Int? = remainingBackup.firstIndex { bIdx in
                backup.items[bIdx].anchorKey == curItem.anchorKey
            }
            if matchedBkpPos == nil, let curStart = curItem.startDate {
                matchedBkpPos = remainingBackup.firstIndex { bIdx in
                    let b = backup.items[bIdx]
                    guard b.isWaypoint == curItem.isWaypoint, let bStart = b.startDate else { return false }
                    return abs(bStart.timeIntervalSince(curStart)) <= 120.0
                }
            }

            if let pos = matchedBkpPos {
                let bkpIdx = remainingBackup.remove(at: pos)
                let bkpItem = backup.items[bkpIdx]
                let reasons = diffReasons(between: curItem, and: bkpItem)
                for r in reasons { recordSummaryReason(r) }
                let ann = BackupRowDiffAnnotation(isAddedOrRemoved: false, reasons: reasons)
                currentAnnotations[curItem.id] = ann
                backupAnnotations[bkpItem.id] = ann
            } else {
                recordSummaryReason("Items added/removed")
                currentAnnotations[curItem.id] = BackupRowDiffAnnotation(isAddedOrRemoved: true, reasons: ["Only in Current"])
            }
        }

        for bkpIdx in remainingBackup {
            let bkpItem = backup.items[bkpIdx]
            recordSummaryReason("Items added/removed")
            backupAnnotations[bkpItem.id] = BackupRowDiffAnnotation(isAddedOrRemoved: true, reasons: ["Only in Backup"])
        }

        if rootDiffers && allSummaryReasons.isEmpty {
            recordSummaryReason("GPX Metadata")
        }

        let isIdentical = currentAnnotations.isEmpty && backupAnnotations.isEmpty && !rootDiffers
        return BackupDiffReport(
            isIdentical: isIdentical,
            rootMetadataDiffers: rootDiffers,
            currentAnnotations: currentAnnotations,
            backupAnnotations: backupAnnotations,
            summaryReasons: allSummaryReasons
        )
    }

    private static func diffReasons(
        between current: BackupTimelineRowItem,
        and backup: BackupTimelineRowItem
    ) -> [String] {
        var reasons: [String] = []
        if current.groupFingerprint != backup.groupFingerprint {
            reasons.append("Group")
        }
        if current.identityFieldsFingerprint != backup.identityFieldsFingerprint {
            reasons.append(current.isWaypoint ? "Place/Details" : "Track Type")
        }
        if current.steps != backup.steps {
            reasons.append("Steps")
        }
        if current.pointCount != backup.pointCount {
            reasons.append("Points")
        } else if current.geometryFingerprint != backup.geometryFingerprint {
            reasons.append("Coords")
        }
        if current.timeFingerprint != backup.timeFingerprint {
            reasons.append("Time")
        }
        if current.extensionsFingerprint != backup.extensionsFingerprint ||
            current.trackpointsExtensionsFingerprint != backup.trackpointsExtensionsFingerprint {
            reasons.append("Extensions")
        }
        if reasons.isEmpty {
            reasons.append("Modified")
        }
        return reasons
    }

    // MARK: - Recovery & Deletion

    /// Validates the backup GPX file and recovers it safely via `GPXManager.replaceDayFileAtomically`
    /// (which captures a pre-recovery safety backup of the current file first).
    static func recoverBackup(
        _ entry: BackupEntry,
        forDate date: Date,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        DispatchQueue.global(qos: .userInitiated).async {
            guard FileManager.default.fileExists(atPath: entry.fileURL.path) else {
                DispatchQueue.main.async { completion(.failure(BackupRecoveryError.fileMissing)) }
                return
            }

            guard GPXParser(withURL: entry.fileURL)?.parsedData() != nil,
                  let rawData = try? Data(contentsOf: entry.fileURL),
                  !rawData.isEmpty else {
                DispatchQueue.main.async { completion(.failure(BackupRecoveryError.unreadableGPX)) }
                return
            }

            GPXManager.shared.replaceDayFileAtomically(
                forDate: date,
                withRawGPXData: rawData,
                createSafetyBackup: true
            ) { result in
                switch result {
                case .success:
                    Task { @MainActor in
                        TimelineDataStore.shared.invalidate(for: date)
                        NotificationCenter.default.post(name: .gpxDataDidChange, object: nil)
                        completion(.success(()))
                    }
                case .failure(let error):
                    completion(.failure(error))
                }
            }
        }
    }

    /// Deletes a local backup snapshot (never touches iCloud or current GPX files).
    static func deleteLocalBackup(_ entry: BackupEntry) throws {
        guard entry.source.isLocal else { return }
        let fm = FileManager.default
        if fm.fileExists(atPath: entry.fileURL.path) {
            try fm.removeItem(at: entry.fileURL)
        }
        let parentDir = entry.fileURL.deletingLastPathComponent()
        if let remaining = try? fm.contentsOfDirectory(atPath: parentDir.path), remaining.isEmpty {
            try? fm.removeItem(at: parentDir)
        }
    }

    // MARK: - Helpers

    private static func formatCoord(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "n" }
        return String(format: "%.6f", value)
    }

    private static func formatEle(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "n" }
        return String(format: "%.1f", value)
    }

    private static func canonicalFlatExtensionsString(
        _ extensions: GPXExtensions?,
        excluding excludedKeys: Set<String>
    ) -> String {
        guard let extensions, !extensions.children.isEmpty else { return "" }
        let pairs: [(String, String)] = extensions.children.compactMap { child in
            let k = child.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !k.isEmpty, !excludedKeys.contains(k) else { return nil }
            let val = canonicalExtensionElementString(child)
            return (k, val)
        }
        .sorted { $0.0 < $1.0 }
        return pairs.map { "\($0.0)=\($0.1)" }.joined(separator: "&")
    }

    private static func canonicalRootExtensionsString(_ extensions: GPXExtensions?) -> String {
        guard let extensions, !extensions.children.isEmpty else { return "" }
        return extensions.children
            .map { canonicalExtensionElementString($0) }
            .sorted()
            .joined(separator: "|")
    }

    private static func canonicalExtensionElementString(_ elem: GPXExtensionsElement) -> String {
        let name = elem.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = elem.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let attrs = elem.attributes.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ",")
        let kids = elem.children.map { canonicalExtensionElementString($0) }.sorted().joined(separator: ";")
        return "\(name)[\(attrs)](\(text)){\(kids)}"
    }

    private static func scanSingleBackupDateFolder(
        at dateFolder: URL,
        dayKey: String,
        isICloud: Bool,
        deviceLabel: String?,
        calendar: Calendar,
        fileManager fm: FileManager,
        onEntry: (BackupEntry) -> Void
    ) {
        guard let files = try? fm.contentsOfDirectory(
            at: dateFolder,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey, .creationDateKey],
            options: .skipsHiddenFiles
        ) else {
            return
        }

        for file in files where file.pathExtension.lowercased() == "gpx" {
            let fileName = file.lastPathComponent
            let lower = fileName.lowercased()
            let isOriginal = lower == "original.gpx" || lower == "\(dayKey)-original.gpx"
            let (fsDate, size) = fileMetadata(for: file, fileManager: fm)
            let parsedDate = parseTimestampFromBackupFilename(fileName, dayKey: dayKey, calendar: calendar) ?? fsDate

            let source: BackupSource
            if isICloud {
                source = .iCloudSnapshot
            } else {
                source = isOriginal ? .localOriginal : .localSnapshot
            }

            onEntry(
                BackupEntry(
                    id: file.path,
                    dayKey: dayKey,
                    fileURL: file,
                    fileName: fileName,
                    source: source,
                    deviceLabel: deviceLabel,
                    createdAt: parsedDate,
                    fileSizeBytes: size,
                    isOriginal: isOriginal
                )
            )
        }
    }

    private static func scanBackupDateFolders(
        at backupsRoot: URL,
        isICloud: Bool,
        deviceLabel: String?,
        calendar: Calendar,
        fileManager fm: FileManager,
        onEntry: (BackupEntry) -> Void
    ) {
        guard let dateFolders = try? fm.contentsOfDirectory(at: backupsRoot, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) else {
            return
        }

        for dateFolder in dateFolders {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: dateFolder.path, isDirectory: &isDir), isDir.boolValue else { continue }
            let dayKey = dateFolder.lastPathComponent
            guard dateFromDayKey(dayKey, calendar: calendar) != nil else { continue }
            scanSingleBackupDateFolder(
                at: dateFolder,
                dayKey: dayKey,
                isICloud: isICloud,
                deviceLabel: deviceLabel,
                calendar: calendar,
                fileManager: fm,
                onEntry: onEntry
            )
        }
    }

    static func parseTimestampFromBackupFilename(
        _ fileName: String,
        dayKey: String,
        calendar: Calendar = .autoupdatingCurrent
    ) -> Date? {
        let stem = (fileName as NSString).deletingPathExtension
        let prefix = "\(dayKey)-"
        guard stem.hasPrefix(prefix) else { return nil }
        var remainder = String(stem.dropFirst(prefix.count))
        if remainder.lowercased() == "original" {
            return nil
        }
        let parts = remainder.split(separator: "-")
        if parts.count == 8 {
            remainder = parts.prefix(7).joined(separator: "-")
        } else if parts.count == 7 && parts[6].count <= 2 {
            remainder = parts.prefix(6).joined(separator: "-")
        }
        for formatter in filenameTimestampFormats {
            formatter.timeZone = calendar.timeZone
            if let date = formatter.date(from: remainder) {
                return date
            }
        }
        return nil
    }

    private static func dateFromDayKey(_ dayKey: String, calendar: Calendar) -> Date? {
        dayFormatter.timeZone = calendar.timeZone
        return dayFormatter.date(from: dayKey)
    }

    private static func fileMetadata(for url: URL, fileManager fm: FileManager) -> (Date, Int64) {
        guard let attrs = try? fm.attributesOfItem(atPath: url.path) else {
            return (Date.distantPast, 0)
        }
        let date = (attrs[.modificationDate] as? Date) ?? (attrs[.creationDate] as? Date) ?? Date.distantPast
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        return (date, size)
    }
}
