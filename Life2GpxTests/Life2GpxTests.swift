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
