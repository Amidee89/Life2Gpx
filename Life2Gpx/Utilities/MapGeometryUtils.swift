import Foundation
import CoreLocation
import MapKit

/// Antimeridian-safe (`±180°`) and huge-range geographic geometry utilities shared by
/// MapView, ContentView, ManagePlaceView, EditTrackView, PlaceManager, and PDFReportGenerator.
enum MapGeometryUtils {
    /// Maximum latitude delta allowed for MapKit regions to prevent polar clamping/assertions.
    static let maxSafeLatitudeDelta: CLLocationDegrees = 170.0
    /// Maximum longitude delta allowed for MapKit regions.
    static let maxSafeLongitudeDelta: CLLocationDegrees = 360.0

    /// Wraps any finite longitude into `[-180.0, 180.0]`.
    static func wrapLongitude(_ lon: CLLocationDegrees) -> CLLocationDegrees {
        guard lon.isFinite else { return 0 }
        var normalized = lon.truncatingRemainder(dividingBy: 360.0)
        if normalized > 180.0 {
            normalized -= 360.0
        } else if normalized < -180.0 {
            normalized += 360.0
        }
        if normalized == -0.0 {
            return 0.0
        }
        return normalized
    }

    /// Clamps latitude to `[-90.0, 90.0]` (or narrower Mercator safe range if specified).
    static func clampLatitude(_ lat: CLLocationDegrees, maxAbs: CLLocationDegrees = 89.9999) -> CLLocationDegrees {
        guard lat.isFinite else { return 0 }
        return min(maxAbs, max(-maxAbs, lat))
    }

    /// Shortest signed longitude delta `to - from` in `[-180, +180]`.
    static func shortestLongitudeDelta(from lon1: CLLocationDegrees, to lon2: CLLocationDegrees) -> CLLocationDegrees {
        let a = wrapLongitude(lon1)
        let b = wrapLongitude(lon2)
        var delta = b - a
        if delta > 180.0 {
            delta -= 360.0
        } else if delta < -180.0 {
            delta += 360.0
        }
        return delta
    }

    /// Splits a polyline wherever consecutive coordinates cross the `±180°` antimeridian
    /// so MapKit / CoreGraphics never draw spurious world-spanning horizontal lines.
    static func splitAntimeridianPolyline(_ coordinates: [CLLocationCoordinate2D]) -> [[CLLocationCoordinate2D]] {
        let valid = coordinates.filter { $0.latitude.isFinite && $0.longitude.isFinite }
        guard !valid.isEmpty else { return [] }
        if valid.count == 1 {
            return [[CLLocationCoordinate2D(
                latitude: clampLatitude(valid[0].latitude),
                longitude: wrapLongitude(valid[0].longitude)
            )]]
        }

        var segments: [[CLLocationCoordinate2D]] = []
        var current: [CLLocationCoordinate2D] = [
            CLLocationCoordinate2D(
                latitude: clampLatitude(valid[0].latitude),
                longitude: wrapLongitude(valid[0].longitude)
            )
        ]

        for i in 1..<valid.count {
            let prev = current.last!
            let next = CLLocationCoordinate2D(
                latitude: clampLatitude(valid[i].latitude),
                longitude: wrapLongitude(valid[i].longitude)
            )

            let rawDiff = next.longitude - prev.longitude
            if abs(rawDiff) > 180.0 {
                // Crossing the antimeridian!
                // If prev.lon > 0 (e.g. +175) and next.lon < 0 (e.g. -175), we cross eastward through +180 / -180.
                // If prev.lon < 0 (e.g. -175) and next.lon > 0 (e.g. +175), we cross westward through -180 / +180.
                let crossingEastward = prev.longitude >= 0 && next.longitude < 0
                let exitLon: CLLocationDegrees = crossingEastward ? 180.0 : -180.0
                let entryLon: CLLocationDegrees = crossingEastward ? -180.0 : 180.0

                let unwrappedNextLon = crossingEastward ? (next.longitude + 360.0) : (next.longitude - 360.0)
                let totalSpan = unwrappedNextLon - prev.longitude
                let fraction: Double
                if abs(totalSpan) > 1e-9 {
                    fraction = min(1.0, max(0.0, (exitLon - prev.longitude) / totalSpan))
                } else {
                    fraction = 0.5
                }
                let crossLat = clampLatitude(prev.latitude + (next.latitude - prev.latitude) * fraction)

                current.append(CLLocationCoordinate2D(latitude: crossLat, longitude: exitLon))
                segments.append(current)
                current = [
                    CLLocationCoordinate2D(latitude: crossLat, longitude: entryLon),
                    next
                ]
            } else {
                current.append(next)
            }
        }

        if !current.isEmpty {
            segments.append(current)
        }
        return segments
    }

    /// Computes the shortest-arc bounding `MKCoordinateRegion` for an arbitrary set of coordinates,
    /// handling antimeridian crossings (`-180°` to `+180°`), single points, polar coordinates,
    /// and global/multi-continent ranges without invalid MapKit spans.
    static func boundingRegion(
        for coordinates: [CLLocationCoordinate2D],
        paddingFactor: Double = 1.2,
        minLatitudeDelta: CLLocationDegrees = 0.005,
        minLongitudeDelta: CLLocationDegrees = 0.005,
        singlePointLatitudeDelta: CLLocationDegrees = 0.01,
        singlePointLongitudeDelta: CLLocationDegrees = 0.01
    ) -> MKCoordinateRegion? {
        let valid = coordinates
            .filter { $0.latitude.isFinite && $0.longitude.isFinite }
            .map {
                CLLocationCoordinate2D(
                    latitude: clampLatitude($0.latitude),
                    longitude: wrapLongitude($0.longitude)
                )
            }

        guard !valid.isEmpty else { return nil }

        if valid.count == 1 {
            let p = valid[0]
            return MKCoordinateRegion(
                center: p,
                span: MKCoordinateSpan(
                    latitudeDelta: min(maxSafeLatitudeDelta, max(minLatitudeDelta, singlePointLatitudeDelta)),
                    longitudeDelta: min(maxSafeLongitudeDelta, max(minLongitudeDelta, singlePointLongitudeDelta))
                )
            )
        }

        // Latitude span (non-wrapping)
        var minLat = valid[0].latitude
        var maxLat = valid[0].latitude
        for p in valid {
            if p.latitude < minLat { minLat = p.latitude }
            if p.latitude > maxLat { maxLat = p.latitude }
        }

        let rawLatDelta = maxLat - minLat
        let paddedLatDelta = min(maxSafeLatitudeDelta, max(minLatitudeDelta, rawLatDelta * paddingFactor))
        let rawCenterLat = (minLat + maxLat) / 2.0
        let maxCenterLat = max(0.0, 90.0 - (paddedLatDelta / 2.0) - 0.1)
        let safeCenterLat = min(maxCenterLat, max(-maxCenterLat, rawCenterLat))

        // Longitude span (circular shortest arc via largest gap on [-180, 180))
        let sortedLons = valid
            .map { lon -> Double in
                let w = wrapLongitude(lon.longitude)
                return w == 180.0 ? -180.0 : w
            }
            .sorted()

        var largestGap: Double = -1.0
        var gapStartIndex = 0 // gap is between sortedLons[i] and next element

        for i in 0..<sortedLons.count {
            let currentLon = sortedLons[i]
            let nextLon = (i + 1 < sortedLons.count) ? sortedLons[i + 1] : (sortedLons[0] + 360.0)
            let gap = nextLon - currentLon
            if gap > largestGap {
                largestGap = gap
                gapStartIndex = i
            }
        }

        let coveredLonSpan = max(0.0, 360.0 - largestGap)
        // The covered arc starts right AFTER the largest gap and spans `coveredLonSpan` degrees eastward.
        let arcStartLon = (gapStartIndex + 1 < sortedLons.count) ? sortedLons[gapStartIndex + 1] : sortedLons[0]
        let centerLon = wrapLongitude(arcStartLon + coveredLonSpan / 2.0)

        let paddedLonDelta: CLLocationDegrees
        if coveredLonSpan >= 359.0 {
            paddedLonDelta = maxSafeLongitudeDelta
        } else {
            paddedLonDelta = min(maxSafeLongitudeDelta, max(minLongitudeDelta, coveredLonSpan * paddingFactor))
        }

        return MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: safeCenterLat, longitude: centerLon),
            span: MKCoordinateSpan(latitudeDelta: paddedLatDelta, longitudeDelta: paddedLonDelta)
        )
    }

    /// Returns `true` when coordinates span a huge multi-continent / polar range where
    /// Mercator `MKMapRect` framing avoids `MKCoordinateRegion` latitude/world-height clipping.
    static func isHugeGlobalRange(for coordinates: [CLLocationCoordinate2D]) -> Bool {
        guard let region = boundingRegion(for: coordinates, paddingFactor: 1.0) else { return false }
        return region.span.latitudeDelta >= 95.0 || region.span.longitudeDelta >= 175.0
    }

    /// Computes a Mercator `MKMapRect` clamped strictly to `MKMapRect.world` for huge global ranges
    /// so every point from high Arctic to Southern Ocean stays visible without MapKit clipping.
    static func boundingMapRect(
        for coordinates: [CLLocationCoordinate2D],
        paddingFactor: Double = 1.2
    ) -> MKMapRect? {
        let valid = coordinates
            .filter { $0.latitude.isFinite && $0.longitude.isFinite }
            .map {
                CLLocationCoordinate2D(
                    latitude: clampLatitude($0.latitude, maxAbs: 85.0),
                    longitude: wrapLongitude($0.longitude)
                )
            }
        guard !valid.isEmpty else { return nil }

        var minX = Double.greatestFiniteMagnitude
        var maxX = -Double.greatestFiniteMagnitude
        var minY = Double.greatestFiniteMagnitude
        var maxY = -Double.greatestFiniteMagnitude

        for coord in valid {
            let pt = MKMapPoint(coord)
            minX = min(minX, pt.x)
            maxX = max(maxX, pt.x)
            minY = min(minY, pt.y)
            maxY = max(maxY, pt.y)
        }

        let world = MKMapRect.world
        let rawW = max(maxX - minX, 1000.0)
        let rawH = max(maxY - minY, 1000.0)
        let paddedW = min(world.size.width, rawW * paddingFactor)
        let paddedH = min(world.size.height, rawH * paddingFactor)

        let midX = (minX + maxX) / 2.0
        let midY = (minY + maxY) / 2.0
        let originX = max(world.minX, min(world.maxX - paddedW, midX - paddedW / 2.0))
        let originY = max(world.minY, min(world.maxY - paddedH, midY - paddedH / 2.0))

        return MKMapRect(x: originX, y: originY, width: paddedW, height: paddedH)
    }

    /// Checks whether a coordinate falls inside an `MKCoordinateRegion`, accounting for antimeridian wraparound.
    static func regionContains(_ region: MKCoordinateRegion, coordinate: CLLocationCoordinate2D, marginMultiplier: Double = 0.55) -> Bool {
        guard coordinate.latitude.isFinite, coordinate.longitude.isFinite else { return false }
        let halfLat = region.span.latitudeDelta * marginMultiplier
        let halfLon = region.span.longitudeDelta * marginMultiplier

        let latDiff = abs(coordinate.latitude - region.center.latitude)
        guard latDiff <= halfLat else { return false }

        if halfLon >= 180.0 {
            return true
        }
        let lonDiff = abs(shortestLongitudeDelta(from: region.center.longitude, to: coordinate.longitude))
        return lonDiff <= halfLon
    }

    /// Shortest-arc distance (in degrees, cosine-corrected) from a tap point to a geographic segment,
    /// safe across the `±180°` antimeridian.
    static func distanceToSegment(
        point: CLLocationCoordinate2D,
        start: CLLocationCoordinate2D,
        end: CLLocationCoordinate2D
    ) -> Double {
        let pLon = wrapLongitude(point.longitude)
        let sLon = wrapLongitude(start.longitude)
        let dSegLon = shortestLongitudeDelta(from: sLon, to: end.longitude)
        let dPointLon = shortestLongitudeDelta(from: sLon, to: pLon)

        let cosLat = max(0.05, cos(((start.latitude + end.latitude) * 0.5) * .pi / 180.0))

        let px = dPointLon * cosLat
        let py = point.latitude - start.latitude
        let sx = dSegLon * cosLat
        let sy = end.latitude - start.latitude

        let lengthSquared = sx * sx + sy * sy
        if lengthSquared < 1e-12 {
            return hypot(px, py)
        }
        let t = max(0.0, min(1.0, (px * sx + py * sy) / lengthSquared))
        let projX = t * sx
        let projY = t * sy
        return hypot(px - projX, py - projY)
    }

    /// Checks whether a coordinate's latitude & longitude fall within a region's longitudinal span,
    /// also returning all wrapped `GridCell` indices across `±180°`.
    static func longitudeGridIndices(minLon: Double, maxLon: Double, cellSize: Double) -> [Int] {
        guard minLon.isFinite, maxLon.isFinite, cellSize > 0 else { return [] }
        let span = maxLon - minLon
        let totalCells = Int(ceil(360.0 / cellSize))
        if span >= 360.0 {
            let startIdx = Int(floor(-180.0 / cellSize))
            let endIdx = Int(floor(180.0 / cellSize))
            return Array(startIdx...endIdx)
        }

        // Handle bounding boxes that extend beyond [-180, 180]
        if minLon < -180.0 || maxLon > 180.0 {
            var indices = Set<Int>()
            let stepCount = max(1, Int(ceil(span / cellSize)) + 2)
            for s in 0...stepCount {
                let sampleLon = minLon + (span * Double(s) / Double(stepCount))
                let wrapped = wrapLongitude(sampleLon)
                indices.insert(Int(floor(wrapped / cellSize)))
            }
            return Array(indices)
        }

        let startIdx = Int(floor(minLon / cellSize))
        let endIdx = Int(floor(maxLon / cellSize))
        guard endIdx - startIdx <= totalCells + 4 else {
            let s = Int(floor(-180.0 / cellSize))
            let e = Int(floor(180.0 / cellSize))
            return Array(s...e)
        }
        return Array(startIdx...endIdx)
    }
}
