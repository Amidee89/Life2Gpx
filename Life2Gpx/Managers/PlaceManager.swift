//
//  PlaceManager.swift
//  Life2Gpx
//
//  Created by Marco Carandente on 18.10.2024.
//

import Foundation
import CoreLocation

class PlaceManager {
    static let shared = PlaceManager()
    
    private let lock = NSRecursiveLock()
    private var places: [Place] = []
    private var gridIndex: [GridCell: [Place]] = [:]
    private let gridCellSize = 0.1 // Adjust grid cell size as needed
    private var didLoadSuccessfully = true
    
    private init() {
        lock.lock()
        defer { lock.unlock() }
        loadPlacesLocked()
        buildGridIndexLocked()
    }

    func reloadPlaces() {
        lock.lock()
        defer { lock.unlock() }
        places = []
        loadPlacesLocked()
        buildGridIndexLocked()
    }
    
    func getAllPlaces() -> [Place] {
        lock.lock()
        defer { lock.unlock() }
        return places
    }

    private func getPlacesFilePath() -> URL {
        return getDocumentsDirectory().appendingPathComponent("Places/places.json")
    }

    private func loadPlacesLocked() {
        let startTime = Date()
        let fileURL = getPlacesFilePath()
        
        defer {
            let executionTime = Date().timeIntervalSince(startTime)
            ResourceTracker.shared.logResourceEvent(context: "PlacesLoad", executionTime: executionTime)
        }
        
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            didLoadSuccessfully = true
            return
        }

        guard let data = try? Data(contentsOf: fileURL) else {
            didLoadSuccessfully = false
            LogManager.shared.logData(context: "PlaceManager", content: "Failed to read places.json from disk.", verbosity: 1)
            return
        }
        
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        do {
            places = try decoder.decode([Place].self, from: data)
            didLoadSuccessfully = true
        } catch {
            didLoadSuccessfully = false
            LogManager.shared.logData(context: "PlaceManager", content: "Failed to decode places.json: \(error). Blocking overwrites to prevent data loss.", verbosity: 1)
        }
    }

    func getPreviewPlaces() -> [Place] {
        return Place.previewPlaces
    }
    
    private func effectiveBoundingRect(for place: Place) -> BoundingRect {
        let radiusDegrees = max(0, place.radius) / 111320.0
        let cosLat = max(1e-6, abs(cos(place.center.latitude * .pi / 180.0)))
        var minLat = place.center.latitude - radiusDegrees
        var maxLat = place.center.latitude + radiusDegrees
        var minLon = place.center.longitude - radiusDegrees / cosLat
        var maxLon = place.center.longitude + radiusDegrees / cosLat
        
        if let polygonPoints = place.perimeterPolygonPoints, !polygonPoints.isEmpty {
            for point in polygonPoints where point.latitude.isFinite && point.longitude.isFinite {
                minLat = min(minLat, point.latitude)
                maxLat = max(maxLat, point.latitude)
                minLon = min(minLon, point.longitude)
                maxLon = max(maxLon, point.longitude)
            }
        }
        
        return BoundingRect(
            minLat: max(-90.0, min(90.0, minLat)),
            maxLat: max(-90.0, min(90.0, maxLat)),
            minLon: minLon,
            maxLon: maxLon
        )
    }

    private func buildGridIndexLocked() {
        let startTime = Date()
        gridIndex = [:]
        
        var activeCount = 0
        for place in places {
            if !(place.isActive ?? true) { continue }
            guard place.center.latitude.isFinite, place.center.longitude.isFinite, place.radius.isFinite else { continue }
            activeCount += 1
            
            let gridCells = gridCellsFor(boundingRect: effectiveBoundingRect(for: place))
            for cell in gridCells {
                gridIndex[cell, default: []].append(place)
            }
        }
        
        let executionTime = Date().timeIntervalSince(startTime)
        LogManager.shared.logData(context: "PlaceManager", content: "Loaded \(activeCount) active places into grid in \(String(format: "%.3f", executionTime))s", verbosity: 4)
    }
    
    private func gridCellsFor(boundingRect: BoundingRect) -> [GridCell] {
        guard boundingRect.minLat.isFinite, boundingRect.maxLat.isFinite,
              boundingRect.minLon.isFinite, boundingRect.maxLon.isFinite else {
            return []
        }
        let lowLat = min(boundingRect.minLat, boundingRect.maxLat)
        let highLat = max(boundingRect.minLat, boundingRect.maxLat)
        let lowLon = min(boundingRect.minLon, boundingRect.maxLon)
        let highLon = max(boundingRect.minLon, boundingRect.maxLon)

        let minRow = Int(floor(lowLat / gridCellSize))
        let maxRow = Int(floor(highLat / gridCellSize))
        let lonIndices = MapGeometryUtils.longitudeGridIndices(minLon: lowLon, maxLon: highLon, cellSize: gridCellSize)

        guard minRow <= maxRow, !lonIndices.isEmpty else { return [] }
        // Guard against pathological OOM spans (e.g., invalid giant radius)
        guard (maxRow - minRow + 1) * lonIndices.count <= 10_000 else {
            return [gridCellFor(coordinate: CLLocationCoordinate2D(latitude: (lowLat + highLat) / 2, longitude: MapGeometryUtils.wrapLongitude((lowLon + highLon) / 2)))]
        }
        
        var cells: [GridCell] = []
        for row in minRow...maxRow {
            for col in lonIndices {
                cells.append(GridCell(row: row, col: col))
            }
        }
        return cells
    }
    
    func findPlaceAtCoordinates(for coordinate: CLLocationCoordinate2D) -> Place? {
        return findPlacesAtCoordinates(for: coordinate).first
    }
    
    func findPlacesAtCoordinates(for coordinate: CLLocationCoordinate2D) -> [Place] {
        lock.lock()
        defer { lock.unlock() }
        guard coordinate.latitude.isFinite, coordinate.longitude.isFinite else { return [] }
        let cell = gridCellFor(coordinate: coordinate)
        guard let candidates = gridIndex[cell] else {
            return []
        }
        
        var validPlaces: [(place: Place, distance: Double)] = []
        for place in candidates {
            let distance = coordinate.distance(to: place.centerCoordinate)
            if let polygonPoints = place.perimeterPolygonPoints, polygonPoints.count >= 3 {
                let polygon = polygonPoints.map { ($0.latitude, $0.longitude) }
                if CoordinateConverter.pointInPolygon(lat: coordinate.latitude, lng: coordinate.longitude, polygon: polygon) {
                    validPlaces.append((place, distance))
                }
            } else if distance <= place.radius {
                validPlaces.append((place, distance))
            }
        }
        
        validPlaces.sort { $0.distance < $1.distance }
        return validPlaces.map(\.place)
    }
    
    private static let ignoredConflictPairKeysKey = "placeConflictIgnoredPairKeys"

    func ignoredConflictPairKeys() -> Set<String> {
        let array = UserDefaults.standard.stringArray(forKey: Self.ignoredConflictPairKeysKey) ?? []
        return Set(array)
    }

    func ignoreConflictPair(placeIdA: String, placeIdB: String) {
        var keys = ignoredConflictPairKeys()
        keys.insert(PlaceConflict.canonicalPairKey(placeIdA, placeIdB))
        UserDefaults.standard.set(Array(keys), forKey: Self.ignoredConflictPairKeysKey)
    }

    func unignoreConflictPair(placeIdA: String, placeIdB: String) {
        var keys = ignoredConflictPairKeys()
        keys.remove(PlaceConflict.canonicalPairKey(placeIdA, placeIdB))
        UserDefaults.standard.set(Array(keys), forKey: Self.ignoredConflictPairKeysKey)
    }

    func clearIgnoredConflictPairs() {
        UserDefaults.standard.removeObject(forKey: Self.ignoredConflictPairKeysKey)
    }

    func findPlaceConflicts(
        includeIgnored: Bool = false,
        includeInactiveOverlaps: Bool = false
    ) -> [PlaceConflict] {
        lock.lock()
        let currentPlaces = places
        lock.unlock()

        let ignored = ignoredConflictPairKeys()
        let all = PlaceConflictDetector.detectConflicts(
            in: currentPlaces,
            ignoredPairKeys: ignored,
            includeInactiveOverlaps: includeInactiveOverlaps
        )
        return includeIgnored ? all : all.filter { !$0.isIgnored }
    }

    func findDuplicatePlaces() -> [(Place, Place)] {
        return findPlaceConflicts(includeIgnored: false, includeInactiveOverlaps: false)
            .filter(\.isDuplicate)
            .map { ($0.placeA, $0.placeB) }
    }

    /// Atomically merges `secondary` into `primary`: updates `primary` with merged `previousIds`
    /// and missing metadata/provider IDs, removes `secondary`, backs up `places.json`, writes once,
    /// and rebuilds the spatial grid index.
    @discardableResult
    func mergePlaces(
        primary: Place,
        secondary: Place,
        geometryStrategy: PlaceMergeGeometryStrategy = .keepPrimary
    ) throws -> Place {
        lock.lock()
        defer { lock.unlock() }

        guard let primaryIndex = places.firstIndex(of: primary) ?? places.firstIndex(where: { $0.placeId == primary.placeId }) else {
            throw PlaceError.placeNotFound
        }

        let secondaryIndex: Int?
        if let exactSecondary = places.indices.first(where: { $0 != primaryIndex && places[$0] == secondary }) {
            secondaryIndex = exactSecondary
        } else {
            secondaryIndex = places.indices.first(where: { $0 != primaryIndex && places[$0].placeId == secondary.placeId })
        }
        guard let resolvedSecondaryIndex = secondaryIndex else {
            throw PlaceError.placeNotFound
        }

        let merged = PlaceConflictDetector.mergedPlace(
            primary: places[primaryIndex],
            secondary: places[resolvedSecondaryIndex],
            geometryStrategy: geometryStrategy
        )
        try checkPlaceValidity(merged)

        let snapshot = places
        places[primaryIndex] = merged
        places.remove(at: resolvedSecondaryIndex)

        do {
            try savePlacesLocked()
            buildGridIndexLocked()
            postPlacesDidChange(placeIds: [merged.placeId, secondary.placeId])
            return merged
        } catch {
            places = snapshot
            throw error
        }
    }

    
    private func gridCellFor(coordinate: CLLocationCoordinate2D) -> GridCell {
        let row = Int(floor(coordinate.latitude / gridCellSize))
        let col = Int(floor(coordinate.longitude / gridCellSize))
        return GridCell(row: row, col: col)
    }
    
    private func getDocumentsDirectory() -> URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }
    
    private func checkPlaceValidity(_ place: Place) throws {
        if place.placeId.trim().isEmpty {
            throw PlaceError.invalidPlaceId("Place ID cannot be empty")
        }
        
        if place.name.trim().isEmpty {
            throw PlaceError.invalidName("Place name cannot be empty")
        }
        
        if !place.center.latitude.isFinite || place.center.latitude < -90 || place.center.latitude > 90 {
            throw PlaceError.invalidLatitude("Latitude must be between -90 and 90")
        }
        
        if !place.center.longitude.isFinite || place.center.longitude < -180 || place.center.longitude > 180 {
            throw PlaceError.invalidLongitude("Longitude must be between -180 and 180")
        }

        if !place.radius.isFinite || place.radius <= 0 {
            throw PlaceError.invalidRadius("Radius must be greater than 0")
        }
    }
    
    func editPlace(original: Place, edited: Place, batch: Bool = false) throws {
        lock.lock()
        defer { lock.unlock() }
        var finalEdited = edited
        finalEdited.lastSaved = ISO8601DateFormatter().string(from: Date())
        try checkPlaceValidity(finalEdited)
        
        guard let index = places.firstIndex(where: { $0.placeId == original.placeId }) else {
            throw PlaceError.placeNotFound
        }

        if finalEdited.placeId != original.placeId,
           places.contains(where: { $0.placeId == finalEdited.placeId }) {
            throw PlaceError.invalidPlaceId("Place ID already exists")
        }
        
        let previous = places[index]
        places[index] = finalEdited
        if !batch {
            do {
                try savePlacesLocked()
                buildGridIndexLocked()
                postPlacesDidChange(placeIds: [original.placeId, finalEdited.placeId])
            } catch {
                places[index] = previous
                throw error
            }
        }
    }

    private func postPlacesDidChange(placeIds: [String]? = nil) {
        let uniqueIds = placeIds.map { Array(Set($0.filter { !$0.isEmpty })) }
        DispatchQueue.main.async {
            var info: [AnyHashable: Any] = [:]
            if let uniqueIds, !uniqueIds.isEmpty {
                info["placeIds"] = uniqueIds
            }
            NotificationCenter.default.post(name: .placesDidChange, object: nil, userInfo: info.isEmpty ? nil : info)
        }
    }
    
    private func savePlacesLocked() throws {
        guard didLoadSuccessfully else {
            throw PlaceError.storageCorrupted("Refusing to overwrite places.json because initial load failed.")
        }

        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        
        let data = try encoder.encode(places)
        let fileURL = getPlacesFilePath()
        let parentDir = fileURL.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: parentDir.path) {
            try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
        }
        if FileManager.default.fileExists(atPath: fileURL.path) {
            LocalBackupManager.shared.backupFileBeforeEdit(originalFileURL: fileURL, date: Date(), backupType: "Places")
        }
        
        try data.write(to: fileURL, options: .atomic)
    }
    
    func deletePlace(_ place: Place) throws {
        lock.lock()
        defer { lock.unlock() }
        let snapshot = places
        if let exactIndex = places.firstIndex(of: place) {
            places.remove(at: exactIndex)
        } else {
            places.removeAll { $0.placeId == place.placeId }
        }
        do {
            try savePlacesLocked()
            buildGridIndexLocked()
            postPlacesDidChange(placeIds: [place.placeId])
        } catch {
            places = snapshot
            throw error
        }
    }
    
    func addPlace(_ place: Place, batch: Bool = false) throws {
        lock.lock()
        defer { lock.unlock() }
        var finalPlace = place
        finalPlace.lastSaved = ISO8601DateFormatter().string(from: Date())
        try checkPlaceValidity(finalPlace)
        
        if places.contains(where: { $0.placeId == finalPlace.placeId }) {
            throw PlaceError.invalidPlaceId("Place ID already exists")
        }
        
        places.append(finalPlace)
        if !batch {
            do {
                try savePlacesLocked()
                buildGridIndexLocked()
                postPlacesDidChange(placeIds: [finalPlace.placeId])
            } catch {
                places.removeLast()
                throw error
            }
        }
    }
    
    func saveAllPlaces(_ newPlaces: [Place]) throws {
        lock.lock()
        defer { lock.unlock() }
        for place in newPlaces {
            try checkPlaceValidity(place)
        }
        let snapshot = places
        places = newPlaces
        do {
            try savePlacesLocked()
            buildGridIndexLocked()
            postPlacesDidChange()
        } catch {
            places = snapshot
            throw error
        }
    }

    func finalizeBatchOperations() throws {
        lock.lock()
        defer { lock.unlock() }
        try savePlacesLocked()
        buildGridIndexLocked()
        postPlacesDidChange()
    }

    func findClosePlaces(to coordinate: CLLocationCoordinate2D, limit: Int = SettingsManager.shared.findClosePlacesLimit) -> [Place] {
        lock.lock()
        defer { lock.unlock() }
        guard coordinate.latitude.isFinite, coordinate.longitude.isFinite else { return [] }

        let activeMaxRadius = places.filter { $0.isActive ?? true }.map { $0.radius }.filter { $0.isFinite && $0 > 0 }.max() ?? 1000
        let clampedSearchRadius = max(500.0, min(activeMaxRadius, 25_000.0))
        let radiusDegrees = clampedSearchRadius / 111320.0
        let cosLat = max(1e-6, abs(cos(coordinate.latitude * .pi / 180.0)))
        
        let searchBounds = BoundingRect(
            minLat: max(-90.0, coordinate.latitude - radiusDegrees),
            maxLat: min(90.0, coordinate.latitude + radiusDegrees),
            minLon: max(-180.0, coordinate.longitude - radiusDegrees / cosLat),
            maxLon: min(180.0, coordinate.longitude + radiusDegrees / cosLat)
        )
        
        let gridCells = gridCellsFor(boundingRect: searchBounds)
        var candidatePlaces = Set<Place>()
        for cell in gridCells {
            if let placesInCell = gridIndex[cell] {
                candidatePlaces.formUnion(placesInCell)
            }
        }
        
        let placesWithDistances = candidatePlaces.map { place -> (Place, Double) in
            let distance = coordinate.distance(to: place.centerCoordinate)
            return (place, distance)
        }
        
        return placesWithDistances
            .sorted { $0.1 < $1.1 }
            .prefix(limit)
            .map { $0.0 }
    }
}

enum PlaceError: Error, LocalizedError {
    case placeNotFound
    case invalidPlaceId(String)
    case invalidName(String)
    case invalidLatitude(String)
    case invalidLongitude(String)
    case invalidRadius(String)
    case storageCorrupted(String)

    var errorDescription: String? {
        switch self {
        case .placeNotFound:
            return "Place not found"
        case .invalidPlaceId(let message),
             .invalidName(let message),
             .invalidLatitude(let message),
             .invalidLongitude(let message),
             .invalidRadius(let message),
             .storageCorrupted(let message):
            return message
        }
    }
}

struct GridCell: Hashable {
    let row: Int
    let col: Int
}

extension CLLocationCoordinate2D {
    func distance(to other: CLLocationCoordinate2D) -> Double {
        let location1 = CLLocation(latitude: latitude, longitude: longitude)
        let location2 = CLLocation(latitude: other.latitude, longitude: other.longitude)
        return location1.distance(from: location2)
    }
}
