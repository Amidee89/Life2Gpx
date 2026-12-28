//
//  PlaceConflictDetector.swift
//  Life2Gpx
//
//  Detects duplicate places and geometric radius/polygon collisions,
//  and builds safely merged places and visit-to-place drafts.
//

import Foundation
import CoreLocation
import CoreGPX

enum AreaCollisionKind: String, Equatable, Hashable, Sendable {
    case circleOverlap
    case polygonOverlap
    case polygonCircleOverlap

    var label: String {
        switch self {
        case .circleOverlap: return "Radius Overlap"
        case .polygonOverlap: return "Polygon Overlap"
        case .polygonCircleOverlap: return "Area Overlap"
        }
    }
}

enum PlaceConflictReason: Equatable, Hashable, Sendable {
    case duplicatePlaceId
    case sharedProviderId(provider: String, id: String)
    case duplicateNameNearby(distanceMeters: Double)
    case similarNameNearby(distanceMeters: Double)
    case areaCollision(distanceMeters: Double, kind: AreaCollisionKind)

    var isDuplicateSignal: Bool {
        switch self {
        case .duplicatePlaceId, .sharedProviderId, .duplicateNameNearby, .similarNameNearby:
            return true
        case .areaCollision:
            return false
        }
    }

    var isOverlapSignal: Bool {
        if case .areaCollision = self { return true }
        return false
    }

    var priorityRank: Int {
        switch self {
        case .duplicatePlaceId: return 0
        case .sharedProviderId: return 1
        case .duplicateNameNearby: return 2
        case .similarNameNearby: return 3
        case .areaCollision: return 4
        }
    }

    var shortBadgeText: String {
        switch self {
        case .duplicatePlaceId:
            return "Duplicate ID"
        case .sharedProviderId(let provider, _):
            return "Shared \(provider) ID"
        case .duplicateNameNearby:
            return "Same Name"
        case .similarNameNearby:
            return "Similar Name"
        case .areaCollision(_, let kind):
            return kind.label
        }
    }
}

enum PlaceConflictCategory: String, CaseIterable, Identifiable {
    case all = "All"
    case duplicates = "Duplicates"
    case overlaps = "Overlaps"

    var id: String { rawValue }
}

struct PlaceConflict: Identifiable, Equatable {
    let id: String
    let pairKey: String
    let placeA: Place
    let placeB: Place
    let reasons: [PlaceConflictReason]
    let distanceMeters: Double
    let isIgnored: Bool

    var isDuplicate: Bool {
        reasons.contains(where: \.isDuplicateSignal)
    }

    var isOverlap: Bool {
        reasons.contains(where: \.isOverlapSignal)
    }

    var highestPriorityRank: Int {
        reasons.map(\.priorityRank).min() ?? 99
    }

    var primaryReason: PlaceConflictReason {
        reasons.min(by: { $0.priorityRank < $1.priorityRank })
            ?? .areaCollision(distanceMeters: distanceMeters, kind: .circleOverlap)
    }

    func matches(category: PlaceConflictCategory) -> Bool {
        switch category {
        case .all: return true
        case .duplicates: return isDuplicate
        case .overlaps: return isOverlap
        }
    }

    static func canonicalPairKey(_ id1: String, _ id2: String) -> String {
        id1 <= id2 ? "\(id1)|\(id2)" : "\(id2)|\(id1)"
    }
}

enum PlaceMergeGeometryStrategy: String, CaseIterable, Identifiable {
    case keepPrimary = "Keep Primary Area"
    case expandToCoverBoth = "Expand Radius to Cover Both"

    var id: String { rawValue }
}

struct PlaceConflictDetector {
    /// Maximum distance (meters) used when checking exact normalized name duplicates
    /// even when their radii are tiny (e.g. two 8m Arc places 48m apart).
    static let defaultNameDuplicateDistanceMeters: Double = 150.0

    /// Maximum distance (meters) used when checking word-boundary name containment
    /// (e.g., "Spontini" vs "Pizzeria Spontini").
    static let defaultSimilarNameDistanceMeters: Double = 30.0

    // MARK: - Detection

    static func detectConflicts(
        in places: [Place],
        ignoredPairKeys: Set<String> = [],
        includeInactiveOverlaps: Bool = false
    ) -> [PlaceConflict] {
        let count = places.count
        guard count >= 2 else { return [] }

        struct IndexedPlace {
            let index: Int
            let place: Place
            let isActive: Bool
            let normalizedName: String
            let tokens: [String]
            let compactLength: Int
            let polygon: [(lat: Double, lon: Double)]?
            let effectiveRadius: Double
            let minLat: Double
            let maxLat: Double
            let minLon: Double
            let maxLon: Double
            let previousIdSet: Set<String>
            let providerIds: [(provider: String, id: String)]
        }

        let indexed: [IndexedPlace] = places.enumerated().map { idx, place in
            let normName = normalizedPlaceName(place.name)
            let tokens = normName.isEmpty ? [] : normName.split(separator: " ").map(String.init)
            let compactLen = normName.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.count
            let poly = validPolygon(for: place)

            let effRadius: Double
            if let poly {
                let maxVertexDist = poly.reduce(0.0) { acc, pt in
                    let d = place.centerCoordinate.distance(to: CLLocationCoordinate2D(latitude: pt.lat, longitude: pt.lon))
                    return max(acc, d)
                }
                effRadius = max(place.radius.isFinite ? max(0, place.radius) : 0, maxVertexDist)
            } else {
                effRadius = place.radius.isFinite ? max(0, place.radius) : 0
            }

            let radiusDegLat = effRadius / 111_320.0
            let cosLat = max(1e-6, abs(cos(place.center.latitude * .pi / 180.0)))
            let radiusDegLon = radiusDegLat / cosLat

            var minLat = place.center.latitude - radiusDegLat
            var maxLat = place.center.latitude + radiusDegLat
            var minLon = place.center.longitude - radiusDegLon
            var maxLon = place.center.longitude + radiusDegLon

            if let poly {
                for pt in poly {
                    minLat = min(minLat, pt.lat)
                    maxLat = max(maxLat, pt.lat)
                    minLon = min(minLon, pt.lon)
                    maxLon = max(maxLon, pt.lon)
                }
            }

            let prevIds = Set((place.previousIds ?? []).compactMap { raw -> String? in
                let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return trimmed.isEmpty ? nil : trimmed
            })

            return IndexedPlace(
                index: idx,
                place: place,
                isActive: place.isActive ?? true,
                normalizedName: normName,
                tokens: tokens,
                compactLength: compactLen,
                polygon: poly,
                effectiveRadius: effRadius,
                minLat: minLat,
                maxLat: maxLat,
                minLon: minLon,
                maxLon: maxLon,
                previousIdSet: prevIds,
                providerIds: externalProviderIds(for: place)
            )
        }

        struct IndexPair: Hashable {
            let low: Int
            let high: Int

            init(_ a: Int, _ b: Int) {
                if a < b {
                    self.low = a
                    self.high = b
                } else {
                    self.low = b
                    self.high = a
                }
            }
        }

        var reasonsByPair: [IndexPair: [PlaceConflictReason]] = [:]

        func addReason(_ reason: PlaceConflictReason, for a: Int, _ b: Int) {
            guard a != b else { return }
            let pair = IndexPair(a, b)
            var list = reasonsByPair[pair] ?? []
            if !list.contains(reason) {
                list.append(reason)
                reasonsByPair[pair] = list
            }
        }

        // 1. Exact duplicate placeId & cross-referenced previousIds (global, O(N))
        var indicesByPlaceId: [String: [Int]] = [:]
        for item in indexed {
            let pid = item.place.placeId.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !pid.isEmpty, pid != "-1" else { continue }
            indicesByPlaceId[pid, default: []].append(item.index)
        }
        for (_, group) in indicesByPlaceId where group.count > 1 {
            for i in 0..<group.count {
                for j in (i + 1)..<group.count {
                    addReason(.duplicatePlaceId, for: group[i], group[j])
                }
            }
        }
        for item in indexed {
            for prevId in item.previousIdSet {
                if let owners = indicesByPlaceId[prevId] {
                    for ownerIdx in owners where ownerIdx != item.index {
                        addReason(.duplicatePlaceId, for: item.index, ownerIdx)
                    }
                }
            }
        }

        // 2. Shared external provider IDs (global, O(N))
        struct ProviderKey: Hashable {
            let provider: String
            let id: String
        }
        var indicesByProvider: [ProviderKey: [Int]] = [:]
        for item in indexed {
            for (provider, id) in item.providerIds {
                let key = ProviderKey(provider: provider, id: id)
                indicesByProvider[key, default: []].append(item.index)
            }
        }
        for (key, group) in indicesByProvider where group.count > 1 {
            for i in 0..<group.count {
                for j in (i + 1)..<group.count {
                    addReason(.sharedProviderId(provider: key.provider, id: key.id), for: group[i], group[j])
                }
            }
        }

        // 3. Spatial sweep-line sorted by minLat for nearby name duplicates & area collisions
        let sortedByMinLat = indexed.sorted { $0.minLat < $1.minLat }
        let nameMarginDegLat = defaultNameDuplicateDistanceMeters / 111_320.0

        for i in 0..<sortedByMinLat.count {
            let a = sortedByMinLat[i]
            guard a.place.center.latitude.isFinite, a.place.center.longitude.isFinite else { continue }
            let sweepLatLimit = a.maxLat + nameMarginDegLat

            for j in (i + 1)..<sortedByMinLat.count {
                let b = sortedByMinLat[j]
                if b.minLat > sweepLatLimit {
                    break
                }
                guard b.place.center.latitude.isFinite, b.place.center.longitude.isFinite else { continue }

                // Fast longitude bounding pre-check (skip check near poles or antimeridian)
                let cosLat = max(1e-6, abs(cos(((a.place.center.latitude + b.place.center.latitude) * 0.5) * .pi / 180.0)))
                let nameMarginDegLon = (defaultNameDuplicateDistanceMeters / 111_320.0) / cosLat
                let lonOverlaps = !(b.minLon > a.maxLon + nameMarginDegLon || a.minLon > b.maxLon + nameMarginDegLon)
                let nearAntimeridian = abs(a.place.center.longitude) > 178.0 || abs(b.place.center.longitude) > 178.0
                if !lonOverlaps && !nearAntimeridian {
                    continue
                }

                let distance = a.place.centerCoordinate.distance(to: b.place.centerCoordinate)

                // 3a. Same normalized name nearby
                if !a.normalizedName.isEmpty && a.normalizedName == b.normalizedName {
                    let threshold = max(a.effectiveRadius + b.effectiveRadius, defaultNameDuplicateDistanceMeters)
                    if distance <= threshold {
                        addReason(.duplicateNameNearby(distanceMeters: distance), for: a.index, b.index)
                    }
                } else if !a.normalizedName.isEmpty && !b.normalizedName.isEmpty {
                    // 3b. Strong word-boundary name containment very close by
                    let similarThreshold = max(min(a.effectiveRadius, b.effectiveRadius), defaultSimilarNameDistanceMeters)
                    if distance <= similarThreshold &&
                        hasStrongNameContainment(
                            tokensA: a.tokens, compactLenA: a.compactLength,
                            tokensB: b.tokens, compactLenB: b.compactLength
                        ) {
                        addReason(.similarNameNearby(distanceMeters: distance), for: a.index, b.index)
                    }
                }

                // 3c. Geometric area collision (circle/circle, polygon/circle, polygon/polygon)
                if includeInactiveOverlaps || (a.isActive && b.isActive) {
                    let boxesOverlap = nearAntimeridian || (
                        a.minLat <= b.maxLat && b.minLat <= a.maxLat &&
                        a.minLon <= b.maxLon && b.minLon <= a.maxLon
                    )
                    if boxesOverlap, let collisionKind = detectAreaCollision(a.place, polyA: a.polygon, b.place, polyB: b.polygon, centerDistance: distance) {
                        addReason(.areaCollision(distanceMeters: distance, kind: collisionKind), for: a.index, b.index)
                    }
                }
            }
        }

        // Build final conflict list with deterministic ordering
        var conflicts: [PlaceConflict] = []
        conflicts.reserveCapacity(reasonsByPair.count)

        for (pair, reasons) in reasonsByPair {
            let p1 = places[pair.low]
            let p2 = places[pair.high]
            let orderedA: Place
            let orderedB: Place
            if p1.name.localizedCaseInsensitiveCompare(p2.name) == .orderedDescending {
                orderedA = p2
                orderedB = p1
            } else {
                orderedA = p1
                orderedB = p2
            }

            let dist = orderedA.centerCoordinate.distance(to: orderedB.centerCoordinate)
            let pairKey = PlaceConflict.canonicalPairKey(orderedA.placeId, orderedB.placeId)
            let uniqueId = orderedA.placeId == orderedB.placeId
                ? "\(pairKey)#\(pair.low)-\(pair.high)"
                : pairKey

            let sortedReasons = reasons.sorted { $0.priorityRank < $1.priorityRank }
            conflicts.append(
                PlaceConflict(
                    id: uniqueId,
                    pairKey: pairKey,
                    placeA: orderedA,
                    placeB: orderedB,
                    reasons: sortedReasons,
                    distanceMeters: dist,
                    isIgnored: ignoredPairKeys.contains(pairKey)
                )
            )
        }

        conflicts.sort { lhs, rhs in
            if lhs.highestPriorityRank != rhs.highestPriorityRank {
                return lhs.highestPriorityRank < rhs.highestPriorityRank
            }
            if abs(lhs.distanceMeters - rhs.distanceMeters) > 0.1 {
                return lhs.distanceMeters < rhs.distanceMeters
            }
            return lhs.placeA.name.localizedCaseInsensitiveCompare(rhs.placeA.name) == .orderedAscending
        }

        return conflicts
    }

    // MARK: - Geometric Overlap Math

    static func validPolygon(for place: Place) -> [(lat: Double, lon: Double)]? {
        guard let points = place.perimeterPolygonPoints, points.count >= 3 else { return nil }
        let coords = points.compactMap { pt -> (lat: Double, lon: Double)? in
            guard pt.latitude.isFinite, pt.longitude.isFinite else { return nil }
            return (pt.latitude, pt.longitude)
        }
        return coords.count >= 3 ? coords : nil
    }

    static func detectAreaCollision(
        _ placeA: Place,
        polyA: [(lat: Double, lon: Double)]? = nil,
        _ placeB: Place,
        polyB: [(lat: Double, lon: Double)]? = nil,
        centerDistance: Double? = nil
    ) -> AreaCollisionKind? {
        let resolvedPolyA = polyA ?? validPolygon(for: placeA)
        let resolvedPolyB = polyB ?? validPolygon(for: placeB)
        let dist = centerDistance ?? placeA.centerCoordinate.distance(to: placeB.centerCoordinate)

        switch (resolvedPolyA, resolvedPolyB) {
        case (nil, nil):
            let rA = max(0, placeA.radius)
            let rB = max(0, placeB.radius)
            guard rA > 0, rB > 0 else { return nil }
            return dist <= (rA + rB) ? .circleOverlap : nil

        case (let pA?, nil):
            let rB = max(0, placeB.radius)
            guard rB > 0 else { return nil }
            return circleIntersectsPolygon(
                circleCenter: placeB.centerCoordinate,
                radiusMeters: rB,
                polygon: pA
            ) ? .polygonCircleOverlap : nil

        case (nil, let pB?):
            let rA = max(0, placeA.radius)
            guard rA > 0 else { return nil }
            return circleIntersectsPolygon(
                circleCenter: placeA.centerCoordinate,
                radiusMeters: rA,
                polygon: pB
            ) ? .polygonCircleOverlap : nil

        case (let pA?, let pB?):
            return polygonsIntersectOrContain(pA, pB) ? .polygonOverlap : nil
        }
    }

    static func circleIntersectsPolygon(
        circleCenter: CLLocationCoordinate2D,
        radiusMeters: Double,
        polygon: [(lat: Double, lon: Double)]
    ) -> Bool {
        guard polygon.count >= 3, radiusMeters > 0 else { return false }

        let refLat = circleCenter.latitude
        let refLon = circleCenter.longitude
        let localPoly = polygon.map { projectToLocalMeters(lat: $0.lat, lon: $0.lon, refLat: refLat, refLon: refLon) }
        let origin = LocalPoint(x: 0, y: 0)

        if pointInLocalPolygon(origin, polygon: localPoly) {
            return true
        }

        let radiusSq = radiusMeters * radiusMeters
        for i in 0..<localPoly.count {
            let p1 = localPoly[i]
            let p2 = localPoly[(i + 1) % localPoly.count]
            if squaredDistancePointToSegment(point: origin, segA: p1, segB: p2) <= radiusSq {
                return true
            }
        }
        return false
    }

    static func polygonsIntersectOrContain(
        _ polyA: [(lat: Double, lon: Double)],
        _ polyB: [(lat: Double, lon: Double)]
    ) -> Bool {
        guard polyA.count >= 3, polyB.count >= 3 else { return false }

        let refLat = (polyA[0].lat + polyB[0].lat) * 0.5
        let refLon = (polyA[0].lon + polyB[0].lon) * 0.5
        let localA = polyA.map { projectToLocalMeters(lat: $0.lat, lon: $0.lon, refLat: refLat, refLon: refLon) }
        let localB = polyB.map { projectToLocalMeters(lat: $0.lat, lon: $0.lon, refLat: refLat, refLon: refLon) }

        // Check containment in either direction
        if localA.contains(where: { pointInLocalPolygon($0, polygon: localB) }) {
            return true
        }
        if localB.contains(where: { pointInLocalPolygon($0, polygon: localA) }) {
            return true
        }

        // Check edge-edge intersections
        for i in 0..<localA.count {
            let a1 = localA[i]
            let a2 = localA[(i + 1) % localA.count]
            for j in 0..<localB.count {
                let b1 = localB[j]
                let b2 = localB[(j + 1) % localB.count]
                if segmentsIntersect(a1, a2, b1, b2) {
                    return true
                }
            }
        }
        return false
    }

    // MARK: - Merging

    /// Builds a merged `Place` preserving `primary`'s `placeId`, name, icon, and metadata,
    /// recording `secondary`'s `placeId` + `previousIds` in `previousIds` so existing GPX files
    /// referencing either place continue resolving cleanly, and filling missing provider/category IDs.
    static func mergedPlace(
        primary: Place,
        secondary: Place,
        geometryStrategy: PlaceMergeGeometryStrategy = .keepPrimary
    ) -> Place {
        func nonEmpty(_ first: String?, fallback: String?) -> String? {
            if let f = first?.trimmingCharacters(in: .whitespacesAndNewlines), !f.isEmpty {
                return f
            }
            if let s = fallback?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty {
                return s
            }
            return nil
        }

        // Merge previousIds preserving order, deduplicated, excluding primary.placeId and "-1"
        var mergedPrevIds: [String] = []
        var seenPrev = Set<String>([primary.placeId, "-1", ""])
        let candidatePrevIds: [String?] =
            (primary.previousIds ?? []) +
            [secondary.placeId] +
            (secondary.previousIds ?? [])

        for raw in candidatePrevIds {
            guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !seenPrev.contains(trimmed) else { continue }
            seenPrev.insert(trimmed)
            mergedPrevIds.append(trimmed)
        }

        let mergedRadius: Double
        let mergedPolygon = primary.perimeterPolygonPoints
        if geometryStrategy == .expandToCoverBoth, validPolygon(for: primary) == nil {
            let distance = primary.centerCoordinate.distance(to: secondary.centerCoordinate)
            let secondaryExtent: Double
            if let secPoly = validPolygon(for: secondary) {
                secondaryExtent = secPoly.reduce(distance) { acc, pt in
                    max(acc, primary.centerCoordinate.distance(to: CLLocationCoordinate2D(latitude: pt.lat, longitude: pt.lon)))
                }
            } else {
                secondaryExtent = distance + max(0, secondary.radius)
            }
            mergedRadius = max(primary.radius, ceil(secondaryExtent))
        } else {
            mergedRadius = primary.radius
        }

        let mergedLastVisited: Date?
        switch (primary.lastVisited, secondary.lastVisited) {
        case (let d1?, let d2?): mergedLastVisited = max(d1, d2)
        case (let d1?, nil): mergedLastVisited = d1
        case (nil, let d2?): mergedLastVisited = d2
        case (nil, nil): mergedLastVisited = nil
        }

        let mergedFavorite: Bool? = (primary.isFavorite == true || secondary.isFavorite == true) ? true : nil

        return Place(
            placeId: primary.placeId,
            name: primary.name,
            center: primary.center,
            radius: mergedRadius,
            streetAddress: nonEmpty(primary.streetAddress, fallback: secondary.streetAddress),
            secondsFromGMT: primary.secondsFromGMT ?? secondary.secondsFromGMT,
            lastSaved: ISO8601DateFormatter().string(from: Date()),
            facebookPlaceId: nonEmpty(primary.facebookPlaceId, fallback: secondary.facebookPlaceId),
            mapboxPlaceId: nonEmpty(primary.mapboxPlaceId, fallback: secondary.mapboxPlaceId),
            mapboxCategoryId: nonEmpty(primary.mapboxCategoryId, fallback: secondary.mapboxCategoryId),
            foursquareVenueId: nonEmpty(primary.foursquareVenueId, fallback: secondary.foursquareVenueId),
            foursquareCategoryId: nonEmpty(primary.foursquareCategoryId, fallback: secondary.foursquareCategoryId),
            googlePlacesId: nonEmpty(primary.googlePlacesId, fallback: secondary.googlePlacesId),
            googlePlacesCategoryId: nonEmpty(primary.googlePlacesCategoryId, fallback: secondary.googlePlacesCategoryId),
            yelpId: nonEmpty(primary.yelpId, fallback: secondary.yelpId),
            yelpCategoryId: nonEmpty(primary.yelpCategoryId, fallback: secondary.yelpCategoryId),
            applePlaceId: nonEmpty(primary.applePlaceId, fallback: secondary.applePlaceId),
            appleCategoryId: nonEmpty(primary.appleCategoryId, fallback: secondary.appleCategoryId),
            osmNodeId: nonEmpty(primary.osmNodeId, fallback: secondary.osmNodeId),
            osmCategoryId: nonEmpty(primary.osmCategoryId, fallback: secondary.osmCategoryId),
            herePlaceId: nonEmpty(primary.herePlaceId, fallback: secondary.herePlaceId),
            hereCategoryId: nonEmpty(primary.hereCategoryId, fallback: secondary.hereCategoryId),
            gaodePlaceId: nonEmpty(primary.gaodePlaceId, fallback: secondary.gaodePlaceId),
            gaodeCategoryId: nonEmpty(primary.gaodeCategoryId, fallback: secondary.gaodeCategoryId),
            previousIds: mergedPrevIds.isEmpty ? nil : mergedPrevIds,
            lastVisited: mergedLastVisited,
            isFavorite: mergedFavorite,
            customIcon: nonEmpty(primary.customIcon, fallback: secondary.customIcon),
            elevation: primary.elevation ?? secondary.elevation,
            perimeterPolygonPoints: mergedPolygon,
            isActive: primary.isActive ?? secondary.isActive ?? true
        )
    }

    // MARK: - Normalization & Provider Helpers

    static func normalizedPlaceName(_ name: String) -> String {
        let lower: String
        if name.utf8.allSatisfy({ $0 < 128 }) {
            lower = name.lowercased()
        } else {
            let latin = name.applyingTransform(.toLatin, reverse: false) ?? name
            let stripped = latin.applyingTransform(.stripDiacritics, reverse: false) ?? latin
            lower = stripped.lowercased()
        }
        let cleaned = String(lower.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " })
        return cleaned
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }

    static func externalProviderIds(for place: Place) -> [(provider: String, id: String)] {
        let pairs: [(String, String?)] = [
            ("Google", place.googlePlacesId),
            ("Foursquare", place.foursquareVenueId),
            ("Apple", place.applePlaceId),
            ("OSM", place.osmNodeId),
            ("Mapbox", place.mapboxPlaceId),
            ("Yelp", place.yelpId),
            ("HERE", place.herePlaceId),
            ("Gaode", place.gaodePlaceId),
            ("Facebook", place.facebookPlaceId)
        ]
        return pairs.compactMap { provider, raw in
            guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
                return nil
            }
            return (provider, trimmed)
        }
    }

    private static func hasStrongNameContainment(
        tokensA: [String],
        compactLenA: Int,
        tokensB: [String],
        compactLenB: Int
    ) -> Bool {
        let (shorter, shorterLen, longer) = compactLenA <= compactLenB
            ? (tokensA, compactLenA, tokensB)
            : (tokensB, compactLenB, tokensA)

        guard shorterLen >= 5, !shorter.isEmpty, shorter.count < longer.count else {
            return false
        }

        // Check if `shorter` occurs as a contiguous token slice inside `longer`
        let maxStart = longer.count - shorter.count
        for start in 0...maxStart {
            if Array(longer[start..<(start + shorter.count)]) == shorter {
                return true
            }
        }
        return false
    }

    // MARK: - 2D Local Plane Geometry Primitives

    private struct LocalPoint {
        let x: Double
        let y: Double
    }

    private static func projectToLocalMeters(
        lat: Double,
        lon: Double,
        refLat: Double,
        refLon: Double
    ) -> LocalPoint {
        var dLon = lon - refLon
        if dLon > 180.0 { dLon -= 360.0 }
        else if dLon < -180.0 { dLon += 360.0 }
        let cosLat = max(1e-6, cos(refLat * .pi / 180.0))
        return LocalPoint(
            x: dLon * 111_320.0 * cosLat,
            y: (lat - refLat) * 111_320.0
        )
    }

    private static func pointInLocalPolygon(_ pt: LocalPoint, polygon: [LocalPoint]) -> Bool {
        var inside = false
        var j = polygon.count - 1
        for i in 0..<polygon.count {
            let pi = polygon[i]
            let pj = polygon[j]
            if (pi.y > pt.y) != (pj.y > pt.y) {
                let intersectX = (pj.x - pi.x) * (pt.y - pi.y) / (pj.y - pi.y) + pi.x
                if pt.x < intersectX {
                    inside.toggle()
                }
            }
            j = i
        }
        return inside
    }

    private static func squaredDistancePointToSegment(
        point p: LocalPoint,
        segA a: LocalPoint,
        segB b: LocalPoint
    ) -> Double {
        let dx = b.x - a.x
        let dy = b.y - a.y
        let lenSq = dx * dx + dy * dy
        if lenSq <= 1e-12 {
            let px = p.x - a.x
            let py = p.y - a.y
            return px * px + py * py
        }
        let t = max(0.0, min(1.0, ((p.x - a.x) * dx + (p.y - a.y) * dy) / lenSq))
        let projX = a.x + t * dx
        let projY = a.y + t * dy
        let rx = p.x - projX
        let ry = p.y - projY
        return rx * rx + ry * ry
    }

    private static func segmentsIntersect(
        _ a1: LocalPoint,
        _ a2: LocalPoint,
        _ b1: LocalPoint,
        _ b2: LocalPoint
    ) -> Bool {
        func cross(_ o: LocalPoint, _ p: LocalPoint, _ q: LocalPoint) -> Double {
            (p.x - o.x) * (q.y - o.y) - (p.y - o.y) * (q.x - o.x)
        }
        func onSegment(_ p: LocalPoint, _ q: LocalPoint, _ r: LocalPoint) -> Bool {
            q.x <= max(p.x, r.x) + 1e-9 && q.x >= min(p.x, r.x) - 1e-9 &&
            q.y <= max(p.y, r.y) + 1e-9 && q.y >= min(p.y, r.y) - 1e-9
        }

        let d1 = cross(a1, a2, b1)
        let d2 = cross(a1, a2, b2)
        let d3 = cross(b1, b2, a1)
        let d4 = cross(b1, b2, a2)

        if ((d1 > 0 && d2 < 0) || (d1 < 0 && d2 > 0)) &&
           ((d3 > 0 && d4 < 0) || (d3 < 0 && d4 > 0)) {
            return true
        }
        let eps = 1e-9
        if abs(d1) <= eps && onSegment(a1, b1, a2) { return true }
        if abs(d2) <= eps && onSegment(a1, b2, a2) { return true }
        if abs(d3) <= eps && onSegment(b1, a1, b2) { return true }
        if abs(d4) <= eps && onSegment(b1, a2, b2) { return true }
        return false
    }
}

// MARK: - Visit-to-Place Draft Builder

struct PlaceDraftBuilder {
    /// Builds a pre-filled `Place` from a GPX visit's data so users can promote a one-time visit
    /// (`PlaceId == "-1"`), an unlinked/missing `PlaceId` visit, or an unnamed visit into a saved Place.
    static func makePlaceFromVisit(
        name: String?,
        coordinate: CLLocationCoordinate2D,
        elevation: Double?,
        symbol: String?,
        extensions: [String: String],
        defaultRadius: Double,
        fallbackSecondsFromGMT: Int = TimeZone.current.secondsFromGMT(),
        existingPlaceIds: Set<String> = []
    ) -> Place {
        func ext(_ key: GPXExtensionKey) -> String? {
            guard let value = extensions[key.rawValue]?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !value.isEmpty else {
                return nil
            }
            return value
        }

        let rawVisitPlaceId = ext(.placeId)
        let resolvedPlaceId: String
        if let rawVisitPlaceId,
           rawVisitPlaceId != "-1",
           !existingPlaceIds.contains(rawVisitPlaceId) {
            // Preserve the GPX visit's PlaceId when it doesn't exist in places.json yet so
            // other historical visits referencing the same PlaceId reconnect automatically.
            resolvedPlaceId = rawVisitPlaceId
        } else {
            resolvedPlaceId = UUID().uuidString
        }

        let trimmedName = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolvedName: String
        if trimmedName.isEmpty ||
            trimmedName.caseInsensitiveCompare("Unknown Place") == .orderedSame ||
            trimmedName.caseInsensitiveCompare("Unknown") == .orderedSame {
            resolvedName = ""
        } else {
            resolvedName = trimmedName
        }

        let trimmedSymbol = symbol?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedSymbol = (trimmedSymbol?.isEmpty == false) ? trimmedSymbol : nil

        let secondsFromGMT = ext(.timezoneOffset).flatMap(Int.init) ?? fallbackSecondsFromGMT

        return Place(
            placeId: resolvedPlaceId,
            name: resolvedName,
            center: Center(latitude: coordinate.latitude, longitude: coordinate.longitude),
            radius: max(1.0, defaultRadius),
            streetAddress: ext(.address),
            secondsFromGMT: secondsFromGMT,
            facebookPlaceId: ext(.facebookPlaceId),
            mapboxPlaceId: ext(.mapboxPlaceId),
            mapboxCategoryId: ext(.mapboxCategoryId),
            foursquareVenueId: ext(.foursquareVenueId),
            foursquareCategoryId: ext(.foursquareCategoryId),
            googlePlacesId: ext(.googlePlacesId),
            googlePlacesCategoryId: ext(.googlePlacesCategoryId),
            yelpId: ext(.yelpId),
            yelpCategoryId: ext(.yelpCategoryId),
            applePlaceId: ext(.applePlaceId),
            appleCategoryId: ext(.appleCategoryId),
            osmNodeId: ext(.osmNodeId),
            osmCategoryId: ext(.osmCategoryId),
            herePlaceId: ext(.herePlaceId),
            hereCategoryId: ext(.hereCategoryId),
            gaodePlaceId: ext(.gaodePlaceId),
            gaodeCategoryId: ext(.gaodeCategoryId),
            customIcon: resolvedSymbol,
            elevation: elevation
        )
    }
}
