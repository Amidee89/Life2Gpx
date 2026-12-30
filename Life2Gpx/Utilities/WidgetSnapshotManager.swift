//
//  WidgetSnapshotManager.swift
//  Life2Gpx
//
//  Builds and publishes lightweight daily status snapshots (current/last Place,
//  moving/stationary state, total steps, and top activities) to the shared
//  App Group UserDefaults for Lockscreen_Widgets.
//

import Foundation
import CoreGPX
import CoreLocation
import WidgetKit

struct WidgetActivityEntry: Codable, Equatable, Hashable, Identifiable {
    let id: String
    let name: String
    let icon: String
    let colorHex: String
    let meters: Int
    let durationSeconds: Int
    let steps: Int
}

struct WidgetDailySnapshot: Codable, Equatable {
    let dayKey: String
    let generatedAt: Date
    let lastUpdateTimestamp: Date?
    let statusType: String
    let isStationary: Bool
    let currentPlaceName: String?
    let currentPlaceIcon: String?
    let currentPlaceArrivedAt: Date?
    let currentActivityName: String?
    let currentActivityIcon: String?
    let currentActivityColorHex: String?
    let totalStepsToday: Int
    let totalDistanceMetersToday: Int
    let topActivities: [WidgetActivityEntry]
}

final class WidgetSnapshotManager {
    static let shared = WidgetSnapshotManager()

    static let appGroupSuiteName = "group.DeltaCygniLabs.Life2Gpx"
    static let widgetKind = "Lockscreen_Widgets"
    static let snapshotDefaultsKey = "widgetDailySnapshotV1"

    private let stateLock = NSLock()
    private var lastReloadDate: Date?
    private var lastPublishedFingerprint: String?
    private let minimumBackgroundReloadInterval: TimeInterval = 120.0

    private init() {}

    static func dayKey(for date: Date, calendar: Calendar = .autoupdatingCurrent) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", comps.year ?? 0, comps.month ?? 0, comps.day ?? 0)
    }

    // MARK: - Pure Snapshot Builder

    static func buildSnapshot(
        waypoints: [GPXWaypoint],
        tracks: [GPXTrack],
        places: [Place],
        trackTypes: [TrackType],
        forDate date: Date,
        liveUpdateTimestamp: Date? = nil,
        liveUpdateType: LocationUpdateType? = nil,
        previousSnapshot: WidgetDailySnapshot? = nil,
        distanceThresholdMeters: Int = 0,
        calendar: Calendar = .autoupdatingCurrent
    ) -> WidgetDailySnapshot {
        let dayStr = dayKey(for: date, calendar: calendar)

        // Build quick Place lookup (primary placeId + previousIds)
        var placeById: [String: Place] = [:]
        for place in places {
            placeById[place.placeId] = place
            for prev in place.previousIds ?? [] {
                if let prev, !prev.isEmpty, placeById[prev] == nil {
                    placeById[prev] = place
                }
            }
        }

        // Build quick TrackType lookup
        var trackTypeById: [String: TrackType] = [:]
        for tt in trackTypes {
            trackTypeById[tt.id.lowercased()] = tt
        }

        // Sort waypoints chronologically and sum waypoint steps
        let sortedWaypoints = waypoints.sorted { ($0.time ?? Date.distantPast) < ($1.time ?? Date.distantPast) }
        var totalSteps = 0
        for wp in sortedWaypoints {
            totalSteps += Int(wp.extensions?[GPXExtensionKey.steps.rawValue].text ?? "0") ?? 0
        }

        // Aggregate tracks by type & locate latest track
        struct TrackBucket {
            var meters: Double = 0
            var durationSeconds: Double = 0
            var steps: Int = 0
        }
        var buckets: [String: TrackBucket] = [:]
        var totalDistanceMeters: Double = 0
        var latestTrackEnd: Date? = nil
        var latestTrackTypeRaw: String? = nil

        for track in tracks {
            let points = track.segments.flatMap(\.points)
            guard !points.isEmpty else { continue }

            var trackMeters: Double = 0
            var trackSteps = 0
            for seg in track.segments {
                for idx in seg.points.indices {
                    if idx < seg.points.count - 1 {
                        trackMeters += calculateDistance(from: seg.points[idx], to: seg.points[idx + 1])
                    }
                    trackSteps += Int(seg.points[idx].extensions?[GPXExtensionKey.steps.rawValue].text ?? "0") ?? 0
                }
            }

            totalSteps += trackSteps
            totalDistanceMeters += trackMeters

            let times = points.compactMap(\.time)
            let start = times.min()
            let end = times.max() ?? start
            let durationSec = (start != nil && end != nil) ? max(0, end!.timeIntervalSince(start!)) : 0

            if let end, latestTrackEnd == nil || end > latestTrackEnd! {
                latestTrackEnd = end
                latestTrackTypeRaw = track.type
            }

            let normalizedType = track.type?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased() ?? ""
            if !normalizedType.isEmpty && normalizedType != "unknown" {
                var bucket = buckets[normalizedType] ?? TrackBucket()
                bucket.meters += trackMeters
                bucket.durationSeconds += durationSec
                bucket.steps += trackSteps
                buckets[normalizedType] = bucket
            }
        }

        // Build top 3 activities (respecting distance threshold)
        let threshold = max(0, distanceThresholdMeters)
        let topActivities: [WidgetActivityEntry] = buckets
            .compactMap { typeId, bucket -> WidgetActivityEntry? in
                let roundedMeters = Int(round(bucket.meters))
                guard roundedMeters >= threshold else { return nil }
                let meta = trackTypeById[typeId]
                let displayName = meta?.name ?? typeId
                    .replacingOccurrences(of: "_", with: " ")
                    .capitalized
                let icon = meta?.icon ?? "figure.walk"
                let colorHex = meta?.colorHex ?? "#007AFF"
                return WidgetActivityEntry(
                    id: typeId,
                    name: displayName,
                    icon: icon,
                    colorHex: colorHex,
                    meters: roundedMeters,
                    durationSeconds: Int(round(bucket.durationSeconds)),
                    steps: bucket.steps
                )
            }
            .sorted { lhs, rhs in
                if lhs.meters != rhs.meters {
                    return lhs.meters > rhs.meters
                }
                if lhs.durationSeconds != rhs.durationSeconds {
                    return lhs.durationSeconds > rhs.durationSeconds
                }
                return lhs.name < rhs.name
            }
            .prefix(3)
            .map { $0 }

        // Resolve latest visit & place name/icon
        let latestWaypoint = sortedWaypoints.last
        let latestWaypointTime = latestWaypoint?.time

        func resolvePlaceInfo(from wp: GPXWaypoint) -> (name: String?, icon: String?) {
            let pid = wp.extensions?[GPXExtensionKey.placeId.rawValue].text?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let matchedPlace = (pid != nil && pid != "-1") ? placeById[pid!] : nil
            let rawName = (matchedPlace?.name ?? wp.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanName: String?
            if rawName.isEmpty ||
                rawName.caseInsensitiveCompare("Unknown Place") == .orderedSame ||
                rawName.caseInsensitiveCompare("Unknown") == .orderedSame {
                cleanName = nil
            } else {
                cleanName = rawName
            }
            let rawIcon = (matchedPlace?.customIcon ?? wp.symbol ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanIcon = rawIcon.isEmpty ? nil : rawIcon
            return (cleanName, cleanIcon)
        }

        var resolvedPlaceName: String? = nil
        var resolvedPlaceIcon: String? = nil
        var resolvedPlaceArrivedAt: Date? = nil

        if let latestWaypoint {
            let info = resolvePlaceInfo(from: latestWaypoint)
            resolvedPlaceName = info.name
            resolvedPlaceIcon = info.icon
            resolvedPlaceArrivedAt = latestWaypoint.time
            // If the very latest visit is unknown, still check if an earlier visit had a name only if we're moving
        } else if let prev = previousSnapshot, prev.currentPlaceName != nil {
            // Preserve last known place across midnight before today's first waypoint lands
            resolvedPlaceName = prev.currentPlaceName
            resolvedPlaceIcon = prev.currentPlaceIcon
            resolvedPlaceArrivedAt = prev.currentPlaceArrivedAt
        }

        // Determine latest GPX event time & moving/stationary status
        let latestGpxTimestamp: Date? = {
            switch (latestWaypointTime, latestTrackEnd) {
            case (let w?, let t?): return max(w, t)
            case (let w?, nil): return w
            case (nil, let t?): return t
            case (nil, nil): return nil
            }
        }()

        let isStationary: Bool
        if let liveType = liveUpdateType,
           let liveTime = liveUpdateTimestamp,
           latestGpxTimestamp == nil || liveTime >= latestGpxTimestamp!.addingTimeInterval(-15) {
            isStationary = (liveType == .stationary)
        } else if let wTime = latestWaypointTime, let tEnd = latestTrackEnd {
            isStationary = wTime >= tEnd
        } else if latestWaypointTime != nil {
            isStationary = true
        } else if latestTrackEnd != nil {
            isStationary = false
        } else if let liveType = liveUpdateType {
            isStationary = (liveType == .stationary)
        } else {
            isStationary = previousSnapshot?.isStationary ?? true
        }

        let finalTimestamp: Date? = {
            switch (liveUpdateTimestamp, latestGpxTimestamp) {
            case (let a?, let b?): return max(a, b)
            case (let a?, nil): return a
            case (nil, let b?): return b
            case (nil, nil): return previousSnapshot?.lastUpdateTimestamp
            }
        }()

        // Resolve current track activity info when moving
        var currentActivityName: String? = nil
        var currentActivityIcon: String? = nil
        var currentActivityColorHex: String? = nil
        if !isStationary {
            let normLatest = latestTrackTypeRaw?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased() ?? ""
            if !normLatest.isEmpty && normLatest != "unknown" {
                let meta = trackTypeById[normLatest]
                currentActivityName = meta?.name ?? normLatest.replacingOccurrences(of: "_", with: " ").capitalized
                currentActivityIcon = meta?.icon ?? "figure.walk"
                currentActivityColorHex = meta?.colorHex ?? "#007AFF"
            } else {
                currentActivityName = "Moving"
                currentActivityIcon = "location.fill"
                currentActivityColorHex = "#007AFF"
            }
        }

        let statusLabel: String
        if isStationary {
            statusLabel = LocationUpdateType.stationary.rawValue
        } else {
            statusLabel = currentActivityName ?? LocationUpdateType.moving.rawValue
        }

        return WidgetDailySnapshot(
            dayKey: dayStr,
            generatedAt: Date(),
            lastUpdateTimestamp: finalTimestamp,
            statusType: statusLabel,
            isStationary: isStationary,
            currentPlaceName: resolvedPlaceName,
            currentPlaceIcon: resolvedPlaceIcon,
            currentPlaceArrivedAt: resolvedPlaceArrivedAt,
            currentActivityName: currentActivityName,
            currentActivityIcon: currentActivityIcon,
            currentActivityColorHex: currentActivityColorHex,
            totalStepsToday: totalSteps,
            totalDistanceMetersToday: Int(round(totalDistanceMeters)),
            topActivities: topActivities
        )
    }

    // MARK: - Persistence & Reloads

    func loadSavedSnapshot() -> WidgetDailySnapshot? {
        guard let defaults = UserDefaults(suiteName: Self.appGroupSuiteName),
              let data = defaults.data(forKey: Self.snapshotDefaultsKey) else {
            return nil
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try? decoder.decode(WidgetDailySnapshot.self, from: data)
    }

    func publishFromGPX(
        waypoints: [GPXWaypoint],
        tracks: [GPXTrack],
        forDate date: Date,
        liveUpdateTimestamp: Date? = nil,
        liveUpdateType: LocationUpdateType? = nil,
        forceReload: Bool = false
    ) {
        let cal = Calendar.autoupdatingCurrent
        guard cal.isDateInToday(date) else { return }

        let places = PlaceManager.shared.getAllPlaces()
        let trackTypes = PreferencesManager.shared.trackTypes
        let threshold = SettingsManager.shared.activitySummaryDistanceThreshold
        let existing = loadSavedSnapshot()

        let resolvedLiveTime = liveUpdateTimestamp ?? (UserDefaults.standard.object(forKey: "lastUpdateTimestamp") as? Date)
        let resolvedLiveType: LocationUpdateType? = liveUpdateType ?? {
            guard let raw = UserDefaults.standard.string(forKey: "lastUpdateType") else { return nil }
            return LocationUpdateType(rawValue: raw)
        }()

        let snapshot = Self.buildSnapshot(
            waypoints: waypoints,
            tracks: tracks,
            places: places,
            trackTypes: trackTypes,
            forDate: date,
            liveUpdateTimestamp: resolvedLiveTime,
            liveUpdateType: resolvedLiveType,
            previousSnapshot: existing,
            distanceThresholdMeters: threshold,
            calendar: cal
        )
        saveAndReloadIfNeeded(snapshot, forceReload: forceReload)
    }

    /// Updates live status timestamp/type right when LocationManager writes a point,
    /// preserving today's aggregated place & top activities while refreshing status.
    func updateLiveStatus(timestamp: Date, type: LocationUpdateType) {
        let existing = loadSavedSnapshot()
        let todayKey = Self.dayKey(for: timestamp)
        let isSameDay = existing?.dayKey == todayKey

        let isStationary = (type == .stationary)
        let updated = WidgetDailySnapshot(
            dayKey: todayKey,
            generatedAt: Date(),
            lastUpdateTimestamp: timestamp,
            statusType: type.rawValue,
            isStationary: isStationary,
            currentPlaceName: existing?.currentPlaceName,
            currentPlaceIcon: existing?.currentPlaceIcon,
            currentPlaceArrivedAt: existing?.currentPlaceArrivedAt,
            currentActivityName: isStationary ? nil : (existing?.currentActivityName ?? type.rawValue),
            currentActivityIcon: isStationary ? nil : (existing?.currentActivityIcon ?? "location.fill"),
            currentActivityColorHex: isStationary ? nil : (existing?.currentActivityColorHex ?? "#007AFF"),
            totalStepsToday: isSameDay ? (existing?.totalStepsToday ?? 0) : 0,
            totalDistanceMetersToday: isSameDay ? (existing?.totalDistanceMetersToday ?? 0) : 0,
            topActivities: isSameDay ? (existing?.topActivities ?? []) : []
        )
        let statusChanged = existing?.isStationary != isStationary
        saveAndReloadIfNeeded(updated, forceReload: statusChanged)
    }

    /// Refreshes today's widget snapshot from disk if today hasn't been published yet
    /// (for example right after launching the app or switching back to foreground).
    func refreshTodayFromDiskIfNeeded(forceReload: Bool = false) {
        let today = Date()
        let todayKey = Self.dayKey(for: today)
        if !forceReload, let existing = loadSavedSnapshot(), existing.dayKey == todayKey {
            return
        }
        GPXManager.shared.loadFileOffMain(forDate: today) { waypoints, tracks in
            guard !waypoints.isEmpty || !tracks.isEmpty else { return }
            self.publishFromGPX(waypoints: waypoints, tracks: tracks, forDate: today, forceReload: forceReload)
        }
    }

    private func saveAndReloadIfNeeded(_ snapshot: WidgetDailySnapshot, forceReload: Bool) {
        guard let defaults = UserDefaults(suiteName: Self.appGroupSuiteName) else { return }

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        if let encoded = try? encoder.encode(snapshot) {
            defaults.set(encoded, forKey: Self.snapshotDefaultsKey)
        }
        if let ts = snapshot.lastUpdateTimestamp {
            defaults.set(ts, forKey: "lastUpdateTimestamp")
        }
        defaults.set(snapshot.statusType, forKey: "lastUpdateType")

        let fingerprint = semanticFingerprint(for: snapshot)
        let now = Date()
        var shouldReload = false

        stateLock.lock()
        let contentChanged = (lastPublishedFingerprint != fingerprint)
        let intervalElapsed = (lastReloadDate == nil) || (now.timeIntervalSince(lastReloadDate!) >= minimumBackgroundReloadInterval)
        if forceReload || contentChanged || intervalElapsed {
            lastPublishedFingerprint = fingerprint
            lastReloadDate = now
            shouldReload = true
        }
        stateLock.unlock()

        if shouldReload {
            WidgetCenter.shared.reloadTimelines(ofKind: Self.widgetKind)
        }
    }

    private func semanticFingerprint(for snapshot: WidgetDailySnapshot) -> String {
        let topSummary = snapshot.topActivities
            .map { "\($0.id):\($0.meters / 100)" }
            .joined(separator: ",")
        let stepsBucket = snapshot.totalStepsToday / 50
        return "\(snapshot.dayKey)|\(snapshot.isStationary)|\(snapshot.currentPlaceName ?? "")|\(snapshot.currentActivityName ?? "")|\(stepsBucket)|\(topSummary)"
    }
}
