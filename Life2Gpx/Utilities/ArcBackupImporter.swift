import Foundation
import CoreLocation
import CoreGPX
import Darwin

// MARK: - Public Configuration & Models

enum ArcExistingDayPolicy: String, CaseIterable, Identifiable, Sendable {
    case skipExisting = "Skip Existing (Safest)"
    case mergeNonOverlapping = "Fill Missing Gaps Only"
    case replaceWithBackup = "Replace (Backup First)"

    var id: String { rawValue }

    var summaryDescription: String {
        switch self {
        case .skipExisting:
            return "Any day that already has a Life2Gpx GPX file is left completely untouched. Only missing days are imported."
        case .mergeNonOverlapping:
            return "Creates a local backup first, preserves every existing visit and track, and only inserts Arc items that fall outside existing recorded times."
        case .replaceWithBackup:
            return "Creates a local backup of each existing GPX file first, then replaces it with the reconstructed Arc timeline."
        }
    }
}

struct ArcImportOptions: Sendable {
    var importPlaces: Bool = true
    var importTimeline: Bool = true
    var existingDayPolicy: ArcExistingDayPolicy = .skipExisting
    var useDateRangeFilter: Bool = false
    var startDate: Date = Calendar.current.date(byAdding: .year, value: -15, to: Date()) ?? Date.distantPast
    var endDate: Date = Date()
    var applyLife2GpxRules: Bool = true
    var downsampleIntervalSeconds: Int = 20
    var placeImportOptions: ImportOptions = ImportOptions(
        ignoreDuplicates: false,
        addIdToExisting: true,
        radiusHandling: .smaller,
        overwriteExistingMetadata: false,
        mergeMetadata: true,
        duplicateDistanceThreshold: 20
    )
    /// Default `false`: after a successful full import from `Documents/Import/Arc`, imported backup folders
    /// are moved in O(1) to `Documents/Import/Done/<timestamp>/`. External folders picked via Files are NEVER moved.
    var keepSourceFilesAfterImport: Bool = false
    /// When true, executes the full pipeline in memory without writing places.json, GPX files, or moving files.
    var isDryRun: Bool = false
}

struct ArcBackupScanResult: Sendable {
    let rootURL: URL
    let isExternalFolder: Bool
    let placeDirectory: URL?
    let timelineItemDirectory: URL?
    let locomotionSampleDirectory: URL?
    let placeFileCount: Int
    let timelineItemFileCount: Int
    let rawSampleFileCount: Int
    let uniqueWeekCount: Int
    let weekFilesByISOWeek: [String: [URL]]
    let earliestDate: Date?
    let latestDate: Date?
    let existingGpxDayCount: Int
    let overlappingDayCount: Int

    var hasPlaces: Bool { placeFileCount > 0 }
    var hasTimeline: Bool { uniqueWeekCount > 0 || timelineItemFileCount > 0 }
    var isEmpty: Bool { !hasPlaces && !hasTimeline }
}

struct ArcDryRunItemPreview: Identifiable, Sendable {
    let id = UUID()
    let localTimeString: String
    let isVisit: Bool
    let label: String
    let pointCount: Int
    let steps: Int
}

struct ArcDryRunDayPreview: Identifiable, Sendable {
    let id: String // YYYY-MM-DD
    let dateString: String
    let action: String // "Would Create", "Would Skip", "Would Merge", "Would Replace"
    let wasCorruptRepaired: Bool
    let rawArcItemCount: Int
    let visitCount: Int
    let trackCount: Int
    let roundTripsAbsorbed: Int
    let items: [ArcDryRunItemPreview]
}

struct ArcImportProgress: Sendable {
    var phaseTitle: String
    var detail: String
    var fractionCompleted: Double
    var placesAdded: Int = 0
    var placesMerged: Int = 0
    var placesDuplicates: Int = 0
    var daysCreated: Int = 0
    var daysSkippedExisting: Int = 0
    var daysMerged: Int = 0
    var daysReplaced: Int = 0
    var corruptDaysRepaired: Int = 0
    var roundTripsAbsorbed: Int = 0
    var totalVisitsImported: Int = 0
    var totalTracksImported: Int = 0
}

struct ArcImportReport: Sendable {
    let isDryRun: Bool
    let wasCanceled: Bool
    let placesAdded: Int
    let placesMerged: Int
    let placesDuplicates: Int
    let daysCreated: Int
    let daysSkippedExisting: Int
    let daysMerged: Int
    let daysReplaced: Int
    let daysEmptySkipped: Int
    let totalVisitsImported: Int
    let totalTracksImported: Int
    let unknownTracksCount: Int
    let corruptDaysRepaired: [String]
    let roundTripsAbsorbed: Int
    let dayPreviews: [ArcDryRunDayPreview]
    let errors: [ImportFileError]
    let timingReport: [TimerEntry]
    let startedAt: Date
    let endedAt: Date
}

// MARK: - Storage Abstraction (allows isolated temp-dir testing)

protocol ArcImportStorage: Sendable {
    func loadAllPlaces() -> [Place]
    func savePlaces(added: [Place], edited: [(original: Place, edited: Place)]) throws
    func existingGpxDateStrings() -> Set<String>
    func loadGpx(dateString: String) -> ([GPXWaypoint], [GPXTrack])
    func saveGpx(waypoints: [GPXWaypoint], tracks: [GPXTrack], dateString: String, createBackup: Bool) -> Bool
}

struct DefaultArcImportStorage: ArcImportStorage {
    func loadAllPlaces() -> [Place] {
        PlaceManager.shared.reloadPlaces()
        return PlaceManager.shared.getAllPlaces()
    }

    func savePlaces(added: [Place], edited: [(original: Place, edited: Place)]) throws {
        guard !added.isEmpty || !edited.isEmpty else { return }
        let fileManager = FileManager.default
        let documentsUrl = fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let placesUrl = documentsUrl.appendingPathComponent("Places/places.json")
        if fileManager.fileExists(atPath: placesUrl.path) {
            LocalBackupManager.shared.backupFileBeforeEdit(
                originalFileURL: placesUrl,
                date: Date(),
                backupType: "Places"
            )
        }

        var itemErrors: [String] = []
        var appliedAny = false

        // Add new places first so any follow-up edit targeting a newly added place finds it.
        for place in added {
            do {
                try PlaceManager.shared.addPlace(place, batch: true)
                appliedAny = true
            } catch {
                itemErrors.append("Add '\(place.name)' (\(place.placeId)): \(error.localizedDescription)")
            }
        }

        // Collapse multiple edits for the same placeId to its final state while preserving the original reference.
        var orderedEditIds: [String] = []
        var collapsedEdits: [String: (original: Place, edited: Place)] = [:]
        for pair in edited {
            if let existing = collapsedEdits[pair.original.placeId] {
                collapsedEdits[pair.original.placeId] = (original: existing.original, edited: pair.edited)
            } else {
                orderedEditIds.append(pair.original.placeId)
                collapsedEdits[pair.original.placeId] = pair
            }
        }

        for pid in orderedEditIds {
            guard let pair = collapsedEdits[pid] else { continue }
            do {
                try PlaceManager.shared.editPlace(original: pair.original, edited: pair.edited, batch: true)
                appliedAny = true
            } catch {
                itemErrors.append("Edit '\(pair.edited.name)' (\(pid)): \(error.localizedDescription)")
            }
        }

        if appliedAny {
            do {
                try PlaceManager.shared.finalizeBatchOperations()
            } catch {
                // Keep in-memory PlaceManager consistent with disk if writing places.json fails.
                PlaceManager.shared.reloadPlaces()
                throw error
            }
        }

        if !itemErrors.isEmpty {
            throw NSError(
                domain: "ArcBackupImporter",
                code: 10,
                userInfo: [NSLocalizedDescriptionKey: itemErrors.prefix(5).joined(separator: "; ")]
            )
        }
    }

    func existingGpxDateStrings() -> Set<String> {
        let fm = FileManager.default
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let gpxBase = docs.appendingPathComponent("Gpx")
        var dates = Set<String>()

        if let years = try? fm.contentsOfDirectory(at: gpxBase, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) {
            for yearDir in years {
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: yearDir.path, isDirectory: &isDir), isDir.boolValue else { continue }
                if let files = try? fm.contentsOfDirectory(at: yearDir, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) {
                    for f in files where f.pathExtension.lowercased() == "gpx" {
                        let stem = f.deletingPathExtension().lastPathComponent
                        if stem.count == 10 { dates.insert(stem) }
                    }
                }
            }
        }
        if let rootFiles = try? fm.contentsOfDirectory(at: docs, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) {
            for f in rootFiles where f.pathExtension.lowercased() == "gpx" {
                let stem = f.deletingPathExtension().lastPathComponent
                if stem.count == 10 { dates.insert(stem) }
            }
        }
        return dates
    }

    func loadGpx(dateString: String) -> ([GPXWaypoint], [GPXTrack]) {
        guard let date = ArcDateHelper.deviceLocalNoon(forDateString: dateString) else { return ([], []) }
        let fileURL = GPXManager.shared.resolvedFileURL(forDate: date)
        guard FileManager.default.fileExists(atPath: fileURL.path),
              let gpx = GPXParser(withURL: fileURL)?.parsedData() else {
            return ([], [])
        }
        return (gpx.waypoints, gpx.tracks)
    }

    func saveGpx(waypoints: [GPXWaypoint], tracks: [GPXTrack], dateString: String, createBackup: Bool) -> Bool {
        guard let date = ArcDateHelper.deviceLocalNoon(forDateString: dateString) else { return false }
        return GPXManager.shared.saveLocationData(waypoints, tracks: tracks, forDate: date, createBackup: createBackup)
    }
}

// MARK: - Fast Date & Geometry Helpers

enum ArcDateHelper {
    private static let fallbackISOWithFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let fallbackISO: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    private static let fallbackLock = NSLock()

    /// High-throughput ISO-8601 parser for millions of Arc timestamps (e.g. "2020-10-14T11:48:40Z" or ".123Z").
    static func parseISO8601(_ string: String?) -> Date? {
        guard let string, string.utf8.count >= 20 else { return nil }
        let bytes = Array(string.utf8)

        @inline(__always)
        func digit(_ idx: Int) -> Int? {
            let b = bytes[idx]
            guard b >= 48 && b <= 57 else { return nil }
            return Int(b - 48)
        }

        // Fast path: YYYY-MM-DDTHH:MM:SS(.frac)?Z
        if bytes[4] == 45 && bytes[7] == 45 && (bytes[10] == 84 || bytes[10] == 32)
            && bytes[13] == 58 && bytes[16] == 58,
           let y0 = digit(0), let y1 = digit(1), let y2 = digit(2), let y3 = digit(3),
           let m0 = digit(5), let m1 = digit(6),
           let d0 = digit(8), let d1 = digit(9),
           let h0 = digit(11), let h1 = digit(12),
           let n0 = digit(14), let n1 = digit(15),
           let s0 = digit(17), let s1 = digit(18) {

            let year = y0 * 1000 + y1 * 100 + y2 * 10 + y3
            let month = m0 * 10 + m1
            let day = d0 * 10 + d1
            let hour = h0 * 10 + h1
            let minute = n0 * 10 + n1
            let second = s0 * 10 + s1

            var idx = 19
            var fracSeconds = 0.0
            if idx < bytes.count && bytes[idx] == 46 { // '.'
                idx += 1
                var scale = 0.1
                while idx < bytes.count, let d = digit(idx) {
                    fracSeconds += Double(d) * scale
                    scale *= 0.1
                    idx += 1
                }
            }

            if idx == bytes.count - 1 && (bytes[idx] == 90 || bytes[idx] == 122) { // 'Z' or 'z'
                var t = tm()
                t.tm_year = Int32(year - 1900)
                t.tm_mon = Int32(month - 1)
                t.tm_mday = Int32(day)
                t.tm_hour = Int32(hour)
                t.tm_min = Int32(minute)
                t.tm_sec = Int32(second)
                let epoch = timegm(&t)
                return Date(timeIntervalSince1970: Double(epoch) + fracSeconds)
            }
        }

        // Fallback for timezone offsets (+HH:MM / -HH:MM)
        return fallbackLock.withLock {
            fallbackISOWithFractional.date(from: string) ?? fallbackISO.date(from: string)
        }
    }

    /// Formats a UTC Date shifted by `secondsFromGMT` into "YYYY-MM-DD".
    static func localDateString(for utcDate: Date, secondsFromGMT: Int) -> String {
        let shifted = Int64(floor(utcDate.timeIntervalSince1970)) + Int64(secondsFromGMT)
        var tVal = time_t(shifted)
        var gm = tm()
        gmtime_r(&tVal, &gm)
        return String(format: "%04d-%02d-%02d", Int(gm.tm_year) + 1900, Int(gm.tm_mon) + 1, Int(gm.tm_mday))
    }

    /// Formats a UTC Date shifted by `secondsFromGMT` into "HH:mm:ss".
    static func localTimeString(for utcDate: Date, secondsFromGMT: Int) -> String {
        let shifted = Int64(floor(utcDate.timeIntervalSince1970)) + Int64(secondsFromGMT)
        var tVal = time_t(shifted)
        var gm = tm()
        gmtime_r(&tVal, &gm)
        return String(format: "%02d:%02d:%02d", Int(gm.tm_hour), Int(gm.tm_min), Int(gm.tm_sec))
    }

    /// Returns UTC start [00:00:00 local] and end [+24h] for a "YYYY-MM-DD" day string at `secondsFromGMT`.
    static func utcDayBounds(forDateString dateString: String, secondsFromGMT: Int) -> (start: Date, end: Date)? {
        guard let (y, m, d) = parseYMD(dateString) else { return nil }
        var t = tm()
        t.tm_year = Int32(y - 1900)
        t.tm_mon = Int32(m - 1)
        t.tm_mday = Int32(d)
        let utcMidnight = Double(timegm(&t))
        let start = Date(timeIntervalSince1970: utcMidnight - Double(secondsFromGMT))
        let end = start.addingTimeInterval(86_400)
        return (start, end)
    }

    /// Creates a `Date` at 12:00 local device time on the given "YYYY-MM-DD" calendar day so
    /// `GPXManager`'s `Calendar.autoupdatingCurrent` always formats the exact target filename `YYYY-MM-DD.gpx`.
    static func deviceLocalNoon(forDateString dateString: String) -> Date? {
        guard let (y, m, d) = parseYMD(dateString) else { return nil }
        var comps = DateComponents()
        comps.year = y
        comps.month = m
        comps.day = d
        comps.hour = 12
        comps.minute = 0
        comps.second = 0
        return Calendar.autoupdatingCurrent.date(from: comps)
    }

    static func parseYMD(_ dateString: String) -> (Int, Int, Int)? {
        let parts = dateString.split(separator: "-")
        guard parts.count == 3,
              let y = Int(parts[0]),
              let m = Int(parts[1]),
              let d = Int(parts[2]) else { return nil }
        return (y, m, d)
    }

    /// Converts an ISO week key like "2020-W42" into the Monday 00:00 UTC Date of that week.
    static func mondayUTC(forISOWeek isoWeek: String) -> Date? {
        let parts = isoWeek.split(separator: "W")
        guard parts.count == 2,
              let year = Int(parts[0].replacingOccurrences(of: "-", with: "")),
              let week = Int(parts[1]) else { return nil }
        var cal = Calendar(identifier: .iso8601)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        var comps = DateComponents()
        comps.yearForWeekOfYear = year
        comps.weekOfYear = week
        comps.weekday = 2 // Monday
        return cal.date(from: comps)
    }

    static func utcDayString(_ date: Date) -> String {
        localDateString(for: date, secondsFromGMT: 0)
    }

    static func adjacentDateStrings(around dateString: String) -> [String] {
        guard let (start, _) = utcDayBounds(forDateString: dateString, secondsFromGMT: 0) else {
            return [dateString]
        }
        return [
            localDateString(for: start.addingTimeInterval(-86_400), secondsFromGMT: 0),
            dateString,
            localDateString(for: start.addingTimeInterval(86_400), secondsFromGMT: 0)
        ]
    }
}

private func haversineMeters(_ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double) -> Double {
    let r = 6_371_000.0
    let p1 = lat1 * .pi / 180.0
    let p2 = lat2 * .pi / 180.0
    let dp = (lat2 - lat1) * .pi / 180.0
    let dl = (lon2 - lon1) * .pi / 180.0
    let sd = sin(dp * 0.5)
    let sl = sin(dl * 0.5)
    let a = sd * sd + cos(p1) * cos(p2) * sl * sl
    return 2.0 * r * asin(min(1.0, sqrt(max(0.0, a))))
}

// MARK: - Spatial & ID Place Resolver (In-Memory, Dry-Run Safe)

final class ArcPlaceResolver {
    private var byId: [String: Place] = [:]
    private var byPreviousId: [String: String] = [:]
    private var grid: [GridCell: [Place]] = [:]
    private let cellSize = 0.1

    init(places: [Place]) {
        for place in places {
            byId[place.placeId] = place
            for prev in place.previousIds ?? [] {
                if let prev, !prev.isEmpty {
                    byPreviousId[prev] = place.placeId
                }
            }
            guard place.isActive ?? true,
                  place.center.latitude.isFinite,
                  place.center.longitude.isFinite,
                  place.radius.isFinite else { continue }
            for cell in gridCells(for: place) {
                grid[cell, default: []].append(place)
            }
        }
    }

    func resolve(placeId: String?, latitude: Double?, longitude: Double?) -> Place? {
        if let pid = placeId, !pid.isEmpty {
            if let exact = byId[pid] { return exact }
            if let canonical = byPreviousId[pid], let mapped = byId[canonical] { return mapped }
        }
        if let lat = latitude, let lon = longitude, lat.isFinite, lon.isFinite {
            return findSpatial(latitude: lat, longitude: lon)
        }
        return nil
    }

    func findSpatial(latitude: Double, longitude: Double) -> Place? {
        let cell = GridCell(row: Int(floor(latitude / cellSize)), col: Int(floor(longitude / cellSize)))
        guard let candidates = grid[cell] else { return nil }
        var best: Place?
        var bestDistance = Double.greatestFiniteMagnitude

        for place in candidates {
            let d = haversineMeters(latitude, longitude, place.center.latitude, place.center.longitude)
            if let poly = place.perimeterPolygonPoints, poly.count >= 3 {
                let tuples = poly.map { ($0.latitude, $0.longitude) }
                if CoordinateConverter.pointInPolygon(lat: latitude, lng: longitude, polygon: tuples), d < bestDistance {
                    best = place
                    bestDistance = d
                }
            } else if d <= place.radius, d < bestDistance {
                best = place
                bestDistance = d
            }
        }
        return best
    }

    private func gridCells(for place: Place) -> [GridCell] {
        let radiusDeg = max(0, place.radius) / 111_320.0
        let cosLat = max(1e-6, abs(cos(place.center.latitude * .pi / 180.0)))
        var minLat = place.center.latitude - radiusDeg
        var maxLat = place.center.latitude + radiusDeg
        var minLon = place.center.longitude - radiusDeg / cosLat
        var maxLon = place.center.longitude + radiusDeg / cosLat

        if let poly = place.perimeterPolygonPoints {
            for pt in poly where pt.latitude.isFinite && pt.longitude.isFinite {
                minLat = min(minLat, pt.latitude)
                maxLat = max(maxLat, pt.latitude)
                minLon = min(minLon, pt.longitude)
                maxLon = max(maxLon, pt.longitude)
            }
        }

        let minRow = Int(floor(max(-90.0, minLat) / cellSize))
        let maxRow = Int(floor(min(90.0, maxLat) / cellSize))
        let minCol = Int(floor(max(-180.0, minLon) / cellSize))
        let maxCol = Int(floor(min(180.0, maxLon) / cellSize))
        guard minRow <= maxRow, minCol <= maxCol,
              (maxRow - minRow + 1) * (maxCol - minCol + 1) <= 10_000 else {
            return [GridCell(row: Int(floor(place.center.latitude / cellSize)), col: Int(floor(place.center.longitude / cellSize)))]
        }
        var result: [GridCell] = []
        for r in minRow...maxRow {
            for c in minCol...maxCol {
                result.append(GridCell(row: r, col: c))
            }
        }
        return result
    }
}

// MARK: - Compact Arc Decoding Models

private struct RawArcPlace: Decodable {
    struct ArcRadius: Decodable {
        let mean: Double?
    }
    let placeId: String?
    let name: String?
    let center: Center?
    let radius: ArcRadius?
    let radiusScalar: Double?
    let elevation: Double?
    let streetAddress: String?
    let secondsFromGMT: Int?
    let lastSaved: String?
    let facebookPlaceId: String?
    let mapboxPlaceId: String?
    let mapboxCategory: String?
    let foursquareVenueId: String?
    let foursquareCategoryId: String?
    let googlePlaceId: String?
    let googlePrimaryType: String?
    let deleted: Bool?

    enum CodingKeys: String, CodingKey {
        case placeId, name, center, radius, elevation, streetAddress, secondsFromGMT, lastSaved
        case facebookPlaceId, mapboxPlaceId, mapboxCategory, foursquareVenueId, foursquareCategoryId
        case googlePlaceId, googlePrimaryType, deleted
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        placeId = try c.decodeIfPresent(String.self, forKey: .placeId)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        center = try c.decodeIfPresent(Center.self, forKey: .center)
        if let rObj = try? c.decodeIfPresent(ArcRadius.self, forKey: .radius) {
            radius = rObj
            radiusScalar = nil
        } else {
            radius = nil
            radiusScalar = try? c.decodeIfPresent(Double.self, forKey: .radius)
        }
        if let eleDouble = try? c.decodeIfPresent(Double.self, forKey: .elevation) {
            elevation = eleDouble
        } else if let eleStr = try? c.decodeIfPresent(String.self, forKey: .elevation) {
            elevation = Double(eleStr)
        } else {
            elevation = nil
        }
        streetAddress = try c.decodeIfPresent(String.self, forKey: .streetAddress)
        secondsFromGMT = try c.decodeIfPresent(Int.self, forKey: .secondsFromGMT)
        lastSaved = try c.decodeIfPresent(String.self, forKey: .lastSaved)
        facebookPlaceId = try c.decodeIfPresent(String.self, forKey: .facebookPlaceId)
        mapboxPlaceId = try c.decodeIfPresent(String.self, forKey: .mapboxPlaceId)
        mapboxCategory = try c.decodeIfPresent(String.self, forKey: .mapboxCategory)
        foursquareVenueId = try c.decodeIfPresent(String.self, forKey: .foursquareVenueId)
        foursquareCategoryId = try c.decodeIfPresent(String.self, forKey: .foursquareCategoryId)
        googlePlaceId = try c.decodeIfPresent(String.self, forKey: .googlePlaceId)
        googlePrimaryType = try c.decodeIfPresent(String.self, forKey: .googlePrimaryType)
        deleted = try c.decodeIfPresent(Bool.self, forKey: .deleted)
    }
}

private struct RawArcTimelineItem: Decodable {
    let itemId: String?
    let isVisit: Bool?
    let deleted: Bool?
    let startDate: String?
    let endDate: String?
    let lastSaved: String?
    let placeId: String?
    let customTitle: String?
    let streetAddress: String?
    let center: Center?
    let activityType: String?
    let manualActivityType: Bool?
    let stepCount: Int?
}

struct ArcTimelineItemSummary: Sendable {
    let itemId: String
    let isVisit: Bool
    let startDate: Date
    let endDate: Date
    let lastSaved: String
    let placeId: String?
    let customTitle: String?
    let streetAddress: String?
    let centerLat: Double?
    let centerLon: Double?
    let activityType: String?
    let manualActivityType: Bool
    let stepCount: Int
}

private struct RawArcSampleLocation: Decodable {
    let latitude: Double?
    let longitude: Double?
    let altitude: Double?
    let horizontalAccuracy: Double?
    let verticalAccuracy: Double?
    let speed: Double?
    let course: Double?
}

private struct RawArcSample: Decodable {
    let sampleId: String?
    let date: String?
    let lastSaved: String?
    let secondsFromGMT: Int?
    let movingState: String?
    let recordingState: String?
    let stepHz: Double?
    let timelineItemId: String?
    let classifiedType: String?
    let confirmedType: String?
    let coreMotionActivityType: String?
    let location: RawArcSampleLocation?
}

struct ArcSamplePoint: Sendable {
    let sampleId: String
    let date: Date
    let lastSaved: String
    let lat: Double
    let lon: Double
    let altitude: Double?
    let horizontalAccuracy: Double
    let verticalAccuracy: Double?
    let speed: Double?
    let course: Double?
    let secondsFromGMT: Int?
    let stepHz: Double
    let movingState: String
    let recordingState: String?
    let timelineItemId: String?
    let classifiedType: String?
    let confirmedType: String?
    let coreMotionActivityType: String?
}

// MARK: - Internal Day Reconstruction Models

struct ArcReconstructedVisit {
    var time: Date
    var endTime: Date
    var lat: Double
    var lon: Double
    var place: Place?
    var name: String?
    var address: String?
    var steps: Int
    var rawItemSteps: Int
    var hzSteps: Int
    var secondsFromGMT: Int
    var horizontalAccuracy: Double?
    var elevation: Double?
    var isCarryover: Bool
}

struct ArcReconstructedTrack {
    var type: String // Life2Gpx TrackType ID or "unknown"
    var points: [ArcSamplePoint]
    var steps: Int
    var rawItemSteps: Int
    var hzSteps: Int
    var secondsFromGMT: Int
}

private enum ArcTimelineEvent {
    case visit(ArcReconstructedVisit)
    case track(ArcReconstructedTrack)

    var startTime: Date {
        switch self {
        case .visit(let v): return v.time
        case .track(let t): return t.points.first?.date ?? Date.distantPast
        }
    }
}

// MARK: - Backup Scanner

enum ArcBackupScanner {
    static let weekFilenameRegex = try! NSRegularExpression(
        pattern: #"^(\d{4}-W\d{2})(?: (\d+))?\.json(?:\.gz)?$"#,
        options: [.caseInsensitive]
    )

    /// Returns the default app-sandbox Arc import folder (`Documents/Import/Arc`).
    static func defaultAppImportRoot() -> URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("Import/Arc")
    }

    /// Resolves either `<root>/{Place,TimelineItem,LocomotionSample}` or `<root>/Backups/{...}`.
    static func resolveBackupSubdirectories(from rootURL: URL) -> (
        resolvedRoot: URL,
        placeDir: URL?,
        timelineDir: URL?,
        sampleDir: URL?
    ) {
        let fm = FileManager.default
        let candidates = [rootURL, rootURL.appendingPathComponent("Backups")]

        func existingDir(_ url: URL) -> URL? {
            var isDir: ObjCBool = false
            return (fm.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue) ? url : nil
        }

        for candidate in candidates {
            let p = existingDir(candidate.appendingPathComponent("Place"))
            let t = existingDir(candidate.appendingPathComponent("TimelineItem"))
            let s = existingDir(candidate.appendingPathComponent("LocomotionSample"))
            if p != nil || t != nil || s != nil {
                return (candidate, p, t, s)
            }
        }
        return (rootURL, nil, nil, nil)
    }

    /// Fast, non-decompressing scan of an Arc backup directory + overlap calculation with existing Life2Gpx days.
    static func scan(
        rootURL: URL,
        isExternalFolder: Bool,
        storage: ArcImportStorage = DefaultArcImportStorage()
    ) -> ArcBackupScanResult {
        let needsScope = isExternalFolder && rootURL.startAccessingSecurityScopedResource()
        defer {
            if needsScope { rootURL.stopAccessingSecurityScopedResource() }
        }

        let fm = FileManager.default
        let resolved = resolveBackupSubdirectories(from: rootURL)

        var placeCount = 0
        if let placeDir = resolved.placeDir,
           let enumerator = fm.enumerator(at: placeDir, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) {
            while let url = enumerator.nextObject() as? URL {
                if url.pathExtension.lowercased() == "json" {
                    placeCount += 1
                }
            }
        }

        var timelineItemCount = 0
        if let tiDir = resolved.timelineDir,
           let enumerator = fm.enumerator(at: tiDir, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) {
            while let url = enumerator.nextObject() as? URL {
                if url.pathExtension.lowercased() == "json" {
                    timelineItemCount += 1
                }
            }
        }

        var rawSampleCount = 0
        var weekFiles: [String: [URL]] = [:]
        if let sampleDir = resolved.sampleDir,
           let enumerator = fm.enumerator(at: sampleDir, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) {
            while let url = enumerator.nextObject() as? URL {
                let name = url.lastPathComponent
                let range = NSRange(name.startIndex..., in: name)
                if let match = weekFilenameRegex.firstMatch(in: name, range: range),
                   let weekRange = Range(match.range(at: 1), in: name) {
                    let weekKey = String(name[weekRange]).uppercased()
                    weekFiles[weekKey, default: []].append(url)
                    rawSampleCount += 1
                }
            }
        }

        let sortedWeeks = weekFiles.keys.sorted()
        let earliest = sortedWeeks.first.flatMap { ArcDateHelper.mondayUTC(forISOWeek: $0) }
        let latest = sortedWeeks.last.flatMap { ArcDateHelper.mondayUTC(forISOWeek: $0)?.addingTimeInterval(6 * 86_400) }

        let existingDates = storage.existingGpxDateStrings()
        var overlap = 0
        if let earliest, let latest {
            let startStr = ArcDateHelper.utcDayString(earliest)
            let endStr = ArcDateHelper.utcDayString(latest)
            overlap = existingDates.filter { $0 >= startStr && $0 <= endStr }.count
        }

        return ArcBackupScanResult(
            rootURL: resolved.resolvedRoot,
            isExternalFolder: isExternalFolder,
            placeDirectory: resolved.placeDir,
            timelineItemDirectory: resolved.timelineDir,
            locomotionSampleDirectory: resolved.sampleDir,
            placeFileCount: placeCount,
            timelineItemFileCount: timelineItemCount,
            rawSampleFileCount: rawSampleCount,
            uniqueWeekCount: weekFiles.count,
            weekFilesByISOWeek: weekFiles,
            earliestDate: earliest,
            latestDate: latest,
            existingGpxDayCount: existingDates.count,
            overlappingDayCount: overlap
        )
    }

    /// Selects the authoritative sample file(s) for a single ISO week from potential iCloud Drive conflict copies.
    /// Combining the largest file and the highest-numbered conflict copy yields ~5x speedup with 0 missing samples.
    static func selectAuthoritativeWeekFiles(from urls: [URL]) -> [URL] {
        guard urls.count > 1 else { return urls }

        struct FileMeta {
            let url: URL
            let conflictNum: Int
            let byteSize: Int64
            let isGzip: Bool
        }

        let metas: [FileMeta] = urls.map { url in
            let name = url.lastPathComponent
            let range = NSRange(name.startIndex..., in: name)
            var conflictNum = 1
            if let match = weekFilenameRegex.firstMatch(in: name, range: range),
               match.numberOfRanges > 2,
               let numRange = Range(match.range(at: 2), in: name),
               let parsed = Int(name[numRange]) {
                conflictNum = parsed
            }
            let values = try? url.resourceValues(forKeys: [.fileSizeKey])
            let size = Int64(values?.fileSize ?? 0)
            return FileMeta(url: url, conflictNum: conflictNum, byteSize: size, isGzip: name.lowercased().hasSuffix(".gz"))
        }

        // Prefer comparing gzip sizes separately if uncompressed .json also exists
        let gzMetas = metas.filter(\.isGzip)
        let pool = gzMetas.isEmpty ? metas : gzMetas

        let bySize = pool.max { ($0.byteSize, $0.conflictNum) < ($1.byteSize, $1.conflictNum) }
        let byConflictNum = pool.max { ($0.conflictNum, $0.byteSize) < ($1.conflictNum, $1.byteSize) }

        var selected: [URL] = []
        if let s = bySize { selected.append(s.url) }
        if let n = byConflictNum, !selected.contains(n.url) { selected.append(n.url) }

        // If an uncompressed .json exists and wasn't in gzMetas, include the largest uncompressed one only if gzMetas was empty
        if selected.isEmpty, let first = urls.first {
            selected.append(first)
        }
        return selected
    }
}

// MARK: - Core Arc Backup Importer Engine

final class ArcBackupImporter {

    // MARK: - Activity Type Mapping

    /// Maps Arc activity type strings to canonical Life2Gpx `TrackType` IDs, respecting user-defined track types.
    static func mapArcActivityType(_ rawType: String?, knownTrackTypeIDs: Set<String>) -> String? {
        guard let rawType else { return nil }
        let t = rawType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if t.isEmpty || t == "unknown" || t == "stationary" || t == "bogus" || t == "transport" {
            return nil
        }

        // If the user explicitly configured a custom track type matching Arc's exact name (e.g. "bus", "ferry", "tram"), honor it.
        if knownTrackTypeIDs.contains(t) {
            return t
        }

        switch t {
        case "car", "taxi", "bus", "automotive":
            return "automotive"
        case "airplane", "flight", "plane":
            return "plane"
        case "train", "metro", "subway", "tram", "lightrail", "funicular":
            return "train"
        case "ferry", "boat":
            return "boat"
        case "walking":
            return "walking"
        case "running", "inlineskating":
            return "running"
        case "cycling":
            return "cycling"
        case "motorcycle":
            return "motorcycle"
        case "scooter", "skateboard":
            return "scooter"
        case "hiking":
            return "hiking"
        case "skiing":
            return "skiing"
        case "snowboarding":
            return "snowboarding"
        case "swimming":
            return "swimming"
        case "rowing", "kayaking":
            return "rowing"
        case "golf":
            return "golf"
        default:
            return nil
        }
    }

    /// Parses a single Arc Place JSON into a Life2Gpx `Place` (including Google & Mapbox fields).
    static func parseArcPlace(data: Data, fallbackPlaceId: String) throws -> Place? {
        let raw = try JSONDecoder().decode(RawArcPlace.self, from: data)
        if raw.deleted == true { return nil }
        guard let center = raw.center,
              center.latitude.isFinite, center.longitude.isFinite,
              center.latitude >= -90, center.latitude <= 90,
              center.longitude >= -180, center.longitude <= 180 else {
            return nil
        }

        let pid = (raw.placeId?.trim().isEmpty == false) ? raw.placeId!.trim() : fallbackPlaceId
        let name = (raw.name?.trim().isEmpty == false) ? raw.name!.trim() : (raw.streetAddress?.trim() ?? "")
        guard !pid.isEmpty, !name.isEmpty else { return nil }

        let rawRadius = raw.radius?.mean ?? raw.radiusScalar ?? 50.0
        let safeRadius = (rawRadius.isFinite && rawRadius > 0) ? max(10.0, rawRadius) : 50.0

        return Place(
            placeId: pid,
            name: name,
            center: center,
            radius: safeRadius,
            streetAddress: raw.streetAddress,
            secondsFromGMT: raw.secondsFromGMT,
            lastSaved: raw.lastSaved,
            facebookPlaceId: raw.facebookPlaceId,
            mapboxPlaceId: raw.mapboxPlaceId,
            mapboxCategoryId: raw.mapboxCategory,
            foursquareVenueId: raw.foursquareVenueId,
            foursquareCategoryId: raw.foursquareCategoryId,
            googlePlacesId: raw.googlePlaceId,
            googlePlacesCategoryId: raw.googlePrimaryType,
            elevation: raw.elevation
        )
    }

    // MARK: - Throttled Thread-Safe Progress Emitter

    /// Coalesces high-frequency background progress updates (including from parallel worker threads)
    /// into ~8 Hz UI snapshots so SwiftUI stays smooth without starving the main actor.
    private final class ProgressEmitter: @unchecked Sendable {
        private let lock = NSLock()
        private var state: ArcImportProgress
        private var lastEmitTime: CFAbsoluteTime = 0
        private let minInterval: CFAbsoluteTime
        private let handler: @Sendable (ArcImportProgress) -> Void

        init(
            initial: ArcImportProgress,
            minInterval: CFAbsoluteTime = 0.12,
            handler: @escaping @Sendable (ArcImportProgress) -> Void
        ) {
            self.state = initial
            self.minInterval = minInterval
            self.handler = handler
            self.lastEmitTime = CFAbsoluteTimeGetCurrent()
            handler(initial)
        }

        func update(force: Bool = false, _ mutate: (inout ArcImportProgress) -> Void) {
            var toEmit: ArcImportProgress?
            lock.withLock {
                mutate(&state)
                let now = CFAbsoluteTimeGetCurrent()
                if force || (now - lastEmitTime) >= minInterval {
                    lastEmitTime = now
                    toEmit = state
                }
            }
            if let snapshot = toEmit {
                handler(snapshot)
            }
        }

        func snapshot() -> ArcImportProgress {
            lock.withLock { state }
        }
    }

    // MARK: - Main Entry Point

    static func runImport(
        scan: ArcBackupScanResult,
        options: ArcImportOptions,
        storage: ArcImportStorage = DefaultArcImportStorage(),
        cancelFlag: ImportCancelFlag = ImportCancelFlag(),
        onProgress: @escaping @Sendable (ArcImportProgress) -> Void
    ) async -> ArcImportReport {
        let startedAt = Date()
        let timer = PerformanceTimer()
        var errors: [ImportFileError] = []

        let needsScope = scan.isExternalFolder && scan.rootURL.startAccessingSecurityScopedResource()
        defer {
            if needsScope { scan.rootURL.stopAccessingSecurityScopedResource() }
        }

        let progressEmitter = ProgressEmitter(
            initial: ArcImportProgress(
                phaseTitle: options.isDryRun ? "Starting Dry Run..." : "Starting Import...",
                detail: "Loading existing Life2Gpx data",
                fractionCompleted: 0.01
            ),
            handler: onProgress
        )

        // Load existing places (never modified on disk during dry run)
        let existingPlaces = storage.loadAllPlaces()
        var effectivePlaces = existingPlaces

        // ---------------------------------------------------------------------
        // PHASE 1: Places Import / Merge
        // ---------------------------------------------------------------------
        if options.importPlaces, let placeDir = scan.placeDirectory, !cancelFlag.isCancelled {
            let phaseStart = Date()
            let phaseSpan = options.importTimeline ? 0.10 : 0.94
            progressEmitter.update(force: true) {
                $0.phaseTitle = options.isDryRun ? "Dry Run: Scanning Places" : "Importing Places"
                $0.detail = "Scanning \(scan.placeFileCount) place files..."
                $0.fractionCompleted = 0.02
            }

            let placePhaseResult = processPlacesPhase(
                placeDirectory: placeDir,
                existingPlaces: existingPlaces,
                options: options,
                storage: storage,
                cancelFlag: cancelFlag,
                onUpdate: { added, merged, dupes, frac, detail in
                    progressEmitter.update {
                        $0.placesAdded = added
                        $0.placesMerged = merged
                        $0.placesDuplicates = dupes
                        $0.fractionCompleted = 0.02 + frac * phaseSpan
                        $0.detail = detail
                    }
                }
            )
            effectivePlaces = placePhaseResult.mergedPlaces
            errors.append(contentsOf: placePhaseResult.errors)
            progressEmitter.update(force: true) {
                $0.placesAdded = placePhaseResult.addedCount
                $0.placesMerged = placePhaseResult.mergedCount
                $0.placesDuplicates = placePhaseResult.duplicateCount
                $0.fractionCompleted = 0.02 + phaseSpan
            }
            timer.addTime("Places Import", Date().timeIntervalSince(phaseStart))
        }

        let placeResolver = ArcPlaceResolver(places: effectivePlaces)

        // ---------------------------------------------------------------------
        // PHASE 2 & 3: Timeline (Visits & Tracks) Streaming Reconstruction
        // ---------------------------------------------------------------------
        var daysCreated = 0
        var daysSkippedExisting = 0
        var daysMerged = 0
        var daysReplaced = 0
        var daysEmptySkipped = 0
        var totalVisits = 0
        var totalTracks = 0
        var unknownTracksCount = 0
        var corruptDaysRepaired: [String] = []
        var totalRoundTripsAbsorbed = 0
        var dayPreviews: [ArcDryRunDayPreview] = []

        if options.importTimeline && !cancelFlag.isCancelled {
            let existingGpxDates = storage.existingGpxDateStrings()
            let knownTrackTypes = Set(PreferencesManager.shared.trackTypes.map { $0.id.lowercased() })
            let roundTripMaxPts = max(SettingsManager.shared.roundTripMaxPoints, 6)
            let roundTripUnknownRadius = Double(SettingsManager.shared.roundTripUnknownRadius)
            let autoMergeUnknownMax = max(SettingsManager.shared.automaticMergeUnknownTrackMaxPoints, 4)
            let autoMergeKnownMin = SettingsManager.shared.automaticMergeKnownTrackMinimumPoints

            let filterStartDay: String? = options.useDateRangeFilter
                ? ArcDateHelper.localDateString(for: options.startDate, secondsFromGMT: TimeZone.current.secondsFromGMT(for: options.startDate))
                : nil
            let filterEndDay: String? = options.useDateRangeFilter
                ? ArcDateHelper.localDateString(for: options.endDate, secondsFromGMT: TimeZone.current.secondsFromGMT(for: options.endDate))
                : nil

            // PHASE 2: Stream-scan TimelineItem/ into compact active summaries
            var itemsByUTCDay: [String: [ArcTimelineItemSummary]] = [:]
            var corruptDayCandidates = Set<String>()
            var allCandidateDays = Set<String>()
            let timelineBaseFrac = options.importPlaces ? 0.12 : 0.02
            let indexingEndFrac = 0.42

            if let tiDir = scan.timelineItemDirectory {
                let tiStart = Date()
                let indexingSpan = indexingEndFrac - timelineBaseFrac
                progressEmitter.update(force: true) {
                    $0.phaseTitle = options.isDryRun ? "Dry Run: Indexing Timeline Items" : "Indexing Timeline Items"
                    $0.detail = "Listing timeline files (\(scan.timelineItemFileCount) expected)..."
                    $0.fractionCompleted = timelineBaseFrac
                }

                let tiScan = scanTimelineItems(
                    directory: tiDir,
                    expectedFileCount: scan.timelineItemFileCount,
                    filterStartDate: options.useDateRangeFilter ? options.startDate.addingTimeInterval(-3 * 86_400) : nil,
                    filterEndDate: options.useDateRangeFilter ? options.endDate.addingTimeInterval(3 * 86_400) : nil,
                    cancelFlag: cancelFlag,
                    onPhaseProgress: { subFraction, detail in
                        let clamped = min(1.0, max(0.0, subFraction))
                        progressEmitter.update {
                            $0.fractionCompleted = timelineBaseFrac + clamped * indexingSpan
                            $0.detail = detail
                        }
                    }
                )
                itemsByUTCDay = tiScan.byUTCDay
                corruptDayCandidates = tiScan.corruptUTCDays
                allCandidateDays = Set(tiScan.byUTCDay.keys)
                errors.append(contentsOf: tiScan.errors)
                progressEmitter.update(force: true) {
                    $0.fractionCompleted = indexingEndFrac
                    $0.detail = "Indexed \(allCandidateDays.count) candidate days"
                }
                timer.addTime("Index TimelineItems", Date().timeIntervalSince(tiStart))
            }

            // PHASE 3: Stream ISO Weeks from LocomotionSample/
            if !cancelFlag.isCancelled {
                let sampleStart = Date()
                let reconStartFrac = (scan.timelineItemDirectory != nil) ? indexingEndFrac : timelineBaseFrac
                let reconWeeksSpan = 0.94 - reconStartFrac
                progressEmitter.update(force: true) {
                    $0.phaseTitle = options.isDryRun ? "Dry Run: Reconstructing Days" : "Reconstructing Timeline"
                    $0.detail = "Preparing weekly GPS streams..."
                    $0.fractionCompleted = max($0.fractionCompleted, reconStartFrac)
                }

                let sortedWeeks = filteredSortedWeeks(
                    weekMap: scan.weekFilesByISOWeek,
                    useDateFilter: options.useDateRangeFilter,
                    startDate: options.startDate,
                    endDate: options.endDate
                )

                var sampleWindow: [String: ArcSamplePoint] = [:] // sampleId -> newest sample
                var processedDays = Set<String>()
                var materializedDays = Set<String>() // days that actually produced data or already existed on disk
                var lastVisitCarryover: ArcReconstructedVisit? = nil

                struct DayBoundaryAnchor {
                    let dateString: String
                    let lat: Double
                    let lon: Double
                    let place: Place?
                    let address: String?
                    let tzOffset: Int
                }
                var lastClosedDayAnchor: DayBoundaryAnchor? = nil

                // Fast O(1) 0.5°-grid cache for resolving local calendar day of Moves-era samples (secondsFromGMT == nil)
                var tzCellCache: [GridCell: TimeZone] = [:]
                func localDayForSample(_ s: ArcSamplePoint) -> String {
                    if let off = s.secondsFromGMT {
                        return ArcDateHelper.localDateString(for: s.date, secondsFromGMT: off)
                    }
                    let cell = GridCell(row: Int(floor(s.lat * 2.0)), col: Int(floor(s.lon * 2.0)))
                    let tz: TimeZone?
                    if let cached = tzCellCache[cell] {
                        tz = cached
                    } else if let resolved = TimeZoneResolver.shared.resolve(latitude: s.lat, longitude: s.lon) {
                        tzCellCache[cell] = resolved
                        tz = resolved
                    } else {
                        tz = nil
                    }
                    let offset = tz?.secondsFromGMT(for: s.date) ?? 0
                    return ArcDateHelper.localDateString(for: s.date, secondsFromGMT: offset)
                }

                // Helper to persist a single bridged stay-at-same-place day (1..5 day Moves/Arc silent stay-home gaps)
                func persistBridgedStayDay(_ gapDayStr: String, from prevAnchor: DayBoundaryAnchor, matchingPlace: Place?) {
                    guard !materializedDays.contains(gapDayStr) else { return }
                    materializedDays.insert(gapDayStr)
                    processedDays.insert(gapDayStr)

                    if let minD = filterStartDay, gapDayStr < minD { return }
                    if let maxD = filterEndDay, gapDayStr > maxD { return }

                    let gapExists = existingGpxDates.contains(gapDayStr)
                    if gapExists && options.existingDayPolicy == .skipExisting {
                        daysSkippedExisting += 1
                        progressEmitter.update { $0.daysSkippedExisting = daysSkippedExisting }
                        return
                    }

                    // Resolve exact DST offset on gapDayStr at that location
                    let midday = ArcDateHelper.utcDayBounds(forDateString: gapDayStr, secondsFromGMT: 0)?.start.addingTimeInterval(43_200) ?? Date()
                    let gapTZ = TimeZoneResolver.shared.resolve(latitude: prevAnchor.lat, longitude: prevAnchor.lon)?.secondsFromGMT(for: midday) ?? prevAnchor.tzOffset
                    guard let gapBounds = ArcDateHelper.utcDayBounds(forDateString: gapDayStr, secondsFromGMT: gapTZ) else { return }

                    let place = matchingPlace ?? prevAnchor.place
                    let stayVisit = ArcReconstructedVisit(
                        time: gapBounds.start,
                        endTime: gapBounds.end,
                        lat: (place?.center.latitude ?? prevAnchor.lat).roundedTo5DecimalPlaces(),
                        lon: (place?.center.longitude ?? prevAnchor.lon).roundedTo5DecimalPlaces(),
                        place: place,
                        name: place?.name,
                        address: place?.streetAddress ?? prevAnchor.address,
                        steps: 0,
                        rawItemSteps: 0,
                        hzSteps: 0,
                        secondsFromGMT: gapTZ,
                        horizontalAccuracy: nil,
                        elevation: place?.elevation,
                        isCarryover: true
                    )
                    let gpxWpts = [makeGPXWaypoint(from: stayVisit)]
                    totalVisits += 1

                    if gapExists {
                        switch options.existingDayPolicy {
                        case .skipExisting:
                            return
                        case .mergeNonOverlapping:
                            if !options.isDryRun {
                                let (ew, et) = storage.loadGpx(dateString: gapDayStr)
                                let (mw, mt, addedAny) = mergeNonOverlapping(existingWaypoints: ew, existingTracks: et, incomingWaypoints: gpxWpts, incomingTracks: [])
                                if addedAny, storage.saveGpx(waypoints: mw, tracks: mt, dateString: gapDayStr, createBackup: true) {
                                    daysMerged += 1
                                } else if !addedAny {
                                    daysSkippedExisting += 1
                                }
                            } else {
                                daysMerged += 1
                            }
                        case .replaceWithBackup:
                            if !options.isDryRun {
                                if storage.saveGpx(waypoints: gpxWpts, tracks: [], dateString: gapDayStr, createBackup: true) {
                                    daysReplaced += 1
                                }
                            } else {
                                daysReplaced += 1
                            }
                        }
                    } else {
                        if !options.isDryRun {
                            if storage.saveGpx(waypoints: gpxWpts, tracks: [], dateString: gapDayStr, createBackup: false) {
                                daysCreated += 1
                            }
                        } else {
                            daysCreated += 1
                        }
                    }
                    progressEmitter.update {
                        $0.totalVisitsImported = totalVisits
                        $0.daysCreated = daysCreated
                        $0.daysSkippedExisting = daysSkippedExisting
                        $0.daysMerged = daysMerged
                        $0.daysReplaced = daysReplaced
                    }
                }

                // Helper to finalize and persist/preview a single calendar day
                func processSingleDay(_ dayString: String) async {
                    guard !processedDays.contains(dayString) else { return }
                    processedDays.insert(dayString)

                    if let minD = filterStartDay, dayString < minD { return }
                    if let maxD = filterEndDay, dayString > maxD { return }

                    let alreadyExists = existingGpxDates.contains(dayString)

                    // Fast conservative skip BEFORE doing heavy work!
                    if alreadyExists && options.existingDayPolicy == .skipExisting {
                        materializedDays.insert(dayString)
                        daysSkippedExisting += 1
                        progressEmitter.update { $0.daysSkippedExisting = daysSkippedExisting }
                        if options.isDryRun && dayPreviews.count < 12 {
                            dayPreviews.append(ArcDryRunDayPreview(
                                id: dayString,
                                dateString: dayString,
                                action: "Skip (Exists)",
                                wasCorruptRepaired: false,
                                rawArcItemCount: 0,
                                visitCount: 0,
                                trackCount: 0,
                                roundTripsAbsorbed: 0,
                                items: []
                            ))
                        }
                        return
                    }

                    // Collect samples near this day (+/- 18 hours UTC)
                    guard let roughBounds = ArcDateHelper.utcDayBounds(forDateString: dayString, secondsFromGMT: 0) else { return }
                    let wideStart = roughBounds.start.addingTimeInterval(-18 * 3600)
                    let wideEnd = roughBounds.end.addingTimeInterval(18 * 3600)
                    let nearbySamples = sampleWindow.values.filter { $0.date >= wideStart && $0.date <= wideEnd }

                    // Collect candidate TimelineItems touching this UTC day +/- 1
                    var candidateItemsMap: [String: ArcTimelineItemSummary] = [:]
                    for adjDay in ArcDateHelper.adjacentDateStrings(around: dayString) {
                        for it in itemsByUTCDay[adjDay] ?? [] {
                            candidateItemsMap[it.itemId] = it
                        }
                    }
                    let candidateItems = Array(candidateItemsMap.values)

                    // Determine historical local timezone offset for this day
                    let dayTZ = resolveDayTimezoneOffset(
                        dayString: dayString,
                        nearbySamples: nearbySamples,
                        candidateItems: candidateItems,
                        placeResolver: placeResolver
                    )
                    guard let dayBounds = ArcDateHelper.utcDayBounds(forDateString: dayString, secondsFromGMT: dayTZ) else { return }

                    let daySamples = nearbySamples
                        .filter { $0.date >= dayBounds.start && $0.date < dayBounds.end }
                        .sorted { $0.date < $1.date }

                    let dayItems = candidateItems
                        .filter { $0.endDate > dayBounds.start && $0.startDate < dayBounds.end }
                        .sorted { $0.startDate < $1.startDate }

                    if daySamples.isEmpty && dayItems.isEmpty {
                        daysEmptySkipped += 1
                        return
                    }

                    let degenCount = dayItems.filter { $0.endDate.timeIntervalSince($0.startDate) <= 2.0 }.count
                    let isCorrupt = corruptDayCandidates.contains(dayString) || degenCount >= 20 || dayItems.count > 150
                    let useRawSampleReconstruction = isCorrupt || dayItems.isEmpty

                    let built: (visits: [ArcReconstructedVisit], tracks: [ArcReconstructedTrack], rtAbsorbed: Int)
                    if useRawSampleReconstruction {
                        built = await reconstructDayFromRawSamples(
                            daySamples: daySamples,
                            dayBounds: dayBounds,
                            dayTZ: dayTZ,
                            previousDayClosingVisit: lastVisitCarryover,
                            placeResolver: placeResolver,
                            knownTrackTypes: knownTrackTypes,
                            options: options,
                            roundTripMaxPoints: roundTripMaxPts,
                            roundTripUnknownRadius: roundTripUnknownRadius,
                            autoMergeUnknownMax: autoMergeUnknownMax,
                            autoMergeKnownMin: autoMergeKnownMin
                        )
                        if isCorrupt && (!built.visits.isEmpty || !built.tracks.isEmpty) {
                            corruptDaysRepaired.append(dayString)
                            progressEmitter.update { $0.corruptDaysRepaired = corruptDaysRepaired.count }
                        }
                    } else {
                        built = await reconstructHybridDay(
                            dayItems: dayItems,
                            daySamples: daySamples,
                            dayBounds: dayBounds,
                            dayTZ: dayTZ,
                            placeResolver: placeResolver,
                            knownTrackTypes: knownTrackTypes,
                            options: options,
                            roundTripMaxPoints: roundTripMaxPts,
                            roundTripUnknownRadius: roundTripUnknownRadius,
                            autoMergeUnknownMax: autoMergeUnknownMax,
                            autoMergeKnownMin: autoMergeKnownMin
                        )
                    }

                    guard !built.visits.isEmpty || !built.tracks.isEmpty else {
                        daysEmptySkipped += 1
                        return
                    }
                    materializedDays.insert(dayString)

                    // Bridge 1..5 empty stay-at-same-place days when Moves/Arc omitted a stationary multi-day visit
                    // (only when closing location before the gap AND opening location after the gap match the exact same place/<=150m!)
                    let openingAnchor: DayBoundaryAnchor? = {
                        let firstV = built.visits.first
                        let firstT = built.tracks.first
                        if let fv = firstV, (firstT == nil || fv.time <= (firstT?.points.first?.date ?? .distantFuture)) {
                            return DayBoundaryAnchor(dateString: dayString, lat: fv.lat, lon: fv.lon, place: fv.place, address: fv.address, tzOffset: dayTZ)
                        } else if let ft = firstT, let pt = ft.points.first {
                            let resolved = placeResolver.resolve(placeId: nil, latitude: pt.lat, longitude: pt.lon)
                            return DayBoundaryAnchor(dateString: dayString, lat: pt.lat, lon: pt.lon, place: resolved, address: resolved?.streetAddress, tzOffset: dayTZ)
                        }
                        return nil
                    }()

                    if let prev = lastClosedDayAnchor, let open = openingAnchor,
                       let prevBounds = ArcDateHelper.utcDayBounds(forDateString: prev.dateString, secondsFromGMT: 0),
                       let curBounds = ArcDateHelper.utcDayBounds(forDateString: dayString, secondsFromGMT: 0) {
                        let dayDiff = Int(round(curBounds.start.timeIntervalSince(prevBounds.start) / 86_400.0))
                        if dayDiff >= 2 && dayDiff <= 6 {
                            let samePlaceId = (prev.place != nil && open.place != nil && prev.place?.placeId == open.place?.placeId)
                            let closeEnough = haversineMeters(prev.lat, prev.lon, open.lat, open.lon) <= 150.0
                            if samePlaceId || closeEnough {
                                let sharedPlace = prev.place ?? open.place
                                for step in 1..<dayDiff {
                                    let gapDate = prevBounds.start.addingTimeInterval(Double(step) * 86_400.0)
                                    let gapDayStr = ArcDateHelper.utcDayString(gapDate)
                                    persistBridgedStayDay(gapDayStr, from: prev, matchingPlace: sharedPlace)
                                }
                            }
                        }
                    }

                    // Update carryover & closing anchor for next day
                    let lastVisit = built.visits.last
                    let lastTrack = built.tracks.last
                    let lastTrackEnd = lastTrack?.points.last?.date ?? Date.distantPast
                    if let lv = lastVisit, lv.endTime >= lastTrackEnd {
                        lastVisitCarryover = lv
                        lastClosedDayAnchor = DayBoundaryAnchor(
                            dateString: dayString,
                            lat: lv.lat,
                            lon: lv.lon,
                            place: lv.place,
                            address: lv.address,
                            tzOffset: dayTZ
                        )
                    } else if let lt = lastTrack, let lastPt = lt.points.last {
                        lastVisitCarryover = nil
                        let endPlace = placeResolver.resolve(placeId: nil, latitude: lastPt.lat, longitude: lastPt.lon)
                        lastClosedDayAnchor = DayBoundaryAnchor(
                            dateString: dayString,
                            lat: lastPt.lat,
                            lon: lastPt.lon,
                            place: endPlace,
                            address: endPlace?.streetAddress,
                            tzOffset: dayTZ
                        )
                    } else {
                        lastVisitCarryover = nil
                    }

                    totalRoundTripsAbsorbed += built.rtAbsorbed

                    let gpxWaypoints = built.visits.map { makeGPXWaypoint(from: $0) }
                    let gpxTracks = built.tracks.map { makeGPXTrack(from: $0) }

                    let unknownInDay = gpxTracks.filter { NotificationManager.isUnknownTrack($0) }.count
                    unknownTracksCount += unknownInDay
                    totalVisits += gpxWaypoints.count
                    totalTracks += gpxTracks.count

                    let actionLabel: String
                    if alreadyExists {
                        switch options.existingDayPolicy {
                        case .skipExisting:
                            return
                        case .mergeNonOverlapping:
                            actionLabel = options.isDryRun ? "Would Merge" : "Merged"
                            if !options.isDryRun {
                                let (existingWpts, existingTrks) = storage.loadGpx(dateString: dayString)
                                let (mergedWpts, mergedTrks, addedAny) = mergeNonOverlapping(
                                    existingWaypoints: existingWpts,
                                    existingTracks: existingTrks,
                                    incomingWaypoints: gpxWaypoints,
                                    incomingTracks: gpxTracks
                                )
                                if addedAny {
                                    if storage.saveGpx(waypoints: mergedWpts, tracks: mergedTrks, dateString: dayString, createBackup: true) {
                                        daysMerged += 1
                                    } else {
                                        errors.append(ImportFileError(filename: "\(dayString).gpx", error: "Failed to save merged GPX"))
                                    }
                                } else {
                                    daysSkippedExisting += 1
                                }
                            } else {
                                daysMerged += 1
                            }
                        case .replaceWithBackup:
                            actionLabel = options.isDryRun ? "Would Replace" : "Replaced"
                            if !options.isDryRun {
                                if storage.saveGpx(waypoints: gpxWaypoints, tracks: gpxTracks, dateString: dayString, createBackup: true) {
                                    daysReplaced += 1
                                } else {
                                    errors.append(ImportFileError(filename: "\(dayString).gpx", error: "Failed to save replaced GPX"))
                                }
                            } else {
                                daysReplaced += 1
                            }
                        }
                    } else {
                        actionLabel = options.isDryRun ? "Would Create" : "Created"
                        if !options.isDryRun {
                            if storage.saveGpx(waypoints: gpxWaypoints, tracks: gpxTracks, dateString: dayString, createBackup: false) {
                                daysCreated += 1
                            } else {
                                errors.append(ImportFileError(filename: "\(dayString).gpx", error: "Failed to write GPX"))
                            }
                        } else {
                            daysCreated += 1
                        }
                    }

                    progressEmitter.update {
                        $0.roundTripsAbsorbed = totalRoundTripsAbsorbed
                        $0.totalVisitsImported = totalVisits
                        $0.totalTracksImported = totalTracks
                        $0.daysCreated = daysCreated
                        $0.daysSkippedExisting = daysSkippedExisting
                        $0.daysMerged = daysMerged
                        $0.daysReplaced = daysReplaced
                    }

                    // Capture diverse sample day previews (always prioritize repaired corrupt days + early/recent days)
                    let shouldCapturePreview = dayPreviews.count < 16 || (isCorrupt && dayPreviews.count < 24)
                    if shouldCapturePreview {
                        let previewItems = makeDayPreviewItems(visits: built.visits, tracks: built.tracks, dayTZ: dayTZ)
                        dayPreviews.append(ArcDryRunDayPreview(
                            id: dayString,
                            dateString: dayString,
                            action: actionLabel,
                            wasCorruptRepaired: isCorrupt,
                            rawArcItemCount: dayItems.count,
                            visitCount: built.visits.count,
                            trackCount: built.tracks.count,
                            roundTripsAbsorbed: built.rtAbsorbed,
                            items: previewItems
                        ))
                    }
                }

                // Stream week-by-week in chronological order!
                let totalWeeks = max(sortedWeeks.count, 1)
                for (weekIdx, weekKey) in sortedWeeks.enumerated() {
                    if cancelFlag.isCancelled { break }

                    let weekStartFrac = reconStartFrac + (Double(weekIdx) / Double(totalWeeks)) * reconWeeksSpan
                    let weekSpanFrac = reconWeeksSpan / Double(totalWeeks)
                    progressEmitter.update {
                        $0.fractionCompleted = weekStartFrac
                        $0.detail = "Week \(weekKey) (\(weekIdx + 1) / \(sortedWeeks.count)) • \(daysCreated + daysMerged + daysReplaced) days"
                    }

                    let weekURLs = ArcBackupScanner.selectAuthoritativeWeekFiles(from: scan.weekFilesByISOWeek[weekKey] ?? [])
                    var maxLoadedDate = Date.distantPast
                    var loadedUTCDays = Set<String>()

                    for fileURL in weekURLs {
                        if cancelFlag.isCancelled { break }
                        autoreleasepool {
                            do {
                                let rawData = try Data(contentsOf: fileURL)
                                let jsonData = rawData.isGzipped ? try rawData.gunzipped() : rawData
                                let decoded = try JSONDecoder().decode([RawArcSample].self, from: jsonData)
                                for raw in decoded {
                                    guard let sample = convertSample(raw) else { continue }
                                    if let existing = sampleWindow[sample.sampleId], existing.lastSaved >= sample.lastSaved {
                                        continue
                                    }
                                    sampleWindow[sample.sampleId] = sample
                                    if sample.date > maxLoadedDate { maxLoadedDate = sample.date }
                                    loadedUTCDays.insert(ArcDateHelper.utcDayString(sample.date))
                                }
                            } catch {
                                errors.append(ImportFileError(filename: fileURL.lastPathComponent, error: error.localizedDescription))
                            }
                        }
                    }

                    // Flush all local days strictly earlier than (maxLoadedDate - 36 hours) so midnight crossings are complete!
                    let flushCutoff = maxLoadedDate.addingTimeInterval(-36 * 3600)
                    let flushCutoffDay = ArcDateHelper.utcDayString(flushCutoff)

                    var readyDays = Set<String>()
                    for s in sampleWindow.values where s.date < flushCutoff {
                        let d = localDayForSample(s)
                        if !processedDays.contains(d) && d <= flushCutoffDay {
                            readyDays.insert(d)
                        }
                    }
                    for d in allCandidateDays where !processedDays.contains(d) && d <= flushCutoffDay {
                        readyDays.insert(d)
                    }

                    let sortedReadyDays = readyDays.sorted()
                    let readyCount = max(sortedReadyDays.count, 1)
                    for (dayIdx, dayStr) in sortedReadyDays.enumerated() {
                        if cancelFlag.isCancelled { break }
                        await processSingleDay(dayStr)
                        let intraWeekFrac = 0.35 + 0.65 * (Double(dayIdx + 1) / Double(readyCount))
                        progressEmitter.update {
                            $0.fractionCompleted = weekStartFrac + intraWeekFrac * weekSpanFrac
                            $0.detail = "Week \(weekKey) (\(weekIdx + 1) / \(sortedWeeks.count)) • \(dayStr)"
                        }
                    }

                    // Evict old samples older than (maxLoadedDate - 72 hours) to keep iOS RAM usage tiny!
                    let evictCutoff = maxLoadedDate.addingTimeInterval(-72 * 3600)
                    sampleWindow = sampleWindow.filter { $0.value.date >= evictCutoff }
                    await Task.yield()
                }

                // Final flush for the last week(s) & any TimelineItem-only days
                if !cancelFlag.isCancelled {
                    var remainingDays = Set<String>()
                    for s in sampleWindow.values {
                        let d = localDayForSample(s)
                        if !processedDays.contains(d) { remainingDays.insert(d) }
                    }
                    for d in allCandidateDays where !processedDays.contains(d) {
                        remainingDays.insert(d)
                    }
                    let sortedRemaining = remainingDays.sorted()
                    let remTotal = max(sortedRemaining.count, 1)
                    for (idx, dayStr) in sortedRemaining.enumerated() {
                        if cancelFlag.isCancelled { break }
                        await processSingleDay(dayStr)
                        let frac = 0.94 + 0.02 * (Double(idx + 1) / Double(remTotal))
                        progressEmitter.update {
                            $0.fractionCompleted = frac
                            $0.detail = "Finalizing \(dayStr) (\(idx + 1) / \(sortedRemaining.count))"
                        }
                        if idx % 5 == 0 {
                            await Task.yield()
                        }
                    }
                }

                timer.addTime("Reconstruct & Write Days", Date().timeIntervalSince(sampleStart))
            }
        }

        // ---------------------------------------------------------------------
        // PHASE 4: Archive Imported Directories to Import/Done/<timestamp>/ (O(1) directory rename!)
        // Only for non-dry-run, non-canceled imports from Documents/Import/Arc when user wants archiving.
        // ---------------------------------------------------------------------
        if !options.isDryRun && !cancelFlag.isCancelled && !options.keepSourceFilesAfterImport && !scan.isExternalFolder {
            let moveStart = Date()
            progressEmitter.update(force: true) {
                $0.phaseTitle = "Moving Imported Data to Done"
                $0.detail = "Archiving processed folders to Import/Done..."
                $0.fractionCompleted = 0.96
            }

            let df = DateFormatter()
            df.locale = Locale(identifier: "en_US_POSIX")
            df.dateFormat = "yy-MM-dd_HH-mm-ss"
            let sessionTS = df.string(from: Date())

            var dirsToArchive: [URL] = []
            if options.importPlaces, let placeDir = scan.placeDirectory {
                dirsToArchive.append(placeDir)
            }
            // Only archive full timeline folders when NOT date-range filtered (so remaining dates stay available in Import/Arc)
            if options.importTimeline && !options.useDateRangeFilter {
                if let tiDir = scan.timelineItemDirectory {
                    dirsToArchive.append(tiDir)
                }
                if let sampleDir = scan.locomotionSampleDirectory {
                    dirsToArchive.append(sampleDir)
                }
                let summaryDir = scan.rootURL.appendingPathComponent("TimelineRangeSummary")
                var isDir: ObjCBool = false
                if FileManager.default.fileExists(atPath: summaryDir.path, isDirectory: &isDir), isDir.boolValue {
                    dirsToArchive.append(summaryDir)
                }
            }

            for dirURL in dirsToArchive {
                do {
                    try FileManagerUtil.shared.moveDirectoryToImportDone(dirURL, sessionTimestamp: sessionTS)
                } catch {
                    errors.append(ImportFileError(
                        filename: dirURL.lastPathComponent,
                        error: "Imported, failed to move folder to Done: \(error.localizedDescription)"
                    ))
                }
            }

            if !dirsToArchive.isEmpty {
                try? FileManagerUtil.shared.cleanupEmptyFolders(in: "Import/Arc")
                // Keep the Import/Arc drop folder present so the user still sees it in the Files app
                let arcDropDir = ArcBackupScanner.defaultAppImportRoot()
                if !FileManager.default.fileExists(atPath: arcDropDir.path) {
                    try? FileManager.default.createDirectory(at: arcDropDir, withIntermediateDirectories: true)
                }
            }
            timer.addTime("Move to Import/Done", Date().timeIntervalSince(moveStart))
        }

        progressEmitter.update(force: true) {
            $0.phaseTitle = cancelFlag.isCancelled
                ? "Import Canceled"
                : (options.isDryRun ? "Dry Run Complete" : "Import Complete")
            $0.detail = cancelFlag.isCancelled ? "Stopped safely." : "Finished"
            $0.fractionCompleted = 1.0
        }
        let finalProgress = progressEmitter.snapshot()

        return ArcImportReport(
            isDryRun: options.isDryRun,
            wasCanceled: cancelFlag.isCancelled,
            placesAdded: finalProgress.placesAdded,
            placesMerged: finalProgress.placesMerged,
            placesDuplicates: finalProgress.placesDuplicates,
            daysCreated: daysCreated,
            daysSkippedExisting: daysSkippedExisting,
            daysMerged: daysMerged,
            daysReplaced: daysReplaced,
            daysEmptySkipped: daysEmptySkipped,
            totalVisitsImported: totalVisits,
            totalTracksImported: totalTracks,
            unknownTracksCount: unknownTracksCount,
            corruptDaysRepaired: corruptDaysRepaired.sorted(),
            roundTripsAbsorbed: totalRoundTripsAbsorbed,
            dayPreviews: dayPreviews.sorted { $0.dateString < $1.dateString },
            errors: errors,
            timingReport: timer.entries,
            startedAt: startedAt,
            endedAt: Date()
        )
    }

    // MARK: - Phase 1 Helper: Places

    private struct PlacesPhaseOutput {
        let mergedPlaces: [Place]
        let addedCount: Int
        let mergedCount: Int
        let duplicateCount: Int
        let errors: [ImportFileError]
    }

    private static func processPlacesPhase(
        placeDirectory: URL,
        existingPlaces: [Place],
        options: ArcImportOptions,
        storage: ArcImportStorage,
        cancelFlag: ImportCancelFlag,
        onUpdate: (Int, Int, Int, Double, String) -> Void
    ) -> PlacesPhaseOutput {
        let fm = FileManager.default
        var jsonFiles: [URL] = []
        if let enumerator = fm.enumerator(at: placeDirectory, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) {
            while let url = enumerator.nextObject() as? URL {
                if url.pathExtension.lowercased() == "json" {
                    jsonFiles.append(url)
                }
            }
        }

        var placeIndex = ImportPlaceIndex(places: existingPlaces)
        var effectiveById: [String: Place] = Dictionary(uniqueKeysWithValues: existingPlaces.map { ($0.placeId, $0) })
        var addedOrder: [String] = []
        var addedById: [String: Place] = [:]
        var editedOrder: [String] = []
        var editedById: [String: (original: Place, edited: Place)] = [:]
        var errors: [ImportFileError] = []

        var addedCount = 0
        var mergedCount = 0
        var duplicateCount = 0
        let total = max(jsonFiles.count, 1)

        for (idx, fileURL) in jsonFiles.enumerated() {
            if cancelFlag.isCancelled { break }
            if idx == 0 || (idx + 1) % 50 == 0 || idx + 1 == jsonFiles.count {
                onUpdate(addedCount, mergedCount, duplicateCount, Double(idx + 1) / Double(total), "Place \(idx + 1) of \(jsonFiles.count)")
            }

            autoreleasepool {
                do {
                    let data = try Data(contentsOf: fileURL)
                    let fallbackId = fileURL.deletingPathExtension().lastPathComponent
                    guard let place = try parseArcPlace(data: data, fallbackPlaceId: fallbackId) else {
                        return
                    }

                    let match = placeIndex.findDuplicate(
                        for: place,
                        distanceThreshold: options.placeImportOptions.duplicateDistanceThreshold
                    )

                    let duplicate: Place?
                    switch match {
                    case .byId(let existing), .byNameAndLocation(let existing):
                        duplicate = existing
                    case .sameNameDifferentLocation, .none:
                        duplicate = nil
                    }

                    if let duplicate {
                        duplicateCount += 1
                        if !options.placeImportOptions.ignoreDuplicates {
                            let (updated, changed) = ImportProgressView.mergedPlace(
                                existing: duplicate,
                                imported: place,
                                options: options.placeImportOptions
                            )
                            if changed {
                                placeIndex.update(original: duplicate, edited: updated)
                                effectiveById[updated.placeId] = updated
                                if addedById[updated.placeId] != nil {
                                    // Newly added in this same run: update in-place rather than emitting a separate edit.
                                    addedById[updated.placeId] = updated
                                } else if let existingEdit = editedById[duplicate.placeId] {
                                    editedById[duplicate.placeId] = (original: existingEdit.original, edited: updated)
                                } else {
                                    editedOrder.append(duplicate.placeId)
                                    editedById[duplicate.placeId] = (original: duplicate, edited: updated)
                                    mergedCount += 1
                                }
                            }
                        }
                    } else {
                        placeIndex.insert(place)
                        effectiveById[place.placeId] = place
                        addedOrder.append(place.placeId)
                        addedById[place.placeId] = place
                        addedCount += 1
                    }
                } catch {
                    errors.append(ImportFileError(filename: fileURL.lastPathComponent, error: error.localizedDescription))
                }
            }
        }

        let addedPlaces = addedOrder.compactMap { addedById[$0] }
        let editedPairs = editedOrder.compactMap { editedById[$0] }

        if !options.isDryRun && (!addedPlaces.isEmpty || !editedPairs.isEmpty) {
            do {
                try storage.savePlaces(added: addedPlaces, edited: editedPairs)
            } catch {
                errors.append(ImportFileError(filename: "places.json", error: error.localizedDescription))
            }
        }

        return PlacesPhaseOutput(
            mergedPlaces: Array(effectiveById.values),
            addedCount: addedCount,
            mergedCount: mergedCount,
            duplicateCount: duplicateCount,
            errors: errors
        )
    }

    // MARK: - Phase 2 Helper: Compact TimelineItem Scan

    private struct TimelineScanOutput {
        let byUTCDay: [String: [ArcTimelineItemSummary]]
        let corruptUTCDays: Set<String>
        let errors: [ImportFileError]
    }

    private static func scanTimelineItems(
        directory: URL,
        expectedFileCount: Int,
        filterStartDate: Date?,
        filterEndDate: Date?,
        cancelFlag: ImportCancelFlag,
        onPhaseProgress: @escaping @Sendable (Double, String) -> Void
    ) -> TimelineScanOutput {
        // Sub-stage 1 (0.00 -> 0.15): Enumerate TimelineItem/*.json files with live progress
        let fm = FileManager.default
        var jsonFiles: [URL] = []
        jsonFiles.reserveCapacity(max(expectedFileCount, 1024))
        let denomExpected = max(expectedFileCount, 1)
        if let enumerator = fm.enumerator(at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            var enumeratedCount = 0
            while let url = enumerator.nextObject() as? URL {
                if cancelFlag.isCancelled { break }
                if url.pathExtension.lowercased() == "json" {
                    jsonFiles.append(url)
                    enumeratedCount += 1
                    if enumeratedCount % 2_000 == 0 {
                        let ratio = min(1.0, Double(enumeratedCount) / Double(denomExpected))
                        let label = expectedFileCount > 0
                            ? "Listing timeline files (\(enumeratedCount) / \(expectedFileCount))..."
                            : "Listing timeline files (\(enumeratedCount))..."
                        onPhaseProgress(0.15 * ratio, label)
                    }
                }
            }
        }

        let total = jsonFiles.count
        guard total > 0, !cancelFlag.isCancelled else {
            return TimelineScanOutput(byUTCDay: [:], corruptUTCDays: [], errors: [])
        }
        onPhaseProgress(0.15, "Analyzing \(total) timeline items...")

        // Pre-compute byte patterns for ultra-fast pre-filtering before JSONDecoder runs:
        // Nearly 50% of Arc TimelineItem backups have "deleted":true!
        let deletedTrueBytes = Data("\"deleted\":true".utf8)
        let deletedTrueSpaceBytes = Data("\"deleted\": true".utf8)

        // When filtering a date range, pre-compute allowed "YYYY-" prefixes (with 1-year margin for Dec/Jan)
        var allowedYearTokens: [Data]? = nil
        if let fStart = filterStartDate, let fEnd = filterEndDate {
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = TimeZone(secondsFromGMT: 0)!
            let y1 = cal.component(.year, from: fStart) - 1
            let y2 = cal.component(.year, from: fEnd) + 1
            if y2 >= y1 && (y2 - y1) <= 15 {
                allowedYearTokens = (y1...y2).map { Data("\"\($0)-".utf8) }
            }
        }

        // Sub-stage 2 (0.15 -> 0.88): Bounded parallel scan leaving CPU headroom for @MainActor UI rendering
        let workerCount = min(4, max(1, ProcessInfo.processInfo.activeProcessorCount - 1))
        let chunkSize = (total + workerCount - 1) / workerCount

        final class WorkerBucket: @unchecked Sendable {
            var items: [String: ArcTimelineItemSummary] = [:]
            var errors: [ImportFileError] = []
        }

        final class ScanCounters: @unchecked Sendable {
            private let lock = NSLock()
            private var processed = 0
            private var active = 0

            func add(processed dp: Int, active da: Int) -> (processed: Int, active: Int) {
                lock.withLock {
                    processed += dp
                    active += da
                    return (processed, active)
                }
            }
        }

        let buckets = (0..<workerCount).map { _ in WorkerBucket() }
        let counters = ScanCounters()

        DispatchQueue.concurrentPerform(iterations: workerCount) { workerIdx in
            let startIdx = workerIdx * chunkSize
            let endIdx = min(total, startIdx + chunkSize)
            guard startIdx < endIdx else { return }

            let bucket = buckets[workerIdx]
            let decoder = JSONDecoder()
            var pendingProcessed = 0
            var pendingActive = 0

            for idx in startIdx..<endIdx {
                if cancelFlag.isCancelled { break }
                let url = jsonFiles[idx]
                pendingProcessed += 1

                autoreleasepool {
                    do {
                        let data = try Data(contentsOf: url)
                        // Fast skip for deleted Arc tombstones (~50% of all files!)
                        if data.range(of: deletedTrueBytes) != nil || data.range(of: deletedTrueSpaceBytes) != nil {
                            return
                        }
                        // Fast skip for out-of-range years when date filter is active
                        if let yearTokens = allowedYearTokens {
                            var matchesYear = false
                            for token in yearTokens {
                                if data.range(of: token) != nil {
                                    matchesYear = true
                                    break
                                }
                            }
                            if !matchesYear { return }
                        }

                        let raw = try decoder.decode(RawArcTimelineItem.self, from: data)
                        if raw.deleted == true { return }
                        guard let start = ArcDateHelper.parseISO8601(raw.startDate),
                              let end = ArcDateHelper.parseISO8601(raw.endDate),
                              end >= start else { return }

                        if let fStart = filterStartDate, end < fStart { return }
                        if let fEnd = filterEndDate, start > fEnd { return }

                        let itemId = raw.itemId ?? url.deletingPathExtension().lastPathComponent
                        let lastSaved = raw.lastSaved ?? ""
                        let isNew = bucket.items[itemId] == nil
                        if let existing = bucket.items[itemId], existing.lastSaved >= lastSaved {
                            return
                        }

                        bucket.items[itemId] = ArcTimelineItemSummary(
                            itemId: itemId,
                            isVisit: raw.isVisit ?? false,
                            startDate: start,
                            endDate: end,
                            lastSaved: lastSaved,
                            placeId: raw.placeId,
                            customTitle: raw.customTitle,
                            streetAddress: raw.streetAddress,
                            centerLat: raw.center?.latitude,
                            centerLon: raw.center?.longitude,
                            activityType: raw.activityType,
                            manualActivityType: raw.manualActivityType ?? false,
                            stepCount: max(0, raw.stepCount ?? 0)
                        )
                        if isNew { pendingActive += 1 }
                    } catch {
                        if bucket.errors.count < 25 {
                            bucket.errors.append(ImportFileError(filename: url.lastPathComponent, error: error.localizedDescription))
                        }
                    }
                }

                if pendingProcessed >= 200 {
                    let totals = counters.add(processed: pendingProcessed, active: pendingActive)
                    pendingProcessed = 0
                    pendingActive = 0
                    let current = min(totals.processed, total)
                    let ratio = Double(current) / Double(total)
                    onPhaseProgress(
                        0.15 + 0.73 * ratio,
                        "Analyzing timeline items (\(current) / \(total)) • \(totals.active) active"
                    )
                }
            }

            if pendingProcessed > 0 || pendingActive > 0 {
                let totals = counters.add(processed: pendingProcessed, active: pendingActive)
                let current = min(totals.processed, total)
                let ratio = Double(current) / Double(total)
                onPhaseProgress(
                    0.15 + 0.73 * ratio,
                    "Analyzing timeline items (\(current) / \(total)) • \(totals.active) active"
                )
            }
        }

        if cancelFlag.isCancelled {
            return TimelineScanOutput(byUTCDay: [:], corruptUTCDays: [], errors: [])
        }

        // Sub-stage 3 (0.88 -> 1.00): Merge buckets & build day index with live progress
        let estimatedActive = buckets.reduce(0) { $0 + $1.items.count }
        onPhaseProgress(0.88, "Deduplicating \(estimatedActive) active items...")

        var dedupById: [String: ArcTimelineItemSummary] = [:]
        dedupById.reserveCapacity(estimatedActive)
        var errors: [ImportFileError] = []

        for (bIdx, bucket) in buckets.enumerated() {
            if cancelFlag.isCancelled { break }
            for (itemId, summary) in bucket.items {
                if let existing = dedupById[itemId], existing.lastSaved >= summary.lastSaved {
                    continue
                }
                dedupById[itemId] = summary
            }
            if errors.count < 100 {
                errors.append(contentsOf: bucket.errors.prefix(100 - errors.count))
            }
            let mergeFrac = Double(bIdx + 1) / Double(max(buckets.count, 1))
            onPhaseProgress(0.88 + 0.05 * mergeFrac, "Deduplicating active items (\(dedupById.count))...")
        }

        var byUTCDay: [String: [ArcTimelineItemSummary]] = [:]
        var dayCounts: [String: Int] = [:]
        var dayDegenCounts: [String: Int] = [:]

        let activeTotal = max(dedupById.count, 1)
        var organizedCount = 0

        for item in dedupById.values {
            if cancelFlag.isCancelled { break }
            organizedCount += 1
            if organizedCount % 2_500 == 0 || organizedCount == dedupById.count {
                let ratio = Double(organizedCount) / Double(activeTotal)
                onPhaseProgress(
                    0.93 + 0.07 * ratio,
                    "Organizing day index (\(organizedCount) / \(dedupById.count) items)..."
                )
            }

            let startDay = ArcDateHelper.utcDayString(item.startDate)
            let endDay = ArcDateHelper.utcDayString(item.endDate)
            dayCounts[startDay, default: 0] += 1
            if item.endDate.timeIntervalSince(item.startDate) <= 2.0 {
                dayDegenCounts[startDay, default: 0] += 1
            }

            byUTCDay[startDay, default: []].append(item)
            if endDay != startDay {
                // Multi-day spanning item (e.g. overnight visit, lockdown stay, or long flight): index up to 31 days
                var cursor = item.startDate.addingTimeInterval(86_400)
                var guardDays = 0
                while cursor <= item.endDate && guardDays < 31 {
                    let curStr = ArcDateHelper.utcDayString(cursor)
                    if curStr != startDay {
                        byUTCDay[curStr, default: []].append(item)
                    }
                    cursor = cursor.addingTimeInterval(86_400)
                    guardDays += 1
                }
                if guardDays < 31 && byUTCDay[endDay]?.last?.itemId != item.itemId {
                    byUTCDay[endDay, default: []].append(item)
                }
            }
            // Also index adjacent UTC day when an item ends near/after late UTC evening (positive TZ spillover like 23:15Z -> next local day CET!)
            // or starts early UTC morning (negative TZ spillover like 01:00Z -> previous local day EST!)
            let endSecOfDay = Int(floor(item.endDate.timeIntervalSince1970)).quotientAndRemainder(dividingBy: 86_400).remainder
            let normalizedEndSec = endSecOfDay < 0 ? endSecOfDay + 86_400 : endSecOfDay
            if normalizedEndSec >= 36_000 { // >= 10:00 UTC -> can be next day in UTC+1..+14
                let nextDay = ArcDateHelper.utcDayString(item.endDate.addingTimeInterval(86_400))
                if byUTCDay[nextDay]?.last?.itemId != item.itemId {
                    byUTCDay[nextDay, default: []].append(item)
                }
            }
            let startSecOfDay = Int(floor(item.startDate.timeIntervalSince1970)).quotientAndRemainder(dividingBy: 86_400).remainder
            let normalizedStartSec = startSecOfDay < 0 ? startSecOfDay + 86_400 : startSecOfDay
            if normalizedStartSec <= 43_200 { // <= 12:00 UTC -> can be previous day in UTC-1..-12
                let prevDay = ArcDateHelper.utcDayString(item.startDate.addingTimeInterval(-86_400))
                if byUTCDay[prevDay]?.last?.itemId != item.itemId {
                    byUTCDay[prevDay, default: []].append(item)
                }
            }
        }

        var corruptDays = Set<String>()
        for (day, count) in dayCounts {
            if count > 150 || (dayDegenCounts[day] ?? 0) >= 20 {
                corruptDays.insert(day)
            }
        }

        return TimelineScanOutput(byUTCDay: byUTCDay, corruptUTCDays: corruptDays, errors: errors)
    }

    // MARK: - Sample Extraction, Filtering & Downsampling

    private static func convertSample(_ raw: RawArcSample) -> ArcSamplePoint? {
        guard let sampleId = raw.sampleId,
              let date = ArcDateHelper.parseISO8601(raw.date),
              let loc = raw.location,
              let lat = loc.latitude,
              let lon = loc.longitude,
              lat.isFinite, lon.isFinite,
              abs(lat) <= 90, abs(lon) <= 180,
              !(lat == 0 && lon == 0) else {
            return nil
        }

        let hAcc = loc.horizontalAccuracy ?? 0.0
        if hAcc < 0 || !hAcc.isFinite { return nil }

        let vAcc = (loc.verticalAccuracy != nil && loc.verticalAccuracy!.isFinite && loc.verticalAccuracy! >= 0) ? loc.verticalAccuracy : nil
        let speed = (loc.speed != nil && loc.speed!.isFinite && loc.speed! >= 0) ? loc.speed : nil
        let course = (loc.course != nil && loc.course!.isFinite && loc.course! >= 0) ? loc.course : nil
        let alt = (loc.altitude != nil && loc.altitude!.isFinite) ? loc.altitude : nil

        return ArcSamplePoint(
            sampleId: sampleId,
            date: date,
            lastSaved: raw.lastSaved ?? "",
            lat: lat.roundedTo5DecimalPlaces(),
            lon: lon.roundedTo5DecimalPlaces(),
            altitude: alt,
            horizontalAccuracy: hAcc,
            verticalAccuracy: vAcc,
            speed: speed,
            course: course,
            secondsFromGMT: raw.secondsFromGMT,
            stepHz: max(0.0, raw.stepHz ?? 0.0),
            movingState: raw.movingState ?? "uncertain",
            recordingState: raw.recordingState,
            timelineItemId: raw.timelineItemId,
            classifiedType: raw.classifiedType,
            confirmedType: raw.confirmedType,
            coreMotionActivityType: raw.coreMotionActivityType
        )
    }

    private static func filteredWeeksInRange(
        _ sortedWeeks: [String],
        startDate: Date,
        endDate: Date
    ) -> [String] {
        let paddedStart = startDate.addingTimeInterval(-10 * 86_400)
        let paddedEnd = endDate.addingTimeInterval(10 * 86_400)
        return sortedWeeks.filter { wk in
            guard let mon = ArcDateHelper.mondayUTC(forISOWeek: wk) else { return true }
            let sun = mon.addingTimeInterval(7 * 86_400)
            return sun >= paddedStart && mon <= paddedEnd
        }
    }

    private static func filteredSortedWeeks(
        weekMap: [String: [URL]],
        useDateFilter: Bool,
        startDate: Date,
        endDate: Date
    ) -> [String] {
        let sorted = weekMap.keys.sorted()
        guard useDateFilter else { return sorted }
        return filteredWeeksInRange(sorted, startDate: startDate, endDate: endDate)
    }

    /// Filters raw GPS samples by horizontal accuracy (preserving Moves-era `hAcc == 0`), never letting multi-km cell-tower junk through.
    static func filterSamplesByAccuracy(
        _ samples: [ArcSamplePoint],
        maxAccuracy: Double = 100.0,
        fallbackAccuracy: Double = 250.0
    ) -> [ArcSamplePoint] {
        let sorted = samples.sorted { $0.date < $1.date }
        let good = sorted.filter { $0.horizontalAccuracy <= maxAccuracy }
        if good.count >= 2 { return good }
        let fallback = sorted.filter { $0.horizontalAccuracy <= fallbackAccuracy }
        if !fallback.isEmpty { return fallback }
        return sorted.filter { $0.horizontalAccuracy <= 1000.0 }
    }

    /// Downsamples track points to match Life2Gpx's update interval while preserving start/end, sharp turns, and large jumps.
    static func downsampleTrackPoints(_ points: [ArcSamplePoint], intervalSeconds: Int) -> [ArcSamplePoint] {
        guard points.count > 2 else { return points }
        let minInterval = Double(max(5, intervalSeconds))
        let halfInterval = max(5.0, minInterval * 0.5)

        var kept: [ArcSamplePoint] = [points[0]]
        for i in 1..<(points.count - 1) {
            let p = points[i]
            let prev = kept[kept.count - 1]
            let dt = p.date.timeIntervalSince(prev.date)
            if dt >= minInterval {
                kept.append(p)
                continue
            }
            if dt >= halfInterval {
                let dist = haversineMeters(prev.lat, prev.lon, p.lat, p.lon)
                let sharpTurn: Bool
                if let c1 = prev.course, let c2 = p.course {
                    let rawDiff = abs(c2 - c1).truncatingRemainder(dividingBy: 360.0)
                    let angle = min(rawDiff, 360.0 - rawDiff)
                    sharpTurn = angle >= 45.0 && dist >= 25.0
                } else {
                    sharpTurn = false
                }
                if sharpTurn || dist >= 250.0 {
                    kept.append(p)
                }
            }
        }
        if let last = points.last, kept.last?.date != last.date {
            kept.append(last)
        }
        return kept
    }

    private static func estimateSteps(from samples: [ArcSamplePoint]) -> Int {
        guard samples.count > 1 else { return 0 }
        var total = 0.0
        for i in 1..<samples.count {
            let dt = samples[i].date.timeIntervalSince(samples[i - 1].date)
            if dt > 0 && dt <= 120 && samples[i].stepHz > 0 {
                total += samples[i].stepHz * dt
            }
        }
        return Int(total.rounded())
    }

    struct TrackSpeedStats {
        let distanceMeters: Double
        let durationSeconds: Double
        let gpsAvgKmh: Double
        let p90Kmh: Double
        let maxJumpMeters: Double
    }

    static func trackStats(_ points: [ArcSamplePoint]) -> TrackSpeedStats {
        guard points.count > 1 else {
            return TrackSpeedStats(distanceMeters: 0, durationSeconds: 0, gpsAvgKmh: 0, p90Kmh: 0, maxJumpMeters: 0)
        }
        var dist = 0.0
        var maxJump = 0.0
        var segmentSpeeds: [Double] = []
        segmentSpeeds.reserveCapacity(points.count)

        for i in 1..<points.count {
            let segDist = haversineMeters(points[i - 1].lat, points[i - 1].lon, points[i].lat, points[i].lon)
            dist += segDist
            if segDist > maxJump { maxJump = segDist }
            let dt = points[i].date.timeIntervalSince(points[i - 1].date)
            if dt >= 5.0 {
                let kmh = (segDist / dt) * 3.6
                if kmh.isFinite && kmh <= 1200.0 {
                    segmentSpeeds.append(kmh)
                }
            }
        }

        let dur = max(0, points.last!.date.timeIntervalSince(points.first!.date))
        let avgKmh = dur > 0 ? (dist / dur) * 3.6 : 0

        let p90Kmh: Double
        if !segmentSpeeds.isEmpty {
            segmentSpeeds.sort()
            let idx = min(segmentSpeeds.count - 1, Int(Double(segmentSpeeds.count) * 0.9))
            p90Kmh = segmentSpeeds[idx]
        } else {
            p90Kmh = avgKmh
        }

        return TrackSpeedStats(
            distanceMeters: dist,
            durationSeconds: dur,
            gpsAvgKmh: avgKmh,
            p90Kmh: p90Kmh,
            maxJumpMeters: maxJump
        )
    }

    /// Detects Moves-imported tracks (2013-2017): no CoreMotion activity, no GPS speed sensor, no stepHz, and hAcc == 0.
    static func isMovesEraSamples(_ samples: [ArcSamplePoint]) -> Bool {
        guard !samples.isEmpty else { return false }
        var zeroAccCount = 0
        for s in samples {
            if s.coreMotionActivityType != nil { return false }
            if s.speed != nil { return false }
            if s.stepHz > 0 { return false }
            if s.horizontalAccuracy == 0 { zeroAccCount += 1 }
        }
        return Double(zeroAccCount) / Double(samples.count) >= 0.8
    }

    // MARK: - Historical Timezone Resolution

    private static func resolveDayTimezoneOffset(
        dayString: String,
        nearbySamples: [ArcSamplePoint],
        candidateItems: [ArcTimelineItemSummary],
        placeResolver: ArcPlaceResolver
    ) -> Int {
        // 1. Majority of sample secondsFromGMT whose local date matches dayString
        var votes: [Int: Int] = [:]
        for s in nearbySamples {
            if let off = s.secondsFromGMT {
                if ArcDateHelper.localDateString(for: s.date, secondsFromGMT: off) == dayString {
                    votes[off, default: 0] += 1
                }
            }
        }
        if let best = votes.max(by: { $0.value < $1.value })?.key {
            return best
        }

        // 2. Exact historical DST lookup using Life2Gpx's bundled SwiftTimeZoneLookup on the day's representative coordinate!
        let midday = ArcDateHelper.utcDayBounds(forDateString: dayString, secondsFromGMT: 0)?.start.addingTimeInterval(43_200) ?? Date()
        if let firstSample = nearbySamples.first,
           let tz = TimeZoneResolver.shared.resolve(latitude: firstSample.lat, longitude: firstSample.lon) {
            return tz.secondsFromGMT(for: midday)
        }
        for item in candidateItems {
            if let lat = item.centerLat, let lon = item.centerLon,
               let tz = TimeZoneResolver.shared.resolve(latitude: lat, longitude: lon) {
                return tz.secondsFromGMT(for: midday)
            }
            if let place = placeResolver.resolve(placeId: item.placeId, latitude: item.centerLat, longitude: item.centerLon) {
                if let tz = TimeZoneResolver.shared.resolve(latitude: place.center.latitude, longitude: place.center.longitude) {
                    return tz.secondsFromGMT(for: midday)
                }
                if let off = place.secondsFromGMT {
                    return off
                }
            }
        }
        return 0
    }

    // MARK: - Hybrid Day Reconstruction (Normal Days)

    private static func reconstructHybridDay(
        dayItems: [ArcTimelineItemSummary],
        daySamples: [ArcSamplePoint],
        dayBounds: (start: Date, end: Date),
        dayTZ: Int,
        placeResolver: ArcPlaceResolver,
        knownTrackTypes: Set<String>,
        options: ArcImportOptions,
        roundTripMaxPoints: Int,
        roundTripUnknownRadius: Double,
        autoMergeUnknownMax: Int,
        autoMergeKnownMin: Int
    ) async -> (visits: [ArcReconstructedVisit], tracks: [ArcReconstructedTrack], rtAbsorbed: Int) {
        var samplesByItemId: [String: [ArcSamplePoint]] = [:]
        for s in daySamples {
            if let iid = s.timelineItemId {
                samplesByItemId[iid, default: []].append(s)
            }
        }

        var visits: [ArcReconstructedVisit] = []
        var tracks: [ArcReconstructedTrack] = []

        for item in dayItems {
            let clampedStart = max(item.startDate, dayBounds.start)
            let clampedEnd = min(item.endDate, dayBounds.end)
            let isCarryover = item.startDate < dayBounds.start
            let totalDuration = max(1.0, item.endDate.timeIntervalSince(item.startDate))
            let dayDuration = max(0.0, clampedEnd.timeIntervalSince(clampedStart))
            let proratedSteps: Int
            if isCarryover || item.endDate > dayBounds.end {
                proratedSteps = Int((Double(item.stepCount) * (dayDuration / totalDuration)).rounded())
            } else {
                proratedSteps = item.stepCount
            }

            var itemSamples = samplesByItemId[item.itemId] ?? []
            if itemSamples.isEmpty && !item.isVisit {
                // Time-window fallback for samples without timelineItemId
                itemSamples = daySamples.filter { $0.date >= clampedStart && $0.date <= clampedEnd }
            }

            let accurateSamples = filterSamplesByAccuracy(itemSamples)
            let hzSteps = estimateSteps(from: accurateSamples)

            if item.isVisit {
                // Resolve by placeId FIRST so centerless multi-day Arc visits (198+ in real backups!) keep valid coordinates!
                let placeById = placeResolver.resolve(placeId: item.placeId, latitude: nil, longitude: nil)
                let lat: Double
                let lon: Double
                if let cLat = item.centerLat, let cLon = item.centerLon,
                   cLat.isFinite, cLon.isFinite, !(cLat == 0 && cLon == 0) {
                    lat = cLat
                    lon = cLon
                } else if !accurateSamples.isEmpty {
                    lat = accurateSamples.reduce(0.0) { $0 + $1.lat } / Double(accurateSamples.count)
                    lon = accurateSamples.reduce(0.0) { $0 + $1.lon } / Double(accurateSamples.count)
                } else if let p = placeById {
                    lat = p.center.latitude
                    lon = p.center.longitude
                } else {
                    continue
                }

                let place = placeById ?? placeResolver.resolve(placeId: item.placeId, latitude: lat, longitude: lon)
                let finalLat = (place?.center.latitude ?? lat).roundedTo5DecimalPlaces()
                let finalLon = (place?.center.longitude ?? lon).roundedTo5DecimalPlaces()
                let bestAcc = accurateSamples.map(\.horizontalAccuracy).min()
                let ele = place?.elevation ?? accurateSamples.compactMap(\.altitude).first

                visits.append(ArcReconstructedVisit(
                    time: clampedStart,
                    endTime: clampedEnd,
                    lat: finalLat,
                    lon: finalLon,
                    place: place,
                    name: place?.name ?? item.customTitle,
                    address: place?.streetAddress ?? item.streetAddress,
                    steps: proratedSteps,
                    rawItemSteps: item.stepCount,
                    hzSteps: hzSteps,
                    secondsFromGMT: accurateSamples.first?.secondsFromGMT ?? dayTZ,
                    horizontalAccuracy: bestAcc,
                    elevation: ele,
                    isCarryover: isCarryover
                ))
            } else {
                guard !accurateSamples.isEmpty else { continue }
                let downsampled = downsampleTrackPoints(accurateSamples, intervalSeconds: options.downsampleIntervalSeconds)
                guard !downsampled.isEmpty else { continue }

                // Compute speed/p90 metrics on full accurateSamples BEFORE downsampling so urban stops & peak speeds stay accurate.
                let fullStats = trackStats(accurateSamples)
                let movesEra = isMovesEraSamples(accurateSamples)
                let confirmedSampleType = majorityConfirmedActivity(accurateSamples, knownTrackTypes: knownTrackTypes)

                // In Moves-imported data (2013-2017):
                // - Real walking/cycling/running have sample.confirmedType set ("walking", "cycling", "running").
                // - Moves "transport" (car/bus/metro/train/plane) has sample.confirmedType == nil, while Arc's legacy importer
                //   bogusly stamped TimelineItem.activityType="walking" (manualActivityType=true) and sample.classifiedType="walking"!
                let isMovesUnconfirmedTransport = movesEra && confirmedSampleType == nil

                var resolvedType: String?
                if movesEra {
                    if let confirmed = confirmedSampleType {
                        resolvedType = confirmed
                    } else {
                        // Moves "transport": NEVER trust Arc's sensorless sample.classifiedType (which misfires both
                        // 'walking' and 'airplane' on normal car drives!). Only trust explicit non-walking item types + physics.
                        let rawItemType = mapArcActivityType(item.activityType, knownTrackTypeIDs: knownTrackTypes)
                        let motorizedTypes: Set<String> = ["automotive", "train", "plane", "boat", "bus", "motorcycle"]
                        if let rawItemType, motorizedTypes.contains(rawItemType) {
                            resolvedType = rawItemType
                        } else {
                            resolvedType = speedFallbackType(stats: fullStats, isMovesTransport: true)
                        }
                    }
                } else {
                    resolvedType = mapArcActivityType(item.activityType, knownTrackTypeIDs: knownTrackTypes)
                }

                // Physical speed sanity guard:
                // 1. Definite flight (>150km & >250km/h avg or >350km/h p90) can never be cycling/driving/walking.
                // 2. Moves-era walking sanity override (even if confirmedType was walking on a car ride!).
                let isDefiniteFlight = fullStats.distanceMeters > 150_000.0 && (fullStats.gpsAvgKmh > 250.0 || fullStats.p90Kmh > 350.0)
                let suspectedFalseWalking = (resolvedType == "walking" && fullStats.distanceMeters > 300.0 && (fullStats.gpsAvgKmh > 10.0 || (fullStats.distanceMeters > 800.0 && fullStats.p90Kmh > 22.0)))
                if isDefiniteFlight {
                    resolvedType = "plane"
                } else if suspectedFalseWalking {
                    resolvedType = nil
                }

                let specializedArcTypes: Set<String> = ["boat", "train", "plane", "motorcycle", "bus", "skiing", "hiking", "snowboarding", "rowing"]

                let provisionalTrack = ArcReconstructedTrack(
                    type: resolvedType ?? "unknown",
                    points: downsampled,
                    steps: proratedSteps,
                    rawItemSteps: item.stepCount,
                    hzSteps: hzSteps,
                    secondsFromGMT: downsampled.first?.secondsFromGMT ?? dayTZ
                )

                // Do NOT run Life2Gpx CoreMotion rules on Moves-era tracks (Moves has no CoreMotion sensor data,
                // and Arc's broken Moves classifiedType="walking" would trigger "Running from Walking" on car rides!).
                if options.applyLife2GpxRules && !isDefiniteFlight && !movesEra {
                    let shouldRunRules = resolvedType == nil
                        || (!item.manualActivityType && !specializedArcTypes.contains(resolvedType ?? ""))
                    if shouldRunRules {
                        let gpxCandidate = makeGPXTrack(from: provisionalTrack)
                        let prevWp = visits.last.map { makeGPXWaypoint(from: $0) }
                        let evaluatedTracks = await ActivityRulesManager.shared.classifyOffline(
                            track: gpxCandidate,
                            previousWaypoint: prevWp,
                            nextWaypoint: nil
                        )

                        if evaluatedTracks.count > 1 && !item.manualActivityType {
                            // Life2Gpx's split rules cleanly separated distinct motion segments!
                            for sub in evaluatedTracks {
                                let subPoints = extractSamples(matching: sub, from: downsampled)
                                guard !subPoints.isEmpty else { continue }
                                let subRawType = sub.type ?? resolvedType ?? majoritySampleActivity(subPoints, knownTrackTypes: knownTrackTypes) ?? speedFallbackType(subPoints)
                                let subType = enforcePhysicalSpeedSanity(type: subRawType, points: subPoints)
                                let subHz = estimateSteps(from: subPoints)
                                tracks.append(ArcReconstructedTrack(
                                    type: subType,
                                    points: subPoints,
                                    steps: subHz,
                                    rawItemSteps: 0,
                                    hzSteps: subHz,
                                    secondsFromGMT: subPoints.first?.secondsFromGMT ?? dayTZ
                                ))
                            }
                            continue
                        } else if let singleType = evaluatedTracks.first?.type, !singleType.isEmpty, singleType.lowercased() != "unknown" {
                            resolvedType = singleType
                        }
                    }
                }

                if resolvedType == nil {
                    resolvedType = majoritySampleActivity(accurateSamples, knownTrackTypes: knownTrackTypes, allowWalkingFromMoves: !movesEra)
                        ?? (suspectedFalseWalking ? speedFallbackType(stats: fullStats, isMovesTransport: isMovesUnconfirmedTransport) : nil)
                        ?? speedFallbackIfClear(stats: fullStats, points: accurateSamples)
                }

                let finalTrackType = enforcePhysicalSpeedSanity(
                    type: resolvedType ?? "unknown",
                    stats: fullStats,
                    isMovesTransport: isMovesUnconfirmedTransport
                )

                tracks.append(ArcReconstructedTrack(
                    type: finalTrackType,
                    points: downsampled,
                    steps: proratedSteps,
                    rawItemSteps: item.stepCount,
                    hzSteps: hzSteps,
                    secondsFromGMT: downsampled.first?.secondsFromGMT ?? dayTZ
                ))
            }
        }

        return postprocessDay(
            visits: visits,
            tracks: tracks,
            applyCleanup: options.applyLife2GpxRules,
            roundTripMaxPoints: roundTripMaxPoints,
            roundTripUnknownRadius: roundTripUnknownRadius,
            autoMergeUnknownMax: autoMergeUnknownMax,
            autoMergeKnownMin: autoMergeKnownMin
        )
    }

    // MARK: - Corrupt Flip-Flop & Sample-Only Day Reconstruction

    static func reconstructDayFromRawSamples(
        daySamples: [ArcSamplePoint],
        dayBounds: (start: Date, end: Date),
        dayTZ: Int,
        previousDayClosingVisit: ArcReconstructedVisit?,
        placeResolver: ArcPlaceResolver,
        knownTrackTypes: Set<String>,
        options: ArcImportOptions,
        roundTripMaxPoints: Int,
        roundTripUnknownRadius: Double,
        autoMergeUnknownMax: Int,
        autoMergeKnownMin: Int
    ) async -> (visits: [ArcReconstructedVisit], tracks: [ArcReconstructedTrack], rtAbsorbed: Int) {
        let pts = filterSamplesByAccuracy(daySamples, maxAccuracy: 65.0, fallbackAccuracy: 150.0)
        guard !pts.isEmpty else { return ([], [], 0) }

        let dwellRadius = 45.0       // tighter dwell radius catches neighborhood walks (e.g. 190m on 2021-04-24)
        let minVisitSeconds = 180.0  // 3-minute dwell threshold

        enum RawSegment {
            case visit([ArcSamplePoint])
            case track([ArcSamplePoint])
        }

        var segments: [RawSegment] = []
        var i = 0
        let n = pts.count

        while i < n {
            var sumLat = pts[i].lat
            var sumLon = pts[i].lon
            var count = 1
            var j = i + 1

            while j < n {
                let cLat = sumLat / Double(count)
                let cLon = sumLon / Double(count)
                let d = haversineMeters(cLat, cLon, pts[j].lat, pts[j].lon)
                if d <= dwellRadius {
                    sumLat += pts[j].lat
                    sumLon += pts[j].lon
                    count += 1
                    j += 1
                } else if j + 1 < n && haversineMeters(cLat, cLon, pts[j + 1].lat, pts[j + 1].lon) <= dwellRadius {
                    // Single GPS jitter spike lookahead
                    j += 1
                } else {
                    break
                }
            }

            let cluster = Array(pts[i..<j])
            let duration = cluster.last!.date.timeIntervalSince(cluster.first!.date)
            if duration >= minVisitSeconds || (j == n && count >= 2 && duration >= 60.0) {
                segments.append(.visit(cluster))
                i = j
            } else {
                if case .track(var existing) = segments.last {
                    existing.append(pts[i])
                    segments[segments.count - 1] = .track(existing)
                } else {
                    segments.append(.track([pts[i]]))
                }
                i += 1
            }
        }

        var visits: [ArcReconstructedVisit] = []
        var tracks: [ArcReconstructedTrack] = []

        for (segIdx, seg) in segments.enumerated() {
            switch seg {
            case .visit(let cluster):
                let sortedByAcc = cluster.sorted { $0.horizontalAccuracy < $1.horizontalAccuracy }
                let topHalf = Array(sortedByAcc.prefix(max(1, sortedByAcc.count / 2)))
                let lat = (topHalf.reduce(0.0) { $0 + $1.lat } / Double(topHalf.count)).roundedTo5DecimalPlaces()
                let lon = (topHalf.reduce(0.0) { $0 + $1.lon } / Double(topHalf.count)).roundedTo5DecimalPlaces()
                let place = placeResolver.resolve(placeId: nil, latitude: lat, longitude: lon)
                let steps = estimateSteps(from: cluster)

                // Midnight carryover anchor if the day opens stationary at the same place as previous day's closing visit
                var visitStart = cluster.first!.date
                var isCarryover = false
                if segIdx == 0,
                   let prev = previousDayClosingVisit,
                   (prev.place?.placeId == place?.placeId && place != nil) || haversineMeters(prev.lat, prev.lon, lat, lon) <= 100.0 {
                    visitStart = dayBounds.start
                    isCarryover = true
                }

                visits.append(ArcReconstructedVisit(
                    time: visitStart,
                    endTime: cluster.last!.date,
                    lat: (place?.center.latitude ?? lat).roundedTo5DecimalPlaces(),
                    lon: (place?.center.longitude ?? lon).roundedTo5DecimalPlaces(),
                    place: place,
                    name: place?.name,
                    address: place?.streetAddress,
                    steps: steps,
                    rawItemSteps: 0,
                    hzSteps: steps,
                    secondsFromGMT: cluster.first?.secondsFromGMT ?? dayTZ,
                    horizontalAccuracy: topHalf.first?.horizontalAccuracy,
                    elevation: place?.elevation ?? topHalf.compactMap(\.altitude).first,
                    isCarryover: isCarryover
                ))

            case .track(var rawPts):
                // Anchor track cleanly to immediately preceding/following dwell boundary if track has only 1-2 points
                if rawPts.count < 2, segIdx > 0, case .visit(let prevCluster) = segments[segIdx - 1], let lastPrev = prevCluster.last {
                    rawPts.insert(lastPrev, at: 0)
                }
                let downsampled = downsampleTrackPoints(rawPts, intervalSeconds: options.downsampleIntervalSeconds)
                guard !downsampled.isEmpty else { continue }
                let steps = estimateSteps(from: rawPts)

                var type: String? = nil
                if options.applyLife2GpxRules {
                    let temp = ArcReconstructedTrack(
                        type: "unknown",
                        points: downsampled,
                        steps: steps,
                        rawItemSteps: 0,
                        hzSteps: steps,
                        secondsFromGMT: downsampled.first?.secondsFromGMT ?? dayTZ
                    )
                    let gpxTrack = makeGPXTrack(from: temp)
                    let evaluated = await ActivityRulesManager.shared.classifyOffline(
                        track: gpxTrack,
                        previousWaypoint: visits.last.map { makeGPXWaypoint(from: $0) },
                        nextWaypoint: nil
                    )
                    if let t = evaluated.first?.type, !t.isEmpty, t.lowercased() != "unknown" {
                        type = t
                    }
                }
                if type == nil {
                    type = majoritySampleActivity(rawPts, knownTrackTypes: knownTrackTypes) ?? speedFallbackType(downsampled)
                }
                let saneType = enforcePhysicalSpeedSanity(type: type ?? "unknown", points: downsampled)

                tracks.append(ArcReconstructedTrack(
                    type: saneType,
                    points: downsampled,
                    steps: steps,
                    rawItemSteps: 0,
                    hzSteps: steps,
                    secondsFromGMT: downsampled.first?.secondsFromGMT ?? dayTZ
                ))
            }
        }

        return postprocessDay(
            visits: visits,
            tracks: tracks,
            applyCleanup: true,
            roundTripMaxPoints: roundTripMaxPoints,
            roundTripUnknownRadius: roundTripUnknownRadius,
            autoMergeUnknownMax: autoMergeUnknownMax,
            autoMergeKnownMin: autoMergeKnownMin
        )
    }

    // MARK: - Life2Gpx Post-Processing Passes

    static func postprocessDay(
        visits: [ArcReconstructedVisit],
        tracks: [ArcReconstructedTrack],
        applyCleanup: Bool,
        roundTripMaxPoints: Int,
        roundTripUnknownRadius: Double,
        autoMergeUnknownMax: Int,
        autoMergeKnownMin: Int
    ) -> (visits: [ArcReconstructedVisit], tracks: [ArcReconstructedTrack], rtAbsorbed: Int) {
        var events: [ArcTimelineEvent] = []
        events.reserveCapacity(visits.count + tracks.count)
        for v in visits { events.append(.visit(v)) }
        for t in tracks where !t.points.isEmpty { events.append(.track(t)) }
        events.sort { $0.startTime < $1.startTime }

        // Pass 0: Deduplicate Arc's repeated HealthKit-bin stepCount values & cap physically impossible track steps
        var lastRawSteps: Int? = nil
        var lastRawTime: Date? = nil
        for i in 0..<events.count {
            switch events[i] {
            case .visit(var v):
                if v.rawItemSteps > 0 {
                    if lastRawSteps == v.rawItemSteps,
                       let lt = lastRawTime,
                       v.time.timeIntervalSince(lt) < 1200 {
                        v.steps = v.hzSteps
                    } else {
                        lastRawSteps = v.rawItemSteps
                        lastRawTime = v.time
                    }
                }
                events[i] = .visit(v)

            case .track(var t):
                if t.rawItemSteps > 0 {
                    if lastRawSteps == t.rawItemSteps,
                       let lt = lastRawTime,
                       t.startTimeSafe.timeIntervalSince(lt) < 1200 {
                        t.steps = t.hzSteps
                    } else {
                        lastRawSteps = t.rawItemSteps
                        lastRawTime = t.startTimeSafe
                    }
                }
                if t.steps > 0 {
                    let dur = max(10.0, t.durationSafe)
                    let maxPlausible = Int(dur * 3.5)
                    if t.steps > maxPlausible {
                        t.steps = min(t.hzSteps, maxPlausible)
                    }
                }
                events[i] = .track(t)
            }
        }

        guard applyCleanup else {
            return extractVisitsAndTracks(from: events, roundTripsAbsorbed: 0)
        }

        func sameVisitLocation(_ w1: ArcReconstructedVisit, _ w2: ArcReconstructedVisit) -> (same: Bool, radius: Double) {
            if let p1 = w1.place, let p2 = w2.place, p1.placeId == p2.placeId {
                return (true, max(p1.radius, p2.radius))
            }
            let d = haversineMeters(w1.lat, w1.lon, w2.lat, w2.lon)
            let r1 = w1.place?.radius ?? roundTripUnknownRadius
            let r2 = w2.place?.radius ?? roundTripUnknownRadius
            let radius = max(r1, r2)
            if d <= radius {
                return (true, radius)
            }
            let a1 = (w1.address ?? "").trim().lowercased()
            let a2 = (w2.address ?? "").trim().lowercased()
            if !a1.isEmpty && a1 == a2 && d <= 150.0 {
                return (true, max(radius, 150.0))
            }
            return (false, radius)
        }

        // Pass 1: Multi-track Round-Trip Filter (W1 -> 1..3 short tracks -> W2 at same location)
        var roundTripsAbsorbed = 0
        var changed = true
        while changed {
            changed = false
            var nextEvents: [ArcTimelineEvent] = []
            var i = 0
            while i < events.count {
                if case .visit(var w1) = events[i] {
                    var j = i + 1
                    while j < events.count && (j - i) <= 3 {
                        if case .track = events[j] { j += 1 } else { break }
                    }
                    if j > i + 1 && j < events.count, case .visit(let w2) = events[j] {
                        var midTracks: [ArcReconstructedTrack] = []
                        var totalPoints = 0
                        var maxDistFromW1 = 0.0
                        for k in (i + 1)..<j {
                            if case .track(let tr) = events[k] {
                                midTracks.append(tr)
                                totalPoints += tr.points.count
                                for pt in tr.points {
                                    maxDistFromW1 = max(maxDistFromW1, haversineMeters(w1.lat, w1.lon, pt.lat, pt.lon))
                                }
                            }
                        }

                        let (isSame, radius) = sameVisitLocation(w1, w2)
                        let excursionDuration = w2.time.timeIntervalSince(w1.endTime)
                        let withinLocalFootprint = maxDistFromW1 <= max(radius * 2.5, 250.0) && excursionDuration < 900.0
                        if isSame && (totalPoints <= roundTripMaxPoints || withinLocalFootprint) {
                            let absorbedSteps = midTracks.reduce(0) { $0 + $1.steps } + w2.steps
                            w1.steps += absorbedSteps
                            if w2.endTime > w1.endTime { w1.endTime = w2.endTime }
                            if w1.place == nil, let p2 = w2.place {
                                w1.place = p2
                                w1.name = p2.name
                            }
                            if (w1.address ?? "").isEmpty, let a2 = w2.address {
                                w1.address = a2
                            }
                            nextEvents.append(.visit(w1))
                            i = j + 1
                            roundTripsAbsorbed += 1
                            changed = true
                            continue
                        }
                    }
                }
                nextEvents.append(events[i])
                i += 1
            }
            events = nextEvents
        }

        // Pass 2: Collapse ONLY consecutive same-location visits (preserves evening return-home!)
        var collapsed: [ArcTimelineEvent] = []
        for ev in events {
            if case .visit(let cur) = ev, case .visit(var prev) = collapsed.last {
                let (isSame, _) = sameVisitLocation(prev, cur)
                if isSame {
                    if cur.time < prev.endTime {
                        prev.steps = max(prev.steps, cur.steps)
                    } else {
                        prev.steps += cur.steps
                    }
                    if cur.endTime > prev.endTime { prev.endTime = cur.endTime }
                    if prev.place == nil, let p = cur.place {
                        prev.place = p
                        prev.name = p.name
                    }
                    if (prev.address ?? "").isEmpty, let a = cur.address {
                        prev.address = a
                    }
                    collapsed[collapsed.count - 1] = .visit(prev)
                    continue
                }
            }
            collapsed.append(ev)
        }
        events = collapsed

        // Pass 3: AutomaticTrackMerger + Contiguous Same-Type Track Merge (no intervening visit)
        var merged: [ArcTimelineEvent] = []
        for ev in events {
            if case .track(let cur) = ev, case .track(var prev) = merged.last {
                let t1 = normalizedTypeKey(prev.type)
                let t2 = normalizedTypeKey(cur.type)

                if t1 == t2 {
                    prev.points.append(contentsOf: cur.points)
                    prev.steps += cur.steps
                    merged[merged.count - 1] = .track(prev)
                    continue
                }
                if t1 == "unknown" && t2 != "unknown"
                    && prev.points.count <= autoMergeUnknownMax
                    && cur.points.count >= autoMergeKnownMin {
                    var combined = cur
                    combined.points.insert(contentsOf: prev.points, at: 0)
                    combined.steps += prev.steps
                    merged[merged.count - 1] = .track(combined)
                    continue
                }
                if t2 == "unknown" && t1 != "unknown"
                    && cur.points.count <= autoMergeUnknownMax
                    && prev.points.count >= autoMergeKnownMin {
                    prev.points.append(contentsOf: cur.points)
                    prev.steps += cur.steps
                    merged[merged.count - 1] = .track(prev)
                    continue
                }
            }
            merged.append(ev)
        }

        return extractVisitsAndTracks(from: merged, roundTripsAbsorbed: roundTripsAbsorbed)
    }

    private static func extractVisitsAndTracks(
        from events: [ArcTimelineEvent],
        roundTripsAbsorbed: Int
    ) -> (visits: [ArcReconstructedVisit], tracks: [ArcReconstructedTrack], rtAbsorbed: Int) {
        var visits: [ArcReconstructedVisit] = []
        var tracks: [ArcReconstructedTrack] = []
        for ev in events {
            switch ev {
            case .visit(let v): visits.append(v)
            case .track(let t): tracks.append(t)
            }
        }
        return (visits, tracks, roundTripsAbsorbed)
    }

    private static func normalizedTypeKey(_ type: String) -> String {
        let trimmed = type.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed.isEmpty ? "unknown" : trimmed
    }

    // MARK: - Classification & GPX Building Helpers

    private static func majorityConfirmedActivity(_ samples: [ArcSamplePoint], knownTrackTypes: Set<String>) -> String? {
        var votes: [String: Int] = [:]
        var confirmedCount = 0
        for s in samples {
            if let mapped = mapArcActivityType(s.confirmedType, knownTrackTypeIDs: knownTrackTypes) {
                votes[mapped, default: 0] += 1
                confirmedCount += 1
            }
        }
        // Require confirmedType on at least 20% of samples so 1 stray sample doesn't override Moves transport
        guard confirmedCount > 0, Double(confirmedCount) / Double(max(samples.count, 1)) >= 0.2 else {
            return nil
        }
        return votes.max(by: { $0.value < $1.value })?.key
    }

    private static func majoritySampleActivity(
        _ samples: [ArcSamplePoint],
        knownTrackTypes: Set<String>,
        allowWalkingFromMoves: Bool = true
    ) -> String? {
        var votes: [String: Int] = [:]
        for s in samples {
            let raw = s.confirmedType ?? s.classifiedType ?? s.coreMotionActivityType
            if !allowWalkingFromMoves, s.confirmedType == nil, raw?.lowercased() == "walking" {
                continue
            }
            if let mapped = mapArcActivityType(raw, knownTrackTypeIDs: knownTrackTypes) {
                votes[mapped, default: 0] += 1
            }
        }
        return votes.max(by: { $0.value < $1.value })?.key
    }

    /// Prevents physically impossible classifications (flights as cycling, 35 km/h running for 18 km, 66 km/h city driving as cycling, or Moves false-walking).
    static func enforcePhysicalSpeedSanity(
        type: String,
        points: [ArcSamplePoint],
        isMovesTransport: Bool = false
    ) -> String {
        enforcePhysicalSpeedSanity(type: type, stats: trackStats(points), isMovesTransport: isMovesTransport)
    }

    static func enforcePhysicalSpeedSanity(
        type: String,
        stats: TrackSpeedStats,
        isMovesTransport: Bool = false
    ) -> String {
        // 1. Flight override (> 150 km at > 250 km/h avg or > 350 km/h p90)
        if stats.distanceMeters > 150_000.0 && (stats.gpsAvgKmh > 250.0 || stats.p90Kmh > 350.0) {
            return "plane"
        }

        let lower = normalizedTypeKey(type)

        // 1b. Reverse plane sanity guard: no real airplane flies < 80 km or drives around the city at 22-67 km/h!
        // Allow genuine airplane-mode flights (distance >= 80 km with real airspeed OR a >= 80 km mid-flight GPS dropout jump).
        if lower == "plane" {
            let looksLikeRealFlight = stats.distanceMeters >= 80_000.0
                && (stats.gpsAvgKmh >= 180.0 || stats.p90Kmh >= 250.0 || stats.maxJumpMeters >= 80_000.0)
            if !looksLikeRealFlight {
                return speedFallbackType(stats: stats, isMovesTransport: true)
            }
        }

        // 2. High-speed rail override (> 20 km with > 150 km/h avg or > 190 km/h p90)
        if stats.distanceMeters > 20_000.0 && (stats.gpsAvgKmh > 150.0 || stats.p90Kmh > 190.0),
           ["walking", "running", "cycling", "automotive", "unknown"].contains(lower) {
            return "train"
        }

        // 3. Impossible walking (> 10 km/h avg over > 300m, or > 22 km/h p90 over > 800m)
        if lower == "walking",
           stats.distanceMeters > 300.0,
           (stats.gpsAvgKmh > 10.0 || (stats.distanceMeters > 800.0 && stats.p90Kmh > 22.0)) {
            return speedFallbackType(stats: stats, isMovesTransport: isMovesTransport)
        }

        // 4. Impossible running (> 22 km/h avg or > 28 km/h p90 over > 500m — nobody sustains Usain Bolt speed!)
        if lower == "running",
           stats.distanceMeters > 500.0,
           (stats.gpsAvgKmh > 22.0 || stats.p90Kmh > 28.0) {
            return speedFallbackType(stats: stats, isMovesTransport: isMovesTransport)
        }

        // 5. Impossible cycling (> 45 km/h avg or > 42 km/h p90 over > 1 km — catches city cars hitting 45-67 km/h between lights!)
        if lower == "cycling",
           stats.distanceMeters > 1_000.0,
           (stats.gpsAvgKmh > 45.0 || stats.p90Kmh > 42.0) {
            return speedFallbackType(stats: stats, isMovesTransport: isMovesTransport)
        }

        return type
    }

    private static func speedFallbackType(_ points: [ArcSamplePoint], isMovesTransport: Bool = false) -> String {
        speedFallbackType(stats: trackStats(points), isMovesTransport: isMovesTransport)
    }

    private static func speedFallbackType(stats: TrackSpeedStats, isMovesTransport: Bool = false) -> String {
        if stats.distanceMeters > 150_000 && (stats.gpsAvgKmh > 250 || stats.p90Kmh > 350) { return "plane" }
        if stats.distanceMeters > 20_000 && (stats.gpsAvgKmh > 150 || stats.p90Kmh > 190) { return "train" }
        if isMovesTransport { return "automotive" }
        if stats.gpsAvgKmh > 22 || stats.p90Kmh > 32 { return "automotive" }
        if stats.gpsAvgKmh > 10 { return "cycling" }
        return "walking"
    }

    private static func speedFallbackIfClear(stats: TrackSpeedStats, points: [ArcSamplePoint]) -> String? {
        guard stats.distanceMeters >= 150, stats.durationSeconds >= 30 else { return nil }
        if stats.distanceMeters > 150_000 && (stats.gpsAvgKmh > 250 || stats.p90Kmh > 350) { return "plane" }
        if stats.distanceMeters > 20_000 && (stats.gpsAvgKmh > 150 || stats.p90Kmh > 190) { return "train" }
        if stats.gpsAvgKmh > 22 || stats.p90Kmh > 32 { return "automotive" }
        if stats.gpsAvgKmh <= 7.5 && points.contains(where: { $0.stepHz >= 1.0 }) { return "walking" }
        return nil
    }

    private static func extractSamples(matching gpxTrack: GPXTrack, from source: [ArcSamplePoint]) -> [ArcSamplePoint] {
        let times = Set(gpxTrack.segments.flatMap(\.points).compactMap(\.time))
        return source.filter { times.contains($0.date) }
    }

    private static func coreMotionFlags(for sample: ArcSamplePoint, isMovesEra: Bool = false) -> [String: String] {
        var flags: [String: String] = [:]
        let cm = (sample.coreMotionActivityType ?? "").lowercased()
        if ["walking", "running", "cycling", "automotive", "stationary"].contains(cm) {
            flags[cm.capitalized] = "True"
            flags[GPXExtensionKey.activityConfidence.rawValue] = ActivityConfidenceValue.high.rawValue
            return flags
        }

        // For Moves-era samples (no CoreMotion, no speed, no stepHz), never fabricate <Walking>True</Walking>
        // from Arc's broken unconfirmed classifiedType!
        if isMovesEra && sample.confirmedType == nil {
            return flags
        }

        let src = (sample.confirmedType ?? sample.classifiedType ?? "").lowercased()
        let conf = (sample.confirmedType != nil) ? ActivityConfidenceValue.high.rawValue : ActivityConfidenceValue.medium.rawValue
        switch src {
        case "walking":
            flags[GPXExtensionKey.walking.rawValue] = "True"
            flags[GPXExtensionKey.activityConfidence.rawValue] = conf
        case "running":
            flags[GPXExtensionKey.running.rawValue] = "True"
            flags[GPXExtensionKey.activityConfidence.rawValue] = conf
        case "cycling":
            flags[GPXExtensionKey.cycling.rawValue] = "True"
            flags[GPXExtensionKey.activityConfidence.rawValue] = conf
        case "car", "bus", "taxi", "train", "metro", "subway", "tram", "motorcycle", "automotive":
            flags[GPXExtensionKey.automotive.rawValue] = "True"
            flags[GPXExtensionKey.activityConfidence.rawValue] = conf
        case "stationary":
            flags[GPXExtensionKey.stationary.rawValue] = "True"
            flags[GPXExtensionKey.activityConfidence.rawValue] = conf
        default:
            if sample.stepHz >= 1.2 {
                flags[sample.stepHz < 2.4 ? GPXExtensionKey.walking.rawValue : GPXExtensionKey.running.rawValue] = "True"
                flags[GPXExtensionKey.activityConfidence.rawValue] = ActivityConfidenceValue.low.rawValue
            }
        }
        return flags
    }

    static func makeGPXWaypoint(from visit: ArcReconstructedVisit) -> GPXWaypoint {
        let wp = GPXWaypoint(latitude: visit.lat, longitude: visit.lon)
        wp.time = visit.time
        if let ele = visit.elevation { wp.elevation = ele.roundedTo5DecimalPlaces() }
        wp.name = visit.name

        var extData: [String: String] = [
            GPXExtensionKey.timezoneOffset.rawValue: String(visit.secondsFromGMT)
        ]
        if visit.steps > 0 {
            extData[GPXExtensionKey.steps.rawValue] = String(visit.steps)
        }
        if let hacc = visit.horizontalAccuracy {
            extData[GPXExtensionKey.horizontalPrecision.rawValue] = String(hacc.roundedTo5DecimalPlaces())
        }
        if let address = visit.address, !address.isEmpty {
            extData[GPXExtensionKey.address.rawValue] = address
        }

        let exts = GPXExtensions()
        exts.append(at: nil, contents: extData)
        wp.extensions = exts

        if let place = visit.place {
            _ = GPXUtils.updateWaypointMetadataFromPlace(updatedWaypoint: wp, place: place)
        }
        return wp
    }

    static func makeGPXTrack(from track: ArcReconstructedTrack) -> GPXTrack {
        let gpxTrack = GPXTrack()
        let normType = normalizedTypeKey(track.type)
        gpxTrack.type = (normType == "unknown") ? nil : normType

        let trackIsMovesEra = isMovesEraSamples(track.points)
        let seg = GPXTrackSegment()
        for (idx, pt) in track.points.enumerated() {
            let tp = GPXTrackPoint(latitude: pt.lat, longitude: pt.lon)
            tp.time = pt.date
            if let alt = pt.altitude { tp.elevation = alt.roundedTo5DecimalPlaces() }

            var extData: [String: String] = [
                GPXExtensionKey.horizontalPrecision.rawValue: String(pt.horizontalAccuracy.roundedTo5DecimalPlaces()),
                GPXExtensionKey.timezoneOffset.rawValue: String(pt.secondsFromGMT ?? track.secondsFromGMT)
            ]
            if let vacc = pt.verticalAccuracy {
                extData[GPXExtensionKey.verticalPrecision.rawValue] = String(vacc.roundedTo5DecimalPlaces())
            }
            if let speed = pt.speed {
                extData[GPXExtensionKey.speed.rawValue] = String(speed.roundedTo5DecimalPlaces())
            }
            if let course = pt.course {
                extData[GPXExtensionKey.course.rawValue] = String(course.roundedTo5DecimalPlaces())
            }
            for (k, v) in coreMotionFlags(for: pt, isMovesEra: trackIsMovesEra) {
                extData[k] = v
            }
            if idx == track.points.count - 1 && track.steps > 0 {
                extData[GPXExtensionKey.steps.rawValue] = String(track.steps)
            }

            let exts = GPXExtensions()
            exts.append(at: nil, contents: extData)
            tp.extensions = exts
            seg.add(trackpoint: tp)
        }

        gpxTrack.add(trackSegment: seg)
        return gpxTrack
    }

    // MARK: - Conservative Non-Overlapping Merge

    /// Preserves EVERY existing Life2Gpx waypoint and track untouched; only inserts incoming Arc items
    /// that do not overlap any existing track (60s margin) or existing waypoint (120s margin).
    static func mergeNonOverlapping(
        existingWaypoints: [GPXWaypoint],
        existingTracks: [GPXTrack],
        incomingWaypoints: [GPXWaypoint],
        incomingTracks: [GPXTrack]
    ) -> (waypoints: [GPXWaypoint], tracks: [GPXTrack], addedAny: Bool) {
        let trackMargin: TimeInterval = 60
        let waypointMargin: TimeInterval = 120

        let existingTrackSpans: [(start: Date, end: Date)] = existingTracks.compactMap { trk in
            let pts = trk.segments.flatMap(\.points).compactMap(\.time)
            guard let s = pts.min(), let e = pts.max() else { return nil }
            return (s.addingTimeInterval(-trackMargin), e.addingTimeInterval(trackMargin))
        }
        let existingWpTimes: [Date] = existingWaypoints.compactMap(\.time)

        func overlapsExisting(start: Date, end: Date) -> Bool {
            for span in existingTrackSpans {
                if start <= span.end && end >= span.start { return true }
            }
            for wt in existingWpTimes {
                if wt >= start.addingTimeInterval(-waypointMargin) && wt <= end.addingTimeInterval(waypointMargin) {
                    return true
                }
            }
            return false
        }

        var mergedWaypoints = existingWaypoints
        var mergedTracks = existingTracks
        var addedAny = false

        for wp in incomingWaypoints {
            guard let t = wp.time else { continue }
            if !overlapsExisting(start: t, end: t) {
                mergedWaypoints.append(wp)
                addedAny = true
            }
        }

        for trk in incomingTracks {
            let pts = trk.segments.flatMap(\.points).compactMap(\.time)
            guard let s = pts.min(), let e = pts.max() else { continue }
            if !overlapsExisting(start: s, end: e) {
                mergedTracks.append(trk)
                addedAny = true
            }
        }

        mergedWaypoints.sort { ($0.time ?? Date.distantPast) < ($1.time ?? Date.distantPast) }
        mergedTracks.sort {
            ($0.segments.first?.points.first?.time ?? Date.distantPast)
                < ($1.segments.first?.points.first?.time ?? Date.distantPast)
        }
        return (mergedWaypoints, mergedTracks, addedAny)
    }

    private static func makeDayPreviewItems(
        visits: [ArcReconstructedVisit],
        tracks: [ArcReconstructedTrack],
        dayTZ: Int
    ) -> [ArcDryRunItemPreview] {
        var events: [ArcTimelineEvent] = visits.map { .visit($0) } + tracks.map { .track($0) }
        events.sort { $0.startTime < $1.startTime }
        return events.map { ev in
            switch ev {
            case .visit(let v):
                let label = v.name ?? v.address ?? "Unnamed Visit"
                return ArcDryRunItemPreview(
                    localTimeString: ArcDateHelper.localTimeString(for: v.time, secondsFromGMT: dayTZ),
                    isVisit: true,
                    label: label,
                    pointCount: 1,
                    steps: v.steps
                )
            case .track(let t):
                let ts = t.points.first?.date ?? Date()
                return ArcDryRunItemPreview(
                    localTimeString: ArcDateHelper.localTimeString(for: ts, secondsFromGMT: dayTZ),
                    isVisit: false,
                    label: t.type,
                    pointCount: t.points.count,
                    steps: t.steps
                )
            }
        }
    }
}

private extension ArcReconstructedTrack {
    var startTimeSafe: Date {
        points.first?.date ?? Date.distantPast
    }

    var durationSafe: TimeInterval {
        guard let first = points.first?.date, let last = points.last?.date else { return 0 }
        return max(0, last.timeIntervalSince(first))
    }
}
