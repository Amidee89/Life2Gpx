import Foundation
import UIKit
import MapKit
import CoreLocation
import CoreGPX

// MARK: - Share Format & Scope

enum ShareExportFormat: String, CaseIterable, Identifiable {
    case gpx = "GPX"
    case pdf = "PDF"

    var id: String { rawValue }
}

enum ShareExportError: LocalizedError {
    case noDataInRange
    case writeFailed(String)

    var errorDescription: String? {
        switch self {
        case .noDataInRange:
            return "No recorded timeline data was found for the selected date range."
        case .writeFailed(let detail):
            return "Could not create export file: \(detail)"
        }
    }
}

struct ShareDayData {
    let date: Date
    let dayKey: String
    let waypoints: [GPXWaypoint]
    let tracks: [GPXTrack]
    let rootGroups: [String: GPXGroupDefinition]
    let timeZone: TimeZone
}

// MARK: - Share Export & PDF Report Service

final class ShareExportService {
    static let shared = ShareExportService()

    private static let fileDayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private init() {}

    // MARK: - Loading Days

    func enumerateDays(from startDate: Date, to endDate: Date, calendar: Calendar = .autoupdatingCurrent) -> [Date] {
        let s = calendar.startOfDay(for: min(startDate, endDate))
        let e = calendar.startOfDay(for: max(startDate, endDate))
        var days: [Date] = []
        var cursor = s
        while cursor <= e {
            days.append(cursor)
            guard let next = calendar.date(byAdding: .day, value: 1, to: cursor) else { break }
            cursor = next
        }
        return days
    }

    func loadDays(from startDate: Date, to endDate: Date, anonymize: Bool) -> [ShareDayData] {
        let days = enumerateDays(from: startDate, to: endDate)
        var rawDays: [(date: Date, dayKey: String, waypoints: [GPXWaypoint], tracks: [GPXTrack], groups: [String: GPXGroupDefinition])] = []
        var allLatitudes: [Double] = []

        let exportSettings = SettingsManager.shared.gpxExportSettings
        let formatter = Self.fileDayFormatter
        formatter.timeZone = Calendar.autoupdatingCurrent.timeZone

        for day in days {
            let fileURL = GPXManager.shared.resolvedFileURL(forDate: day)
            guard FileManager.default.fileExists(atPath: fileURL.path),
                  let parser = GPXParser(withURL: fileURL),
                  let root = parser.parsedData() else {
                continue
            }

            let cleanedTracks = GPXUtils.pruneEmptySegmentsAndTracks(root.tracks)
            guard !root.waypoints.isEmpty || !cleanedTracks.isEmpty else { continue }

            let (filteredWaypoints, filteredTracks) = GPXUtils.exportFilteredCopy(
                waypoints: root.waypoints,
                tracks: cleanedTracks,
                settings: exportSettings
            )
            let rootGroups = GPXUtils.parseRootGroups(from: root.extensions)

            for wp in filteredWaypoints {
                if let lat = wp.latitude { allLatitudes.append(lat) }
            }
            for trk in filteredTracks {
                for seg in trk.segments {
                    for pt in seg.points {
                        if let lat = pt.latitude { allLatitudes.append(lat) }
                    }
                }
            }

            rawDays.append((day, formatter.string(from: day), filteredWaypoints, filteredTracks, rootGroups))
        }

        let anonymizer = anonymize ? DataAnonymizer(latitudes: allLatitudes) : nil
        let utcTZ = TimeZone(secondsFromGMT: 0)!

        return rawDays.map { entry in
            if let anonymizer {
                let anon = anonymizer.anonymizeGPX(
                    waypoints: entry.waypoints,
                    tracks: entry.tracks,
                    rootGroups: entry.groups
                )
                return ShareDayData(
                    date: entry.date,
                    dayKey: entry.dayKey,
                    waypoints: anon.waypoints,
                    tracks: anon.tracks,
                    rootGroups: anon.rootGroups,
                    timeZone: utcTZ
                )
            } else {
                let tz = resolveDisplayTimeZone(waypoints: entry.waypoints, tracks: entry.tracks)
                return ShareDayData(
                    date: entry.date,
                    dayKey: entry.dayKey,
                    waypoints: entry.waypoints,
                    tracks: entry.tracks,
                    rootGroups: entry.groups,
                    timeZone: tz
                )
            }
        }
    }

    // MARK: - GPX Export

    func exportGPX(
        from startDate: Date,
        to endDate: Date,
        combineInOneGPX: Bool,
        anonymize: Bool
    ) throws -> [URL] {
        let dayEntries = loadDays(from: startDate, to: endDate, anonymize: anonymize)
        guard !dayEntries.isEmpty else {
            throw ShareExportError.noDataInRange
        }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("Life2GpxExport-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let suffix = anonymize ? "-anonymized" : ""

        if combineInOneGPX || dayEntries.count == 1 {
            var combinedWaypoints: [GPXWaypoint] = []
            var combinedTracks: [GPXTrack] = []
            var combinedGroups: [String: GPXGroupDefinition] = [:]

            for entry in dayEntries {
                combinedWaypoints.append(contentsOf: entry.waypoints)
                combinedTracks.append(contentsOf: entry.tracks)
                for (k, v) in entry.rootGroups {
                    combinedGroups[k] = v
                }
            }

            combinedWaypoints.sort { ($0.time ?? .distantPast) < ($1.time ?? .distantPast) }
            combinedTracks.sort {
                (GPXUtils.trackTimeRange($0)?.start ?? .distantPast) < (GPXUtils.trackTimeRange($1)?.start ?? .distantPast)
            }

            let fileName: String
            if dayEntries.count == 1 {
                fileName = "\(dayEntries[0].dayKey)\(suffix).gpx"
            } else {
                fileName = "\(dayEntries.first!.dayKey)_to_\(dayEntries.last!.dayKey)\(suffix).gpx"
            }

            let outURL = tempDir.appendingPathComponent(fileName)
            try writeGPXFile(waypoints: combinedWaypoints, tracks: combinedTracks, rootGroups: combinedGroups, to: outURL)
            return [outURL]
        } else {
            var urls: [URL] = []
            for entry in dayEntries {
                let fileName = "\(entry.dayKey)\(suffix).gpx"
                let outURL = tempDir.appendingPathComponent(fileName)
                try writeGPXFile(waypoints: entry.waypoints, tracks: entry.tracks, rootGroups: entry.rootGroups, to: outURL)
                urls.append(outURL)
            }
            return urls
        }
    }

    func writeGPXFile(
        waypoints: [GPXWaypoint],
        tracks: [GPXTrack],
        rootGroups: [String: GPXGroupDefinition],
        to url: URL
    ) throws {
        let root = GPXRoot(creator: "Life2Gpx")
        root.waypoints = waypoints
        root.tracks = tracks
        if !rootGroups.isEmpty {
            root.extensions = GPXUtils.updatingRootExtensions(
                root.extensions,
                groups: Array(rootGroups.values)
            )
        }
        let xml = root.gpx()
        do {
            try xml.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            throw ShareExportError.writeFailed(error.localizedDescription)
        }
    }

    // MARK: - Places Export

    func exportPlaces(
        _ places: [Place],
        anonymize: Bool,
        fileNameStem: String = "Life2Gpx-Places"
    ) throws -> URL {
        let placesToWrite = anonymize ? DataAnonymizer.anonymizePlaces(places).places : places
        let data = try DataAnonymizer.encodePlacesJSON(placesToWrite)

        let formatter = Self.fileDayFormatter
        formatter.timeZone = Calendar.autoupdatingCurrent.timeZone
        let stamp = formatter.string(from: Date())
        let suffix = anonymize ? "-anonymized" : ""
        let safeStem = fileNameStem
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let finalStem = safeStem.isEmpty ? "Life2Gpx-Places" : safeStem
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(finalStem)-\(stamp)\(suffix).json")
        try data.write(to: url, options: .atomic)
        return url
    }

    // MARK: - PDF Export

    func exportPDF(
        from startDate: Date,
        to endDate: Date,
        anonymize: Bool
    ) async throws -> URL {
        let dayEntries = loadDays(from: startDate, to: endDate, anonymize: anonymize)
        guard !dayEntries.isEmpty else {
            throw ShareExportError.noDataInRange
        }

        let pdfData = await PDFReportGenerator.generatePDF(days: dayEntries, isAnonymized: anonymize)
        let suffix = anonymize ? "-anonymized" : ""
        let fileName: String
        if dayEntries.count == 1 {
            fileName = "Life2Gpx-\(dayEntries[0].dayKey)\(suffix).pdf"
        } else {
            fileName = "Life2Gpx-\(dayEntries.first!.dayKey)_to_\(dayEntries.last!.dayKey)\(suffix).pdf"
        }

        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
        do {
            try pdfData.write(to: tempURL, options: .atomic)
        } catch {
            throw ShareExportError.writeFailed(error.localizedDescription)
        }
        return tempURL
    }

    private func resolveDisplayTimeZone(waypoints: [GPXWaypoint], tracks: [GPXTrack]) -> TimeZone {
        for wp in waypoints {
            if let raw = wp.extensions?[GPXExtensionKey.timezoneOffset.rawValue].text,
               let secs = Int(raw),
               let tz = TimeZone(secondsFromGMT: secs) {
                return tz
            }
        }
        for trk in tracks {
            for seg in trk.segments {
                for pt in seg.points {
                    if let raw = pt.extensions?[GPXExtensionKey.timezoneOffset.rawValue].text,
                       let secs = Int(raw),
                       let tz = TimeZone(secondsFromGMT: secs) {
                        return tz
                    }
                }
            }
        }
        return Calendar.autoupdatingCurrent.timeZone
    }
}

// MARK: - PDF Report Generator (≥ 1 Fitted Page Per Day with Map)

enum PDFReportGenerator {
    static let pageWidth: CGFloat = 595.2   // A4 portrait points
    static let pageHeight: CGFloat = 841.8
    static let margin: CGFloat = 32.0

    struct TimelineRowModel {
        let isGroupHeader: Bool
        let isGroupChild: Bool
        let timeText: String
        let durationText: String
        let title: String
        let subtitle: String
        let color: UIColor
        let badgeNumber: Int?
        let isTrack: Bool
    }

    struct DayRenderModel {
        let date: Date
        let dayKey: String
        let timeZone: TimeZone
        let rows: [TimelineRowModel]
        let totalMeters: Int
        let totalSteps: Int
        let visitCount: Int
        let trackCount: Int
        let groupCount: Int
        let activityBreakdown: [(label: String, meters: Int, color: UIColor)]
        let mapTracks: [(segments: [[CLLocationCoordinate2D]], color: UIColor)]
        let mapPins: [(coordinate: CLLocationCoordinate2D, label: String, number: Int)]
        let allCoordinates: [CLLocationCoordinate2D]
    }

    static func generatePDF(
        days: [ShareDayData],
        isAnonymized: Bool,
        useLiveMapSnapshots: Bool = true
    ) async -> Data {
        let models = days.map { buildDayModel(from: $0, isAnonymized: isAnonymized) }

        let contentWidth = pageWidth - (margin * 2)
        let mapHeight: CGFloat = 248.0
        let mapPixelSize = CGSize(width: contentWidth, height: mapHeight)

        // Pre-render map images concurrently/sequentially off-main via MKMapSnapshotter
        var mapImages: [UIImage] = []
        for model in models {
            let img = await renderMapImage(
                for: model,
                size: mapPixelSize,
                useLiveSnapshot: useLiveMapSnapshots,
                isAnonymized: isAnonymized
            )
            mapImages.append(img)
        }

        let bounds = CGRect(x: 0, y: 0, width: pageWidth, height: pageHeight)
        let meta: [String: Any] = [
            kCGPDFContextCreator as String: "Life2Gpx",
            kCGPDFContextTitle as String: isAnonymized ? "Life2Gpx Anonymized Timeline Report" : "Life2Gpx Timeline Report"
        ]
        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = meta

        let renderer = UIGraphicsPDFRenderer(bounds: bounds, format: format)

        return renderer.pdfData { ctx in
            let headerDateFormatter = DateFormatter()
            headerDateFormatter.dateStyle = .full
            headerDateFormatter.timeStyle = .none
            headerDateFormatter.timeZone = Calendar.autoupdatingCurrent.timeZone

            for (dayIndex, model) in models.enumerated() {
                let mapImage = mapImages[dayIndex]
                let dayTitle = headerDateFormatter.string(from: model.date)

                ctx.beginPage()
                var y = drawPageHeader(
                    in: ctx.cgContext,
                    dayTitle: dayTitle,
                    timeZone: model.timeZone,
                    isAnonymized: isAnonymized,
                    isContinuation: false
                )

                // Stats strip
                y = drawStatsStrip(in: ctx.cgContext, model: model, startY: y, contentWidth: contentWidth)

                // Map card
                let mapRect = CGRect(x: margin, y: y, width: contentWidth, height: mapHeight)
                drawMapCard(in: ctx.cgContext, image: mapImage, rect: mapRect)
                y = mapRect.maxY + 12

                // Activity breakdown chips (if any)
                if !model.activityBreakdown.isEmpty {
                    y = drawActivityChips(in: ctx.cgContext, activities: model.activityBreakdown, startY: y, contentWidth: contentWidth)
                }

                // Timeline section heading
                y = drawSectionHeading(title: "Timeline", startY: y)

                // Draw rows — adapt row height slightly if everything almost fits on 1 page; overflow cleanly if long
                let availableFirstPageHeight = (pageHeight - margin - 18) - y
                let compactMode = model.rows.count > 0
                    && CGFloat(model.rows.count) * 28.0 > availableFirstPageHeight
                    && CGFloat(model.rows.count) * 22.0 <= availableFirstPageHeight
                let rowHeight: CGFloat = compactMode ? 22.0 : 28.0

                var pageSubIndex = 1
                for row in model.rows {
                    if y + rowHeight > pageHeight - margin - 18 {
                        drawPageFooter(dayKey: model.dayKey, pageSubIndex: pageSubIndex, isAnonymized: isAnonymized)
                        ctx.beginPage()
                        pageSubIndex += 1
                        y = drawPageHeader(
                            in: ctx.cgContext,
                            dayTitle: dayTitle,
                            timeZone: model.timeZone,
                            isAnonymized: isAnonymized,
                            isContinuation: true
                        )
                        y = drawSectionHeading(title: "Timeline (continued)", startY: y)
                    }

                    drawTimelineRow(
                        in: ctx.cgContext,
                        row: row,
                        y: y,
                        height: rowHeight,
                        contentWidth: contentWidth,
                        compact: compactMode
                    )
                    y += rowHeight
                }

                drawPageFooter(dayKey: model.dayKey, pageSubIndex: pageSubIndex, isAnonymized: isAnonymized)
            }
        }
    }

    // MARK: - Day Data Model Builder

    static func buildDayModel(from day: ShareDayData, isAnonymized: Bool) -> DayRenderModel {
        let timeFormatter = DateFormatter()
        timeFormatter.dateFormat = "HH:mm"
        timeFormatter.timeZone = day.timeZone

        enum RawItem {
            case waypoint(GPXWaypoint, Date, Int)
            case track(GPXTrack, Date, Date, Int, Int, Double)

            var startDate: Date {
                switch self {
                case .waypoint(_, let d, _): return d
                case .track(_, let d, _, _, _, _): return d
                }
            }

            var groupId: String? {
                switch self {
                case .waypoint(let wp, _, _): return GPXUtils.groupInfo(for: wp)?.id
                case .track(let trk, _, _, _, _, _): return GPXUtils.groupInfo(for: trk)?.id
                }
            }
        }

        var items: [RawItem] = []
        var allCoords: [CLLocationCoordinate2D] = []
        var mapTracks: [(segments: [[CLLocationCoordinate2D]], color: UIColor)] = []
        var mapPins: [(coordinate: CLLocationCoordinate2D, label: String, number: Int)] = []

        var totalMeters = 0
        var totalSteps = 0
        var activityMeters: [String: Int] = [:]
        var visitNumber = 0

        for wp in day.waypoints {
            guard let t = wp.time else { continue }
            let steps = Int(wp.extensions?[GPXExtensionKey.steps.rawValue].text ?? "0") ?? 0
            totalSteps += steps
            items.append(.waypoint(wp, t, steps))
        }

        for trk in day.tracks {
            guard let range = GPXUtils.trackTimeRange(trk) else { continue }
            var meters = 0.0
            var steps = 0
            var segmentPolylines: [[CLLocationCoordinate2D]] = []

            for seg in trk.segments {
                let coords = seg.points.compactMap { pt -> CLLocationCoordinate2D? in
                    guard let lat = pt.latitude, let lon = pt.longitude else { return nil }
                    return CLLocationCoordinate2D(latitude: lat, longitude: lon)
                }
                if !coords.isEmpty {
                    let displayCoords = isAnonymized ? coords : coords.map { CoordinateConverter.forMapDisplay($0) }
                    allCoords.append(contentsOf: displayCoords)
                    segmentPolylines.append(contentsOf: MapGeometryUtils.splitAntimeridianPolyline(displayCoords))
                }
                for idx in 0..<seg.points.count {
                    steps += Int(seg.points[idx].extensions?[GPXExtensionKey.steps.rawValue].text ?? "0") ?? 0
                    if idx + 1 < seg.points.count {
                        meters += calculateDistance(from: seg.points[idx], to: seg.points[idx + 1])
                    }
                }
            }

            let intMeters = Int(meters)
            totalMeters += intMeters
            totalSteps += steps
            let durationHours = max(0, range.end.timeIntervalSince(range.start) / 3600.0)
            let avgSpeed = durationHours > 0 ? (meters / 1000.0) / durationHours : 0
            let key = (trk.type?.isEmpty == false ? trk.type! : "unknown").lowercased()
            activityMeters[key, default: 0] += intMeters

            let trackUIColor = UIColor(PreferencesManager.shared.color(for: trk.type))
            if !segmentPolylines.isEmpty {
                mapTracks.append((segmentPolylines, trackUIColor))
            }

            items.append(.track(trk, range.start, range.end, intMeters, steps, avgSpeed))
        }

        items.sort { $0.startDate < $1.startDate }

        func makeRow(for item: RawItem, nextStart: Date?, isChild: Bool) -> TimelineRowModel {
            switch item {
            case .waypoint(let wp, let start, let steps):
                return buildWaypointRow(
                    wp: wp,
                    start: start,
                    steps: steps,
                    nextItemStart: nextStart,
                    dayDate: day.date,
                    timeFormatter: timeFormatter,
                    isGroupChild: isChild,
                    isAnonymized: isAnonymized,
                    visitNumber: &visitNumber,
                    allCoords: &allCoords,
                    mapPins: &mapPins
                )
            case .track(let trk, let start, let end, let meters, let steps, let avgSpeed):
                return buildTrackRow(
                    trk: trk,
                    start: start,
                    end: end,
                    meters: meters,
                    steps: steps,
                    avgSpeed: avgSpeed,
                    timeFormatter: timeFormatter,
                    isGroupChild: isChild
                )
            }
        }

        // Build ordered rows with saved group headers
        var rows: [TimelineRowModel] = []
        var activeGroupIds = Set<String>()
        var idx = 0

        while idx < items.count {
            let current = items[idx]
            if let groupId = current.groupId, !groupId.isEmpty {
                var endIdx = idx
                while endIdx + 1 < items.count, items[endIdx + 1].groupId == groupId {
                    endIdx += 1
                }
                let runCount = endIdx - idx + 1
                if runCount >= 2 {
                    activeGroupIds.insert(groupId)
                    let groupMeta = day.rootGroups[groupId]
                    let groupName = groupMeta?.name ?? "Group"
                    let runStart = items[idx].startDate
                    let runEnd: Date = {
                        if endIdx + 1 < items.count { return items[endIdx + 1].startDate }
                        if case .track(_, _, let end, _, _, _) = items[endIdx] { return end }
                        return items[endIdx].startDate
                    }()
                    let runMeters = items[idx...endIdx].reduce(0) { acc, item in
                        if case .track(_, _, _, let m, _, _) = item { return acc + m }
                        return acc
                    }
                    let runSteps = items[idx...endIdx].reduce(0) { acc, item in
                        switch item {
                        case .waypoint(_, _, let s): return acc + s
                        case .track(_, _, _, _, let s, _): return acc + s
                        }
                    }
                    var subParts = ["\(runCount) items"]
                    if runMeters > 0 { subParts.append(formatDistance(runMeters)) }
                    if runSteps > 0 { subParts.append("\(runSteps) steps") }

                    rows.append(TimelineRowModel(
                        isGroupHeader: true,
                        isGroupChild: false,
                        timeText: timeFormatter.string(from: runStart),
                        durationText: calculateDuration(from: runStart, to: runEnd),
                        title: groupName,
                        subtitle: subParts.joined(separator: " • "),
                        color: .systemIndigo,
                        badgeNumber: nil,
                        isTrack: false
                    ))

                    for childIdx in idx...endIdx {
                        rows.append(makeRow(
                            for: items[childIdx],
                            nextStart: childIdx + 1 < items.count ? items[childIdx + 1].startDate : nil,
                            isChild: true
                        ))
                    }
                    idx = endIdx + 1
                    continue
                }
            }

            rows.append(makeRow(
                for: current,
                nextStart: idx + 1 < items.count ? items[idx + 1].startDate : nil,
                isChild: false
            ))
            idx += 1
        }

        let breakdown = activityMeters
            .filter { $0.value > 0 }
            .sorted { $0.value > $1.value }
            .prefix(5)
            .map { key, meters -> (String, Int, UIColor) in
                let displayName = PreferencesManager.shared.trackType(for: key)?.name ?? key.capitalized
                let color = UIColor(PreferencesManager.shared.color(for: key))
                return (displayName, meters, color)
            }

        return DayRenderModel(
            date: day.date,
            dayKey: day.dayKey,
            timeZone: day.timeZone,
            rows: rows,
            totalMeters: totalMeters,
            totalSteps: totalSteps,
            visitCount: day.waypoints.count,
            trackCount: day.tracks.count,
            groupCount: activeGroupIds.count,
            activityBreakdown: Array(breakdown),
            mapTracks: mapTracks,
            mapPins: mapPins,
            allCoordinates: allCoords
        )
    }

    // Typed row builder used inside buildDayModel
    private static func buildWaypointRow(
        wp: GPXWaypoint,
        start: Date,
        steps: Int,
        nextItemStart: Date?,
        dayDate: Date,
        timeFormatter: DateFormatter,
        isGroupChild: Bool,
        isAnonymized: Bool,
        visitNumber: inout Int,
        allCoords: inout [CLLocationCoordinate2D],
        mapPins: inout [(coordinate: CLLocationCoordinate2D, label: String, number: Int)]
    ) -> TimelineRowModel {
        visitNumber += 1
        let name = (wp.name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? wp.name!.trimmingCharacters(in: .whitespacesAndNewlines)
            : "Unknown Place"
        let end = nextItemStart ?? adjustDateToEndOfDayIfNeeded(date: Date(), comparedToDate: dayDate)

        if let lat = wp.latitude, let lon = wp.longitude {
            let raw = CLLocationCoordinate2D(latitude: lat, longitude: lon)
            let display = isAnonymized ? raw : CoordinateConverter.forMapDisplay(raw)
            allCoords.append(display)
            mapPins.append((display, name, visitNumber))
        }

        let subtitle = steps > 0 ? "\(steps) steps" : "Visit"
        return TimelineRowModel(
            isGroupHeader: false,
            isGroupChild: isGroupChild,
            timeText: timeFormatter.string(from: start),
            durationText: calculateDuration(from: start, to: max(start, end)),
            title: name,
            subtitle: subtitle,
            color: .systemBlue,
            badgeNumber: visitNumber,
            isTrack: false
        )
    }

    private static func buildTrackRow(
        trk: GPXTrack,
        start: Date,
        end: Date,
        meters: Int,
        steps: Int,
        avgSpeed: Double,
        timeFormatter: DateFormatter,
        isGroupChild: Bool
    ) -> TimelineRowModel {
        let typeId = trk.type ?? "unknown"
        let title = PreferencesManager.shared.trackType(for: typeId)?.name ?? typeId.capitalized
        let color = UIColor(PreferencesManager.shared.color(for: typeId))

        var parts: [String] = []
        if meters > 0 { parts.append(formatDistance(meters)) }
        if steps > 0 { parts.append("\(steps) steps") }
        if avgSpeed > 0.1 { parts.append(String(format: "%.1f km/h", avgSpeed)) }

        return TimelineRowModel(
            isGroupHeader: false,
            isGroupChild: isGroupChild,
            timeText: timeFormatter.string(from: start),
            durationText: calculateDuration(from: start, to: max(start, end)),
            title: title,
            subtitle: parts.isEmpty ? "Track" : parts.joined(separator: " • "),
            color: color,
            badgeNumber: nil,
            isTrack: true
        )
    }

    // MARK: - Map Snapshot Rendering

    private static func renderMapImage(
        for model: DayRenderModel,
        size: CGSize,
        useLiveSnapshot: Bool,
        isAnonymized: Bool
    ) async -> UIImage {
        guard let region = MapGeometryUtils.boundingRegion(for: model.allCoordinates, paddingFactor: 1.35) else {
            return renderFallbackVectorMap(for: model, size: size, region: nil)
        }

        if useLiveSnapshot {
            let options = MKMapSnapshotter.Options()
            if MapGeometryUtils.isHugeGlobalRange(for: model.allCoordinates) {
                let latMeters = region.span.latitudeDelta * 111_320.0
                let lonMeters = region.span.longitudeDelta * 111_320.0 * max(0.35, cos(region.center.latitude * .pi / 180.0))
                let targetDistance = max(12_000_000.0, min(42_000_000.0, max(latMeters, lonMeters) * 1.6))
                options.camera = MKMapCamera(
                    lookingAtCenter: region.center,
                    fromDistance: targetDistance,
                    pitch: 0,
                    heading: 0
                )
            } else {
                options.region = region
            }
            options.size = size
            options.scale = 2.0
            options.showsBuildings = true
            options.mapType = .standard

            let snapshotter = MKMapSnapshotter(options: options)
            if let snapshot = await startSnapshot(snapshotter) {
                let rect = CGRect(origin: .zero, size: size)
                let allVisible = model.allCoordinates.allSatisfy { rect.insetBy(dx: -12, dy: -12).contains(snapshot.point(for: $0)) }
                if allVisible || !MapGeometryUtils.isHugeGlobalRange(for: model.allCoordinates) {
                    return compositeOverlays(onto: snapshot, model: model, size: size)
                }
            }
        }

        return renderFallbackVectorMap(for: model, size: size, region: region)
    }

    private static func startSnapshot(_ snapshotter: MKMapSnapshotter) async -> MKMapSnapshotter.Snapshot? {
        await withCheckedContinuation { continuation in
            snapshotter.start(with: DispatchQueue.global(qos: .userInitiated)) { snapshot, _ in
                continuation.resume(returning: snapshot)
            }
        }
    }

    private static func compositeOverlays(
        onto snapshot: MKMapSnapshotter.Snapshot,
        model: DayRenderModel,
        size: CGSize
    ) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2.0
        let renderer = UIGraphicsImageRenderer(size: size, format: format)

        return renderer.image { ctx in
            snapshot.image.draw(at: .zero)
            let cg = ctx.cgContext

            // Draw tracks
            cg.setLineCap(.round)
            cg.setLineJoin(.round)
            for track in model.mapTracks {
                for seg in track.segments where seg.count >= 2 {
                    let points = seg.map { snapshot.point(for: $0) }
                    // Subtle white halo for readability over streets
                    cg.setStrokeColor(UIColor.white.withAlphaComponent(0.8).cgColor)
                    cg.setLineWidth(5.5)
                    strokePolyline(points, in: cg)

                    cg.setStrokeColor(track.color.cgColor)
                    cg.setLineWidth(3.2)
                    strokePolyline(points, in: cg)
                }
            }

            // Draw numbered visit pins
            drawPins(
                model.mapPins.map { (snapshot.point(for: $0.coordinate), $0.label, $0.number) },
                in: cg,
                bounds: CGRect(origin: .zero, size: size)
            )
        }
    }

    /// Vector fallback when offline or running in headless unit tests without MapKit tile access.
    private static func renderFallbackVectorMap(
        for model: DayRenderModel,
        size: CGSize,
        region: MKCoordinateRegion?
    ) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2.0
        let renderer = UIGraphicsImageRenderer(size: size, format: format)

        return renderer.image { ctx in
            let cg = ctx.cgContext
            let rect = CGRect(origin: .zero, size: size)
            UIColor.secondarySystemBackground.setFill()
            cg.fill(rect)

            guard let region else {
                let text = "No coordinates available"
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: 12, weight: .medium),
                    .foregroundColor: UIColor.secondaryLabel
                ]
                let tSize = text.size(withAttributes: attrs)
                text.draw(at: CGPoint(x: (size.width - tSize.width) / 2, y: (size.height - tSize.height) / 2), withAttributes: attrs)
                return
            }

            let pad: CGFloat = 20
            let drawRect = rect.insetBy(dx: pad, dy: pad)

            func project(_ coord: CLLocationCoordinate2D) -> CGPoint {
                let lonDelta = MapGeometryUtils.shortestLongitudeDelta(from: region.center.longitude, to: coord.longitude)
                let latDelta = coord.latitude - region.center.latitude
                let xNorm = 0.5 + (lonDelta / max(1e-5, region.span.longitudeDelta))
                let yNorm = 0.5 - (latDelta / max(1e-5, region.span.latitudeDelta))
                return CGPoint(
                    x: drawRect.minX + CGFloat(xNorm) * drawRect.width,
                    y: drawRect.minY + CGFloat(yNorm) * drawRect.height
                )
            }

            cg.setLineCap(.round)
            cg.setLineJoin(.round)
            for track in model.mapTracks {
                for seg in track.segments where seg.count >= 2 {
                    let pts = seg.map(project)
                    cg.setStrokeColor(track.color.cgColor)
                    cg.setLineWidth(3.0)
                    strokePolyline(pts, in: cg)
                }
            }

            drawPins(
                model.mapPins.map { (project($0.coordinate), $0.label, $0.number) },
                in: cg,
                bounds: rect
            )
        }
    }

    private static func strokePolyline(_ points: [CGPoint], in cg: CGContext) {
        guard points.count >= 2 else { return }
        cg.beginPath()
        cg.move(to: points[0])
        for pt in points.dropFirst() {
            cg.addLine(to: pt)
        }
        cg.strokePath()
    }

    private static func drawPins(
        _ pins: [(point: CGPoint, label: String, number: Int)],
        in cg: CGContext,
        bounds: CGRect
    ) {
        var placedLabelRects: [CGRect] = []
        let numAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 9, weight: .bold),
            .foregroundColor: UIColor.white
        ]
        let labelAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 8.5, weight: .semibold),
            .foregroundColor: UIColor.label
        ]

        for pin in pins {
            guard bounds.insetBy(dx: -10, dy: -10).contains(pin.point) else { continue }
            let radius: CGFloat = 8.5
            let circleRect = CGRect(x: pin.point.x - radius, y: pin.point.y - radius, width: radius * 2, height: radius * 2)

            cg.setFillColor(UIColor.systemBlue.cgColor)
            cg.fillEllipse(in: circleRect)
            cg.setStrokeColor(UIColor.white.cgColor)
            cg.setLineWidth(1.5)
            cg.strokeEllipse(in: circleRect)

            let numText = "\(pin.number)"
            let numSize = numText.size(withAttributes: numAttrs)
            numText.draw(
                at: CGPoint(x: pin.point.x - numSize.width / 2, y: pin.point.y - numSize.height / 2),
                withAttributes: numAttrs
            )

            // Draw concise non-overlapping label pill next to pin
            let truncated = pin.label.count > 18 ? String(pin.label.prefix(17)) + "…" : pin.label
            let textSize = truncated.size(withAttributes: labelAttrs)
            let pillRect = CGRect(
                x: min(bounds.maxX - textSize.width - 10, max(bounds.minX + 4, pin.point.x + radius + 3)),
                y: max(bounds.minY + 4, min(bounds.maxY - textSize.height - 6, pin.point.y - textSize.height / 2 - 2)),
                width: textSize.width + 8,
                height: textSize.height + 4
            )
            if !placedLabelRects.contains(where: { $0.intersects(pillRect) }) {
                placedLabelRects.append(pillRect)
                let path = UIBezierPath(roundedRect: pillRect, cornerRadius: 4)
                UIColor.systemBackground.withAlphaComponent(0.88).setFill()
                path.fill()
                UIColor.separator.withAlphaComponent(0.5).setStroke()
                path.lineWidth = 0.5
                path.stroke()
                truncated.draw(at: CGPoint(x: pillRect.minX + 4, y: pillRect.minY + 2), withAttributes: labelAttrs)
            }
        }
    }

    // MARK: - PDF Layout Drawing

    private static func drawPageHeader(
        in cg: CGContext,
        dayTitle: String,
        timeZone: TimeZone,
        isAnonymized: Bool,
        isContinuation: Bool
    ) -> CGFloat {
        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 18, weight: .bold),
            .foregroundColor: UIColor.label
        ]
        let displayTitle = isContinuation ? "\(dayTitle) (cont.)" : dayTitle
        displayTitle.draw(at: CGPoint(x: margin, y: margin), withAttributes: titleAttrs)

        let badgeText = isAnonymized
            ? "ANONYMIZED • UTC"
            : (timeZone.abbreviation() ?? "Local")
        let badgeAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 9, weight: .bold),
            .foregroundColor: isAnonymized ? UIColor.systemOrange : UIColor.secondaryLabel
        ]
        let badgeSize = badgeText.size(withAttributes: badgeAttrs)
        let pillRect = CGRect(
            x: pageWidth - margin - badgeSize.width - 14,
            y: margin + 3,
            width: badgeSize.width + 14,
            height: badgeSize.height + 6
        )
        let pillPath = UIBezierPath(roundedRect: pillRect, cornerRadius: 8)
        (isAnonymized ? UIColor.systemOrange.withAlphaComponent(0.15) : UIColor.secondarySystemBackground).setFill()
        pillPath.fill()
        badgeText.draw(at: CGPoint(x: pillRect.minX + 7, y: pillRect.minY + 3), withAttributes: badgeAttrs)

        let dividerY = margin + 28
        cg.setStrokeColor(UIColor.separator.cgColor)
        cg.setLineWidth(0.75)
        cg.move(to: CGPoint(x: margin, y: dividerY))
        cg.addLine(to: CGPoint(x: pageWidth - margin, y: dividerY))
        cg.strokePath()

        return dividerY + 10
    }

    private static func drawStatsStrip(
        in cg: CGContext,
        model: DayRenderModel,
        startY: CGFloat,
        contentWidth: CGFloat
    ) -> CGFloat {
        let stats: [(String, String)] = [
            ("Distance", formatDistance(model.totalMeters)),
            ("Steps", NumberFormatter.localizedString(from: NSNumber(value: model.totalSteps), number: .decimal)),
            ("Visits", "\(model.visitCount)"),
            ("Tracks", "\(model.trackCount)")
        ]

        let boxSpacing: CGFloat = 8
        let boxWidth = (contentWidth - boxSpacing * CGFloat(stats.count - 1)) / CGFloat(stats.count)
        let boxHeight: CGFloat = 38

        let labelAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 8.5, weight: .medium),
            .foregroundColor: UIColor.secondaryLabel
        ]
        let valueAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 13, weight: .bold),
            .foregroundColor: UIColor.label
        ]

        for (i, stat) in stats.enumerated() {
            let x = margin + CGFloat(i) * (boxWidth + boxSpacing)
            let boxRect = CGRect(x: x, y: startY, width: boxWidth, height: boxHeight)
            let path = UIBezierPath(roundedRect: boxRect, cornerRadius: 8)
            UIColor.secondarySystemBackground.setFill()
            path.fill()

            stat.0.draw(at: CGPoint(x: x + 10, y: startY + 5), withAttributes: labelAttrs)
            stat.1.draw(at: CGPoint(x: x + 10, y: startY + 17), withAttributes: valueAttrs)
        }

        return startY + boxHeight + 10
    }

    private static func drawMapCard(in cg: CGContext, image: UIImage, rect: CGRect) {
        cg.saveGState()
        let clipPath = UIBezierPath(roundedRect: rect, cornerRadius: 10)
        clipPath.addClip()
        image.draw(in: rect)
        cg.restoreGState()

        let borderPath = UIBezierPath(roundedRect: rect, cornerRadius: 10)
        UIColor.separator.setStroke()
        borderPath.lineWidth = 0.75
        borderPath.stroke()
    }

    private static func drawActivityChips(
        in cg: CGContext,
        activities: [(label: String, meters: Int, color: UIColor)],
        startY: CGFloat,
        contentWidth: CGFloat
    ) -> CGFloat {
        var cursorX = margin
        let chipHeight: CGFloat = 20
        let attrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 9, weight: .semibold),
            .foregroundColor: UIColor.label
        ]

        for item in activities {
            let text = "\(item.label): \(formatDistance(item.meters))"
            let textSize = text.size(withAttributes: attrs)
            let chipWidth = textSize.width + 22
            if cursorX + chipWidth > margin + contentWidth {
                break
            }

            let chipRect = CGRect(x: cursorX, y: startY, width: chipWidth, height: chipHeight)
            let path = UIBezierPath(roundedRect: chipRect, cornerRadius: 10)
            item.color.withAlphaComponent(0.14).setFill()
            path.fill()

            let dotRect = CGRect(x: cursorX + 7, y: startY + 6.5, width: 7, height: 7)
            cg.setFillColor(item.color.cgColor)
            cg.fillEllipse(in: dotRect)

            text.draw(at: CGPoint(x: cursorX + 17, y: startY + (chipHeight - textSize.height) / 2), withAttributes: attrs)
            cursorX += chipWidth + 6
        }

        return startY + chipHeight + 10
    }

    private static func drawSectionHeading(title: String, startY: CGFloat) -> CGFloat {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 11, weight: .bold),
            .foregroundColor: UIColor.secondaryLabel
        ]
        title.uppercased().draw(at: CGPoint(x: margin, y: startY), withAttributes: attrs)
        return startY + 18
    }

    private static func drawTimelineRow(
        in cg: CGContext,
        row: TimelineRowModel,
        y: CGFloat,
        height: CGFloat,
        contentWidth: CGFloat,
        compact: Bool
    ) {
        let indent: CGFloat = row.isGroupChild ? 14 : 0
        let rowRect = CGRect(x: margin + indent, y: y, width: contentWidth - indent, height: height - 2)

        if row.isGroupHeader {
            let bg = UIBezierPath(roundedRect: rowRect, cornerRadius: 6)
            UIColor.systemIndigo.withAlphaComponent(0.09).setFill()
            bg.fill()
        } else if row.isGroupChild {
            cg.setFillColor(UIColor.systemIndigo.withAlphaComponent(0.35).cgColor)
            cg.fill(CGRect(x: margin + 5, y: y, width: 2, height: height))
        }

        let timeFont = UIFont.monospacedDigitSystemFont(ofSize: compact ? 8.5 : 9.5, weight: .semibold)
        let durFont = UIFont.systemFont(ofSize: compact ? 7.5 : 8.5, weight: .regular)
        let titleFont = UIFont.systemFont(ofSize: compact ? 9.5 : 10.5, weight: row.isGroupHeader ? .bold : .semibold)
        let subFont = UIFont.systemFont(ofSize: compact ? 8.0 : 9.0, weight: .regular)

        let leftX = margin + indent + 4
        row.timeText.draw(at: CGPoint(x: leftX, y: y + (compact ? 2 : 3)), withAttributes: [
            .font: timeFont,
            .foregroundColor: UIColor.label
        ])
        if !compact {
            row.durationText.draw(at: CGPoint(x: leftX, y: y + 14), withAttributes: [
                .font: durFont,
                .foregroundColor: UIColor.secondaryLabel
            ])
        }

        // Indicator dot or numbered pin badge
        let badgeCenterX = leftX + (compact ? 42 : 52)
        let badgeCenterY = y + height / 2 - 1
        if let num = row.badgeNumber {
            let r: CGFloat = compact ? 6.5 : 7.5
            let circle = CGRect(x: badgeCenterX - r, y: badgeCenterY - r, width: r * 2, height: r * 2)
            cg.setFillColor(row.color.cgColor)
            cg.fillEllipse(in: circle)
            let s = "\(num)"
            let a: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: compact ? 7 : 8, weight: .bold), .foregroundColor: UIColor.white]
            let sz = s.size(withAttributes: a)
            s.draw(at: CGPoint(x: badgeCenterX - sz.width / 2, y: badgeCenterY - sz.height / 2), withAttributes: a)
        } else {
            let r: CGFloat = row.isGroupHeader ? 4.5 : 4.0
            let circle = CGRect(x: badgeCenterX - r, y: badgeCenterY - r, width: r * 2, height: r * 2)
            cg.setFillColor(row.color.cgColor)
            cg.fillEllipse(in: circle)
        }

        let textX = badgeCenterX + 14
        let maxTextWidth = (margin + contentWidth) - textX - 4

        let titleParagraph = NSMutableParagraphStyle()
        titleParagraph.lineBreakMode = .byTruncatingTail

        if compact {
            let combined = "\(row.title)  —  \(row.subtitle) (\(row.durationText))"
            combined.draw(
                in: CGRect(x: textX, y: y + 4, width: maxTextWidth, height: height - 6),
                withAttributes: [
                    .font: titleFont,
                    .foregroundColor: UIColor.label,
                    .paragraphStyle: titleParagraph
                ]
            )
        } else {
            row.title.draw(
                in: CGRect(x: textX, y: y + 2, width: maxTextWidth, height: 13),
                withAttributes: [
                    .font: titleFont,
                    .foregroundColor: UIColor.label,
                    .paragraphStyle: titleParagraph
                ]
            )
            row.subtitle.draw(
                in: CGRect(x: textX, y: y + 14.5, width: maxTextWidth, height: 11),
                withAttributes: [
                    .font: subFont,
                    .foregroundColor: UIColor.secondaryLabel,
                    .paragraphStyle: titleParagraph
                ]
            )
        }

        // Subtle separator line
        if !row.isGroupHeader {
            cg.setStrokeColor(UIColor.separator.withAlphaComponent(0.35).cgColor)
            cg.setLineWidth(0.5)
            cg.move(to: CGPoint(x: textX, y: y + height - 1))
            cg.addLine(to: CGPoint(x: margin + contentWidth, y: y + height - 1))
            cg.strokePath()
        }
    }

    private static func drawPageFooter(dayKey: String, pageSubIndex: Int, isAnonymized: Bool) {
        let footerAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 8, weight: .regular),
            .foregroundColor: UIColor.tertiaryLabel
        ]
        let left = isAnonymized ? "Life2Gpx • Anonymized Report (UTC)" : "Life2Gpx • \(dayKey)"
        left.draw(at: CGPoint(x: margin, y: pageHeight - margin + 6), withAttributes: footerAttrs)

        let right = pageSubIndex > 1 ? "Page \(pageSubIndex)" : dayKey
        let rightSize = right.size(withAttributes: footerAttrs)
        right.draw(at: CGPoint(x: pageWidth - margin - rightSize.width, y: pageHeight - margin + 6), withAttributes: footerAttrs)
    }

    private static func formatDistance(_ meters: Int) -> String {
        if meters < 1000 {
            return "\(meters) m"
        }
        return String(format: "%.1f km", Double(meters) / 1000.0)
    }
}
