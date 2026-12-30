import Foundation
import CoreLocation
import CoreGPX

// MARK: - Random Global Coordinate Shift Vector

struct CoordinateShiftVector: Equatable {
    let deltaLat: Double
    let deltaLon: Double

    /// Generates a random global translation vector capable of placing the dataset anywhere
    /// on Earth while keeping all shifted latitudes safely inside `[-75°, +75°]` for clean map projection.
    static func randomGlobal(forLatitudes latitudes: [Double]) -> CoordinateShiftVector {
        let finiteLats = latitudes.filter(\.isFinite)
        let minLat = finiteLats.min() ?? 0.0
        let maxLat = finiteLats.max() ?? 0.0

        let lowerBound = max(-150.0, -75.0 - minLat)
        let upperBound = min(150.0, 75.0 - maxLat)

        let deltaLat: Double
        if lowerBound < upperBound {
            // Avoid tiny shifts near 0 when possible so anonymized data visibly moves elsewhere
            var candidate = Double.random(in: lowerBound...upperBound)
            if abs(candidate) < 5.0, (upperBound - lowerBound) > 20.0 {
                candidate = Double.random(in: lowerBound...upperBound)
            }
            deltaLat = candidate
        } else {
            deltaLat = 0.0
        }

        // Full 360° global longitude shift, avoiding tiny offsets around 0°
        var deltaLon = Double.random(in: -180.0...180.0)
        if abs(deltaLon) < 10.0 {
            deltaLon = deltaLon >= 0 ? deltaLon + 45.0 : deltaLon - 45.0
        }
        deltaLon = MapGeometryUtils.wrapLongitude(deltaLon)

        return CoordinateShiftVector(deltaLat: deltaLat, deltaLon: deltaLon)
    }

    func apply(latitude: Double, longitude: Double) -> (latitude: Double, longitude: Double) {
        let shiftedLat = MapGeometryUtils.clampLatitude(latitude + deltaLat, maxAbs: 85.0)
        let shiftedLon = MapGeometryUtils.wrapLongitude(longitude + deltaLon)
        return (shiftedLat, shiftedLon)
    }

    func apply(to coordinate: CLLocationCoordinate2D) -> CLLocationCoordinate2D {
        let shifted = apply(latitude: coordinate.latitude, longitude: coordinate.longitude)
        return CLLocationCoordinate2D(latitude: shifted.latitude, longitude: shifted.longitude)
    }
}

// MARK: - Stateful Anonymizer Session (Consistent Labels & Shift Across Multi-Day Exports)

final class DataAnonymizer {
    let shiftVector: CoordinateShiftVector
    private var placeLabelMap: [String: String] = [:]
    private var placeIdMap: [String: String] = [:]
    private var groupLabelMap: [String: String] = [:]

    private static let identifyingWaypointExtensionKeys: Set<String> = [
        GPXExtensionKey.address.rawValue,
        GPXExtensionKey.facebookPlaceId.rawValue,
        GPXExtensionKey.mapboxPlaceId.rawValue,
        GPXExtensionKey.foursquareVenueId.rawValue,
        GPXExtensionKey.googlePlacesId.rawValue,
        GPXExtensionKey.yelpId.rawValue,
        GPXExtensionKey.applePlaceId.rawValue,
        GPXExtensionKey.osmNodeId.rawValue,
        GPXExtensionKey.herePlaceId.rawValue,
        GPXExtensionKey.gaodePlaceId.rawValue,
        GPXExtensionKey.debug.rawValue
    ]

    init(shiftVector: CoordinateShiftVector) {
        self.shiftVector = shiftVector
    }

    convenience init(latitudes: [Double]) {
        self.init(shiftVector: CoordinateShiftVector.randomGlobal(forLatitudes: latitudes))
    }

    // MARK: - GPX Anonymization

    func anonymizeGPX(
        waypoints: [GPXWaypoint],
        tracks: [GPXTrack],
        rootGroups: [String: GPXGroupDefinition]
    ) -> (waypoints: [GPXWaypoint], tracks: [GPXTrack], rootGroups: [String: GPXGroupDefinition]) {
        var anonGroups: [String: GPXGroupDefinition] = [:]
        for (groupId, meta) in rootGroups {
            let anonName = anonymousGroupName(for: groupId)
            anonGroups[groupId] = GPXGroupDefinition(id: groupId, name: anonName, icon: meta.icon)
        }

        let anonWaypoints = waypoints.map { original -> GPXWaypoint in
            let wp = GPXUtils.deepCopyPoint(original)
            if let lat = wp.latitude, let lon = wp.longitude {
                let shifted = shiftVector.apply(latitude: lat, longitude: lon)
                wp.latitude = shifted.latitude
                wp.longitude = shifted.longitude
            }

            let rawPlaceId = wp.extensions?[GPXExtensionKey.placeId.rawValue].text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let rawName = wp.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let isUnknown = rawName.isEmpty && (rawPlaceId.isEmpty || rawPlaceId == "-1")

            if isUnknown {
                wp.name = "Unknown Place"
            } else {
                let identityKey = (!rawPlaceId.isEmpty && rawPlaceId != "-1") ? "id:\(rawPlaceId)" : "name:\(rawName.lowercased())"
                wp.name = anonymousPlaceLabel(for: identityKey)
            }

            wp.comment = nil
            wp.desc = nil
            wp.links = []

            // Strip identifying extensions, anonymize PlaceId & GroupName, and force UTC (TimezoneOffset = 0)
            let existingGroupId = GPXUtils.groupInfo(for: wp)?.id
            stripSensitiveExtensions(from: wp)

            var updates: [String: String] = [
                GPXExtensionKey.timezoneOffset.rawValue: "0"
            ]
            if !rawPlaceId.isEmpty && rawPlaceId != "-1" {
                updates[GPXExtensionKey.placeId.rawValue] = anonymousPlaceId(for: rawPlaceId)
            } else if rawPlaceId == "-1" {
                updates[GPXExtensionKey.placeId.rawValue] = "-1"
            }
            GPXUtils.updateExtension(for: wp, with: updates)

            if let groupId = existingGroupId {
                let anonGroupName = anonymousGroupName(for: groupId)
                GPXUtils.setGroup(id: groupId, name: anonGroupName, for: wp)
                if anonGroups[groupId] == nil {
                    anonGroups[groupId] = GPXGroupDefinition(id: groupId, name: anonGroupName, icon: nil)
                }
            }

            return wp
        }

        let anonTracks = tracks.map { original -> GPXTrack in
            let trk = GPXUtils.deepCopyTrack(original)
            trk.name = nil
            trk.comment = nil
            trk.desc = nil
            trk.links = []

            let existingGroupId = GPXUtils.groupInfo(for: trk)?.id
            if let groupId = existingGroupId {
                let anonGroupName = anonymousGroupName(for: groupId)
                GPXUtils.setGroup(id: groupId, name: anonGroupName, for: trk)
                if anonGroups[groupId] == nil {
                    anonGroups[groupId] = GPXGroupDefinition(id: groupId, name: anonGroupName, icon: nil)
                }
            }

            for seg in trk.segments {
                for pt in seg.points {
                    if let lat = pt.latitude, let lon = pt.longitude {
                        let shifted = shiftVector.apply(latitude: lat, longitude: lon)
                        pt.latitude = shifted.latitude
                        pt.longitude = shifted.longitude
                    }
                    pt.name = nil
                    pt.comment = nil
                    pt.desc = nil
                    stripSensitiveExtensions(from: pt)
                    GPXUtils.updateExtension(for: pt, with: [
                        GPXExtensionKey.timezoneOffset.rawValue: "0"
                    ])
                }
            }

            return trk
        }

        return (anonWaypoints, anonTracks, anonGroups)
    }

    // MARK: - Places Anonymization

    static func anonymizePlaces(
        _ places: [Place],
        shiftVector: CoordinateShiftVector? = nil
    ) -> (places: [Place], vector: CoordinateShiftVector) {
        var allLats: [Double] = []
        for p in places {
            allLats.append(p.center.latitude)
            if let poly = p.perimeterPolygonPoints {
                allLats.append(contentsOf: poly.map(\.latitude))
            }
        }

        let vector = shiftVector ?? CoordinateShiftVector.randomGlobal(forLatitudes: allLats)

        let anonymized = places.enumerated().map { index, place -> Place in
            let shiftedCenter = vector.apply(latitude: place.center.latitude, longitude: place.center.longitude)
            let shiftedPolygon = place.perimeterPolygonPoints?.map { pt -> Center in
                let shifted = vector.apply(latitude: pt.latitude, longitude: pt.longitude)
                return Center(latitude: shifted.latitude, longitude: shifted.longitude)
            }

            return Place(
                placeId: UUID().uuidString,
                name: "Place \(index + 1)",
                center: Center(latitude: shiftedCenter.latitude, longitude: shiftedCenter.longitude),
                radius: place.radius,
                streetAddress: nil,
                secondsFromGMT: 0,
                lastSaved: place.lastSaved,
                facebookPlaceId: nil,
                mapboxPlaceId: nil,
                mapboxCategoryId: place.mapboxCategoryId,
                foursquareVenueId: nil,
                foursquareCategoryId: place.foursquareCategoryId,
                googlePlacesId: nil,
                googlePlacesCategoryId: place.googlePlacesCategoryId,
                yelpId: nil,
                yelpCategoryId: place.yelpCategoryId,
                applePlaceId: nil,
                appleCategoryId: place.appleCategoryId,
                osmNodeId: nil,
                osmCategoryId: place.osmCategoryId,
                herePlaceId: nil,
                hereCategoryId: place.hereCategoryId,
                gaodePlaceId: nil,
                gaodeCategoryId: place.gaodeCategoryId,
                previousIds: nil,
                lastVisited: place.lastVisited,
                isFavorite: place.isFavorite,
                customIcon: place.customIcon,
                elevation: place.elevation,
                perimeterPolygonPoints: shiftedPolygon,
                isActive: place.isActive
            )
        }

        return (anonymized, vector)
    }

    /// Encodes places in the exact snake_case JSON format expected by `PlaceManager` and `ImportPlacesView`.
    static func encodePlacesJSON(_ places: [Place]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(places)
    }

    // MARK: - Helpers

    private func anonymousPlaceLabel(for key: String) -> String {
        if let existing = placeLabelMap[key] {
            return existing
        }
        let nextLabel = "Place \(placeLabelMap.count + 1)"
        placeLabelMap[key] = nextLabel
        return nextLabel
    }

    private func anonymousPlaceId(for rawId: String) -> String {
        if let existing = placeIdMap[rawId] {
            return existing
        }
        let nextId = "anon-place-\(placeIdMap.count + 1)"
        placeIdMap[rawId] = nextId
        return nextId
    }

    private func anonymousGroupName(for groupId: String) -> String {
        if let existing = groupLabelMap[groupId] {
            return existing
        }
        let nextName = "Group \(groupLabelMap.count + 1)"
        groupLabelMap[groupId] = nextName
        return nextName
    }

    private func stripSensitiveExtensions(from point: GPXWaypoint) {
        guard let extensions = point.extensions else { return }
        extensions.children.removeAll { child in
            Self.identifyingWaypointExtensionKeys.contains(child.name)
        }
        if extensions.children.isEmpty {
            point.extensions = nil
        }
    }
}
