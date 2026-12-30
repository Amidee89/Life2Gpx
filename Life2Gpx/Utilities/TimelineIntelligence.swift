import Foundation
import CoreLocation
import CoreGPX

// MARK: - Temporal Overlap Detection

struct TimelineOverlapDetail: Identifiable, Equatable {
    let id: String
    let otherItemID: UUID?
    let otherItemLabel: String
    let reason: String
    let overlapSeconds: TimeInterval

    init(otherItemID: UUID?, otherItemLabel: String, reason: String, overlapSeconds: TimeInterval) {
        self.id = "\(otherItemID?.uuidString ?? "self")|\(otherItemLabel)|\(reason)"
        self.otherItemID = otherItemID
        self.otherItemLabel = otherItemLabel
        self.reason = reason
        self.overlapSeconds = overlapSeconds
    }
}

struct SplitTrackAtVisitsFix: Identifiable, Equatable {
    let trackStartTimestamp: TimeInterval
    let trackLabel: String
    let visitCount: Int

    var id: String { "\(Int(trackStartTimestamp))-\(trackLabel)" }
}

struct TimelineOverlapSummary: Equatable {
    let itemID: UUID
    let details: [TimelineOverlapDetail]
    var splitTrackFixes: [SplitTrackAtVisitsFix] = []

    var headline: String {
        details.count == 1 ? "Temporal Overlap Detected" : "\(details.count) Temporal Overlaps Detected"
    }

    var shortSummary: String {
        details.first?.reason ?? "This item overlaps in time with another timeline entry."
    }
}

enum RawGPXOverlapKind: Equatable {
    case trackTrack
    case visitVisit
    case trackSpansVisits(trackStartTimestamp: TimeInterval, trackLabel: String, visitCount: Int)
}

struct RawGPXOverlapIssue: Equatable {
    let kind: RawGPXOverlapKind
    let firstLabel: String
    let secondLabel: String
    let overlapStart: Date
    let overlapEnd: Date
    let overlapSeconds: TimeInterval
    let description: String
}

enum TimelineOverlapDetector {
    /// Minimum overlap duration (seconds) required to flag a track/track or visit-inside-track overlap,
    /// avoiding false positives on shared split boundaries.
    static let boundaryToleranceSeconds: TimeInterval = 1.0

    /// Detects overlapping items among a day's timeline objects.
    ///
    /// Rules:
    /// - Track ↔ Track: flagged when two tracks intersect by more than `boundaryToleranceSeconds`,
    ///   or share identical timestamps.
    /// - Visit ↔ Track: flagged when a visit's timestamp falls strictly inside a track's
    ///   `(start + tolerance, end - tolerance)` interval.
    /// - Visit ↔ Visit: flagged when two visits share essentially the same start timestamp
    ///   (`abs(t1 - t2) < boundaryToleranceSeconds`).
    /// - Invalid track: flagged when a track has `endDate < startDate`.
    static func detectOverlaps(
        in items: [TimelineObject],
        timeZone: TimeZone = .autoupdatingCurrent
    ) -> [UUID: TimelineOverlapSummary] {
        guard !items.isEmpty else { return [:] }

        var detailsByID: [UUID: [TimelineOverlapDetail]] = [:]
        // Track ID -> (trackStartTimestamp, trackLabel, set of spanned visit IDs)
        var spannedVisitsByTrackID: [UUID: (startTS: TimeInterval, label: String, visitIDs: Set<UUID>)] = [:]
        // Visit ID -> set of spanning track IDs
        var spanningTracksByVisitID: [UUID: Set<UUID>] = [:]

        func appendDetail(for id: UUID, detail: TimelineOverlapDetail) {
            var list = detailsByID[id, default: []]
            if !list.contains(detail) {
                list.append(detail)
                detailsByID[id] = list
            }
        }

        func recordVisitInsideTrack(visitID: UUID, trackID: UUID, trackStart: Date, trackLabel: String) {
            var entry = spannedVisitsByTrackID[trackID] ?? (trackStart.timeIntervalSince1970, trackLabel, [])
            entry.visitIDs.insert(visitID)
            spannedVisitsByTrackID[trackID] = entry
            spanningTracksByVisitID[visitID, default: []].insert(trackID)
        }

        // First check for inverted track ranges
        for item in items where item.type == .track {
            if let start = item.startDate, let end = item.endDate, end < start {
                let tz = item.localTimeZone ?? timeZone
                let reason = "Track ends (\(formatTime(end, timeZone: tz))) before it starts (\(formatTime(start, timeZone: tz)))."
                appendDetail(
                    for: item.id,
                    detail: TimelineOverlapDetail(
                        otherItemID: nil,
                        otherItemLabel: label(for: item),
                        reason: reason,
                        overlapSeconds: start.timeIntervalSince(end)
                    )
                )
            }
        }

        guard items.count >= 2 else {
            return detailsByID.mapValues { TimelineOverlapSummary(itemID: items[0].id, details: $0) }
        }

        for i in 0..<items.count {
            let a = items[i]
            guard let aStart = a.startDate else { continue }
            let aEnd = (a.type == .track) ? (a.endDate ?? aStart) : aStart

            for j in (i + 1)..<items.count {
                let b = items[j]
                guard let bStart = b.startDate else { continue }
                let bEnd = (b.type == .track) ? (b.endDate ?? bStart) : bStart

                let tzA = a.localTimeZone ?? timeZone
                let tzB = b.localTimeZone ?? timeZone

                switch (a.type, b.type) {
                case (.track, .track):
                    let overlapStart = max(aStart, bStart)
                    let overlapEnd = min(aEnd, bEnd)
                    let overlapDuration = overlapEnd.timeIntervalSince(overlapStart)
                    let identicalInstant = abs(aStart.timeIntervalSince(bStart)) < boundaryToleranceSeconds
                        && abs(aEnd.timeIntervalSince(bEnd)) < boundaryToleranceSeconds

                    if overlapDuration > boundaryToleranceSeconds || identicalInstant {
                        let effectiveOverlap = max(0, overlapDuration)
                        let bLabel = label(for: b)
                        let aLabel = label(for: a)
                        let overlapText = effectiveOverlap >= 1 ? " by \(formatOverlapDuration(effectiveOverlap))" : " (identical timestamps)"

                        appendDetail(
                            for: a.id,
                            detail: TimelineOverlapDetail(
                                otherItemID: b.id,
                                otherItemLabel: bLabel,
                                reason: "Overlaps with \(bLabel) (\(formatRange(bStart, bEnd, timeZone: tzA)))\(overlapText).",
                                overlapSeconds: effectiveOverlap
                            )
                        )
                        appendDetail(
                            for: b.id,
                            detail: TimelineOverlapDetail(
                                otherItemID: a.id,
                                otherItemLabel: aLabel,
                                reason: "Overlaps with \(aLabel) (\(formatRange(aStart, aEnd, timeZone: tzB)))\(overlapText).",
                                overlapSeconds: effectiveOverlap
                            )
                        )
                    }

                case (.waypoint, .track):
                    if aStart > bStart.addingTimeInterval(boundaryToleranceSeconds)
                        && aStart < bEnd.addingTimeInterval(-boundaryToleranceSeconds) {
                        let bLabel = label(for: b)
                        let aLabel = label(for: a)
                        let overlapSecs = bEnd.timeIntervalSince(aStart)
                        recordVisitInsideTrack(visitID: a.id, trackID: b.id, trackStart: bStart, trackLabel: bLabel)

                        appendDetail(
                            for: a.id,
                            detail: TimelineOverlapDetail(
                                otherItemID: b.id,
                                otherItemLabel: bLabel,
                                reason: "Visit at \(formatTime(aStart, timeZone: tzA)) falls inside \(bLabel) (\(formatRange(bStart, bEnd, timeZone: tzA))).",
                                overlapSeconds: overlapSecs
                            )
                        )
                        appendDetail(
                            for: b.id,
                            detail: TimelineOverlapDetail(
                                otherItemID: a.id,
                                otherItemLabel: aLabel,
                                reason: "Track (\(formatRange(bStart, bEnd, timeZone: tzB))) spans over visit \"\(aLabel)\" at \(formatTime(aStart, timeZone: tzB)).",
                                overlapSeconds: overlapSecs
                            )
                        )
                    }

                case (.track, .waypoint):
                    if bStart > aStart.addingTimeInterval(boundaryToleranceSeconds)
                        && bStart < aEnd.addingTimeInterval(-boundaryToleranceSeconds) {
                        let bLabel = label(for: b)
                        let aLabel = label(for: a)
                        let overlapSecs = aEnd.timeIntervalSince(bStart)
                        recordVisitInsideTrack(visitID: b.id, trackID: a.id, trackStart: aStart, trackLabel: aLabel)

                        appendDetail(
                            for: a.id,
                            detail: TimelineOverlapDetail(
                                otherItemID: b.id,
                                otherItemLabel: bLabel,
                                reason: "Track (\(formatRange(aStart, aEnd, timeZone: tzA))) spans over visit \"\(bLabel)\" at \(formatTime(bStart, timeZone: tzA)).",
                                overlapSeconds: overlapSecs
                            )
                        )
                        appendDetail(
                            for: b.id,
                            detail: TimelineOverlapDetail(
                                otherItemID: a.id,
                                otherItemLabel: aLabel,
                                reason: "Visit at \(formatTime(bStart, timeZone: tzB)) falls inside \(aLabel) (\(formatRange(aStart, aEnd, timeZone: tzB))).",
                                overlapSeconds: overlapSecs
                            )
                        )
                    }

                case (.waypoint, .waypoint):
                    if abs(aStart.timeIntervalSince(bStart)) < boundaryToleranceSeconds {
                        let bLabel = label(for: b)
                        let aLabel = label(for: a)
                        appendDetail(
                            for: a.id,
                            detail: TimelineOverlapDetail(
                                otherItemID: b.id,
                                otherItemLabel: bLabel,
                                reason: "Shares the exact same timestamp (\(formatTime(aStart, timeZone: tzA))) as visit \"\(bLabel)\".",
                                overlapSeconds: 0
                            )
                        )
                        appendDetail(
                            for: b.id,
                            detail: TimelineOverlapDetail(
                                otherItemID: a.id,
                                otherItemLabel: aLabel,
                                reason: "Shares the exact same timestamp (\(formatTime(bStart, timeZone: tzB))) as visit \"\(aLabel)\".",
                                overlapSeconds: 0
                            )
                        )
                    }
                }
            }
        }

        var result: [UUID: TimelineOverlapSummary] = [:]
        for (id, details) in detailsByID {
            var fixes: [SplitTrackAtVisitsFix] = []
            if let entry = spannedVisitsByTrackID[id], !entry.visitIDs.isEmpty {
                fixes.append(SplitTrackAtVisitsFix(
                    trackStartTimestamp: entry.startTS,
                    trackLabel: entry.label,
                    visitCount: entry.visitIDs.count
                ))
            }
            if let trackIDs = spanningTracksByVisitID[id] {
                for trkID in trackIDs {
                    if let entry = spannedVisitsByTrackID[trkID], !entry.visitIDs.isEmpty {
                        let fix = SplitTrackAtVisitsFix(
                            trackStartTimestamp: entry.startTS,
                            trackLabel: entry.label,
                            visitCount: entry.visitIDs.count
                        )
                        if !fixes.contains(fix) {
                            fixes.append(fix)
                        }
                    }
                }
            }
            fixes.sort { $0.trackStartTimestamp < $1.trackStartTimestamp }
            result[id] = TimelineOverlapSummary(itemID: id, details: details, splitTrackFixes: fixes)
        }
        return result
    }

    /// Raw GPX overlap detector shared by Historical Data Cleanup (`DataCleanupService`).
    /// Compacts all visits falling inside the same spanning track into a single `.trackSpansVisits` issue.
    static func detectRawOverlaps(
        waypoints: [GPXWaypoint],
        tracks: [GPXTrack],
        timeZone: TimeZone = .autoupdatingCurrent
    ) -> [RawGPXOverlapIssue] {
        var issues: [RawGPXOverlapIssue] = []

        struct TrackEntry {
            let label: String
            let start: Date
            let end: Date
        }

        var trackEntries: [TrackEntry] = []
        for track in tracks {
            guard let range = GPXUtils.trackTimeRange(track) else { continue }
            let typeLabel = (track.type?.isEmpty == false ? track.type!.capitalized : "Track")
            trackEntries.append(TrackEntry(label: typeLabel, start: range.start, end: range.end))
        }
        trackEntries.sort { $0.start < $1.start }

        // 1. Track ↔ Track overlaps
        for i in 0..<trackEntries.count {
            let a = trackEntries[i]
            for j in (i + 1)..<trackEntries.count {
                let b = trackEntries[j]
                if b.start > a.end.addingTimeInterval(boundaryToleranceSeconds) {
                    break
                }
                let overlapStart = max(a.start, b.start)
                let overlapEnd = min(a.end, b.end)
                let overlapSecs = overlapEnd.timeIntervalSince(overlapStart)
                let identical = abs(a.start.timeIntervalSince(b.start)) < boundaryToleranceSeconds
                    && abs(a.end.timeIntervalSince(b.end)) < boundaryToleranceSeconds
                if overlapSecs > boundaryToleranceSeconds || identical {
                    let dur = max(0, overlapSecs)
                    issues.append(RawGPXOverlapIssue(
                        kind: .trackTrack,
                        firstLabel: a.label,
                        secondLabel: b.label,
                        overlapStart: overlapStart,
                        overlapEnd: overlapEnd,
                        overlapSeconds: dur,
                        description: "\(a.label) (\(formatRange(a.start, a.end, timeZone: timeZone))) overlaps \(b.label) (\(formatRange(b.start, b.end, timeZone: timeZone))) by \(formatOverlapDuration(dur))."
                    ))
                }
            }
        }

        // 2. Visit ↔ Visit duplicate timestamps
        let validWaypoints = waypoints.compactMap { wp -> (label: String, time: Date)? in
            guard let time = wp.time else { return nil }
            let name = (wp.name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
                ? wp.name!.trimmingCharacters(in: .whitespacesAndNewlines)
                : "Unknown Place"
            return (name, time)
        }.sorted { $0.time < $1.time }

        for i in 0..<max(0, validWaypoints.count - 1) {
            let wp = validWaypoints[i]
            let next = validWaypoints[i + 1]
            if abs(next.time.timeIntervalSince(wp.time)) < boundaryToleranceSeconds {
                issues.append(RawGPXOverlapIssue(
                    kind: .visitVisit,
                    firstLabel: wp.label,
                    secondLabel: next.label,
                    overlapStart: wp.time,
                    overlapEnd: next.time,
                    overlapSeconds: 0,
                    description: "Visits \"\(wp.label)\" and \"\(next.label)\" share timestamp \(formatTime(wp.time, timeZone: timeZone))."
                ))
            }
        }

        // 3. Visit(s) inside Track — compacted to ONE issue per spanning track
        for track in trackEntries {
            let spannedVisits = validWaypoints.filter { wp in
                wp.time > track.start.addingTimeInterval(boundaryToleranceSeconds)
                    && wp.time < track.end.addingTimeInterval(-boundaryToleranceSeconds)
            }
            guard !spannedVisits.isEmpty else { continue }

            let count = spannedVisits.count
            let detail: String
            if count == 1 {
                let v = spannedVisits[0]
                detail = "\(track.label) (\(formatRange(track.start, track.end, timeZone: timeZone))) spans over visit \"\(v.label)\" at \(formatTime(v.time, timeZone: timeZone)). Splitting the track at this visit separates the trips cleanly."
            } else {
                let firstTime = formatTime(spannedVisits.first!.time, timeZone: timeZone)
                let lastTime = formatTime(spannedVisits.last!.time, timeZone: timeZone)
                detail = "\(track.label) (\(formatRange(track.start, track.end, timeZone: timeZone))) spans over \(count) visits (\(firstTime) to \(lastTime)). Splitting the track at each visit separates the trips without losing any GPS points."
            }

            issues.append(RawGPXOverlapIssue(
                kind: .trackSpansVisits(
                    trackStartTimestamp: track.start.timeIntervalSince1970,
                    trackLabel: track.label,
                    visitCount: count
                ),
                firstLabel: track.label,
                secondLabel: count == 1 ? spannedVisits[0].label : "\(count) visits",
                overlapStart: track.start,
                overlapEnd: track.end,
                overlapSeconds: track.end.timeIntervalSince(track.start),
                description: detail
            ))
        }

        return issues
    }

    private static func label(for item: TimelineObject) -> String {
        if item.type == .waypoint {
            let trimmed = item.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return trimmed.isEmpty ? "Unknown Place" : trimmed
        } else {
            let trimmed = item.trackType?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return trimmed.isEmpty ? "Movement" : trimmed.capitalized
        }
    }

    private static func formatTime(_ date: Date, timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        formatter.timeZone = timeZone
        return formatter.string(from: date)
    }

    private static func formatRange(_ start: Date, _ end: Date, timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        formatter.timeZone = timeZone
        return "\(formatter.string(from: start))–\(formatter.string(from: end))"
    }

    private static func formatOverlapDuration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        if total < 60 {
            return "\(total)s"
        }
        let mins = total / 60
        let secs = total % 60
        if mins < 60 {
            return secs > 0 ? "\(mins)m \(secs)s" : "\(mins)m"
        }
        let hours = mins / 60
        let remMins = mins % 60
        return remMins > 0 ? "\(hours)h \(remMins)m" : "\(hours)h"
    }
}

// MARK: - Midnight Place Proposal

struct MidnightPlaceProposal {
    let midnightDate: Date
    let firstItemStartDate: Date
    let timeZone: TimeZone
    let suggestedPlaceName: String?
    let suggestedIcon: String?
    let suggestedWaypoint: GPXWaypoint
    let hasPreviousDayPlace: Bool

    var draftTimelineObject: TimelineObject {
        let coord = CLLocationCoordinate2D(
            latitude: suggestedWaypoint.latitude ?? 0,
            longitude: suggestedWaypoint.longitude ?? 0
        )
        return TimelineObject(
            type: .waypoint,
            startDate: midnightDate,
            endDate: midnightDate,
            name: suggestedWaypoint.name,
            steps: 0,
            coordinates: [IdentifiableCoordinates(coordinates: [coord])],
            points: [GPXUtils.deepCopyPoint(suggestedWaypoint)],
            customIcon: suggestedIcon
        )
    }
}

enum MidnightPlaceProposalHelper {
    /// Days whose first recorded entry starts more than 10 minutes past 00:00 are considered missing a midnight anchor.
    static let missingMidnightThresholdSeconds: TimeInterval = 600

    /// Evaluates whether `date` is missing a midnight place and constructs a proposal,
    /// defaulting to the previous day's last visit when available.
    static func buildProposal(
        for date: Date,
        timelineObjects: [TimelineObject],
        previousDayWaypoints: [GPXWaypoint],
        places: [Place],
        calendar: Calendar = .autoupdatingCurrent
    ) -> MidnightPlaceProposal? {
        guard !timelineObjects.isEmpty else { return nil }
        guard let firstItem = timelineObjects.min(by: { ($0.startDate ?? .distantFuture) < ($1.startDate ?? .distantFuture) }),
              let firstStart = firstItem.startDate else {
            return nil
        }

        // Latest valid waypoint from the previous day
        let previousLastWaypoint = previousDayWaypoints
            .filter { $0.latitude != nil && $0.longitude != nil }
            .max(by: { ($0.time ?? .distantPast) < ($1.time ?? .distantPast) })

        let targetTimeZone = resolvedDayTimeZone(
            firstItem: firstItem,
            previousLastWaypoint: previousLastWaypoint,
            fallback: calendar.timeZone
        )

        let dayComps = calendar.dateComponents([.year, .month, .day], from: date)
        var tzCalendar = Calendar(identifier: .gregorian)
        tzCalendar.timeZone = targetTimeZone
        guard let midnightDate = tzCalendar.date(from: DateComponents(
            year: dayComps.year,
            month: dayComps.month,
            day: dayComps.day,
            hour: 0,
            minute: 0,
            second: 0
        )) else {
            return nil
        }

        // Already has a visit near midnight (±10 min) or an activity starting right at midnight
        let hasMidnightWaypoint = timelineObjects.contains { obj in
            guard obj.type == .waypoint, let t = obj.startDate else { return false }
            return abs(t.timeIntervalSince(midnightDate)) <= missingMidnightThresholdSeconds
        }
        if hasMidnightWaypoint {
            return nil
        }
        if firstStart.timeIntervalSince(midnightDate) <= missingMidnightThresholdSeconds {
            return nil
        }

        let tzOffsetStr = String(targetTimeZone.secondsFromGMT(for: midnightDate))

        if let prevWP = previousLastWaypoint,
           prevWP.latitude != nil,
           prevWP.longitude != nil {
            let carryover = GPXUtils.deepCopyPoint(prevWP)
            carryover.time = midnightDate

            // Resolve latest place metadata if linked or matched by coordinate
            let matchedPlace = resolvePlace(for: prevWP, places: places)
            if let matchedPlace {
                _ = GPXUtils.updateWaypointMetadataFromPlace(updatedWaypoint: carryover, place: matchedPlace)
            }

            // Reset day-specific counters and strip group tags from yesterday
            GPXUtils.updateExtension(for: carryover, with: [
                GPXExtensionKey.steps.rawValue: "0",
                GPXExtensionKey.timezoneOffset.rawValue: tzOffsetStr
            ])
            GPXUtils.setGroup(id: nil, name: nil, for: carryover)

            let displayName: String? = {
                if let pName = matchedPlace?.name, !pName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return pName
                }
                if let wName = carryover.name?.trimmingCharacters(in: .whitespacesAndNewlines), !wName.isEmpty {
                    return wName
                }
                return nil
            }()

            let resolvedIcon = matchedPlace?.customIcon ?? carryover.symbol

            return MidnightPlaceProposal(
                midnightDate: midnightDate,
                firstItemStartDate: firstStart,
                timeZone: targetTimeZone,
                suggestedPlaceName: displayName,
                suggestedIcon: resolvedIcon,
                suggestedWaypoint: carryover,
                hasPreviousDayPlace: true
            )
        }

        // No previous-day visit available: still propose adding a midnight visit manually using the first item's coordinate.
        let fallbackCoord = firstItem.identifiableCoordinates.first?.coordinates.first
            ?? CLLocationCoordinate2D(latitude: 0, longitude: 0)
        let draftWP = GPXWaypoint(latitude: fallbackCoord.latitude, longitude: fallbackCoord.longitude)
        draftWP.time = midnightDate
        GPXUtils.updateExtension(for: draftWP, with: [
            GPXExtensionKey.steps.rawValue: "0",
            GPXExtensionKey.timezoneOffset.rawValue: tzOffsetStr
        ])

        return MidnightPlaceProposal(
            midnightDate: midnightDate,
            firstItemStartDate: firstStart,
            timeZone: targetTimeZone,
            suggestedPlaceName: nil,
            suggestedIcon: nil,
            suggestedWaypoint: draftWP,
            hasPreviousDayPlace: false
        )
    }

    private static func resolvedDayTimeZone(
        firstItem: TimelineObject,
        previousLastWaypoint: GPXWaypoint?,
        fallback: TimeZone
    ) -> TimeZone {
        if let prevOffsetStr = previousLastWaypoint?.extensions?[GPXExtensionKey.timezoneOffset.rawValue].text,
           let seconds = Int(prevOffsetStr),
           let tz = TimeZone(secondsFromGMT: seconds) {
            return tz
        }
        if let itemTZ = firstItem.localTimeZone {
            return itemTZ
        }
        return fallback
    }

    private static func resolvePlace(for waypoint: GPXWaypoint, places: [Place]) -> Place? {
        if let rawId = waypoint.extensions?[GPXExtensionKey.placeId.rawValue].text?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawId.isEmpty,
           rawId != "-1" {
            if let direct = places.first(where: { $0.placeId == rawId || ($0.previousIds?.contains(rawId) ?? false) }) {
                return direct
            }
        }
        if let lat = waypoint.latitude, let lon = waypoint.longitude {
            let coord = CLLocationCoordinate2D(latitude: lat, longitude: lon)
            return places.first { place in
                guard place.isActive ?? true else { return false }
                if let poly = place.perimeterPolygonPoints, poly.count >= 3 {
                    let tuples = poly.map { ($0.latitude, $0.longitude) }
                    if CoordinateConverter.pointInPolygon(lat: lat, lng: lon, polygon: tuples) {
                        return true
                    }
                }
                return coord.distance(to: place.centerCoordinate) <= place.radius
            }
        }
        return nil
    }
}
