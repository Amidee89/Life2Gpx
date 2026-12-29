//
//  Models.swift
//  Life2Gpx
//
//  Created by Marco Carandente on 17.2.2024.
//
import SwiftUI
import CoreLocation
import CoreGPX
import SwiftTimeZoneLookup

class TimeZoneResolver {
    static let shared = TimeZoneResolver()
    private let lookup: SwiftTimeZoneLookup?
    
    private init() {
        lookup = try? SwiftTimeZoneLookup()
    }
    
    func resolve(latitude: Double, longitude: Double) -> TimeZone? {
        if let result = lookup?.lookup(latitude: Float(latitude), longitude: Float(longitude)) {
            return TimeZone(identifier: result.timezone)
        }
        return nil
    }
}

enum TimelineObjectType {
    case waypoint, track
}

enum LocationUpdateType: String, Codable {
    case moving = "Moving"
    case stationary = "Stationary"
}

enum LocationAccuracyLevel: Int, CaseIterable, Identifiable {
    case veryLow = 0
    case low = 1
    case medium = 2
    case high = 3
    case best = 4
    case extreme = 5

    var id: Int { rawValue }

    var clLocationAccuracy: CLLocationAccuracy {
        switch self {
        case .veryLow: return kCLLocationAccuracyThreeKilometers
        case .low: return kCLLocationAccuracyKilometer
        case .medium: return kCLLocationAccuracyHundredMeters
        case .high: return kCLLocationAccuracyNearestTenMeters
        case .best: return kCLLocationAccuracyBest
        case .extreme: return kCLLocationAccuracyBestForNavigation
        }
    }
    
    var displayName: String {
        switch self {
        case .veryLow: return "Very Low"
        case .low: return "Low"
        case .medium: return "Medium"
        case .high: return "High"
        case .best: return "Best"
        case .extreme: return "Extreme"
        }
    }
}

enum GPXExtensionType {
    case string
    case double
    case integer
    case boolean
    case activityConfidence
}

enum GPXExtensionKey: String, CaseIterable, Identifiable {
    case debug = "Debug"
    case activityConfidence = "ActivityConfidence"
    case walking = "Walking"
    case running = "Running"
    case cycling = "Cycling"
    case automotive = "Automotive"
    case stationary = "Stationary"
    case address = "Address"
    case facebookPlaceId = "FacebookPlaceId"
    case mapboxPlaceId = "MapboxPlaceId"
    case mapboxCategoryId = "MapboxCategoryId"
    case foursquareVenueId = "FoursquareVenueId"
    case foursquareCategoryId = "FoursquareCategoryId"
    case googlePlacesId = "GooglePlacesId"
    case googlePlacesCategoryId = "GooglePlacesCategoryId"
    case yelpId = "YelpId"
    case yelpCategoryId = "YelpCategoryId"
    case applePlaceId = "ApplePlaceId"
    case appleCategoryId = "AppleCategoryId"
    case osmNodeId = "OsmNodeId"
    case osmCategoryId = "OsmCategoryId"
    case herePlaceId = "HerePlaceId"
    case hereCategoryId = "HereCategoryId"
    case gaodePlaceId = "GaodePlaceId"
    case gaodeCategoryId = "GaodeCategoryId"
    case placeId = "PlaceId"
    case timezoneOffset = "TimezoneOffset"
    case steps = "Steps"
    case horizontalPrecision = "HorizontalPrecision"
    case verticalPrecision = "VerticalPrecision"
    case speed = "Speed"
    case speedAccuracy = "SpeedAccuracy"
    case course = "Course"
    case courseAccuracy = "CourseAccuracy"
    case workoutType = "WorkoutType"
    case userConfirmed = "UserConfirmed"
    case groupId = "GroupId"
    case groupName = "GroupName"

    static var waypointCases: [GPXExtensionKey] {
        return [.address, .facebookPlaceId, .mapboxPlaceId, .mapboxCategoryId, .foursquareVenueId, .foursquareCategoryId, .googlePlacesId, .googlePlacesCategoryId, .yelpId, .yelpCategoryId, .applePlaceId, .appleCategoryId, .osmNodeId, .osmCategoryId, .herePlaceId, .hereCategoryId, .gaodePlaceId, .gaodeCategoryId, .placeId, .steps, .horizontalPrecision, .verticalPrecision, .groupId, .groupName, .debug]
    }
    
    static var trackCases: [GPXExtensionKey] {
        return [.userConfirmed, .groupId, .groupName]
    }

    static var trackpointCases: [GPXExtensionKey] {
        return [.workoutType, .activityConfidence, .walking, .running, .cycling, .automotive, .stationary, .steps, .horizontalPrecision, .verticalPrecision, .speed, .speedAccuracy, .course, .courseAccuracy, .debug]
    }

    var id: String { rawValue }
    
    var valueType: GPXExtensionType {
        switch self {
        case .debug, .address, .facebookPlaceId, .mapboxPlaceId, .mapboxCategoryId, .foursquareVenueId,
             .foursquareCategoryId, .googlePlacesId, .googlePlacesCategoryId, .yelpId, .yelpCategoryId, .applePlaceId, .appleCategoryId,
             .osmNodeId, .osmCategoryId, .herePlaceId, .hereCategoryId, .gaodePlaceId, .gaodeCategoryId, .placeId, .workoutType,
             .groupId, .groupName:
            return .string
        case .horizontalPrecision, .verticalPrecision, .speed, .speedAccuracy, .course, .courseAccuracy:
            return .double
        case .timezoneOffset, .steps:
            return .integer
        case .walking, .running, .cycling, .automotive, .stationary, .userConfirmed:
            return .boolean
        case .activityConfidence:
            return .activityConfidence
        }
    }
}

enum ActivityConfidenceValue: String, CaseIterable, Identifiable {
    case low = "Low"
    case medium = "Medium"
    case high = "High"
    case unknown = "Unknown"
    
    var id: String { rawValue }
}

class TimelineObject: Identifiable, ObservableObject {
    let id = UUID()
    var type: TimelineObjectType
    var startDate: Date?
    var endDate: Date?
    @Published var trackType: String?
    var name: String?
    var duration: String
    var steps: Int
    var meters: Int
    var numberOfPoints: Int
    var averageSpeed: Double //kmh
    var identifiableCoordinates: [IdentifiableCoordinates]
    var extensionToPrevious: [CLLocationCoordinate2D]?
    var extensionToNext: [CLLocationCoordinate2D]?
    var points: [GPXWaypoint]
    var selected: Bool
    var customIcon: String?
    var track: GPXTrack?
    var groupId: String?
    var groupName: String?
    var groupIcon: String?
    
    var durationInMinutes: Double {
        guard let start = startDate, let end = endDate else { return 0 }
        return max(0, end.timeIntervalSince(start) / 60.0)
    }
    
    var isUnknownPlace: Bool {
        guard type == .waypoint, let point = points.first else { return false }
        let placeId = point.extensions?["PlaceId"].text
        return placeId == nil || placeId!.isEmpty
    }
    
    init(type: TimelineObjectType, 
         startDate: Date?, 
         endDate: Date?, 
         trackType: String? = nil, 
         name: String? = nil, 
         duration: String = "", 
         steps: Int = 0, 
         meters: Int = 0, 
         numberOfPoints: Int = 0, 
         averageSpeed: Double = 0, 
         coordinates: [IdentifiableCoordinates] = [], 
         extensionToPrevious: [CLLocationCoordinate2D]? = nil,
         extensionToNext: [CLLocationCoordinate2D]? = nil,
         points: [GPXWaypoint] = [], 
         customIcon: String? = nil,
         track: GPXTrack? = nil,
         groupId: String? = nil,
         groupName: String? = nil,
         groupIcon: String? = nil) { 
        self.type = type
        self.startDate = startDate
        self.endDate = endDate
        self.trackType = trackType
        self.name = name
        self.duration = duration
        self.steps = steps
        self.meters = meters
        self.numberOfPoints = numberOfPoints
        self.averageSpeed = averageSpeed
        self.identifiableCoordinates = coordinates
        self.extensionToPrevious = extensionToPrevious
        self.extensionToNext = extensionToNext
        self.points = points
        self.selected = false
        self.customIcon = customIcon
        self.track = track
        self.groupId = groupId
        self.groupName = groupName
        self.groupIcon = groupIcon
        var resolvedTZ: TimeZone? = nil
        
        var foundOffset: Int? = nil
        if type == .waypoint, let waypoint = points.first {
            if let offsetStr = waypoint.extensions?["TimezoneOffset"].text, let offset = Int(offsetStr) {
                foundOffset = offset
            }
        } else if type == .track, let firstPoint = track?.segments.first?.points.first {
            if let offsetStr = firstPoint.extensions?["TimezoneOffset"].text, let offset = Int(offsetStr) {
                foundOffset = offset
            }
        }
        
        if let offset = foundOffset, let tz = TimeZone(secondsFromGMT: offset) {
            resolvedTZ = tz
        } else if let firstCoord = coordinates.first?.coordinates.first {
            resolvedTZ = TimeZoneResolver.shared.resolve(latitude: firstCoord.latitude, longitude: firstCoord.longitude)
        }
        
        self.localTimeZone = resolvedTZ
    }

    private static func formatDuration(seconds: Int) -> String {
        let hours = seconds / 3600
        let minutes = (seconds % 3600) / 60
        let remainingSeconds = seconds % 60
        return String(format: "%d:%02d:%02d", hours, minutes, remainingSeconds)
    }

    static let previewTrack: TimelineObject = {
        let segment1Coordinates = [
            CLLocationCoordinate2D(latitude: 40.785091, longitude: -73.968285),
            CLLocationCoordinate2D(latitude: 40.786091, longitude: -73.969285),
            CLLocationCoordinate2D(latitude: 40.787091, longitude: -73.970285),
            CLLocationCoordinate2D(latitude: 40.788091, longitude: -73.971285),
            CLLocationCoordinate2D(latitude: 40.789091, longitude: -73.972285)
        ]
        
        let segment2Coordinates = [
            CLLocationCoordinate2D(latitude: 40.789091, longitude: -73.972285),
            CLLocationCoordinate2D(latitude: 40.789591, longitude: -73.973785),
            CLLocationCoordinate2D(latitude: 40.790091, longitude: -73.975285),
            CLLocationCoordinate2D(latitude: 40.790591, longitude: -73.976785)
        ]
        
        let segment3Coordinates = [
            CLLocationCoordinate2D(latitude: 40.790591, longitude: -73.976785),
            CLLocationCoordinate2D(latitude: 40.791091, longitude: -73.976285),
            CLLocationCoordinate2D(latitude: 40.791591, longitude: -73.975785),
            CLLocationCoordinate2D(latitude: 40.792091, longitude: -73.975285),
            CLLocationCoordinate2D(latitude: 40.792591, longitude: -73.974785),
            CLLocationCoordinate2D(latitude: 40.793091, longitude: -73.974285)
        ]
        
        let allCoordinates = [segment1Coordinates, segment2Coordinates, segment3Coordinates]
        let identifiableCoordinates = allCoordinates.map { IdentifiableCoordinates(coordinates: $0) }
        
        let startTime = Date().addingTimeInterval(-3600) // 1 hour ago
        
        let track = GPXTrack()
        track.name = "Preview Track"
        
        var allPoints: [GPXWaypoint] = []
        
        var currentTime = startTime
        for (segmentIndex, segmentCoords) in allCoordinates.enumerated() {
            let segment = GPXTrackSegment()
            
            for (pointIndex, coord) in segmentCoords.enumerated() {
                let elevation = 100.0 + Double(segmentIndex * 10) + sin(Double(pointIndex) * 0.5) * 5.0
                let trackPoint = GPXTrackPoint(latitude: coord.latitude, longitude: coord.longitude)
                trackPoint.time = currentTime
                trackPoint.elevation = elevation
                segment.add(trackpoint: trackPoint)
                let waypoint = GPXWaypoint(latitude: coord.latitude, longitude: coord.longitude)
                waypoint.time = currentTime
                waypoint.elevation = elevation
                allPoints.append(waypoint)
                currentTime = currentTime.addingTimeInterval(15)
            }
            
            track.add(trackSegment: segment)
            currentTime = currentTime.addingTimeInterval(60)
        }
        
        let totalPoints = allPoints.count
        let totalDuration = currentTime.timeIntervalSince(startTime)
        let formattedDuration = formatDuration(seconds: Int(totalDuration))
        
        return TimelineObject(
            type: .track,
            startDate: startTime,
            endDate: currentTime,
            trackType: "walking",
            name: "Preview Track",
            duration: formattedDuration,
            steps: 1200,
            meters: 3500,
            numberOfPoints: totalPoints,
            averageSpeed: 3.5,
            coordinates: identifiableCoordinates,
            points: allPoints,
            track: track
        )
    }()
    
    static let previewWaypoint: TimelineObject = {
        let startTime = Date().addingTimeInterval(-7200) // 2 hours ago
        let endTime = Date().addingTimeInterval(-3600) // 1 hour ago
        let coord = CLLocationCoordinate2D(latitude: 40.785091, longitude: -73.968285)
        let waypoint = GPXWaypoint(latitude: coord.latitude, longitude: coord.longitude)
        waypoint.time = startTime
        waypoint.name = "Central Park"
        
        return TimelineObject(
            type: .waypoint,
            startDate: startTime,
            endDate: endTime,
            name: "Central Park Visit",
            duration: "1:00:00",
            steps: 0,
            meters: 0,
            numberOfPoints: 1,
            averageSpeed: 0,
            coordinates: [IdentifiableCoordinates(coordinates: [coord])],
            points: [waypoint]
        )
    }()

    var localTimeZone: TimeZone?
}

struct IdentifiableCoordinates: Identifiable {
    let id = UUID()
    var coordinates: [CLLocationCoordinate2D]
}


struct Place: Identifiable, Codable, Equatable, Hashable {
    let placeId: String
    let name: String
    let center: Center
    let radius: Double
    let streetAddress: String?
    let secondsFromGMT: Int?
    var lastSaved: String?
    let facebookPlaceId: String?
    let mapboxPlaceId: String?
    let mapboxCategoryId: String?
    let foursquareVenueId: String?
    let foursquareCategoryId: String?
    var googlePlacesId: String? = nil
    var googlePlacesCategoryId: String? = nil
    var yelpId: String? = nil
    var yelpCategoryId: String? = nil
    var applePlaceId: String? = nil
    var appleCategoryId: String? = nil
    var osmNodeId: String? = nil
    var osmCategoryId: String? = nil
    var herePlaceId: String? = nil
    var hereCategoryId: String? = nil
    var gaodePlaceId: String? = nil
    var gaodeCategoryId: String? = nil
    let previousIds: [String?]?
    let lastVisited: Date?
    let isFavorite: Bool?
    let customIcon: String?
    let elevation: Double?
    var perimeterPolygonPoints: [Center]? = nil
    var isActive: Bool? = true

    init(
        placeId: String,
        name: String,
        center: Center,
        radius: Double,
        streetAddress: String? = nil,
        secondsFromGMT: Int? = nil,
        lastSaved: String? = nil,
        facebookPlaceId: String? = nil,
        mapboxPlaceId: String? = nil,
        mapboxCategoryId: String? = nil,
        foursquareVenueId: String? = nil,
        foursquareCategoryId: String? = nil,
        googlePlacesId: String? = nil,
        googlePlacesCategoryId: String? = nil,
        yelpId: String? = nil,
        yelpCategoryId: String? = nil,
        applePlaceId: String? = nil,
        appleCategoryId: String? = nil,
        osmNodeId: String? = nil,
        osmCategoryId: String? = nil,
        herePlaceId: String? = nil,
        hereCategoryId: String? = nil,
        gaodePlaceId: String? = nil,
        gaodeCategoryId: String? = nil,
        previousIds: [String?]? = nil,
        lastVisited: Date? = nil,
        isFavorite: Bool? = nil,
        customIcon: String? = nil,
        elevation: Double? = nil,
        perimeterPolygonPoints: [Center]? = nil,
        isActive: Bool? = true
    ) {
        self.placeId = placeId
        self.name = name
        self.center = center
        self.radius = radius
        self.streetAddress = streetAddress
        self.secondsFromGMT = secondsFromGMT
        self.lastSaved = lastSaved
        self.facebookPlaceId = facebookPlaceId
        self.mapboxPlaceId = mapboxPlaceId
        self.mapboxCategoryId = mapboxCategoryId
        self.foursquareVenueId = foursquareVenueId
        self.foursquareCategoryId = foursquareCategoryId
        self.googlePlacesId = googlePlacesId
        self.googlePlacesCategoryId = googlePlacesCategoryId
        self.yelpId = yelpId
        self.yelpCategoryId = yelpCategoryId
        self.applePlaceId = applePlaceId
        self.appleCategoryId = appleCategoryId
        self.osmNodeId = osmNodeId
        self.osmCategoryId = osmCategoryId
        self.herePlaceId = herePlaceId
        self.hereCategoryId = hereCategoryId
        self.gaodePlaceId = gaodePlaceId
        self.gaodeCategoryId = gaodeCategoryId
        self.previousIds = previousIds
        self.lastVisited = lastVisited
        self.isFavorite = isFavorite
        self.customIcon = customIcon
        self.elevation = elevation
        self.perimeterPolygonPoints = perimeterPolygonPoints
        self.isActive = isActive
    }
    var id: String { placeId }
    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: center.latitude, longitude: center.longitude)
    }


    struct EditableCopy {
        var placeId: String
        var name: String
        var center: Center
        var radius: Double
        var streetAddress: String?
        var secondsFromGMT: Int?
        var lastSaved: String?
        var facebookPlaceId: String?
        var mapboxPlaceId: String?
        var mapboxCategoryId: String?
        var foursquareVenueId: String?
        var foursquareCategoryId: String?
        var googlePlacesId: String?
        var googlePlacesCategoryId: String?
        var yelpId: String?
        var yelpCategoryId: String?
        var applePlaceId: String?
        var appleCategoryId: String?
        var osmNodeId: String?
        var osmCategoryId: String?
        var herePlaceId: String?
        var hereCategoryId: String?
        var gaodePlaceId: String?
        var gaodeCategoryId: String?
        var previousIds: [String?]?
        var lastVisited: Date?
        var isFavorite: Bool?
        var customIcon: String?
        var elevation: Double?
        var perimeterPolygonPoints: [Center]?
        var isActive: Bool?

        init(from place: Place) {
            self.placeId = place.placeId
            self.name = place.name
            self.center = place.center
            self.radius = place.radius
            self.streetAddress = place.streetAddress
            self.secondsFromGMT = place.secondsFromGMT
            self.lastSaved = place.lastSaved
            self.facebookPlaceId = place.facebookPlaceId
            self.mapboxPlaceId = place.mapboxPlaceId
            self.mapboxCategoryId = place.mapboxCategoryId
            self.foursquareVenueId = place.foursquareVenueId
            self.foursquareCategoryId = place.foursquareCategoryId
            self.googlePlacesId = place.googlePlacesId
            self.googlePlacesCategoryId = place.googlePlacesCategoryId
            self.yelpId = place.yelpId
            self.yelpCategoryId = place.yelpCategoryId
            self.applePlaceId = place.applePlaceId
            self.appleCategoryId = place.appleCategoryId
            self.osmNodeId = place.osmNodeId
            self.osmCategoryId = place.osmCategoryId
            self.herePlaceId = place.herePlaceId
            self.hereCategoryId = place.hereCategoryId
            self.gaodePlaceId = place.gaodePlaceId
            self.gaodeCategoryId = place.gaodeCategoryId
            self.previousIds = place.previousIds
            self.lastVisited = place.lastVisited
            self.isFavorite = place.isFavorite
            self.customIcon = place.customIcon
            self.elevation = place.elevation
            self.perimeterPolygonPoints = place.perimeterPolygonPoints
            self.isActive = place.isActive ?? true
        }
        
        func toPlace() -> Place {
            Place(
                placeId: placeId,
                name: name,
                center: center,
                radius: radius,
                streetAddress: streetAddress,
                secondsFromGMT: secondsFromGMT,
                lastSaved: lastSaved,
                facebookPlaceId: facebookPlaceId,
                mapboxPlaceId: mapboxPlaceId,
                mapboxCategoryId: mapboxCategoryId,
                foursquareVenueId: foursquareVenueId,
                foursquareCategoryId: foursquareCategoryId,
                googlePlacesId: googlePlacesId,
                googlePlacesCategoryId: googlePlacesCategoryId,
                yelpId: yelpId,
                yelpCategoryId: yelpCategoryId,
                applePlaceId: applePlaceId,
                appleCategoryId: appleCategoryId,
                osmNodeId: osmNodeId,
                osmCategoryId: osmCategoryId,
                herePlaceId: herePlaceId,
                hereCategoryId: hereCategoryId,
                gaodePlaceId: gaodePlaceId,
                gaodeCategoryId: gaodeCategoryId,
                previousIds: previousIds,
                lastVisited: lastVisited,
                isFavorite: isFavorite,
                customIcon: customIcon,
                elevation: elevation,
                perimeterPolygonPoints: perimeterPolygonPoints,
                isActive: isActive
            )
        }
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(placeId)
    }
}


extension Place {
    var centerCoordinate: CLLocationCoordinate2D {
        return CLLocationCoordinate2D(latitude: center.latitude, longitude: center.longitude)
    }
    var boundingRect: BoundingRect {
        let radiusDegrees = radius / 111320.0 // Approximate conversion from meters to degrees latitude
        let minLat = center.latitude - radiusDegrees
        let maxLat = center.latitude + radiusDegrees
        let minLon = center.longitude - radiusDegrees / cos(center.latitude * .pi / 180)
        let maxLon = center.longitude + radiusDegrees / cos(center.latitude * .pi / 180)
        return BoundingRect(minLat: minLat, maxLat: maxLat, minLon: minLon, maxLon: maxLon)
    }
}

struct Center: Codable, Equatable {
    let latitude: Double
    let longitude: Double
}

struct BoundingRect {
    let minLat: Double
    let maxLat: Double
    let minLon: Double
    let maxLon: Double
}

protocol GPXPointProtocol {
    var latitude: Double? { get }
    var longitude: Double? { get }
    var time: Date? { get }
}

extension GPXWaypoint: GPXPointProtocol {}

class ManagePlacesViewModel: ObservableObject {
    @Published var places: [Place] = []
    
    init() {
        #if DEBUG
        if ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1" {
            self.places = Place.previewPlaces
            return
        }
        #endif
        loadPlaces()
    }
    
    init(places: [Place]) {
        self.places = places
    }
    
    func loadPlaces() {
        #if DEBUG
        if ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] != "1" {
            places = PlaceManager.shared.getAllPlaces()
        }
        #else
        places = PlaceManager.shared.getAllPlaces()
        #endif
    }

    // Single source of truth for preview data
    static var preview: ManagePlacesViewModel {
        let viewModel = ManagePlacesViewModel()
        viewModel.places = Place.previewPlaces
        return viewModel
    }
}

extension String {
    func trim() -> String {
        return self.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func parsedDecimalDouble() -> Double? {
        let normalized = self
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: ".")
        guard !normalized.isEmpty, let value = Double(normalized), value.isFinite else {
            return nil
        }
        return value
    }
}

extension Double {
    func roundedTo5DecimalPlaces() -> Double {
        let divisor = pow(10.0, Double(5))
        return (self * divisor).rounded() / divisor
    }
}

struct TimerEntry: Identifiable, Sendable {
    let id: String
    let duration: TimeInterval
    let parent: String?
    
    init(operation: String, duration: TimeInterval, parent: String? = nil) {
        self.id = operation
        self.duration = duration
        self.parent = parent
    }
}

class PerformanceTimer {
    private struct Measurement {
        let duration: TimeInterval
        let parent: String?
    }
    
    private var measurements: [String: Measurement] = [:]
    
    func addTime(_ operation: String, _ duration: TimeInterval, parent: String? = nil) {
        measurements[operation] = Measurement(duration: duration + (measurements[operation]?.duration ?? 0), parent: parent)
    }
    
    var entries: [TimerEntry] {
        measurements.map { TimerEntry(operation: $0.key, duration: $0.value.duration, parent: $0.value.parent) }
            .sorted { $0.duration > $1.duration }
    }
}

extension Place {
    static let previewPlaces: [Place] = [
        Place(placeId: "1", 
             name: "Central Park", 
             center: Center(latitude: 40.785091, longitude: -73.968285), 
             radius: 200, 
             streetAddress: "New York, NY", 
             secondsFromGMT: -18000, 
             lastSaved: "2024-10-18", 
             elevation: 45.0),
        Place(placeId: "2", 
             name: "Golden Gate Park", 
             center: Center(latitude: 37.769421, longitude: -122.486214), 
             radius: 300, 
             streetAddress: "San Francisco, CA", 
             secondsFromGMT: -28800, 
             lastSaved: "2024-10-19", 
             facebookPlaceId: "goldengatepark.sanfrancisco", 
             foursquareVenueId: "445e36bff964a520fb321fe3", 
             foursquareCategoryId: "16032"),
        Place(placeId: "3", 
             name: "Golden Gate Park", 
             center: Center(latitude: 37.769421, longitude: -122.486314), 
             radius: 200, 
             streetAddress: "San Francisco, CA", 
             secondsFromGMT: -28800, 
             lastSaved: "2024-10-19", 
             facebookPlaceId: "goldengatepark.sanfrancisco", 
             foursquareVenueId: "445e36bff964a520fb321fe3", 
             foursquareCategoryId: "16032", 
             elevation: 30.5)
    ]
    
    static let previewPlace: Place = previewPlaces[0]
}

extension TimelineObject {
    var stableId: String {
        let typeStr = type == .waypoint ? "w" : "t"
        let timeStr = startDate != nil ? "\(Int(startDate!.timeIntervalSince1970))" : "nil"
        let coordStr: String
        if let firstCoord = identifiableCoordinates.first?.coordinates.first {
            coordStr = String(format: "-%.5f_%.5f", firstCoord.latitude, firstCoord.longitude)
        } else {
            coordStr = ""
        }
        return "\(typeStr)-\(timeStr)\(coordStr)"
    }
}

struct GPXGroupDefinition: Codable, Equatable, Hashable, Identifiable {
    let id: String
    var name: String?
    var icon: String?
}

enum TimelineGroupSource: Equatable, Hashable {
    case saved(groupId: String, name: String?, icon: String?)
    case automatic

    var isSaved: Bool {
        if case .saved = self { return true }
        return false
    }

    var savedGroupId: String? {
        if case .saved(let groupId, _, _) = self { return groupId }
        return nil
    }

    var savedGroupName: String? {
        if case .saved(_, let name, _) = self { return name }
        return nil
    }

    var savedGroupIcon: String? {
        if case .saved(_, _, let icon) = self { return icon }
        return nil
    }
}

enum TimelineDisplayItem: Identifiable {
    case single(TimelineObject)
    case groupHeader(id: String, uuid: UUID, source: TimelineGroupSource, items: [TimelineObject], isExpanded: Bool)
    case groupChild(TimelineObject)

    var id: String {
        switch self {
        case .single(let obj): return "s-\(obj.stableId)"
        case .groupHeader(let id, _, _, _, _): return "g-\(id)"
        case .groupChild(let obj): return "c-\(obj.stableId)"
        }
    }
}

struct TimelinePhoto: Identifiable, Sendable {
    let id: String
    let pixelWidth: Int
    let pixelHeight: Int
    let isVideo: Bool
    let duration: TimeInterval
    let creationDate: Date

    var aspectRatio: CGFloat {
        CGFloat(max(pixelWidth, 1)) / CGFloat(max(pixelHeight, 1))
    }

    init(id: String, pixelWidth: Int, pixelHeight: Int, isVideo: Bool = false, duration: TimeInterval = 0, creationDate: Date = Date()) {
        self.id = id
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.isVideo = isVideo
        self.duration = duration
        self.creationDate = creationDate
    }
}

struct TimelinePhotoSheet: Identifiable {
    let id = UUID()
    let photos: [TimelinePhoto]
    let initialPhotoID: String?

    init(photos: [TimelinePhoto], initialPhotoID: String? = nil) {
        self.photos = photos
        self.initialPhotoID = initialPhotoID
    }
}

enum TimelinePhotoLog {
    static let context = "TimelinePhotos"

    static func dateString(_ date: Date) -> String {
        dateFormatter.string(from: date)
    }

    static func intervalString(_ interval: DateInterval) -> String {
        "\(dateString(interval.start)) -> \(dateString(interval.end)) (\(Int(interval.duration))s)"
    }

    static func shortKey(_ key: String) -> String {
        String(key.prefix(18))
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss ZZZZZ"
        return formatter
    }()
}

// MARK: - Activity Rule Engine Models

enum LogicalOperator: String, Codable, CaseIterable, Identifiable {
    case and = "AND"
    case or = "OR"
    var id: String { rawValue }
}

enum ComparisonOperator: String, Codable, CaseIterable, Identifiable {
    case lessThan = "Less than"
    case moreThan = "More than"
    case between = "Between"
    var id: String { rawValue }
}

enum RuleConditionType: String, Codable, CaseIterable, Identifiable {
    case startingPlace = "Starting place is"
    case endingPlace = "Ending place is"
    case speed = "Speed (km/h)"
    case pointsCount = "Points count"
    case overWaterPercent = "Over water %"
    case iosActivityType = "iOS Activity Type %"
    case totalDistance = "Total distance (m)"
    case totalSteps = "Total steps"
    case totalElevation = "Total elevation gain (m)"
    case elevation = "Elevation (m)"
    case distanceFromPlace = "% points from place"
    
    var id: String { rawValue }
    
    var requiresComparison: Bool {
        switch self {
        case .startingPlace, .endingPlace, .iosActivityType:
            return false
        default:
            return true
        }
    }
}

enum SpeedCalculationType: String, Codable, CaseIterable, Identifiable {
    case average = "Average"
    case median = "Median"
    var id: String { rawValue }
}

struct RuleCondition: Identifiable, Codable, Hashable {
    var id = UUID()
    var logicalOperator: LogicalOperator
    var conditionType: RuleConditionType
    var comparisonOperator: ComparisonOperator?
    var value1: String
    var value2: String?
    var value3: String?
    var value4: String?
    var speedCalculationType: SpeedCalculationType? = .average
}

struct SplitRule: Identifiable, Codable, Hashable {
    var id = UUID()
    var activityType: String
    var minimumPoints: Int
    var minimumPointsToStop: Int = 0
    var minimumConfidence: String
    var isActive: Bool = true
}

struct ActivityRule: Identifiable, Codable, Hashable {
    var id = UUID()
    var name: String
    var resultingActivityType: String
    var conditions: [RuleCondition]
    var isActive: Bool = true
}
