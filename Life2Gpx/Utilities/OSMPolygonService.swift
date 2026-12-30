//
//  OSMPolygonService.swift
//  Life2Gpx
//
//  Keyless OpenStreetMap (Overpass API) polygon outline fetcher and parser
//  for selecting nearby parks, buildings, campuses, malls, and natural areas
//  as Place perimeter polygons on top of Apple Maps.
//

import Foundation
import CoreLocation
import MapKit

struct OSMPolygonCandidate: Identifiable, Equatable {
    let id: String
    let name: String?
    let categoryLabel: String
    let rawTag: String
    let symbolName: String
    let coordinates: [CLLocationCoordinate2D]
    let approxAreaSquareMeters: Double
    let center: CLLocationCoordinate2D
    let containsQueryCenter: Bool

    var displayTitle: String {
        if let name, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return name
        }
        return categoryLabel
    }

    var displaySubtitle: String {
        let areaText = Self.formatArea(approxAreaSquareMeters)
        if let name, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "\(categoryLabel) · \(areaText)"
        }
        return areaText
    }

    func simplifiedCoordinates(maxPoints: Int) -> [CLLocationCoordinate2D] {
        guard coordinates.count > maxPoints else { return coordinates }
        return CoordinateConverter.simplifyPolygon(points: coordinates, maxPoints: maxPoints)
    }

    static func formatArea(_ squareMeters: Double) -> String {
        if squareMeters < 10_000 {
            return "\(Int(round(squareMeters))) m²"
        } else if squareMeters < 1_000_000 {
            return String(format: "%.1f ha", squareMeters / 10_000.0)
        } else {
            return String(format: "%.2f km²", squareMeters / 1_000_000.0)
        }
    }

    static func == (lhs: OSMPolygonCandidate, rhs: OSMPolygonCandidate) -> Bool {
        lhs.id == rhs.id &&
        lhs.name == rhs.name &&
        lhs.rawTag == rhs.rawTag &&
        lhs.coordinates.count == rhs.coordinates.count
    }
}

enum OSMPolygonError: Error, LocalizedError {
    case invalidResponse
    case serverBusy(Int)
    case httpError(Int)
    case noOutlinesFound

    var errorDescription: String? {
        switch self {
        case .invalidResponse:
            return "Could not read outline data from OpenStreetMap."
        case .serverBusy(let code):
            return "OpenStreetMap Overpass server is busy (HTTP \(code)). Try again in a few seconds."
        case .httpError(let code):
            return "OpenStreetMap request failed (HTTP \(code))."
        case .noOutlinesFound:
            return "No building, park, or area outlines found here. Try zooming in or panning nearby."
        }
    }
}

enum OSMPolygonService {
    private static let overpassEndpoints: [URL] = [
        URL(string: "https://overpass-api.de/api/interpreter")!,
        URL(string: "https://overpass.kumi.systems/api/interpreter")!
    ]

    private static let areaKeyPattern = "^(building|leisure|landuse|natural|amenity|shop|tourism|aeroway|sport)$"
    private static let minAreaSquareMeters: Double = 15.0
    private static let maxAreaSquareMeters: Double = 50_000_000.0 // 50 km² cap to skip city/region polygons
    private static let maxReturnedCandidates: Int = 40

    /// Fetches nearby and enclosing closed OSM area outlines around the current map viewport (WGS-84).
    static func fetchOutlines(
        centerWGS84: CLLocationCoordinate2D,
        latSpanDegrees: Double,
        lonSpanDegrees: Double
    ) async throws -> [OSMPolygonCandidate] {
        let query = buildOverpassQuery(
            centerWGS84: centerWGS84,
            latSpanDegrees: latSpanDegrees,
            lonSpanDegrees: lonSpanDegrees
        )

        var lastError: Error = OSMPolygonError.invalidResponse

        for endpoint in overpassEndpoints {
            try Task.checkCancellation()

            var request = URLRequest(url: endpoint)
            request.httpMethod = "POST"
            request.timeoutInterval = 14
            request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
            request.setValue("Life2Gpx/1.0 (iOS)", forHTTPHeaderField: "User-Agent")

            var bodyComponents = URLComponents()
            bodyComponents.queryItems = [URLQueryItem(name: "data", value: query)]
            request.httpBody = bodyComponents.percentEncodedQuery?.data(using: .utf8)

            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                try Task.checkCancellation()

                guard let http = response as? HTTPURLResponse else {
                    lastError = OSMPolygonError.invalidResponse
                    continue
                }

                if (200...299).contains(http.statusCode) {
                    let candidates = try parseOverpassResponse(data: data, queryCenter: centerWGS84)
                    if candidates.isEmpty {
                        throw OSMPolygonError.noOutlinesFound
                    }
                    return candidates
                } else if http.statusCode == 429 || (500...599).contains(http.statusCode) {
                    lastError = OSMPolygonError.serverBusy(http.statusCode)
                    continue // try mirror fallback
                } else {
                    throw OSMPolygonError.httpError(http.statusCode)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as OSMPolygonError {
                if case .noOutlinesFound = error { throw error }
                if case .httpError = error { throw error }
                lastError = error
            } catch {
                lastError = error
            }
        }

        throw lastError
    }

    // MARK: - Query Builder

    static func buildOverpassQuery(
        centerWGS84: CLLocationCoordinate2D,
        latSpanDegrees: Double,
        lonSpanDegrees: Double
    ) -> String {
        // Clamp bbox half-span to [100m, 600m] so queries stay fast & lightweight even when zoomed far out,
        // while `is_in` still captures huge enclosing parks/campuses/airports at any zoom level.
        let minHalfLat = 100.0 / 111_320.0
        let maxHalfLat = 600.0 / 111_320.0
        let cosLat = max(0.05, abs(cos(centerWGS84.latitude * .pi / 180.0)))
        let minHalfLon = minHalfLat / cosLat
        let maxHalfLon = maxHalfLat / cosLat

        let halfLat = min(max(latSpanDegrees * 0.45, minHalfLat), maxHalfLat)
        let halfLon = min(max(lonSpanDegrees * 0.45, minHalfLon), maxHalfLon)

        let south = max(-89.9, centerWGS84.latitude - halfLat)
        let north = min(89.9, centerWGS84.latitude + halfLat)
        let west = max(-180.0, centerWGS84.longitude - halfLon)
        let east = min(180.0, centerWGS84.longitude + halfLon)

        let latStr = String(format: "%.6f", centerWGS84.latitude)
        let lonStr = String(format: "%.6f", centerWGS84.longitude)
        let bbox = String(format: "%.6f,%.6f,%.6f,%.6f", south, west, north, east)

        return """
        [out:json][timeout:10];
        is_in(\(latStr),\(lonStr))->.enclosing;
        (
          way(pivot.enclosing)[~"\(areaKeyPattern)"~"."];
          relation(pivot.enclosing)["type"="multipolygon"][~"\(areaKeyPattern)"~"."];
          way(\(bbox))[~"\(areaKeyPattern)"~"."];
          relation(\(bbox))["type"="multipolygon"][~"\(areaKeyPattern)"~"."];
        );
        out geom qt 60;
        """
    }

    // MARK: - JSON Parsing & Ring Stitching

    static func parseOverpassResponse(
        data: Data,
        queryCenter: CLLocationCoordinate2D
    ) throws -> [OSMPolygonCandidate] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let elements = root["elements"] as? [[String: Any]] else {
            throw OSMPolygonError.invalidResponse
        }

        var candidates: [OSMPolygonCandidate] = []
        var seenIds = Set<String>()

        for element in elements {
            guard let type = element["type"] as? String,
                  let numericId = element["id"] as? Int,
                  let tags = element["tags"] as? [String: String] else {
                continue
            }

            guard let (categoryLabel, rawTag, symbolName) = classifyAreaTags(tags) else {
                continue
            }

            let name = bestDisplayName(from: tags)
            let rings: [[CLLocationCoordinate2D]]

            if type == "way" {
                guard let geometry = element["geometry"] as? [[String: Any]],
                      let ring = extractClosedRing(from: geometry) else {
                    continue
                }
                rings = [ring]
            } else if type == "relation" {
                guard let members = element["members"] as? [[String: Any]] else {
                    continue
                }
                let outerWays: [[CLLocationCoordinate2D]] = members.compactMap { member in
                    let role = member["role"] as? String ?? ""
                    guard role == "outer" || role.isEmpty,
                          let geom = member["geometry"] as? [[String: Any]] else {
                        return nil
                    }
                    let coords = extractCoordinates(from: geom)
                    return coords.count >= 2 ? coords : nil
                }
                rings = stitchOuterRings(outerWays)
            } else {
                continue
            }

            for (ringIdx, ring) in rings.enumerated() {
                guard ring.count >= 3 else { continue }
                let area = approximateAreaSquareMeters(of: ring)
                guard area >= minAreaSquareMeters, area <= maxAreaSquareMeters else { continue }

                let candidateId = rings.count == 1 ? "\(type)/\(numericId)" : "\(type)/\(numericId)#\(ringIdx)"
                guard !seenIds.contains(candidateId) else { continue }
                seenIds.insert(candidateId)

                let center = polygonCenter(of: ring)
                let tuplePoly = ring.map { ($0.latitude, $0.longitude) }
                let containsCenter = CoordinateConverter.pointInPolygon(
                    lat: queryCenter.latitude,
                    lng: queryCenter.longitude,
                    polygon: tuplePoly
                )

                candidates.append(
                    OSMPolygonCandidate(
                        id: candidateId,
                        name: name,
                        categoryLabel: categoryLabel,
                        rawTag: rawTag,
                        symbolName: symbolName,
                        coordinates: ring,
                        approxAreaSquareMeters: area,
                        center: center,
                        containsQueryCenter: containsCenter
                    )
                )
            }
        }

        // Rank: enclosing polygons first (smallest area first, e.g., building -> campus -> park),
        // then nearby named features, then closest unnamed outlines.
        candidates.sort { lhs, rhs in
            if lhs.containsQueryCenter != rhs.containsQueryCenter {
                return lhs.containsQueryCenter
            }
            if lhs.containsQueryCenter && rhs.containsQueryCenter {
                return lhs.approxAreaSquareMeters < rhs.approxAreaSquareMeters
            }
            let lhsNamed = lhs.name != nil
            let rhsNamed = rhs.name != nil
            let distL = queryCenter.distance(to: lhs.center)
            let distR = queryCenter.distance(to: rhs.center)
            if lhsNamed != rhsNamed && abs(distL - distR) < 120.0 {
                return lhsNamed
            }
            return distL < distR
        }

        return Array(candidates.prefix(maxReturnedCandidates))
    }

    /// Stitches OSM multipolygon `outer` way segments (which may arrive in arbitrary order or reversed)
    /// into clean closed coordinate rings without repeating the start/end vertex.
    static func stitchOuterRings(_ ways: [[CLLocationCoordinate2D]]) -> [[CLLocationCoordinate2D]] {
        var remaining = ways.filter { $0.count >= 2 }
        var rings: [[CLLocationCoordinate2D]] = []

        while !remaining.isEmpty {
            var ring = remaining.removeFirst()

            // Already a closed single way
            if ring.count >= 4, let first = ring.first, let last = ring.last, coordinatesEqual(first, last) {
                ring.removeLast()
                if ring.count >= 3 {
                    rings.append(ring)
                }
                continue
            }

            var didExtend = true
            while didExtend, let start = ring.first, let end = ring.last, !coordinatesEqual(start, end) {
                didExtend = false
                for idx in remaining.indices {
                    let seg = remaining[idx]
                    guard let segFirst = seg.first, let segLast = seg.last else { continue }

                    if coordinatesEqual(segFirst, end) {
                        ring.append(contentsOf: seg.dropFirst())
                        remaining.remove(at: idx)
                        didExtend = true
                        break
                    } else if coordinatesEqual(segLast, end) {
                        ring.append(contentsOf: seg.dropLast().reversed())
                        remaining.remove(at: idx)
                        didExtend = true
                        break
                    } else if coordinatesEqual(segLast, start) {
                        ring = Array(seg.dropLast()) + ring
                        remaining.remove(at: idx)
                        didExtend = true
                        break
                    } else if coordinatesEqual(segFirst, start) {
                        ring = Array(seg.dropFirst().reversed()) + ring
                        remaining.remove(at: idx)
                        didExtend = true
                        break
                    }
                }
            }

            if ring.count >= 4, let first = ring.first, let last = ring.last, coordinatesEqual(first, last) {
                ring.removeLast()
                if ring.count >= 3 {
                    rings.append(ring)
                }
            }
        }

        return rings
    }

    // MARK: - Interactive Tap Selection

    /// Picks the best candidate polygon at `tappedWGS84`.
    /// Prefers the smallest containing polygon first; if the user taps again on the same overlapping spot,
    /// cycles through enclosing polygons (e.g., building -> mall -> park).
    static func selectCandidate(
        at tappedWGS84: CLLocationCoordinate2D,
        candidates: [OSMPolygonCandidate],
        currentlySelectedId: String?
    ) -> OSMPolygonCandidate? {
        guard !candidates.isEmpty else { return nil }

        let containing = candidates
            .filter { candidate in
                let poly = candidate.coordinates.map { ($0.latitude, $0.longitude) }
                return CoordinateConverter.pointInPolygon(
                    lat: tappedWGS84.latitude,
                    lng: tappedWGS84.longitude,
                    polygon: poly
                )
            }
            .sorted { $0.approxAreaSquareMeters < $1.approxAreaSquareMeters }

        if !containing.isEmpty {
            if let currentId = currentlySelectedId,
               let currentIdx = containing.firstIndex(where: { $0.id == currentId }),
               containing.count > 1 {
                return containing[(currentIdx + 1) % containing.count]
            }
            return containing.first
        }

        // Fallback: tap near a small polygon's center (within 25 m)
        let nearest = candidates
            .map { ($0, tappedWGS84.distance(to: $0.center)) }
            .filter { $0.1 <= 25.0 }
            .min(by: { $0.1 < $1.1 })
        return nearest?.0
    }

    // MARK: - Geometry & Tag Helpers

    private static func extractCoordinates(from geometry: [[String: Any]]) -> [CLLocationCoordinate2D] {
        geometry.compactMap { pt in
            guard let lat = pt["lat"] as? Double,
                  let lon = pt["lon"] as? Double,
                  lat.isFinite, lon.isFinite else {
                return nil
            }
            return CLLocationCoordinate2D(latitude: lat, longitude: lon)
        }
    }

    private static func extractClosedRing(from geometry: [[String: Any]]) -> [CLLocationCoordinate2D]? {
        var coords = extractCoordinates(from: geometry)
        guard coords.count >= 4,
              let first = coords.first,
              let last = coords.last,
              coordinatesEqual(first, last) else {
            return nil
        }
        coords.removeLast()
        return coords.count >= 3 ? coords : nil
    }

    private static func coordinatesEqual(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Bool {
        abs(a.latitude - b.latitude) < 1e-7 && abs(a.longitude - b.longitude) < 1e-7
    }

    static func approximateAreaSquareMeters(of ring: [CLLocationCoordinate2D]) -> Double {
        guard ring.count >= 3 else { return 0 }
        let refLat = ring[0].latitude
        let refLon = ring[0].longitude
        let cosLat = max(1e-6, cos(refLat * .pi / 180.0))

        var sum: Double = 0
        var j = ring.count - 1
        for i in 0..<ring.count {
            let xi = (ring[i].longitude - refLon) * 111_320.0 * cosLat
            let yi = (ring[i].latitude - refLat) * 111_320.0
            let xj = (ring[j].longitude - refLon) * 111_320.0 * cosLat
            let yj = (ring[j].latitude - refLat) * 111_320.0
            sum += (xj + xi) * (yj - yi)
            j = i
        }
        return abs(sum) * 0.5
    }

    private static func polygonCenter(of ring: [CLLocationCoordinate2D]) -> CLLocationCoordinate2D {
        guard !ring.isEmpty else { return CLLocationCoordinate2D() }
        let avgLat = ring.map(\.latitude).reduce(0, +) / Double(ring.count)
        let avgLon = ring.map(\.longitude).reduce(0, +) / Double(ring.count)
        return CLLocationCoordinate2D(latitude: avgLat, longitude: avgLon)
    }

    private static func bestDisplayName(from tags: [String: String]) -> String? {
        for key in ["name", "name:en", "int_name", "official_name", "brand"] {
            if let val = tags[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !val.isEmpty {
                return val
            }
        }
        return nil
    }

    private static func classifyAreaTags(_ tags: [String: String]) -> (label: String, rawTag: String, symbol: String)? {
        let priorityOrder: [(key: String, defaultSymbol: String)] = [
            ("leisure", "leaf.fill"),
            ("aeroway", "airplane"),
            ("tourism", "binoculars.fill"),
            ("amenity", "mappin.circle.fill"),
            ("shop", "bag.fill"),
            ("sport", "sportscourt.fill"),
            ("natural", "tree.fill"),
            ("building", "building.2.fill"),
            ("landuse", "map.fill")
        ]

        for (key, defaultSymbol) in priorityOrder {
            guard let rawVal = tags[key]?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawVal.isEmpty,
                  rawVal != "no" else {
                continue
            }

            let pretty: String
            if key == "building" && rawVal == "yes" {
                pretty = "Building"
            } else {
                pretty = rawVal
                    .replacingOccurrences(of: "_", with: " ")
                    .capitalized
            }

            let symbol: String
            switch (key, rawVal) {
            case ("leisure", "park"), ("leisure", "garden"), ("leisure", "nature_reserve"):
                symbol = "tree.fill"
            case ("leisure", "playground"), ("leisure", "pitch"), ("leisure", "stadium"), ("leisure", "sports_centre"):
                symbol = "sportscourt.fill"
            case ("natural", "water"):
                symbol = "drop.fill"
            case ("natural", "beach"):
                symbol = "beach.umbrella.fill"
            case ("amenity", "parking"):
                symbol = "parkingsign.circle.fill"
            case ("amenity", "hospital"), ("amenity", "clinic"):
                symbol = "cross.case.fill"
            case ("amenity", "university"), ("amenity", "school"), ("amenity", "college"):
                symbol = "graduationcap.fill"
            default:
                symbol = defaultSymbol
            }

            return (pretty, "\(key)=\(rawVal)", symbol)
        }
        return nil
    }
}
