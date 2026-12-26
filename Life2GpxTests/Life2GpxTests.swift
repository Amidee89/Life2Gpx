//
//  Life2GpxTests.swift
//  Life2GpxTests
//
//  Created by Marco Carandente on 28.1.2024.
//

import XCTest
import CoreGPX
import CoreLocation
import SwiftUI
@testable import Life2Gpx

final class Life2GpxTests: XCTestCase {

    override func setUpWithError() throws {
        // Put setup code here. This method is called before the invocation of each test method in the class.
    }

    override func tearDownWithError() throws {
        // Put teardown code here. This method is called after the invocation of each test method in the class.
    }

    func testExample() throws {
        // This is an example of a functional test case.
        // Use XCTAssert and related functions to verify your tests produce the correct results.
        // Any test you write for XCTest can be annotated as throws and async.
        // Mark your test throws to produce an unexpected failure when your test encounters an uncaught error.
        // Mark your test async to allow awaiting for asynchronous code to complete. Check the results with assertions afterwards.
    }

    func testPerformanceExample() throws {
        // This is an example of a performance test case.
        self.measure {
            // Put the code you want to measure the time of here.
        }
    }

    func testAutomaticTrackMergerMergesUnknownTrackAtInclusivePointLimit() {
        let start = Date(timeIntervalSince1970: 1_000)
        let unknownTrack = makeTrack(type: nil, pointCount: 2, startingAt: start)
        let knownTrack = makeTrack(type: "automotive", pointCount: 3, startingAt: start.addingTimeInterval(10))
        var tracks = [unknownTrack, knownTrack]

        let result = AutomaticTrackMerger.mergePreviousUnknownTrackIfEligible(
            tracks: &tracks,
            waypoints: [makeWaypoint(at: start.addingTimeInterval(-10))],
            maximumUnknownPoints: 2,
            minimumKnownPoints: 3
        )

        XCTAssertNotNil(result)
        XCTAssertEqual(tracks.count, 1)
        XCTAssertEqual(tracks[0].type, "automotive")
        XCTAssertEqual(tracks[0].segments.flatMap(\.points).count, 5)
        XCTAssertEqual(tracks[0].segments.first?.points.first?.time, start)
    }

    func testAutomaticTrackMergerWaitsForKnownTrackMinimum() {
        let start = Date(timeIntervalSince1970: 1_000)
        var tracks = [
            makeTrack(type: "unknown", pointCount: 2, startingAt: start),
            makeTrack(type: "walking", pointCount: 2, startingAt: start.addingTimeInterval(10))
        ]

        let result = AutomaticTrackMerger.mergePreviousUnknownTrackIfEligible(
            tracks: &tracks,
            waypoints: [],
            maximumUnknownPoints: 2,
            minimumKnownPoints: 3
        )

        XCTAssertNil(result)
        XCTAssertEqual(tracks.count, 2)
    }

    func testAutomaticTrackMergerKeepsUnknownTrackAboveMaximum() {
        let start = Date(timeIntervalSince1970: 1_000)
        var tracks = [
            makeTrack(type: "Unknown", pointCount: 3, startingAt: start),
            makeTrack(type: "cycling", pointCount: 4, startingAt: start.addingTimeInterval(10))
        ]

        let result = AutomaticTrackMerger.mergePreviousUnknownTrackIfEligible(
            tracks: &tracks,
            waypoints: [],
            maximumUnknownPoints: 2,
            minimumKnownPoints: 4
        )

        XCTAssertNil(result)
        XCTAssertEqual(tracks.count, 2)
    }

    func testAutomaticTrackMergerDoesNotMergeAcrossWaypoint() {
        let start = Date(timeIntervalSince1970: 1_000)
        var tracks = [
            makeTrack(type: nil, pointCount: 2, startingAt: start),
            makeTrack(type: "running", pointCount: 4, startingAt: start.addingTimeInterval(10))
        ]

        let result = AutomaticTrackMerger.mergePreviousUnknownTrackIfEligible(
            tracks: &tracks,
            waypoints: [makeWaypoint(at: start.addingTimeInterval(5))],
            maximumUnknownPoints: 2,
            minimumKnownPoints: 4
        )

        XCTAssertNil(result)
        XCTAssertEqual(tracks.count, 2)
    }

    func testAutomotiveDefaultRuleSpeedCondition() {
        let rules = ActivityRulesManager.shared.rules
        guard let automotiveRule = rules.first(where: { $0.resultingActivityType == "automotive" }) else {
            XCTFail("Automotive rule not found")
            return
        }
        
        let speedCondition = automotiveRule.conditions.first(where: { $0.conditionType == .speed })
        XCTAssertNotNil(speedCondition, "Automotive rule should have a speed condition")
        XCTAssertEqual(speedCondition?.comparisonOperator, .lessThan)
        XCTAssertEqual(speedCondition?.value1, "150")
    }

    func testNotifyOfSavedUnknownTrackTypesDefault() {
        XCTAssertTrue(SettingsManager.shared.notifyOfSavedUnknownTrackTypes)
    }

    func testNotificationManagerIsUnknownTrack() {
        let nilTrack = makeTrack(type: nil, pointCount: 1, startingAt: Date())
        XCTAssertTrue(NotificationManager.isUnknownTrack(nilTrack))

        let emptyTrack = makeTrack(type: "", pointCount: 1, startingAt: Date())
        XCTAssertTrue(NotificationManager.isUnknownTrack(emptyTrack))

        let whitespaceTrack = makeTrack(type: "   ", pointCount: 1, startingAt: Date())
        XCTAssertTrue(NotificationManager.isUnknownTrack(whitespaceTrack))

        let unknownTrack = makeTrack(type: "unknown", pointCount: 1, startingAt: Date())
        XCTAssertTrue(NotificationManager.isUnknownTrack(unknownTrack))

        let unknownUpperTrack = makeTrack(type: "UNKNOWN", pointCount: 1, startingAt: Date())
        XCTAssertTrue(NotificationManager.isUnknownTrack(unknownUpperTrack))

        let knownTrack = makeTrack(type: "walking", pointCount: 1, startingAt: Date())
        XCTAssertFalse(NotificationManager.isUnknownTrack(knownTrack))

        let cyclingTrack = makeTrack(type: "cycling", pointCount: 1, startingAt: Date())
        XCTAssertFalse(NotificationManager.isUnknownTrack(cyclingTrack))

        let scooterTrack = makeTrack(type: "scooter", pointCount: 1, startingAt: Date())
        XCTAssertFalse(NotificationManager.isUnknownTrack(scooterTrack))

        let motorcycleTrack = makeTrack(type: "motorcycle", pointCount: 1, startingAt: Date())
        XCTAssertFalse(NotificationManager.isUnknownTrack(motorcycleTrack))
    }

    func testBasicTrackTypesIncludeScooterAndMotorcycleInOrder() {
        let basicTypes = PreferencesManager.shared.trackTypes.filter { $0.category == .basic }
        let basicIds = basicTypes.map { $0.id.lowercased() }
        
        XCTAssertTrue(basicIds.contains("scooter"), "Basic track types should contain scooter")
        XCTAssertTrue(basicIds.contains("motorcycle"), "Basic track types should contain motorcycle")

        guard let cyclingIndex = basicIds.firstIndex(of: "cycling"),
              let scooterIndex = basicIds.firstIndex(of: "scooter"),
              let automotiveIndex = basicIds.firstIndex(of: "automotive"),
              let motorcycleIndex = basicIds.firstIndex(of: "motorcycle") else {
            XCTFail("Missing basic track types")
            return
        }

        XCTAssertEqual(scooterIndex, cyclingIndex + 1, "Scooter should be immediately after cycling")
        XCTAssertEqual(motorcycleIndex, automotiveIndex + 1, "Motorcycle should be immediately after automotive")
    }

    func testCalculateDuration() {
        let base = Date(timeIntervalSince1970: 1_000_000)

        // Under 1 minute
        XCTAssertEqual(calculateDuration(from: base, to: base), "0m 0s")
        XCTAssertEqual(calculateDuration(from: base, to: base.addingTimeInterval(1)), "0m 1s")
        XCTAssertEqual(calculateDuration(from: base, to: base.addingTimeInterval(45)), "0m 45s")
        XCTAssertEqual(calculateDuration(from: base, to: base.addingTimeInterval(59)), "0m 59s")

        // 1 minute to under 60 minutes
        XCTAssertEqual(calculateDuration(from: base, to: base.addingTimeInterval(60)), "1m")
        XCTAssertEqual(calculateDuration(from: base, to: base.addingTimeInterval(75)), "1m")
        XCTAssertEqual(calculateDuration(from: base, to: base.addingTimeInterval(300)), "5m")
        XCTAssertEqual(calculateDuration(from: base, to: base.addingTimeInterval(3599)), "59m")

        // 60 minutes and above
        XCTAssertEqual(calculateDuration(from: base, to: base.addingTimeInterval(3600)), "1h 0m")
        XCTAssertEqual(calculateDuration(from: base, to: base.addingTimeInterval(3660)), "1h 1m")
        XCTAssertEqual(calculateDuration(from: base, to: base.addingTimeInterval(7320)), "2h 2m")
    }

    func testNextMidnightSchedulingCalculation() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Helsinki")!

        // Normal day: 23:57 -> next day 00:00:10 (190 seconds later)
        var components = DateComponents(year: 2026, month: 8, day: 23, hour: 23, minute: 57, second: 0)
        let now = calendar.date(from: components)!
        let fireDate = MidnightRolloverPolicy.nextMidnightTriggerDate(after: now, gracePeriod: 10, calendar: calendar)!
        XCTAssertEqual(fireDate.timeIntervalSince(now), 190, accuracy: 0.001)

        let fireComponents = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: fireDate)
        XCTAssertEqual(fireComponents.year, 2026)
        XCTAssertEqual(fireComponents.month, 8)
        XCTAssertEqual(fireComponents.day, 24)
        XCTAssertEqual(fireComponents.hour, 0)
        XCTAssertEqual(fireComponents.minute, 0)
        XCTAssertEqual(fireComponents.second, 10)

        // DST spring-forward (23-hour day in Helsinki: 2026-03-29)
        components = DateComponents(year: 2026, month: 3, day: 29, hour: 0, minute: 0, second: 10)
        let dstStart = calendar.date(from: components)!
        let dstNext = MidnightRolloverPolicy.nextMidnightTriggerDate(after: dstStart, gracePeriod: 10, calendar: calendar)!
        XCTAssertEqual(dstNext.timeIntervalSince(dstStart), 23 * 3600, accuracy: 0.001)

        // DST fall-back (25-hour day in Helsinki: 2026-10-25)
        components = DateComponents(year: 2026, month: 10, day: 25, hour: 0, minute: 0, second: 10)
        let fallStart = calendar.date(from: components)!
        let fallNext = MidnightRolloverPolicy.nextMidnightTriggerDate(after: fallStart, gracePeriod: 10, calendar: calendar)!
        XCTAssertEqual(fallNext.timeIntervalSince(fallStart), 25 * 3600, accuracy: 0.001)
    }

    func testMidnightRolloverPolicyDecisionsAndClamping() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!

        let yesterdayMidnight = calendar.date(from: DateComponents(year: 2026, month: 8, day: 23, hour: 0, minute: 0, second: 10))!
        let gracePeriodTime = calendar.date(from: DateComponents(year: 2026, month: 8, day: 24, hour: 0, minute: 0, second: 4))!
        let afterGraceTime = calendar.date(from: DateComponents(year: 2026, month: 8, day: 24, hour: 0, minute: 0, second: 12))!

        // Inside grace period -> defer rather than write duplicate "No PreviousLocation"
        XCTAssertEqual(
            MidnightRolloverPolicy.evaluateLocationArrival(
                now: gracePeriodTime,
                lastMidnightUpdateDate: yesterdayMidnight,
                isInProgress: false,
                gracePeriod: 10,
                calendar: calendar
            ),
            .withinGracePeriod
        )

        // Past grace period -> force midnight update
        XCTAssertEqual(
            MidnightRolloverPolicy.evaluateLocationArrival(
                now: afterGraceTime,
                lastMidnightUpdateDate: yesterdayMidnight,
                isInProgress: false,
                gracePeriod: 10,
                calendar: calendar
            ),
            .shouldForce
        )

        // While midnight update is in flight -> defer
        XCTAssertEqual(
            MidnightRolloverPolicy.evaluateLocationArrival(
                now: afterGraceTime,
                lastMidnightUpdateDate: yesterdayMidnight,
                isInProgress: true,
                gracePeriod: 10,
                calendar: calendar
            ),
            .inProgress
        )

        // Already succeeded today -> allow normal tracking
        XCTAssertEqual(
            MidnightRolloverPolicy.evaluateLocationArrival(
                now: afterGraceTime,
                lastMidnightUpdateDate: afterGraceTime,
                isInProgress: false,
                gracePeriod: 10,
                calendar: calendar
            ),
            .alreadyDoneToday
        )

        // Waypoint clamping: stale yesterday timestamp clamped to start of saveDate's day
        let staleYesterday = calendar.date(from: DateComponents(year: 2026, month: 8, day: 23, hour: 23, minute: 57, second: 0))!
        let startOfDay = calendar.startOfDay(for: afterGraceTime)

        let midnightTime = MidnightRolloverPolicy.clampedWaypointTime(
            rawTimestamp: staleYesterday,
            saveDate: afterGraceTime,
            isMidnightUpdate: true,
            calendar: calendar
        )
        XCTAssertEqual(midnightTime, afterGraceTime)

        let clampedTime = MidnightRolloverPolicy.clampedWaypointTime(
            rawTimestamp: staleYesterday,
            saveDate: afterGraceTime,
            isMidnightUpdate: false,
            calendar: calendar
        )
        XCTAssertEqual(clampedTime, startOfDay)
    }

    func testTrackingStartupLatestAnchorAndBootstrapResolution() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        let earlyTrack = makeTrack(type: "walking", pointCount: 2, startingAt: t0.addingTimeInterval(-300))
        let homeWaypoint = GPXWaypoint(latitude: 60.1699, longitude: 24.9384)
        homeWaypoint.time = t0
        GPXUtils.updateExtension(for: homeWaypoint, with: [GPXExtensionKey.placeId.rawValue: "home_place_1"])

        // 1) Waypoint more recent than track -> stationary anchor with PlaceId
        let anchorAfterHome = TrackingStartupPolicy.latestAnchor(waypoints: [homeWaypoint], tracks: [earlyTrack])
        XCTAssertEqual(anchorAfterHome?.type, .stationary)
        XCTAssertEqual(anchorAfterHome?.placeId, "home_place_1")
        XCTAssertEqual(anchorAfterHome?.timestamp, t0)

        // GPX must override stale UserDefaults claiming .moving
        let staleMovingAnchor = PersistedTrackingAnchor(
            latitude: 60.17,
            longitude: 24.94,
            timestamp: t0.addingTimeInterval(-60),
            type: .moving,
            placeId: nil
        )
        let stationaryResolution = TrackingStartupPolicy.resolveBootstrapState(
            latestGPXAnchor: anchorAfterHome,
            persistedAnchor: staleMovingAnchor,
            persistedLastUpdateType: .moving
        )
        XCTAssertEqual(stationaryResolution.mode, .stationary)
        XCTAssertEqual(stationaryResolution.anchor, anchorAfterHome)
        XCTAssertTrue(stationaryResolution.shouldStartStationaryStepsTimer)
        XCTAssertFalse(stationaryResolution.shouldArmStationaryTimer)

        // 2) Track more recent than waypoint -> moving anchor, arm stationary timer on restart
        let laterTrack = makeTrack(type: "automotive", pointCount: 2, startingAt: t0.addingTimeInterval(120))
        let movingAnchor = TrackingStartupPolicy.latestAnchor(waypoints: [homeWaypoint], tracks: [laterTrack])
        XCTAssertEqual(movingAnchor?.type, .moving)
        XCTAssertNil(movingAnchor?.placeId)

        let movingResolution = TrackingStartupPolicy.resolveBootstrapState(
            latestGPXAnchor: movingAnchor,
            persistedAnchor: nil,
            persistedLastUpdateType: .stationary
        )
        XCTAssertEqual(movingResolution.mode, .moving)
        XCTAssertTrue(movingResolution.shouldArmStationaryTimer)
        XCTAssertFalse(movingResolution.shouldStartStationaryStepsTimer)

        // 3) One-time visit ("-1") must NOT be resolved via placeIdLookup; missing PlaceId SHOULD resolve
        let oneTimeWp = GPXWaypoint(latitude: 60.17, longitude: 24.94)
        oneTimeWp.time = t0
        GPXUtils.updateExtension(for: oneTimeWp, with: [GPXExtensionKey.placeId.rawValue: "-1"])
        var lookupCalled = false
        let oneTimeAnchor = TrackingStartupPolicy.latestAnchor(
            waypoints: [oneTimeWp],
            tracks: [],
            placeIdLookup: { _ in
                lookupCalled = true
                return "home_place_1"
            }
        )
        XCTAssertFalse(lookupCalled, "Sentinel PlaceId -1 must not trigger fallback PlaceManager lookup")
        XCTAssertNil(oneTimeAnchor?.placeId)

        let unmatchedWp = GPXWaypoint(latitude: 60.17, longitude: 24.94)
        unmatchedWp.time = t0
        let lookedUpAnchor = TrackingStartupPolicy.latestAnchor(
            waypoints: [unmatchedWp],
            tracks: [],
            placeIdLookup: { _ in "home_place_1" }
        )
        XCTAssertEqual(lookedUpAnchor?.placeId, "home_place_1")

        // 4) Empty GPX defaults to stationary when no persisted state exists
        let emptyResolution = TrackingStartupPolicy.resolveBootstrapState(
            latestGPXAnchor: nil,
            persistedAnchor: nil,
            persistedLastUpdateType: nil
        )
        XCTAssertNil(emptyResolution.anchor)
        XCTAssertEqual(emptyResolution.mode, .stationary)
        XCTAssertTrue(emptyResolution.shouldStartStationaryStepsTimer)
        XCTAssertFalse(emptyResolution.shouldArmStationaryTimer)
    }

    func testTrackingStartupStaleCachedFixRejection() {
        let now = Date(timeIntervalSince1970: 1_700_000_600)
        let savedAt = now.addingTimeInterval(-300) // 5 minutes ago

        // Cached fix from before or equal to last saved waypoint -> stale
        XCTAssertTrue(TrackingStartupPolicy.isStaleCachedFix(
            locationTimestamp: savedAt.addingTimeInterval(-10),
            lastSavedTimestamp: savedAt,
            now: now
        ))
        XCTAssertTrue(TrackingStartupPolicy.isStaleCachedFix(
            locationTimestamp: savedAt,
            lastSavedTimestamp: savedAt,
            now: now
        ))

        // Fresh fix strictly after last saved waypoint -> valid
        XCTAssertFalse(TrackingStartupPolicy.isStaleCachedFix(
            locationTimestamp: savedAt.addingTimeInterval(1),
            lastSavedTimestamp: savedAt,
            now: now
        ))

        // Future-edited waypoint (> now) must NOT lock out current fixes
        XCTAssertFalse(TrackingStartupPolicy.isStaleCachedFix(
            locationTimestamp: now,
            lastSavedTimestamp: now.addingTimeInterval(3600),
            now: now
        ))

        // Nil lastSavedTimestamp -> valid
        XCTAssertFalse(TrackingStartupPolicy.isStaleCachedFix(
            locationTimestamp: now,
            lastSavedTimestamp: nil,
            now: now
        ))
    }

    func testTrackingStartupStickyPlaceAndEmptyDayClassification() {
        // Sticky place suppresses indoor drift while stationary at Home
        XCTAssertTrue(TrackingStartupPolicy.shouldSuppressMovementInsideStationaryPlace(
            isStationaryMode: true,
            stationaryPlaceId: "home_1",
            matchingPlaceIdsAtNewLocation: ["home_1"],
            locationSpeed: -1,
            speedAccuracy: -1,
            motion: MotionActivitySnapshot(stationary: true, confidence: .high)
        ))

        // Leaving Home perimeter allows movement immediately
        XCTAssertFalse(TrackingStartupPolicy.shouldSuppressMovementInsideStationaryPlace(
            isStationaryMode: true,
            stationaryPlaceId: "home_1",
            matchingPlaceIdsAtNewLocation: ["street_cafe"],
            locationSpeed: 1.2,
            speedAccuracy: 0.5,
            motion: MotionActivitySnapshot(walking: true, confidence: .high)
        ))

        // High-speed / vehicle departure inside a large place (e.g., airport/campus) is NOT suppressed
        XCTAssertFalse(TrackingStartupPolicy.shouldSuppressMovementInsideStationaryPlace(
            isStationaryMode: true,
            stationaryPlaceId: "airport_1",
            matchingPlaceIdsAtNewLocation: ["airport_1"],
            locationSpeed: 8.0,
            speedAccuracy: 1.0,
            motion: nil
        ))
        XCTAssertFalse(TrackingStartupPolicy.shouldSuppressMovementInsideStationaryPlace(
            isStationaryMode: true,
            stationaryPlaceId: "airport_1",
            matchingPlaceIdsAtNewLocation: ["airport_1"],
            locationSpeed: -1,
            speedAccuracy: -1,
            motion: MotionActivitySnapshot(automotive: true, confidence: .high)
        ))

        // Sentinel "-1" or moving mode never suppresses
        XCTAssertFalse(TrackingStartupPolicy.shouldSuppressMovementInsideStationaryPlace(
            isStationaryMode: true,
            stationaryPlaceId: "-1",
            matchingPlaceIdsAtNewLocation: ["-1"],
            locationSpeed: 0,
            speedAccuracy: 0,
            motion: nil
        ))
        XCTAssertFalse(TrackingStartupPolicy.shouldSuppressMovementInsideStationaryPlace(
            isStationaryMode: false,
            stationaryPlaceId: "home_1",
            matchingPlaceIdsAtNewLocation: ["home_1"],
            locationSpeed: 0,
            speedAccuracy: 0,
            motion: nil
        ))

        // Empty-day cold start: sitting at Home -> .stationary (even if persistedLastUpdateType was .moving)
        XCTAssertEqual(
            TrackingStartupPolicy.initialUpdateTypeForEmptyDay(
                isInsideKnownPlace: true,
                persistedLastUpdateType: .moving,
                locationSpeed: -1,
                horizontalAccuracy: 15,
                motion: nil
            ),
            .stationary
        )

        // Empty-day cold start: unknown spot, stationary / no motion -> .stationary
        XCTAssertEqual(
            TrackingStartupPolicy.initialUpdateTypeForEmptyDay(
                isInsideKnownPlace: false,
                persistedLastUpdateType: nil,
                locationSpeed: 0.2,
                horizontalAccuracy: 10,
                motion: MotionActivitySnapshot(stationary: true, confidence: .medium)
            ),
            .stationary
        )

        // Empty-day cold start: confident walking or accurate speed >= 1.5 m/s -> .moving
        XCTAssertEqual(
            TrackingStartupPolicy.initialUpdateTypeForEmptyDay(
                isInsideKnownPlace: false,
                persistedLastUpdateType: .stationary,
                locationSpeed: -1,
                horizontalAccuracy: 15,
                motion: MotionActivitySnapshot(walking: true, confidence: .high)
            ),
            .moving
        )
        XCTAssertEqual(
            TrackingStartupPolicy.initialUpdateTypeForEmptyDay(
                isInsideKnownPlace: false,
                persistedLastUpdateType: .stationary,
                locationSpeed: 2.0,
                horizontalAccuracy: 10,
                motion: nil
            ),
            .moving
        )
        // Poor-accuracy speed reading (> 50m) must not trigger false moving on cold start
        XCTAssertEqual(
            TrackingStartupPolicy.initialUpdateTypeForEmptyDay(
                isInsideKnownPlace: false,
                persistedLastUpdateType: .stationary,
                locationSpeed: 3.0,
                horizontalAccuracy: 120,
                motion: nil
            ),
            .stationary
        )
    }

    func testTrackingStartupSameStationaryAreaCircleAndPolygon() {
        // Circular place (radius 40m) centered at (60.1700, 24.9400)
        // ~1 deg lon at lat 60.17 is ~55,400m -> 0.0005 deg ~= 27.7m
        let center = Center(latitude: 60.1700, longitude: 24.9400)
        let homeCircle = Place(placeId: "home_circle", name: "Home", center: center, radius: 40)

        let westEdge = CLLocationCoordinate2D(latitude: 60.1700, longitude: 24.9395) // ~28m W of center
        let eastEdge = CLLocationCoordinate2D(latitude: 60.1700, longitude: 24.9405) // ~28m E of center (~55m from westEdge!)
        let farEast = CLLocationCoordinate2D(latitude: 60.1700, longitude: 24.9415)  // ~83m E of center

        XCTAssertTrue(
            TrackingStartupPolicy.isWithinSameStationaryArea(
                newCoordinate: eastEdge,
                previousWaypointCoordinate: westEdge,
                previousPlace: homeCircle,
                unknownRadius: 100
            ),
            "Two points on opposite edges of a 40m circular place must still be treated as the same place"
        )
        XCTAssertFalse(
            TrackingStartupPolicy.isWithinSameStationaryArea(
                newCoordinate: farEast,
                previousWaypointCoordinate: westEdge,
                previousPlace: homeCircle,
                unknownRadius: 100
            )
        )

        // Polygon place whose corner extends beyond its small nominal radius (15m)
        let poly = [
            Center(latitude: 60.1695, longitude: 24.9390),
            Center(latitude: 60.1695, longitude: 24.9410),
            Center(latitude: 60.1705, longitude: 24.9410),
            Center(latitude: 60.1705, longitude: 24.9390),
        ]
        let homePoly = Place(
            placeId: "home_poly",
            name: "Home Polygon",
            center: center,
            radius: 15,
            perimeterPolygonPoints: poly
        )
        let insidePolyCorner = CLLocationCoordinate2D(latitude: 60.1704, longitude: 24.9408) // > 45m from center, inside polygon
        let outsidePoly = CLLocationCoordinate2D(latitude: 60.1710, longitude: 24.9420)

        XCTAssertTrue(TrackingStartupPolicy.isWithinSameStationaryArea(
            newCoordinate: insidePolyCorner,
            previousWaypointCoordinate: westEdge,
            previousPlace: homePoly,
            unknownRadius: 100
        ))
        XCTAssertFalse(TrackingStartupPolicy.isWithinSameStationaryArea(
            newCoordinate: outsidePoly,
            previousWaypointCoordinate: westEdge,
            previousPlace: homePoly,
            unknownRadius: 100
        ))
    }

    func testCoordinateConverterMainlandChinaPolygonAndRoundTrip() {
        // Inside mainland China
        let insideCities: [(String, Double, Double)] = [
            ("Beijing", 39.9042, 116.4074),
            ("Shanghai", 31.2304, 121.4737),
            ("Shenzhen", 22.5431, 114.0579),
            ("Shenzhen Shekou", 22.4950, 113.9150),
            ("Zhuhai", 22.2710, 113.5767),
            ("Sanya", 18.2528, 109.5119),
            ("Mohe", 52.9720, 122.5362),
            ("Dandong", 40.0005, 124.3544),
            ("Kashgar", 39.4677, 75.9898),
            ("Tianjin Binhai", 39.1552, 117.8024),
        ]
        for (name, lat, lng) in insideCities {
            XCTAssertTrue(CoordinateConverter.isInMainlandChina(lat: lat, lng: lng), "\(name) must be inside mainland China")
        }

        // Outside mainland China (including neighbors inside the GCJ-02 bounding box)
        let outsideCities: [(String, Double, Double)] = [
            ("Hong Kong", 22.2819, 114.1583),
            ("Hong Kong Airport", 22.3080, 113.9185),
            ("Macau", 22.1987, 113.5439),
            ("Taipei", 25.0330, 121.5654),
            ("Ulaanbaatar", 47.8864, 106.9057),
            ("Almaty", 43.2220, 76.8512),
            ("Bishkek", 42.8746, 74.5698),
            ("Thimphu", 27.4728, 89.6390),
            ("Myanmar", 19.5903, 96.4440),
            ("Seoul", 37.5665, 126.9780),
            ("Helsinki", 60.1699, 24.9384),
        ]
        for (name, lat, lng) in outsideCities {
            XCTAssertFalse(CoordinateConverter.isInMainlandChina(lat: lat, lng: lng), "\(name) must be outside mainland China")
        }

        // Map display round-trip when forced to GCJ-02: mainland shifts & round-trips, HK/Myanmar stay untouched
        let originalMode = SettingsManager.shared.mapCoordinateSystemMode
        defer { SettingsManager.shared.mapCoordinateSystemMode = originalMode }
        SettingsManager.shared.mapCoordinateSystemMode = .forceGCJ02

        let beijing = CLLocationCoordinate2D(latitude: 39.9042, longitude: 116.4074)
        let beijingDisplay = CoordinateConverter.forMapDisplay(beijing)
        XCTAssertGreaterThan(abs(beijingDisplay.longitude - beijing.longitude), 0.001)
        let beijingRoundTrip = CoordinateConverter.fromMapDisplay(beijingDisplay)
        XCTAssertEqual(beijingRoundTrip.latitude, beijing.latitude, accuracy: 1e-6)
        XCTAssertEqual(beijingRoundTrip.longitude, beijing.longitude, accuracy: 1e-6)

        let hk = CLLocationCoordinate2D(latitude: 22.2819, longitude: 114.1583)
        let hkDisplay = CoordinateConverter.forMapDisplay(hk)
        XCTAssertEqual(hkDisplay.latitude, hk.latitude, accuracy: 1e-9)
        XCTAssertEqual(hkDisplay.longitude, hk.longitude, accuracy: 1e-9)

        let myanmar = CLLocationCoordinate2D(latitude: 19.5903, longitude: 96.4440)
        let myanmarDisplay = CoordinateConverter.forMapDisplay(myanmar)
        XCTAssertEqual(myanmarDisplay.latitude, myanmar.latitude, accuracy: 1e-9)
        XCTAssertEqual(myanmarDisplay.longitude, myanmar.longitude, accuracy: 1e-9)
    }

    func testSimplifyPolygonPreservesClosedSquareLoop() {
        // Build a closed 40-point square where first == last
        var ring: [CLLocationCoordinate2D] = []
        for i in 0..<10 { ring.append(CLLocationCoordinate2D(latitude: 0.0, longitude: Double(i) * 0.001)) }
        for i in 0..<10 { ring.append(CLLocationCoordinate2D(latitude: Double(i) * 0.001, longitude: 0.01)) }
        for i in 0..<10 { ring.append(CLLocationCoordinate2D(latitude: 0.01, longitude: 0.01 - Double(i) * 0.001)) }
        for i in 0..<10 { ring.append(CLLocationCoordinate2D(latitude: 0.01 - Double(i) * 0.001, longitude: 0.0)) }
        ring.append(ring[0]) // explicit closing point

        let simplified = CoordinateConverter.simplifyPolygon(points: ring, maxPoints: 10)
        XCTAssertGreaterThanOrEqual(simplified.count, 4, "Closed polygon must not collapse to 2 points")
        XCTAssertLessThanOrEqual(simplified.count, 10)
    }

    func testOverpassEscapingAndLiberalRomanSearch() {
        let escaped = PlaceSearchService.escapedOverpassRegex("Café \"O'Brien\" (1+2)?")
        XCTAssertEqual(escaped, "Café \\\"O'Brien\\\" \\(1\\+2\\)\\?")

        // Roman input matching non-Roman CJK, Cyrillic, and diacritic strings
        XCTAssertTrue("北京南站".matchesLiberalSearch("beijing"))
        XCTAssertTrue("北京南站".matchesLiberalSearch("bei jing nan"))
        XCTAssertTrue("天坛公园".matchesLiberalSearch("tiantan"))
        XCTAssertTrue("趵突泉".matchesLiberalSearch("baotu"))
        XCTAssertTrue("Москва".matchesLiberalSearch("moskva"))
        XCTAssertTrue("Café Zürich".matchesLiberalSearch("cafe zurich"))
        XCTAssertFalse("北京南站".matchesLiberalSearch("shanghai"))
    }

    func testCategorySymbolMapperDiffMergeAndGaodeCodes() {
        let defaults = [
            CategoryMapping(id: "bar", sfSymbol: "wineglass.fill", emoji: "🍷", label: "Bar", foursquare: [], google: [], yelp: [], mapbox: [], here: [], osm: [], gaode: ["080304"], apple: [])
        ]
        let overrides = [
            "bar": CategoryIconOverride(sfSymbol: "mug.fill", emoji: "🍺")
        ]
        let merged = CategorySymbolMapper.mergeOverrides(overrides, onto: defaults)
        XCTAssertEqual(merged[0].sfSymbol, "mug.fill")
        XCTAssertEqual(merged[0].emoji, "🍺")
        XCTAssertEqual(merged[0].gaode, ["080304"], "Bundle provider IDs must remain intact when applying icon overrides")

        // Verify corrected Gaode codes in bundled symbol-map.json
        XCTAssertEqual(CategorySymbolMapper.shared.resolveIcon(provider: .gaode, categoryIds: ["080304"]), "wineglass.fill")
        XCTAssertEqual(CategorySymbolMapper.shared.resolveIcon(provider: .gaode, categoryIds: ["050300"]), "bag.fill")
        XCTAssertEqual(CategorySymbolMapper.shared.resolveIcon(provider: .gaode, categoryIds: ["160100"]), "banknote.fill")
        XCTAssertEqual(CategorySymbolMapper.shared.resolveIcon(provider: .gaode, categoryIds: ["090600"]), "cross.case.fill")
        XCTAssertEqual(CategorySymbolMapper.shared.resolveIcon(provider: .gaode, categoryIds: ["110205"]), "cross.fill")
    }

    func testActivityRulesMinimumPointsToStopAndWorkoutStrayPoint() {
        let manager = ActivityRulesManager.shared
        let savedSplitRules = manager.splitRules
        let savedWorkoutRule = manager.workoutSplitRule
        defer {
            manager.splitRules = savedSplitRules
            manager.workoutSplitRule = savedWorkoutRule
        }
        manager.resetSplitRulesToDefaults()

        // 1) Cycling (min=2, stop=8) should NOT be stopped by 5 walking points, SHOULD be stopped by 8 walking points.
        let start = Date(timeIntervalSince1970: 50_000)
        func makeActivityPoint(offset: Int, activityKey: String, workout: String? = nil) -> GPXTrackPoint {
            let pt = GPXTrackPoint(latitude: 60.17 + Double(offset) * 0.0001, longitude: 24.94)
            pt.time = start.addingTimeInterval(Double(offset) * 5)
            var ext: [String: String] = [
                activityKey: "True",
                GPXExtensionKey.activityConfidence.rawValue: "High"
            ]
            if let workout { ext[GPXExtensionKey.workoutType.rawValue] = workout }
            GPXUtils.updateExtension(for: pt, with: ext)
            return pt
        }

        let briefPauseTrack = GPXTrack()
        let briefSeg = GPXTrackSegment()
        for i in 0..<10 { briefSeg.add(trackpoint: makeActivityPoint(offset: i, activityKey: "Cycling")) }
        for i in 10..<15 { briefSeg.add(trackpoint: makeActivityPoint(offset: i, activityKey: "Walking")) } // 5 pts < stop=8
        for i in 15..<20 { briefSeg.add(trackpoint: makeActivityPoint(offset: i, activityKey: "Cycling")) }
        briefPauseTrack.add(trackSegment: briefSeg)

        let briefSplit = manager.split(track: briefPauseTrack)
        XCTAssertEqual(briefSplit.count, 1, "5 walking points must not break a cycling track with minimumPointsToStop=8")
        XCTAssertEqual(briefSplit[0].type, "cycling")

        let realSwitchTrack = GPXTrack()
        let switchSeg = GPXTrackSegment()
        for i in 0..<10 { switchSeg.add(trackpoint: makeActivityPoint(offset: i, activityKey: "Cycling")) }
        for i in 10..<18 { switchSeg.add(trackpoint: makeActivityPoint(offset: i, activityKey: "Walking")) } // 8 pts >= stop=8
        realSwitchTrack.add(trackSegment: switchSeg)

        let switchSplit = manager.split(track: realSwitchTrack)
        XCTAssertEqual(switchSplit.count, 2, "8 walking points should split out of cycling")
        XCTAssertEqual(switchSplit[0].type, "cycling")
        XCTAssertEqual(switchSplit[1].type, "walking")

        // 2) Single stray workout point (< min 3) must NOT contaminate a 10-point walking track.
        let strayWorkoutTrack = GPXTrack()
        let straySeg = GPXTrackSegment()
        for i in 0..<10 {
            straySeg.add(trackpoint: makeActivityPoint(offset: i, activityKey: "Walking", workout: i == 5 ? "running" : nil))
        }
        strayWorkoutTrack.add(trackSegment: straySeg)
        let straySplit = manager.split(track: strayWorkoutTrack)
        XCTAssertEqual(straySplit.count, 1)
        XCTAssertEqual(straySplit[0].type, "walking", "Stray single workout point must not override walking track")
    }

    func testImportPlacesMergedPlacePreservesPrimaryIdPolygonAndIsActive() {
        let polygon = [Center(latitude: 60.17, longitude: 24.94), Center(latitude: 60.18, longitude: 24.95), Center(latitude: 60.17, longitude: 24.96)]
        let existing = Place(
            placeId: "EXISTING-UUID",
            name: "Home",
            center: Center(latitude: 60.17, longitude: 24.94),
            radius: 50,
            streetAddress: "Existing St 1",
            googlePlacesId: "G-123",
            perimeterPolygonPoints: polygon,
            isActive: false
        )
        let imported = Place(
            placeId: "IMPORTED-UUID",
            name: "Home",
            center: Center(latitude: 60.17, longitude: 24.94),
            radius: 30,
            foursquareVenueId: "FSQ-999",
            foursquareCategoryId: "13032"
        )
        let options = ImportOptions(
            ignoreDuplicates: false,
            addIdToExisting: true,
            radiusHandling: .smaller,
            overwriteExistingMetadata: false,
            mergeMetadata: true,
            duplicateDistanceThreshold: 20
        )

        let (merged, changed) = ImportProgressView.mergedPlace(existing: existing, imported: imported, options: options)
        XCTAssertTrue(changed)
        XCTAssertEqual(merged.placeId, "EXISTING-UUID", "Primary placeId must stay intact")
        XCTAssertEqual(merged.previousIds?.compactMap { $0 }, ["IMPORTED-UUID"])
        XCTAssertEqual(merged.radius, 30)
        XCTAssertEqual(merged.googlePlacesId, "G-123")
        XCTAssertEqual(merged.foursquareVenueId, "FSQ-999")
        XCTAssertEqual(merged.foursquareCategoryId, "13032")
        XCTAssertEqual(merged.perimeterPolygonPoints?.count, 3)
        XCTAssertEqual(merged.isActive, false)
    }

    func testColorToHexHandlesGrayscaleAndSRGB() {
        XCTAssertEqual(Color.black.toHex(), "#000000")
        XCTAssertEqual(Color.white.toHex(), "#FFFFFF")
        XCTAssertNotNil(Color.gray.toHex())
        XCTAssertEqual(Color(hex: "#1A2B3C")?.toHex(), "#1A2B3C")
    }

    func testCharacterIsEmojiHandlesWatchHourglassAndRejectsDigits() {
        XCTAssertTrue(Character("⌚").isEmoji)
        XCTAssertTrue(Character("⌛").isEmoji)
        XCTAssertTrue(Character("🍕").isEmoji)
        XCTAssertTrue(Character("❤️").isEmoji)
        XCTAssertTrue(Character("✈️").isEmoji)
        XCTAssertTrue(Character("1️⃣").isEmoji)
        XCTAssertTrue(Character("⛰").isEmoji)
        XCTAssertTrue(Character("🇮🇹").isEmoji)

        XCTAssertFalse(Character("1").isEmoji)
        XCTAssertFalse(Character("0").isEmoji)
        XCTAssertFalse(Character("A").isEmoji)
        XCTAssertFalse(Character("1\u{0301}").isEmoji)
    }

    func testMergeHelpersPreserveUnknownTypeAndFilterExtensions() {
        let t0 = Date(timeIntervalSince1970: 100_000)
        let wp = GPXWaypoint(latitude: 60.17, longitude: 24.94)
        wp.time = t0
        GPXUtils.updateExtension(for: wp, with: [
            GPXExtensionKey.placeId.rawValue: "P1",
            GPXExtensionKey.address.rawValue: "Test St",
            GPXExtensionKey.steps.rawValue: "10"
        ])

        let tp = GPXTrackPoint(latitude: 60.171, longitude: 24.941)
        tp.time = t0.addingTimeInterval(60)
        GPXUtils.updateExtension(for: tp, with: [
            GPXExtensionKey.walking.rawValue: "True",
            GPXExtensionKey.speed.rawValue: "1.5",
            GPXExtensionKey.steps.rawValue: "25"
        ])
        let rawTrack = GPXTrack()
        rawTrack.type = nil // unknown
        let seg = GPXTrackSegment()
        seg.add(trackpoint: tp)
        rawTrack.add(trackSegment: seg)

        let visitItem = TimelineObject(type: .waypoint, startDate: t0, endDate: t0, name: "Start", steps: 10, points: [wp])
        let trackItem = TimelineObject(type: .track, startDate: tp.time, endDate: tp.time, trackType: nil, steps: 25, points: [tp], track: rawTrack)

        let mergedTrackObj = MergeHelpers.buildMergedTrackTimelineObject(from: [visitItem, trackItem])
        XCTAssertNil(mergedTrackObj.trackType, "Unknown track merged with visit must preserve nil unknown trackType")
        XCTAssertNil(mergedTrackObj.track?.segments.first?.points.first?.extensions?["PlaceId"].text)
        XCTAssertNil(mergedTrackObj.track?.segments.first?.points.first?.extensions?["Address"].text)

        let mergedVisitObj = MergeHelpers.buildMergedVisitTimelineObject(at: tp, from: [visitItem, trackItem])
        XCTAssertNil(mergedVisitObj.points.first?.extensions?["Walking"].text)
        XCTAssertNil(mergedVisitObj.points.first?.extensions?["Speed"].text)
    }

    func testNotificationManagerIsUnknownPlace() {
        let nilExtWaypoint = GPXWaypoint(latitude: 40.0, longitude: 10.0)
        XCTAssertTrue(NotificationManager.isUnknownPlace(nilExtWaypoint))

        let emptyPlaceIdWaypoint = GPXWaypoint(latitude: 40.0, longitude: 10.0)
        GPXUtils.updateExtension(for: emptyPlaceIdWaypoint, with: ["PlaceId": ""])
        XCTAssertTrue(NotificationManager.isUnknownPlace(emptyPlaceIdWaypoint))

        let rejectedPlaceIdWaypoint = GPXWaypoint(latitude: 40.0, longitude: 10.0)
        GPXUtils.updateExtension(for: rejectedPlaceIdWaypoint, with: ["PlaceId": "-1"])
        XCTAssertTrue(NotificationManager.isUnknownPlace(rejectedPlaceIdWaypoint))

        let namedOneTimeVisit = GPXWaypoint(latitude: 40.0, longitude: 10.0)
        namedOneTimeVisit.name = "Friend's House"
        GPXUtils.updateExtension(for: namedOneTimeVisit, with: ["PlaceId": "-1"])
        XCTAssertFalse(NotificationManager.isUnknownPlace(namedOneTimeVisit))

        let knownPlaceWaypoint = GPXWaypoint(latitude: 40.0, longitude: 10.0)
        GPXUtils.updateExtension(for: knownPlaceWaypoint, with: ["PlaceId": "place_abc123"])
        XCTAssertFalse(NotificationManager.isUnknownPlace(knownPlaceWaypoint))
    }

    func testActivityRulesEvaluateMatchesCapitalizedIOSActivityExtension() async {
        let start = Date(timeIntervalSince1970: 10_000)
        let track = GPXTrack()
        track.type = "unknown"
        let segment = GPXTrackSegment()
        for idx in 0..<5 {
            let point = GPXTrackPoint(latitude: 60.1699 + Double(idx) * 0.0001, longitude: 24.9384)
            point.time = start.addingTimeInterval(Double(idx) * 10)
            GPXUtils.updateExtension(for: point, with: [
                GPXExtensionKey.walking.rawValue: "True",
                GPXExtensionKey.speed.rawValue: "1.4",
                GPXExtensionKey.activityConfidence.rawValue: "High",
                GPXExtensionKey.steps.rawValue: "12"
            ])
            segment.add(trackpoint: point)
        }
        track.add(trackSegment: segment)

        let evaluatedType = await ActivityRulesManager.shared.evaluate(track: track, previousWaypoint: nil, nextWaypoint: nil)
        XCTAssertEqual(evaluatedType, "walking", "Default walking rule must match capitalized <Walking>True</Walking> GPX extensions")
    }

    func testParsedDecimalDoubleHandlesCommaAndNegativeNumbers() {
        XCTAssertEqual("45.12345".parsedDecimalDouble()!, 45.12345, accuracy: 1e-6)
        XCTAssertEqual("45,12345".parsedDecimalDouble()!, 45.12345, accuracy: 1e-6)
        XCTAssertEqual(" -73,968285 ".parsedDecimalDouble()!, -73.968285, accuracy: 1e-6)
        XCTAssertNil("".parsedDecimalDouble())
        XCTAssertNil("abc".parsedDecimalDouble())
        XCTAssertNil("NaN".parsedDecimalDouble())
        XCTAssertNil("inf".parsedDecimalDouble())
    }

    func testGPXUtilsSyncsAllProviderCategoryIds() {
        let place = Place(
            placeId: "cat_test_1",
            name: "Test Cafe",
            center: Center(latitude: 60.17, longitude: 24.94),
            radius: 50,
            mapboxPlaceId: "mb1",
            mapboxCategoryId: "mb_cat",
            foursquareVenueId: "fsq1",
            foursquareCategoryId: "fsq_cat",
            googlePlacesId: "g1",
            googlePlacesCategoryId: "g_cat",
            yelpId: "y1",
            yelpCategoryId: "y_cat",
            applePlaceId: "a1",
            appleCategoryId: "a_cat",
            osmNodeId: "o1",
            osmCategoryId: "o_cat",
            herePlaceId: "h1",
            hereCategoryId: "h_cat",
            gaodePlaceId: "gd1",
            gaodeCategoryId: "gd_cat"
        )
        let wp = GPXWaypoint(latitude: 60.17, longitude: 24.94)
        _ = GPXUtils.updateWaypointMetadataFromPlace(updatedWaypoint: wp, place: place)

        XCTAssertEqual(wp.extensions?["MapboxCategoryId"].text, "mb_cat")
        XCTAssertEqual(wp.extensions?["FoursquareCategoryId"].text, "fsq_cat")
        XCTAssertEqual(wp.extensions?["GooglePlacesCategoryId"].text, "g_cat")
        XCTAssertEqual(wp.extensions?["YelpCategoryId"].text, "y_cat")
        XCTAssertEqual(wp.extensions?["AppleCategoryId"].text, "a_cat")
        XCTAssertEqual(wp.extensions?["OsmCategoryId"].text, "o_cat")
        XCTAssertEqual(wp.extensions?["HereCategoryId"].text, "h_cat")
        XCTAssertEqual(wp.extensions?["GaodeCategoryId"].text, "gd_cat")
        XCTAssertFalse(GPXUtils.isWaypointPlaceInfoOutdated(wp, matchingPlace: place))
    }

    func testFormatActivityRecapMessageSingularPlural() {
        let msgZero = NotificationManager.formatActivityRecapMessage(placesCount: 0, activities: [], totalSteps: 0)
        XCTAssertEqual(msgZero, "You visited 0 places, and walked 0 steps.")

        let msgOne = NotificationManager.formatActivityRecapMessage(placesCount: 1, activities: [], totalSteps: 1)
        XCTAssertEqual(msgOne, "You visited 1 place, and walked 1 step.")

        let msgPlural = NotificationManager.formatActivityRecapMessage(placesCount: 2, activities: [], totalSteps: 500)
        XCTAssertEqual(msgPlural, "You visited 2 places, and walked 500 steps.")
    }

    func testFormatActivityRecapMessageWithActivitiesAndLimiting() {
        let activities: [(type: String, meters: Double)] = [
            ("automotive", 14500),
            ("walking", 3200)
        ]
        let msg = NotificationManager.formatActivityRecapMessage(placesCount: 3, activities: activities, totalSteps: 4120)
        XCTAssertEqual(msg, "You visited 3 places, automotive 14.5 km, walking 3.2 km, and walked 4120 steps.")

        let singleActivity: [(type: String, meters: Double)] = [
            ("cycling", 8000)
        ]
        let msgSingle = NotificationManager.formatActivityRecapMessage(placesCount: 1, activities: singleActivity, totalSteps: 1200)
        XCTAssertEqual(msgSingle, "You visited 1 place, cycling 8 km, and walked 1200 steps.")

        // Test limiting to top 3 biggest activities
        let manyActivities: [(type: String, meters: Double)] = [
            ("walking", 3000),
            ("cycling", 12000),
            ("automotive", 45000),
            ("running", 5000),
            ("scooter", 1500)
        ]
        let msgMany = NotificationManager.formatActivityRecapMessage(placesCount: 5, activities: manyActivities, totalSteps: 10000)
        XCTAssertEqual(msgMany, "You visited 5 places, automotive 45 km, cycling 12 km, running 5 km, and walked 10000 steps.")

        // Test filtering out sub-100m drift
        let tinyActivities: [(type: String, meters: Double)] = [
            ("walking", 50),
            ("automotive", 30)
        ]
        let msgTiny = NotificationManager.formatActivityRecapMessage(placesCount: 1, activities: tinyActivities, totalSteps: 100)
        XCTAssertEqual(msgTiny, "You visited 1 place, and walked 100 steps.")
    }

    func testFormatUnknownItemsRecapMessageSingularPlural() {
        let msg00 = NotificationManager.formatUnknownItemsRecapMessage(unknownPlacesCount: 0, unknownTracksCount: 0)
        XCTAssertNil(msg00)

        let msg10 = NotificationManager.formatUnknownItemsRecapMessage(unknownPlacesCount: 1, unknownTracksCount: 0)
        XCTAssertEqual(msg10, "You've been to 1 unknown place today.")

        let msg30 = NotificationManager.formatUnknownItemsRecapMessage(unknownPlacesCount: 3, unknownTracksCount: 0)
        XCTAssertEqual(msg30, "You've been to 3 unknown places today.")

        let msg01 = NotificationManager.formatUnknownItemsRecapMessage(unknownPlacesCount: 0, unknownTracksCount: 1)
        XCTAssertEqual(msg01, "There is 1 unknown type track today.")

        let msg04 = NotificationManager.formatUnknownItemsRecapMessage(unknownPlacesCount: 0, unknownTracksCount: 4)
        XCTAssertEqual(msg04, "There are 4 unknown type tracks today.")

        let msg11 = NotificationManager.formatUnknownItemsRecapMessage(unknownPlacesCount: 1, unknownTracksCount: 1)
        XCTAssertEqual(msg11, "You've been to 1 unknown place and there is 1 unknown type track today.")

        let msg12 = NotificationManager.formatUnknownItemsRecapMessage(unknownPlacesCount: 1, unknownTracksCount: 2)
        XCTAssertEqual(msg12, "You've been to 1 unknown place and there are 2 unknown type tracks today.")

        let msg21 = NotificationManager.formatUnknownItemsRecapMessage(unknownPlacesCount: 2, unknownTracksCount: 1)
        XCTAssertEqual(msg21, "You've been to 2 unknown places and there is 1 unknown type track today.")

        let msg35 = NotificationManager.formatUnknownItemsRecapMessage(unknownPlacesCount: 3, unknownTracksCount: 5)
        XCTAssertEqual(msg35, "You've been to 3 unknown places and there are 5 unknown type tracks today.")
    }

    func testDailyRecapSettingsDefaults() {
        XCTAssertFalse(SettingsManager.shared.dailyActivityRecapEnabled)
        XCTAssertFalse(SettingsManager.shared.dailyUnknownItemsRecapEnabled)

        let calendar = Calendar.current
        XCTAssertEqual(calendar.component(.hour, from: SettingsManager.shared.dailyActivityRecapTime), 21)
        XCTAssertEqual(calendar.component(.minute, from: SettingsManager.shared.dailyActivityRecapTime), 30)

        XCTAssertEqual(calendar.component(.hour, from: SettingsManager.shared.dailyUnknownItemsRecapTime), 21)
        XCTAssertEqual(calendar.component(.minute, from: SettingsManager.shared.dailyUnknownItemsRecapTime), 30)
    }

    // MARK: - Arc Backup Importer Tests

    private final class MockArcStorage: ArcImportStorage, @unchecked Sendable {
        private let lock = NSLock()
        var places: [Place]
        var gpxFiles: [String: (waypoints: [GPXWaypoint], tracks: [GPXTrack])]
        var savedPlacesCalls = 0
        var savedGpxCalls: [(dateString: String, createBackup: Bool, waypointCount: Int, trackCount: Int)] = []

        init(places: [Place] = [], gpxFiles: [String: ([GPXWaypoint], [GPXTrack])] = [:]) {
            self.places = places
            self.gpxFiles = gpxFiles
        }

        func loadAllPlaces() -> [Place] {
            lock.withLock { places }
        }

        func savePlaces(added: [Place], edited: [(original: Place, edited: Place)]) throws {
            lock.withLock {
                savedPlacesCalls += 1
                for pair in edited {
                    if let idx = places.firstIndex(where: { $0.placeId == pair.original.placeId }) {
                        places[idx] = pair.edited
                    }
                }
                places.append(contentsOf: added)
            }
        }

        func existingGpxDateStrings() -> Set<String> {
            lock.withLock { Set(gpxFiles.keys) }
        }

        func loadGpx(dateString: String) -> ([GPXWaypoint], [GPXTrack]) {
            lock.withLock { gpxFiles[dateString] ?? ([], []) }
        }

        func saveGpx(waypoints: [GPXWaypoint], tracks: [GPXTrack], dateString: String, createBackup: Bool) -> Bool {
            lock.withLock {
                savedGpxCalls.append((dateString, createBackup, waypoints.count, tracks.count))
                gpxFiles[dateString] = (waypoints, tracks)
                return true
            }
        }
    }

    func testGzipRoundTripAndInvalidHeader() throws {
        let original = Data(String(repeating: "{\"sampleId\":\"abc\",\"stepHz\":1.8}\n", count: 200).utf8)
        let compressed = try original.gzipped()
        XCTAssertTrue(compressed.isGzipped)
        XCTAssertLessThan(compressed.count, original.count)

        let decompressed = try compressed.gunzipped()
        XCTAssertEqual(decompressed, original)

        let plain = Data("{\"plain\":true}".utf8)
        XCTAssertFalse(plain.isGzipped)
        XCTAssertThrowsError(try plain.gunzipped())
    }

    func testArcPlaceParsingIncludesGoogleAndMapboxMetadata() throws {
        let json = """
        {
          "placeId": "ARC-PLACE-1",
          "name": "Coffee Roasters",
          "center": { "latitude": 61.4978, "longitude": 23.7610 },
          "radius": { "mean": 42.5, "sd": 8.0 },
          "streetAddress": "Hämeenkatu 10",
          "secondsFromGMT": 7200,
          "googlePlaceId": "ChIJ12345",
          "googlePrimaryType": "coffee_shop",
          "mapboxPlaceId": "mb.999",
          "mapboxCategory": "cafe",
          "foursquareVenueId": "4sq123",
          "foursquareCategoryId": "cat123",
          "elevation": 96.4
        }
        """.data(using: .utf8)!

        let place = try XCTUnwrap(ArcBackupImporter.parseArcPlace(data: json, fallbackPlaceId: "fallback"))
        XCTAssertEqual(place.placeId, "ARC-PLACE-1")
        XCTAssertEqual(place.name, "Coffee Roasters")
        XCTAssertEqual(place.radius, 42.5, accuracy: 0.001)
        XCTAssertEqual(place.googlePlacesId, "ChIJ12345")
        XCTAssertEqual(place.googlePlacesCategoryId, "coffee_shop")
        XCTAssertEqual(place.mapboxPlaceId, "mb.999")
        XCTAssertEqual(place.mapboxCategoryId, "cafe")
        XCTAssertEqual(place.foursquareVenueId, "4sq123")
        XCTAssertEqual(place.streetAddress, "Hämeenkatu 10")

        let deletedJson = """
        { "placeId": "DEL-1", "name": "Gone", "deleted": true, "center": { "latitude": 61.0, "longitude": 23.0 } }
        """.data(using: .utf8)!
        XCTAssertNil(try ArcBackupImporter.parseArcPlace(data: deletedJson, fallbackPlaceId: "DEL-1"))
    }

    func testArcActivityTypeMappingAndCustomTypes() {
        let defaults: Set<String> = ["walking", "running", "cycling", "scooter", "automotive", "motorcycle", "train", "plane", "boat", "unknown"]
        XCTAssertEqual(ArcBackupImporter.mapArcActivityType("car", knownTrackTypeIDs: defaults), "automotive")
        XCTAssertEqual(ArcBackupImporter.mapArcActivityType("taxi", knownTrackTypeIDs: defaults), "automotive")
        XCTAssertEqual(ArcBackupImporter.mapArcActivityType("bus", knownTrackTypeIDs: defaults), "automotive")
        XCTAssertEqual(ArcBackupImporter.mapArcActivityType("airplane", knownTrackTypeIDs: defaults), "plane")
        XCTAssertEqual(ArcBackupImporter.mapArcActivityType("metro", knownTrackTypeIDs: defaults), "train")
        XCTAssertEqual(ArcBackupImporter.mapArcActivityType("subway", knownTrackTypeIDs: defaults), "train")
        XCTAssertEqual(ArcBackupImporter.mapArcActivityType("ferry", knownTrackTypeIDs: defaults), "boat")
        XCTAssertNil(ArcBackupImporter.mapArcActivityType("stationary", knownTrackTypeIDs: defaults))
        XCTAssertNil(ArcBackupImporter.mapArcActivityType("bogus", knownTrackTypeIDs: defaults))

        // If user explicitly added custom "bus" track type, honor it directly!
        let withBus = defaults.union(["bus"])
        XCTAssertEqual(ArcBackupImporter.mapArcActivityType("bus", knownTrackTypeIDs: withBus), "bus")
    }

    func testArcDateHelperFastISO8601AndLocalDayBounds() throws {
        let d1 = try XCTUnwrap(ArcDateHelper.parseISO8601("2020-10-14T11:48:40Z"))
        let d2 = try XCTUnwrap(ArcDateHelper.parseISO8601("2020-10-14T11:48:40.500Z"))
        XCTAssertEqual(d2.timeIntervalSince(d1), 0.5, accuracy: 0.001)
        XCTAssertEqual(ArcDateHelper.localDateString(for: d1, secondsFromGMT: 7200), "2020-10-14")
        XCTAssertEqual(ArcDateHelper.localTimeString(for: d1, secondsFromGMT: 7200), "13:48:40")

        // Verify midnight UTC bounds for UTC+2 (2020-10-14 00:00+02 == 2020-10-13T22:00:00Z)
        let bounds = try XCTUnwrap(ArcDateHelper.utcDayBounds(forDateString: "2020-10-14", secondsFromGMT: 7200))
        let expectedStart = try XCTUnwrap(ArcDateHelper.parseISO8601("2020-10-13T22:00:00Z"))
        XCTAssertEqual(bounds.start.timeIntervalSince1970, expectedStart.timeIntervalSince1970, accuracy: 0.5)
        XCTAssertEqual(bounds.end.timeIntervalSince(bounds.start), 86_400, accuracy: 0.5)
    }

    func testArcWeekConflictSelectionPicksLargestAndHighestNumber() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("arc-conflict-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let f1 = tmp.appendingPathComponent("2022-W33.json.gz")
        let f2 = tmp.appendingPathComponent("2022-W33 2.json.gz")
        let f4 = tmp.appendingPathComponent("2022-W33 4.json.gz")
        try Data(repeating: 1, count: 100).write(to: f1)
        try Data(repeating: 2, count: 500).write(to: f2) // largest
        try Data(repeating: 3, count: 420).write(to: f4) // highest conflict number

        let selected = ArcBackupScanner.selectAuthoritativeWeekFiles(from: [f1, f2, f4])
        XCTAssertEqual(Set(selected.map(\.lastPathComponent)), Set(["2022-W33 2.json.gz", "2022-W33 4.json.gz"]))
    }

    func testArcPostprocessPreservesReturnHomeAndAbsorbsMultiTrackRoundTrip() throws {
        let home = Place(placeId: "HOME", name: "Casa", center: Center(latitude: 61.4653, longitude: 23.8891), radius: 50)
        let work = Place(placeId: "WORK", name: "Office", center: Center(latitude: 61.4978, longitude: 23.7610), radius: 60)
        let t0 = try XCTUnwrap(ArcDateHelper.parseISO8601("2023-06-20T05:00:00Z"))

        func pt(_ offsetSec: Double, _ lat: Double, _ lon: Double) -> ArcSamplePoint {
            ArcSamplePoint(
                sampleId: UUID().uuidString, date: t0.addingTimeInterval(offsetSec), lastSaved: "",
                lat: lat, lon: lon, altitude: nil, horizontalAccuracy: 10, verticalAccuracy: nil,
                speed: 5, course: nil, secondsFromGMT: 10800, stepHz: 1.5, movingState: "moving",
                recordingState: "recording", timelineItemId: nil, classifiedType: "walking",
                confirmedType: nil, coreMotionActivityType: nil
            )
        }

        // Scenario:
        // 1. Morning at Home (steps 366) -> 2 micro-tracks around Home (both stamped duplicate 366 steps!) -> Home (steps 366)
        //    -> should collapse into ONE Home visit WITHOUT 4x step inflation!
        // 2. Drive to Work (with leading 2-pt unknown track + 5-pt automotive track -> auto-merged into 1 automotive track!)
        // 3. Visit Work -> Drive back to Home -> Evening Home visit MUST BE PRESERVED!
        let visits = [
            ArcReconstructedVisit(time: t0, endTime: t0.addingTimeInterval(3600), lat: home.center.latitude, lon: home.center.longitude, place: home, name: "Casa", address: nil, steps: 366, rawItemSteps: 366, hzSteps: 0, secondsFromGMT: 10800, horizontalAccuracy: 10, elevation: nil, isCarryover: false),
            ArcReconstructedVisit(time: t0.addingTimeInterval(3900), endTime: t0.addingTimeInterval(4200), lat: home.center.latitude, lon: home.center.longitude, place: home, name: "Casa", address: nil, steps: 366, rawItemSteps: 366, hzSteps: 20, secondsFromGMT: 10800, horizontalAccuracy: 10, elevation: nil, isCarryover: false),
            ArcReconstructedVisit(time: t0.addingTimeInterval(5400), endTime: t0.addingTimeInterval(9000), lat: work.center.latitude, lon: work.center.longitude, place: work, name: "Office", address: nil, steps: 400, rawItemSteps: 400, hzSteps: 400, secondsFromGMT: 10800, horizontalAccuracy: 10, elevation: nil, isCarryover: false),
            ArcReconstructedVisit(time: t0.addingTimeInterval(10200), endTime: t0.addingTimeInterval(18000), lat: home.center.latitude, lon: home.center.longitude, place: home, name: "Casa", address: nil, steps: 250, rawItemSteps: 250, hzSteps: 250, secondsFromGMT: 10800, horizontalAccuracy: 10, elevation: nil, isCarryover: false),
        ]

        let tracks = [
            // Micro round-trip inside Home (2 tracks back-to-back, duplicate 366 stepCount)
            ArcReconstructedTrack(type: "automotive", points: [pt(3660, 61.4654, 23.8892), pt(3720, 61.4655, 23.8893)], steps: 366, rawItemSteps: 366, hzSteps: 10, secondsFromGMT: 10800),
            ArcReconstructedTrack(type: "walking", points: [pt(3780, 61.4655, 23.8894), pt(3840, 61.4653, 23.8891)], steps: 366, rawItemSteps: 366, hzSteps: 30, secondsFromGMT: 10800),
            // Real commute to Work: 2-pt unknown + 5-pt automotive
            ArcReconstructedTrack(type: "unknown", points: [pt(4300, 61.467, 23.88), pt(4340, 61.470, 23.87)], steps: 0, rawItemSteps: 0, hzSteps: 0, secondsFromGMT: 10800),
            ArcReconstructedTrack(type: "automotive", points: [pt(4400, 61.475, 23.85), pt(4600, 61.482, 23.82), pt(4800, 61.488, 23.80), pt(5000, 61.493, 23.78), pt(5200, 61.497, 23.76)], steps: 0, rawItemSteps: 0, hzSteps: 0, secondsFromGMT: 10800),
            // Real commute back Home
            ArcReconstructedTrack(type: "automotive", points: [pt(9100, 61.496, 23.77), pt(9300, 61.490, 23.80), pt(9500, 61.482, 23.83), pt(9700, 61.474, 23.86), pt(9900, 61.466, 23.888)], steps: 0, rawItemSteps: 0, hzSteps: 0, secondsFromGMT: 10800),
        ]

        let result = ArcBackupImporter.postprocessDay(
            visits: visits,
            tracks: tracks,
            applyCleanup: true,
            roundTripMaxPoints: 6,
            roundTripUnknownRadius: 100,
            autoMergeUnknownMax: 4,
            autoMergeKnownMin: 3
        )

        // Expect: Morning Casa -> Commute automotive (7 pts!) -> Office -> Commute automotive (5 pts) -> Evening Casa!
        XCTAssertEqual(result.rtAbsorbed, 1)
        XCTAssertEqual(result.visits.count, 3, "Evening return Home MUST be preserved while morning micro-round-trip collapses")
        XCTAssertEqual(result.visits.map(\.name), ["Casa", "Office", "Casa"])
        // Step deduplication: 366 + 10 + 30 + 20 = 426 (NOT 366 * 4 = 1464!)
        XCTAssertLessThan(result.visits[0].steps, 600)
        XCTAssertEqual(result.tracks.count, 2)
        XCTAssertEqual(result.tracks[0].type, "automotive")
        XCTAssertEqual(result.tracks[0].points.count, 7, "Leading 2-pt unknown track should merge into following 5-pt automotive track")
    }

    func testArcImporterConservativePoliciesDryRunAndCorruptRepair() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("arc-backup-test-\(UUID().uuidString)")
        let placeDir = tmp.appendingPathComponent("Place")
        let tiDir = tmp.appendingPathComponent("TimelineItem")
        let sampleDir = tmp.appendingPathComponent("LocomotionSample")
        try FileManager.default.createDirectory(at: placeDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: tiDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sampleDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        // 1. Arc Place matching an existing Life2Gpx place via previousIds (must keep user's primary ID, customIcon, polygon!)
        let arcPlaceJSON = """
        {
          "placeId": "OLD-ARC-HOME-ID",
          "name": "Home Old Name",
          "center": { "latitude": 61.4653, "longitude": 23.8891 },
          "radius": { "mean": 80.0 },
          "googlePlaceId": "G-HOME-99"
        }
        """
        try arcPlaceJSON.data(using: .utf8)!.write(to: placeDir.appendingPathComponent("OLD-ARC-HOME-ID.json"))

        // Also a brand-new place
        let arcNewPlaceJSON = """
        {
          "placeId": "NEW-CAFE-ID",
          "name": "Cafe Nord",
          "center": { "latitude": 61.4690, "longitude": 23.8950 },
          "radius": { "mean": 40.0 }
        }
        """
        try arcNewPlaceJSON.data(using: .utf8)!.write(to: placeDir.appendingPathComponent("NEW-CAFE-ID.json"))

        // 2. Day 1 (2021-04-23): Normal day with Home -> Drive -> Cafe -> Drive -> Home
        //    AND an existing Life2Gpx GPX file already exists for 2021-04-23!
        let normalItems: [[String: Any]] = [
            ["itemId": "N1", "isVisit": true, "startDate": "2021-04-23T06:00:00Z", "endDate": "2021-04-23T08:00:00Z", "placeId": "OLD-ARC-HOME-ID", "center": ["latitude": 61.4653, "longitude": 23.8891], "stepCount": 200],
            // Moves-era false walking bug test: manualActivityType=true + walking but moving ~25 km/h over 500m!
            ["itemId": "N2", "isVisit": false, "startDate": "2021-04-23T08:00:00Z", "endDate": "2021-04-23T08:02:00Z", "activityType": "walking", "manualActivityType": true, "stepCount": 0],
            ["itemId": "N3", "isVisit": true, "startDate": "2021-04-23T08:02:00Z", "endDate": "2021-04-23T09:00:00Z", "placeId": "NEW-CAFE-ID", "center": ["latitude": 61.4690, "longitude": 23.8950], "stepCount": 150]
        ]
        for (idx, dict) in normalItems.enumerated() {
            let d = try JSONSerialization.data(withJSONObject: dict)
            try d.write(to: tiDir.appendingPathComponent("N\(idx).json"))
        }

        // 3. Day 2 (2021-04-24): CORRUPT flip-flop day with 30 degenerate 1-second TimelineItems!
        let corruptBase = try XCTUnwrap(ArcDateHelper.parseISO8601("2021-04-24T08:00:00Z"))
        let iso = ISO8601DateFormatter()
        for k in 0..<30 {
            let s = corruptBase.addingTimeInterval(Double(k) * 2.0)
            let e = s.addingTimeInterval(1.0)
            let dict: [String: Any] = [
                "itemId": "CORR-\(k)",
                "isVisit": k % 2 == 0,
                "startDate": iso.string(from: s),
                "endDate": iso.string(from: e),
                "center": ["latitude": 61.4653, "longitude": 23.8891]
            ]
            let d = try JSONSerialization.data(withJSONObject: dict)
            try d.write(to: tiDir.appendingPathComponent("CORR-\(k).json"))
        }

        // 4. Build gzipped LocomotionSample for 2021-W16 covering BOTH days!
        var rawSamples: [[String: Any]] = []
        // Day 1 track N2: 61.4653,23.8891 -> 61.4690,23.8950 (~520m in 60s = 31 km/h -> automotive!)
        for step in 0...3 {
            let frac = Double(step) / 3.0
            let ts = try XCTUnwrap(ArcDateHelper.parseISO8601("2021-04-23T08:00:00Z")).addingTimeInterval(Double(step) * 20.0)
            rawSamples.append([
                "sampleId": "S-N2-\(step)",
                "date": iso.string(from: ts),
                "secondsFromGMT": 10800,
                "timelineItemId": "N2",
                "movingState": "moving",
                "location": [
                    "latitude": 61.4653 + frac * (61.4690 - 61.4653),
                    "longitude": 23.8891 + frac * (23.8950 - 23.8891),
                    "horizontalAccuracy": 8.0,
                    "speed": 9.0
                ]
            ])
        }
        // Day 2 (2021-04-24) raw samples: 10m Home dwell -> 200m walk -> 10m dwell at Cafe -> Home dwell
        let d2Start = try XCTUnwrap(ArcDateHelper.parseISO8601("2021-04-24T07:00:00Z"))
        for m in 0...5 {
            rawSamples.append([
                "sampleId": "S-D2-H1-\(m)", "date": iso.string(from: d2Start.addingTimeInterval(Double(m) * 60)),
                "secondsFromGMT": 10800, "movingState": "stationary",
                "location": ["latitude": 61.4653, "longitude": 23.8891, "horizontalAccuracy": 10.0]
            ])
        }
        for w in 1...4 {
            let f = Double(w) / 5.0
            rawSamples.append([
                "sampleId": "S-D2-W-\(w)", "date": iso.string(from: d2Start.addingTimeInterval(360 + Double(w) * 25)),
                "secondsFromGMT": 10800, "movingState": "moving", "classifiedType": "walking", "stepHz": 1.8,
                "location": ["latitude": 61.4653 + f * 0.0037, "longitude": 23.8891 + f * 0.0059, "horizontalAccuracy": 6.0, "speed": 1.4]
            ])
        }
        for m in 0...5 {
            rawSamples.append([
                "sampleId": "S-D2-C-\(m)", "date": iso.string(from: d2Start.addingTimeInterval(500 + Double(m) * 60)),
                "secondsFromGMT": 10800, "movingState": "stationary",
                "location": ["latitude": 61.4690, "longitude": 23.8950, "horizontalAccuracy": 10.0]
            ])
        }

        let gzData = try JSONSerialization.data(withJSONObject: rawSamples).gzipped()
        try gzData.write(to: sampleDir.appendingPathComponent("2021-W16.json.gz"))

        // Existing user state: Home place with customIcon + polygon + previousId, and existing GPX on 2021-04-23 at 18:00Z
        let userHome = Place(
            placeId: "USER-PRIMARY-HOME",
            name: "Casa Mia",
            center: Center(latitude: 61.4653, longitude: 23.8891),
            radius: 50.0,
            previousIds: ["OLD-ARC-HOME-ID"],
            customIcon: "house.fill",
            perimeterPolygonPoints: [
                Center(latitude: 61.4650, longitude: 23.8888),
                Center(latitude: 61.4656, longitude: 23.8888),
                Center(latitude: 61.4656, longitude: 23.8894),
                Center(latitude: 61.4650, longitude: 23.8894)
            ]
        )
        let existingWp = makeWaypoint(at: try XCTUnwrap(ArcDateHelper.parseISO8601("2021-04-23T18:00:00Z")))
        existingWp.name = "Existing Evening Visit"

        // --- TEST A: Dry Run writes ZERO files & ZERO places! ---
        let dryStorage = MockArcStorage(places: [userHome], gpxFiles: ["2021-04-23": ([existingWp], [])])
        let scan = ArcBackupScanner.scan(rootURL: tmp, isExternalFolder: true, storage: dryStorage)
        XCTAssertEqual(scan.placeFileCount, 2)
        XCTAssertEqual(scan.uniqueWeekCount, 1)
        XCTAssertEqual(scan.overlappingDayCount, 1)

        var dryOpts = ArcImportOptions()
        dryOpts.isDryRun = true
        dryOpts.existingDayPolicy = .skipExisting
        let dryReport = await ArcBackupImporter.runImport(scan: scan, options: dryOpts, storage: dryStorage) { _ in }
        XCTAssertTrue(dryReport.isDryRun)
        XCTAssertEqual(dryStorage.savedPlacesCalls, 0, "Dry run must NEVER mutate places.json")
        XCTAssertTrue(dryStorage.savedGpxCalls.isEmpty, "Dry run must NEVER write GPX files")
        XCTAssertEqual(dryReport.placesAdded, 1)
        XCTAssertEqual(dryReport.placesMerged, 1, "Google Place ID from Arc should enrich existing place")
        XCTAssertEqual(dryReport.daysSkippedExisting, 1)
        XCTAssertEqual(dryReport.daysCreated, 1)
        XCTAssertEqual(dryReport.corruptDaysRepaired, ["2021-04-24"])

        // --- TEST B: Real Import with .skipExisting (Default Safest!) ---
        let skipStorage = MockArcStorage(places: [userHome], gpxFiles: ["2021-04-23": ([existingWp], [])])
        var skipOpts = ArcImportOptions()
        skipOpts.existingDayPolicy = .skipExisting
        let skipReport = await ArcBackupImporter.runImport(scan: scan, options: skipOpts, storage: skipStorage) { _ in }
        XCTAssertEqual(skipReport.daysSkippedExisting, 1)
        XCTAssertEqual(skipReport.daysCreated, 1)
        XCTAssertEqual(skipStorage.savedGpxCalls.map(\.dateString), ["2021-04-24"])
        XCTAssertEqual(skipStorage.gpxFiles["2021-04-23"]?.waypoints.count, 1, "Existing 2021-04-23 must remain untouched")
        // Verify existing user Home kept primary placeId, customIcon, polygon AND gained googlePlacesId!
        let savedHome = try XCTUnwrap(skipStorage.places.first(where: { $0.placeId == "USER-PRIMARY-HOME" }))
        XCTAssertEqual(savedHome.name, "Casa Mia")
        XCTAssertEqual(savedHome.customIcon, "house.fill")
        XCTAssertEqual(savedHome.perimeterPolygonPoints?.count, 4)
        XCTAssertEqual(savedHome.googlePlacesId, "G-HOME-99")
        // Verify corrupt 2021-04-24 was cleanly reconstructed with Casa Mia + walking track + Cafe Nord!
        let d24 = try XCTUnwrap(skipStorage.gpxFiles["2021-04-24"])
        XCTAssertEqual(d24.waypoints.count, 2)
        XCTAssertEqual(d24.waypoints[0].name, "Casa Mia")
        XCTAssertEqual(d24.waypoints[1].name, "Cafe Nord")
        XCTAssertEqual(d24.tracks.count, 1)

        // --- TEST C: .mergeNonOverlapping backs up first, keeps Existing Evening Visit, inserts morning items & fixes Moves false-walking! ---
        let mergeStorage = MockArcStorage(places: [userHome], gpxFiles: ["2021-04-23": ([existingWp], [])])
        var mergeOpts = ArcImportOptions()
        mergeOpts.existingDayPolicy = .mergeNonOverlapping
        let mergeReport = await ArcBackupImporter.runImport(scan: scan, options: mergeOpts, storage: mergeStorage) { _ in }
        XCTAssertEqual(mergeReport.daysMerged, 1)
        let mergeSave23 = try XCTUnwrap(mergeStorage.savedGpxCalls.first(where: { $0.dateString == "2021-04-23" }))
        XCTAssertTrue(mergeSave23.createBackup, "Merging into an existing day MUST create a backup first")
        let d23 = try XCTUnwrap(mergeStorage.gpxFiles["2021-04-23"])
        XCTAssertEqual(d23.waypoints.count, 3, "Existing evening visit + 2 non-overlapping morning Arc visits")
        XCTAssertTrue(d23.waypoints.contains(where: { $0.name == "Existing Evening Visit" }))
        XCTAssertTrue(d23.waypoints.contains(where: { $0.name == "Casa Mia" }))
        XCTAssertEqual(d23.tracks.count, 1)
        XCTAssertEqual(d23.tracks[0].type, "automotive", "Moves-era 31 km/h false walking track must be reclassified to automotive")

        // --- TEST D: .replaceWithBackup always creates a backup before replacing! ---
        let replaceStorage = MockArcStorage(places: [userHome], gpxFiles: ["2021-04-23": ([existingWp], [])])
        var replaceOpts = ArcImportOptions()
        replaceOpts.existingDayPolicy = .replaceWithBackup
        let replaceReport = await ArcBackupImporter.runImport(scan: scan, options: replaceOpts, storage: replaceStorage) { _ in }
        XCTAssertEqual(replaceReport.daysReplaced, 1)
        let replaceSave23 = try XCTUnwrap(replaceStorage.savedGpxCalls.first(where: { $0.dateString == "2021-04-23" }))
        XCTAssertTrue(replaceSave23.createBackup, "Replacing an existing day MUST create a backup first")
    }

    func testMoveDirectoryToImportDoneMovesWholeArcSubfolder() throws {
        XCTAssertFalse(ArcImportOptions().keepSourceFilesAfterImport, "Default Arc import from Import/Arc should move imported folders to Import/Done")

        let fm = FileManager.default
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let session = "test-arc-done-\(UUID().uuidString)"
        let testSubfolderName = "TestPlace-\(UUID().uuidString)"
        let sourceDir = docs.appendingPathComponent("Import/Arc/\(testSubfolderName)")
        let sampleFile = sourceDir.appendingPathComponent("sample.json")
        let expectedDoneDir = docs.appendingPathComponent("Import/Done/\(session)/\(testSubfolderName)")

        try fm.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: sampleFile)
        defer {
            try? fm.removeItem(at: sourceDir)
            try? fm.removeItem(at: docs.appendingPathComponent("Import/Done/\(session)"))
        }

        try FileManagerUtil.shared.moveDirectoryToImportDone(sourceDir, sessionTimestamp: session)

        XCTAssertFalse(fm.fileExists(atPath: sourceDir.path), "Original directory should be moved out of Import/Arc")
        XCTAssertTrue(fm.fileExists(atPath: expectedDoneDir.appendingPathComponent("sample.json").path), "Moved directory and contents should appear in Import/Done/<session>")
    }

    func testArcMovesEraTransportNotMisclassifiedAsWalkingRunningOrCycling() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("arc-moves-era-\(UUID().uuidString)")
        let tiDir = tmp.appendingPathComponent("TimelineItem")
        let sampleDir = tmp.appendingPathComponent("LocomotionSample")
        try FileManager.default.createDirectory(at: tiDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sampleDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let iso = ISO8601DateFormatter()

        // Three Moves-era tracks on 2014-05-03 (all stamped activityType="walking", manualActivityType=true by Arc's legacy Moves import!):
        // T1: Real Moves walk (confirmedType="walking", 500m in 6m = 5 km/h) -> MUST stay "walking"
        // T2: City car drive (confirmedType=nil, 2014-04-20 style: 21 km/h avg with 45 km/h segments) -> MUST be "automotive" (NOT cycling!)
        // T3: Fast drive (confirmedType=nil, classifiedType="walking", 2014-05-03 style: 36 km/h for 18km) -> MUST be "automotive" (NOT Usain Bolt running!)
        let items: [[String: Any]] = [
            ["itemId": "T1", "isVisit": false, "startDate": "2014-05-03T08:00:00Z", "endDate": "2014-05-03T08:06:00Z", "activityType": "walking", "manualActivityType": true, "stepCount": 600],
            ["itemId": "V1", "isVisit": true,  "startDate": "2014-05-03T08:06:00Z", "endDate": "2014-05-03T09:00:00Z", "center": ["latitude": 45.4700, "longitude": 9.1900]],
            ["itemId": "T2", "isVisit": false, "startDate": "2014-05-03T09:00:00Z", "endDate": "2014-05-03T09:20:00Z", "activityType": "walking", "manualActivityType": true],
            ["itemId": "V2", "isVisit": true,  "startDate": "2014-05-03T09:20:00Z", "endDate": "2014-05-03T12:00:00Z", "center": ["latitude": 45.5300, "longitude": 9.1900]],
            ["itemId": "T3", "isVisit": false, "startDate": "2014-05-03T12:00:00Z", "endDate": "2014-05-03T12:30:00Z", "activityType": "walking", "manualActivityType": true],
        ]
        for (i, d) in items.enumerated() {
            try JSONSerialization.data(withJSONObject: d).write(to: tiDir.appendingPathComponent("M\(i).json"))
        }

        var rawSamples: [[String: Any]] = []
        let t1Start = try XCTUnwrap(ArcDateHelper.parseISO8601("2014-05-03T08:00:00Z"))
        for k in 0...6 {
            let lat = 45.4655 + Double(k) * 0.00075 // ~500m in 6 min (~5 km/h)
            rawSamples.append([
                "sampleId": "M-T1-\(k)", "date": iso.string(from: t1Start.addingTimeInterval(Double(k) * 60)),
                "timelineItemId": "T1", "confirmedType": "walking",
                "location": ["latitude": lat, "longitude": 9.1900, "horizontalAccuracy": 0.0, "speed": -1.0]
            ])
        }

        // T2: City car with traffic-light stops (avg ~21 km/h, moving bursts ~45 km/h, confirmedType=nil!)
        let t2Start = try XCTUnwrap(ArcDateHelper.parseISO8601("2014-05-03T09:00:00Z"))
        var curLat = 45.4700
        for k in 0...20 {
            if k % 2 == 1 { curLat += 0.0067 } // ~745m in 60s = 44.7 km/h moving; 0m in stopped min -> ~22 km/h avg
            rawSamples.append([
                "sampleId": "M-T2-\(k)", "date": iso.string(from: t2Start.addingTimeInterval(Double(k) * 60)),
                "timelineItemId": "T2",
                "location": ["latitude": curLat, "longitude": 9.1900, "horizontalAccuracy": 0.0, "speed": -1.0]
            ])
        }

        // T3: 18 km in 30 min = 36 km/h with bogus classifiedType="walking" and confirmedType=nil!
        let t3Start = try XCTUnwrap(ArcDateHelper.parseISO8601("2014-05-03T12:00:00Z"))
        for k in 0...30 {
            let lat = 45.5300 + Double(k) * (0.162 / 30.0) // ~18 km in 30m = 36 km/h
            rawSamples.append([
                "sampleId": "M-T3-\(k)", "date": iso.string(from: t3Start.addingTimeInterval(Double(k) * 60)),
                "timelineItemId": "T3", "classifiedType": "walking",
                "location": ["latitude": lat, "longitude": 9.1900, "horizontalAccuracy": 0.0, "speed": -1.0]
            ])
        }

        try JSONSerialization.data(withJSONObject: rawSamples).gzipped()
            .write(to: sampleDir.appendingPathComponent("2014-W18.json.gz"))

        let storage = MockArcStorage()
        let scan = ArcBackupScanner.scan(rootURL: tmp, isExternalFolder: true, storage: storage)
        var opts = ArcImportOptions()
        opts.importPlaces = false
        opts.importTimeline = true
        let report = await ArcBackupImporter.runImport(scan: scan, options: opts, storage: storage) { _ in }

        XCTAssertEqual(report.daysCreated, 1)
        let day = try XCTUnwrap(storage.gpxFiles["2014-05-03"])
        XCTAssertEqual(day.tracks.count, 3)
        XCTAssertEqual(day.tracks[0].type, "walking", "Confirmed Moves walk must remain walking")
        XCTAssertEqual(day.tracks[1].type, "automotive", "Moves city car averaging 21 km/h with 45 km/h bursts must be automotive, not cycling")
        XCTAssertEqual(day.tracks[2].type, "automotive", "Moves 36 km/h 18km drive with bogus classifiedType=walking must be automotive, not running")

        // Ensure Moves transport trackpoints do NOT get fabricated <Walking>True</Walking> flags!
        let t3Points = day.tracks[2].segments.flatMap(\.points)
        XCTAssertFalse(t3Points.contains(where: { $0.extensions?["Walking"].text == "True" }))
    }

    func testArcPhysicalSpeedSanityPreventsUsainBoltRunningAndCityCarCycling() {
        // 35 km/h running for 18 km -> automotive
        let boltStats = ArcBackupImporter.TrackSpeedStats(distanceMeters: 18_000, durationSeconds: 1850, gpsAvgKmh: 35.0, p90Kmh: 62.0, maxJumpMeters: 800)
        XCTAssertEqual(ArcBackupImporter.enforcePhysicalSpeedSanity(type: "running", stats: boltStats), "automotive")

        // Normal 12 km/h run for 5 km -> stays running
        let realRun = ArcBackupImporter.TrackSpeedStats(distanceMeters: 5_000, durationSeconds: 1500, gpsAvgKmh: 12.0, p90Kmh: 15.0, maxJumpMeters: 200)
        XCTAssertEqual(ArcBackupImporter.enforcePhysicalSpeedSanity(type: "running", stats: realRun), "running")

        // City car mislabeled as cycling (21 km/h avg, 45 km/h p90 over 29 km) -> automotive
        let cityCar = ArcBackupImporter.TrackSpeedStats(distanceMeters: 29_000, durationSeconds: 5000, gpsAvgKmh: 21.0, p90Kmh: 45.4, maxJumpMeters: 1200)
        XCTAssertEqual(ArcBackupImporter.enforcePhysicalSpeedSanity(type: "cycling", stats: cityCar), "automotive")

        // Normal bike commute (16 km/h avg, 24 km/h p90 over 6 km) -> stays cycling
        let realBike = ArcBackupImporter.TrackSpeedStats(distanceMeters: 6_000, durationSeconds: 1350, gpsAvgKmh: 16.0, p90Kmh: 24.0, maxJumpMeters: 300)
        XCTAssertEqual(ArcBackupImporter.enforcePhysicalSpeedSanity(type: "cycling", stats: realBike), "cycling")

        // High-speed train (128 km/h avg, 258 km/h p90 over 139 km) -> train
        let highSpeedTrain = ArcBackupImporter.TrackSpeedStats(distanceMeters: 139_400, durationSeconds: 3915, gpsAvgKmh: 128.2, p90Kmh: 258.2, maxJumpMeters: 3000)
        XCTAssertEqual(ArcBackupImporter.enforcePhysicalSpeedSanity(type: "automotive", stats: highSpeedTrain), "train")

        // Bogus plane around city (22 km/h for 10 km, or 67 km/h for 87 km) -> automotive (NOT plane!)
        let slowPlane = ArcBackupImporter.TrackSpeedStats(distanceMeters: 10_140, durationSeconds: 1800, gpsAvgKmh: 22.0, p90Kmh: 45.0, maxJumpMeters: 5_900)
        XCTAssertEqual(ArcBackupImporter.enforcePhysicalSpeedSanity(type: "plane", stats: slowPlane), "automotive")
        let highwayPlane = ArcBackupImporter.TrackSpeedStats(distanceMeters: 87_240, durationSeconds: 4680, gpsAvgKmh: 67.0, p90Kmh: 125.0, maxJumpMeters: 1_760)
        XCTAssertEqual(ArcBackupImporter.enforcePhysicalSpeedSanity(type: "plane", stats: highwayPlane), "automotive")

        // Real airplane-mode flight (600 km with mid-flight GPS dropout jump of 580 km) -> stays plane!
        let realFlight = ArcBackupImporter.TrackSpeedStats(distanceMeters: 600_000, durationSeconds: 5400, gpsAvgKmh: 400.0, p90Kmh: 650.0, maxJumpMeters: 580_000)
        XCTAssertEqual(ArcBackupImporter.enforcePhysicalSpeedSanity(type: "plane", stats: realFlight), "plane")
    }

    func testArcBogusMovesAirplaneTimezoneSpillCenterlessVisitAndSamePlaceGapBridge() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("arc-holes-planes-\(UUID().uuidString)")
        let tiDir = tmp.appendingPathComponent("TimelineItem")
        let sampleDir = tmp.appendingPathComponent("LocomotionSample")
        try FileManager.default.createDirectory(at: tiDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sampleDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let casa = Place(placeId: "CASA-ID", name: "Casa", center: Center(latitude: 45.4897, longitude: 9.2439), radius: 50)
        let iso = ISO8601DateFormatter()

        // 1. 2017-01-31T23:05Z -> 23:18Z (= 2017-02-01 00:05..00:18 CET in Milan!)
        //    Moves-era track with 1/10 bogus classifiedType="airplane" (must become automotive, NOT plane, AND create 2017-02-01!)
        // 2. 2017-02-02: NO items on 2017-02-02, then 2017-02-03 starts at Casa (centerless visit with only placeId!)
        //    -> 2017-02-02 MUST be bridged as a 00:00 Casa stay AND 2017-02-03 centerless visit MUST NOT be dropped!
        let items: [[String: Any]] = [
            ["itemId": "SPILL-TRK", "isVisit": false, "startDate": "2017-01-31T23:05:00Z", "endDate": "2017-01-31T23:18:00Z", "activityType": "walking", "manualActivityType": true],
            ["itemId": "CENTERLESS-V", "isVisit": true, "startDate": "2017-02-03T10:00:00Z", "endDate": "2017-02-04T09:00:00Z", "placeId": "CASA-ID"]
        ]
        for (i, d) in items.enumerated() {
            try JSONSerialization.data(withJSONObject: d).write(to: tiDir.appendingPathComponent("H\(i).json"))
        }

        // Build Moves-era samples (secondsFromGMT=nil, hAcc=0, speed=-1) ending at Casa (45.4897, 9.2439)
        var rawSamples: [[String: Any]] = []
        let tStart = try XCTUnwrap(ArcDateHelper.parseISO8601("2017-01-31T23:05:00Z"))
        for k in 0...10 {
            let frac = Double(k) / 10.0
            let lat = 45.4500 + frac * (45.4897 - 45.4500) // ~4.4 km in 13 min = ~20 km/h
            let lon = 9.2439
            var s: [String: Any] = [
                "sampleId": "SP-\(k)",
                "date": iso.string(from: tStart.addingTimeInterval(Double(k) * 78.0)),
                "timelineItemId": "SPILL-TRK",
                "classifiedType": k == 5 ? "airplane" : "walking",
                "location": ["latitude": lat, "longitude": lon, "horizontalAccuracy": 0.0, "speed": -1.0]
            ]
            if k == 10 { s["location"] = ["latitude": 45.4897, "longitude": 9.2439, "horizontalAccuracy": 0.0, "speed": -1.0] }
            rawSamples.append(s)
        }
        try JSONSerialization.data(withJSONObject: rawSamples).gzipped()
            .write(to: sampleDir.appendingPathComponent("2017-W05.json.gz"))

        let storage = MockArcStorage(places: [casa])
        let scan = ArcBackupScanner.scan(rootURL: tmp, isExternalFolder: true, storage: storage)
        var opts = ArcImportOptions()
        opts.importPlaces = false
        opts.importTimeline = true
        let report = await ArcBackupImporter.runImport(scan: scan, options: opts, storage: storage) { _ in }

        XCTAssertGreaterThanOrEqual(report.daysCreated, 3)

        // 2017-02-01 MUST exist (CET local midnight spillover from 2017-01-31T23:05Z) and track must be automotive, NOT plane!
        let feb1 = try XCTUnwrap(storage.gpxFiles["2017-02-01"], "2017-02-01 must not be dropped due to UTC vs CET midnight spillover")
        XCTAssertEqual(feb1.tracks.count, 1)
        XCTAssertEqual(feb1.tracks[0].type, "automotive", "1/11 bogus classifiedType=airplane at 20 km/h must become automotive, not plane")

        // 2017-02-02 MUST be bridged as a midnight stay at Casa!
        let feb2 = try XCTUnwrap(storage.gpxFiles["2017-02-02"], "1-day stay-at-same-place hole 2017-02-02 should be bridged with Casa stay")
        XCTAssertEqual(feb2.waypoints.count, 1)
        XCTAssertEqual(feb2.waypoints[0].name, "Casa")

        // 2017-02-03 & 2017-02-04 centerless multi-day visit with placeId=CASA-ID MUST NOT be dropped!
        let feb3 = try XCTUnwrap(storage.gpxFiles["2017-02-03"], "Centerless visit with valid placeId must resolve coordinates from Place")
        XCTAssertEqual(feb3.waypoints.first?.name, "Casa")
        let feb4 = try XCTUnwrap(storage.gpxFiles["2017-02-04"], "Multi-day centerless visit carryover must persist onto next day")
        XCTAssertEqual(feb4.waypoints.first?.name, "Casa")
    }

    func testArcPhysicalSpeedSanityPreventsFlightClassifiedAsCycling() throws {
        // Simulates Helsinki -> Milan flight (1,900 km in 3 hours) whose taxiing samples had CoreMotion "cycling"
        let takeoff = try XCTUnwrap(ArcDateHelper.parseISO8601("2023-04-26T17:08:55Z"))
        let landing = try XCTUnwrap(ArcDateHelper.parseISO8601("2023-04-26T20:10:45Z"))
        let p1 = ArcSamplePoint(
            sampleId: "F1", date: takeoff, lastSaved: "",
            lat: 60.3172, lon: 24.9633, altitude: 55, horizontalAccuracy: 10, verticalAccuracy: nil,
            speed: 5, course: 210, secondsFromGMT: 10800, stepHz: 0, movingState: "moving",
            recordingState: "recording", timelineItemId: nil, classifiedType: "cycling",
            confirmedType: nil, coreMotionActivityType: "cycling"
        )
        let p2 = ArcSamplePoint(
            sampleId: "F2", date: landing, lastSaved: "",
            lat: 45.6739, lon: 9.7042, altitude: 238, horizontalAccuracy: 10, verticalAccuracy: nil,
            speed: 5, course: 210, secondsFromGMT: 7200, stepHz: 0, movingState: "moving",
            recordingState: "recording", timelineItemId: nil, classifiedType: "cycling",
            confirmedType: nil, coreMotionActivityType: "cycling"
        )
        XCTAssertEqual(ArcBackupImporter.enforcePhysicalSpeedSanity(type: "cycling", points: [p1, p2]), "plane")
    }

    func testArcPlaceReimportRepairsZeroRadiusAndIsIdempotent() async throws {
        // Reproduces real-world bug: legacy places.json contained Arc places with radius == 0.
        // mergedPlace(radiusHandling: .smaller) previously kept radius = min(50, 0) = 0, causing
        // PlaceManager.editPlace to throw PlaceError.invalidRadius and abort saving places.json,
        // making the remaining new places show up as "+N added" on every subsequent re-import!
        let legacyZeroRadius = Place(
            placeId: "9BE64684-B279-4758-90CB-8F56925E773E",
            name: "Areoclub Monte Cornizzolo",
            center: Center(latitude: 45.815395, longitude: 9.317356),
            radius: 0,
            streetAddress: "Suello",
            secondsFromGMT: nil
        )
        let importedZeroRadius = Place(
            placeId: "9BE64684-B279-4758-90CB-8F56925E773E",
            name: "Areoclub Monte Cornizzolo",
            center: Center(latitude: 45.815395, longitude: 9.317356),
            radius: 50,
            streetAddress: "Suello",
            secondsFromGMT: 3600
        )

        for mode in ImportPlacesView.RadiusHandlingOption.allCases {
            let opts = ImportOptions(
                ignoreDuplicates: false,
                addIdToExisting: true,
                radiusHandling: mode,
                overwriteExistingMetadata: false,
                mergeMetadata: true,
                duplicateDistanceThreshold: 20
            )
            let (merged, changed) = ImportProgressView.mergedPlace(
                existing: legacyZeroRadius,
                imported: importedZeroRadius,
                options: opts
            )
            XCTAssertTrue(changed)
            XCTAssertEqual(merged.radius, 50.0, "Mode \(mode.rawValue) must repair legacy radius == 0")
            XCTAssertEqual(merged.secondsFromGMT, 3600)
        }

        // Now run a full 2-pass ArcBackupImporter test with strict PlaceManager-like validation
        final class ValidatingPlaceStorage: ArcImportStorage, @unchecked Sendable {
            private let lock = NSLock()
            var places: [Place]
            init(places: [Place]) { self.places = places }
            func loadAllPlaces() -> [Place] { lock.withLock { places } }
            func savePlaces(added: [Place], edited: [(original: Place, edited: Place)]) throws {
                try lock.withLock {
                    for p in added {
                        guard p.radius.isFinite && p.radius > 0 else {
                            throw PlaceError.invalidRadius("Radius must be greater than 0")
                        }
                        places.append(p)
                    }
                    for pair in edited {
                        guard pair.edited.radius.isFinite && pair.edited.radius > 0 else {
                            throw PlaceError.invalidRadius("Radius must be greater than 0")
                        }
                        guard let idx = places.firstIndex(where: { $0.placeId == pair.original.placeId }) else {
                            throw PlaceError.placeNotFound
                        }
                        places[idx] = pair.edited
                    }
                }
            }
            func existingGpxDateStrings() -> Set<String> { [] }
            func loadGpx(dateString: String) -> ([GPXWaypoint], [GPXTrack]) { ([], []) }
            func saveGpx(waypoints: [GPXWaypoint], tracks: [GPXTrack], dateString: String, createBackup: Bool) -> Bool { true }
        }

        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("ArcZeroRadiusTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }
        let placeDir = tmpRoot.appendingPathComponent("Place/9", isDirectory: true)
        try FileManager.default.createDirectory(at: placeDir, withIntermediateDirectories: true)

        // 1. Existing zero-radius place in backup (with mean: 0 and secondsFromGMT: 3600)
        let zeroArcJSON = """
        {"placeId":"9BE64684-B279-4758-90CB-8F56925E773E","name":"Areoclub Monte Cornizzolo","streetAddress":"Suello","secondsFromGMT":3600,"center":{"latitude":45.815395,"longitude":9.317356},"radius":{"mean":0,"sd":0}}
        """
        try zeroArcJSON.data(using: .utf8)!.write(to: placeDir.appendingPathComponent("9BE64684-B279-4758-90CB-8F56925E773E.json"))

        // 2. Two backup files representing the same newly added place (same name within 5m) -> must add once and update in-place!
        let newPlace1 = """
        {"placeId":"94447FD8-E1C7-4099-9782-54A50877B9C0","name":"Riihiniemen uimaranta","center":{"latitude":61.47213,"longitude":23.89271},"radius":{"mean":12,"sd":2}}
        """
        let newPlace2 = """
        {"placeId":"94447FD8-E1C7-4099-9782-54A50877B9C1","name":"Riihiniemen uimaranta","streetAddress":"Beach Rd","center":{"latitude":61.47214,"longitude":23.89272},"radius":{"mean":15,"sd":2}}
        """
        try newPlace1.data(using: .utf8)!.write(to: placeDir.appendingPathComponent("94447FD8-E1C7-4099-9782-54A50877B9C0.json"))
        try newPlace2.data(using: .utf8)!.write(to: placeDir.appendingPathComponent("94447FD8-E1C7-4099-9782-54A50877B9C1.json"))

        let storage = ValidatingPlaceStorage(places: [legacyZeroRadius])
        let scan = ArcBackupScanner.scan(rootURL: tmpRoot, isExternalFolder: true, storage: storage)

        var opts = ArcImportOptions()
        opts.importPlaces = true
        opts.importTimeline = false
        opts.isDryRun = false

        // Run 1: repairs legacy radius == 0, adds 1 new place (merging its duplicate in-place), 0 errors
        let run1 = await ArcBackupImporter.runImport(scan: scan, options: opts, storage: storage) { _ in }
        XCTAssertTrue(run1.errors.isEmpty, "Run 1 errors: \(run1.errors)")
        XCTAssertEqual(run1.placesAdded, 1)
        XCTAssertEqual(run1.placesMerged, 1)
        let repaired = try XCTUnwrap(storage.places.first(where: { $0.placeId == legacyZeroRadius.placeId }))
        XCTAssertEqual(repaired.radius, 50.0)
        XCTAssertEqual(repaired.secondsFromGMT, 3600)

        // Run 2: completely idempotent (+0 added, 0 merged, 0 errors!)
        let run2 = await ArcBackupImporter.runImport(scan: scan, options: opts, storage: storage) { _ in }
        XCTAssertTrue(run2.errors.isEmpty, "Run 2 errors: \(run2.errors)")
        XCTAssertEqual(run2.placesAdded, 0)
        XCTAssertEqual(run2.placesMerged, 0)
    }

    func testArcImporterRealUserBackupDryRunSmoke() async throws {
        // Set RUN_REAL_ARC_BACKUP_TEST=1 in scheme env to execute the full 180k-file real-data dry-run (~2.5m in Debug).
        guard ProcessInfo.processInfo.environment["RUN_REAL_ARC_BACKUP_TEST"] == "1" else {
            return
        }
        let backupRoot = URL(fileURLWithPath: "/Users/marco/Documents/Scripting/Arc Importer v2/Backups")
        let placesURL = URL(fileURLWithPath: "/Users/marco/Documents/GitHub/Life2Gpx/Docs/Places/places.json")
        guard FileManager.default.fileExists(atPath: backupRoot.path),
              FileManager.default.fileExists(atPath: placesURL.path) else {
            return
        }

        let placesData = try Data(contentsOf: placesURL)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let userPlaces = try decoder.decode([Place].self, from: placesData)
        let storage = MockArcStorage(places: userPlaces)

        let scan = ArcBackupScanner.scan(rootURL: backupRoot, isExternalFolder: true, storage: storage)
        XCTAssertGreaterThan(scan.placeFileCount, 1000)
        XCTAssertGreaterThan(scan.uniqueWeekCount, 500)

        // Dry run a targeted 5-day window covering 2021-04-24 (corrupt 2,723-item flip-flop day!)
        var opts = ArcImportOptions()
        opts.isDryRun = true
        opts.importPlaces = true
        opts.importTimeline = true
        opts.useDateRangeFilter = true
        opts.startDate = try XCTUnwrap(ArcDateHelper.parseISO8601("2021-04-23T00:00:00Z"))
        opts.endDate = try XCTUnwrap(ArcDateHelper.parseISO8601("2021-04-25T23:59:59Z"))

        let report = await ArcBackupImporter.runImport(scan: scan, options: opts, storage: storage) { _ in }
        print("[RealArcDryRun] Elapsed: \(String(format: "%.2f", report.endedAt.timeIntervalSince(report.startedAt)))s | placesAdded=\(report.placesAdded) placesMerged=\(report.placesMerged) daysCreated=\(report.daysCreated) corruptRepaired=\(report.corruptDaysRepaired)")
        for day in report.dayPreviews {
            print("[RealArcDryRun]   \(day.dateString) (\(day.action), corrupt=\(day.wasCorruptRepaired), raw=\(day.rawArcItemCount) -> \(day.visitCount)w/\(day.trackCount)t, rt=\(day.roundTripsAbsorbed))")
            for item in day.items {
                print("[RealArcDryRun]     \(item.localTimeString) | \(item.isVisit ? "WPT" : "TRK") | \(item.label) (\(item.pointCount) pts, \(item.steps) stp)")
            }
        }
        XCTAssertTrue(report.isDryRun)
        XCTAssertEqual(storage.savedPlacesCalls, 0)
        XCTAssertTrue(storage.savedGpxCalls.isEmpty)
        XCTAssertTrue(report.corruptDaysRepaired.contains("2021-04-24"), "Real corrupt day 2021-04-24 must be detected & repaired")
        if let day24 = report.dayPreviews.first(where: { $0.dateString == "2021-04-24" }) {
            XCTAssertTrue(day24.wasCorruptRepaired)
            XCTAssertLessThanOrEqual(day24.visitCount + day24.trackCount, 10, "2,723 corrupt items should collapse into a clean single-digit day timeline")
        } else {
            XCTFail("Expected preview for 2021-04-24")
        }
    }

    private func makeTrack(type: String?, pointCount: Int, startingAt start: Date) -> GPXTrack {
        let track = GPXTrack()
        track.type = type
        let segment = GPXTrackSegment()
        for index in 0..<pointCount {
            let point = GPXTrackPoint(latitude: Double(index), longitude: Double(index))
            point.time = start.addingTimeInterval(Double(index))
            segment.add(trackpoint: point)
        }
        track.add(trackSegment: segment)
        return track
    }

    private func makeWaypoint(at time: Date) -> GPXWaypoint {
        let waypoint = GPXWaypoint(latitude: 0, longitude: 0)
        waypoint.time = time
        return waypoint
    }

}
