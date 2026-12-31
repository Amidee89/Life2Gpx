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
        let key = "notifyOfSavedUnknownTrackTypes"
        let existing = UserDefaults.standard.object(forKey: key)
        UserDefaults.standard.removeObject(forKey: key)
        defer {
            if let existing {
                UserDefaults.standard.set(existing, forKey: key)
            }
        }
        XCTAssertFalse(SettingsManager.shared.notifyOfSavedUnknownTrackTypes)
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

    // MARK: - Bundle 1: Track Auto-Merge, Protection, Departure Estimation & Zero-Point Tracks

    func testPostEditAutoMergeContiguousSameTypeAndRespectsWaypoints() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        // Scenario 1: [Home 0s] -> [walking 60..120s] -> [walking (edited, confirmed) 120..180s] -> [walking 180..240s] -> [Office 240s]
        let home = makeWaypoint(at: t0)
        let office = makeWaypoint(at: t0.addingTimeInterval(240))
        let tr1 = makeTrack(type: "walking", pointCount: 3, startingAt: t0.addingTimeInterval(60))
        let tr2 = makeTrack(type: "walking", pointCount: 3, startingAt: t0.addingTimeInterval(120))
        GPXUtils.setUserConfirmed(true, for: tr2)
        let tr3 = makeTrack(type: "walking", pointCount: 3, startingAt: t0.addingTimeInterval(180))

        var tracks = [tr1, tr2, tr3]
        let result = AutomaticTrackMerger.mergeContiguousTracksAround(
            index: 1,
            tracks: &tracks,
            waypoints: [home, office],
            mergeSameKnownType: true,
            absorbAdjacentSmallUnknowns: false,
            maximumUnknownPoints: 2,
            minimumKnownPoints: 3
        )
        XCTAssertEqual(result.sameTypeTracksMerged, 2)
        XCTAssertEqual(result.unknownTracksAbsorbed, 0)
        XCTAssertEqual(tracks.count, 1)
        XCTAssertEqual(GPXUtils.trackPointCount(tracks[0]), 9)
        XCTAssertTrue(GPXUtils.isUserConfirmedTrack(tracks[0]))

        // Scenario 2: Intervening visit between two same-type tracks must block merge
        let midVisit = makeWaypoint(at: t0.addingTimeInterval(150))
        let a = makeTrack(type: "walking", pointCount: 3, startingAt: t0.addingTimeInterval(60))
        let b = makeTrack(type: "walking", pointCount: 3, startingAt: t0.addingTimeInterval(180))
        var separatedTracks = [a, b]
        let blocked = AutomaticTrackMerger.mergeContiguousTracksAround(
            index: 1,
            tracks: &separatedTracks,
            waypoints: [home, midVisit, office],
            mergeSameKnownType: true,
            absorbAdjacentSmallUnknowns: false,
            maximumUnknownPoints: 2,
            minimumKnownPoints: 3
        )
        XCTAssertFalse(blocked.didMerge)
        XCTAssertEqual(separatedTracks.count, 2)

        // Scenario 3: Visit at exact boundary (start of later track) blocks merge,
        // while visit at exact start of 1-pt earlier track does NOT block merge.
        let boundaryVisit = makeWaypoint(at: t0.addingTimeInterval(120))
        let c1 = makeTrack(type: "cycling", pointCount: 3, startingAt: t0.addingTimeInterval(60)) // 60..62
        let c2 = makeTrack(type: "cycling", pointCount: 3, startingAt: t0.addingTimeInterval(120)) // 120..122
        var boundaryTracks = [c1, c2]
        let blockedBoundary = AutomaticTrackMerger.mergeContiguousTracksAround(
            index: 0,
            tracks: &boundaryTracks,
            waypoints: [boundaryVisit],
            mergeSameKnownType: true,
            absorbAdjacentSmallUnknowns: false,
            maximumUnknownPoints: 2,
            minimumKnownPoints: 3
        )
        XCTAssertFalse(blockedBoundary.didMerge)

        let startVisit = makeWaypoint(at: t0.addingTimeInterval(60))
        let onePt = makeTrack(type: "cycling", pointCount: 1, startingAt: t0.addingTimeInterval(60))
        let follow = makeTrack(type: "cycling", pointCount: 3, startingAt: t0.addingTimeInterval(90))
        var onePtTracks = [onePt, follow]
        let mergedOnePt = AutomaticTrackMerger.mergeContiguousTracksAround(
            index: 1,
            tracks: &onePtTracks,
            waypoints: [startVisit],
            mergeSameKnownType: true,
            absorbAdjacentSmallUnknowns: false,
            maximumUnknownPoints: 2,
            minimumKnownPoints: 3
        )
        XCTAssertEqual(mergedOnePt.sameTypeTracksMerged, 1)
        XCTAssertEqual(onePtTracks.count, 1)
    }

    func testPostEditRecheckAbsorbsAdjacentSmallUnknownTracks() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        let leadingUnknown = makeTrack(type: nil, pointCount: 2, startingAt: t0.addingTimeInterval(60))
        let assignedAuto = makeTrack(type: "automotive", pointCount: 5, startingAt: t0.addingTimeInterval(120))
        let trailingSmallUnknown = makeTrack(type: "unknown", pointCount: 1, startingAt: t0.addingTimeInterval(180))
        let trailingLargeUnknown = makeTrack(type: nil, pointCount: 4, startingAt: t0.addingTimeInterval(240))

        var tracks = [leadingUnknown, assignedAuto, trailingSmallUnknown, trailingLargeUnknown]
        let result = AutomaticTrackMerger.mergeContiguousTracksAround(
            index: 1,
            tracks: &tracks,
            waypoints: [],
            mergeSameKnownType: false,
            absorbAdjacentSmallUnknowns: true,
            maximumUnknownPoints: 2,
            minimumKnownPoints: 3
        )
        XCTAssertEqual(result.sameTypeTracksMerged, 0)
        XCTAssertEqual(result.unknownTracksAbsorbed, 2)
        XCTAssertEqual(tracks.count, 2)
        XCTAssertEqual(tracks[0].type, "automotive")
        XCTAssertEqual(GPXUtils.trackPointCount(tracks[0]), 8)
        XCTAssertEqual(GPXUtils.trackPointCount(tracks[1]), 4)

        // Confirmed unknown track must NOT be absorbed
        let confirmedUnknown = makeTrack(type: nil, pointCount: 1, startingAt: t0.addingTimeInterval(60))
        GPXUtils.setUserConfirmed(true, for: confirmedUnknown)
        let known = makeTrack(type: "walking", pointCount: 5, startingAt: t0.addingTimeInterval(120))
        var protectedTracks = [confirmedUnknown, known]
        let protectedRes = AutomaticTrackMerger.mergeContiguousTracksAround(
            index: 1,
            tracks: &protectedTracks,
            waypoints: [],
            mergeSameKnownType: false,
            absorbAdjacentSmallUnknowns: true,
            maximumUnknownPoints: 2,
            minimumKnownPoints: 3
        )
        XCTAssertFalse(protectedRes.didMerge)
        XCTAssertEqual(protectedTracks.count, 2)
    }

    func testTrackUserConfirmedAndActiveTrackProtection() {
        let now = Date()
        let track = makeTrack(type: "train", pointCount: 4, startingAt: now.addingTimeInterval(-300))
        XCTAssertFalse(GPXUtils.isUserConfirmedTrack(track))

        GPXUtils.setUserConfirmed(true, for: track)
        XCTAssertTrue(GPXUtils.isUserConfirmedTrack(track))

        let copied = GPXUtils.deepCopyTrack(track)
        XCTAssertTrue(GPXUtils.isUserConfirmedTrack(copied))

        let (_, exportedTracks) = GPXUtils.exportFilteredCopy(
            waypoints: [],
            tracks: [track],
            settings: GPXExportSettings()
        )
        XCTAssertEqual(exportedTracks.count, 1)
        XCTAssertTrue(GPXUtils.isUserConfirmedTrack(exportedTracks[0]))

        let (split1, split2) = GPXUtils.splitTrack(track, at: now.addingTimeInterval(-299))
        XCTAssertTrue(GPXUtils.isUserConfirmedTrack(split1))
        XCTAssertTrue(GPXUtils.isUserConfirmedTrack(split2))

        GPXUtils.setUserConfirmed(false, for: track)
        XCTAssertFalse(GPXUtils.isUserConfirmedTrack(track))

        // Active current track detection
        let olderTrack = makeTrack(type: "walking", pointCount: 3, startingAt: now.addingTimeInterval(-3600))
        let openCurrentTrack = makeTrack(type: "automotive", pointCount: 3, startingAt: now.addingTimeInterval(-120))
        let earlierVisit = makeWaypoint(at: now.addingTimeInterval(-600))
        let closingVisit = makeWaypoint(at: now.addingTimeInterval(-10))

        XCTAssertTrue(AutomaticTrackMerger.isTrackCurrentlyActive(
            openCurrentTrack,
            in: [olderTrack, openCurrentTrack],
            waypoints: [earlierVisit],
            fileDate: now
        ))
        XCTAssertFalse(AutomaticTrackMerger.isTrackCurrentlyActive(
            olderTrack,
            in: [olderTrack, openCurrentTrack],
            waypoints: [earlierVisit],
            fileDate: now
        ))
        XCTAssertFalse(AutomaticTrackMerger.isTrackCurrentlyActive(
            openCurrentTrack,
            in: [olderTrack, openCurrentTrack],
            waypoints: [earlierVisit, closingVisit],
            fileDate: now
        ))
        XCTAssertFalse(AutomaticTrackMerger.isTrackCurrentlyActive(
            openCurrentTrack,
            in: [openCurrentTrack],
            waypoints: [],
            fileDate: now.addingTimeInterval(-86_400)
        ))
    }

    func testStationaryDepartureEstimatorWithCoreMotionHistory() {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let windowStart = base // 00:00 offset
        let windowEnd = base.addingTimeInterval(3 * 3600 + 45 * 60) // +3h45m

        // 1. Kitchen walk at +1h00m followed by stationary at +1h01m, then real departure at +3h32m
        let history1 = [
            MotionHistoryEntry(startDate: base, stationary: true, confidence: .high),
            MotionHistoryEntry(startDate: base.addingTimeInterval(3600), walking: true, confidence: .high),
            MotionHistoryEntry(startDate: base.addingTimeInterval(3660), stationary: true, confidence: .high),
            MotionHistoryEntry(startDate: base.addingTimeInterval(3 * 3600 + 32 * 60), walking: true, confidence: .high),
            MotionHistoryEntry(startDate: base.addingTimeInterval(3 * 3600 + 35 * 60), automotive: true, confidence: .high)
        ]
        XCTAssertEqual(
            StationaryDepartureEstimator.estimateMovementStart(activities: history1, windowStart: windowStart, windowEnd: windowEnd),
            base.addingTimeInterval(3 * 3600 + 32 * 60)
        )

        // 2. Brief trailing crosswalk pause (30s) right before GPS lock -> still finds departure at +3h32m
        let history2 = [
            MotionHistoryEntry(startDate: base, stationary: true, confidence: .high),
            MotionHistoryEntry(startDate: base.addingTimeInterval(3 * 3600 + 32 * 60), walking: true, confidence: .high),
            MotionHistoryEntry(startDate: windowEnd.addingTimeInterval(-30), stationary: true, confidence: .high)
        ]
        XCTAssertEqual(
            StationaryDepartureEstimator.estimateMovementStart(activities: history2, windowStart: windowStart, windowEnd: windowEnd),
            base.addingTimeInterval(3 * 3600 + 32 * 60)
        )

        // 3. Long trailing stationary after old kitchen walk (2h44m stationary before GPS fix) -> returns nil (fallback)
        let history3 = [
            MotionHistoryEntry(startDate: base, stationary: true, confidence: .high),
            MotionHistoryEntry(startDate: base.addingTimeInterval(3600), walking: true, confidence: .high),
            MotionHistoryEntry(startDate: base.addingTimeInterval(3660), stationary: true, confidence: .high)
        ]
        XCTAssertNil(
            StationaryDepartureEstimator.estimateMovementStart(activities: history3, windowStart: windowStart, windowEnd: windowEnd)
        )

        // 4. Pure stationary (train/plane tray table) -> returns nil (fallback)
        let history4 = [
            MotionHistoryEntry(startDate: base, stationary: true, confidence: .high),
            MotionHistoryEntry(startDate: base.addingTimeInterval(7200), stationary: true, confidence: .medium)
        ]
        XCTAssertNil(
            StationaryDepartureEstimator.estimateMovementStart(activities: history4, windowStart: windowStart, windowEnd: windowEnd)
        )

        // 5. Active motion that started slightly before windowStart clamps to windowStart
        let history5 = [
            MotionHistoryEntry(startDate: base.addingTimeInterval(-120), stationary: true, confidence: .high),
            MotionHistoryEntry(startDate: base.addingTimeInterval(-30), walking: true, confidence: .high),
            MotionHistoryEntry(startDate: base.addingTimeInterval(30), walking: true, confidence: .high)
        ]
        XCTAssertEqual(
            StationaryDepartureEstimator.estimateMovementStart(activities: history5, windowStart: windowStart, windowEnd: base.addingTimeInterval(120)),
            windowStart
        )
    }

    func testZeroPointTracksPrunedAndIgnoredSafely() async {
        let emptyTrackNoSegments = GPXTrack()
        let emptyTrackEmptySegment = GPXTrack()
        emptyTrackEmptySegment.add(trackSegment: GPXTrackSegment())
        let validTrack = makeTrack(type: "walking", pointCount: 2, startingAt: Date())
        validTrack.add(trackSegment: GPXTrackSegment()) // stray empty segment inside valid track

        XCTAssertTrue(GPXUtils.isZeroPointTrack(emptyTrackNoSegments))
        XCTAssertTrue(GPXUtils.isZeroPointTrack(emptyTrackEmptySegment))
        XCTAssertFalse(GPXUtils.isZeroPointTrack(validTrack))

        // Zero-point tracks must NEVER fire ghost unknown-track notifications or recap counts
        XCTAssertFalse(NotificationManager.isUnknownTrack(emptyTrackNoSegments))
        XCTAssertFalse(NotificationManager.isUnknownTrack(emptyTrackEmptySegment))
        let recap = NotificationManager.extractDailyRecapData(
            waypoints: [],
            tracks: [emptyTrackNoSegments, emptyTrackEmptySegment, validTrack]
        )
        XCTAssertEqual(recap.unknownTracksCount, 0)

        // ActivityRulesManager split & offline classification skip empty tracks cleanly
        XCTAssertTrue(ActivityRulesManager.shared.split(track: emptyTrackNoSegments).isEmpty)
        XCTAssertTrue(ActivityRulesManager.shared.split(track: emptyTrackEmptySegment).isEmpty)
        let offline = await ActivityRulesManager.shared.classifyOffline(
            track: emptyTrackEmptySegment,
            previousWaypoint: nil,
            nextWaypoint: nil
        )
        XCTAssertTrue(offline.isEmpty)

        // GPX export strips 0-point tracks and stray empty segments
        let (_, exportedTracks) = GPXUtils.exportFilteredCopy(
            waypoints: [],
            tracks: [emptyTrackNoSegments, emptyTrackEmptySegment, validTrack],
            settings: GPXExportSettings()
        )
        XCTAssertEqual(exportedTracks.count, 1)
        XCTAssertEqual(exportedTracks[0].segments.count, 1)
        XCTAssertEqual(GPXUtils.trackPointCount(exportedTracks[0]), 2)
    }

    func testAutoMergeConsecutiveSamePlaceVisitsPositionModesAndSteps() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let casa = Place(
            placeId: "CASA-1",
            name: "Casa",
            center: Center(latitude: 45.48960, longitude: 9.24370),
            radius: 100,
            previousIds: ["OLD-CASA"]
        )

        func makeVisit(lat: Double, lon: Double, ele: Double, offsetSec: TimeInterval, placeId: String, steps: Int) -> GPXWaypoint {
            let wp = GPXWaypoint(latitude: lat, longitude: lon)
            wp.elevation = ele
            wp.time = t0.addingTimeInterval(offsetSec)
            wp.name = "Casa"
            GPXUtils.updateExtension(for: wp, with: [
                GPXExtensionKey.placeId.rawValue: placeId,
                GPXExtensionKey.steps.rawValue: String(steps)
            ])
            return wp
        }

        // 3 consecutive visits inside Casa's 100m radius (first uses previousId!)
        func threeVisits() -> [GPXWaypoint] {
            [
                makeVisit(lat: 45.48950, lon: 9.24360, ele: 120.0, offsetSec: 0, placeId: "OLD-CASA", steps: 100),
                makeVisit(lat: 45.48960, lon: 9.24370, ele: 123.0, offsetSec: 600, placeId: "CASA-1", steps: 200),
                makeVisit(lat: 45.48970, lon: 9.24380, ele: 126.0, offsetSec: 1200, placeId: "CASA-1", steps: 50)
            ]
        }

        // 1. Earlier position mode (default) with addSteps = true
        var earlierWps = threeVisits()
        let earlierRes = AutomaticVisitMerger.mergeConsecutiveSamePlaceVisits(
            waypoints: &earlierWps,
            tracks: [],
            positionMode: .earlier,
            addSteps: true,
            places: [casa]
        )
        XCTAssertEqual(earlierRes.mergedPairsCount, 2)
        XCTAssertEqual(earlierWps.count, 1)
        XCTAssertEqual(earlierWps[0].time, t0)
        XCTAssertEqual(earlierWps[0].latitude ?? 0, 45.48950, accuracy: 1e-5)
        XCTAssertEqual(earlierWps[0].longitude ?? 0, 9.24360, accuracy: 1e-5)
        XCTAssertEqual(earlierWps[0].elevation ?? 0, 120.0, accuracy: 1e-3)
        XCTAssertEqual(earlierWps[0].extensions?["Steps"].text, "350")

        // 2. Later position mode (keeps earliest arrival time, later coordinates, sums steps)
        var laterWps = threeVisits()
        let laterRes = AutomaticVisitMerger.mergeConsecutiveSamePlaceVisits(
            waypoints: &laterWps,
            tracks: [],
            positionMode: .later,
            addSteps: true,
            places: [casa]
        )
        XCTAssertEqual(laterRes.mergedPairsCount, 2)
        XCTAssertEqual(laterWps.count, 1)
        XCTAssertEqual(laterWps[0].time, t0)
        XCTAssertEqual(laterWps[0].latitude ?? 0, 45.48970, accuracy: 1e-5)
        XCTAssertEqual(laterWps[0].longitude ?? 0, 9.24380, accuracy: 1e-5)
        XCTAssertEqual(laterWps[0].elevation ?? 0, 126.0, accuracy: 1e-3)
        XCTAssertEqual(laterWps[0].extensions?["Steps"].text, "350")

        // 3. Average position mode (true 3-point unweighted mean, addSteps = false preserves base steps)
        var avgWps = threeVisits()
        let avgRes = AutomaticVisitMerger.mergeConsecutiveSamePlaceVisits(
            waypoints: &avgWps,
            tracks: [],
            positionMode: .average,
            addSteps: false,
            places: [casa]
        )
        XCTAssertEqual(avgRes.mergedPairsCount, 2)
        XCTAssertEqual(avgWps.count, 1)
        XCTAssertEqual(avgWps[0].time, t0)
        XCTAssertEqual(avgWps[0].latitude ?? 0, 45.48960, accuracy: 1e-5)
        XCTAssertEqual(avgWps[0].longitude ?? 0, 9.24370, accuracy: 1e-5)
        XCTAssertEqual(avgWps[0].elevation ?? 0, 123.0, accuracy: 1e-3)
        XCTAssertEqual(avgWps[0].extensions?["Steps"].text, "100")
    }

    func testAutoMergeVisitsRespectsPolygonRadiusTracksAndSentinels() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        let polygonPlace = Place(
            placeId: "CAMPUS",
            name: "Campus",
            center: Center(latitude: 45.5000, longitude: 9.2000),
            radius: 50,
            perimeterPolygonPoints: [
                Center(latitude: 45.4990, longitude: 9.1990),
                Center(latitude: 45.4990, longitude: 9.2010),
                Center(latitude: 45.5010, longitude: 9.2010),
                Center(latitude: 45.5010, longitude: 9.1990)
            ]
        )

        func wp(_ lat: Double, _ lon: Double, _ sec: TimeInterval, placeId: String?) -> GPXWaypoint {
            let w = GPXWaypoint(latitude: lat, longitude: lon)
            w.time = t0.addingTimeInterval(sec)
            if let placeId {
                GPXUtils.updateExtension(for: w, with: [GPXExtensionKey.placeId.rawValue: placeId])
            }
            return w
        }

        // 1. Both inside polygon -> merges
        var insidePoly = [
            wp(45.4995, 9.1995, 0, placeId: "CAMPUS"),
            wp(45.5005, 9.2005, 300, placeId: "CAMPUS")
        ]
        let polyMerged = AutomaticVisitMerger.mergeConsecutiveSamePlaceVisits(
            waypoints: &insidePoly,
            tracks: [],
            positionMode: .earlier,
            addSteps: true,
            places: [polygonPlace]
        )
        XCTAssertEqual(polyMerged.mergedPairsCount, 1)
        XCTAssertEqual(insidePoly.count, 1)

        // 2. Second visit outside polygon (even with same PlaceId) -> does NOT merge
        var outsidePoly = [
            wp(45.5000, 9.2000, 0, placeId: "CAMPUS"),
            wp(45.5050, 9.2050, 300, placeId: "CAMPUS")
        ]
        let polyBlocked = AutomaticVisitMerger.mergeConsecutiveSamePlaceVisits(
            waypoints: &outsidePoly,
            tracks: [],
            positionMode: .earlier,
            addSteps: true,
            places: [polygonPlace]
        )
        XCTAssertFalse(polyBlocked.didMerge)
        XCTAssertEqual(outsidePoly.count, 2)

        // 3. Intervening track between two visits to same place -> does NOT merge
        var withMiddleTrack = [
            wp(45.5000, 9.2000, 0, placeId: "CAMPUS"),
            wp(45.5002, 9.2002, 600, placeId: "CAMPUS")
        ]
        let middleTrack = makeTrack(type: "walking", pointCount: 3, startingAt: t0.addingTimeInterval(120))
        let blockedByTrack = AutomaticVisitMerger.mergeConsecutiveSamePlaceVisits(
            waypoints: &withMiddleTrack,
            tracks: [middleTrack],
            positionMode: .earlier,
            addSteps: true,
            places: [polygonPlace]
        )
        XCTAssertFalse(blockedByTrack.didMerge)
        XCTAssertEqual(withMiddleTrack.count, 2)

        // 4. Tracks strictly before w1 and strictly after w2 do NOT block merge
        var withOuterTracks = [
            wp(45.5000, 9.2000, 100, placeId: "CAMPUS"),
            wp(45.5002, 9.2002, 300, placeId: "CAMPUS")
        ]
        let beforeTrack = makeTrack(type: "walking", pointCount: 3, startingAt: t0.addingTimeInterval(0)) // 0..2 <= 100
        let afterTrack = makeTrack(type: "walking", pointCount: 3, startingAt: t0.addingTimeInterval(300)) // 300..302 >= 300
        let mergedWithOuter = AutomaticVisitMerger.mergeConsecutiveSamePlaceVisits(
            waypoints: &withOuterTracks,
            tracks: [beforeTrack, afterTrack],
            positionMode: .earlier,
            addSteps: true,
            places: [polygonPlace]
        )
        XCTAssertEqual(mergedWithOuter.mergedPairsCount, 1)
        XCTAssertEqual(withOuterTracks.count, 1)

        // 5. Sentinel "-1" and unknown (nil) visits NEVER merge
        var sentinels = [
            wp(45.5000, 9.2000, 0, placeId: "-1"),
            wp(45.5000, 9.2000, 300, placeId: "-1"),
            wp(45.5000, 9.2000, 600, placeId: nil),
            wp(45.5000, 9.2000, 900, placeId: nil)
        ]
        let sentinelRes = AutomaticVisitMerger.mergeConsecutiveSamePlaceVisits(
            waypoints: &sentinels,
            tracks: [],
            positionMode: .earlier,
            addSteps: true,
            places: [polygonPlace]
        )
        XCTAssertFalse(sentinelRes.didMerge)
        XCTAssertEqual(sentinels.count, 4)
    }

    func testAutoMergeOnDeleteOnlyMergesAcrossDeletedRanges() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        // 1. Deleting a visit at t0+600 between two walking tracks merges ONLY those two,
        // leaving an unrelated earlier pair of walking tracks untouched!
        let earlyWalk1 = makeTrack(type: "walking", pointCount: 3, startingAt: t0.addingTimeInterval(0))
        let earlyWalk2 = makeTrack(type: "walking", pointCount: 3, startingAt: t0.addingTimeInterval(60))
        let lateWalk1 = makeTrack(type: "walking", pointCount: 3, startingAt: t0.addingTimeInterval(500))
        let lateWalk2 = makeTrack(type: "walking", pointCount: 3, startingAt: t0.addingTimeInterval(700))
        var tracks = [earlyWalk1, earlyWalk2, lateWalk1, lateWalk2]

        let trackRes = AutomaticTrackMerger.mergeContiguousTracksAcrossDeletedRanges(
            tracks: &tracks,
            waypoints: [],
            deletedRanges: [(start: t0.addingTimeInterval(600), end: t0.addingTimeInterval(600))],
            mergeSameKnownType: true,
            absorbAdjacentSmallUnknowns: true,
            maximumUnknownPoints: 2,
            minimumKnownPoints: 3
        )
        XCTAssertEqual(trackRes.sameTypeTracksMerged, 1)
        XCTAssertEqual(tracks.count, 3, "Only the tracks flanking the deleted 600s visit should merge")
        XCTAssertEqual(GPXUtils.trackPointCount(tracks[2]), 6)

        // 2. Deleting a spurious visit between a 2-pt unknown track and a 4-pt automotive track absorbs the unknown
        let smallUnknown = makeTrack(type: nil, pointCount: 2, startingAt: t0.addingTimeInterval(100))
        let autoTrack = makeTrack(type: "automotive", pointCount: 4, startingAt: t0.addingTimeInterval(300))
        var tracksWithUnknown = [smallUnknown, autoTrack]
        let unknownRes = AutomaticTrackMerger.mergeContiguousTracksAcrossDeletedRanges(
            tracks: &tracksWithUnknown,
            waypoints: [],
            deletedRanges: [(start: t0.addingTimeInterval(200), end: t0.addingTimeInterval(200))],
            mergeSameKnownType: true,
            absorbAdjacentSmallUnknowns: true,
            maximumUnknownPoints: 2,
            minimumKnownPoints: 3
        )
        XCTAssertEqual(unknownRes.unknownTracksAbsorbed, 1)
        XCTAssertEqual(tracksWithUnknown.count, 1)
        XCTAssertEqual(tracksWithUnknown[0].type, "automotive")
        XCTAssertEqual(GPXUtils.trackPointCount(tracksWithUnknown[0]), 6)

        // 3. Deleting an intervening track/visit between two Casa visits merges ONLY those two Casa visits,
        // leaving an unrelated earlier manually-split pair of Casa visits intact!
        let casa = Place(placeId: "CASA", name: "Casa", center: Center(latitude: 45.4896, longitude: 9.2437), radius: 100)
        func casaWp(_ sec: TimeInterval, steps: Int) -> GPXWaypoint {
            let w = GPXWaypoint(latitude: 45.4896, longitude: 9.2437)
            w.time = t0.addingTimeInterval(sec)
            GPXUtils.updateExtension(for: w, with: [
                GPXExtensionKey.placeId.rawValue: "CASA",
                GPXExtensionKey.steps.rawValue: String(steps)
            ])
            return w
        }
        var visits = [
            casaWp(0, steps: 10),     // earlier manual split #1
            casaWp(60, steps: 20),    // earlier manual split #2 (untouched!)
            casaWp(1000, steps: 100), // before deleted item at 1100..1200
            casaWp(1200, steps: 150)  // after deleted item at 1100..1200
        ]
        let visitRes = AutomaticVisitMerger.mergeConsecutiveSamePlaceVisits(
            waypoints: &visits,
            tracks: [],
            positionMode: .earlier,
            addSteps: true,
            places: [casa],
            restrictToDeletedRanges: [(start: t0.addingTimeInterval(1100), end: t0.addingTimeInterval(1200))]
        )
        XCTAssertEqual(visitRes.mergedPairsCount, 1)
        XCTAssertEqual(visits.count, 3)
        XCTAssertEqual(visits[2].extensions?["Steps"].text, "250")
    }

    func testDeleteVisitBetweenTracksEndToEndPreservesAllPointsInSingleSegment() throws {
        // Deterministic end-to-end test through REAL GPXManager (deleteWaypoint + deleteItems) ->
        // XML on disk -> GPXParser -> loadTimelineForDate, including an UNSORTED GPX file!
        let docsURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let prevAutoMergeTrack = SettingsManager.shared.autoMergeContiguousTracksOnTypeChange
        let prevAutoMergeUnknown = SettingsManager.shared.automaticallyMergeUnknownToKnownTypeTracks
        let prevAutoMergeVisits = SettingsManager.shared.autoMergeConsecutiveSamePlaceVisits
        SettingsManager.shared.autoMergeContiguousTracksOnTypeChange = true
        SettingsManager.shared.automaticallyMergeUnknownToKnownTypeTracks = true
        SettingsManager.shared.autoMergeConsecutiveSamePlaceVisits = true
        defer {
            SettingsManager.shared.autoMergeContiguousTracksOnTypeChange = prevAutoMergeTrack
            SettingsManager.shared.automaticallyMergeUnknownToKnownTypeTracks = prevAutoMergeUnknown
            SettingsManager.shared.autoMergeConsecutiveSamePlaceVisits = prevAutoMergeVisits
        }

        let testDate = try XCTUnwrap(ArcDateHelper.deviceLocalNoon(forDateString: "2099-02-15"))
        let targetDir = docsURL.appendingPathComponent("Gpx/2099", isDirectory: true)
        try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
        let targetURL = targetDir.appendingPathComponent("2099-02-15.gpx")
        defer { try? FileManager.default.removeItem(at: targetURL) }

        let base = try XCTUnwrap(ArcDateHelper.parseISO8601("2099-02-15T08:00:00Z"))

        func pt(_ offsetSec: TimeInterval, _ lat: Double, _ lon: Double, steps: Int) -> GPXTrackPoint {
            let p = GPXTrackPoint(latitude: lat, longitude: lon)
            p.time = base.addingTimeInterval(offsetSec)
            GPXUtils.updateExtension(for: p, with: [GPXExtensionKey.steps.rawValue: String(steps)])
            return p
        }

        // Build an UNSORTED GPX file on disk:
        // Chronological order: Track1 (walking 0..120s, 3 pts, 150 steps) -> Visit (180s, DELETED) -> Track2 (walking 240..360s, 3 pts, 200 steps) -> Visit2 (420s) -> Track3 (automotive 500..620s, 3 pts)
        let track1 = GPXTrack()
        track1.type = "walking"
        let seg1 = GPXTrackSegment()
        seg1.add(trackpoints: [
            pt(0, 61.4400, 23.8400, steps: 50),
            pt(60, 61.4410, 23.8400, steps: 50),
            pt(120, 61.4420, 23.8400, steps: 50)
        ])
        track1.add(trackSegment: seg1)

        let track2 = GPXTrack()
        track2.type = "walking"
        let seg2 = GPXTrackSegment()
        seg2.add(trackpoints: [
            pt(240, 61.4440, 23.8400, steps: 60),
            pt(300, 61.4450, 23.8400, steps: 70),
            pt(360, 61.4460, 23.8400, steps: 70)
        ])
        track2.add(trackSegment: seg2)

        let track3 = GPXTrack()
        track3.type = "automotive"
        let seg3 = GPXTrackSegment()
        seg3.add(trackpoints: [
            pt(500, 61.4500, 23.8400, steps: 0),
            pt(560, 61.4600, 23.8400, steps: 0),
            pt(620, 61.4700, 23.8400, steps: 0)
        ])
        track3.add(trackSegment: seg3)

        let midVisit = GPXWaypoint(latitude: 61.4430, longitude: 23.8400)
        midVisit.time = base.addingTimeInterval(180)
        midVisit.name = "Brief Stop"

        let visit2 = GPXWaypoint(latitude: 61.4470, longitude: 23.8400)
        visit2.time = base.addingTimeInterval(420)
        visit2.name = "Parking"

        // Intentionally save tracks OUT OF ORDER ([track2, track3, track1])!
        XCTAssertTrue(GPXManager.shared.saveLocationData([visit2, midVisit], tracks: [track2, track3, track1], forDate: testDate, createBackup: false))

        // Delete midVisit via deleteWaypoint
        let delExp = expectation(description: "deleteWaypoint")
        var delOk = false
        GPXManager.shared.deleteWaypoint(originalWaypoint: midVisit, forDate: testDate) { ok in
            delOk = ok
            delExp.fulfill()
        }
        wait(for: [delExp], timeout: 5.0)
        XCTAssertTrue(delOk)

        // Verify disk XML has 2 tracks: merged walking (1 segment, ALL 6 points!) + automotive (3 points)
        let afterRoot = try XCTUnwrap(GPXParser(withURL: targetURL)?.parsedData())
        XCTAssertEqual(afterRoot.tracks.count, 2)
        let mergedWalk = try XCTUnwrap(afterRoot.tracks.first { $0.type == "walking" })
        XCTAssertEqual(mergedWalk.segments.count, 1, "Merged track should combine into one chronological segment")
        let mergedPoints = mergedWalk.segments[0].points
        XCTAssertEqual(mergedPoints.count, 6, "All points from BOTH Track 1 and Track 2 must be preserved")
        XCTAssertEqual(mergedPoints.compactMap(\.time), [0, 60, 120, 240, 300, 360].map { base.addingTimeInterval($0) })
        XCTAssertEqual(mergedPoints.last?.latitude ?? 0, 61.4460, accuracy: 1e-5, "Track 2's final coordinate must be preserved")

        // Verify TimelineManager renders full merged duration, steps, points, and distance (including bridge leg!)
        let tlExp = expectation(description: "loadTimeline")
        var tlObjects: [TimelineObject] = []
        loadTimelineForDate(testDate) { objs in
            tlObjects = objs
            tlExp.fulfill()
        }
        wait(for: [tlExp], timeout: 5.0)
        let walkObj = try XCTUnwrap(tlObjects.first { $0.type == .track && $0.trackType == "walking" })
        XCTAssertEqual(walkObj.points.count, 6)
        XCTAssertEqual(walkObj.steps, 350)
        XCTAssertEqual(walkObj.startDate, base)
        XCTAssertEqual(walkObj.endDate, base.addingTimeInterval(360))
        // 61.4400 -> 61.4460 is ~667m (without bridge leg it would only be ~445m!)
        XCTAssertGreaterThan(walkObj.meters, 600, "Distance must include bridging leg between Track 1 and Track 2")

        // Now delete visit2 (between walking and automotive -> different types: must NOT merge or kill automotive!)
        let del2Exp = expectation(description: "deleteVisitBetweenDifferentTypes")
        var del2Ok = false
        GPXManager.shared.deleteItems(waypointsToDelete: [visit2], tracksToDelete: [], forDate: testDate) { ok in
            del2Ok = ok
            del2Exp.fulfill()
        }
        wait(for: [del2Exp], timeout: 5.0)
        XCTAssertTrue(del2Ok)

        let afterDiff = try XCTUnwrap(GPXParser(withURL: targetURL)?.parsedData())
        XCTAssertEqual(afterDiff.tracks.count, 2, "Different-type tracks must stay separate and neither may be killed")
        XCTAssertEqual(afterDiff.tracks.reduce(0) { $0 + GPXUtils.trackPointCount($1) }, 9)

        // Verify chain case: [walking(3)] -> [unknown(1)] -> <deleted visit> -> [walking(3)] merges all 3 into 1 walking(7)!
        let chainW1 = makeTrack(type: "walking", pointCount: 3, startingAt: base)
        let chainUnk = makeTrack(type: nil, pointCount: 1, startingAt: base.addingTimeInterval(60))
        let chainW2 = makeTrack(type: "walking", pointCount: 3, startingAt: base.addingTimeInterval(180))
        var chainTracks = [chainW2, chainW1, chainUnk] // intentionally unsorted!
        let chainRes = AutomaticTrackMerger.mergeContiguousTracksAcrossDeletedRanges(
            tracks: &chainTracks,
            waypoints: [],
            deletedRanges: [(start: base.addingTimeInterval(120), end: base.addingTimeInterval(120))],
            mergeSameKnownType: true,
            absorbAdjacentSmallUnknowns: true,
            maximumUnknownPoints: 2,
            minimumKnownPoints: 3
        )
        XCTAssertEqual(chainRes.unknownTracksAbsorbed, 1)
        XCTAssertEqual(chainRes.sameTypeTracksMerged, 1)
        XCTAssertEqual(chainTracks.count, 1)
        XCTAssertEqual(chainTracks[0].segments.count, 1)
        XCTAssertEqual(GPXUtils.trackPointCount(chainTracks[0]), 7)
    }

    func testRealFilesDeleteVisitBetweenTracksEndToEnd() throws {
        // Exhaustively test REAL GPXManager.deleteWaypoint AND deleteItems across real files from
        // Docs/2026 (including ALL unsorted files!), Docs/2025, Docs/2024, and Docs/Moves-Arc-v1!
        let docsURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let prevAutoMergeTrack = SettingsManager.shared.autoMergeContiguousTracksOnTypeChange
        let prevAutoMergeUnknown = SettingsManager.shared.automaticallyMergeUnknownToKnownTypeTracks
        let prevAutoMergeVisits = SettingsManager.shared.autoMergeConsecutiveSamePlaceVisits
        SettingsManager.shared.autoMergeContiguousTracksOnTypeChange = true
        SettingsManager.shared.automaticallyMergeUnknownToKnownTypeTracks = true
        SettingsManager.shared.autoMergeConsecutiveSamePlaceVisits = true
        defer {
            SettingsManager.shared.autoMergeContiguousTracksOnTypeChange = prevAutoMergeTrack
            SettingsManager.shared.automaticallyMergeUnknownToKnownTypeTracks = prevAutoMergeUnknown
            SettingsManager.shared.autoMergeConsecutiveSamePlaceVisits = prevAutoMergeVisits
        }

        // Explicitly prioritize unsorted real files + representative files across years
        let priorityUnsorted = [
            "/Users/marco/Documents/GitHub/Life2Gpx/Docs/2026/2026-06-02.gpx",
            "/Users/marco/Documents/GitHub/Life2Gpx/Docs/2026/2026-07-07.gpx",
            "/Users/marco/Documents/GitHub/Life2Gpx/Docs/2026/2026-07-11.gpx",
            "/Users/marco/Documents/GitHub/Life2Gpx/Docs/2026/2026-07-15.gpx",
            "/Users/marco/Documents/GitHub/Life2Gpx/Docs/2026/2026-07-25.gpx",
            "/Users/marco/Documents/GitHub/Life2Gpx/Docs/2026/2026-08-07.gpx",
            "/Users/marco/Documents/GitHub/Life2Gpx/Docs/2026/2026-08-18.gpx",
            "/Users/marco/Documents/GitHub/Life2Gpx/Docs/2026/2026-09-10.gpx",
            "/Users/marco/Documents/GitHub/Life2Gpx/Docs/2026/2026-10-03.gpx",
            "/Users/marco/Documents/GitHub/Life2Gpx/Docs/2026/2026-10-06.gpx",
            "/Users/marco/Documents/GitHub/Life2Gpx/Docs/2026/2026-10-07.gpx",
            "/Users/marco/Documents/GitHub/Life2Gpx/Docs/2026/2026-11-08.gpx"
        ].map(URL.init(fileURLWithPath:)).filter { FileManager.default.fileExists(atPath: $0.path) }

        guard !priorityUnsorted.isEmpty else { return }

        let candidateDirs = [
            "/Users/marco/Documents/GitHub/Life2Gpx/Docs/2026",
            "/Users/marco/Documents/GitHub/Life2Gpx/Docs/2025",
            "/Users/marco/Documents/GitHub/Life2Gpx/Docs/2024",
            "/Users/marco/Documents/GitHub/Life2Gpx/Docs/Moves-Arc-v1/2020"
        ]
        var allFiles: [URL] = priorityUnsorted
        let seen = Set(priorityUnsorted.map(\.path))
        for dir in candidateDirs {
            let url = URL(fileURLWithPath: dir)
            if let contents = try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil) {
                for f in contents.filter({ $0.pathExtension == "gpx" && !seen.contains($0.path) }).sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                    allFiles.append(f)
                }
            }
        }

        let targetDir = docsURL.appendingPathComponent("Gpx/2099", isDirectory: true)
        try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)

        var testedCases = 0
        var failures: [String] = []

        for sourceURL in allFiles {
            guard testedCases < 60 else { break }
            guard let parsed = GPXParser(withURL: sourceURL)?.parsedData(),
                  parsed.tracks.count >= 2, !parsed.waypoints.isEmpty else { continue }

            enum Kind { case wpt(GPXWaypoint, Date), trk(GPXTrack, Date, Date, String?, Int) }
            var timeline: [Kind] = []
            for w in parsed.waypoints {
                if let t = w.time { timeline.append(.wpt(w, t)) }
            }
            for tr in parsed.tracks {
                if let r = GPXUtils.trackTimeRange(tr) {
                    timeline.append(.trk(tr, r.start, r.end, AutomaticTrackMerger.normalizedKnownType(tr.type), GPXUtils.trackPointCount(tr)))
                }
            }
            timeline.sort { a, b in
                let ta: Date = { switch a { case .wpt(_, let t): return t; case .trk(_, let s, _, _, _): return s } }()
                let tb: Date = { switch b { case .wpt(_, let t): return t; case .trk(_, let s, _, _, _): return s } }()
                return ta < tb
            }

            var candidateWp: (GPXWaypoint, GPXTrack, GPXTrack, String?, Int, String?, Int, Date)? = nil
            for i in 0..<(max(0, timeline.count - 2)) {
                if case .trk(let tr1, _, _, let t1, let p1) = timeline[i],
                   case .wpt(let w, let wt) = timeline[i + 1],
                   case .trk(let tr2, _, _, let t2, let p2) = timeline[i + 2] {
                    if (t1 != nil && t1 == t2) || (t1 != nil && t2 == nil && p2 <= 2 && p1 >= 3) || (t1 == nil && t2 != nil && p1 <= 2 && p2 >= 3) {
                        candidateWp = (w, tr1, tr2, t1, p1, t2, p2, wt)
                        break
                    }
                }
            }
            guard let (targetWp, tr1, tr2, t1, p1, t2, p2, wTime) = candidateWp else { continue }
            testedCases += 1

            let fakeDayStr = String(format: "2099-03-%02d", (testedCases % 28) + 1)
            let testDate = try XCTUnwrap(ArcDateHelper.deviceLocalNoon(forDateString: fakeDayStr))
            let targetURL = targetDir.appendingPathComponent("\(fakeDayStr).gpx")
            try? FileManager.default.removeItem(at: targetURL)
            try FileManager.default.copyItem(at: sourceURL, to: targetURL)
            defer { try? FileManager.default.removeItem(at: targetURL) }

            let beforeTotalTrackPts = parsed.tracks.reduce(0) { $0 + GPXUtils.trackPointCount($1) }
            let beforeTrackCount = parsed.tracks.count
            let tr2PointTimes = Set(tr2.segments.flatMap(\.points).compactMap(\.time).map { Int($0.timeIntervalSince1970) })
            let tr1PointTimes = Set(tr1.segments.flatMap(\.points).compactMap(\.time).map { Int($0.timeIntervalSince1970) })
            let useBulkDelete = (testedCases % 2 == 0)

            let exp = expectation(description: "del \(sourceURL.lastPathComponent)")
            var deleteSucceeded = false
            if useBulkDelete {
                GPXManager.shared.deleteItems(waypointsToDelete: [targetWp], tracksToDelete: [], forDate: testDate) { ok in
                    deleteSucceeded = ok
                    exp.fulfill()
                }
            } else {
                GPXManager.shared.deleteWaypoint(originalWaypoint: targetWp, forDate: testDate) { ok in
                    deleteSucceeded = ok
                    exp.fulfill()
                }
            }
            wait(for: [exp], timeout: 5.0)

            guard deleteSucceeded else {
                failures.append("\(sourceURL.lastPathComponent): delete returned false")
                continue
            }

            let afterRoot = try XCTUnwrap(GPXParser(withURL: targetURL)?.parsedData())
            let afterTotalTrackPts = afterRoot.tracks.reduce(0) { $0 + GPXUtils.trackPointCount($1) }
            let afterTrackCount = afterRoot.tracks.count

            if afterTotalTrackPts != beforeTotalTrackPts {
                failures.append("\(sourceURL.lastPathComponent): POINTS LOST \(beforeTotalTrackPts) -> \(afterTotalTrackPts)")
            }
            if afterTrackCount >= beforeTrackCount {
                failures.append("\(sourceURL.lastPathComponent): DID NOT MERGE tracks \(beforeTrackCount) -> \(afterTrackCount) (around \(t1 ?? "nil")(\(p1)) -> wpt(\(wTime)) -> \(t2 ?? "nil")(\(p2)))")
            }
            // Verify every single Track 1 & Track 2 timestamp landed inside ONE single-segment merged track!
            let matchingMergedTrack = afterRoot.tracks.first { tr in
                let times = Set(tr.segments.flatMap(\.points).compactMap(\.time).map { Int($0.timeIntervalSince1970) })
                return tr1PointTimes.isSubset(of: times) && tr2PointTimes.isSubset(of: times)
            }
            if let merged = matchingMergedTrack {
                if merged.segments.count != 1 {
                    failures.append("\(sourceURL.lastPathComponent): merged track has \(merged.segments.count) segments instead of 1")
                }
            } else {
                failures.append("\(sourceURL.lastPathComponent): Track 1 and Track 2 points were NOT merged into one track!")
            }
        }

        print("[RealDeleteAudit] Tested \(testedCases) real files (including unsorted), failures=\(failures.count)")
        for f in failures {
            print("[RealDeleteAudit]   FAIL: \(f)")
        }
        XCTAssertGreaterThan(testedCases, 20)
        XCTAssertTrue(failures.isEmpty, "Failures:\n" + failures.joined(separator: "\n"))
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

    // MARK: - Places Duplicates, Collisions, Merge & Create Place from Visit

    func testPlaceConflictDetectorExactGeometryCollisions() {
        // 1. Circle vs Circle: ~30m apart
        let c1 = Place(placeId: "C1", name: "Coffee Shop", center: Center(latitude: 45.46420, longitude: 9.19000), radius: 20)
        let c2 = Place(placeId: "C2", name: "Bookstore", center: Center(latitude: 45.46447, longitude: 9.19000), radius: 20) // ~30m north
        let cFar = Place(placeId: "C3", name: "Cinema", center: Center(latitude: 45.46520, longitude: 9.19000), radius: 20) // ~111m north

        XCTAssertEqual(PlaceConflictDetector.detectAreaCollision(c1, c2), .circleOverlap)
        XCTAssertNil(PlaceConflictDetector.detectAreaCollision(c1, cFar))

        // 2. Polygon vs Polygon: intersecting, contained, and disjoint squares
        let polyA = [
            Center(latitude: 45.5000, longitude: 9.2000),
            Center(latitude: 45.5000, longitude: 9.2020),
            Center(latitude: 45.5020, longitude: 9.2020),
            Center(latitude: 45.5020, longitude: 9.2000)
        ]
        let polyOverlap = [
            Center(latitude: 45.5010, longitude: 9.2010),
            Center(latitude: 45.5010, longitude: 9.2030),
            Center(latitude: 45.5030, longitude: 9.2030),
            Center(latitude: 45.5030, longitude: 9.2010)
        ]
        let polyInside = [
            Center(latitude: 45.5005, longitude: 9.2005),
            Center(latitude: 45.5005, longitude: 9.2015),
            Center(latitude: 45.5015, longitude: 9.2015),
            Center(latitude: 45.5015, longitude: 9.2005)
        ]
        let polyDisjoint = [
            Center(latitude: 45.5050, longitude: 9.2050),
            Center(latitude: 45.5050, longitude: 9.2070),
            Center(latitude: 45.5070, longitude: 9.2070),
            Center(latitude: 45.5070, longitude: 9.2050)
        ]

        let pA = Place(placeId: "PA", name: "Park West", center: Center(latitude: 45.5010, longitude: 9.2010), radius: 50, perimeterPolygonPoints: polyA)
        let pOver = Place(placeId: "PO", name: "Park East", center: Center(latitude: 45.5020, longitude: 9.2020), radius: 50, perimeterPolygonPoints: polyOverlap)
        let pIn = Place(placeId: "PI", name: "Pavilion", center: Center(latitude: 45.5010, longitude: 9.2010), radius: 20, perimeterPolygonPoints: polyInside)
        let pOut = Place(placeId: "PD", name: "Other Park", center: Center(latitude: 45.5060, longitude: 9.2060), radius: 50, perimeterPolygonPoints: polyDisjoint)

        XCTAssertEqual(PlaceConflictDetector.detectAreaCollision(pA, pOver), .polygonOverlap)
        XCTAssertEqual(PlaceConflictDetector.detectAreaCollision(pA, pIn), .polygonOverlap)
        XCTAssertNil(PlaceConflictDetector.detectAreaCollision(pA, pOut))

        // 3. Polygon vs Circle: center inside, edge touch, disjoint
        let circleInside = Place(placeId: "CI", name: "Kiosk", center: Center(latitude: 45.5010, longitude: 9.2010), radius: 10)
        let circleEdge = Place(placeId: "CE", name: "Gate", center: Center(latitude: 45.5022, longitude: 9.2010), radius: 35) // ~22m north of top edge
        let circleFar = Place(placeId: "CF", name: "Station", center: Center(latitude: 45.5035, longitude: 9.2010), radius: 30) // ~167m north of top edge

        XCTAssertEqual(PlaceConflictDetector.detectAreaCollision(pA, circleInside), .polygonCircleOverlap)
        XCTAssertEqual(PlaceConflictDetector.detectAreaCollision(circleEdge, pA), .polygonCircleOverlap)
        XCTAssertNil(PlaceConflictDetector.detectAreaCollision(pA, circleFar))

        // 4. Inactive overlap is skipped unless includeInactiveOverlaps == true
        let inactive = Place(placeId: "INACT", name: "Old Shop", center: Center(latitude: 45.46420, longitude: 9.19000), radius: 20, isActive: false)
        let defaultConflicts = PlaceConflictDetector.detectConflicts(in: [c1, inactive], includeInactiveOverlaps: false)
        XCTAssertTrue(defaultConflicts.isEmpty)
        let withInactive = PlaceConflictDetector.detectConflicts(in: [c1, inactive], includeInactiveOverlaps: true)
        XCTAssertEqual(withInactive.count, 1)
        XCTAssertTrue(withInactive[0].isOverlap)
    }

    func testPlaceConflictDetectorDuplicatesSharedProvidersAndIgnoredPairs() {
        // 1. Duplicate placeId & previousIds cross-reference (even far apart)
        let idA = Place(placeId: "SAME-ID", name: "Milan Office", center: Center(latitude: 45.4642, longitude: 9.1900), radius: 30)
        let idB = Place(placeId: "SAME-ID", name: "Rome Office", center: Center(latitude: 41.9028, longitude: 12.4964), radius: 30)
        let prevRef = Place(placeId: "NEW-ID", name: "Merged Place", center: Center(latitude: 60.1699, longitude: 24.9384), radius: 30, previousIds: ["OTHER-ID"])
        let oldOwner = Place(placeId: "OTHER-ID", name: "Legacy Place", center: Center(latitude: 60.1750, longitude: 24.9400), radius: 30)

        let idConflicts = PlaceConflictDetector.detectConflicts(in: [idA, idB, prevRef, oldOwner])
        XCTAssertEqual(idConflicts.count, 2)
        XCTAssertTrue(idConflicts.allSatisfy { $0.reasons.contains(.duplicatePlaceId) })
        // Unique SwiftUI IDs even when both entries share the exact same placeId!
        XCTAssertEqual(Set(idConflicts.map(\.id)).count, idConflicts.count)

        // 2. Shared provider + same diacritic-folded name + circle overlap -> deduplicated into ONE conflict with all 3 reasons
        let cafe1 = Place(
            placeId: "CAFE-1",
            name: "Café Milano",
            center: Center(latitude: 45.46420, longitude: 9.19000),
            radius: 25,
            foursquareVenueId: "fsq-999"
        )
        let cafe2 = Place(
            placeId: "CAFE-2",
            name: "Cafe Milano",
            center: Center(latitude: 45.46430, longitude: 9.19000), // ~11m apart
            radius: 25,
            foursquareVenueId: "fsq-999"
        )
        let multi = PlaceConflictDetector.detectConflicts(in: [cafe1, cafe2])
        XCTAssertEqual(multi.count, 1)
        XCTAssertTrue(multi[0].reasons.contains(.sharedProviderId(provider: "Foursquare", id: "fsq-999")))
        XCTAssertTrue(multi[0].reasons.contains { if case .duplicateNameNearby = $0 { return true }; return false })
        XCTAssertTrue(multi[0].reasons.contains { if case .areaCollision(_, .circleOverlap) = $0 { return true }; return false })
        XCTAssertTrue(multi[0].isDuplicate)
        XCTAssertTrue(multi[0].isOverlap)

        // 3. Similar word-boundary name nearby ("Spontini" vs "Pizzeria Spontini")
        let s1 = Place(placeId: "S1", name: "Spontini", center: Center(latitude: 45.4700, longitude: 9.2000), radius: 10)
        let s2 = Place(placeId: "S2", name: "Pizzeria Spontini", center: Center(latitude: 45.47015, longitude: 9.2000), radius: 10) // ~17m apart (outside r1+r2=20? inside 20m actually, test 25m!)
        let s3 = Place(placeId: "S3", name: "Pizzeria Spontini", center: Center(latitude: 45.47022, longitude: 9.2000), radius: 8) // ~24m apart (> 10+8=18m, <= 30m similar threshold!)
        let simConflicts = PlaceConflictDetector.detectConflicts(in: [s1, s3])
        XCTAssertEqual(simConflicts.count, 1)
        XCTAssertTrue(simConflicts[0].reasons.contains { if case .similarNameNearby = $0 { return true }; return false })
        XCTAssertFalse(simConflicts[0].isOverlap)
        _ = s2

        // 4. Ignored pair key marks conflict as ignored
        let key = PlaceConflict.canonicalPairKey("CAFE-1", "CAFE-2")
        let withIgnored = PlaceConflictDetector.detectConflicts(in: [cafe1, cafe2], ignoredPairKeys: [key])
        XCTAssertEqual(withIgnored.count, 1)
        XCTAssertTrue(withIgnored[0].isIgnored)
    }

    func testPlaceMergePreservesPreviousIdsMetadataAndGeometryStrategies() {
        let older = Date(timeIntervalSince1970: 1_700_000_000)
        let newer = Date(timeIntervalSince1970: 1_710_000_000)

        let primary = Place(
            placeId: "PRIMARY-1",
            name: "Parco Civico Ciani",
            center: Center(latitude: 46.00370, longitude: 8.95700),
            radius: 30,
            streetAddress: nil,
            secondsFromGMT: nil,
            foursquareVenueId: "fsq-1",
            previousIds: ["OLD-P1"],
            lastVisited: older,
            isFavorite: nil,
            customIcon: nil,
            elevation: nil
        )
        let secondary = Place(
            placeId: "SECONDARY-2",
            name: "Parco Civico",
            center: Center(latitude: 46.00415, longitude: 8.95700), // ~50m north
            radius: 25,
            streetAddress: "Viale Carlo Cattaneo, Lugano",
            secondsFromGMT: 3600,
            foursquareVenueId: "fsq-other",
            googlePlacesId: "g-123",
            googlePlacesCategoryId: "park",
            applePlaceId: "apple-456",
            appleCategoryId: "MKPOICategoryPark",
            previousIds: ["OLD-P1", "OLD-S2", "-1"],
            lastVisited: newer,
            isFavorite: true,
            customIcon: "tree.fill",
            elevation: 274.5
        )

        let mergedKeep = PlaceConflictDetector.mergedPlace(primary: primary, secondary: secondary, geometryStrategy: .keepPrimary)
        XCTAssertEqual(mergedKeep.placeId, "PRIMARY-1")
        XCTAssertEqual(mergedKeep.name, "Parco Civico Ciani")
        XCTAssertEqual(mergedKeep.radius, 30)
        XCTAssertEqual(mergedKeep.streetAddress, "Viale Carlo Cattaneo, Lugano")
        XCTAssertEqual(mergedKeep.secondsFromGMT, 3600)
        XCTAssertEqual(mergedKeep.foursquareVenueId, "fsq-1", "Primary provider ID must not be overwritten")
        XCTAssertEqual(mergedKeep.googlePlacesId, "g-123")
        XCTAssertEqual(mergedKeep.googlePlacesCategoryId, "park")
        XCTAssertEqual(mergedKeep.applePlaceId, "apple-456")
        XCTAssertEqual(mergedKeep.appleCategoryId, "MKPOICategoryPark")
        XCTAssertEqual(mergedKeep.previousIds?.compactMap { $0 }, ["OLD-P1", "SECONDARY-2", "OLD-S2"])
        XCTAssertEqual(mergedKeep.lastVisited, newer)
        XCTAssertEqual(mergedKeep.isFavorite, true)
        XCTAssertEqual(mergedKeep.customIcon, "tree.fill")
        XCTAssertEqual(mergedKeep.elevation, 274.5)

        let mergedExpand = PlaceConflictDetector.mergedPlace(primary: primary, secondary: secondary, geometryStrategy: .expandToCoverBoth)
        // ~50m center distance + 25m secondary radius ~= 75m
        XCTAssertGreaterThanOrEqual(mergedExpand.radius, 74)
        XCTAssertLessThanOrEqual(mergedExpand.radius, 78)
    }

    func testPlaceDraftBuilderFromVisitPreservesAllMetadataAndHandlesPlaceIds() {
        let coord = CLLocationCoordinate2D(latitude: 61.450911, longitude: 23.850891)
        let richExtensions: [String: String] = [
            GPXExtensionKey.placeId.rawValue: "-1",
            GPXExtensionKey.address.rawValue: "Pietilänkatu 2, Tampere",
            GPXExtensionKey.timezoneOffset.rawValue: "7200",
            GPXExtensionKey.facebookPlaceId.rawValue: "fb-1",
            GPXExtensionKey.mapboxPlaceId.rawValue: "mb-1",
            GPXExtensionKey.mapboxCategoryId.rawValue: "mb-cat",
            GPXExtensionKey.foursquareVenueId.rawValue: "fsq-1",
            GPXExtensionKey.foursquareCategoryId.rawValue: "fsq-cat",
            GPXExtensionKey.googlePlacesId.rawValue: "gg-1",
            GPXExtensionKey.googlePlacesCategoryId.rawValue: "gg-cat",
            GPXExtensionKey.yelpId.rawValue: "ylp-1",
            GPXExtensionKey.yelpCategoryId.rawValue: "ylp-cat",
            GPXExtensionKey.applePlaceId.rawValue: "apl-1",
            GPXExtensionKey.appleCategoryId.rawValue: "apl-cat",
            GPXExtensionKey.osmNodeId.rawValue: "way/40403101",
            GPXExtensionKey.osmCategoryId.rawValue: "shop=mall",
            GPXExtensionKey.herePlaceId.rawValue: "hr-1",
            GPXExtensionKey.hereCategoryId.rawValue: "hr-cat",
            GPXExtensionKey.gaodePlaceId.rawValue: "gd-1",
            GPXExtensionKey.gaodeCategoryId.rawValue: "gd-cat"
        ]

        // 1. One-time visit ("-1") -> fresh UUID, all fields & 8 provider/category IDs preserved
        let fromOneTime = PlaceDraftBuilder.makePlaceFromVisit(
            name: "Kauppakeskus DUO",
            coordinate: coord,
            elevation: 142.3,
            symbol: "bag.fill",
            extensions: richExtensions,
            defaultRadius: 50,
            existingPlaceIds: ["EXISTING-1"]
        )
        XCTAssertNotEqual(fromOneTime.placeId, "-1")
        XCTAssertFalse(fromOneTime.placeId.isEmpty)
        XCTAssertEqual(fromOneTime.name, "Kauppakeskus DUO")
        XCTAssertEqual(fromOneTime.streetAddress, "Pietilänkatu 2, Tampere")
        XCTAssertEqual(fromOneTime.secondsFromGMT, 7200)
        XCTAssertEqual(fromOneTime.elevation, 142.3)
        XCTAssertEqual(fromOneTime.customIcon, "bag.fill")
        XCTAssertEqual(fromOneTime.facebookPlaceId, "fb-1")
        XCTAssertEqual(fromOneTime.mapboxPlaceId, "mb-1")
        XCTAssertEqual(fromOneTime.mapboxCategoryId, "mb-cat")
        XCTAssertEqual(fromOneTime.foursquareVenueId, "fsq-1")
        XCTAssertEqual(fromOneTime.foursquareCategoryId, "fsq-cat")
        XCTAssertEqual(fromOneTime.googlePlacesId, "gg-1")
        XCTAssertEqual(fromOneTime.googlePlacesCategoryId, "gg-cat")
        XCTAssertEqual(fromOneTime.yelpId, "ylp-1")
        XCTAssertEqual(fromOneTime.yelpCategoryId, "ylp-cat")
        XCTAssertEqual(fromOneTime.applePlaceId, "apl-1")
        XCTAssertEqual(fromOneTime.appleCategoryId, "apl-cat")
        XCTAssertEqual(fromOneTime.osmNodeId, "way/40403101")
        XCTAssertEqual(fromOneTime.osmCategoryId, "shop=mall")
        XCTAssertEqual(fromOneTime.herePlaceId, "hr-1")
        XCTAssertEqual(fromOneTime.hereCategoryId, "hr-cat")
        XCTAssertEqual(fromOneTime.gaodePlaceId, "gd-1")
        XCTAssertEqual(fromOneTime.gaodeCategoryId, "gd-cat")

        // 2. Missing PlaceId in GPX -> preserved verbatim so other historical visits reconnect
        var missingExt = richExtensions
        missingExt[GPXExtensionKey.placeId.rawValue] = "MISSING-ARC-UUID"
        let fromMissing = PlaceDraftBuilder.makePlaceFromVisit(
            name: "Legacy Place",
            coordinate: coord,
            elevation: nil,
            symbol: nil,
            extensions: missingExt,
            defaultRadius: 50,
            existingPlaceIds: ["EXISTING-1"]
        )
        XCTAssertEqual(fromMissing.placeId, "MISSING-ARC-UUID")

        // 3. Unknown visit -> blank editable name
        let fromUnknown = PlaceDraftBuilder.makePlaceFromVisit(
            name: "Unknown Place",
            coordinate: coord,
            elevation: nil,
            symbol: nil,
            extensions: [GPXExtensionKey.address.rawValue: "Via Roma 1"],
            defaultRadius: 40,
            existingPlaceIds: []
        )
        XCTAssertEqual(fromUnknown.name, "")
        XCTAssertEqual(fromUnknown.streetAddress, "Via Roma 1")
        XCTAssertEqual(fromUnknown.radius, 40)
    }

    func testPlaceConflictDetectorRealPlacesJsonPerformanceAndAccuracy() throws {
        let placesURL = URL(fileURLWithPath: "/Users/marco/Documents/GitHub/Life2Gpx/Docs/places 4.json")
        guard FileManager.default.fileExists(atPath: placesURL.path) else { return }

        let data = try Data(contentsOf: placesURL)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let places = try decoder.decode([Place].self, from: data)
        XCTAssertGreaterThan(places.count, 1000)

        let start = Date()
        let conflicts = PlaceConflictDetector.detectConflicts(in: places)
        let elapsed = Date().timeIntervalSince(start)

        let dupCount = conflicts.filter(\.isDuplicate).count
        let overlapCount = conflicts.filter(\.isOverlap).count
        print("[PlaceConflictRealAudit] Scanned \(places.count) places in \(String(format: "%.3f", elapsed))s -> total=\(conflicts.count) (duplicates=\(dupCount), overlaps=\(overlapCount))")

        XCTAssertLessThan(elapsed, 1.5, "Sweep-line conflict scan on 1,000+ places should finish rapidly")
        XCTAssertEqual(Set(conflicts.map(\.id)).count, conflicts.count, "Every conflict must have a unique SwiftUI ID")
        XCTAssertGreaterThan(dupCount, 15, "Should detect shared-provider & nearby same-name duplicates in places 4.json")
        XCTAssertGreaterThan(overlapCount, 100, "Should detect overlapping radii in places 4.json")
    }

    // MARK: - Keyless OSM Polygon Outline Service

    func testOSMPolygonStitchingParsingFilteringAndTapCycling() throws {
        // 1. Multipolygon outer ring stitching with out-of-order + reversed way segments
        let seg1 = [
            CLLocationCoordinate2D(latitude: 45.4700, longitude: 9.1750),
            CLLocationCoordinate2D(latitude: 45.4700, longitude: 9.1800)
        ]
        // Intentionally reversed second segment
        let seg2Reversed = [
            CLLocationCoordinate2D(latitude: 45.4740, longitude: 9.1800),
            CLLocationCoordinate2D(latitude: 45.4700, longitude: 9.1800)
        ]
        let seg3 = [
            CLLocationCoordinate2D(latitude: 45.4740, longitude: 9.1800),
            CLLocationCoordinate2D(latitude: 45.4740, longitude: 9.1750),
            CLLocationCoordinate2D(latitude: 45.4700, longitude: 9.1750)
        ]
        let stitched = OSMPolygonService.stitchOuterRings([seg1, seg3, seg2Reversed])
        XCTAssertEqual(stitched.count, 1)
        XCTAssertEqual(stitched[0].count, 4, "Closed square ring should strip redundant closing vertex")

        // 2. Full Overpass JSON parsing:
        //    - closed building inside a larger multipolygon park
        //    - open polyline (natural=tree_row) -> must be ignored!
        //    - tiny degenerate <15m² shape -> must be ignored!
        let sampleJSON = """
        {
          "elements": [
            {
              "type": "way",
              "id": 1001,
              "tags": {"natural": "tree_row"},
              "geometry": [
                {"lat": 45.4710, "lon": 9.1760},
                {"lat": 45.4720, "lon": 9.1760}
              ]
            },
            {
              "type": "way",
              "id": 1002,
              "tags": {"building": "office", "name": "Pavilion Cafe"},
              "geometry": [
                {"lat": 45.4715, "lon": 9.1770},
                {"lat": 45.4715, "lon": 9.1776},
                {"lat": 45.4720, "lon": 9.1776},
                {"lat": 45.4720, "lon": 9.1770},
                {"lat": 45.4715, "lon": 9.1770}
              ]
            },
            {
              "type": "relation",
              "id": 2001,
              "tags": {"type": "multipolygon", "leisure": "park", "name": "Parco Sempione"},
              "members": [
                {
                  "type": "way", "role": "outer",
                  "geometry": [
                    {"lat": 45.4700, "lon": 9.1750},
                    {"lat": 45.4700, "lon": 9.1800}
                  ]
                },
                {
                  "type": "way", "role": "outer",
                  "geometry": [
                    {"lat": 45.4740, "lon": 9.1800},
                    {"lat": 45.4700, "lon": 9.1800}
                  ]
                },
                {
                  "type": "way", "role": "outer",
                  "geometry": [
                    {"lat": 45.4740, "lon": 9.1800},
                    {"lat": 45.4740, "lon": 9.1750},
                    {"lat": 45.4700, "lon": 9.1750}
                  ]
                },
                {
                  "type": "way", "role": "inner",
                  "geometry": [
                    {"lat": 45.4725, "lon": 9.1780},
                    {"lat": 45.4725, "lon": 9.1785},
                    {"lat": 45.4730, "lon": 9.1785},
                    {"lat": 45.4730, "lon": 9.1780},
                    {"lat": 45.4725, "lon": 9.1780}
                  ]
                }
              ]
            },
            {
              "type": "way",
              "id": 1003,
              "tags": {"building": "yes"},
              "geometry": [
                {"lat": 45.471000, "lon": 9.176000},
                {"lat": 45.471000, "lon": 9.176005},
                {"lat": 45.471005, "lon": 9.176005},
                {"lat": 45.471005, "lon": 9.176000},
                {"lat": 45.471000, "lon": 9.176000}
              ]
            }
          ]
        }
        """
        let queryCenter = CLLocationCoordinate2D(latitude: 45.47175, longitude: 9.1773) // inside BOTH building & park
        let candidates = try OSMPolygonService.parseOverpassResponse(
            data: Data(sampleJSON.utf8),
            queryCenter: queryCenter
        )

        XCTAssertEqual(candidates.count, 2, "Open tree_row and tiny <15m² box should be filtered out")
        // Smallest enclosing polygon (building) should rank before enclosing larger park
        XCTAssertEqual(candidates[0].id, "way/1002")
        XCTAssertEqual(candidates[0].displayTitle, "Pavilion Cafe")
        XCTAssertTrue(candidates[0].containsQueryCenter)
        XCTAssertEqual(candidates[1].id, "relation/2001")
        XCTAssertEqual(candidates[1].displayTitle, "Parco Sempione")
        XCTAssertEqual(candidates[1].coordinates.count, 4, "Inner hole must be ignored and outer ring stitched cleanly")

        // 3. Tap selection prefers smallest containing polygon, then cycles to enclosing park on second tap!
        let firstTap = OSMPolygonService.selectCandidate(
            at: queryCenter,
            candidates: candidates,
            currentlySelectedId: nil
        )
        XCTAssertEqual(firstTap?.id, "way/1002")

        let secondTap = OSMPolygonService.selectCandidate(
            at: queryCenter,
            candidates: candidates,
            currentlySelectedId: firstTap?.id
        )
        XCTAssertEqual(secondTap?.id, "relation/2001")

        let thirdTap = OSMPolygonService.selectCandidate(
            at: queryCenter,
            candidates: candidates,
            currentlySelectedId: secondTap?.id
        )
        XCTAssertEqual(thirdTap?.id, "way/1002")

        // 4. Query builder clamps giant zoomed-out spans and includes is_in
        let query = OSMPolygonService.buildOverpassQuery(
            centerWGS84: queryCenter,
            latSpanDegrees: 20.0,
            lonSpanDegrees: 20.0
        )
        XCTAssertTrue(query.contains("is_in(45.471750,9.177300)"))
        XCTAssertTrue(query.contains("out geom qt 60;"))
    }

    // MARK: - Persistent GPX Groups & Widget Snapshot

    func testPersistentGPXGroupsBuildRoundTripRenameAndUngroup() throws {
        let base = try XCTUnwrap(ArcDateHelper.parseISO8601("2099-04-10T09:00:00Z"))

        func makeObj(type: TimelineObjectType, offsetMin: Double, durMin: Double, groupId: String? = nil, groupName: String? = nil, groupIcon: String? = nil, name: String? = nil) -> TimelineObject {
            TimelineObject(
                type: type,
                startDate: base.addingTimeInterval(offsetMin * 60),
                endDate: base.addingTimeInterval((offsetMin + durMin) * 60),
                trackType: type == .track ? "walking" : nil,
                name: name,
                groupId: groupId,
                groupName: groupName,
                groupIcon: groupIcon
            )
        }

        // 1. Saved GPX groups collapse even when groupingMinutes == 0, while ungrouped items stay single;
        //    when groupingMinutes == 10, ungrouped short items auto-group WITHOUT swallowing saved groups!
        let objs = [
            makeObj(type: .waypoint, offsetMin: 0, durMin: 3, groupId: "GRP1", groupName: "Morning Errands", groupIcon: "bag.fill", name: "Bakery"),
            makeObj(type: .track, offsetMin: 3, durMin: 2, groupId: "GRP1", groupName: "Morning Errands", groupIcon: "bag.fill"),
            makeObj(type: .waypoint, offsetMin: 5, durMin: 30, name: "Office"),
            makeObj(type: .track, offsetMin: 35, durMin: 4),
            makeObj(type: .waypoint, offsetMin: 39, durMin: 3, name: "Cafe"),
            makeObj(type: .waypoint, offsetMin: 42, durMin: 20, groupId: "ORPHAN", groupName: "Solo")
        ]

        let displayZero = TimelineGroupBuilder.buildDisplayItems(from: objs, groupingMinutes: 0, expandedGroupKeys: [])
        XCTAssertEqual(displayZero.count, 5, "GRP1 collapses into 1 saved header, others stay single (including 1-item ORPHAN)")
        if case .groupHeader(let key, _, let source, let items, let expanded) = displayZero[0] {
            XCTAssertEqual(key, "saved-GRP1")
            XCTAssertEqual(source, .saved(groupId: "GRP1", name: "Morning Errands", icon: "bag.fill"))
            XCTAssertEqual(items.count, 2)
            XCTAssertFalse(expanded)
        } else {
            XCTFail("Expected first item to be saved group header")
        }

        // Expanded saved group + auto-grouping at 10m
        let displayTen = TimelineGroupBuilder.buildDisplayItems(from: objs, groupingMinutes: 10, expandedGroupKeys: ["saved-GRP1"])
        // [saved header, child1, child2, Office single, auto header (2 items), ORPHAN single] = 6 rows
        XCTAssertEqual(displayTen.count, 6)
        if case .groupHeader(_, _, let source, let items, let expanded) = displayTen[0] {
            XCTAssertEqual(source, .saved(groupId: "GRP1", name: "Morning Errands", icon: "bag.fill"))
            XCTAssertEqual(items.count, 2)
            XCTAssertTrue(expanded)
        } else {
            XCTFail("Expected expanded saved group")
        }
        if case .groupHeader(_, _, let autoSource, let autoItems, _) = displayTen[4] {
            XCTAssertEqual(autoSource, .automatic)
            XCTAssertEqual(autoItems.count, 2)
        } else {
            XCTFail("Expected automatic group header at index 4")
        }

        // 2. End-to-end GPXManager disk round-trip:
        //    save root-level <TimelineGroups> with name+icon -> verify XML -> survive unrelated waypoint edit ->
        //    edit name+emoji icon -> remove 1 item from 3-item group (keeps 2!) -> remove 1 more (auto-cleans orphan!)
        let docsURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let testDate = try XCTUnwrap(ArcDateHelper.deviceLocalNoon(forDateString: "2099-04-10"))
        let targetDir = docsURL.appendingPathComponent("Gpx/2099", isDirectory: true)
        try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
        let targetURL = targetDir.appendingPathComponent("2099-04-10.gpx")
        defer { try? FileManager.default.removeItem(at: targetURL) }

        let wp1 = GPXWaypoint(latitude: 45.4642, longitude: 9.1900)
        wp1.time = base
        wp1.name = "Bakery"

        let tr1 = makeTrack(type: "walking", pointCount: 3, startingAt: base.addingTimeInterval(180))

        let wp2 = GPXWaypoint(latitude: 45.4650, longitude: 9.1910)
        wp2.time = base.addingTimeInterval(360)
        wp2.name = "Pharmacy"

        let wpOther = GPXWaypoint(latitude: 45.4700, longitude: 9.1950)
        wpOther.time = base.addingTimeInterval(1800)
        wpOther.name = "Office"

        XCTAssertTrue(GPXManager.shared.saveLocationData([wp1, wp2, wpOther], tracks: [tr1], forDate: testDate, createBackup: false))

        let saveGroupExp = expectation(description: "updateGroupMembership")
        var saveOk = false
        GPXManager.shared.updateGroupMembership(
            groupId: "G-TEST-1",
            groupName: "Errand Run",
            groupIcon: "bag.fill",
            waypoints: [wp1, wp2],
            tracks: [tr1],
            forDate: testDate
        ) { ok in
            saveOk = ok
            saveGroupExp.fulfill()
        }
        wait(for: [saveGroupExp], timeout: 5.0)
        XCTAssertTrue(saveOk)

        // Verify <TimelineGroups> lives in <gpx><extensions> (not duplicated GroupName on items!)
        let parsedRoot = try XCTUnwrap(GPXParser(withURL: targetURL)?.parsedData())
        let rootGroups = GPXUtils.parseRootGroups(from: parsedRoot.extensions)
        XCTAssertEqual(rootGroups["G-TEST-1"]?.name, "Errand Run")
        XCTAssertEqual(rootGroups["G-TEST-1"]?.icon, "bag.fill")
        XCTAssertEqual(GPXUtils.groupInfo(for: parsedRoot.waypoints[0])?.id, "G-TEST-1")
        XCTAssertNil(GPXUtils.groupInfo(for: parsedRoot.waypoints[0])?.name, "Name lives in root <TimelineGroups>")

        // Verify TimelineManager loads groupId, groupName, AND groupIcon from root extensions
        let loadExp1 = expectation(description: "loadTimeline grouped")
        var loaded1: [TimelineObject] = []
        loadTimelineForDate(testDate) { objs in
            loaded1 = objs
            loadExp1.fulfill()
        }
        wait(for: [loadExp1], timeout: 5.0)
        let groupedLoaded = loaded1.filter { $0.groupId == "G-TEST-1" }
        XCTAssertEqual(groupedLoaded.count, 3)
        XCTAssertTrue(groupedLoaded.allSatisfy { $0.groupName == "Errand Run" && $0.groupIcon == "bag.fill" })

        // Verify root <TimelineGroups> survives an unrelated waypoint edit!
        let editedOther = GPXUtils.deepCopyPoint(wpOther)
        editedOther.name = "Main Office"
        let editOtherExp = expectation(description: "edit unrelated waypoint")
        GPXManager.shared.updateWaypoint(originalWaypoint: wpOther, updatedWaypoint: editedOther, forDate: testDate) { ok, _ in
            XCTAssertTrue(ok)
            editOtherExp.fulfill()
        }
        wait(for: [editOtherExp], timeout: 5.0)
        let afterOtherEdit = try XCTUnwrap(GPXParser(withURL: targetURL)?.parsedData())
        let groupsAfterOtherEdit = GPXUtils.parseRootGroups(from: afterOtherEdit.extensions)
        XCTAssertEqual(groupsAfterOtherEdit["G-TEST-1"]?.name, "Errand Run")
        XCTAssertEqual(groupsAfterOtherEdit["G-TEST-1"]?.icon, "bag.fill")

        // Update saved group metadata (new name + emoji icon)
        let updateMetaExp = expectation(description: "updateSavedGroupMetadata")
        var metaOk = false
        GPXManager.shared.updateSavedGroupMetadata(groupId: "G-TEST-1", newName: "Quick Shopping", newIcon: "🛍️", forDate: testDate) { ok in
            metaOk = ok
            updateMetaExp.fulfill()
        }
        wait(for: [updateMetaExp], timeout: 5.0)
        XCTAssertTrue(metaOk)

        let afterMeta = try XCTUnwrap(GPXParser(withURL: targetURL)?.parsedData())
        let metaGroups = GPXUtils.parseRootGroups(from: afterMeta.extensions)
        XCTAssertEqual(metaGroups["G-TEST-1"]?.name, "Quick Shopping")
        XCTAssertEqual(metaGroups["G-TEST-1"]?.icon, "🛍️")

        // Remove 1 item (wp2) from the 3-item group -> wp1 & tr1 stay grouped with root metadata intact!
        let removeOneExp = expectation(description: "remove one item from 3-item group")
        GPXManager.shared.removeItemsFromGroup(waypoints: [wp2], tracks: [], forDate: testDate) { ok in
            XCTAssertTrue(ok)
            removeOneExp.fulfill()
        }
        wait(for: [removeOneExp], timeout: 5.0)

        let afterRemoveOne = try XCTUnwrap(GPXParser(withURL: targetURL)?.parsedData())
        XCTAssertEqual(GPXUtils.groupInfo(for: afterRemoveOne.waypoints[0])?.id, "G-TEST-1")
        XCTAssertNil(GPXUtils.groupInfo(for: afterRemoveOne.waypoints[1]), "wp2 should be ungrouped")
        XCTAssertEqual(GPXUtils.groupInfo(for: afterRemoveOne.tracks[0])?.id, "G-TEST-1")
        XCTAssertEqual(GPXUtils.parseRootGroups(from: afterRemoveOne.extensions)["G-TEST-1"]?.icon, "🛍️")

        // Remove 1 more item (wp1) from the 2-item group -> lone survivor tr1 auto-ungroups & root <TimelineGroups> is pruned!
        let removeSecondExp = expectation(description: "remove second item auto-cleans orphan")
        GPXManager.shared.removeItemsFromGroup(waypoints: [afterRemoveOne.waypoints[0]], tracks: [], forDate: testDate) { ok in
            XCTAssertTrue(ok)
            removeSecondExp.fulfill()
        }
        wait(for: [removeSecondExp], timeout: 5.0)

        let afterOrphanClean = try XCTUnwrap(GPXParser(withURL: targetURL)?.parsedData())
        XCTAssertNil(GPXUtils.groupInfo(for: afterOrphanClean.waypoints[0]))
        XCTAssertNil(GPXUtils.groupInfo(for: afterOrphanClean.tracks[0]), "Lone remaining item should auto-ungroup")
        XCTAssertTrue(GPXUtils.parseRootGroups(from: afterOrphanClean.extensions).isEmpty, "Root <TimelineGroups> should be pruned")
    }

    func testAvailableDaysCalendarPolicyAndGPXScan() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let today = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 12, day: 29, hour: 12)))
        let recorded: Set<String> = ["2026-12-20", "2026-12-25"]

        let dec20 = DateComponents(year: 2026, month: 12, day: 20)
        let dec21 = DateComponents(year: 2026, month: 12, day: 21)
        let dec29 = DateComponents(year: 2026, month: 12, day: 29)

        // Recorded days have green dots & are selectable
        XCTAssertTrue(AvailableDaysCalendarPolicy.hasRecordedData(dec20, availableDayKeys: recorded))
        XCTAssertTrue(AvailableDaysCalendarPolicy.isDateSelectable(dec20, availableDayKeys: recorded, today: today, calendar: cal))

        // Empty past days have no green dot & are disabled/grayed out
        XCTAssertFalse(AvailableDaysCalendarPolicy.hasRecordedData(dec21, availableDayKeys: recorded))
        XCTAssertFalse(AvailableDaysCalendarPolicy.isDateSelectable(dec21, availableDayKeys: recorded, today: today, calendar: cal))

        // Today with no file yet has no green dot yet, but remains selectable by default;
        // when allowTodayWithoutData == false (Backup Browser), Today without a backup is NOT selectable.
        XCTAssertFalse(AvailableDaysCalendarPolicy.hasRecordedData(dec29, availableDayKeys: recorded))
        XCTAssertTrue(AvailableDaysCalendarPolicy.isDateSelectable(dec29, availableDayKeys: recorded, today: today, allowTodayWithoutData: true, calendar: cal))
        XCTAssertFalse(AvailableDaysCalendarPolicy.isDateSelectable(dec29, availableDayKeys: recorded, today: today, allowTodayWithoutData: false, calendar: cal))

        // Verify GPXManager.getAvailableDates discovers valid year folders and ignores Gpx/Duplicates!
        let docsURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let yearDir = docsURL.appendingPathComponent("Gpx/2098", isDirectory: true)
        let dupDir = docsURL.appendingPathComponent("Gpx/Duplicates", isDirectory: true)
        try FileManager.default.createDirectory(at: yearDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dupDir, withIntermediateDirectories: true)

        let validFile = yearDir.appendingPathComponent("2098-06-15.gpx")
        let dupFile = dupDir.appendingPathComponent("2098-06-16.gpx")
        try "<gpx/>".write(to: validFile, atomically: true, encoding: .utf8)
        try "<gpx/>".write(to: dupFile, atomically: true, encoding: .utf8)
        defer {
            try? FileManager.default.removeItem(at: validFile)
            try? FileManager.default.removeItem(at: dupFile)
        }

        let scanExp = expectation(description: "getAvailableDates")
        var scannedKeys: Set<String> = []
        GPXManager.shared.getAvailableDates { keys, _, _ in
            scannedKeys = keys
            scanExp.fulfill()
        }
        wait(for: [scanExp], timeout: 5.0)
        XCTAssertTrue(scannedKeys.contains("2098-06-15"))
        XCTAssertFalse(scannedKeys.contains("2098-06-16"), "Files in Gpx/Duplicates must not appear as recorded days")
    }

    // MARK: - Edit Mode Add Visit/Track & Backup Browser

    func testEditModeAddVisitAndAddTrackDraftsAndGPXPersistence() throws {
        let testDate = try XCTUnwrap(ArcDateHelper.deviceLocalNoon(forDateString: "2099-05-05"))
        let docsURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let targetDir = docsURL.appendingPathComponent("Gpx/2099", isDirectory: true)
        try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
        let targetURL = targetDir.appendingPathComponent("2099-05-05.gpx")
        defer { try? FileManager.default.removeItem(at: targetURL) }

        let fallback = CLLocationCoordinate2D(latitude: 45.4642, longitude: 9.1900)
        let draftVisit = TimelineDraftBuilder.makeDraftVisit(
            forDate: testDate,
            timelineObjects: [],
            fallbackLocation: fallback
        )
        let wp = try XCTUnwrap(draftVisit.points.first)
        wp.name = "Added Cafe"
        XCTAssertNotNil(wp.extensions?[GPXExtensionKey.timezoneOffset.rawValue].text)

        let draftTrack = TimelineDraftBuilder.makeDraftTrack(
            forDate: testDate,
            timelineObjects: [draftVisit],
            fallbackLocation: fallback,
            defaultTrackType: "cycling"
        )
        let tr = try XCTUnwrap(draftTrack.track)
        XCTAssertEqual(tr.type, "cycling")
        XCTAssertEqual(GPXUtils.trackPointCount(tr), 2)

        let addWpExp = expectation(description: "addWaypoint")
        GPXManager.shared.addWaypoint(wp, forDate: testDate) { ok in
            XCTAssertTrue(ok)
            addWpExp.fulfill()
        }
        wait(for: [addWpExp], timeout: 5.0)

        let addTrExp = expectation(description: "addTrack")
        GPXManager.shared.addTrack(tr, forDate: testDate) { ok in
            XCTAssertTrue(ok)
            addTrExp.fulfill()
        }
        wait(for: [addTrExp], timeout: 5.0)

        // Empty 0-point track must be rejected safely
        let emptyExp = expectation(description: "reject empty track")
        GPXManager.shared.addTrack(GPXTrack(), forDate: testDate) { ok in
            XCTAssertFalse(ok)
            emptyExp.fulfill()
        }
        wait(for: [emptyExp], timeout: 5.0)

        let parsed = try XCTUnwrap(GPXParser(withURL: targetURL)?.parsedData())
        XCTAssertEqual(parsed.waypoints.count, 1)
        XCTAssertEqual(parsed.waypoints[0].name, "Added Cafe")
        XCTAssertEqual(parsed.tracks.count, 1)
        XCTAssertEqual(parsed.tracks[0].type, "cycling")
        XCTAssertEqual(GPXUtils.trackPointCount(parsed.tracks[0]), 2)
    }

    func testBackupBrowserScanSideBySideDiffAndSafeRecovery() throws {
        let fm = FileManager.default
        let tmpRoot = fm.temporaryDirectory.appendingPathComponent("life2gpx-backup-browser-\(UUID().uuidString)")
        let mockDocs = tmpRoot.appendingPathComponent("Docs")
        let mockICloud = tmpRoot.appendingPathComponent("iCloudDocs")
        defer { try? fm.removeItem(at: tmpRoot) }

        let dayKey = "2099-05-06"
        let dayDate = try XCTUnwrap(ArcDateHelper.deviceLocalNoon(forDateString: dayKey))
        let base = try XCTUnwrap(ArcDateHelper.parseISO8601("2099-05-06T08:00:00Z"))

        func makeGPXString(waypoints: [(String, TimeInterval, Int)], trackType: String, trackPts: Int) -> String {
            let root = GPXRoot(creator: "Life2Gpx Test")
            for (name, offset, steps) in waypoints {
                let w = GPXWaypoint(latitude: 45.4642, longitude: 9.1900)
                w.time = base.addingTimeInterval(offset)
                w.name = name
                GPXUtils.updateExtension(for: w, with: [
                    GPXExtensionKey.steps.rawValue: String(steps),
                    GPXExtensionKey.timezoneOffset.rawValue: "0"
                ])
                root.add(waypoint: w)
            }
            let tr = makeTrack(type: trackType, pointCount: trackPts, startingAt: base.addingTimeInterval(1800))
            root.add(track: tr)
            return root.gpx()
        }

        let currentGPX = makeGPXString(waypoints: [("Office", 0, 200)], trackType: "walking", trackPts: 3)
        let originalGPX = makeGPXString(waypoints: [("Casa", 0, 100), ("Office", 3600, 250)], trackType: "cycling", trackPts: 5)
        let iCloudGPX = makeGPXString(waypoints: [("Office", 0, 200)], trackType: "walking", trackPts: 3)

        // Populate mock local + iCloud directories
        let localCurrentURL = mockDocs.appendingPathComponent("Gpx/2099/\(dayKey).gpx")
        let localBackupDir = mockDocs.appendingPathComponent("Backups/Gpx/\(dayKey)")
        let iCloudCurrentURL = mockICloud.appendingPathComponent("DEV-OTHER/Gpx/2099/\(dayKey).gpx")
        try fm.createDirectory(at: localCurrentURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createDirectory(at: localBackupDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: iCloudCurrentURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        try currentGPX.write(to: localCurrentURL, atomically: true, encoding: .utf8)
        let origBackupURL = localBackupDir.appendingPathComponent("\(dayKey)-original.gpx")
        let snapBackupURL = localBackupDir.appendingPathComponent("\(dayKey)-\(dayKey)-14-30-00-000.gpx")
        try originalGPX.write(to: origBackupURL, atomically: true, encoding: .utf8)
        try currentGPX.write(to: snapBackupURL, atomically: true, encoding: .utf8)
        try iCloudGPX.write(to: iCloudCurrentURL, atomically: true, encoding: .utf8)

        // 1. Fast lazy index + single-day load + full scan discover local original, local snapshot, and iCloud latest
        let localKeys = BackupBrowserService.scanLocalBackupDayKeys(documentsURL: mockDocs)
        let iCloudKeys = BackupBrowserService.scanICloudBackupDayKeys(iCloudDocumentsURL: mockICloud)
        XCTAssertEqual(localKeys, [dayKey])
        XCTAssertEqual(iCloudKeys, [dayKey])

        let singleDayEntries = BackupBrowserService.loadBackupEntries(
            forDayKey: dayKey,
            includeICloud: true,
            documentsURL: mockDocs,
            iCloudDocumentsURL: mockICloud,
            currentDeviceID: "DEV-THIS"
        )
        XCTAssertEqual(singleDayEntries.count, 3)

        let days = BackupBrowserService.scanBackupDays(
            documentsURL: mockDocs,
            iCloudDocumentsURL: mockICloud,
            currentDeviceID: "DEV-THIS"
        )
        XCTAssertEqual(days.count, 1)
        XCTAssertEqual(days[0].id, dayKey)
        XCTAssertTrue(days[0].hasCurrentLocalFile)
        XCTAssertTrue(days[0].hasOriginal)
        XCTAssertTrue(days[0].hasLocalBackups)
        XCTAssertTrue(days[0].hasICloudBackups)
        XCTAssertEqual(days[0].entries.count, 3)

        // Filename timestamp parsing
        XCTAssertNotNil(BackupBrowserService.parseTimestampFromBackupFilename("\(dayKey)-\(dayKey)-14-30-00-000.gpx", dayKey: dayKey))
        XCTAssertNil(BackupBrowserService.parseTimestampFromBackupFilename("\(dayKey)-original.gpx", dayKey: dayKey))

        // 2. Side-by-side timeline summary & full field/extension/group diffing
        let currentSummary = BackupBrowserService.loadTimelineSummary(from: localCurrentURL, forDate: dayDate, places: [], trackTypes: PreferencesManager.shared.trackTypes)
        let origSummary = BackupBrowserService.loadTimelineSummary(from: origBackupURL, forDate: dayDate, places: [], trackTypes: PreferencesManager.shared.trackTypes)
        let identicalSummary = BackupBrowserService.loadTimelineSummary(from: snapBackupURL, forDate: dayDate, places: [], trackTypes: PreferencesManager.shared.trackTypes)

        XCTAssertEqual(currentSummary.waypointCount, 1)
        XCTAssertEqual(currentSummary.trackCount, 1)
        XCTAssertEqual(origSummary.waypointCount, 2)
        XCTAssertEqual(origSummary.totalSteps, 350)

        let diffVsOrig = BackupBrowserService.compare(current: currentSummary, backup: origSummary)
        XCTAssertFalse(diffVsOrig.isIdentical)
        XCTAssertFalse(diffVsOrig.currentAnnotations.isEmpty)
        XCTAssertFalse(diffVsOrig.backupAnnotations.isEmpty)

        let diffVsIdentical = BackupBrowserService.compare(current: currentSummary, backup: identicalSummary)
        XCTAssertTrue(diffVsIdentical.isIdentical)
        XCTAssertTrue(diffVsIdentical.currentAnnotations.isEmpty)
        XCTAssertTrue(diffVsIdentical.backupAnnotations.isEmpty)

        // 2b. Verify group modifications (adding a group, changing group icon) and extension edits are ALWAYS flagged!
        let wpA = GPXWaypoint(latitude: 45.4642, longitude: 9.1900)
        wpA.time = base
        wpA.name = "Office"
        GPXUtils.updateExtension(for: wpA, with: [GPXExtensionKey.steps.rawValue: "200", GPXExtensionKey.timezoneOffset.rawValue: "0"])
        let trA = makeTrack(type: "walking", pointCount: 3, startingAt: base.addingTimeInterval(1800))

        let wpGrouped = GPXUtils.deepCopyPoint(wpA)
        GPXUtils.setGroup(id: "G1", name: nil, for: wpGrouped)
        let trGrouped = GPXUtils.deepCopyTrack(trA)
        GPXUtils.setGroup(id: "G1", name: nil, for: trGrouped)

        let rootExtBag = GPXUtils.updatingRootExtensions(nil, groups: [GPXGroupDefinition(id: "G1", name: "Morning", icon: "bag.fill")], referencedGroupIds: ["G1"])
        let rootExtEmoji = GPXUtils.updatingRootExtensions(nil, groups: [GPXGroupDefinition(id: "G1", name: "Morning", icon: "🛍️")], referencedGroupIds: ["G1"])

        let ungroupedSum = BackupBrowserService.buildSummary(waypoints: [wpA], tracks: [trA], rootExtensions: nil, forDate: dayDate, places: [], trackTypes: PreferencesManager.shared.trackTypes)
        let groupedBagSum = BackupBrowserService.buildSummary(waypoints: [wpGrouped], tracks: [trGrouped], rootExtensions: rootExtBag, forDate: dayDate, places: [], trackTypes: PreferencesManager.shared.trackTypes)
        let groupedEmojiSum = BackupBrowserService.buildSummary(waypoints: [wpGrouped], tracks: [trGrouped], rootExtensions: rootExtEmoji, forDate: dayDate, places: [], trackTypes: PreferencesManager.shared.trackTypes)

        let groupAddedReport = BackupBrowserService.compare(current: groupedBagSum, backup: ungroupedSum)
        XCTAssertFalse(groupAddedReport.isIdentical, "Adding a GPX group must never report as identical")
        XCTAssertTrue(groupAddedReport.summaryReasons.contains("Group"))
        XCTAssertEqual(groupAddedReport.currentAnnotations.count, 2)

        let groupIconChangedReport = BackupBrowserService.compare(current: groupedEmojiSum, backup: groupedBagSum)
        XCTAssertFalse(groupIconChangedReport.isIdentical, "Changing a root group icon must never report as identical")
        XCTAssertTrue(groupIconChangedReport.rootMetadataDiffers)
        XCTAssertTrue(groupIconChangedReport.summaryReasons.contains("Group"))

        // Extension-only modification (e.g. UserConfirmed on track + Address on waypoint)
        let wpExtEdit = GPXUtils.deepCopyPoint(wpA)
        GPXUtils.updateExtension(for: wpExtEdit, with: [GPXExtensionKey.address.rawValue: "Via Roma 1"])
        let trExtEdit = GPXUtils.deepCopyTrack(trA)
        GPXUtils.setUserConfirmed(true, for: trExtEdit)
        let extEditedSum = BackupBrowserService.buildSummary(waypoints: [wpExtEdit], tracks: [trExtEdit], rootExtensions: nil, forDate: dayDate, places: [], trackTypes: PreferencesManager.shared.trackTypes)

        let extReport = BackupBrowserService.compare(current: extEditedSum, backup: ungroupedSum)
        XCTAssertFalse(extReport.isIdentical, "Any extension change must never report as identical")
        XCTAssertTrue(extReport.summaryReasons.contains("Extensions"))
        XCTAssertEqual(extReport.currentAnnotations.count, 2)

        // 3. Real recovery via GPXManager: rejects corrupt backup, recovers valid backup & forces pre-recovery safety snapshot!
        let realDocs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let realDayURL = realDocs.appendingPathComponent("Gpx/2099/\(dayKey).gpx")
        let realBackupDir = realDocs.appendingPathComponent("Backups/Gpx/\(dayKey)")
        try fm.createDirectory(at: realDayURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fm.removeItem(at: realDayURL)
        try? fm.removeItem(at: realBackupDir)
        try currentGPX.write(to: realDayURL, atomically: true, encoding: .utf8)
        defer {
            try? fm.removeItem(at: realDayURL)
            try? fm.removeItem(at: realBackupDir)
        }

        // Corrupt backup must fail without modifying realDayURL
        let corruptURL = tmpRoot.appendingPathComponent("corrupt.gpx")
        try "not valid xml <<<".write(to: corruptURL, atomically: true, encoding: .utf8)
        let corruptEntry = BackupEntry(id: corruptURL.path, dayKey: dayKey, fileURL: corruptURL, fileName: "corrupt.gpx", source: .localSnapshot, deviceLabel: nil, createdAt: Date(), fileSizeBytes: 16, isOriginal: false)
        let corruptExp = expectation(description: "corrupt backup rejected")
        BackupBrowserService.recoverBackup(corruptEntry, forDate: dayDate) { result in
            if case .failure = result {
                // expected
            } else {
                XCTFail("Corrupt backup must be rejected")
            }
            corruptExp.fulfill()
        }
        wait(for: [corruptExp], timeout: 5.0)

        // Valid backup recovery succeeds AND creates forced safety backup even with localBackupSaveCopyOnEdits == false
        let prevSaveOnEdits = SettingsManager.shared.localBackupSaveCopyOnEdits
        SettingsManager.shared.localBackupSaveCopyOnEdits = false
        defer { SettingsManager.shared.localBackupSaveCopyOnEdits = prevSaveOnEdits }

        let validEntry = BackupEntry(id: origBackupURL.path, dayKey: dayKey, fileURL: origBackupURL, fileName: origBackupURL.lastPathComponent, source: .localOriginal, deviceLabel: nil, createdAt: Date(), fileSizeBytes: 512, isOriginal: true)
        let recoverExp = expectation(description: "recover valid backup")
        BackupBrowserService.recoverBackup(validEntry, forDate: dayDate) { result in
            if case .failure(let err) = result {
                XCTFail("Recovery failed: \(err)")
            }
            recoverExp.fulfill()
        }
        wait(for: [recoverExp], timeout: 5.0)

        let recoveredRoot = try XCTUnwrap(GPXParser(withURL: realDayURL)?.parsedData())
        XCTAssertEqual(recoveredRoot.waypoints.count, 2, "Recovered file should contain the 2 visits from original backup")
        XCTAssertEqual(recoveredRoot.tracks.first?.type, "cycling")

        let safetyBackups = (try? fm.contentsOfDirectory(atPath: realBackupDir.path)) ?? []
        XCTAssertFalse(safetyBackups.isEmpty, "Pre-recovery safety backup must be saved before replacing current file")
    }

    func testWidgetSnapshotBuilderPlaceNameTopActivitiesStepsAndRollover() throws {
        let base = try XCTUnwrap(ArcDateHelper.parseISO8601("2026-12-28T08:00:00Z"))
        let home = Place(
            placeId: "HOME-NEW",
            name: "Casa",
            center: Center(latitude: 45.4642, longitude: 9.1900),
            radius: 50,
            previousIds: ["HOME-OLD"],
            customIcon: "house.fill"
        )
        let trackTypes = [
            TrackType(id: "walking", name: "Walking", colorHex: "#34C759", icon: "figure.walk", isDefault: true),
            TrackType(id: "cycling", name: "Cycling", colorHex: "#FF3B30", icon: "figure.outdoor.cycle", isDefault: true),
            TrackType(id: "automotive", name: "Automotive", colorHex: "#007AFF", icon: "car.fill", isDefault: true),
            TrackType(id: "running", name: "Running", colorHex: "#FF9500", icon: "figure.run", isDefault: true)
        ]

        // Waypoint referencing HOME-OLD (previousId!) with 300 steps
        let wpHome = GPXWaypoint(latitude: 45.4642, longitude: 9.1900)
        wpHome.time = base.addingTimeInterval(3600)
        wpHome.name = "Old Home Name"
        GPXUtils.updateExtension(for: wpHome, with: [
            GPXExtensionKey.placeId.rawValue: "HOME-OLD",
            GPXExtensionKey.steps.rawValue: "300"
        ])

        func trackWithDist(type: String?, latStart: Double, latEnd: Double, startSec: TimeInterval, durSec: TimeInterval, steps: Int) -> GPXTrack {
            let tr = GPXTrack()
            tr.type = type
            let seg = GPXTrackSegment()
            let p1 = GPXTrackPoint(latitude: latStart, longitude: 9.1900)
            p1.time = base.addingTimeInterval(startSec)
            GPXUtils.updateExtension(for: p1, with: [GPXExtensionKey.steps.rawValue: String(steps)])
            let p2 = GPXTrackPoint(latitude: latEnd, longitude: 9.1900)
            p2.time = base.addingTimeInterval(startSec + durSec)
            seg.add(trackpoints: [p1, p2])
            tr.add(trackSegment: seg)
            return tr
        }

        // Automotive: ~11.1 km, Cycling: ~5.5 km, Walking: ~2.2 km (2500 steps), Running: ~220 m, Unknown: ~3.3 km (excluded)
        let trAuto = trackWithDist(type: "automotive", latStart: 45.40, latEnd: 45.50, startSec: 0, durSec: 900, steps: 0)
        let trCycle = trackWithDist(type: "cycling", latStart: 45.40, latEnd: 45.45, startSec: 1000, durSec: 1200, steps: 0)
        let trWalk = trackWithDist(type: "walking", latStart: 45.40, latEnd: 45.42, startSec: 2200, durSec: 1100, steps: 2500)
        let trRun = trackWithDist(type: "running", latStart: 45.40, latEnd: 45.402, startSec: 3300, durSec: 120, steps: 400)
        let trUnk = trackWithDist(type: "unknown", latStart: 45.40, latEnd: 45.43, startSec: 3450, durSec: 100, steps: 50)

        let snap = WidgetSnapshotManager.buildSnapshot(
            waypoints: [wpHome],
            tracks: [trAuto, trCycle, trWalk, trRun, trUnk],
            places: [home],
            trackTypes: trackTypes,
            forDate: base,
            distanceThresholdMeters: 100
        )

        XCTAssertTrue(snap.isStationary, "Latest item is wpHome at +3600s")
        XCTAssertEqual(snap.currentPlaceName, "Casa", "Must resolve updated Place name via previousIds")
        XCTAssertEqual(snap.currentPlaceIcon, "house.fill")
        XCTAssertEqual(snap.totalStepsToday, 3250, "Must sum waypoint + all trackpoint steps")
        XCTAssertEqual(snap.topActivities.count, 3, "Must cap to top 3 non-unknown activities")
        XCTAssertEqual(snap.topActivities.map(\.id), ["automotive", "cycling", "walking"])
        XCTAssertEqual(snap.topActivities[0].icon, "car.fill")
        XCTAssertEqual(snap.topActivities[0].colorHex, "#007AFF")

        // Moving state: latest track ends AFTER wpHome -> isStationary == false, currentActivityName populated, last Place preserved!
        let trMoving = trackWithDist(type: "cycling", latStart: 45.4642, latEnd: 45.4742, startSec: 4000, durSec: 300, steps: 0)
        let movingSnap = WidgetSnapshotManager.buildSnapshot(
            waypoints: [wpHome],
            tracks: [trMoving],
            places: [home],
            trackTypes: trackTypes,
            forDate: base
        )
        XCTAssertFalse(movingSnap.isStationary)
        XCTAssertEqual(movingSnap.currentActivityName, "Cycling")
        XCTAssertEqual(movingSnap.currentActivityIcon, "figure.outdoor.cycle")
        XCTAssertEqual(movingSnap.currentPlaceName, "Casa", "Last visited place should stay available while moving")

        // Midnight rollover with empty day preserves previousSnapshot's place name while resetting today's stats to 0
        let nextDay = base.addingTimeInterval(86_400)
        let midnightSnap = WidgetSnapshotManager.buildSnapshot(
            waypoints: [],
            tracks: [],
            places: [home],
            trackTypes: trackTypes,
            forDate: nextDay,
            previousSnapshot: snap
        )
        XCTAssertEqual(midnightSnap.currentPlaceName, "Casa")
        XCTAssertEqual(midnightSnap.totalStepsToday, 0)
        XCTAssertTrue(midnightSnap.topActivities.isEmpty)

        // JSON round-trip using secondsSince1970 (matching widget decoder)
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .secondsSince1970
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .secondsSince1970
        let decoded = try dec.decode(WidgetDailySnapshot.self, from: try enc.encode(snap))
        XCTAssertEqual(decoded.dayKey, snap.dayKey)
        XCTAssertEqual(decoded.statusType, snap.statusType)
        XCTAssertEqual(decoded.isStationary, snap.isStationary)
        XCTAssertEqual(decoded.currentPlaceName, snap.currentPlaceName)
        XCTAssertEqual(decoded.currentPlaceIcon, snap.currentPlaceIcon)
        XCTAssertEqual(decoded.totalStepsToday, snap.totalStepsToday)
        XCTAssertEqual(decoded.totalDistanceMetersToday, snap.totalDistanceMetersToday)
        XCTAssertEqual(decoded.topActivities, snap.topActivities)
        XCTAssertEqual(decoded.generatedAt.timeIntervalSince1970, snap.generatedAt.timeIntervalSince1970, accuracy: 0.001)
    }

    // MARK: - 1.0 Release Feature Tests

    func testTimelineOverlapDetectorAndMidnightPlaceProposal() throws {
        let base = try XCTUnwrap(ArcDateHelper.parseISO8601("2026-06-15T08:00:00Z"))
        let utc = TimeZone(secondsFromGMT: 0)!

        // 1. Overlapping tracks (08:00-08:30 and 08:20-08:45) + visit inside track (08:10) + duplicate visits (09:00)
        let trk1 = TimelineObject(
            type: .track,
            startDate: base,
            endDate: base.addingTimeInterval(1800),
            trackType: "walking",
            coordinates: []
        )
        let visitInside = TimelineObject(
            type: .waypoint,
            startDate: base.addingTimeInterval(600),
            endDate: base.addingTimeInterval(1200),
            name: "Cafe",
            coordinates: []
        )
        let trk2 = TimelineObject(
            type: .track,
            startDate: base.addingTimeInterval(1200),
            endDate: base.addingTimeInterval(2700),
            trackType: "cycling",
            coordinates: []
        )
        let dupA = TimelineObject(
            type: .waypoint,
            startDate: base.addingTimeInterval(3600),
            endDate: base.addingTimeInterval(3600),
            name: "Office A",
            coordinates: []
        )
        let dupB = TimelineObject(
            type: .waypoint,
            startDate: base.addingTimeInterval(3600.2),
            endDate: base.addingTimeInterval(4000),
            name: "Office B",
            coordinates: []
        )
        // Contiguous non-overlapping track right after dupB (should NOT flag)
        let cleanTrack = TimelineObject(
            type: .track,
            startDate: base.addingTimeInterval(4000),
            endDate: base.addingTimeInterval(4600),
            trackType: "walking",
            coordinates: []
        )

        let overlaps = TimelineOverlapDetector.detectOverlaps(
            in: [trk1, visitInside, trk2, dupA, dupB, cleanTrack],
            timeZone: utc
        )
        XCTAssertNotNil(overlaps[trk1.id], "Track 1 overlaps Track 2 and spans over Cafe")
        XCTAssertNotNil(overlaps[trk2.id], "Track 2 overlaps Track 1")
        XCTAssertNotNil(overlaps[visitInside.id], "Visit inside Track 1 must be flagged")
        XCTAssertEqual(overlaps[trk1.id]?.splitTrackFixes.first?.visitCount, 1, "Spanning track popover must offer Split Track at 1 Visit")
        XCTAssertEqual(overlaps[visitInside.id]?.splitTrackFixes.first?.visitCount, 1, "Spanned visit popover must also offer Split Track fix")
        XCTAssertNotNil(overlaps[dupA.id], "Duplicate-timestamp visit A must be flagged")
        XCTAssertNotNil(overlaps[dupB.id], "Duplicate-timestamp visit B must be flagged")
        XCTAssertNil(overlaps[cleanTrack.id], "Non-overlapping track must not be flagged")

        // 2. Midnight Place Proposal: day starts at 13:48 UTC, previous day ends at "Casa"
        var utcCal = Calendar(identifier: .gregorian)
        utcCal.timeZone = utc
        let dayDate = try XCTUnwrap(ArcDateHelper.parseISO8601("2020-10-14T12:00:00Z"))
        let firstLateStart = try XCTUnwrap(ArcDateHelper.parseISO8601("2020-10-14T13:48:00Z"))

        let lateWP = GPXWaypoint(latitude: 46.695, longitude: 9.440)
        lateWP.time = firstLateStart
        lateWP.name = "Thusis"
        GPXUtils.updateExtension(for: lateWP, with: [GPXExtensionKey.timezoneOffset.rawValue: "0"])
        let lateObj = TimelineObject(
            type: .waypoint,
            startDate: firstLateStart,
            endDate: firstLateStart,
            name: "Thusis",
            coordinates: [IdentifiableCoordinates(coordinates: [CLLocationCoordinate2D(latitude: 46.695, longitude: 9.440)])],
            points: [lateWP]
        )

        let prevCasa = GPXWaypoint(latitude: 45.4642, longitude: 9.1900)
        prevCasa.time = try XCTUnwrap(ArcDateHelper.parseISO8601("2020-10-13T20:15:00Z"))
        prevCasa.name = "Casa"
        GPXUtils.updateExtension(for: prevCasa, with: [
            GPXExtensionKey.placeId.rawValue: "place-casa",
            GPXExtensionKey.steps.rawValue: "987",
            GPXExtensionKey.timezoneOffset.rawValue: "0",
            GPXExtensionKey.groupId.rawValue: "old-grp"
        ])
        let casaPlace = Place(
            placeId: "place-casa",
            name: "Casa",
            center: Center(latitude: 45.4642, longitude: 9.1900),
            radius: 50,
            secondsFromGMT: 0,
            customIcon: "house.fill"
        )

        let proposal = try XCTUnwrap(MidnightPlaceProposalHelper.buildProposal(
            for: dayDate,
            timelineObjects: [lateObj],
            previousDayWaypoints: [prevCasa],
            places: [casaPlace],
            calendar: utcCal
        ))
        XCTAssertTrue(proposal.hasPreviousDayPlace)
        XCTAssertEqual(proposal.suggestedPlaceName, "Casa")
        XCTAssertEqual(proposal.suggestedIcon, "house.fill")
        XCTAssertEqual(proposal.suggestedWaypoint.extensions?[GPXExtensionKey.steps.rawValue].text, "0")
        XCTAssertNil(GPXUtils.groupInfo(for: proposal.suggestedWaypoint), "Yesterday's GroupId must be stripped")
        XCTAssertEqual(
            proposal.midnightDate.timeIntervalSince1970,
            try XCTUnwrap(ArcDateHelper.parseISO8601("2020-10-14T00:00:00Z")).timeIntervalSince1970,
            accuracy: 1.0
        )

        // Day already anchored at 00:02 must NOT propose
        let anchoredStart = try XCTUnwrap(ArcDateHelper.parseISO8601("2020-10-14T00:02:00Z"))
        let anchoredObj = TimelineObject(type: .waypoint, startDate: anchoredStart, endDate: anchoredStart, name: "Casa", coordinates: [])
        XCTAssertNil(MidnightPlaceProposalHelper.buildProposal(
            for: dayDate,
            timelineObjects: [anchoredObj, lateObj],
            previousDayWaypoints: [prevCasa],
            places: [casaPlace],
            calendar: utcCal
        ))
    }

    func testSettingsJSONBackupRoundTripPortableAPIKeysAndNoDeadlock() throws {
        let settings = SettingsManager.shared
        let originalRadius = settings.defaultNewPlaceRadius
        let originalOverlapWarn = settings.showTimelineOverlapWarnings
        let originalMidnight = settings.proposeAddMidnightPlace
        let originalGoogleKey = settings.apiKey(for: .google)

        defer {
            settings.defaultNewPlaceRadius = originalRadius
            settings.showTimelineOverlapWarnings = originalOverlapWarn
            settings.proposeAddMidnightPlace = originalMidnight
            settings.setApiKey(originalGoogleKey, for: .google)
        }

        let sentinelSecret = "PORTABLE_BACKUP_API_KEY_998877"
        settings.setApiKey(sentinelSecret, for: .google)
        settings.defaultNewPlaceRadius = 170
        settings.showTimelineOverlapWarnings = false
        settings.proposeAddMidnightPlace = false

        // 1. Portable backup bundle INCLUDES API keys by default
        let portableBundle = SettingsBackupManager.shared.buildCurrentBundle(settings: settings, includeAPIKeys: true)
        let portableData = try SettingsBackupManager.shared.encodeBundle(portableBundle)
        let portableJson = try XCTUnwrap(String(data: portableData, encoding: .utf8))
        XCTAssertTrue(portableJson.contains(sentinelSecret), "Portable settings backup must include API keys")
        XCTAssertEqual(portableBundle.apiKeys?[PlaceProvider.google.rawValue], sentinelSecret)

        // 2. Redacted share bundle EXCLUDES API keys when includeAPIKeys == false
        let redactedBundle = SettingsBackupManager.shared.buildCurrentBundle(settings: settings, includeAPIKeys: false)
        let redactedData = try SettingsBackupManager.shared.encodeBundle(redactedBundle)
        let redactedJson = try XCTUnwrap(String(data: redactedData, encoding: .utf8))
        XCTAssertFalse(redactedJson.contains(sentinelSecret), "Redacted share export must exclude API keys")

        // 3. Re-entrant/sync backup save must never deadlock on ioQueue
        SettingsBackupManager.shared.syncSettingsSnapshotNow()

        // 4. Mutate live settings + wipe API key, then restore portable bundle
        settings.defaultNewPlaceRadius = 40
        settings.showTimelineOverlapWarnings = true
        settings.proposeAddMidnightPlace = true
        settings.setApiKey("", for: .google)

        let decoded = try SettingsBackupManager.shared.decodeBundle(from: portableData)
        let importSelection = SettingsImportSelection(
            appSettings: true,
            gpxExportSettings: true,
            trackTypes: false,
            activityRules: false,
            categoryIconOverrides: false,
            apiKeys: true
        )
        _ = SettingsBackupManager.shared.applyBundle(decoded, selection: importSelection, settings: settings)

        XCTAssertEqual(settings.defaultNewPlaceRadius, 170)
        XCTAssertFalse(settings.showTimelineOverlapWarnings)
        XCTAssertFalse(settings.proposeAddMidnightPlace)
        XCTAssertEqual(settings.apiKey(for: .google), sentinelSecret, "Portable settings import must restore API keys")
    }

    func testDataAnonymizerGPXAndPlacesAndPDFGeneration() async throws {
        let base = try XCTUnwrap(ArcDateHelper.parseISO8601("2026-05-10T08:00:00Z"))
        let wp1 = GPXWaypoint(latitude: 45.4642, longitude: 9.1900)
        wp1.time = base
        wp1.name = "My Private Home"
        wp1.comment = "Secret home note"
        GPXUtils.updateExtension(for: wp1, with: [
            GPXExtensionKey.placeId.rawValue: "home-uuid",
            GPXExtensionKey.address.rawValue: "Via Roma 1, Milano",
            GPXExtensionKey.googlePlacesId.rawValue: "ChIJ12345",
            GPXExtensionKey.timezoneOffset.rawValue: "7200",
            GPXExtensionKey.steps.rawValue: "120"
        ])
        GPXUtils.setGroup(id: "grp-1", name: "Morning Commute", for: wp1)

        let trk = GPXTrack()
        trk.type = "cycling"
        trk.name = "Secret Route"
        let seg = GPXTrackSegment()
        let p1 = GPXTrackPoint(latitude: 45.4642, longitude: 9.1900)
        p1.time = base.addingTimeInterval(600)
        GPXUtils.updateExtension(for: p1, with: [GPXExtensionKey.timezoneOffset.rawValue: "7200"])
        let p2 = GPXTrackPoint(latitude: 45.4750, longitude: 9.2050)
        p2.time = base.addingTimeInterval(1200)
        GPXUtils.updateExtension(for: p2, with: [GPXExtensionKey.timezoneOffset.rawValue: "7200"])
        seg.add(trackpoints: [p1, p2])
        trk.add(trackSegment: seg)
        GPXUtils.setGroup(id: "grp-1", name: "Morning Commute", for: trk)

        let rootGroups = ["grp-1": GPXGroupDefinition(id: "grp-1", name: "Morning Commute", icon: "bicycle")]

        let vector = CoordinateShiftVector(deltaLat: -52.5, deltaLon: -145.25)
        let anonymizer = DataAnonymizer(shiftVector: vector)
        let anon = anonymizer.anonymizeGPX(waypoints: [wp1], tracks: [trk], rootGroups: rootGroups)

        XCTAssertEqual(anon.waypoints.count, 1)
        XCTAssertEqual(anon.waypoints[0].name, "Place 1")
        XCTAssertNil(anon.waypoints[0].comment)
        XCTAssertNil(anon.waypoints[0].extensions?[GPXExtensionKey.address.rawValue].text)
        XCTAssertNil(anon.waypoints[0].extensions?[GPXExtensionKey.googlePlacesId.rawValue].text)
        XCTAssertEqual(anon.waypoints[0].extensions?[GPXExtensionKey.timezoneOffset.rawValue].text, "0")
        XCTAssertEqual(anon.waypoints[0].latitude ?? 0, 45.4642 - 52.5, accuracy: 1e-5)
        XCTAssertEqual(anon.waypoints[0].longitude ?? 0, MapGeometryUtils.wrapLongitude(9.1900 - 145.25), accuracy: 1e-5)
        XCTAssertEqual(anon.rootGroups["grp-1"]?.name, "Group 1")
        XCTAssertNil(anon.tracks[0].name)
        XCTAssertEqual(anon.tracks[0].type, "cycling")
        XCTAssertEqual(anon.tracks[0].segments[0].points[0].extensions?[GPXExtensionKey.timezoneOffset.rawValue].text, "0")

        // Places anonymization + ImportPlacesView JSON compatibility
        let secretPlace = Place(
            placeId: "secret-id",
            name: "Secret HQ",
            center: Center(latitude: 45.4642, longitude: 9.1900),
            radius: 60,
            streetAddress: "123 Secret St",
            secondsFromGMT: 7200,
            googlePlacesId: "ChIJ999",
            perimeterPolygonPoints: [
                Center(latitude: 45.4640, longitude: 9.1895),
                Center(latitude: 45.4645, longitude: 9.1905),
                Center(latitude: 45.4648, longitude: 9.1895)
            ]
        )
        let (anonPlaces, _) = DataAnonymizer.anonymizePlaces([secretPlace], shiftVector: vector)
        XCTAssertEqual(anonPlaces.count, 1)
        XCTAssertEqual(anonPlaces[0].name, "Place 1")
        XCTAssertNotEqual(anonPlaces[0].placeId, "secret-id")
        XCTAssertNil(anonPlaces[0].streetAddress)
        XCTAssertNil(anonPlaces[0].googlePlacesId)
        XCTAssertEqual(anonPlaces[0].secondsFromGMT, 0)
        XCTAssertEqual(anonPlaces[0].perimeterPolygonPoints?.count, 3)

        let encodedPlaces = try DataAnonymizer.encodePlacesJSON(anonPlaces)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let reimported = try decoder.decode([Place].self, from: encodedPlaces)
        XCTAssertEqual(reimported.count, 1)
        XCTAssertEqual(reimported[0].name, "Place 1")

        // Multi-day PDF report generation (at least 1 page per day!)
        let utc = TimeZone(secondsFromGMT: 0)!
        let day1 = ShareDayData(
            date: base,
            dayKey: "2026-05-10",
            waypoints: anon.waypoints,
            tracks: anon.tracks,
            rootGroups: anon.rootGroups,
            timeZone: utc
        )
        let day2 = ShareDayData(
            date: base.addingTimeInterval(86_400),
            dayKey: "2026-05-11",
            waypoints: anon.waypoints,
            tracks: anon.tracks,
            rootGroups: anon.rootGroups,
            timeZone: utc
        )
        let pdfData = await PDFReportGenerator.generatePDF(days: [day1, day2], isAnonymized: true, useLiveMapSnapshots: false)
        XCTAssertGreaterThan(pdfData.count, 1000)
        let provider = try XCTUnwrap(CGDataProvider(data: pdfData as CFData))
        let pdfDoc = try XCTUnwrap(CGPDFDocument(provider))
        XCTAssertGreaterThanOrEqual(pdfDoc.numberOfPages, 2, "2-day PDF report must have at least 1 page per day")
    }

    func testAntimeridianAndHugeRangeMapGeometryAndRenderedSnapshots() async throws {
        // 1. Trans-Pacific crossing Tokyo (+139.77) -> Fiji/Pacific (+178 -> -178) -> Honolulu (-157.86) -> San Francisco (-122.42)
        let transPacificCoords: [CLLocationCoordinate2D] = [
            CLLocationCoordinate2D(latitude: 35.6762, longitude: 139.6503),  // Tokyo
            CLLocationCoordinate2D(latitude: 33.5, longitude: 162.0),
            CLLocationCoordinate2D(latitude: 28.0, longitude: 178.5),
            CLLocationCoordinate2D(latitude: 25.0, longitude: -178.5),       // Crosses +180 -> -180!
            CLLocationCoordinate2D(latitude: 21.3069, longitude: -157.8583), // Honolulu
            CLLocationCoordinate2D(latitude: 37.7749, longitude: -122.4194)  // San Francisco
        ]

        let splitChunks = MapGeometryUtils.splitAntimeridianPolyline(transPacificCoords)
        XCTAssertEqual(splitChunks.count, 2, "Trans-Pacific track crossing ±180° must split into 2 clean polylines")
        XCTAssertEqual(splitChunks[0].last?.longitude ?? 0, 180.0, accuracy: 1e-6)
        XCTAssertEqual(splitChunks[1].first?.longitude ?? 0, -180.0, accuracy: 1e-6)
        XCTAssertEqual(splitChunks[0].last?.latitude ?? 0, splitChunks[1].first?.latitude ?? 99, accuracy: 1e-6)

        // Verify no single chunk ever jumps > 180° in longitude
        for chunk in splitChunks {
            for i in 0..<max(0, chunk.count - 1) {
                XCTAssertLessThanOrEqual(abs(chunk[i + 1].longitude - chunk[i].longitude), 180.0)
            }
        }

        // Bounding region must frame the PACIFIC (shortest arc ~98°), NOT Africa/Europe (~262°)!
        let pacificRegion = try XCTUnwrap(MapGeometryUtils.boundingRegion(for: transPacificCoords, paddingFactor: 1.15))
        XCTAssertTrue(abs(pacificRegion.center.longitude) > 140.0, "Center must be over the Pacific, got \(pacificRegion.center.longitude)")
        XCTAssertLessThan(pacificRegion.span.longitudeDelta, 140.0, "Span must use shortest Pacific arc, got \(pacificRegion.span.longitudeDelta)")

        // 2. Tight Fiji antimeridian crossing (+179.9 -> -179.9)
        let fijiCoords = [
            CLLocationCoordinate2D(latitude: -16.80, longitude: 179.90),
            CLLocationCoordinate2D(latitude: -16.82, longitude: -179.90)
        ]
        let fijiRegion = try XCTUnwrap(MapGeometryUtils.boundingRegion(for: fijiCoords, paddingFactor: 1.5))
        XCTAssertGreaterThan(abs(fijiRegion.center.longitude), 179.0)
        XCTAssertLessThan(fijiRegion.span.longitudeDelta, 1.0)
        XCTAssertTrue(MapGeometryUtils.regionContains(fijiRegion, coordinate: fijiCoords[0]))
        XCTAssertTrue(MapGeometryUtils.regionContains(fijiRegion, coordinate: fijiCoords[1]))

        // Polygon crossing ±180° (Taveuni / Fiji)
        let fijiPolygon: [(Double, Double)] = [
            (-16.9, 179.85), (-16.9, -179.85), (-16.7, -179.85), (-16.7, 179.85)
        ]
        XCTAssertTrue(CoordinateConverter.pointInPolygon(lat: -16.8, lng: -179.95, polygon: fijiPolygon))
        XCTAssertTrue(CoordinateConverter.pointInPolygon(lat: -16.8, lng: 179.95, polygon: fijiPolygon))
        XCTAssertFalse(CoordinateConverter.pointInPolygon(lat: -16.8, lng: 179.0, polygon: fijiPolygon))

        // Verify mainlandChinaPolygon wasn't regressed for far-away longitudes
        XCTAssertTrue(CoordinateConverter.isInMainlandChina(lat: 39.9042, lng: 116.4074))
        XCTAssertFalse(CoordinateConverter.isInMainlandChina(lat: -34.6037, lng: -58.3816)) // Buenos Aires
        XCTAssertFalse(CoordinateConverter.isInMainlandChina(lat: 22.3193, lng: 114.1694))  // Hong Kong

        // 3. Huge global multi-continent range (Arctic to Southern Ocean, Americas + Europe + Asia + Australia)
        let globalCoords: [CLLocationCoordinate2D] = [
            CLLocationCoordinate2D(latitude: 78.2232, longitude: 15.6267),   // Svalbard
            CLLocationCoordinate2D(latitude: 51.5074, longitude: -0.1278),   // London
            CLLocationCoordinate2D(latitude: 40.7128, longitude: -74.0060),  // New York
            CLLocationCoordinate2D(latitude: -54.8019, longitude: -68.3030), // Ushuaia
            CLLocationCoordinate2D(latitude: 35.6762, longitude: 139.6503),  // Tokyo
            CLLocationCoordinate2D(latitude: -33.8688, longitude: 151.2093)  // Sydney
        ]
        let globalRegion = try XCTUnwrap(MapGeometryUtils.boundingRegion(for: globalCoords, paddingFactor: 1.25))
        XCTAssertTrue(globalRegion.center.latitude.isFinite && globalRegion.center.longitude.isFinite)
        XCTAssertLessThanOrEqual(globalRegion.span.latitudeDelta, MapGeometryUtils.maxSafeLatitudeDelta)
        XCTAssertLessThanOrEqual(globalRegion.span.longitudeDelta, MapGeometryUtils.maxSafeLongitudeDelta)
        XCTAssertLessThanOrEqual(abs(globalRegion.center.latitude) + globalRegion.span.latitudeDelta / 2.0, 90.0)

        // 4. Grid indices wrap cleanly across ±180°
        let wrappedCols = MapGeometryUtils.longitudeGridIndices(minLon: 179.95, maxLon: 180.05, cellSize: 0.1)
        XCTAssertTrue(wrappedCols.contains(1799))
        XCTAssertTrue(wrappedCols.contains(-1800))

        // 5. Render actual visual map verification PDFs/snapshots (saved to scratch for visual inspection if accessible)
        let baseDate = try XCTUnwrap(ArcDateHelper.parseISO8601("2026-07-01T00:00:00Z"))
        func makeDayData(date: Date, coords: [CLLocationCoordinate2D], labels: [String], dayKey: String) -> ShareDayData {
            let trk = GPXTrack()
            trk.type = "plane"
            let seg = GPXTrackSegment()
            for (idx, c) in coords.enumerated() {
                let pt = GPXTrackPoint(latitude: c.latitude, longitude: c.longitude)
                pt.time = date.addingTimeInterval(Double(idx) * 3600)
                seg.add(trackpoint: pt)
            }
            trk.add(trackSegment: seg)
            var wps: [GPXWaypoint] = []
            if let first = coords.first, let last = coords.last {
                let w1 = GPXWaypoint(latitude: first.latitude, longitude: first.longitude)
                w1.time = date
                w1.name = labels.first
                let w2 = GPXWaypoint(latitude: last.latitude, longitude: last.longitude)
                w2.time = date.addingTimeInterval(Double(coords.count) * 3600)
                w2.name = labels.last
                wps = [w1, w2]
            }
            return ShareDayData(date: date, dayKey: dayKey, waypoints: wps, tracks: [trk], rootGroups: [:], timeZone: TimeZone(secondsFromGMT: 0)!)
        }

        let pacificDay = makeDayData(date: baseDate, coords: transPacificCoords, labels: ["Tokyo", "San Francisco"], dayKey: "2026-07-01-pacific")
        let globalDay = makeDayData(date: baseDate.addingTimeInterval(86_400), coords: globalCoords, labels: ["Svalbard", "Sydney"], dayKey: "2026-07-02-global")
        let pdfBytes = await PDFReportGenerator.generatePDF(days: [pacificDay, globalDay], isAnonymized: false, useLiveMapSnapshots: true)
        XCTAssertGreaterThan(pdfBytes.count, 1000)

        // Write rendered PDF + PNG pages to simulator Documents/VerificationSnapshots for visual inspection
        let docsURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let outDir = docsURL.appendingPathComponent("VerificationSnapshots", isDirectory: true)
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let pdfOutURL = outDir.appendingPathComponent("antimeridian-and-global-report.pdf")
        try? pdfBytes.write(to: pdfOutURL, options: .atomic)
        if let provider = CGDataProvider(data: pdfBytes as CFData),
           let doc = CGPDFDocument(provider) {
            for pageNum in 1...doc.numberOfPages {
                guard let page = doc.page(at: pageNum) else { continue }
                let mediaBox = page.getBoxRect(.mediaBox)
                let renderer = UIGraphicsImageRenderer(size: mediaBox.size)
                let img = renderer.image { ctx in
                    UIColor.white.setFill()
                    ctx.fill(mediaBox)
                    ctx.cgContext.translateBy(x: 0, y: mediaBox.height)
                    ctx.cgContext.scaleBy(x: 1, y: -1)
                    ctx.cgContext.drawPDFPage(page)
                }
                if let png = img.pngData() {
                    try? png.write(to: outDir.appendingPathComponent("page-\(pageNum).png"), options: .atomic)
                }
            }
        }
    }

    func testMultiSegmentExternalGPXCompatibility() throws {
        // Authentic external GPX with 1 <trk> containing 2 disconnected <trkseg>s separated by a 50 km jump and 1 hour pause
        let externalXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="ExternalGarmin">
          <trk>
            <name>Split Ride</name>
            <type>cycling</type>
            <trkseg>
              <trkpt lat="45.4642" lon="9.1900"><ele>120</ele><time>2099-05-12T08:00:00Z</time></trkpt>
              <trkpt lat="45.4732" lon="9.1900"><ele>125</ele><time>2099-05-12T08:05:00Z</time></trkpt>
            </trkseg>
            <trkseg>
              <trkpt lat="45.9200" lon="9.1900"><ele>200</ele><time>2099-05-12T09:05:00Z</time></trkpt>
              <trkpt lat="45.9290" lon="9.1900"><ele>205</ele><time>2099-05-12T09:10:00Z</time></trkpt>
            </trkseg>
          </trk>
        </gpx>
        """

        let docsURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let testDate = try XCTUnwrap(ArcDateHelper.deviceLocalNoon(forDateString: "2099-05-12"))
        let targetDir = docsURL.appendingPathComponent("Gpx/2099", isDirectory: true)
        try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
        let targetURL = targetDir.appendingPathComponent("2099-05-12.gpx")
        try externalXML.write(to: targetURL, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: targetURL) }

        let exp = expectation(description: "loadMultiSegmentTimeline")
        var objects: [TimelineObject] = []
        loadTimelineForDate(testDate) { loaded in
            objects = loaded
            exp.fulfill()
        }
        wait(for: [exp], timeout: 5.0)

        XCTAssertEqual(objects.count, 1)
        let trackObj = try XCTUnwrap(objects.first)
        XCTAssertEqual(trackObj.type, .track)
        XCTAssertEqual(trackObj.identifiableCoordinates.count, 2, "Each <trkseg> must remain a distinct polyline on the map (no jump line across segments)")
        XCTAssertEqual(trackObj.identifiableCoordinates[0].coordinates.count, 2)
        XCTAssertEqual(trackObj.identifiableCoordinates[1].coordinates.count, 2)
        // Each segment is ~1000m (0.009 deg lat), total ~2000m (NOT 52,000m!)
        XCTAssertGreaterThan(trackObj.meters, 1800)
        XCTAssertLessThan(trackObj.meters, 2300, "Distance must NOT include the 50 km jump between segments")
        // Active riding duration is 5min + 5min = 10min -> ~2 km / (1/6 h) = ~12 km/h (NOT ~1.7 km/h diluted by 1h pause!)
        XCTAssertGreaterThan(trackObj.averageSpeed, 10.0)
        XCTAssertLessThan(trackObj.averageSpeed, 15.0)

        // Split between segments keeps each segment cleanly in its respective track
        let rawTrack = try XCTUnwrap(trackObj.track)
        let splitAt = try XCTUnwrap(ArcDateHelper.parseISO8601("2099-05-12T08:30:00Z"))
        let (firstHalf, secondHalf) = GPXUtils.splitTrack(rawTrack, at: splitAt)
        XCTAssertEqual(firstHalf.segments.count, 1)
        XCTAssertEqual(firstHalf.segments[0].points.count, 2)
        XCTAssertEqual(secondHalf.segments.count, 1)
        XCTAssertEqual(secondHalf.segments[0].points.count, 2)

        // Export filtered copy preserves both segments
        let (_, exportedTracks) = GPXUtils.exportFilteredCopy(waypoints: [], tracks: [rawTrack], settings: SettingsManager.shared.gpxExportSettings)
        XCTAssertEqual(exportedTracks.count, 1)
        XCTAssertEqual(exportedTracks[0].segments.count, 2)
    }

    func testHistoricalDataCleanupAllFiveChecks() throws {
        var utcCal = Calendar(identifier: .gregorian)
        utcCal.timeZone = TimeZone(secondsFromGMT: 0)!
        let dayDate = try XCTUnwrap(ArcDateHelper.parseISO8601("2026-06-20T12:00:00Z"))
        let dayKey = "2026-06-20"

        // Previous day ends at "Home"
        let prevWP = GPXWaypoint(latitude: 45.4642, longitude: 9.1900)
        prevWP.time = try XCTUnwrap(ArcDateHelper.parseISO8601("2026-06-19T22:00:00Z"))
        prevWP.name = "Home"

        // Places database: Home at (45.4642, 9.1900, r=50m), Coffee at (45.4700, 9.1900, r=80m)
        let home = Place(placeId: "home-id", name: "Home", center: Center(latitude: 45.4642, longitude: 9.1900), radius: 50, secondsFromGMT: 0)
        let coffee = Place(placeId: "coffee-id", name: "Coffee Shop", center: Center(latitude: 45.4700, longitude: 9.1900), radius: 80, secondsFromGMT: 0)

        // Waypoint at 09:00 (missing midnight!) assigned to "home-id" even though located at Coffee Shop (~645m away!)
        let misplacedWP = GPXWaypoint(latitude: 45.4700, longitude: 9.1900)
        misplacedWP.time = try XCTUnwrap(ArcDateHelper.parseISO8601("2026-06-20T09:00:00Z"))
        misplacedWP.name = "Home"
        GPXUtils.updateExtension(for: misplacedWP, with: [
            GPXExtensionKey.placeId.rawValue: "home-id",
            GPXExtensionKey.timezoneOffset.rawValue: "0"
        ])

        // Helper for track with exact distance/speed
        func buildTrack(type: String, startISO: String, durSec: TimeInterval, latDelta: Double) throws -> GPXTrack {
            let t = GPXTrack()
            t.type = type
            let seg = GPXTrackSegment()
            let s = try XCTUnwrap(ArcDateHelper.parseISO8601(startISO))
            let p1 = GPXTrackPoint(latitude: 45.4700, longitude: 9.1900)
            p1.time = s
            let p2 = GPXTrackPoint(latitude: 45.4700 + latDelta, longitude: 9.1900)
            p2.time = s.addingTimeInterval(durSec)
            seg.add(trackpoints: [p1, p2])
            t.add(trackSegment: seg)
            return t
        }

        // Nonsensical speed #1: Running at ~40 km/h (0.06 deg ≈ 6.67 km in 600s)
        let usainBoltTrack = try buildTrack(type: "running", startISO: "2026-06-20T09:10:00Z", durSec: 600, latDelta: 0.06)
        // Overlapping track with usainBoltTrack (09:15 - 09:25)
        let overlappingTrack = try buildTrack(type: "cycling", startISO: "2026-06-20T09:15:00Z", durSec: 600, latDelta: 0.02)
        // Nonsensical speed #2: Plane at ~33 km/h (0.05 deg ≈ 5.56 km in 600s) after a 60-min missing time gap!
        let slowPlaneTrack = try buildTrack(type: "plane", startISO: "2026-06-20T10:30:00Z", durSec: 600, latDelta: 0.05)

        // Rapid flip-flopping run (12:00-12:12): walking -> cycling -> walking -> automotive -> walking
        let ff1 = try buildTrack(type: "walking", startISO: "2026-06-20T12:00:00Z", durSec: 120, latDelta: 0.001)
        let ff2 = try buildTrack(type: "cycling", startISO: "2026-06-20T12:02:10Z", durSec: 120, latDelta: 0.004)
        let ff3 = try buildTrack(type: "walking", startISO: "2026-06-20T12:04:20Z", durSec: 120, latDelta: 0.001)
        let ff4 = try buildTrack(type: "automotive", startISO: "2026-06-20T12:06:30Z", durSec: 120, latDelta: 0.008)
        let ff5 = try buildTrack(type: "walking", startISO: "2026-06-20T12:08:40Z", durSec: 120, latDelta: 0.001)

        let issues = DataCleanupService.analyzeDay(
            date: dayDate,
            dayKey: dayKey,
            waypoints: [misplacedWP],
            tracks: [usainBoltTrack, overlappingTrack, slowPlaneTrack, ff1, ff2, ff3, ff4, ff5],
            previousDayWaypoints: [prevWP],
            places: [home, coffee],
            calendar: utcCal
        )

        let categories = Set(issues.map(\.category))
        XCTAssertTrue(categories.contains(.overlappingItems), "Must detect overlapping tracks")
        XCTAssertTrue(categories.contains(.missingTimeRange), "Must detect missing midnight start and intra-day gap")
        XCTAssertTrue(categories.contains(.trackTypeFlipFlop), "Must detect rapid track-type flip-flopping")
        XCTAssertTrue(categories.contains(.nonsensicalSpeedType), "Must detect Usain Bolt running & slow city plane")
        XCTAssertTrue(categories.contains(.placeOutsideRadius), "Must detect Home PlaceId assigned 645m outside radius")

        // Verify outside-radius issue proposes reassigning directly to Coffee Shop AND enlarging circular Home radius!
        let radiusIssue = try XCTUnwrap(issues.first { $0.category == .placeOutsideRadius })
        XCTAssertEqual(radiusIssue.affectedPlaceId, "home-id")
        let enlargeProposal = try XCTUnwrap(radiusIssue.enlargeRadiusProposal, "Non-polygon place outside radius must propose enlarging circular radius")
        XCTAssertEqual(enlargeProposal.placeId, "home-id")
        XCTAssertEqual(enlargeProposal.currentRadius, 50, accuracy: 0.1)
        XCTAssertGreaterThan(enlargeProposal.proposedRadius, 640)
        XCTAssertGreaterThan(enlargeProposal.deltaMeters, 590)

        if case .reassignWaypointToPlace(_, let targetId, let targetName) = radiusIssue.fixAction {
            XCTAssertEqual(targetId, "coffee-id")
            XCTAssertEqual(targetName, "Coffee Shop")
        } else {
            XCTFail("Expected reassignment fix to Coffee Shop, got \(radiusIssue.fixAction)")
        }

        // Verify polygon places do NOT propose circular radius enlargement, and use polygon containment exclusively (NOT fallback circle radius!)
        let polyPlace = Place(
            placeId: "poly-id",
            name: "Park",
            center: Center(latitude: 45.4642, longitude: 9.1900),
            radius: 1000, // Large circle radius, but polygon is tiny — point outside polygon must STILL be flagged!
            secondsFromGMT: 0,
            perimeterPolygonPoints: [
                Center(latitude: 45.4640, longitude: 9.1898),
                Center(latitude: 45.4644, longitude: 9.1902),
                Center(latitude: 45.4644, longitude: 9.1898)
            ]
        )
        let polyWP = GPXWaypoint(latitude: 45.4660, longitude: 9.1900) // ~200m away: inside 1000m circle, OUTSIDE polygon!
        polyWP.time = try XCTUnwrap(ArcDateHelper.parseISO8601("2026-06-20T09:00:00Z"))
        polyWP.name = "Park"
        GPXUtils.updateExtension(for: polyWP, with: [
            GPXExtensionKey.placeId.rawValue: "poly-id",
            GPXExtensionKey.timezoneOffset.rawValue: "0"
        ])
        let polyIssues = DataCleanupService.analyzeDay(
            date: dayDate,
            dayKey: dayKey,
            waypoints: [polyWP],
            tracks: [],
            previousDayWaypoints: [],
            places: [polyPlace],
            calendar: utcCal
        )
        let polyRadiusIssue = try XCTUnwrap(polyIssues.first { $0.category == .placeOutsideRadius }, "Visit outside polygon must be flagged even if within old circle radius")
        XCTAssertNil(polyRadiusIssue.enlargeRadiusProposal, "Polygon places must NOT propose circular radius enlargement")
        XCTAssertTrue(polyRadiusIssue.detail.contains("polygon perimeter"))

        // Once the polygon is expanded to cover polyWP, re-analysis resolves the issue completely!
        let expandedPolyPlace = Place(
            placeId: "poly-id",
            name: "Park",
            center: Center(latitude: 45.4642, longitude: 9.1900),
            radius: 50,
            secondsFromGMT: 0,
            perimeterPolygonPoints: [
                Center(latitude: 45.4635, longitude: 9.1890),
                Center(latitude: 45.4635, longitude: 9.1910),
                Center(latitude: 45.4670, longitude: 9.1910),
                Center(latitude: 45.4670, longitude: 9.1890)
            ]
        )
        let afterPolyIssues = DataCleanupService.analyzeDay(
            date: dayDate,
            dayKey: dayKey,
            waypoints: [polyWP],
            tracks: [],
            previousDayWaypoints: [],
            places: [expandedPolyPlace],
            calendar: utcCal
        )
        XCTAssertTrue(afterPolyIssues.filter { $0.category == .placeOutsideRadius }.isEmpty, "Visit inside new polygon must resolve outside-perimeter issue")

        // Verify missing midnight issue proposes Home from previous day!
        let midnightIssue = try XCTUnwrap(issues.first { $0.id == "\(dayKey)-missing-midnight" })
        XCTAssertEqual(midnightIssue.fixAction, .addMidnightCarryoverPlace(placeName: "Home"))

        // 6. Extreme fragmentation: 6 consecutive <1-min visits in a row must be flagged
        let fragStart = try XCTUnwrap(ArcDateHelper.parseISO8601("2026-06-20T14:00:00Z"))
        var fragWPs: [GPXWaypoint] = []
        for idx in 0..<6 {
            let wp = GPXWaypoint(latitude: 45.4642 + Double(idx) * 0.0002, longitude: 9.1900)
            wp.time = fragStart.addingTimeInterval(Double(idx) * 40) // 40 seconds each
            fragWPs.append(wp)
        }
        let fragIssues = DataCleanupService.analyzeDay(
            date: dayDate,
            dayKey: dayKey,
            waypoints: fragWPs,
            tracks: [],
            previousDayWaypoints: [],
            places: [],
            calendar: utcCal
        )
        XCTAssertTrue(fragIssues.contains { $0.category == .extremeFragmentation }, "Must flag 6 consecutive <1-min places as extreme fragmentation")

        // Real user GPX regression: 2025-12-11.gpx and 2025-12-12.gpx must both trigger extremeFragmentation!
        for dayFile in ["2025-12-11", "2025-12-12"] {
            let realURL = URL(fileURLWithPath: "/Users/marco/Documents/GitHub/Life2Gpx/Docs/2025/\(dayFile).gpx")
            if FileManager.default.fileExists(atPath: realURL.path),
               let parsed = GPXParser(withURL: realURL)?.parsedData(),
               let parsedDate = ArcDateHelper.deviceLocalNoon(forDateString: dayFile) {
                let realIssues = DataCleanupService.analyzeDay(
                    date: parsedDate,
                    dayKey: dayFile,
                    waypoints: parsed.waypoints,
                    tracks: parsed.tracks,
                    previousDayWaypoints: [],
                    places: [],
                    calendar: .autoupdatingCurrent
                )
                XCTAssertTrue(
                    realIssues.contains { $0.category == .extremeFragmentation },
                    "\(dayFile).gpx must be flagged for extreme fragmentation"
                )
            }
        }

        // 7. Real Feb-Mar 2024 monolithic-track overlap compacting & lossless splitting (2024-02-25 & 2024-03-19)
        let feb25URL = URL(fileURLWithPath: "/Users/marco/Documents/GitHub/Life2Gpx/Docs/2024/2024-02-25.gpx")
        if FileManager.default.fileExists(atPath: feb25URL.path),
           let parsed = GPXParser(withURL: feb25URL)?.parsedData(),
           let parsedDate = ArcDateHelper.deviceLocalNoon(forDateString: "2024-02-25") {
            let febIssues = DataCleanupService.analyzeDay(
                date: parsedDate,
                dayKey: "2024-02-25",
                waypoints: parsed.waypoints,
                tracks: parsed.tracks,
                previousDayWaypoints: [],
                places: [],
                calendar: .autoupdatingCurrent
            )
            let overlapIssues = febIssues.filter { $0.category == .overlappingItems }
            XCTAssertEqual(overlapIssues.count, 1, "All 9 visits inside 2024-02-25's monolithic track must compact into 1 issue")
            if case .splitTrackAtVisits(_, let count) = overlapIssues[0].fixAction {
                XCTAssertEqual(count, 9)
            } else {
                XCTFail("Expected splitTrackAtVisits fix action")
            }

            let originalPts = GPXUtils.trackPointCount(parsed.tracks[0])
            let splitTracks = DataCleanupService.splitTrack(parsed.tracks[0], atVisitTimestamps: parsed.waypoints.compactMap(\.time))
            XCTAssertGreaterThan(splitTracks.count, 1)
            let totalAfterPts = splitTracks.reduce(0) { $0 + GPXUtils.trackPointCount($1) }
            XCTAssertEqual(totalAfterPts, originalPts, "Splitting track at visits must preserve 100% of trackpoints")

            let afterOverlaps = TimelineOverlapDetector.detectRawOverlaps(waypoints: parsed.waypoints, tracks: splitTracks)
            XCTAssertTrue(afterOverlaps.isEmpty, "Splitting monolithic track at visits must eliminate all overlaps")
        }

        let mar19URL = URL(fileURLWithPath: "/Users/marco/Documents/GitHub/Life2Gpx/Docs/2024/2024-03-19.gpx")
        if FileManager.default.fileExists(atPath: mar19URL.path),
           let parsed = GPXParser(withURL: mar19URL)?.parsedData(),
           let parsedDate = ArcDateHelper.deviceLocalNoon(forDateString: "2024-03-19") {
            let marIssues = DataCleanupService.analyzeDay(
                date: parsedDate,
                dayKey: "2024-03-19",
                waypoints: parsed.waypoints,
                tracks: parsed.tracks,
                previousDayWaypoints: [],
                places: [],
                calendar: .autoupdatingCurrent
            )
            let overlapIssues = marIssues.filter { $0.category == .overlappingItems }
            XCTAssertEqual(overlapIssues.count, 2, "30 visit-in-track overlaps across 2 spanning tracks on 2024-03-19 must compact into 2 issues")
        }
    }

    // MARK: - Merged Remote Regression Tests (Midnight Averaging, Backup Opt-In, WorkoutManager, GPXUtils)

    func testAverageLocationFromLocationsCalculatesArithmeticMean() {
        let ts = Date()
        let loc1 = CLLocation(
            coordinate: CLLocationCoordinate2D(latitude: 10.0, longitude: 20.0),
            altitude: 100.0,
            horizontalAccuracy: 10.0,
            verticalAccuracy: 5.0,
            timestamp: ts.addingTimeInterval(-60)
        )
        let loc2 = CLLocation(
            coordinate: CLLocationCoordinate2D(latitude: 10.2, longitude: 20.4),
            altitude: 120.0,
            horizontalAccuracy: 20.0,
            verticalAccuracy: 15.0,
            timestamp: ts
        )

        let avg = LocationManager.averageLocation(from: [loc1, loc2], timestamp: ts)
        XCTAssertNotNil(avg)
        XCTAssertEqual(avg!.coordinate.latitude, 10.1, accuracy: 0.00001)
        XCTAssertEqual(avg!.coordinate.longitude, 20.2, accuracy: 0.00001)
        XCTAssertEqual(avg!.altitude, 110.0, accuracy: 0.00001)
        XCTAssertEqual(avg!.horizontalAccuracy, 15.0, accuracy: 0.00001)
        XCTAssertEqual(avg!.verticalAccuracy, 10.0, accuracy: 0.00001)
        XCTAssertEqual(avg!.timestamp, ts)
    }

    func testAverageLocationFromEmptyLocationsReturnsNil() {
        let avg = LocationManager.averageLocation(from: [], timestamp: Date())
        XCTAssertNil(avg)
    }

    func testSaveLocationDataDefaultDoesNotCreateBackup() throws {
        var comps = DateComponents()
        comps.year = 2099
        comps.month = 1
        comps.day = 15
        comps.hour = 12
        let testDate = try XCTUnwrap(Calendar.autoupdatingCurrent.date(from: comps))

        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "yyyy-MM-dd"
        let dateString = dateFormatter.string(from: testDate)

        let fileManager = FileManager.default
        let documentsURL = try XCTUnwrap(fileManager.urls(for: .documentDirectory, in: .userDomainMask).first)
        let backupsDir = documentsURL.appendingPathComponent("Backups/Gpx/\(dateString)")
        let resolved = GPXManager.shared.resolvedFileURL(forDate: testDate)

        let prevSaveCopy = SettingsManager.shared.localBackupSaveCopyOnEdits
        let prevDays = SettingsManager.shared.localBackupRetentionDays
        let prevVersions = SettingsManager.shared.localBackupRetentionVersions
        let prevOriginal = SettingsManager.shared.localBackupAlwaysRetainOriginal

        defer {
            try? fileManager.removeItem(at: backupsDir)
            try? fileManager.removeItem(at: resolved)
            SettingsManager.shared.localBackupSaveCopyOnEdits = prevSaveCopy
            SettingsManager.shared.localBackupRetentionDays = prevDays
            SettingsManager.shared.localBackupRetentionVersions = prevVersions
            SettingsManager.shared.localBackupAlwaysRetainOriginal = prevOriginal
        }

        try? fileManager.removeItem(at: backupsDir)
        try? fileManager.removeItem(at: resolved)

        SettingsManager.shared.localBackupSaveCopyOnEdits = true
        SettingsManager.shared.localBackupRetentionDays = -1
        SettingsManager.shared.localBackupRetentionVersions = -1
        SettingsManager.shared.localBackupAlwaysRetainOriginal = true

        let wp = GPXWaypoint(latitude: 45.0, longitude: 9.0)
        wp.time = testDate

        let saved1 = GPXManager.shared.saveLocationData([wp], tracks: [], forDate: testDate, createBackup: false)
        XCTAssertTrue(saved1)
        XCTAssertTrue(fileManager.fileExists(atPath: resolved.path))

        // Second save with createBackup: false must NOT create a backup copy
        let saved2 = GPXManager.shared.saveLocationData([wp], tracks: [], forDate: testDate, createBackup: false)
        XCTAssertTrue(saved2)
        let backupsWithoutFlag = (try? fileManager.contentsOfDirectory(atPath: backupsDir.path)) ?? []
        XCTAssertEqual(backupsWithoutFlag.count, 0)

        // Save with createBackup: true MUST create a backup copy
        let saved3 = GPXManager.shared.saveLocationData([wp], tracks: [], forDate: testDate, createBackup: true)
        XCTAssertTrue(saved3)
        let backupsWithFlag = (try? fileManager.contentsOfDirectory(atPath: backupsDir.path)) ?? []
        XCTAssertGreaterThan(backupsWithFlag.count, 0)
    }

    func testWorkoutManagerSkipsWhenProtectedDataInaccessible() {
        let manager = WorkoutManager.shared
        XCTAssertNotNil(manager.isProtectedDataAvailable)

        let expectation = self.expectation(description: "Workout check completion")
        manager.checkActiveOrRecentWorkouts(for: Date()) { workouts in
            XCTAssertNotNil(workouts)
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 2.0)
    }

    func testFormatWorkoutActivityType() {
        let manager = WorkoutManager.shared
        XCTAssertEqual(manager.formatWorkoutActivityType(.running), "running")
        XCTAssertEqual(manager.formatWorkoutActivityType(.walking), "walking")
        XCTAssertEqual(manager.formatWorkoutActivityType(.cycling), "cycling")
        XCTAssertEqual(manager.formatWorkoutActivityType(.hiking), "hiking")
    }

    func testGPXUtilsDeepCopyPointAndTrack() {
        let originalPoint = GPXTrackPoint(latitude: 45.12345, longitude: 9.54321)
        originalPoint.elevation = 150.5
        let testTime = Date()
        originalPoint.time = testTime
        let ext = GPXExtensions()
        ext.append(at: nil, contents: ["WorkoutType": "running", "ActivityConfidence": "High"])
        originalPoint.extensions = ext

        let copiedPoint = GPXUtils.deepCopyPoint(originalPoint)
        XCTAssertEqual(copiedPoint.latitude, 45.12345)
        XCTAssertEqual(copiedPoint.longitude, 9.54321)
        XCTAssertEqual(copiedPoint.elevation, 150.5)
        XCTAssertEqual(copiedPoint.time, testTime)
        XCTAssertEqual(copiedPoint.extensions?["WorkoutType"].text, "running")
        XCTAssertEqual(copiedPoint.extensions?["ActivityConfidence"].text, "High")

        let originalTrack = GPXTrack()
        originalTrack.name = "Morning Run"
        originalTrack.type = "running"
        let segment = GPXTrackSegment()
        segment.add(trackpoint: originalPoint)
        originalTrack.add(trackSegment: segment)

        let copiedTrack = GPXUtils.deepCopyTrack(originalTrack)
        XCTAssertEqual(copiedTrack.name, "Morning Run")
        XCTAssertEqual(copiedTrack.type, "running")
        XCTAssertEqual(copiedTrack.segments.count, 1)
        XCTAssertEqual(copiedTrack.segments[0].points.count, 1)
        XCTAssertEqual(copiedTrack.segments[0].points[0].extensions?["WorkoutType"].text, "running")
    }

    // MARK: - iPhone Duo Adaptive Layout Tests

    func testDuoLayoutMetricsUnfoldedFlatVerticalDivision() {
        let division = DuoDivisionRect(frame: CGRect(x: 475.5, y: 0, width: 0, height: 669), isActive: false)
        let metrics = DuoLayoutMetrics.resolve(
            containerSize: CGSize(width: 951, height: 669),
            horizontalSizeClass: .regular,
            verticalSizeClass: .regular,
            divisionRects: [division]
        )

        XCTAssertTrue(metrics.isSideBySide)
        XCTAssertFalse(metrics.hasActiveVerticalHinge)
        XCTAssertEqual(metrics.leftPaneWidth, 475)
        XCTAssertEqual(metrics.dividerWidth, 1)
        XCTAssertEqual(metrics.rightPaneWidth, 475)
        XCTAssertEqual(metrics.leftPaneWidth + metrics.dividerWidth + metrics.rightPaneWidth, 951)
        XCTAssertNil(metrics.horizontalDivisionY)
    }

    func testDuoLayoutMetricsUnfoldedPartiallyOpenBookPose() {
        let division = DuoDivisionRect(frame: CGRect(x: 468, y: 0, width: 15, height: 669), isActive: true)
        let metrics = DuoLayoutMetrics.resolve(
            containerSize: CGSize(width: 871, height: 649),
            horizontalSizeClass: .regular,
            verticalSizeClass: .regular,
            safeAreaInsets: EdgeInsets(top: 0, leading: 0, bottom: 20, trailing: 80),
            divisionRects: [division]
        )

        XCTAssertTrue(metrics.isSideBySide)
        XCTAssertTrue(metrics.hasActiveVerticalHinge)
        XCTAssertEqual(metrics.leftPaneWidth, 475)
        XCTAssertEqual(metrics.dividerWidth, 1)
        XCTAssertEqual(metrics.rightPaneWidth, 395)
        XCTAssertEqual(metrics.leftPaneWidth + metrics.dividerWidth + metrics.rightPaneWidth, 871)
    }

    func testDuoLayoutMetricsAsymmetricTrailingStatusBarAlignsToPhysicalHinge() {
        // Real iPhone Duo unfolded: 951x669 physical screen with ~80pt trailing vertical status bar
        // => safe container width = 871, physical center hinge = 475.5.
        let metrics = DuoLayoutMetrics.resolve(
            containerSize: CGSize(width: 871, height: 649),
            horizontalSizeClass: .regular,
            verticalSizeClass: .regular,
            safeAreaInsets: EdgeInsets(top: 0, leading: 0, bottom: 20, trailing: 80)
        )

        XCTAssertTrue(metrics.isSideBySide)
        XCTAssertEqual(metrics.leftPaneWidth, 475)
        XCTAssertEqual(metrics.dividerWidth, 1)
        XCTAssertEqual(metrics.rightPaneWidth, 395)
        XCTAssertEqual(metrics.leftPaneWidth + metrics.dividerWidth + metrics.rightPaneWidth, 871)
    }

    func testDuoLayoutMetricsRotatedPortraitHorizontalDivision() {
        let division = DuoDivisionRect(frame: CGRect(x: 0, y: 470, width: 669, height: 11), isActive: true)
        let metrics = DuoLayoutMetrics.resolve(
            containerSize: CGSize(width: 669, height: 951),
            horizontalSizeClass: .regular,
            verticalSizeClass: .regular,
            divisionRects: [division]
        )

        XCTAssertFalse(metrics.isSideBySide)
        XCTAssertEqual(metrics.horizontalDivisionY, 470)
        XCTAssertEqual(metrics.horizontalDivisionHeight, 11)
    }

    func testDuoLayoutMetricsFoldedOuterDisplayAndStandardPhonesRemainCompact() {
        let outerPortrait = DuoLayoutMetrics.resolve(
            containerSize: CGSize(width: 466, height: 678),
            horizontalSizeClass: .compact,
            verticalSizeClass: .regular
        )
        XCTAssertFalse(outerPortrait.isSideBySide)

        let outerLandscape = DuoLayoutMetrics.resolve(
            containerSize: CGSize(width: 678, height: 466),
            horizontalSizeClass: .compact,
            verticalSizeClass: .compact
        )
        XCTAssertFalse(outerLandscape.isSideBySide)

        let splitViewHalf = DuoLayoutMetrics.resolve(
            containerSize: CGSize(width: 470, height: 669),
            horizontalSizeClass: .compact,
            verticalSizeClass: .regular
        )
        XCTAssertFalse(splitViewHalf.isSideBySide)

        let proMaxPortrait = DuoLayoutMetrics.resolve(
            containerSize: CGSize(width: 440, height: 956),
            horizontalSizeClass: .compact,
            verticalSizeClass: .regular
        )
        XCTAssertFalse(proMaxPortrait.isSideBySide)

        let proMaxLandscape = DuoLayoutMetrics.resolve(
            containerSize: CGSize(width: 956, height: 440),
            horizontalSizeClass: .regular,
            verticalSizeClass: .compact
        )
        XCTAssertFalse(proMaxLandscape.isSideBySide)
    }

    func testDuoLayoutMetricsRegularWideCanvasWithoutDivisionRectsSplitsEvenly() {
        let iPadMiniPortrait = DuoLayoutMetrics.resolve(
            containerSize: CGSize(width: 744, height: 1133),
            horizontalSizeClass: .regular,
            verticalSizeClass: .regular
        )
        XCTAssertTrue(iPadMiniPortrait.isSideBySide)
        XCTAssertEqual(iPadMiniPortrait.leftPaneWidth + iPadMiniPortrait.dividerWidth + iPadMiniPortrait.rightPaneWidth, 744)

        let duoInnerWithoutDivision = DuoLayoutMetrics.resolve(
            containerSize: CGSize(width: 951, height: 669),
            horizontalSizeClass: .regular,
            verticalSizeClass: .regular
        )
        XCTAssertTrue(duoInnerWithoutDivision.isSideBySide)
        XCTAssertEqual(duoInnerWithoutDivision.leftPaneWidth, 475)
        XCTAssertEqual(duoInnerWithoutDivision.dividerWidth, 1)
        XCTAssertEqual(duoInnerWithoutDivision.rightPaneWidth, 475)
    }

    @MainActor
    func testDuoPresentationCoordinatorStackOperations() {
        let coordinator = DuoPresentationCoordinator()
        XCTAssertTrue(coordinator.entries.isEmpty)

        let id1 = UUID()
        let id2 = UUID()
        coordinator.present(DuoPresentationEntry(
            id: id1,
            style: .rightPane,
            detent: .large,
            allowsBackdropDismiss: true,
            dismissAction: {},
            contentBuilder: { AnyView(EmptyView()) }
        ))
        coordinator.present(DuoPresentationEntry(
            id: id2,
            style: .fullDuoSplit,
            detent: .large,
            allowsBackdropDismiss: false,
            dismissAction: {},
            contentBuilder: { AnyView(EmptyView()) }
        ))
        XCTAssertEqual(coordinator.entries.map(\.id), [id1, id2])
        XCTAssertEqual(coordinator.entries[0].style, .rightPane)
        XCTAssertEqual(coordinator.entries[1].style, .fullDuoSplit)

        coordinator.remove(id: id2)
        XCTAssertEqual(coordinator.entries.map(\.id), [id1])

        coordinator.removeAll()
        XCTAssertTrue(coordinator.entries.isEmpty)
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
