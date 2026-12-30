import Foundation
import CoreLocation
import CoreGPX

// MARK: - Historical Data Cleanup Models

enum DataCleanupIssueCategory: String, CaseIterable, Identifiable {
    case overlappingItems = "Overlaps"
    case missingTimeRange = "Missing Time"
    case trackTypeFlipFlop = "Flip-Flopping"
    case extremeFragmentation = "Fragmentation"
    case nonsensicalSpeedType = "Speed / Type"
    case placeOutsideRadius = "Place Radius"

    var id: String { rawValue }

    var systemImage: String {
        switch self {
        case .overlappingItems: return "exclamationmark.triangle.fill"
        case .missingTimeRange: return "clock.badge.questionmark"
        case .trackTypeFlipFlop: return "arrow.left.arrow.right.circle.fill"
        case .extremeFragmentation: return "square.grid.3x3.topleft.filled"
        case .nonsensicalSpeedType: return "gauge.with.dots.needle.100percent"
        case .placeOutsideRadius: return "mappin.slash.circle.fill"
        }
    }

    var description: String {
        switch self {
        case .overlappingItems: return "Visits or tracks overlapping in time"
        case .missingTimeRange: return "Missing midnight start or unexplained time gaps"
        case .trackTypeFlipFlop: return "Rapid alternating track-type switches"
        case .extremeFragmentation: return "Bursts of many very short consecutive visits and tiny tracks"
        case .nonsensicalSpeedType: return "Implausible speed for the assigned track type"
        case .placeOutsideRadius: return "Visits linked to a Place ID outside its radius/polygon"
        }
    }
}

enum DataCleanupFixAction: Equatable {
    case deduplicateOrTrimOverlap
    case splitTrackAtVisits(trackStartTimestamp: TimeInterval, visitCount: Int)
    case addMidnightCarryoverPlace(placeName: String)
    case smoothFlipFlopTracks
    case applySuggestedTrackType(trackStartTimestamp: TimeInterval, suggestedType: String)
    case reassignWaypointToPlace(waypointTimestamp: TimeInterval, targetPlaceId: String, targetPlaceName: String)
    case unlinkInvalidPlaceId(waypointTimestamp: TimeInterval)
    case manualReviewOnly

    var isAutoFixable: Bool {
        if case .manualReviewOnly = self { return false }
        return true
    }

    var buttonTitle: String {
        switch self {
        case .deduplicateOrTrimOverlap:
            return "Resolve Overlap"
        case .splitTrackAtVisits(_, let visitCount):
            return "Split Track at \(visitCount) Visit\(visitCount == 1 ? "" : "s")"
        case .addMidnightCarryoverPlace(let name):
            return "Add \"\(name)\" at 00:00"
        case .smoothFlipFlopTracks:
            return "Re-evaluate & Merge"
        case .applySuggestedTrackType(_, let suggestedType):
            return "Set to \(suggestedType.capitalized)"
        case .reassignWaypointToPlace(_, _, let name):
            return "Reassign to \"\(name)\""
        case .unlinkInvalidPlaceId:
            return "Unlink Place ID"
        case .manualReviewOnly:
            return "Review Manually"
        }
    }
}

struct EnlargeRadiusProposal: Equatable {
    let placeId: String
    let placeName: String
    let currentRadius: Double
    let proposedRadius: Double
    let deltaMeters: Int
}

struct DataCleanupIssue: Identifiable, Equatable {
    let id: String
    let date: Date
    let dayKey: String
    let category: DataCleanupIssueCategory
    let title: String
    let detail: String
    let fixAction: DataCleanupFixAction
    var targetTimestamp: Date? = nil
    var targetIsTrack: Bool? = nil
    var affectedPlaceId: String? = nil
    var enlargeRadiusProposal: EnlargeRadiusProposal? = nil
    var isResolved: Bool = false
}

struct DataCleanupScanSummary: Equatable {
    let daysScanned: Int
    let issues: [DataCleanupIssue]

    func count(for category: DataCleanupIssueCategory) -> Int {
        issues.filter { !$0.isResolved && $0.category == category }.count
    }

    var unresolvedCount: Int {
        issues.filter { !$0.isResolved }.count
    }

    var autoFixableCount: Int {
        issues.filter { !$0.isResolved && $0.fixAction.isAutoFixable }.count
    }
}

// MARK: - Historical Data Cleanup Analyzer & Fixer

final class DataCleanupService {
    static let shared = DataCleanupService()

    /// Threshold above which the UI prompts the user to narrow the date range first.
    static let rangePromptDayThreshold = 100

    /// Minimum gap duration (seconds) to flag as a missing time range (30 minutes).
    static let missingRangeThresholdSeconds: TimeInterval = 30 * 60

    /// Tolerance added to circular place radius (meters) before flagging an outside-radius mismatch.
    static let placeRadiusToleranceMeters: Double = 5.0

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm"
        return f
    }()

    private init() {}

    // MARK: - Pure Day Analysis (Testable Without Disk I/O)

    static func analyzeDay(
        date: Date,
        dayKey: String,
        waypoints: [GPXWaypoint],
        tracks: [GPXTrack],
        previousDayWaypoints: [GPXWaypoint],
        places: [Place],
        calendar: Calendar = .autoupdatingCurrent
    ) -> [DataCleanupIssue] {
        var issues: [DataCleanupIssue] = []
        let cleanedTracks = GPXUtils.pruneEmptySegmentsAndTracks(tracks)
        guard !waypoints.isEmpty || !cleanedTracks.isEmpty else { return [] }

        let tz = resolveTimeZone(waypoints: waypoints, tracks: cleanedTracks, fallback: calendar.timeZone)
        let placesById = buildPlaceLookup(places: places)

        // 1. Overlapping items (visit-inside-track overlaps are compacted per spanning track)
        let overlaps = TimelineOverlapDetector.detectRawOverlaps(
            waypoints: waypoints,
            tracks: cleanedTracks,
            timeZone: tz
        )
        for (idx, overlap) in overlaps.enumerated() {
            switch overlap.kind {
            case .trackSpansVisits(let trackStartTS, let trackLabel, let visitCount):
                let spanText = "\(formatTime(overlap.overlapStart, tz: tz))–\(formatTime(overlap.overlapEnd, tz: tz))"
                issues.append(DataCleanupIssue(
                    id: "\(dayKey)-split-overlap-\(Int(trackStartTS))",
                    date: date,
                    dayKey: dayKey,
                    category: .overlappingItems,
                    title: "\(trackLabel) spans over \(visitCount) visit\(visitCount == 1 ? "" : "s") (\(spanText))",
                    detail: overlap.description,
                    fixAction: .splitTrackAtVisits(trackStartTimestamp: trackStartTS, visitCount: visitCount),
                    targetTimestamp: overlap.overlapStart,
                    targetIsTrack: true
                ))
            case .trackTrack, .visitVisit:
                issues.append(DataCleanupIssue(
                    id: "\(dayKey)-overlap-\(idx)-\(Int(overlap.overlapStart.timeIntervalSince1970))",
                    date: date,
                    dayKey: dayKey,
                    category: .overlappingItems,
                    title: "Overlapping items: \(overlap.firstLabel) & \(overlap.secondLabel)",
                    detail: overlap.description,
                    fixAction: .deduplicateOrTrimOverlap,
                    targetTimestamp: overlap.overlapStart,
                    targetIsTrack: overlap.kind == .trackTrack
                ))
            }
        }

        // 2. Missing ranges of time (missing midnight start + large intra-day gaps)
        issues.append(contentsOf: detectMissingTimeRanges(
            date: date,
            dayKey: dayKey,
            waypoints: waypoints,
            tracks: cleanedTracks,
            previousDayWaypoints: previousDayWaypoints,
            places: places,
            timeZone: tz,
            calendar: calendar
        ))

        // 3. Track-type flip-flopping
        issues.append(contentsOf: detectTrackFlipFlopping(
            date: date,
            dayKey: dayKey,
            waypoints: waypoints,
            tracks: cleanedTracks,
            timeZone: tz
        ))

        // 4. Extreme fragmentation (many very short consecutive visits & tiny tracks)
        issues.append(contentsOf: detectExtremeFragmentation(
            date: date,
            dayKey: dayKey,
            waypoints: waypoints,
            tracks: cleanedTracks,
            timeZone: tz
        ))

        // 5. Nonsensical speed / track-type combinations
        issues.append(contentsOf: detectNonsensicalSpeedTracks(
            date: date,
            dayKey: dayKey,
            tracks: cleanedTracks,
            timeZone: tz
        ))

        // 5. Places assigned to IDs outside radius/polygon (or orphaned PlaceId)
        issues.append(contentsOf: detectPlaceRadiusMismatches(
            date: date,
            dayKey: dayKey,
            waypoints: waypoints,
            places: places,
            placesById: placesById,
            timeZone: tz
        ))

        return issues
    }

    // MARK: - Check 2: Missing Time Ranges

    private static func detectMissingTimeRanges(
        date: Date,
        dayKey: String,
        waypoints: [GPXWaypoint],
        tracks: [GPXTrack],
        previousDayWaypoints: [GPXWaypoint],
        places: [Place],
        timeZone: TimeZone,
        calendar: Calendar
    ) -> [DataCleanupIssue] {
        var found: [DataCleanupIssue] = []

        struct SpanItem {
            let isTrack: Bool
            let start: Date
            let end: Date
            let label: String
        }

        var spans: [SpanItem] = []
        for wp in waypoints {
            guard let t = wp.time else { continue }
            let name = (wp.name?.isEmpty == false) ? wp.name! : "Visit"
            spans.append(SpanItem(isTrack: false, start: t, end: t, label: name))
        }
        for trk in tracks {
            guard let range = GPXUtils.trackTimeRange(trk) else { continue }
            let label = (trk.type?.isEmpty == false ? trk.type!.capitalized : "Track")
            spans.append(SpanItem(isTrack: true, start: range.start, end: range.end, label: label))
        }
        spans.sort { $0.start < $1.start }
        guard let first = spans.first else { return [] }

        // 2a. Missing midnight anchor (> 30 min past 00:00)
        let dayComps = calendar.dateComponents([.year, .month, .day], from: date)
        var tzCal = Calendar(identifier: .gregorian)
        tzCal.timeZone = timeZone
        if let midnight = tzCal.date(from: DateComponents(year: dayComps.year, month: dayComps.month, day: dayComps.day, hour: 0, minute: 0, second: 0)) {
            let startGap = first.start.timeIntervalSince(midnight)
            if startGap > missingRangeThresholdSeconds {
                let prevLastWP = previousDayWaypoints
                    .filter { $0.latitude != nil && $0.longitude != nil }
                    .max(by: { ($0.time ?? .distantPast) < ($1.time ?? .distantPast) })

                let fix: DataCleanupFixAction
                if let prevLastWP {
                    let prevName = (prevLastWP.name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
                        ? prevLastWP.name!.trimmingCharacters(in: .whitespacesAndNewlines)
                        : "Previous Place"
                    fix = .addMidnightCarryoverPlace(placeName: prevName)
                } else {
                    fix = .manualReviewOnly
                }

                found.append(DataCleanupIssue(
                    id: "\(dayKey)-missing-midnight",
                    date: date,
                    dayKey: dayKey,
                    category: .missingTimeRange,
                    title: "Missing midnight start (\(formatTime(first.start, tz: timeZone)))",
                    detail: "Day has no recorded data from 00:00 until \(formatTime(first.start, tz: timeZone)) (\(formatDuration(startGap)) unaccounted).",
                    fixAction: fix,
                    targetTimestamp: first.start,
                    targetIsTrack: first.isTrack
                ))
            }
        }

        // 2b. Gaps after tracks (> 30 min between track end and next item start)
        for i in 0..<(spans.count - 1) {
            let current = spans[i]
            let next = spans[i + 1]
            if current.isTrack {
                let gap = next.start.timeIntervalSince(current.end)
                if gap > missingRangeThresholdSeconds {
                    found.append(DataCleanupIssue(
                        id: "\(dayKey)-missing-gap-\(Int(current.end.timeIntervalSince1970))",
                        date: date,
                        dayKey: dayKey,
                        category: .missingTimeRange,
                        title: "Missing time gap (\(formatDuration(gap)))",
                        detail: "\(current.label) ends at \(formatTime(current.end, tz: timeZone)) and next entry (\(next.label)) starts at \(formatTime(next.start, tz: timeZone)).",
                        fixAction: .manualReviewOnly,
                        targetTimestamp: current.start,
                        targetIsTrack: true
                    ))
                }
            }
        }

        // 2c. Large internal point-to-point gaps inside a single track (> 30 min)
        for trk in tracks {
            let pts = trk.segments.flatMap(\.points).compactMap(\.time).sorted()
            for i in 0..<max(0, pts.count - 1) {
                let gap = pts[i + 1].timeIntervalSince(pts[i])
                if gap > missingRangeThresholdSeconds {
                    let label = (trk.type?.isEmpty == false ? trk.type!.capitalized : "Track")
                    found.append(DataCleanupIssue(
                        id: "\(dayKey)-missing-intrk-\(Int(pts[i].timeIntervalSince1970))",
                        date: date,
                        dayKey: dayKey,
                        category: .missingTimeRange,
                        title: "Internal track gap (\(formatDuration(gap)))",
                        detail: "\(label) has no GPS points between \(formatTime(pts[i], tz: timeZone)) and \(formatTime(pts[i + 1], tz: timeZone)).",
                        fixAction: .manualReviewOnly,
                        targetTimestamp: pts.first,
                        targetIsTrack: true
                    ))
                }
            }
        }

        return found
    }

    // MARK: - Check 3: Track-Type Flip-Flopping

    private static func detectTrackFlipFlopping(
        date: Date,
        dayKey: String,
        waypoints: [GPXWaypoint],
        tracks: [GPXTrack],
        timeZone: TimeZone
    ) -> [DataCleanupIssue] {
        guard tracks.count >= 3 else { return [] }

        struct TrackSummary {
            let start: Date
            let end: Date
            let normalizedType: String
            let pointCount: Int
        }

        let sortedTracks: [TrackSummary] = tracks.compactMap { trk in
            guard let range = GPXUtils.trackTimeRange(trk) else { return nil }
            let raw = trk.type?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
            let norm = raw.isEmpty ? "unknown" : raw
            return TrackSummary(
                start: range.start,
                end: range.end,
                normalizedType: norm,
                pointCount: GPXUtils.trackPointCount(trk)
            )
        }.sorted { $0.start < $1.start }

        let waypointTimes = waypoints.compactMap(\.time).sorted()

        func hasInterveningWaypoint(between t1: Date, and t2: Date) -> Bool {
            waypointTimes.contains { $0 > t1 && $0 < t2 }
        }

        var issues: [DataCleanupIssue] = []
        var runStart = 0

        while runStart < sortedTracks.count {
            var runEnd = runStart
            while runEnd + 1 < sortedTracks.count {
                let a = sortedTracks[runEnd]
                let b = sortedTracks[runEnd + 1]
                let gap = b.start.timeIntervalSince(a.end)
                if !hasInterveningWaypoint(between: a.end, and: b.start) && gap <= 20 * 60 {
                    runEnd += 1
                } else {
                    break
                }
            }

            let run = Array(sortedTracks[runStart...runEnd])
            if run.count >= 4 {
                var typeChanges = 0
                for i in 1..<run.count {
                    if run[i].normalizedType != run[i - 1].normalizedType {
                        typeChanges += 1
                    }
                }
                let distinctTypes = Set(run.map(\.normalizedType))
                let shortTrackCount = run.filter { $0.pointCount <= 6 || $0.end.timeIntervalSince($0.start) < 180 }.count

                // Flag rapid flip-flopping (≥ 3 type switches in a contiguous run, or ≥ 3 rapid short switches)
                if typeChanges >= 3 && (distinctTypes.count >= 2) && (run.count >= 4 || shortTrackCount >= 3) {
                    let seqPreview = run.prefix(6).map { $0.normalizedType.capitalized }.joined(separator: " → ")
                    let suffix = run.count > 6 ? " → …" : ""
                    let spanStart = formatTime(run.first!.start, tz: timeZone)
                    let spanEnd = formatTime(run.last!.end, tz: timeZone)
                    issues.append(DataCleanupIssue(
                        id: "\(dayKey)-flipflop-\(Int(run.first!.start.timeIntervalSince1970))",
                        date: date,
                        dayKey: dayKey,
                        category: .trackTypeFlipFlop,
                        title: "Track-type flip-flopping (\(run.count) tracks)",
                        detail: "\(spanStart)–\(spanEnd): \(typeChanges) rapid switches (\(seqPreview)\(suffix)).",
                        fixAction: .smoothFlipFlopTracks,
                        targetTimestamp: run.first!.start,
                        targetIsTrack: true
                    ))
                }
            }

            runStart = runEnd + 1
        }

        return issues
    }

    // MARK: - Check 4: Extreme Fragmentation

    /// Flags bursts of heavily fragmented stationary/moving chatter:
    /// - 5+ brief visits in a row (≤ 120s each, including pure place-only bursts < 60s each), OR
    /// - 7+ consecutive brief items (visits ≤ 180s or tiny tracks ≤ 180s / ≤ 4 pts) containing at least 4 brief visits (≤ 120s).
    private static func detectExtremeFragmentation(
        date: Date,
        dayKey: String,
        waypoints: [GPXWaypoint],
        tracks: [GPXTrack],
        timeZone: TimeZone
    ) -> [DataCleanupIssue] {
        struct Entry {
            let start: Date
            let end: Date
            let isTrack: Bool
            let pointCount: Int
        }

        var entries: [Entry] = []
        for wp in waypoints {
            guard let t = wp.time else { continue }
            entries.append(Entry(start: t, end: t, isTrack: false, pointCount: 1))
        }
        for trk in tracks {
            guard let range = GPXUtils.trackTimeRange(trk) else { continue }
            entries.append(Entry(start: range.start, end: range.end, isTrack: true, pointCount: GPXUtils.trackPointCount(trk)))
        }
        entries.sort { $0.start < $1.start }
        guard entries.count >= 5 else { return [] }

        var durations: [TimeInterval] = []
        durations.reserveCapacity(entries.count)
        for i in 0..<entries.count {
            let entry = entries[i]
            if entry.isTrack {
                durations.append(max(0, entry.end.timeIntervalSince(entry.start)))
            } else {
                let nextStart = (i + 1 < entries.count) ? entries[i + 1].start : entry.end
                durations.append(max(0, nextStart.timeIntervalSince(entry.start)))
            }
        }

        var found: [DataCleanupIssue] = []
        var i = 0
        while i < entries.count {
            var j = i
            var briefVisitCount = 0
            var totalVisitCount = 0
            var totalTrackCount = 0

            while j < entries.count {
                let entry = entries[j]
                let dur = durations[j]
                let isBrief = entry.isTrack
                    ? (dur <= 180 || entry.pointCount <= 4)
                    : (dur <= 180)
                if !isBrief {
                    break
                }
                if entry.isTrack {
                    totalTrackCount += 1
                } else {
                    totalVisitCount += 1
                    if dur <= 120 {
                        briefVisitCount += 1
                    }
                }
                j += 1
            }

            let runLength = j - i
            if briefVisitCount >= 5 || (runLength >= 7 && briefVisitCount >= 4) {
                let first = entries[i]
                let last = entries[j - 1]
                let spanEnd = (j < entries.count) ? entries[j].start : max(last.end, last.start)
                let startStr = formatTime(first.start, tz: timeZone)
                let endStr = formatTime(spanEnd, tz: timeZone)
                let totalSpan = max(0, spanEnd.timeIntervalSince(first.start))
                let parts: String = totalTrackCount > 0
                    ? "\(totalVisitCount) short visits and \(totalTrackCount) tiny tracks"
                    : "\(totalVisitCount) very short visits in a row"

                found.append(DataCleanupIssue(
                    id: "\(dayKey)-fragmentation-\(Int(first.start.timeIntervalSince1970))",
                    date: date,
                    dayKey: dayKey,
                    category: .extremeFragmentation,
                    title: "Extreme fragmentation (\(runLength) items)",
                    detail: "\(startStr)–\(endStr) (\(formatDuration(totalSpan))): \(parts). Tap to inspect and merge in Edit Mode.",
                    fixAction: .manualReviewOnly,
                    targetTimestamp: first.start,
                    targetIsTrack: first.isTrack
                ))
            }

            i = max(i + 1, j)
        }

        return found
    }

    // MARK: - Check 5: Nonsensical Speed / Track-Type Combos

    static func evaluateTrackSpeedSanity(track: GPXTrack) -> (avgSpeedKmh: Double, reason: String, suggestedType: String)? {
        guard let range = GPXUtils.trackTimeRange(track) else { return nil }
        let rawType = track.type?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        guard !rawType.isEmpty, rawType != "unknown" else { return nil }

        var distanceMeters: Double = 0
        var activeDuration: TimeInterval = 0
        var totalPoints = 0
        for seg in track.segments {
            totalPoints += seg.points.count
            for i in 0..<max(0, seg.points.count - 1) {
                distanceMeters += calculateDistance(from: seg.points[i], to: seg.points[i + 1])
            }
            let times = seg.points.compactMap(\.time)
            if let s = times.min(), let e = times.max(), e > s {
                activeDuration += e.timeIntervalSince(s)
            }
        }

        let effectiveDuration = activeDuration > 0 ? activeDuration : range.end.timeIntervalSince(range.start)
        // Require a meaningful track (≥ 60s, ≥ 150m, ≥ 2 points) to avoid GPS jitter false positives
        guard totalPoints >= 2, effectiveDuration >= 60, distanceMeters >= 150 else { return nil }

        let avgKmh = (distanceMeters / 1000.0) / (effectiveDuration / 3600.0)
        guard avgKmh.isFinite else { return nil }

        if avgKmh > 1300 {
            return (avgKmh, String(format: "Impossible average speed %.0f km/h (possible GPS teleport).", avgKmh), "unknown")
        }

        switch rawType {
        case "walking":
            if avgKmh > 14.0 {
                let suggested = suggestedTypeForSpeed(avgKmh)
                return (avgKmh, String(format: "Walking at %.1f km/h over %.1f km.", avgKmh, distanceMeters / 1000.0), suggested)
            }
        case "running", "hiking":
            if avgKmh > 28.0 {
                let suggested = suggestedTypeForSpeed(avgKmh)
                return (avgKmh, String(format: "\(rawType.capitalized) at %.1f km/h over %.1f km.", avgKmh, distanceMeters / 1000.0), suggested)
            }
        case "cycling", "outdoor_cycling", "scooter":
            if avgKmh > 75.0 {
                let suggested = suggestedTypeForSpeed(avgKmh)
                return (avgKmh, String(format: "\(rawType.capitalized) at %.1f km/h over %.1f km.", avgKmh, distanceMeters / 1000.0), suggested)
            }
        case "swimming":
            if avgKmh > 10.0 {
                let suggested = suggestedTypeForSpeed(avgKmh)
                return (avgKmh, String(format: "Swimming at %.1f km/h over %.1f km.", avgKmh, distanceMeters / 1000.0), suggested)
            }
        case "boat", "sailing", "rowing", "paddlesports":
            if avgKmh > 120.0 {
                let suggested = suggestedTypeForSpeed(avgKmh)
                return (avgKmh, String(format: "\(rawType.capitalized) at %.1f km/h over %.1f km.", avgKmh, distanceMeters / 1000.0), suggested)
            }
        case "automotive", "motorcycle":
            if avgKmh > 240.0 {
                let suggested = suggestedTypeForSpeed(avgKmh)
                return (avgKmh, String(format: "\(rawType.capitalized) at %.1f km/h over %.1f km.", avgKmh, distanceMeters / 1000.0), suggested)
            }
        case "train":
            if avgKmh > 450.0 {
                return (avgKmh, String(format: "Train at %.1f km/h over %.1f km.", avgKmh, distanceMeters / 1000.0), "plane")
            }
        case "plane":
            if avgKmh < 120.0 {
                let suggested = suggestedTypeForSpeed(avgKmh)
                return (avgKmh, String(format: "Plane moving only %.1f km/h over %.1f km.", avgKmh, distanceMeters / 1000.0), suggested)
            }
        default:
            break
        }

        return nil
    }

    private static func suggestedTypeForSpeed(_ speedKmh: Double) -> String {
        if speedKmh < 7.5 { return "walking" }
        if speedKmh < 16.0 { return "running" }
        if speedKmh < 30.0 { return "cycling" }
        if speedKmh < 220.0 { return "automotive" }
        if speedKmh < 380.0 { return "train" }
        return "plane"
    }

    private static func detectNonsensicalSpeedTracks(
        date: Date,
        dayKey: String,
        tracks: [GPXTrack],
        timeZone: TimeZone
    ) -> [DataCleanupIssue] {
        var found: [DataCleanupIssue] = []
        for trk in tracks {
            guard let range = GPXUtils.trackTimeRange(trk),
                  let sanity = evaluateTrackSpeedSanity(track: trk) else { continue }
            let typeName = (trk.type?.isEmpty == false ? trk.type!.capitalized : "Track")
            let timeSpan = "\(formatTime(range.start, tz: timeZone))–\(formatTime(range.end, tz: timeZone))"
            found.append(DataCleanupIssue(
                id: "\(dayKey)-speed-\(Int(range.start.timeIntervalSince1970))",
                date: date,
                dayKey: dayKey,
                category: .nonsensicalSpeedType,
                title: "Unusual \(typeName) speed (\(String(format: "%.1f", sanity.avgSpeedKmh)) km/h)",
                detail: "\(timeSpan): \(sanity.reason)",
                fixAction: .applySuggestedTrackType(
                    trackStartTimestamp: range.start.timeIntervalSince1970,
                    suggestedType: sanity.suggestedType
                ),
                targetTimestamp: range.start,
                targetIsTrack: true
            ))
        }
        return found
    }

    // MARK: - Check 5: Place Assigned to ID Outside Radius/Polygon

    private static func detectPlaceRadiusMismatches(
        date: Date,
        dayKey: String,
        waypoints: [GPXWaypoint],
        places: [Place],
        placesById: [String: Place],
        timeZone: TimeZone
    ) -> [DataCleanupIssue] {
        var found: [DataCleanupIssue] = []

        for wp in waypoints {
            guard let lat = wp.latitude, let lon = wp.longitude, let time = wp.time else { continue }
            let rawPlaceId = wp.extensions?[GPXExtensionKey.placeId.rawValue].text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !rawPlaceId.isEmpty, rawPlaceId != "-1" else { continue }

            let coord = CLLocationCoordinate2D(latitude: lat, longitude: lon)
            let timeStr = formatTime(time, tz: timeZone)

            if let assignedPlace = placesById[rawPlaceId] {
                let inside = isCoordinateInsidePlace(coord, place: assignedPlace)
                if !inside {
                    let distance = coord.distance(to: assignedPlace.centerCoordinate)
                    let isPolygon = (assignedPlace.perimeterPolygonPoints?.count ?? 0) >= 3
                    let enlargeProposal: EnlargeRadiusProposal?
                    let deltaNote: String
                    if !isPolygon {
                        let proposedRadius = ceil(distance + 5.0)
                        let deltaMeters = max(1, Int(ceil(proposedRadius - assignedPlace.radius)))
                        enlargeProposal = EnlargeRadiusProposal(
                            placeId: assignedPlace.placeId,
                            placeName: assignedPlace.name,
                            currentRadius: assignedPlace.radius,
                            proposedRadius: proposedRadius,
                            deltaMeters: deltaMeters
                        )
                        deltaNote = " (+\(deltaMeters)m needed to include it)"
                    } else {
                        enlargeProposal = nil
                        deltaNote = ""
                    }

                    let alternative = findContainingActivePlace(for: coord, in: places, excludingPlaceId: assignedPlace.placeId)
                    let fix: DataCleanupFixAction
                    let altNote: String
                    if let alt = alternative {
                        fix = .reassignWaypointToPlace(
                            waypointTimestamp: time.timeIntervalSince1970,
                            targetPlaceId: alt.placeId,
                            targetPlaceName: alt.name
                        )
                        altNote = " Matches active place \"\(alt.name)\"."
                    } else {
                        fix = .unlinkInvalidPlaceId(waypointTimestamp: time.timeIntervalSince1970)
                        altNote = ""
                    }

                    let detailMessage: String
                    if isPolygon {
                        detailMessage = "Visit at \(timeStr) is outside the polygon perimeter of \"\(assignedPlace.name)\" (\(Int(distance.rounded()))m from center).\(altNote)"
                    } else {
                        detailMessage = "Visit at \(timeStr) is \(Int(distance.rounded()))m from \"\(assignedPlace.name)\" (radius \(Int(assignedPlace.radius.rounded()))m)\(deltaNote).\(altNote)"
                    }

                    found.append(DataCleanupIssue(
                        id: "\(dayKey)-radius-\(Int(time.timeIntervalSince1970))-\(rawPlaceId)",
                        date: date,
                        dayKey: dayKey,
                        category: .placeOutsideRadius,
                        title: "\"\(assignedPlace.name)\" outside perimeter (\(timeStr))",
                        detail: detailMessage,
                        fixAction: fix,
                        targetTimestamp: time,
                        targetIsTrack: false,
                        affectedPlaceId: assignedPlace.placeId,
                        enlargeRadiusProposal: enlargeProposal
                    ))
                }
            } else {
                // PlaceId no longer exists in places.json
                let alternative = findContainingActivePlace(for: coord, in: places, excludingPlaceId: nil)
                let fix: DataCleanupFixAction
                let altNote: String
                if let alt = alternative {
                    fix = .reassignWaypointToPlace(
                        waypointTimestamp: time.timeIntervalSince1970,
                        targetPlaceId: alt.placeId,
                        targetPlaceName: alt.name
                    )
                    altNote = " Coordinate falls inside \"\(alt.name)\"."
                } else {
                    fix = .unlinkInvalidPlaceId(waypointTimestamp: time.timeIntervalSince1970)
                    altNote = ""
                }

                let wpName = (wp.name?.isEmpty == false) ? wp.name! : "Visit"
                found.append(DataCleanupIssue(
                    id: "\(dayKey)-orphanid-\(Int(time.timeIntervalSince1970))",
                    date: date,
                    dayKey: dayKey,
                    category: .placeOutsideRadius,
                    title: "Missing Place ID on \"\(wpName)\" (\(timeStr))",
                    detail: "Visit references Place ID \"\(rawPlaceId.prefix(8))…\" which is no longer in Places.\(altNote)",
                    fixAction: fix,
                    targetTimestamp: time,
                    targetIsTrack: false
                ))
            }
        }

        return found
    }

    /// Mirrors `PlaceManager.findPlacesAtCoordinates`: polygon places use their polygon exclusively;
    /// circular places use `radius + placeRadiusToleranceMeters`.
    static func isCoordinateInsidePlace(_ coord: CLLocationCoordinate2D, place: Place) -> Bool {
        if let poly = place.perimeterPolygonPoints, poly.count >= 3 {
            let tuples = poly.map { ($0.latitude, $0.longitude) }
            return CoordinateConverter.pointInPolygon(lat: coord.latitude, lng: coord.longitude, polygon: tuples)
        }
        return coord.distance(to: place.centerCoordinate) <= (place.radius + placeRadiusToleranceMeters)
    }

    private static func findContainingActivePlace(
        for coord: CLLocationCoordinate2D,
        in places: [Place],
        excludingPlaceId: String?
    ) -> Place? {
        var best: (place: Place, distance: Double)?
        for place in places {
            guard place.isActive ?? true else { continue }
            if let excluded = excludingPlaceId, place.placeId == excluded { continue }
            if isCoordinateInsidePlace(coord, place: place) {
                let d = coord.distance(to: place.centerCoordinate)
                if best == nil || d < best!.distance {
                    best = (place, d)
                }
            }
        }
        return best?.place
    }

    private static func buildPlaceLookup(places: [Place]) -> [String: Place] {
        var lookup: [String: Place] = [:]
        for place in places {
            lookup[place.placeId] = place
            for prev in place.previousIds ?? [] {
                if let prev, !prev.isEmpty, lookup[prev] == nil {
                    lookup[prev] = place
                }
            }
        }
        return lookup
    }

    // MARK: - Streaming Multi-Day Range Scanner

    func scanDateRange(
        from startDate: Date,
        to endDate: Date,
        availableDayKeys: Set<String>,
        onProgress: @escaping @Sendable (_ scanned: Int, _ total: Int, _ currentDayKey: String) -> Void
    ) async -> DataCleanupScanSummary {
        let cal = Calendar.autoupdatingCurrent
        let days = ShareExportService.shared.enumerateDays(from: startDate, to: endDate, calendar: cal)
        let formatter = Self.dayFormatter
        formatter.timeZone = cal.timeZone

        let targetDays: [(date: Date, dayKey: String)] = days.compactMap { day in
            let key = formatter.string(from: day)
            guard availableDayKeys.isEmpty || availableDayKeys.contains(key) else { return nil }
            return (day, key)
        }

        let places = PlaceManager.shared.getAllPlaces()
        var allIssues: [DataCleanupIssue] = []
        var prevDayWaypointsCache: [String: [GPXWaypoint]] = [:]

        for (index, entry) in targetDays.enumerated() {
            if Task.isCancelled { break }
            onProgress(index + 1, targetDays.count, entry.dayKey)

            let fileURL = GPXManager.shared.resolvedFileURL(forDate: entry.date)
            guard FileManager.default.fileExists(atPath: fileURL.path),
                  let parser = GPXParser(withURL: fileURL),
                  let root = parser.parsedData() else {
                continue
            }

            let prevWaypoints: [GPXWaypoint]
            if let prevDate = cal.date(byAdding: .day, value: -1, to: entry.date) {
                let prevKey = formatter.string(from: prevDate)
                if let cached = prevDayWaypointsCache[prevKey] {
                    prevWaypoints = cached
                } else {
                    let prevURL = GPXManager.shared.resolvedFileURL(forDate: prevDate)
                    if FileManager.default.fileExists(atPath: prevURL.path),
                       let pParser = GPXParser(withURL: prevURL),
                       let pRoot = pParser.parsedData() {
                        prevWaypoints = pRoot.waypoints
                    } else {
                        prevWaypoints = []
                    }
                }
            } else {
                prevWaypoints = []
            }

            let dayIssues = Self.analyzeDay(
                date: entry.date,
                dayKey: entry.dayKey,
                waypoints: root.waypoints,
                tracks: root.tracks,
                previousDayWaypoints: prevWaypoints,
                places: places,
                calendar: cal
            )
            allIssues.append(contentsOf: dayIssues)

            // Keep only the immediately preceding day cached for O(1) memory usage
            prevDayWaypointsCache = [entry.dayKey: root.waypoints]
        }

        return DataCleanupScanSummary(daysScanned: targetDays.count, issues: allIssues)
    }

    /// Re-evaluates a specific subset of days (e.g., after enlarging a place's radius or editing a day in context).
    func reanalyzeDays(_ days: [(date: Date, dayKey: String)]) async -> [String: [DataCleanupIssue]] {
        let cal = Calendar.autoupdatingCurrent
        let places = PlaceManager.shared.getAllPlaces()
        var results: [String: [DataCleanupIssue]] = [:]

        for entry in days {
            let fileURL = GPXManager.shared.resolvedFileURL(forDate: entry.date)
            guard FileManager.default.fileExists(atPath: fileURL.path),
                  let parser = GPXParser(withURL: fileURL),
                  let root = parser.parsedData() else {
                results[entry.dayKey] = []
                continue
            }

            let prevWaypoints: [GPXWaypoint]
            if let prevDate = cal.date(byAdding: .day, value: -1, to: entry.date) {
                let prevURL = GPXManager.shared.resolvedFileURL(forDate: prevDate)
                if FileManager.default.fileExists(atPath: prevURL.path),
                   let pParser = GPXParser(withURL: prevURL),
                   let pRoot = pParser.parsedData() {
                    prevWaypoints = pRoot.waypoints
                } else {
                    prevWaypoints = []
                }
            } else {
                prevWaypoints = []
            }

            results[entry.dayKey] = Self.analyzeDay(
                date: entry.date,
                dayKey: entry.dayKey,
                waypoints: root.waypoints,
                tracks: root.tracks,
                previousDayWaypoints: prevWaypoints,
                places: places,
                calendar: cal
            )
        }

        return results
    }

    /// Enlarges a circular (non-polygon) place's radius in `PlaceManager` (saving a pre-edit places backup).
    @discardableResult
    func enlargePlaceRadius(placeId: String, to newRadius: Double) -> Place? {
        guard let original = PlaceManager.shared.getAllPlaces().first(where: { $0.placeId == placeId }) else {
            return nil
        }
        guard (original.perimeterPolygonPoints?.count ?? 0) < 3 else {
            return nil
        }
        let targetRadius = max(original.radius, ceil(newRadius))
        var editable = Place.EditableCopy(from: original)
        editable.radius = targetRadius
        let updated = editable.toPlace()
        do {
            try PlaceManager.shared.editPlace(original: original, edited: updated)
            return updated
        } catch {
            LogManager.shared.logData(
                context: "DataCleanupService",
                content: "Failed to enlarge radius for \(original.name): \(error.localizedDescription)",
                verbosity: 1
            )
            return nil
        }
    }

    /// Pure helper that splits a track cleanly at every visit timestamp strictly inside its time span,
    /// preserving all GPS trackpoints, track type, and extensions while pruning empty fragments.
    static func splitTrack(_ track: GPXTrack, atVisitTimestamps visitTimes: [Date]) -> [GPXTrack] {
        guard let range = GPXUtils.trackTimeRange(track) else { return [track] }
        let tol = TimelineOverlapDetector.boundaryToleranceSeconds
        let cuts = visitTimes
            .filter { $0 > range.start.addingTimeInterval(tol) && $0 < range.end.addingTimeInterval(-tol) }
            .sorted()

        guard !cuts.isEmpty else { return [track] }

        var pieces: [GPXTrack] = []
        var remainder: GPXTrack = GPXUtils.deepCopyTrack(track)

        for cut in cuts {
            let (before, after) = GPXUtils.splitTrack(remainder, at: cut)
            let cleanedBefore = GPXUtils.pruneEmptySegmentsAndTracks([before])
            pieces.append(contentsOf: cleanedBefore)
            remainder = after
        }

        let cleanedRemainder = GPXUtils.pruneEmptySegmentsAndTracks([remainder])
        pieces.append(contentsOf: cleanedRemainder)
        return pieces.isEmpty ? [track] : pieces
    }

    /// Splits the spanning track starting near `trackStartTimestamp` at every intervening visit on `date`.
    /// Shared by Data Cleanup and the Timeline overlap popover (always creates a local backup first).
    func splitTrackAtVisits(trackStartTimestamp: TimeInterval, forDate date: Date) async -> Bool {
        await withCheckedContinuation { cont in
            GPXManager.shared.performTransaction(forDate: date, createBackup: true, mutate: { waypoints, tracks in
                guard let idx = tracks.firstIndex(where: { trk in
                    guard let r = GPXUtils.trackTimeRange(trk) else { return false }
                    return abs(r.start.timeIntervalSince1970 - trackStartTimestamp) < 2.0
                }) else {
                    return false
                }

                let targetTrack = tracks[idx]
                let visitTimes = waypoints.compactMap(\.time)
                let splitPieces = Self.splitTrack(targetTrack, atVisitTimestamps: visitTimes)
                guard splitPieces.count > 1 else {
                    return false
                }

                tracks.remove(at: idx)
                tracks.insert(contentsOf: splitPieces, at: idx)
                tracks.sort {
                    (GPXUtils.trackTimeRange($0)?.start ?? .distantPast) < (GPXUtils.trackTimeRange($1)?.start ?? .distantPast)
                }
                return true
            }, completion: { success in
                cont.resume(returning: success)
            })
        }
    }

    // MARK: - Safe Pre-Backed-Up Issue Fixes

    func applyFix(for issue: DataCleanupIssue) async -> Bool {
        guard issue.fixAction.isAutoFixable else { return false }

        let targetDate = issue.date
        let cal = Calendar.autoupdatingCurrent
        let places = PlaceManager.shared.getAllPlaces()

        switch issue.fixAction {
        case .addMidnightCarryoverPlace:
            guard let prevDate = cal.date(byAdding: .day, value: -1, to: targetDate) else { return false }
            let prevWaypoints: [GPXWaypoint] = await withCheckedContinuation { cont in
                GPXManager.shared.loadFileOffMain(forDate: prevDate) { wps, _ in
                    cont.resume(returning: wps)
                }
            }

            return await withCheckedContinuation { cont in
                GPXManager.shared.performTransaction(forDate: targetDate, createBackup: true, mutate: { waypoints, tracks in
                    let tempObjects: [TimelineObject] = waypoints.compactMap { wp in
                        guard let t = wp.time else { return nil }
                        return TimelineObject(type: .waypoint, startDate: t, endDate: t, name: wp.name, coordinates: [], points: [wp])
                    } + tracks.compactMap { trk in
                        guard let r = GPXUtils.trackTimeRange(trk) else { return nil }
                        return TimelineObject(type: .track, startDate: r.start, endDate: r.end, trackType: trk.type, coordinates: [], points: [], track: trk)
                    }

                    guard let proposal = MidnightPlaceProposalHelper.buildProposal(
                        for: targetDate,
                        timelineObjects: tempObjects,
                        previousDayWaypoints: prevWaypoints,
                        places: places,
                        calendar: cal
                    ), proposal.hasPreviousDayPlace else {
                        return false
                    }

                    waypoints.append(proposal.suggestedWaypoint)
                    waypoints.sort { ($0.time ?? .distantPast) < ($1.time ?? .distantPast) }
                    return true
                }, completion: { success in
                    cont.resume(returning: success)
                })
            }

        case .applySuggestedTrackType(let startTS, let suggestedType):
            return await withCheckedContinuation { cont in
                GPXManager.shared.performTransaction(forDate: targetDate, createBackup: true, mutate: { waypoints, tracks in
                    guard let idx = tracks.firstIndex(where: { trk in
                        guard let r = GPXUtils.trackTimeRange(trk) else { return false }
                        return abs(r.start.timeIntervalSince1970 - startTS) < 2.0
                    }) else {
                        return false
                    }
                    tracks[idx].type = (suggestedType == "unknown") ? nil : suggestedType
                    _ = AutomaticTrackMerger.mergeContiguousTracksAround(
                        index: idx,
                        tracks: &tracks,
                        waypoints: waypoints,
                        mergeSameKnownType: true,
                        absorbAdjacentSmallUnknowns: SettingsManager.shared.automaticallyMergeUnknownToKnownTypeTracks,
                        maximumUnknownPoints: SettingsManager.shared.automaticMergeUnknownTrackMaxPoints,
                        minimumKnownPoints: SettingsManager.shared.automaticMergeKnownTrackMinimumPoints
                    )
                    return true
                }, completion: { success in
                    cont.resume(returning: success)
                })
            }

        case .reassignWaypointToPlace(let wpTS, let targetPlaceId, _):
            guard let targetPlace = places.first(where: { $0.placeId == targetPlaceId }) else { return false }
            return await withCheckedContinuation { cont in
                GPXManager.shared.performTransaction(forDate: targetDate, createBackup: true, mutate: { waypoints, tracks in
                    guard let idx = waypoints.firstIndex(where: { wp in
                        guard let t = wp.time else { return false }
                        return abs(t.timeIntervalSince1970 - wpTS) < 2.0
                    }) else {
                        return false
                    }
                    _ = GPXUtils.updateWaypointMetadataFromPlace(updatedWaypoint: waypoints[idx], place: targetPlace)
                    if SettingsManager.shared.autoMergeConsecutiveSamePlaceVisits {
                        _ = AutomaticVisitMerger.mergeConsecutiveSamePlaceVisits(
                            waypoints: &waypoints,
                            tracks: tracks,
                            positionMode: SettingsManager.shared.autoMergeVisitPositionMode,
                            addSteps: SettingsManager.shared.mergeVisitAddSteps,
                            places: places,
                            restrictToTargetWaypoint: waypoints[idx]
                        )
                    }
                    return true
                }, completion: { success in
                    cont.resume(returning: success)
                })
            }

        case .unlinkInvalidPlaceId(let wpTS):
            return await withCheckedContinuation { cont in
                GPXManager.shared.performTransaction(forDate: targetDate, createBackup: true, mutate: { waypoints, _ in
                    guard let idx = waypoints.firstIndex(where: { wp in
                        guard let t = wp.time else { return false }
                        return abs(t.timeIntervalSince1970 - wpTS) < 2.0
                    }) else {
                        return false
                    }
                    waypoints[idx].extensions?.children.removeAll { $0.name == GPXExtensionKey.placeId.rawValue }
                    if waypoints[idx].extensions?.children.isEmpty == true {
                        waypoints[idx].extensions = nil
                    }
                    return true
                }, completion: { success in
                    cont.resume(returning: success)
                })
            }

        case .splitTrackAtVisits(let trackStartTS, _):
            return await splitTrackAtVisits(trackStartTimestamp: trackStartTS, forDate: targetDate)

        case .deduplicateOrTrimOverlap:
            return await withCheckedContinuation { cont in
                GPXManager.shared.performTransaction(forDate: targetDate, createBackup: true, mutate: { waypoints, tracks in
                    var changed = false

                    // 1. Deduplicate exact-same-second waypoints (keeping the richer named one)
                    waypoints.sort { ($0.time ?? .distantPast) < ($1.time ?? .distantPast) }
                    var dedupedWPs: [GPXWaypoint] = []
                    for wp in waypoints {
                        if let last = dedupedWPs.last,
                           let t1 = last.time,
                           let t2 = wp.time,
                           abs(t2.timeIntervalSince(t1)) < TimelineOverlapDetector.boundaryToleranceSeconds {
                            // Prefer the one with a non-empty PlaceId or name
                            let lastHasName = !(last.name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
                            let curHasName = !(wp.name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
                            if curHasName && !lastHasName {
                                dedupedWPs[dedupedWPs.count - 1] = wp
                            }
                            changed = true
                        } else {
                            dedupedWPs.append(wp)
                        }
                    }
                    waypoints = dedupedWPs

                    // 2. Trim overlapping tail trackpoints when consecutive tracks overlap
                    tracks.sort {
                        (GPXUtils.trackTimeRange($0)?.start ?? .distantPast) < (GPXUtils.trackTimeRange($1)?.start ?? .distantPast)
                    }
                    for i in 0..<max(0, tracks.count - 1) {
                        guard let nextStart = GPXUtils.trackTimeRange(tracks[i + 1])?.start else { continue }
                        for seg in tracks[i].segments {
                            let beforeCount = seg.points.count
                            seg.points.removeAll { pt in
                                guard let t = pt.time else { return false }
                                return t > nextStart.addingTimeInterval(TimelineOverlapDetector.boundaryToleranceSeconds)
                            }
                            if seg.points.count != beforeCount {
                                changed = true
                            }
                        }
                    }
                    tracks = GPXUtils.pruneEmptySegmentsAndTracks(tracks)

                    return changed
                }, completion: { success in
                    cont.resume(returning: success)
                })
            }

        case .smoothFlipFlopTracks:
            return await withCheckedContinuation { cont in
                GPXManager.shared.performTransaction(forDate: targetDate, createBackup: true, mutate: { waypoints, tracks in
                    var changed = false
                    tracks.sort {
                        (GPXUtils.trackTimeRange($0)?.start ?? .distantPast) < (GPXUtils.trackTimeRange($1)?.start ?? .distantPast)
                    }

                    // Smooth out short isolated flip-flop tracks sandwiched between identical surrounding track types
                    if tracks.count >= 3 {
                        for i in 1..<(tracks.count - 1) {
                            let prevType = tracks[i - 1].type?.lowercased() ?? ""
                            let curType = tracks[i].type?.lowercased() ?? ""
                            let nextType = tracks[i + 1].type?.lowercased() ?? ""
                            if !prevType.isEmpty && prevType != "unknown" && prevType == nextType && curType != prevType
                                && !GPXUtils.isUserConfirmedTrack(tracks[i])
                                && GPXUtils.trackPointCount(tracks[i]) <= 8 {
                                tracks[i].type = tracks[i - 1].type
                                changed = true
                            }
                        }
                    }

                    // Merge contiguous same-type tracks (no intervening waypoint)
                    var merged: [GPXTrack] = []
                    for trk in tracks {
                        guard let last = merged.last,
                              let lastRange = GPXUtils.trackTimeRange(last),
                              let curRange = GPXUtils.trackTimeRange(trk) else {
                            merged.append(trk)
                            continue
                        }
                        let hasWPBetween = waypoints.contains { wp in
                            guard let t = wp.time else { return false }
                            return t > lastRange.end && t < curRange.start
                        }
                        let lastType = last.type?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
                        let curType = trk.type?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
                        if !hasWPBetween && !lastType.isEmpty && lastType != "unknown" && lastType == curType {
                            for seg in trk.segments where !seg.points.isEmpty {
                                last.add(trackSegment: seg)
                            }
                            changed = true
                        } else {
                            merged.append(trk)
                        }
                    }
                    tracks = merged

                    // Also absorb small unknown tracks adjacent to known tracks
                    var idx = tracks.count - 1
                    while idx >= 0 {
                        if idx < tracks.count, AutomaticTrackMerger.normalizedKnownType(tracks[idx].type) != nil {
                            let res = AutomaticTrackMerger.mergeContiguousTracksAround(
                                index: idx,
                                tracks: &tracks,
                                waypoints: waypoints,
                                mergeSameKnownType: true,
                                absorbAdjacentSmallUnknowns: true,
                                maximumUnknownPoints: max(SettingsManager.shared.automaticMergeUnknownTrackMaxPoints, 4),
                                minimumKnownPoints: SettingsManager.shared.automaticMergeKnownTrackMinimumPoints
                            )
                            if res.didMerge {
                                changed = true
                                idx = min(idx, tracks.count - 1)
                                continue
                            }
                        }
                        idx -= 1
                    }

                    return changed
                }, completion: { success in
                    cont.resume(returning: success)
                })
            }

        case .manualReviewOnly:
            return false
        }
    }

    // MARK: - Formatting Helpers

    private static func resolveTimeZone(waypoints: [GPXWaypoint], tracks: [GPXTrack], fallback: TimeZone) -> TimeZone {
        for wp in waypoints {
            if let s = wp.extensions?[GPXExtensionKey.timezoneOffset.rawValue].text,
               let secs = Int(s),
               let tz = TimeZone(secondsFromGMT: secs) {
                return tz
            }
        }
        for trk in tracks {
            for seg in trk.segments {
                for pt in seg.points {
                    if let s = pt.extensions?[GPXExtensionKey.timezoneOffset.rawValue].text,
                       let secs = Int(s),
                       let tz = TimeZone(secondsFromGMT: secs) {
                        return tz
                    }
                }
            }
        }
        return fallback
    }

    private static func formatTime(_ date: Date, tz: TimeZone) -> String {
        let f = Self.timeFormatter
        f.timeZone = tz
        return f.string(from: date)
    }

    private static func formatDuration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        let hours = total / 3600
        let mins = (total % 3600) / 60
        if hours > 0 {
            return mins > 0 ? "\(hours)h \(mins)m" : "\(hours)h"
        }
        return "\(mins)m"
    }
}
