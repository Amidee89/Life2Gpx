import Foundation
import CoreGPX
import CoreLocation



func loadTimelineForDate(_ selectedDate: Date, completion: @escaping ([TimelineObject]) -> Void) {
    let startedAt = Date()
    LogManager.shared.logData(
        context: "TimelineManager",
        content: "loadTimelineForDate started for \(selectedDate). \(ResourceDiagnostics.memorySnapshot()), network={\(NetworkDiagnostics.shared.snapshot())}",
        verbosity: 5
    )
    GPXManager.shared.loadFileWithGroupsOffMain(forDate: selectedDate) { loadedWaypoints, gpxTracks, rootGroups in
        var gpxWaypoints = loadedWaypoints
        var timelineObjects = [TimelineObject]()
        LogManager.shared.logData(
            context: "TimelineManager",
            content: "GPX loaded for \(selectedDate). waypoints=\(gpxWaypoints.count), tracks=\(gpxTracks.count), trackSegments=\(gpxTracks.reduce(0) { $0 + $1.segments.count }), trackPoints=\(gpxTracks.flatMap(\.segments).reduce(0) { $0 + $1.points.count })",
            verbosity: 5
        )
        if gpxWaypoints.isEmpty && gpxTracks.isEmpty {
            LogManager.shared.logData(
                context: "TimelineManager",
                content: "loadTimelineForDate finished empty for \(selectedDate) in \(String(format: "%.3f", Date().timeIntervalSince(startedAt)))s.",
                verbosity: 4
            )
            DispatchQueue.main.async {
                completion([])
            }
            return
        }

        let updateMode = SettingsManager.shared.updatePlaceInformationMode
        let matchUnknownMode = SettingsManager.shared.matchUnknownPlacesMode

        if updateMode == .always || matchUnknownMode == .always {
            var updatedAny = false
            for waypoint in gpxWaypoints {
                if updateMode == .always,
                   let matchingPlace = GPXUtils.getMatchingPlace(for: waypoint),
                   GPXUtils.isWaypointPlaceInfoOutdated(waypoint, matchingPlace: matchingPlace) {
                    _ = GPXUtils.updateWaypointMetadataFromPlace(updatedWaypoint: waypoint, place: matchingPlace)
                    updatedAny = true
                }
                
                if matchUnknownMode == .always,
                   let lat = waypoint.latitude, let lon = waypoint.longitude {
                    let placeId = waypoint.extensions?["PlaceId"].text
                    if placeId == nil || placeId!.isEmpty {
                        if let matchingPlace = PlaceManager.shared.findPlacesAtCoordinates(for: CLLocationCoordinate2D(latitude: lat, longitude: lon)).first {
                            _ = GPXUtils.updateWaypointMetadataFromPlace(updatedWaypoint: waypoint, place: matchingPlace)
                            updatedAny = true
                        }
                    }
                }
            }

            if updatedAny {
                let settings = SettingsManager.shared
                if settings.autoMergeConsecutiveSamePlaceVisits {
                    _ = AutomaticVisitMerger.mergeConsecutiveSamePlaceVisits(
                        waypoints: &gpxWaypoints,
                        tracks: gpxTracks,
                        positionMode: settings.autoMergeVisitPositionMode,
                        addSteps: settings.mergeVisitAddSteps,
                        places: PlaceManager.shared.getAllPlaces()
                    )
                }
                LogManager.shared.logData(context: "TimelineManager", content: "Auto-updated place info / matched unknown places on file open for \(selectedDate). Saving GPX.", verbosity: 3)
                GPXManager.shared.saveLocationData(gpxWaypoints, tracks: gpxTracks, forDate: selectedDate)
            }
        }

        var allCoordinates = [GPXPointProtocol]()
        allCoordinates.append(contentsOf: gpxWaypoints)
        for track in gpxTracks {
            for segment in track.segments {
                allCoordinates.append(contentsOf: segment.points)
            }
        }

        allCoordinates.sort { ($0.time ?? Date.distantPast) < ($1.time ?? Date.distantPast) }

        let allPlaces = PlaceManager.shared.getAllPlaces()

        let waypointObjects = gpxWaypoints.map { waypoint -> TimelineObject in
            let coordinate = CLLocationCoordinate2D(latitude: waypoint.latitude ?? 0, longitude: waypoint.longitude ?? 0)
            
            var icon: String? = nil
            if let waypointPlaceId = waypoint.extensions?["PlaceId"].text, !waypointPlaceId.isEmpty {
                if let matchingPlace = allPlaces.first(where: { $0.placeId == waypointPlaceId || ($0.previousIds?.contains(waypointPlaceId) ?? false) }) {
                    icon = matchingPlace.customIcon
                }
            }
            
            let groupInfo = GPXUtils.groupInfo(for: waypoint)
            let rootGroup = groupInfo.flatMap { rootGroups[$0.id] }
            let resolvedGroupName = rootGroup?.name ?? groupInfo?.name
            let resolvedGroupIcon = rootGroup?.icon

            return TimelineObject(
                type: .waypoint,
                startDate: waypoint.time,
                endDate: waypoint.time,
                name: waypoint.name,
                steps: Int(waypoint.extensions?["Steps"].text ?? "0") ?? 0,
                coordinates: [IdentifiableCoordinates(coordinates: [coordinate])],
                points: [waypoint as GPXWaypoint],
                customIcon: icon,
                groupId: groupInfo?.id,
                groupName: resolvedGroupName,
                groupIcon: resolvedGroupIcon
            )
        }
        timelineObjects.append(contentsOf: waypointObjects)

        for track in gpxTracks {
            var steps = 0
            var totalDistanceMeters: Double = 0
            var activeDurationSeconds: TimeInterval = 0
            var segmentCoordinateGroups: [[CLLocationCoordinate2D]] = []
            var allValidTrackPoints: [GPXTrackPoint] = []
            var waypoints: [GPXWaypoint] = []

            for trackSegment in track.segments {
                let segCoords = trackSegment.points.compactMap { pt -> CLLocationCoordinate2D? in
                    guard let lat = pt.latitude, let lon = pt.longitude else { return nil }
                    return CLLocationCoordinate2D(latitude: lat, longitude: lon)
                }
                if !segCoords.isEmpty {
                    segmentCoordinateGroups.append(segCoords)
                }

                for (index, trackPoint) in trackSegment.points.enumerated() {
                    if trackPoint.latitude != nil && trackPoint.longitude != nil {
                        allValidTrackPoints.append(trackPoint)
                    }
                    if index < trackSegment.points.count - 1 {
                        totalDistanceMeters += calculateDistance(from: trackPoint, to: trackSegment.points[index + 1])
                    }
                    steps += Int(trackPoint.extensions?["Steps"].text ?? "0") ?? 0
                    waypoints.append(trackPoint)
                }

                let segTimes = trackSegment.points.compactMap(\.time)
                if let segStart = segTimes.min(), let segEnd = segTimes.max(), segEnd > segStart {
                    activeDurationSeconds += segEnd.timeIntervalSince(segStart)
                }
            }

            let numberOfPoints = allValidTrackPoints.count
            guard numberOfPoints > 0, !segmentCoordinateGroups.isEmpty else { continue }

            var extensionToPrevious: [CLLocationCoordinate2D]? = nil
            var extensionToNext: [CLLocationCoordinate2D]? = nil
            let connectMode = SettingsManager.shared.visuallyConnectTracksMode

            if let firstTrackPoint = allValidTrackPoints.first,
               let firstLat = firstTrackPoint.latitude,
               let firstLon = firstTrackPoint.longitude {
                if let closestPreviousPoint = findClosestPoint(to: firstTrackPoint, inSorted: allCoordinates, before: true),
                   let prevLat = closestPreviousPoint.latitude,
                   let prevLon = closestPreviousPoint.longitude {
                    let prevCoord = CLLocationCoordinate2D(latitude: prevLat, longitude: prevLon)
                    let firstCoord = CLLocationCoordinate2D(latitude: firstLat, longitude: firstLon)
                    if connectMode == .solid {
                        segmentCoordinateGroups[0].insert(prevCoord, at: 0)
                    } else if connectMode == .transparent {
                        extensionToPrevious = [prevCoord, firstCoord]
                    }
                }
            }

            if let lastTrackPoint = allValidTrackPoints.last,
               let lastLat = lastTrackPoint.latitude,
               let lastLon = lastTrackPoint.longitude {
                if let closestNextPoint = findClosestPoint(to: lastTrackPoint, inSorted: allCoordinates, before: false),
                   let nextLat = closestNextPoint.latitude,
                   let nextLon = closestNextPoint.longitude {
                    let lastCoord = CLLocationCoordinate2D(latitude: lastLat, longitude: lastLon)
                    let nextCoord = CLLocationCoordinate2D(latitude: nextLat, longitude: nextLon)
                    if connectMode == .solid {
                        segmentCoordinateGroups[segmentCoordinateGroups.count - 1].append(nextCoord)
                    } else if connectMode == .transparent {
                        extensionToNext = [lastCoord, nextCoord]
                    }
                }
            }

            let trackStartDate = allValidTrackPoints.compactMap(\.time).min()
            let trackEndDate = allValidTrackPoints.compactMap(\.time).max() ?? trackStartDate
            let fallbackDurationSeconds: TimeInterval = {
                if let start = trackStartDate, let end = trackEndDate {
                    return max(0, end.timeIntervalSince(start))
                }
                return 0
            }()
            let effectiveDurationHours = (activeDurationSeconds > 0 ? activeDurationSeconds : fallbackDurationSeconds) / 3600.0
            let rawSpeed = effectiveDurationHours > 0 ? (totalDistanceMeters / 1000.0) / effectiveDurationHours : 0
            let averageSpeed = rawSpeed.isFinite ? rawSpeed : 0
            let groupInfo = GPXUtils.groupInfo(for: track)
            let rootGroup = groupInfo.flatMap { rootGroups[$0.id] }
            let resolvedGroupName = rootGroup?.name ?? groupInfo?.name
            let resolvedGroupIcon = rootGroup?.icon
            let trackObject = TimelineObject(
                type: .track,
                startDate: trackStartDate,
                endDate: trackEndDate,
                trackType: track.type,
                steps: steps,
                meters: Int(totalDistanceMeters),
                numberOfPoints: numberOfPoints,
                averageSpeed: averageSpeed,
                coordinates: segmentCoordinateGroups.map { IdentifiableCoordinates(coordinates: $0) },
                extensionToPrevious: extensionToPrevious,
                extensionToNext: extensionToNext,
                points: waypoints,
                track: track,
                groupId: groupInfo?.id,
                groupName: resolvedGroupName,
                groupIcon: resolvedGroupIcon
            )
            timelineObjects.append(trackObject)
        }

        timelineObjects = timelineObjects.sorted(by: { ($0.startDate ?? Date.distantPast) < ($1.startDate ?? Date.distantPast) })

        for (index, item) in timelineObjects.enumerated() {
            if item.type == .waypoint {
                if index + 1 < timelineObjects.count, let nextStart = timelineObjects[index + 1].startDate {
                    item.endDate = nextStart
                } else {
                    item.endDate = adjustDateToEndOfDayIfNeeded(date: Date(), comparedToDate: selectedDate)
                }
                if let start = item.startDate, let end = item.endDate {
                    item.duration = calculateDuration(from: start, to: end)
                }
            } else {
                if let start = item.startDate, let end = item.endDate {
                    item.duration = calculateDuration(from: start, to: end)
                } else if let start = item.startDate, index + 1 < timelineObjects.count, let nextStart = timelineObjects[index + 1].startDate {
                    item.duration = calculateDuration(from: start, to: nextStart)
                }
            }
        }
        let totalTrackPoints = timelineObjects
            .filter { $0.type == .track }
            .flatMap(\.identifiableCoordinates)
            .reduce(0) { $0 + $1.coordinates.count }
        let executionTime = Date().timeIntervalSince(startedAt)
        LogManager.shared.logData(
            context: "TimelineManager",
            content: "loadTimelineForDate finished for \(selectedDate) in \(String(format: "%.3f", executionTime))s. objects=\(timelineObjects.count), totalTrackPoints=\(totalTrackPoints), \(ResourceDiagnostics.memorySnapshot())",
            verbosity: 4
        )
        ResourceTracker.shared.logResourceEvent(context: "TimelineLoad", executionTime: executionTime)
        DispatchQueue.main.async {
            completion(timelineObjects)
        }
        return
    }
}

func findClosestPoint(to point: GPXPointProtocol, in points: [GPXPointProtocol], before: Bool) -> GPXPointProtocol? {
    let sortedPoints = points.sorted { ($0.time ?? Date.distantPast) < ($1.time ?? Date.distantPast) }
    return findClosestPoint(to: point, inSorted: sortedPoints, before: before)
}

private func findClosestPoint(to point: GPXPointProtocol, inSorted sortedPoints: [GPXPointProtocol], before: Bool) -> GPXPointProtocol? {
    guard let pointTime = point.time else { return nil }
    if before {
        return sortedPoints.last { ($0.time ?? Date.distantFuture) < pointTime }
    } else {
        return sortedPoints.first { ($0.time ?? Date.distantPast) > pointTime }
    }
}

func adjustDateToEndOfDayIfNeeded(date: Date, comparedToDate selectedDate: Date) -> Date {
    let calendar = Calendar.autoupdatingCurrent
    if !calendar.isDate(date, inSameDayAs: selectedDate) {
        var dateComponents = calendar.dateComponents([.year, .month, .day], from: selectedDate)
        dateComponents.hour = 23
        dateComponents.minute = 59
        dateComponents.second = 59
        return calendar.date(from: dateComponents) ?? date
    }
    return date
}

func calculateDuration(from startDate: Date, to endDate: Date) -> String {
    let interval = endDate.timeIntervalSince(startDate)
    let totalSeconds = max(0, Int(interval))
    let hours = totalSeconds / 3600
    let minutes = (totalSeconds % 3600) / 60
    let seconds = totalSeconds % 60
    if hours > 0 {
        return String(format: "%01dh %01dm", hours, minutes)
    } else if minutes > 0 {
        return String(format: "%01dm", minutes)
    } else {
        return String(format: "0m %01ds", seconds)
    }
}

func calculateDistance(from startCoordinate: GPXPointProtocol, to endCoordinate: GPXPointProtocol) -> Double {
    let startLocation = CLLocation(latitude: startCoordinate.latitude ?? 0, longitude: startCoordinate.longitude ?? 0)
    let endLocation = CLLocation(latitude: endCoordinate.latitude ?? 0, longitude: endCoordinate.longitude ?? 0)
    return startLocation.distance(from: endLocation)
}
